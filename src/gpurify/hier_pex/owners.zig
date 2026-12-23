//! The layout's placements as instances, the masters they share, and the
//! instance each flat polygon comes from. In: the layout's hierarchy (one
//! root), the flat store, the layers PEX reads. Out: `Owners`.
//!
//! An instance is one element of a placement (an `SREF` is one element,
//! an `AREF` row by row), in file order, of the top's placements and of
//! those in every cell the run looks through. It looks through a cell the
//! layout places once when something below it is placed again: a master
//! of one instance saves nothing, and what repeats is inside. Such a
//! cell's own shapes are the top's.
//!
//! An instance's subtree is drawn into the flat store as one stretch of
//! rows per layer: the flat store numbers a layer's rings frame by frame,
//! a frame's own rings first, then each placement's elements row by row
//! (`HierStore.firstId`, tile/walk.zig). So the store is a sequence of
//! runs, a frame's own rings or a placement's elements, and instance `i`'s
//! rings on a layer are rows `start .. start + each`, found by arithmetic.
//! A master is a cell under one orientation (magnification, reflection,
//! quarter turn): two instances of one master are the same shapes moved,
//! so a net extracted in one is extracted in every other.
//!
//! Nothing is trusted: a layer whose rows are not the hierarchy's count
//! (a derived layer) has its owners found by shape (derived.zig), and on
//! every other every instance's rings must be the representative's moved
//! by the difference of their translations, box for box; otherwise
//! `Mismatch`, and the run goes flat.
//!
//! Six questions:
//! 1. In/out: hierarchy, flat store, read layers → per run and layer its
//!    first row and rows per element; per instance its master and
//!    translation; per master its cell, orientation, representative.
//! 2. How many: instances as many as the placements' elements (10^6 in an
//!    array), masters as many as placed (cell, orientation) pairs, runs at
//!    most the cells and placements of the file, rows per (run, read
//!    layer).
//! 3. How wide: rows and instances `u32` (the flat store's ids), a
//!    translation two `i64`, a master `u32`.
//! 4. Access: `ownerOf` a binary search over one layer's runs; an
//!    instance's rows by arithmetic.
//! 5. Lifetime: one PEX stage, its scratch arena.
//! 6. Parallel: none; read-only once built.
//!
//! Contents:
//! - `pub const top: u32`, `pub const Error = error{ Overflow, Mismatch } || Allocator.Error`
//! - `pub const Span = struct`, `Span.at(s: Span, j: usize) u32`
//! - `pub const Owners = struct`, `Owners.instanceCount`, `Owners.masterCount`,
//!   `Owners.ownerOf(o: *const Owners, k: usize, poly: u32) u32`, `Owners.rowsOf(o: *const Owners, instance: u32, k: usize) Span`
//! - `pub fn ownersInto(arena: Allocator, hs: *const HierStore, store: *const GeometryStore, layers: []const LayerId, out: *Owners) Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Bbox = geom.Bbox;
const LayerId = geom.LayerId;
const GeometryStore = geom.GeometryStore;
const hier = geom.hier;
const HierStore = hier.HierStore;
const CellId = hier.CellId;
const Place = hier.Place;
const derived = @import("derived.zig");

/// The owner of a polygon the top cell, or a cell looked through, draws
/// itself.
pub const top: u32 = std.math.maxInt(u32);

/// `Overflow`: a placement leaves the coordinate domain, or the instances
/// pass `u32`. `Mismatch`: the flat store is not the hierarchy flattened
/// as the module doc says.
pub const Error = error{ Overflow, Mismatch } || Allocator.Error;

/// One instance's rows on one read layer: `len` from `start`, or `list`'s
/// on a layer whose owners were found by shape.
pub const Span = struct {
    start: u32,
    len: u32,
    list: ?[]const u32 = null,

    /// Row `j` of the span, in the order every instance of the master has.
    pub fn at(s: Span, j: usize) u32 {
        assert(j < s.len);
        return if (s.list) |l| l[j] else s.start + @as(u32, @intCast(j));
    }
};

