//! One window of a GDSII file: the shapes and root labels whose bounding
//! box touches a box, placed in the roots' frame, read without the rest of
//! the file. In: an `Index` built once by one streamed pass over the file,
//! the file (plain GDSII: a window seeks), the window and the stream
//! layers wanted. Out: a one-cell `Library` of those shapes and labels,
//! each placed as the flattener places it (a mirrored ring keeps vertex 0
//! and reverses the rest), in the flattener's order, so
//! `ingest.layout.layoutInto` reads it as any layout. What a tiled run reads
//! a tile with.
//!
//! Cost model: an index built once, not a pass over the file per window.
//! The index reads the file once, holding one structure's shapes at a
//! time, and keeps per cell an offset and two boxes (72 bytes) and every
//! reference (a `Ref`). A window walks the hierarchy from the roots,
//! skips a placement whose subtree box misses the window (an array's
//! elements by arithmetic on its steps, row by row), and reads each cell it
//! reaches whose own box touches the window once per call: a seek to its
//! `BGNSTR` and a read through its `ENDSTR`. For W windows over a file of B
//! bytes that is B, plus per window the bytes of the cells it reaches,
//! where a pass per window is W * B. A flat file, one cell holding every
//! shape, gains nothing: its cell is read whole for every window; a spatial
//! index of that cell's records would be the next step.
//!
//! Contents:
//! - `pub const Box = struct { lo, hi }`, `Box.empty`, `Box.touches(a: Box, b: Box) bool`
//! - `pub const Index = struct`, `Index.deinit(index: *Index, gpa: Allocator) void`
//! - `pub fn indexInto(gpa: Allocator, file: *std.Io.File.Reader, strings: *StrTable, out: *Index, diag: *Diagnostic) Error!void`
//! - `pub fn readWindow(gpa: Allocator, index: *const Index, file: *std.Io.File.Reader, window: Box, layers: []const [2]u16, strings: *StrTable, out: *Library, diag: *Diagnostic) Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const StrTable = geom.StrTable;
const gds = @import("root.zig");
const Error = gds.Error;
const Diagnostic = gds.Diagnostic;
const Library = gds.Library;
const Xform = gds.Xform;
const rec = @import("records.zig");
const elements = @import("elements.zig");
const stream = @import("stream.zig");
const max_hierarchy_depth = @import("../flat_count.zig").max_hierarchy_depth;

/// A closed axis-aligned box in database units; `empty` holds nothing.
pub const Box = struct {
    lo: [2]i64,
    hi: [2]i64,

    pub const empty: Box = .{ .lo = @splat(std.math.maxInt(i64)), .hi = @splat(std.math.minInt(i64)) };

    /// Whether the two boxes share a point, an edge or a corner included.
    pub fn touches(a: Box, b: Box) bool {
        if (a.isEmpty() or b.isEmpty()) return false;
        return a.lo[0] <= b.hi[0] and b.lo[0] <= a.hi[0] and a.lo[1] <= b.hi[1] and b.lo[1] <= a.hi[1];
    }

    // ---- private ----

    fn isEmpty(b: Box) bool {
        return b.lo[0] > b.hi[0];
    }

    fn add(b: *Box, x: i64, y: i64) void {
        b.lo = .{ @min(b.lo[0], x), @min(b.lo[1], y) };
        b.hi = .{ @max(b.hi[0], x), @max(b.hi[1], y) };
    }

    fn join(a: Box, b: Box) Box {
        if (b.isEmpty()) return a;
        var out = a;
        out.add(b.lo[0], b.lo[1]);
        out.add(b.hi[0], b.hi[1]);
        return out;
    }
};

/// What a window needs of a file, per cell (rows of `lib.cells`).
/// Invariant: `offset`, `own` and `whole` hold one row per cell.
pub const Index = struct {
    /// Every cell, with empty element and text ranges, and every
    /// reference, resolved.
    lib: Library = .{},
    /// The file offset of the cell's `BGNSTR`.
    offset: std.ArrayList(u64) = .empty,
    /// The box of the cell's own shapes and texts, in its own frame.
    own: std.ArrayList(Box) = .empty,
    /// The box of everything the cell places, its own included.
    whole: std.ArrayList(Box) = .empty,

    pub fn deinit(index: *Index, gpa: Allocator) void {
        index.lib.deinit(gpa);
        index.offset.deinit(gpa);
        index.own.deinit(gpa);
        index.whole.deinit(gpa);
    }
};

