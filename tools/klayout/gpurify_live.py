"""Live DRC in KLayout through `gpurify serve` (catalog FLOW-005).

The macro starts one `gpurify serve --deck <deck>` per layout view and keeps
it running. The first check writes the layout once to a temporary GDSII
file and loads it. After that, each check sends only what changed since the
last one: an `edit` request per cell, with the boxes and polygons added and
removed. serve re-checks only the regions those edits reach, and the
findings appear in the marker browser.

A change that an edit request cannot carry reloads the whole layout
instead. That covers an instance, a path, a text, a polygon with holes, a
new or deleted cell, and a shape on a layer the deck does not map.

In the GUI, put this file in KLayout's `pymacros` folder (or run
`klayout -rm gpurify_live.py`). It adds three entries to the Tools menu:
"GPurify: check view", "GPurify: check all", and a "GPurify: live" toggle
that checks the visible area after each edit. Set GPURIFY (the binary,
default `gpurify`) and GPURIFY_DECK (a deck path or a shipped deck name,
default `sky130`) in the environment.

In batch mode, the macro checks one file and writes a marker database:

    klayout -b -rd deck=asap7 -rd layout=cell.gds -rd out=cell.lyrdb \
        -r gpurify_live.py

The protocol is docs/src/reference/serve.md. How to use the macro is
docs/src/how-to/check-live-in-klayout.md.
"""

import collections
import json
import os
import subprocess
import tempfile

import pya


class ServeError(Exception):
    """A refused request: its code (E48xx) and serve's message."""

    def __init__(self, code, message):
        super().__init__(f"{code}: {message}")
        self.code = code
        self.message = message


class Serve:
    """One `gpurify serve` process: requests in, answers out, one line each."""

    def __init__(self, gpurify, deck, threads=None, cwd=None):
        argv = [gpurify, "serve", "--deck", deck]
        if threads:
            argv += ["--threads", str(threads)]
        self.proc = subprocess.Popen(
            argv, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
            stderr=subprocess.PIPE, text=True, bufsize=1, cwd=cwd)
        self.next_id = 0
        self.last = ""
        self.ready = self._read()

    def ask(self, op, **fields):
        """Sends one request and returns its answer; raises ServeError on a refusal."""
        self.next_id += 1
        line = json.dumps(dict(id=self.next_id, op=op, **fields), separators=(",", ":"))
        self.proc.stdin.write(line + "\n")
        self.proc.stdin.flush()
        answer = self._read()
        if not answer.get("ok"):
            raise ServeError(answer.get("code", "?"), answer.get("error", ""))
        assert answer.get("id") == self.next_id, answer
        return answer

    def close(self):
        """Asks serve to stop and waits for it."""
        if self.proc.poll() is None:
            try:
                self.ask("shutdown")
            except (ServeError, OSError):
                pass
            self.proc.stdin.close()
            self.proc.wait(timeout=10)

    def _read(self):
        line = self.proc.stdout.readline()
        if not line:
            raise ServeError("exit", self.proc.stderr.read().strip())
        self.last = line
        return json.loads(line)


def canonical(points):
    """The ring from its least vertex, counter-clockwise, as serve matches rings."""
    n = len(points)
    least = min(range(n), key=lambda k: points[k])
    area = sum(points[k][0] * points[(k + 1) % n][1] - points[(k + 1) % n][0] * points[k][1] for k in range(n))
    step = 1 if area >= 0 else -1
    return tuple(points[(least + step * k) % n] for k in range(n))


def snapshot(layout):
    """Per cell: a multiset of its plain shapes as (layer, datatype, ring),
    and a list of everything an edit request cannot carry."""
    cells = {}
    for cell in layout.each_cell():
        shapes = collections.Counter()
        other = []
        for li in layout.layer_indexes():
            info = layout.get_info(li)
            for shape in cell.shapes(li).each():
                if shape.is_box() or (shape.is_polygon() and shape.polygon.holes() == 0):
                    ring = canonical([(p.x, p.y) for p in shape.polygon.each_point_hull()])
                    shapes[(info.layer, info.datatype, ring)] += 1
                else:
                    other.append((info.layer, info.datatype, str(shape)))
        for inst in cell.each_inst():
            other.append((layout.cell(inst.cell_index).name, str(inst.cell_inst)))
        cells[cell.name] = (shapes, sorted(other))
    return cells


def shape_json(key):
    layer, datatype, ring = key
    return {"layer": [layer, datatype], "points": [list(p) for p in ring]}