/// The instances and masters of one layout (module doc). Every slice is
/// in the arena `ownersInto` was given.
pub const Owners = struct {
    /// The layers PEX reads, ascending; `k` below is a position in it.
    layers: []const LayerId = &.{},
    /// Per read layer, its owners found by shape; null: by arithmetic from
    /// the columns below. Empty: every layer by arithmetic.
    found: []?derived.Found = &.{},
    /// Per run `r` and read layer `k`, at `r * layers.len + k`: the flat
    /// row of its first ring, and rings per element (all of them, for a
    /// frame's own).
    run_start: []u32 = &.{},
    run_each: []u32 = &.{},
    /// Per run, its first instance; one more entry at the end. A frame's
    /// own rings are a run of no instance.
    run_first: []u32 = &.{},
    /// Per instance: its master and its translation.
    inst_master: []u32 = &.{},
    inst_dx: []i64 = &.{},
    inst_dy: []i64 = &.{},
    /// Per master: its cell, its placement without translation, its
    /// representative (its first instance) and its instance count.
    master_cell: []CellId = &.{},
    master_orient: []Place = &.{},
    master_rep: []u32 = &.{},
    master_count: []u32 = &.{},

    pub fn instanceCount(o: *const Owners) u32 {
        return @intCast(o.inst_master.len);
    }

    pub fn masterCount(o: *const Owners) u32 {
        return @intCast(o.master_rep.len);
    }

    /// The instance whose subtree draws flat row `poly` of read layer
    /// `k`, or `top`. Asserts the row is on that layer's run.
    pub fn ownerOf(o: *const Owners, k: usize, poly: u32) u32 {
        const n = o.layers.len;
        assert(k < n);
        if (o.foundOn(k)) |f| return f.owner[poly - f.base];
        const runs = o.run_first.len - 1;
        // The last run starting at or before `poly`: later ones with no
        // ring on the layer start where the next one does.
        var lo: usize = 0;
        var hi: usize = runs;
        while (lo < hi) {
            const mid = (lo + hi) / 2;
            if (o.run_start[mid * n + k] <= poly) lo = mid + 1 else hi = mid;
        }
        assert(lo > 0);
        const r = lo - 1;
        const each = o.run_each[r * n + k];
        assert(each > 0);
        const element = (poly - o.run_start[r * n + k]) / each;
        if (o.run_first[r] == o.run_first[r + 1]) {
            assert(element == 0);
            return top;
        }
        assert(o.run_first[r] + element < o.run_first[r + 1]);
        return o.run_first[r] + element;
    }

    /// Instance `instance`'s rows on read layer `k`.
    pub fn rowsOf(o: *const Owners, instance: u32, k: usize) Span {
        const n = o.layers.len;
        assert(k < n and instance < o.instanceCount());
        if (o.foundOn(k)) |f| {
            const rows = f.rows[f.at[instance]..f.at[instance + 1]];
            return .{ .start = 0, .len = @intCast(rows.len), .list = rows };
        }
        const r = runOf(o, instance);
        const each = o.run_each[r * n + k];
        const start = o.run_start[r * n + k] + (instance - o.run_first[r]) * each;
        return .{ .start = start, .len = each };
    }

    // ---- private ----

    fn foundOn(o: *const Owners, k: usize) ?*const derived.Found {
        if (o.found.len == 0) return null;
        assert(o.found.len == o.layers.len);
        return if (o.found[k]) |*f| f else null;
    }

    fn runOf(o: *const Owners, instance: u32) usize {
        const at = std.sort.upperBound(u32, o.run_first, instance, orderU32);
        assert(at > 0 and at < o.run_first.len);
        return at - 1;
    }
};

/// What makes two placements one master.
const Key = struct { cell: CellId, mag: i64, flip: bool, quadrant: u2 };

/// One run of the flat store: placement `ref`'s elements, or, for `own`,
/// the rings `cell` draws itself. `frame` places the cell holding it.
const Run = struct { cell: CellId, ref: u32, frame: Place };
const own: u32 = std.math.maxInt(u32);