/// A cell's row in `Walk.cache` before it is read.
const unread: u32 = std.math.maxInt(u32);

/// Where the subtree box walk stands on a cell.
const Visit = enum(u8) { unseen, open, done };

/// One `readWindow` call's walk.
const Walk = struct {
    gpa: Allocator,
    index: *const Index,
    file: *std.Io.File.Reader,
    window: Box,
    layers: []const [2]u16,
    strings: *StrTable,
    diag: *Diagnostic,
    out: *Library,
    /// The cells read this call, their shapes in their own frame.
    cache: Library = .{},
    /// Per index cell, its row in `cache`, or `unread`.
    cached: []u32,
    scratch: elements.Scratch = .{},

    fn deinit(w: *Walk) void {
        w.cache.deinit(w.gpa);
        w.scratch.deinit(w.gpa);
        w.gpa.free(w.cached);
    }

    /// Emits `cell`'s own shapes under `at` when they can touch the window,
    /// then the placements of its references that can (module doc).
    fn visit(w: *Walk, cell: u32, at: Xform, root: bool, depth: u32) Error!void {
        assert(depth <= max_hierarchy_depth);
        const whole = placeBox(at, w.index.whole.items[cell]) orelse return error.UnsupportedTransform;
        if (!whole.touches(w.window)) return;
        const own = placeBox(at, w.index.own.items[cell]) orelse return error.UnsupportedTransform;
        if (own.touches(w.window)) try w.emit(try w.load(cell), at, root);
        const c = w.index.lib.cells.get(cell);
        for (c.ref_start..c.ref_end) |i| {
            const r = w.index.lib.refs.get(i);
            const child = w.index.whole.items[r.child];
            if (child.isEmpty()) continue;
            const origin = at.compose(r.element(0, 0)) orelse return error.UnsupportedTransform;
            const base = placeBox(origin, child) orelse return error.UnsupportedTransform;
            const l = at.linear();
            // The steps in the window's frame: element (row, col)'s box is
            // `base` moved by col * cs + row * rs.
            const cs = turn(l, r.col_step);
            const rs = turn(l, r.row_step);
            for (0..r.rows) |row_| {
                const row: i128 = @intCast(row_);
                const off = [2]i128{ row * rs[0], row * rs[1] };
                const xr = steps(base.lo[0] + off[0], base.hi[0] + off[0], cs[0], w.window.lo[0], w.window.hi[0]) orelse continue;
                const yr = steps(base.lo[1] + off[1], base.hi[1] + off[1], cs[1], w.window.lo[1], w.window.hi[1]) orelse continue;
                const lo = @max(0, xr[0], yr[0]);
                const hi = @min(@as(i128, r.cols) - 1, xr[1], yr[1]);
                var col = lo;
                while (col <= hi) : (col += 1) {
                    const placed = at.compose(r.element(@intCast(row_), @intCast(col))) orelse return error.UnsupportedTransform;
                    try w.visit(r.child, placed, false, depth + 1);
                }
            }
        }
    }

    /// `cell`'s row in `cache`, read from the file the first time.
    fn load(w: *Walk, cell: u32) Error!u32 {
        if (w.cached[cell] != unread) return w.cached[cell];
        const offset = w.index.offset.items[cell];
        w.file.seekTo(offset) catch return error.Io;
        var src: stream.Source = .{ .reader = &w.file.interface, .at = @intCast(offset) };
        const r: elements.Reader = .{ .gpa = w.gpa, .src = &src, .strings = w.strings, .diag = w.diag, .lib = &w.cache, .scratch = &w.scratch };
        const first = try src.record(src.at, w.diag);
        if (first.tag != .bgnstr) return error.Io;
        const row: u32 = @intCast(w.cache.cells.len);
        _ = try stream.structure(r, @intCast(offset), first.next);
        if (w.cache.cells.items(.name)[row] != w.index.lib.cells.items(.name)[cell]) return error.Io;
        w.cached[cell] = row;
        return row;
    }

    /// Appends `cache` cell `row`'s shapes (and, for a root, its texts)
    /// that touch the window, placed under `at`.
    fn emit(w: *Walk, row: u32, at: Xform, root: bool) Error!void {
        const c = w.cache.cells.get(row);
        const out = w.out;
        for (c.elem_start..c.elem_end) |e| {
            const elem = w.cache.elems.get(e);
            if (!w.wanted(elem.layer, elem.datatype)) continue;
            const first = out.xs.items.len;
            var box: Box = .empty;
            for (w.cache.xs.items[elem.vert_start..][0..elem.vert_len], w.cache.ys.items[elem.vert_start..][0..elem.vert_len]) |x, y| {
                const p = at.apply(x, y) orelse return error.UnsupportedTransform;
                box.add(p[0], p[1]);
                try out.xs.append(w.gpa, p[0]);
                try out.ys.append(w.gpa, p[1]);
            }
            if (!box.touches(w.window)) {
                out.xs.shrinkRetainingCapacity(first);
                out.ys.shrinkRetainingCapacity(first);
                continue;
            }
            for ([_]i64{ box.lo[0], box.lo[1], box.hi[0], box.hi[1] }) |v| try inDomain(v, w.diag);
            // A mirror turns a ring clockwise: as the flattener, keep
            // vertex 0 (the report point) and reverse the rest.
            if (at.flip) {
                std.mem.reverse(i64, out.xs.items[first + 1 ..]);
                std.mem.reverse(i64, out.ys.items[first + 1 ..]);
            }
            try out.elems.append(w.gpa, .{ .layer = elem.layer, .datatype = elem.datatype, .vert_start = @intCast(first), .vert_len = elem.vert_len });
        }
        if (!root) return;
        for (c.text_start..c.text_end) |t| {
            var text = w.cache.texts.get(t);
            if (!w.wanted(text.layer, text.texttype)) continue;
            const p = at.apply(text.x, text.y) orelse return error.UnsupportedTransform;
            var point: Box = .empty;
            point.add(p[0], p[1]);
            if (!point.touches(w.window)) continue;
            text.x = p[0];
            text.y = p[1];
            try out.texts.append(w.gpa, text);
        }
    }

    fn wanted(w: *const Walk, layer: u16, datatype: u16) bool {
        if (w.layers.len == 0) return true;
        for (w.layers) |pair| if (pair[0] == layer and pair[1] == datatype) return true;
        return false;
    }
};

