//! Arrays by pitch: an interacting array's findings from a few windows of
//! its elements instead of from all of them. In: a placed array whose
//! elements come within the halo of each other, under a pair-local rule
//! (`kinds.pairLocal`). Out: the array's patterns, each a rectangle of
//! elements sharing one window, and per pattern a template result: one
//! element's own findings in its cell's frame, reused by every element of
//! the rectangle.
//!
//! A pair-local rule's findings each read two shapes, and its `examined`
//! sums over pairs of shapes. Where no two elements' boxes touch, no figure
//! crosses from one element to another, so every pair inside the array
//! lies in one element or between two whose boxes come within the halo:
//! the stencil's offsets. A pair is owned by the earlier of its elements,
//! row by row. Element `e`'s window is `e` and the stencil's forward
//! offsets (a later row, or the same row to the right) that land in the
//! array; `e` owns the window's findings with a shape in `e`, and its
//! `examined` is the window's less the window's without `e`. The window
//! depends only on how far `e` is from the last row and from either end of
//! its row, up to the stencil's reach, so the elements fall into at most
//! `(kr + 1)·(kc + 1)²` rectangles, and a template is evaluated once per
//! (cell, orientation, steps, columns, window).
//!
//! The elements within the halo of geometry outside the array (the border
//! the frame reaches) own their pairs through the frame's residue instead:
//! a figure of theirs may merge with that geometry, which changes which of
//! their pairs count. They and their forward neighbours go into the
//! residue, flattened, and are excluded from the templates' spans; the
//! residue keeps the pairs they own and those with the outside geometry,
//! and drops the rest, which templates own (`Owned`). `examined` follows
//! the same split (`Border`): candidate pairs are counted by geometry
//! alone, so a border element's template counts its own.
//!
//! Contents:
//! - `pub const max_forward`, `pub const Stencil = struct`, `pub const Pattern = struct`, `pub const Plan = struct`, `pub const Key = struct`
//! - `pub fn of(arena: Allocator, l: Lattice, halo: Dbu) Allocator.Error!?Stencil`
//! - `pub fn plan(arena: Allocator, l: Lattice, halo: Dbu) Allocator.Error!?Plan`
//! - `pub fn patternsInto(arena: Allocator, st: Stencil, rows: u32, cols: u32, out: *std.ArrayList(Pattern)) Allocator.Error!void`
//! - `pub fn instsInto(e: *Eval, it: Item, p: Plan, edge: []const u32, insts: *std.ArrayList(Inst), excluded: *std.ArrayList(u32)) Error!void`
//! - `pub const Border = struct`, `pub fn border(e: *Eval, it: Item, p: Plan, elements: []const u32, blocks: *std.ArrayList(Block)) Error!Border`
//! - `pub const Inside = struct`, `pub const Owned = struct`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Dbu = geom.Dbu;
const LayerId = geom.LayerId;
const check = @import("check");
const Violation = check.report.Violation;
const no_shape = check.report.no_shape;
const lattice = @import("lattice.zig");
const Lattice = lattice.Lattice;
const Span = lattice.Span;
const cells = @import("cells.zig");
const Eval = cells.Eval;
const Item = cells.Item;
const Inst = cells.Inst;
const Block = cells.Block;
const Error = cells.Error;
const residue = @import("residue.zig");

/// The most forward offsets a stencil holds: a window's elements are a
/// mask of them.
pub const max_forward = 64;

/// The offsets `(dr, dc)` from an element to the later elements whose boxes
/// come within the halo of its box, and the farthest of them: `kr` rows
/// down, `kc` columns either way.
pub const Stencil = struct { forward: []const [2]i32, kr: u32, kc: u32 };

/// The elements of `span` share one window: element `(0, 0)` and the
/// forward offsets whose bits `mask` sets.
pub const Pattern = struct { span: Span, mask: u64 };

/// How an array is evaluated by pitch: its stencil and its patterns, which
/// cover every element once.
pub const Plan = struct { st: Stencil, patterns: []const Pattern };