/// The instances under `hs`'s one root, their masters and the rows they own
/// on `layers` (ascending) into `out`, then every
/// instance checked against its representative (module doc). Asserts
/// `hs` has one root.
pub fn ownersInto(arena: Allocator, hs: *const HierStore, store: *const GeometryStore, layers: []const LayerId, out: *Owners) Error!void {
    assert(hs.roots.items.len == 1);
    for (layers[1..], layers[0..layers.len -| 1]) |b, a| assert(@backingInt(a) < @backingInt(b));
    const root = hs.roots.items[0];
    const n = layers.len;
    out.* = .{ .layers = layers };
    var runs: std.ArrayList(Run) = .empty;
    try runsInto(arena, hs, root, &runs);
    out.run_start = try arena.alloc(u32, runs.items.len * n);
    out.run_each = try arena.alloc(u32, runs.items.len * n);
    try instancesInto(arena, hs, runs.items, out);
    out.found = try arena.alloc(?derived.Found, n);
    @memset(out.found, null);
    var placed: derived.Placed = .{ .master = out.inst_master, .dx = out.inst_dx, .dy = out.inst_dy, .rep = out.master_rep, .rep_box = &.{} };
    for (layers, 0..) |layer, k| {
        const rows = store.polysOnLayer(layer);
        const row = hs.layerRow(root, layer);
        const total: u32 = if (row) |r| hs.layer_flat.items[r] else 0;
        if (rows.len() != total or (total > 0 and rows.start != hs.firstId(layer))) {
            if (placed.rep_box.len == 0) placed.rep_box = try repBoxes(arena, hs, out);
            out.found[k] = .{};
            try derived.foundInto(arena, store, layer, placed, &out.found[k].?);
            continue;
        }
        var next = rows.start;
        for (runs.items, 0..) |run, r| {
            const at = hs.layerRow(run.cell, layer);
            const each: u32 = if (at) |c| (if (run.ref == own) hs.layer_own.items[c].end - hs.layer_own.items[c].start else hs.layer_flat.items[c]) else 0;
            out.run_start[r * n + k] = next;
            out.run_each[r * n + k] = each;
            next += each * if (run.ref == own) 1 else hs.ref_rows.items[run.ref] * hs.ref_cols.items[run.ref];
        }
        if (next != rows.end) return error.Mismatch;
    }
    try checkMoved(store, out);
}

// ---- private ----

/// The flat store's runs in its order (module doc): a frame's own rings,
/// then its placements, each a run or, looked through, a frame.
fn runsInto(arena: Allocator, hs: *const HierStore, root: CellId, out: *std.ArrayList(Run)) Error!void {
    // Whether a cell's subtree places some cell the layout places again;
    // `topo` lists a cell after every cell it places.
    const repeats = try arena.alloc(bool, hs.cellCount());
    for (hs.topo.items) |cell| {
        const refs = hs.refs(cell);
        repeats[@backingInt(cell)] = for (hs.ref_child.items[refs.start..refs.end]) |child| {
            if (hs.instances.items[@backingInt(child)] > 1 or repeats[@backingInt(child)]) break true;
        } else false;
    }
    const Frame = struct { place: Place, next: u32, end: u32 };
    var open: std.ArrayList(Frame) = .empty;
    try out.append(arena, .{ .cell = root, .ref = own, .frame = .identity });
    try open.append(arena, .{ .place = .identity, .next = hs.refs(root).start, .end = hs.refs(root).end });
    while (open.items.len > 0) {
        const f = &open.items[open.items.len - 1];
        if (f.next == f.end) {
            _ = open.pop();
            continue;
        }
        const ref = f.next;
        const place = f.place;
        f.next += 1;
        const child = hs.ref_child.items[ref];
        if (hs.instances.items[@backingInt(child)] > 1 or !repeats[@backingInt(child)]) {
            try out.append(arena, .{ .cell = child, .ref = ref, .frame = place });
            continue;
        }
        const inner = place.compose(hs.elementPlace(ref, 0, 0)) orelse return error.Overflow;
        try out.append(arena, .{ .cell = child, .ref = own, .frame = inner });
        try open.append(arena, .{ .place = inner, .next = hs.refs(child).start, .end = hs.refs(child).end });
        // Placed once, so on the stack once.
        assert(open.items.len <= hs.cellCount());
    }
    assert(out.items.len <= hs.cellCount() + hs.ref_child.items.len);
}