/// Reads `file` (plain GDSII, from its current position at offset 0)
/// once into `out` (empty on entry): each structure is read whole, its box
/// kept and its shapes dropped. Refuses what `Library.read` refuses, a gzip
/// or OASIS file as `UnknownFormat`, and, from the boxes, a cycle
/// (`CyclicHierarchy`), a chain past `max_hierarchy_depth`
/// (`HierarchyTooDeep`) and a placement past `i64` (`UnsupportedTransform`).
pub fn indexInto(gpa: Allocator, file: *std.Io.File.Reader, strings: *StrTable, out: *Index, diag: *Diagnostic) Error!void {
    assert(out.lib.cells.len == 0 and out.offset.items.len == 0);
    assert(file.interface.buffer.len >= stream.window_bytes);
    const reader = &file.interface;
    const head = reader.peek(stream.gds_header.len) catch |err| return if (err == error.ReadFailed) error.Io else error.UnknownFormat;
    if (!std.mem.eql(u8, head, &stream.gds_header)) return error.UnknownFormat;
    var scratch: elements.Scratch = .{};
    defer scratch.deinit(gpa);
    var src: stream.Source = .{ .reader = reader };
    const lib = &out.lib;
    const r: elements.Reader = .{ .gpa = gpa, .src = &src, .strings = strings, .diag = diag, .lib = lib, .scratch = &scratch };
    var at: usize = 0;
    while (true) {
        const record = try src.record(at, diag);
        if (record.tag == .endlib) break;
        if (try stream.libraryRecord(lib, record, at, diag)) {
            at = record.next;
            continue;
        }
        switch (record.tag) {
            .bgnstr => {
                const cell = lib.cells.len;
                const start = at;
                const kept = .{ lib.elems.len, lib.texts.len, lib.xs.items.len };
                at = try stream.structure(r, start, record.next);
                try out.offset.append(gpa, start);
                try out.own.append(gpa, ownBox(lib, cell));
                // The shapes are read again per window; only the box stays.
                lib.elems.shrinkRetainingCapacity(kept[0]);
                lib.texts.shrinkRetainingCapacity(kept[1]);
                lib.xs.shrinkRetainingCapacity(kept[2]);
                lib.ys.shrinkRetainingCapacity(kept[2]);
                const c = lib.cells.slice();
                c.items(.elem_end)[cell] = c.items(.elem_start)[cell];
                c.items(.text_end)[cell] = c.items(.text_start)[cell];
            },
            .node => at = try src.skipElement(record.next, diag),
            // else: an element or a structure's record outside a structure
            else => return rec.unsupported(diag, record.tag, at),
        }
    }
    _ = reader.discardRemaining() catch return error.Io;
    try lib.resolve(gpa, .refuse, diag);
    try out.whole.appendNTimes(gpa, .empty, lib.cells.len);
    const state = try gpa.alloc(Visit, lib.cells.len);
    defer gpa.free(state);
    @memset(state, .unseen);
    for (0..lib.cells.len) |cell| try subtreeBox(out, state, @intCast(cell), 0, diag);
    assert(out.offset.items.len == lib.cells.len and out.own.items.len == lib.cells.len);
}