/// A template's memo key: the cell, its orientation, the steps and the
/// column count (frame ids follow them), and the window.
pub const Key = struct { cell: u32, mag: i64, flip: bool, quadrant: u2, col: [2]i64, row: [2]i64, cols: u32, mask: u64 };

/// What the border of an array by pitch adds to its frame's `examined`
/// once the frame's residue holds it: `alone`, what the border and its
/// forward neighbours examine by themselves (their pairs inside the
/// array, to take away), and `owned`, what the border's elements own
/// (their templates', to put back).
pub const Border = struct { alone: u64, owned: u64 };

/// An array by pitch whose border joined the frame's residue.
pub const Inside = struct { item: Item, border: []const u32 };

/// Keeps a residue finding unless every shape of it lies in one array of
/// `inside` and the earliest of their elements is not on its border: the
/// pairs a template owns.
pub const Owned = struct {
    e: *const Eval,
    inside: []const Inside,

    pub fn keeps(o: Owned, v: Violation, layers: [2]LayerId) bool {
        assert(o.inside.len >= 1);
        for (o.inside) |in| {
            const it = in.item;
            var first: ?u64 = null;
            var all = true;
            for ([_]geom.PolyId{ v.shape_a, v.shape_b }, layers) |shape, layer| {
                if (shape == no_shape) continue;
                const k = std.mem.findScalar(LayerId, o.e.layers, layer).?;
                const lo: u64 = o.e.bases.items[it.base + k];
                const flat: u64 = o.e.flatOf(it.child, k, it.mask);
                const id: u64 = @backingInt(shape);
                if (id < lo or id >= lo + @as(u64, it.rows) * it.cols * flat) {
                    all = false;
                    continue;
                }
                const el = (id - lo) / flat;
                first = if (first) |f| @min(f, el) else el;
            }
            const owner = first orelse continue;
            if (!all) continue;
            return std.sort.binarySearch(u32, in.border, @as(u32, @intCast(owner)), orderU32) != null;
        }
        return true;
    }
};

/// Keeps a template's finding when a shape of it is the element's own:
/// frame ids below the cell's flat count on the shape's layer.
const Mine = struct {
    e: *const Eval,
    child: geom.hier.CellId,
    mask: u16,

    pub fn keeps(m: Mine, v: Violation, layers: [2]LayerId) bool {
        assert(v.shape_a != no_shape or v.shape_b != no_shape);
        for ([_]geom.PolyId{ v.shape_a, v.shape_b }, layers) |shape, layer| {
            if (shape == no_shape) continue;
            const k = std.mem.findScalar(LayerId, m.e.layers, layer).?;
            if (@backingInt(shape) < m.e.flatOf(m.child, k, m.mask)) return true;
        }
        return false;
    }
};

/// Offsets tried, at most, before a lattice is called too dense.
const max_tried = 1 << 14;

/// Window combinations `(kr + 1)·(kc + 1)²` tried, at most.
const max_combos = 4096;

/// `l`'s stencil for `halo`, in `arena`; null when it cannot stand in for
/// the array: two element boxes touch or overlap (a figure may cross),
/// the steps are not independent, or the near set is wider than
/// `max_forward`. Skewed lattices are exact: the offsets come from the
/// inverse of the step matrix.
pub fn of(arena: Allocator, l: Lattice, halo: Dbu) Allocator.Error!?Stencil {
    assert(halo >= 0 and !l.first.isEmpty());
    assert(l.rows >= 1 and l.cols >= 1);
    const w: i128 = l.first.xhi - l.first.xlo;
    const h: i128 = l.first.yhi - l.first.ylo;
    const reach: [2]i128 = .{ w + halo, h + halo };
    const bound = bounds(l, reach) orelse return null;
    if ((2 * @as(u64, bound[0]) + 1) * (2 * @as(u64, bound[1]) + 1) > max_tried) return null;
    var forward: std.ArrayList([2]i32) = .empty;
    var kr: u32 = 0;
    var kc: u32 = 0;
    const br: i64 = bound[0];
    const bc: i64 = bound[1];
    var dr: i64 = 0;
    while (dr <= br) : (dr += 1) {
        var dc: i64 = if (dr == 0) 1 else -bc;
        while (dc <= bc) : (dc += 1) {
            const ox = @as(i128, dc) * l.col[0] + @as(i128, dr) * l.row[0];
            const oy = @as(i128, dc) * l.col[1] + @as(i128, dr) * l.row[1];
            if (mag(ox) > reach[0] or mag(oy) > reach[1]) continue;
            // Boxes a gap apart on some axis: no shape of one touches the other.
            if (mag(ox) <= w and mag(oy) <= h) return null;
            if (forward.items.len == max_forward) return null;
            try forward.append(arena, .{ @intCast(dr), @intCast(dc) });
            kr = @max(kr, @as(u32, @intCast(dr)));
            kc = @max(kc, @as(u32, @intCast(@abs(dc))));
        }
    }
    assert(kr < l.rows and kc < l.cols);
    return .{ .forward = forward.items, .kr = kr, .kc = kc };
}

