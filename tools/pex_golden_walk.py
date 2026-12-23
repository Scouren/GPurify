"""Checks the PEX goldens' capacitances against a walk over the drawing.

Usage: klayout -b -r tools/pex_golden_walk.py [-rd tree=<checkout>]

For every tests/golden/pex/*.spef of the tree (the one this file is in when
none is named), reads the cell of the same name from tests/fixtures/pex and
the `pex` rows of tests/fixtures/params.deck, prices each net's ground
capacitance and each coupling, and compares them with the file's. Prints one
line a cell and the values that differ; exits 1 when any does.

The prices are the closed forms of docs/src/reference/pex/capacitance.md
(PEX-001 to PEX-003), written here apart from the Zig and applied another
way: the drawing is cut at every edge into a grid, and from each piece of a
side the walk goes outward cell by cell. KLayout's Python alone; no NumPy.
It reads the corpus deck's conductors only, on right-angled drawings; a cell
it cannot price fails.
"""

import math
import os
import re
import sys
from bisect import bisect_left

import pya

CONDUCTORS = [("poly", 3), ("li", 5), ("met1", 7), ("met2", 9)]
CUTS = [(4, 0, 1), (6, 1, 2), (8, 2, 3)]
EPS0 = 8.8541878128  # aF/um, CODATA 2018
HALO = 10  # the corpus deck's coupling_halo: thicknesses
EXACT = 3e-6  # fF: SPEF prints six decimals

exp = math.exp


def alone(d, t):
    return 1.4 * (t / d) ** 0.222


def over_plane(s, h, t):
    return 0.593 * exp(-2.45 * h / s) + 1.29 * (s / (s + 27.6 * h)) ** 0.219 * (t / h) ** 0.0927


def between_planes(s, h, t):
    return 1.04 * (s / (s + 2.1 * h)) ** 0.694 * (t / h) ** 0.153


def facing_over_plane(s, h, t, w):
    return t / s * exp(-0.0546 * s / h) + 1.3 * w / (w + 5.33 * s) + 0.868 * (w / (w + s)) ** 0.235 * exp(-0.644 * s / h)


def facing_between(s, h, t, w):
    return t / s * exp(-((1.02 * s / (t + 2 * h)) ** 2)) + 1.54 * (w / (w + s)) ** 0.364 * exp(-1.38 * s / h)


def landed(x, h):
    return 2 / math.pi * math.atan(x / h)


FAR = 1e9


def price(boxes, rows):
    """Boxes `(net, layer, xlo, ylo, xhi, yhi)`, um: {(net,): ground C, (a, b): coupling}, aF."""
    out = {}

    def add(a, b, v):
        if a != b:
            key = (a,) if b is None else (min(a, b), max(a, b))
            out[key] = out.get(key, 0) + v

    xs = sorted({v for b in boxes for v in (b[2], b[4])})
    ys = sorted({v for b in boxes for v in (b[3], b[5])})
    nx, ny = len(xs) - 1, len(ys) - 1
    grid = [[[None] * ny for _ in range(nx)] for _ in rows]
    for net, layer, x0, y0, x1, y1 in boxes:
        for i in range(bisect_left(xs, x0), bisect_left(xs, x1)):
            for j in range(bisect_left(ys, y0), bisect_left(ys, y1)):
                grid[layer][i][j] = net
    for i in range(nx):
        for j in range(ny):
            area = (xs[i + 1] - xs[i]) * (ys[j + 1] - ys[j])
            stack = [l for l in range(len(rows)) if grid[l][i][j] is not None]
            for l, above in zip(stack, stack[1:] + [None]):
                r, net = rows[l], grid[l][i][j]
                if l == stack[0]:
                    add(net, None, r["area"] * area)
                if above is not None:
                    add(net, grid[above][i][j], EPS0 * r["k"] * area / (rows[above]["h"] - r["h"] - r["t"]))
    wide = [widths(grid[l], xs, ys) for l in range(len(rows))]
    for l, r in enumerate(rows):
        if r["fringe"] == 0:
            raise ValueError("a layer without a fringe_cap couples as plates, which this walk does not price")
        for turned in (False, True):
            a, b = (ys, xs) if turned else (xs, ys)
            for j in range(len(b) - 1):
                lines = [[g[j][i] if turned else g[i][j] for i in range(len(a) - 1)] for g in grid]
                for i, net in enumerate(lines[l]):
                    if net is None:
                        continue
                    w = min(wide[l][(j, i) if turned else (i, j)], HALO * r["t"])
                    for step in (1, -1):
                        side(lines, a, l, i, step, w, b[j + 1] - b[j], rows, add)
    return out