/// Every element of the runs that are placements, its master found or
/// added in order of first placement.
fn instancesInto(arena: Allocator, hs: *const HierStore, runs: []const Run, out: *Owners) Error!void {
    var count: u64 = 0;
    for (runs) |run| if (run.ref != own) {
        count += @as(u64, hs.ref_rows.items[run.ref]) * hs.ref_cols.items[run.ref];
    };
    if (count >= std.math.maxInt(u32)) return error.Overflow;
    out.run_first = try arena.alloc(u32, runs.len + 1);
    out.inst_master = try arena.alloc(u32, @intCast(count));
    out.inst_dx = try arena.alloc(i64, @intCast(count));
    out.inst_dy = try arena.alloc(i64, @intCast(count));
    var masters: std.AutoArrayHashMapUnmanaged(Key, u32) = .empty;
    var cells: std.ArrayList(CellId) = .empty;
    var orient: std.ArrayList(Place) = .empty;
    var rep: std.ArrayList(u32) = .empty;
    var per: std.ArrayList(u32) = .empty;
    var i: u32 = 0;
    for (runs, 0..) |run, r| {
        const ref = run.ref;
        out.run_first[r] = i;
        if (ref == own) continue;
        const rows = hs.ref_rows.items[ref];
        const cols = hs.ref_cols.items[ref];
        for (0..rows) |row| for (0..cols) |col| {
            const p = run.frame.compose(hs.elementPlace(ref, @intCast(row), @intCast(col))) orelse return error.Overflow;
            // A placed corner past the domain: the flattener refused it.
            if (p.applyBox(.{ .xlo = 0, .ylo = 0, .xhi = 1, .yhi = 1 }) == null) return error.Overflow;
            const key: Key = .{ .cell = hs.ref_child.items[ref], .mag = p.mag, .flip = p.flip, .quadrant = p.quadrant };
            const got = try masters.getOrPut(arena, key);
            if (!got.found_existing) {
                got.value_ptr.* = @intCast(cells.items.len);
                try cells.append(arena, key.cell);
                try orient.append(arena, p.orientation());
                try rep.append(arena, i);
                try per.append(arena, 0);
            }
            out.inst_master[i] = got.value_ptr.*;
            out.inst_dx[i] = p.dx;
            out.inst_dy[i] = p.dy;
            per.items[got.value_ptr.*] += 1;
            i += 1;
        };
    }
    out.run_first[runs.len] = i;
    assert(i == count);
    out.master_cell = cells.items;
    out.master_orient = orient.items;
    out.master_rep = rep.items;
    out.master_count = per.items;
}

/// The box each master's representative fills on every drawn layer.
fn repBoxes(arena: Allocator, hs: *const HierStore, o: *const Owners) Error![]const ?Bbox {
    const out = try arena.alloc(?Bbox, o.master_cell.len);
    for (out, o.master_cell, o.master_orient, o.master_rep) |*box, cell, orient, rep| {
        const rows = hs.layerRows(cell);
        var whole: ?Bbox = null;
        for (hs.layer_box.items[rows.start..rows.end]) |b| whole = if (whole) |w| w.merge(b) else b;
        var place = orient;
        place.dx = o.inst_dx[rep];
        place.dy = o.inst_dy[rep];
        box.* = if (whole) |w| place.applyBox(w) orelse return error.Overflow else null;
    }
    assert(out.len == o.master_rep.len);
    return out;
}

/// `Mismatch` unless every instance's rows on every drawn read layer are its
/// representative's boxes moved by the difference of their translations.
fn checkMoved(store: *const GeometryStore, o: *const Owners) Error!void {
    for (0..o.instanceCount()) |i_| {
        const i: u32 = @intCast(i_);
        const rep = o.master_rep[o.inst_master[i]];
        if (rep == i) continue;
        const dx = std.math.sub(i64, o.inst_dx[i], o.inst_dx[rep]) catch return error.Overflow;
        const dy = std.math.sub(i64, o.inst_dy[i], o.inst_dy[rep]) catch return error.Overflow;
        for (0..o.layers.len) |k| {
            // Found by shape: moved rings already.
            if (o.foundOn(k) != null) continue;
            const mine = o.rowsOf(i, k);
            const theirs = o.rowsOf(rep, k);
            if (mine.len != theirs.len) return error.Mismatch;
            for (0..mine.len) |j| {
                const want = store.polyBbox(@fromBackingInt(theirs.at(j)));
                const got = store.polyBbox(@fromBackingInt(mine.at(j)));
                if (!std.meta.eql(got, moved(want, dx, dy) orelse return error.Overflow)) return error.Mismatch;
            }
        }
    }
}

fn moved(b: Bbox, dx: i64, dy: i64) ?Bbox {
    return .{
        .xlo = std.math.add(i64, b.xlo, dx) catch return null,
        .ylo = std.math.add(i64, b.ylo, dy) catch return null,
        .xhi = std.math.add(i64, b.xhi, dx) catch return null,
        .yhi = std.math.add(i64, b.yhi, dy) catch return null,
    };
}

fn orderU32(a: u32, b: u32) std.math.Order {
    return std.math.order(a, b);
}