/// `l`'s plan: its stencil and patterns, or null when there is no stencil
/// (`of`) or the templates would cost more than expanding the array: their
/// windows, once per distinct window, past four elements per element.
pub fn plan(arena: Allocator, l: Lattice, halo: Dbu) Allocator.Error!?Plan {
    const st = try of(arena, l, halo) orelse return null;
    if (@as(u64, st.kr + 1) * (st.kc + 1) * (st.kc + 1) > max_combos) return null;
    var patterns: std.ArrayList(Pattern) = .empty;
    try patternsInto(arena, st, l.rows, l.cols, &patterns);
    var seen: std.AutoHashMapUnmanaged(u64, void) = .empty;
    var cost: u64 = 0;
    for (patterns.items) |p| {
        if ((try seen.getOrPut(arena, p.mask)).found_existing) continue;
        cost += @popCount(p.mask) + 1;
    }
    if (cost > 4 * l.count()) return null;
    return .{ .st = st, .patterns = patterns.items };
}

/// Every element of a `rows` x `cols` array in exactly one pattern, the
/// window each sees: element `(r, c)` sees offset `(dr, dc)` when
/// `r + dr < rows` and `0 <= c + dc < cols`.
pub fn patternsInto(arena: Allocator, st: Stencil, rows: u32, cols: u32, out: *std.ArrayList(Pattern)) Allocator.Error!void {
    assert(st.kr < rows and st.kc < cols);
    assert(st.forward.len <= max_forward);
    // Distance to the last row, to the row's start and to its end, each
    // clipped at the reach: the window is a function of the three.
    for (0..st.kr + 1) |a| for (0..st.kc + 1) |b| for (0..st.kc + 1) |d| {
        const row = clipped(rows, st.kr, @intCast(a), true);
        const lo_b = clipped(cols, st.kc, @intCast(b), false);
        const hi_d = clipped(cols, st.kc, @intCast(d), true);
        const lo = @max(lo_b[0], hi_d[0]);
        const hi = @min(lo_b[1], hi_d[1]);
        if (row[0] > row[1] or lo > hi) continue;
        const mask = maskOf(st, @intCast(a), @intCast(b), @intCast(d));
        try out.append(arena, .{ .span = .{ .row = .{ @intCast(row[0]), @intCast(row[1]) }, .col = .{ @intCast(lo), @intCast(hi) } }, .mask = mask });
    };
}

/// One instance per pattern of `p` into `insts`, each reusing its
/// window's template; the elements of `edge` (ascending) in its span
/// excluded, appended to `excluded`.
pub fn instsInto(e: *Eval, it: Item, p: Plan, edge: []const u32, insts: *std.ArrayList(Inst), excluded: *std.ArrayList(u32)) Error!void {
    assert(p.patterns.len >= 1);
    var covered: u64 = 0;
    for (p.patterns) |pattern| {
        const id = try template(e, it, p.st, pattern.mask);
        const from: u32 = @intCast(excluded.items.len);
        for (edge) |el| {
            const r = el / it.cols;
            const c = el % it.cols;
            const sp = pattern.span;
            if (r >= sp.row[0] and r <= sp.row[1] and c >= sp.col[0] and c <= sp.col[1]) try excluded.append(e.arena, el);
        }
        try insts.append(e.arena, .{ .result = id, .item = it, .excluded = .{ .start = from, .end = @intCast(excluded.items.len) }, .span = pattern.span });
        covered += pattern.span.count();
    }
    assert(covered == @as(u64, it.rows) * it.cols);
}

