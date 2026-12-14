//! Derived figures' flat numbers without the flat store. In: the hierarchy,
//! the deck's layer table and a derived polygon layer whose figures a rule's
//! findings name. Out: that layer's outer rings by least vertex, each with
//! the row the flat store gives it, as the emitter looks them up.
//!
//! The flat store appends the derived layers after the drawn ones, in
//! layer order, each polygon layer's figures by least vertex (`x`, then
//! `y`), every outer followed by its holes. So a figure's row is the drawn
//! rings' count (`HierStore.idCount`), plus every ring of the derived
//! polygon layers below its own, plus the rings of the figures before it
//! on its layer. Both are found by the per-cell evaluation of `forbidden`
//! on each layer, which reports every figure once, at its least vertex,
//! with its ring count (`cells.DerivedKey`): a lower layer is counted from
//! the result tree without placing anything, the named layer's figures are
//! placed and sorted. Counts live for the run; a layer is counted once.
//! An evaluation that cannot prove the flat answer, or two figures with
//! one least vertex, leaves the layer unnumbered: the rule refuses.
//!
//! A cell selection's rows are its drawn operand's, those kept, in their
//! flat order (`select`): it is counted from the hierarchy without an
//! evaluation, and a rule reading it numbers its rings from its first
//! row (`firstRow`) as a drawn layer's from `HierStore.firstId`.
//!
//! Contents:
//! - `pub const Outer = struct { x: i64, y: i64, row: u32 }`, `pub fn orderOuter(at: [2]i64, o: Outer) std.math.Order`
//! - `pub const Numbering = struct`, `Numbering.init(gpa: Allocator, eval_backing: Allocator, device: Device, hs: *const HierStore, table: *const LayerTable, rs: *const RuleSet, tags: []const u64) Allocator.Error!Numbering`,
//!   `Numbering.deinit(n: *Numbering) void`, `Numbering.outers(n: *Numbering, arena: Allocator, layer: LayerId) Error!?[]const Outer`,
//!   `Numbering.firstRow(n: *Numbering, layer: LayerId) Error!?u32`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const LayerId = geom.LayerId;
const Device = geom.Device;
const HierStore = geom.hier.HierStore;
const check = @import("check");
const no_shape = check.report.no_shape;
const RuleSet = check.drc.RuleSet;
const LayerTable = @import("ingest").deck.LayerTable;
const cells = @import("cells.zig");
const Eval = cells.Eval;
const need = @import("need.zig");
const select = @import("select.zig");

/// The DRC's `Error`: the kernels'.
const Error = check.drc.scratch.Error;

/// A derived layer's outer ring in the flat store: its least vertex and row.
pub const Outer = struct { x: i64, y: i64, row: u32 };