def side(lines, at, l, i, step, w, run, rows, add):
    """One piece of a side of layer `l`: out from cell `i` to the neighbour or the reach."""
    r, mine, line = rows[l], lines[l][i], lines[l]
    k, h, t = EPS0 * r["k"] * run, r["h"], r["t"]
    ratio = r["fringe"] / (EPS0 * r["k"] * alone(h, t))
    edge, reach = at[i + 1] if step == 1 else at[i], HALO * t
    q = i + step
    if 0 <= q < len(line) and line[q] is not None:
        return
    x, other, parts = 0.0, None, []
    while 0 <= q < len(line) and x < reach:
        if line[q] is not None:
            other = line[q]
            break
        end = min((at[q + 1] - edge) * step if step == 1 else edge - at[q], reach)
        under = next((m for m in range(l - 1, -1, -1) if lines[m][q] is not None), None)
        over = next((m for m in range(l + 1, len(rows)) if lines[m][q] is not None), None)
        parts.append((x, end, q, under, over))
        x, q = end, q + step
    s = x if other is not None else FAR
    counts = min(1.0, 10 * (1 - s / reach)) if other is not None else 1.0
    if other is None:
        parts.append((x, FAR, None, None, None))
    for x0, x1, q, under, over in parts:
        down = h if under is None else h - rows[under]["h"] - rows[under]["t"]
        up = None if over is None else rows[over]["h"] - h - t

        def share(form, d):
            whole = [min(form(gap, d, t), ratio * alone(d, t)) for gap in (s, FAR)]
            return k * (landed(x1, d) - landed(x0, d)) * (counts * whole[0] / landed(s, d) + (1 - counts) * whole[1])

        form = over_plane if up is None else between_planes
        add(mine, None if under is None else lines[under][q], share(form, down))
        if up is not None:
            add(mine, lines[over][q], share(form, up))
        if other is not None:
            wall = facing_over_plane(s, down, t, w) if up is None else (facing_between(s, down, t, w) + facing_between(s, up, t, w)) / 2
            add(mine, other, counts * k * wall * (x1 - x0) / s / 2)
    if other is not None:  # what the fade leaves lands past the neighbour, on the ground
        add(mine, None, (1 - counts) * k * min(over_plane(FAR, h, t), ratio * alone(h, t)) * (1 - landed(s, h)))


def widths(cells, xs, ys):
    """Each cell's shape as the rectangle of its area and perimeter: the shorter side."""
    out = {}
    for i, column in enumerate(cells):
        for j, net in enumerate(column):
            if net is None or (i, j) in out:
                continue
            todo, seen, area, rim = [(i, j)], {(i, j)}, 0.0, 0.0
            while todo:
                a, b = todo.pop()
                dx, dy = xs[a + 1] - xs[a], ys[b + 1] - ys[b]
                area += dx * dy
                for c, d, edge in ((a + 1, b, dy), (a - 1, b, dy), (a, b + 1, dx), (a, b - 1, dx)):
                    if 0 <= c < len(cells) and 0 <= d < len(column) and cells[c][d] == net:
                        if (c, d) not in seen:
                            seen.add((c, d))
                            todo.append((c, d))
                    else:
                        rim += edge
            half = rim / 2
            shorter = (half - math.sqrt(max(half * half - 4 * area, 0))) / 2
            out.update(dict.fromkeys(seen, shorter))
    return out