/// Appends to `out` (empty on entry) one cell, named as the first root,
/// holding every shape of a stream pair in `layers` (every pair when it is
/// empty) whose placed bounding box touches `window`, and every root
/// `TEXT` on such a pair whose point lies in it, placed and ordered as
/// `ingest.layout.flattenInto` places and orders them. `index` is
/// `indexInto`'s of the same `file`, unchanged since: a structure no
/// longer where the index says is `Io`. Refuses a placement past `i64`
/// (`UnsupportedTransform`) and a placed vertex in the window past
/// `geom.max_abs_dbu` (`CoordinateOutOfRange`).
pub fn readWindow(gpa: Allocator, index: *const Index, file: *std.Io.File.Reader, window: Box, layers: []const [2]u16, strings: *StrTable, out: *Library, diag: *Diagnostic) Error!void {
    assert(out.cells.len == 0 and out.elems.len == 0);
    assert(file.interface.buffer.len >= stream.window_bytes);
    const cells = index.lib.cells.slice();
    var w: Walk = .{ .gpa = gpa, .index = index, .file = file, .window = window, .layers = layers, .strings = strings, .diag = diag, .out = out, .cached = try gpa.alloc(u32, cells.len) };
    defer w.deinit();
    @memset(w.cached, unread);
    // A root is a structure no reference names; each is placed at the origin.
    const named = try gpa.alloc(bool, cells.len);
    defer gpa.free(named);
    @memset(named, false);
    for (index.lib.refs.items(.child)) |child| named[child] = true;
    const first_root = std.mem.findScalar(bool, named, false) orelse return;
    out.metres_per_dbu = index.lib.metres_per_dbu;
    try out.cells.append(gpa, .{ .name = cells.items(.name)[first_root], .elem_start = 0, .elem_end = 0, .ref_start = 0, .ref_end = 0, .text_start = 0, .text_end = 0 });
    for (named, 0..) |is_named, cell| if (!is_named) try w.visit(@intCast(cell), .identity, true, 0);
    out.cells.items(.elem_end)[0] = @intCast(out.elems.len);
    out.cells.items(.text_end)[0] = @intCast(out.texts.len);
    assert(out.xs.items.len == out.ys.items.len);
}

// ---- private ----

/// The box of `lib` cell `cell`'s own elements and texts.
fn ownBox(lib: *const Library, cell: usize) Box {
    const c = lib.cells.get(cell);
    var box: Box = .empty;
    const elems = lib.elems.slice();
    for (c.elem_start..c.elem_end) |e| {
        const start = elems.items(.vert_start)[e];
        const len = elems.items(.vert_len)[e];
        for (lib.xs.items[start..][0..len], lib.ys.items[start..][0..len]) |x, y| box.add(x, y);
    }
    const texts = lib.texts.slice();
    for (c.text_start..c.text_end) |t| box.add(texts.items(.x)[t], texts.items(.y)[t]);
    return box;
}