/// The run's derived layer counts.
pub const Numbering = struct {
    gpa: Allocator,
    eval_backing: Allocator,
    device: Device,
    hs: *const HierStore,
    table: *const LayerTable,
    /// The deck's rules: their first derived layer, and an id for the
    /// counting rule.
    rs: *const RuleSet,
    drawn: u32,
    /// Each cell's own selection tag (`select.tagsInto`); empty without
    /// a library, when no selection can be counted.
    tags: []const u64,
    /// Per layer from `drawn`: its ring count in the flat store, once counted.
    rings: []?u32,

    /// Nothing counted yet; `deinit` frees with `gpa`. `tags` outlives it.
    pub fn init(gpa: Allocator, eval_backing: Allocator, device: Device, hs: *const HierStore, table: *const LayerTable, rs: *const RuleSet, tags: []const u64) Allocator.Error!Numbering {
        assert(rs.len() != 0);
        const drawn = need.drawnLayers(rs, hs.layer_count);
        assert(drawn <= hs.layer_count);
        const rings = try gpa.alloc(?u32, hs.layer_count - drawn);
        @memset(rings, null);
        return .{ .gpa = gpa, .eval_backing = eval_backing, .device = device, .hs = hs, .table = table, .rs = rs, .drawn = drawn, .tags = tags, .rings = rings };
    }

    pub fn deinit(n: *Numbering) void {
        n.gpa.free(n.rings);
        n.* = undefined;
    }

    /// Derived polygon layer `layer`'s outers by least vertex with their
    /// flat rows, in `arena`; null when a figure up to it cannot be
    /// numbered (module doc). Every derived polygon layer up to `layer`
    /// has a chain (`need.chainOf`), as `need.ruleNeed` found.
    pub fn outers(n: *Numbering, arena: Allocator, layer: LayerId) Error!?[]const Outer {
        assert(@backingInt(layer) >= n.drawn and !n.table.isEdges(layer));
        const first: u64 = try n.firstRow(layer) orelse return null;
        var list: std.ArrayList(Outer) = .empty;
        var ring_counts: std.ArrayList(u32) = .empty;
        const total = try n.evaluate(layer, &.{ .arena = arena, .outers = &list, .rings = &ring_counts }) orelse return null;
        assert(list.items.len == ring_counts.items.len);
        const order = try arena.alloc(u32, list.items.len);
        for (order, 0..) |*o, i| o.* = @intCast(i);
        std.mem.sortUnstable(u32, order, list.items, lessAt);
        const sorted = try arena.alloc(Outer, list.items.len);
        var row = first;
        for (order, sorted, 0..) |i, *o, k| {
            const at = list.items[i];
            if (k != 0 and orderOuter(.{ at.x, at.y }, sorted[k - 1]) != .gt) return null;
            if (row + ring_counts.items[i] > std.math.maxInt(u32)) return null;
            o.* = .{ .x = at.x, .y = at.y, .row = @intCast(row) };
            row += ring_counts.items[i];
        }
        assert(row - first == total);
        n.rings[@backingInt(layer) - n.drawn] = @intCast(total);
        return sorted;
    }

    /// Derived polygon layer `layer`'s first row in the flat store: every
    /// drawn ring and every ring of a derived polygon layer below it; null
    /// when one cannot be counted.
    pub fn firstRow(n: *Numbering, layer: LayerId) Error!?u32 {
        assert(@backingInt(layer) >= n.drawn and !n.table.isEdges(layer));
        var first: u64 = n.hs.idCount();
        for (n.drawn..@backingInt(layer)) |i| {
            const l: LayerId = @fromBackingInt(@as(u16, @intCast(i)));
            if (n.table.isEdges(l)) continue;
            first += try n.count(l) orelse return null;
        }
        if (first > std.math.maxInt(u32)) return null;
        assert(first >= n.hs.idCount());
        return @intCast(first);
    }

    /// Layer `l`'s ring count in the flat store, counted once: a cell
    /// selection's from the hierarchy (`select.freeInto`), any other's by
    /// evaluating it.
    fn count(n: *Numbering, l: LayerId) Error!?u32 {
        const slot = &n.rings[@backingInt(l) - n.drawn];
        if (slot.*) |c| return c;
        const total = if (n.table.op(l).? == .in_cells) try selectedRows(n, l) orelse return null else try n.evaluate(l, null) orelse return null;
        if (total > std.math.maxInt(u32)) return null;
        slot.* = @intCast(total);
        return slot.*;
    }

    /// `forbidden` on `l` per cell: its figures' ring total, each figure
    /// placed into `sink` when given (with its ring count); null when the
    /// evaluation falls back.
    fn evaluate(n: *Numbering, l: LayerId, sink: ?*const Sink) Error!?u64 {
        var chain: need.RuleLayers = .{};
        const ok = need.chainOf(n.table, l, n.drawn, &chain);
        assert(ok);
        var arena_state: std.heap.ArenaAllocator = .init(n.eval_backing);
        defer arena_state.deinit();
        const arena = arena_state.allocator();
        var one: RuleSet = .{ .first_derived = n.rs.first_derived };
        try one.push(arena, n.rs.id.items[0], .{ .forbidden = .{ .layer = l } }, .@"error");
        var e = try Eval.init(arena, n.hs, n.device, &one, n.hs.layer_count, chain.slice(), 0);
        if (@backingInt(chain.ids[chain.len - 1]) >= n.drawn) {
            if (n.tags.len != n.hs.cellCount()) return null;
            try e.selecting(n.table, n.drawn, n.tags);
        }
        e.deriving(chain.derivedSlice(), n.table);
        const top = e.top() catch |err| switch (err) {
            error.FallBack => return null,
            else => |other| return other,
        };
        if (sink) |s| return try place(&e, top, .{ 0, 0 }, s, 0);
        const memo = try arena.alloc(?Tally, e.results.items.len);
        @memset(memo, null);
        return ringsOf(&e, top, memo, 0).rings;
    }
};