/// The elements of `border` (ascending, within the halo of something
/// outside the array) and their forward neighbours flattened into
/// `blocks`, for the frame's residue to find every pair a border element
/// owns: there its figures merge with the geometry outside, as in the
/// flat run. The residue keeps exactly those pairs and the pairs with
/// outside geometry (`Owned`).
pub fn border(e: *Eval, it: Item, p: Plan, elements: []const u32, blocks: *std.ArrayList(Block)) Error!Border {
    assert(elements.len >= 1);
    var near: std.ArrayList(u32) = .empty;
    var owned: u64 = 0;
    for (elements) |el| {
        const r = el / it.cols;
        const c = el % it.cols;
        try near.append(e.arena, el);
        for (p.st.forward) |o| {
            const rb = @as(i64, r) + o[0];
            const cb = @as(i64, c) + o[1];
            if (rb < it.rows and cb >= 0 and cb < it.cols) try near.append(e.arena, @intCast(rb * it.cols + cb));
        }
        const id = try template(e, it, p.st, maskAt(p.st, it.rows, it.cols, r, c));
        owned += e.results.items[id].examined;
    }
    std.mem.sortUnstable(u32, near.items, {}, std.sort.asc(u32));
    var kept: usize = 0;
    for (near.items) |v| {
        if (kept > 0 and near.items[kept - 1] == v) continue;
        near.items[kept] = v;
        kept += 1;
    }
    var alone: std.ArrayList(Block) = .empty;
    for (near.items[0..kept]) |el| try e.flatten(it, el, &alone);
    const t = try residue.trial(e, alone.items);
    try blocks.appendSlice(e.arena, alone.items);
    assert(kept >= elements.len);
    return .{ .alone = t.examined, .owned = owned };
}

// ---- private ----

/// How far `(dr, dc)` can reach for an offset within `reach` on both axes:
/// from the inverse of the step matrix, or from the one step of a single
/// row or column; clipped to the array. Null when the steps place two
/// elements on one spot.
fn bounds(l: Lattice, reach: [2]i128) ?[2]u32 {
    const many_r = l.rows > 1;
    const many_c = l.cols > 1;
    var br: i128 = 0;
    var bc: i128 = 0;
    if (many_r and many_c) {
        const det = @as(i128, l.col[0]) * l.row[1] - @as(i128, l.row[0]) * l.col[1];
        if (det == 0) return null;
        bc = @divFloor(mag(l.row[1]) * reach[0] + mag(l.row[0]) * reach[1], mag(det));
        br = @divFloor(mag(l.col[1]) * reach[0] + mag(l.col[0]) * reach[1], mag(det));
    } else if (many_c) {
        bc = axisBound(l.col, reach) orelse return null;
    } else if (many_r) {
        br = axisBound(l.row, reach) orelse return null;
    }
    assert(br >= 0 and bc >= 0);
    return .{ @intCast(@min(br, l.rows - 1)), @intCast(@min(bc, l.cols - 1)) };
}

/// The most steps of `v` that stay within `reach`; null for a zero step.
fn axisBound(v: [2]i64, reach: [2]i128) ?i128 {
    if (v[0] != 0) return @divFloor(reach[0], mag(v[0]));
    if (v[1] != 0) return @divFloor(reach[1], mag(v[1]));
    return null;
}

/// The window of an element `a` rows from the last, `b` columns from its
/// row's start and `d` from its end, each clipped at the reach.
fn maskOf(st: Stencil, a: u32, b: u32, d: u32) u64 {
    assert(a <= st.kr and b <= st.kc and d <= st.kc);
    var mask: u64 = 0;
    for (st.forward, 0..) |o, i| {
        if (o[0] <= a and o[1] >= -@as(i64, b) and o[1] <= d) mask |= @as(u64, 1) << @intCast(i);
    }
    return mask;
}