/// Fills `out.whole[cell]` from its own box and its references' placed
/// subtree boxes, children first.
fn subtreeBox(out: *Index, state: []Visit, cell: u32, depth: u32, diag: *Diagnostic) Error!void {
    const name = out.lib.cells.items(.name)[cell];
    switch (state[cell]) {
        .done => return,
        .open => {
            diag.cell = name;
            return error.CyclicHierarchy;
        },
        .unseen => {},
    }
    if (depth > max_hierarchy_depth) {
        diag.cell = name;
        return error.HierarchyTooDeep;
    }
    state[cell] = .open;
    var box = out.own.items[cell];
    const c = out.lib.cells.get(cell);
    for (c.ref_start..c.ref_end) |i| {
        const r = out.lib.refs.get(i);
        try subtreeBox(out, state, r.child, depth + 1, diag);
        // Placement is affine in (row, col): the corners bound the array.
        for ([2]u32{ 0, r.rows - 1 }) |row| for ([2]u32{ 0, r.cols - 1 }) |col| {
            box = box.join(placeBox(r.element(row, col), out.whole.items[r.child]) orelse return error.UnsupportedTransform);
        };
    }
    out.whole.items[cell] = box;
    state[cell] = .done;
}

/// `b` under `x`: its four corners placed, bounded; null past `i64`.
fn placeBox(x: Xform, b: Box) ?Box {
    if (b.isEmpty()) return .empty;
    var out: Box = .empty;
    for ([2]i64{ b.lo[0], b.hi[0] }) |px| for ([2]i64{ b.lo[1], b.hi[1] }) |py| {
        const p = x.apply(px, py) orelse return null;
        out.add(p[0], p[1]);
    };
    return out;
}

/// The linear part `l` (`Xform.linear`) applied to `v`, in `i128`.
fn turn(l: [4]i64, v: [2]i64) [2]i128 {
    return .{ @as(i128, l[0]) * v[0] + @as(i128, l[1]) * v[1], @as(i128, l[2]) * v[0] + @as(i128, l[3]) * v[1] };
}

/// The integers `k` with `[lo + k*step, hi + k*step]` meeting `[wlo, whi]`,
/// as an inclusive range (unbounded when `step` is 0 and they meet), or
/// null when none do.
fn steps(lo: i128, hi: i128, step: i128, wlo: i64, whi: i64) ?[2]i128 {
    assert(lo <= hi);
    if (step == 0) return if (lo <= whi and hi >= wlo) .{ std.math.minInt(i128) / 2, std.math.maxInt(i128) / 2 } else null;
    // lo + k*step <= whi and hi + k*step >= wlo, divided through by step.
    const a = if (step > 0) ceilDiv(wlo - hi, step) else ceilDiv(whi - lo, step);
    const b = if (step > 0) @divFloor(whi - lo, step) else @divFloor(wlo - hi, step);
    return if (a <= b) .{ a, b } else null;
}

fn ceilDiv(a: i128, b: i128) i128 {
    return -@divFloor(-a, b);
}

/// `CoordinateOutOfRange` for a placed coordinate past `geom.max_abs_dbu`.
fn inDomain(v: i64, diag: *Diagnostic) Error!void {
    if (@abs(v) <= geom.max_abs_dbu) return;
    diag.coordinate = v;
    return error.CoordinateOutOfRange;
}

// ---- tests ----

test "the array elements a window meets are the ones whose box meets it" {
    // Oracle: brute force. For every step sign and a spread of windows,
    // `steps` names exactly the k in -20..20 whose moved box meets the
    // window, checked one k at a time.
    const cases = [_]i128{ -7, -3, 0, 2, 5 };
    for (cases) |step| for ([_][2]i64{ .{ -15, -2 }, .{ 0, 0 }, .{ 3, 40 }, .{ -100, 100 } }) |win| {
        const got = steps(1, 4, step, win[0], win[1]);
        var k: i128 = -20;
        while (k <= 20) : (k += 1) {
            const meets = 1 + k * step <= win[1] and 4 + k * step >= win[0];
            const inside = if (got) |g| k >= g[0] and k <= g[1] else false;
            try std.testing.expectEqual(meets, inside);
        }
    };
}