/// Where `place` puts each figure: its least vertex (row unset) and ring
/// count, in parallel lists of `arena`.
const Sink = struct { arena: Allocator, outers: *std.ArrayList(Outer), rings: *std.ArrayList(u32) };

/// A result's figures and their rings, its instances' included.
const Tally = struct { figures: u64, rings: u64 };

/// The order of two `[2]i64` points, `x` then `y`, against an outer.
pub fn orderOuter(at: [2]i64, o: Outer) std.math.Order {
    return std.mem.order(i64, &at, &[_]i64{ o.x, o.y });
}

// ---- private ----

/// Selection layer `l`'s rows in the flat store, or null without tags.
fn selectedRows(n: *Numbering, l: LayerId) Allocator.Error!?u64 {
    if (n.tags.len != n.hs.cellCount()) return null;
    const free = try n.gpa.alloc(u32, n.hs.cellCount());
    defer n.gpa.free(free);
    select.freeInto(n.hs, n.table.operands(l)[0], select.selectionOf(n.table, l), n.tags, free);
    return select.rowCount(n.hs, free);
}

fn lessAt(list: []const Outer, a: u32, b: u32) bool {
    return orderOuter(.{ list[a].x, list[a].y }, list[b]) == .lt;
}

/// Result `id`'s tally, memoised per result. Its figures are the
/// result's own count of findings (`Result.total`, one per figure).
fn ringsOf(e: *const Eval, id: u32, memo: []?Tally, depth: u32) Tally {
    // A frame nests one placement level below its parent.
    assert(depth <= std.math.maxInt(u16));
    if (memo[id]) |m| return m;
    const r = e.results.items[id];
    var t: Tally = .{ .figures = r.found.end - r.found.start, .rings = 0 };
    for (e.found.items[r.found.start..r.found.end]) |v| t.rings += keyOf(e, v.shape_a).rings;
    for (e.insts.items[r.insts.start..r.insts.end]) |inst| {
        const elements = inst.span.count() - (inst.excluded.end - inst.excluded.start);
        const child = ringsOf(e, inst.result, memo, depth + 1);
        t.figures += elements * child.figures;
        t.rings += elements * child.rings;
    }
    assert(t.figures == r.total);
    memo[id] = t;
    return t;
}

/// Result `id`'s figures moved by `shift` into `sink`, then each
/// instance's, recursively (`Emitter.emit`'s walk); their ring total.
fn place(e: *const Eval, id: u32, shift: [2]i64, sink: *const Sink, depth: u32) Allocator.Error!u64 {
    assert(depth <= std.math.maxInt(u16));
    const r = e.results.items[id];
    var total: u64 = 0;
    for (e.found.items[r.found.start..r.found.end]) |v| {
        const key = keyOf(e, v.shape_a);
        try sink.outers.append(sink.arena, .{ .x = key.x + shift[0], .y = key.y + shift[1], .row = 0 });
        try sink.rings.append(sink.arena, key.rings);
        total += key.rings;
    }
    for (e.insts.items[r.insts.start..r.insts.end]) |inst| {
        if (e.results.items[inst.result].total == 0) continue;
        const it = inst.item;
        const excluded = e.excluded.items[inst.excluded.start..inst.excluded.end];
        var skip: usize = 0;
        const span = inst.span;
        for (span.row[0]..span.row[1] + 1) |ri| for (span.col[0]..span.col[1] + 1) |ci| {
            const el = ri * it.cols + ci;
            if (skip < excluded.len and excluded[skip] == el) {
                skip += 1;
                continue;
            }
            const row: i64 = @intCast(ri);
            const col: i64 = @intCast(ci);
            const moved: [2]i64 = .{ shift[0] + it.first.dx + col * it.col[0] + row * it.row[0], shift[1] + it.first.dy + col * it.col[1] + row * it.row[1] };
            total += try place(e, inst.result, moved, sink, depth + 1);
        };
        assert(skip == excluded.len);
    }
    return total;
}

/// A `forbidden` finding's figure: the outer ring, never a hole.
fn keyOf(e: *const Eval, shape: geom.PolyId) cells.DerivedKey {
    assert(shape != no_shape);
    const key = e.derived_keys.items[@backingInt(shape)];
    assert(key.ring == 0 and key.rings >= 1);
    return key;
}