/// Element `(r, c)`'s window.
fn maskAt(st: Stencil, rows: u32, cols: u32, r: u32, c: u32) u64 {
    assert(r < rows and c < cols);
    return maskOf(st, @min(rows - 1 - r, st.kr), @min(c, st.kc), @min(cols - 1 - c, st.kc));
}

fn orderU32(key: u32, item: u32) std.math.Order {
    return std.math.order(key, item);
}

/// `|v|`, signed.
fn mag(v: i128) i128 {
    return if (v < 0) -v else v;
}

/// The indices `i` of `0..n` whose distance to the end (`from_end`) or to
/// the start, clipped at `k`, is `v`; an empty range when none is.
fn clipped(n: u32, k: u32, v: u32, from_end: bool) [2]i64 {
    assert(v <= k and k < n);
    const last: i64 = n - 1;
    if (v < k) {
        const i: i64 = if (from_end) last - v else v;
        return .{ i, i };
    }
    return if (from_end) .{ 0, last - k } else .{ k, last };
}

/// The template for `it`'s windows of `mask` (memoised): the element at
/// its orientation at the origin, frame ids from 0, each forward neighbour
/// `dr·cols + dc` elements on. Its findings are those of the window with a
/// shape in the element; its `examined` the window's less the window's
/// without it.
fn template(e: *Eval, it: Item, st: Stencil, mask: u64) Error!u32 {
    const orient = it.first.orientation();
    const key: Key = .{ .cell = @backingInt(it.child), .mag = orient.mag, .flip = orient.flip, .quadrant = orient.quadrant, .col = it.col, .row = it.row, .cols = it.cols, .mask = mask };
    if (e.templates.get(key)) |known| return known;
    var blocks: std.ArrayList(Block) = .empty;
    for (st.forward, 0..) |o, i| {
        if (mask >> @intCast(i) & 1 == 1) try placeAt(e, it, orient, o, &blocks);
    }
    const without = try residue.trial(e, blocks.items);
    try placeAt(e, it, orient, .{ 0, 0 }, &blocks);
    const found = try residue.check(e, blocks.items, false);
    assert(found.examined >= without.examined);
    const end = residue.keep(e, found.rows, Mine{ .e = e, .child = it.child, .mask = it.mask });
    const insts_at: u32 = @intCast(e.insts.items.len);
    try e.results.append(e.arena, .{ .found = .{ .start = found.rows.start, .end = end }, .insts = .{ .start = insts_at, .end = insts_at }, .examined = found.examined - without.examined, .total = end - found.rows.start });
    const id: u32 = @intCast(e.results.items.len - 1);
    try e.templates.put(e.arena, key, id);
    return id;
}

/// The element `o = (dr, dc)` from the template's own, flattened into
/// `blocks` with its frame ids `dr·cols + dc` elements on.
fn placeAt(e: *Eval, it: Item, orient: geom.hier.Place, o: [2]i32, blocks: *std.ArrayList(Block)) Error!void {
    const dr: i64 = o[0];
    const dc: i64 = o[1];
    const rel = dr * it.cols + dc;
    assert(rel >= 0 and rel < @as(i64, it.rows) * it.cols);
    var p = orient;
    p.dx = std.math.add(i64, std.math.mul(i64, dc, it.col[0]) catch return error.FallBack, std.math.mul(i64, dr, it.row[0]) catch return error.FallBack) catch return error.FallBack;
    p.dy = std.math.add(i64, std.math.mul(i64, dc, it.col[1]) catch return error.FallBack, std.math.mul(i64, dr, it.row[1]) catch return error.FallBack) catch return error.FallBack;
    const base: u32 = @intCast(e.bases.items.len);
    for (0..e.layers.len) |k| try e.bases.append(e.arena, @as(u32, @intCast(rel)) * e.flatOf(it.child, k, it.mask));
    const one: Item = .{ .child = it.child, .first = p, .col = .{ 0, 0 }, .row = .{ 0, 0 }, .cols = 1, .rows = 1, .base = base, .mask = it.mask };
    try e.flatten(one, 0, blocks);
}