def drawing(path):
    """The cell's boxes, um, and its nets' names; a net without a label is `?n`."""
    layout = pya.Layout()
    layout.read(path)
    top, dbu = layout.top_cell(), layout.dbu
    region = lambda number: pya.Region(top.begin_shapes_rec(layout.layer(number, 0))).merged()
    shapes = [(l, p) for l, (_, number) in enumerate(CONDUCTORS) for p in region(number).each()]
    net = list(range(len(shapes)))
    for number, low, high in CUTS:
        for cut in region(number).each():
            met = {net[i] for i, (l, p) in enumerate(shapes) if l in (low, high) and not pya.Region(p).interacting(pya.Region(cut)).is_empty()}
            net = [min(met) if n in met else n for n in net]
    names = {n: f"?{n}" for n in net}
    for l, (_, number) in enumerate(CONDUCTORS):
        for purpose in (5, 0):
            it = top.begin_shapes_rec(layout.layer(number, purpose))
            while not it.at_end():
                if it.shape().is_text():
                    text = it.shape().text.transformed(it.trans())
                    for i, (m, p) in enumerate(shapes):
                        if m == l and p.inside(pya.Point(text.x, text.y)):
                            names[net[i]] = text.string
                it.next()
    boxes = []
    for i, (l, p) in enumerate(shapes):
        for piece in pya.Region(p).decompose_trapezoids_to_region().each():
            if not piece.is_box():
                raise ValueError("a slanted edge")
            b = piece.bbox()
            boxes.append((net[i], l, *(round(v * dbu, 6) for v in (b.left, b.bottom, b.right, b.top))))
    return boxes, names


def spef(path):
    """The file's capacitances, fF, by the names of their nets; each coupling is written twice."""
    out, inside, net = {}, False, None
    for text in open(path):
        f = text.split()
        if not f:
            continue
        if f[0].startswith("*"):
            inside = f[0] == "*CAP"
            net = f[1] if f[0] == "*D_NET" else net
        elif inside:
            ends = tuple(sorted({n.split(":")[0] for n in [net] + f[1:-1]}))
            out[ends] = out.get(ends, 0) + float(f[-1]) / len(ends)
    return out


def main(tree):
    rows = {}
    for text in open(os.path.join(tree, "tests/fixtures/params.deck")):
        f = text.split()
        if f and f[0] == "pex":
            v = {key: float(re.match(r"[-\d.e]+", value)[0]) for key, value in zip(f[2::2], f[3::2])}
            rows[f[1]] = {"t": v["thickness"] / 1000, "h": v["height"] / 1000, "k": v["dielectric"], "area": v["area_cap"], "fringe": v["fringe_cap"]}
    folder, bad = os.path.join(tree, "tests/golden/pex"), 0
    cells = sorted(f[:-5] for f in os.listdir(folder) if f.endswith(".spef"))
    for cell in cells:
        boxes, names = drawing(os.path.join(tree, "tests/fixtures/pex", cell + ".gds"))
        want = {}
        for nets, v in price(boxes, [rows[name] for name, _ in CONDUCTORS]).items():
            key = tuple(sorted(names[n] for n in nets))
            want[key] = want.get(key, 0) + v / 1000
        got = spef(os.path.join(folder, cell + ".spef"))
        if any(n.startswith("?") for n in names.values()):  # unlabelled nets: the values, in order
            want, got = ({(f"value {i}",): v for i, v in enumerate(sorted(v for v in d.values() if v > 5e-7))} for d in (want, got))
        off = {key: (want.get(key, 0), got.get(key, 0)) for key in {**want, **got}}
        off = {key: v for key, v in off.items() if abs(v[0] - v[1]) > EXACT}
        print(f"{cell}: {len(want)} values, {len(off)} differ")
        for key, v in sorted(off.items()):
            print(f"    {' '.join(key)}: walk {v[0]:.6f} fF, golden {v[1]:.6f} fF")
        bad += len(off) > 0
    print(f"{len(cells)} goldens, {bad} differ")
    return 1 if bad or not cells else 0


status = main(globals().get("tree") or os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
sys.stdout.flush()
os._exit(status)  # KLayout reports a SystemExit as an error