class Live:
    """A layout kept in step with one serve process."""

    def __init__(self, layout, serve, path=None):
        self.layout = layout
        self.serve = serve
        self.path = path or os.path.join(tempfile.mkdtemp(prefix="gpurify-live-"), "live.gds")
        self.held = None
        self.syncs = []

    def sync(self):
        """Sends serve what changed since the last sync: edits, or one reload."""
        now = snapshot(self.layout)
        edits = self._edits(now)
        if edits is None:
            self.layout.write(self.path)
            self.serve.ask("load", layout=self.path)
            self.syncs.append("load")
        else:
            try:
                for cell, add, remove in edits:
                    self.serve.ask("edit", cell=cell, add=add, remove=remove)
                    self.syncs.append("edit")
            except ServeError:
                # A layer the deck does not map, say: start again from the file.
                self.held = None
                return self.sync()
        self.held = now

    def check(self, window=None):
        """Syncs, checks (DRC, within `window` in database units if given)
        and returns the check's answer and the findings."""
        self.sync()
        fields = {"domain": "drc"}
        if window is not None:
            fields["window"] = window
        answer = self.serve.ask("check", **fields)
        return answer, self.serve.ask("results")["findings"]

    def _edits(self, now):
        if self.held is None or set(now) != set(self.held):
            return None
        edits = []
        for name, (shapes, other) in now.items():
            was_shapes, was_other = self.held[name]
            if other != was_other:
                return None
            add = [shape_json(k) for k, n in (shapes - was_shapes).items() for _ in range(n)]
            remove = [shape_json(k) for k, n in (was_shapes - shapes).items() for _ in range(n)]
            if add or remove:
                edits.append((name, add, remove))
        return edits


def mark(rdb, findings, dbu, top):
    """The findings as marker-browser items, one category per rule."""
    cell = rdb.create_cell(top)
    categories = {}
    for f in findings:
        rule = f["rule"]
        if rule not in categories:
            categories[rule] = rdb.create_category(rule)
        x0, y0, x1, y1 = f["box"]
        item = rdb.create_item(cell.rdb_id(), categories[rule].rdb_id())
        item.add_value(pya.DBox(x0 * dbu, y0 * dbu, x1 * dbu, y1 * dbu))
        item.add_value(f"{f['severity']} on {f['layer']}")
    return len(findings)


def batch(gpurify, deck, layout_path, out):
    """Checks one file and writes its findings as a marker database."""
    layout = pya.Layout()
    layout.read(layout_path)
    serve = Serve(gpurify, deck)
    try:
        _, findings = Live(layout, serve).check()
    finally:
        serve.close()
    rdb = pya.ReportDatabase("GPurify")
    mark(rdb, findings, layout.dbu, layout.top_cell().name)
    rdb.save(out)
    print(json.dumps({"findings": len(findings), "out": out}))


class Gui:
    """The Tools-menu entries and the live toggle for the current view."""

    def __init__(self):
        self.gpurify = os.environ.get("GPURIFY", "gpurify")
        self.deck = os.environ.get("GPURIFY_DECK", "sky130")
        self.lives = {}
        self.rdb_index = None
        self.last_undo = None
        menu = pya.Application.instance().main_window().menu()
        for name, title, on in (("view", "GPurify: check view", lambda: self.run(True)),
                                ("all", "GPurify: check all", lambda: self.run(False))):
            action = pya.Action()
            action.title = title
            action.on_triggered(on)
            menu.insert_item("tools_menu.end", "gpurify_" + name, action)
        self.toggle = pya.Action()
        self.toggle.title = "GPurify: live"
        self.toggle.checkable = True
        menu.insert_item("tools_menu.end", "gpurify_live", self.toggle)
        self.timer = pya.QTimer()
        self.timer.interval = 1000
        self.timer.timeout(self.tick)
        self.timer.start()

    def tick(self):
        """Checks the view again after an edit while the toggle is on."""
        manager = pya.Application.instance().main_window().manager
        manager = manager() if callable(manager) else manager
        undo = manager.transaction_for_undo() if manager else None
        if self.toggle.is_checked() and undo != self.last_undo:
            self.last_undo = undo
            self.run(True)

    def run(self, in_view):
        view = pya.LayoutView.current()
        if view is None or view.active_cellview().layout() is None:
            return
        cv = view.active_cellview()
        layout = cv.layout()
        live = self.lives.get(id(layout))
        if live is None:
            live = Live(layout, Serve(self.gpurify, self.deck))
            self.lives[id(layout)] = live
        window = None
        if in_view:
            # The visible area within the cell's bounds, in database units.
            seen = view.box().to_itype(layout.dbu) & cv.cell.bbox()
            if not seen.empty() and seen.left < seen.right and seen.bottom < seen.top:
                window = [seen.left, seen.bottom, seen.right, seen.top]
        try:
            answer, findings = live.check(window)
        except ServeError as e:
            pya.MessageBox.warning("GPurify", str(e), pya.MessageBox.Ok)
            return
        if self.rdb_index is not None and self.rdb_index < view.num_rdbs():
            view.remove_rdb(self.rdb_index)
        self.rdb_index = view.create_rdb("GPurify live")
        mark(view.rdb(self.rdb_index), findings, layout.dbu, cv.cell.name)
        view.show_rdb(self.rdb_index, view.active_cellview_index())
        state = "passed" if answer["passed"] else f"{len(findings)} findings"
        pya.MainWindow.instance().message(f"GPurify: {state}, {answer['rechecked']} rechecked, {answer['reused']} reused", 5000)


if __name__ == "__main__" or "layout" in globals():
    if "layout" in globals():
        batch(globals().get("gpurify", os.environ.get("GPURIFY", "gpurify")),
              globals().get("deck", os.environ.get("GPURIFY_DECK", "sky130")),
              globals()["layout"], globals().get("out", "gpurify.lyrdb"))
    elif pya.Application.instance().main_window() is not None:
        GPURIFY_LIVE = Gui()