// ---- tests ----

test "a stencil's patterns give every element the forward neighbours within the halo" {
    // Oracle: brute force. Every element's window, as its pattern's mask
    // names it, is compared with every other element of the array tried
    // by `Bbox.within`: the later ones within the halo, exactly; each
    // element in one pattern; no stencil where two element boxes touch.
    var rng = std.Random.DefaultPrng.init(20261211);
    const r = rng.random();
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var stencils: u32 = 0;
    for (0..3000) |_| {
        const steps = [_]i64{ 0, 9, -9, 14, -14, 15, 21, -30, 44 };
        var l: Lattice = .{
            .first = .{ .xlo = r.intRangeAtMost(i64, -20, 20), .ylo = r.intRangeAtMost(i64, -20, 20), .xhi = 0, .yhi = 0 },
            .col = .{ steps[r.uintLessThan(usize, steps.len)], 0 },
            .row = .{ 0, steps[r.uintLessThan(usize, steps.len)] },
            .cols = r.intRangeAtMost(u32, 1, 7),
            .rows = r.intRangeAtMost(u32, 1, 7),
        };
        l.first.xhi = l.first.xlo + r.intRangeAtMost(i64, 0, 12);
        l.first.yhi = l.first.ylo + r.intRangeAtMost(i64, 0, 12);
        if (r.uintLessThan(u8, 3) == 0) l.col[1] = r.intRangeAtMost(i64, -16, 16);
        if (r.uintLessThan(u8, 3) == 0) l.row[0] = r.intRangeAtMost(i64, -16, 16);
        if (r.boolean()) std.mem.swap([2]i64, &l.col, &l.row);
        const halo = r.intRangeAtMost(i64, 0, 10);
        var touching = false;
        for (0..l.rows) |ra| for (0..l.cols) |ca| for (0..l.rows) |rb| for (0..l.cols) |cb| {
            if (ra == rb and ca == cb) continue;
            if (l.elementBox(@intCast(ra), @intCast(ca)).within(l.elementBox(@intCast(rb), @intCast(cb)), 0)) touching = true;
        };
        const st = try of(arena, l, halo) orelse {
            // Refused only where boxes touch, or the steps are dependent.
            const det = l.col[0] * l.row[1] - l.row[0] * l.col[1];
            const flat_line = (l.rows > 1 and l.cols > 1 and det == 0);
            try std.testing.expect(touching or flat_line);
            continue;
        };
        try std.testing.expect(!touching);
        stencils += 1;
        var patterns: std.ArrayList(Pattern) = .empty;
        try patternsInto(arena, st, l.rows, l.cols, &patterns);
        const seen = try arena.alloc(u8, l.count());
        @memset(seen, 0);
        for (patterns.items) |p| for (p.span.row[0]..p.span.row[1] + 1) |ra| for (p.span.col[0]..p.span.col[1] + 1) |ca| {
            seen[ra * l.cols + ca] += 1;
            const a = l.elementBox(@intCast(ra), @intCast(ca));
            var want: u32 = 0;
            for (0..l.rows) |rb| for (0..l.cols) |cb| {
                const later = rb > ra or (rb == ra and cb > ca);
                if (later and a.within(l.elementBox(@intCast(rb), @intCast(cb)), halo)) want += 1;
            };
            // Every masked offset lands in the array and within the halo.
            for (st.forward, 0..) |o, i| if (p.mask >> @intCast(i) & 1 == 1) {
                const rb = @as(i64, @intCast(ra)) + o[0];
                const cb = @as(i64, @intCast(ca)) + o[1];
                try std.testing.expect(rb < l.rows and cb >= 0 and cb < l.cols);
                try std.testing.expect(a.within(l.elementBox(@intCast(rb), @intCast(cb)), halo));
            };
            try std.testing.expectEqual(want, @popCount(p.mask));
        };
        for (seen) |s| try std.testing.expectEqual(@as(u8, 1), s);
    }
    try std.testing.expect(stencils >= 1000);
}
