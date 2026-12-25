//! Where a compared pair's rows are drawn and stated, for the rows of a
//! mismatch: the walk layout_graph.zig and reference_graph.zig make their
//! graphs by, once more, without the graphs. In: the plan, the circuits,
//! one pair. Out: per run of drawn devices the cell that draws them and
//! its place in the pair's cell; per placement kept whole its place; per
//! kept instance its row.
//!
//! Six questions:
//! 1. In/out: a pair's placements, inlined ones expanded → runs of device
//!    rows with a cell and a place, and one place per kept placement.
//! 2. How many: a run per inlined placement, a row per kept one; walked
//!    for a mismatch only, a few pairs.
//! 3. How wide: a `u32` row, a `CellId`, a `Place` (40 bytes).
//! 4. Access: appended in walk order; a device's run by binary search.
//! 5. Lifetime: one report's, in its arena.
//! 6. Parallel: none.
//!
//! Contents:
//! - `pub const Where = struct`, `Where.runOf(w: *const Where, row: u32) usize`
//! - `pub fn layoutInto(arena: Allocator, pl: *const Plan, circuits: []const Circuit, p: u32, out: *Where) Allocator.Error!void`
//! - `pub fn instancesInto(arena: Allocator, pl: *const Plan, p: u32, out: *std.ArrayList(u32)) Allocator.Error!void`
//! - `pub fn topPlaces(arena: Allocator, pl: *const Plan, circuits: []const Circuit) Allocator.Error![]const ?Place`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const hier = @import("geom").hier;
const Place = hier.Place;
const CellId = hier.CellId;
const SubcktId = @import("ingest").netlist.SubcktId;
const Circuit = @import("cells.zig").Circuit;
const Plan = @import("plan.zig").Plan;

/// A pair's layout graph rows, in its cell's frame. Run `k` is the drawn
/// device rows from `first[k]` to the next run's, drawn by `cell[k]`;
/// `kept[c]` places the graph's cell device `c`. A null place left `i64`.
pub const Where = struct {
    first: std.ArrayList(u32) = .empty,
    cell: std.ArrayList(CellId) = .empty,
    place: std.ArrayList(?Place) = .empty,
    kept: std.ArrayList(?Place) = .empty,
    kept_cell: std.ArrayList(CellId) = .empty,

    /// The run of drawn device `row`. Asserts there is one.
    pub fn runOf(w: *const Where, row: u32) usize {
        const past = std.sort.upperBound(u32, w.first.items, row, struct {
            fn order(want: u32, item: u32) std.math.Order {
                return std.math.order(want, item);
            }
        }.order);
        assert(past > 0);
        return past - 1;
    }
};

/// Pair `p`'s layout side into `out` (empty on entry).
pub fn layoutInto(arena: Allocator, pl: *const Plan, circuits: []const Circuit, p: u32, out: *Where) Allocator.Error!void {
    assert(out.first.items.len == 0 and out.kept.items.len == 0);
    var row: u32 = 0;
    try walk(arena, pl, circuits, p, pl.pairs.layout.items[p], .identity, &row, out);
}

/// Pair `p`'s kept reference instances, one netlist row per cell device of
/// its reference graph, into `out` (empty on entry).
pub fn instancesInto(arena: Allocator, pl: *const Plan, p: u32, out: *std.ArrayList(u32)) Allocator.Error!void {
    assert(out.items.len == 0);
    try instances(arena, pl, p, pl.pairs.reference.items[p], out);
}

/// Per pair, where the first placement of its cell lies in the top, parents
/// first as `pl.order` has them; null for a pair in no compared one.
pub fn topPlaces(arena: Allocator, pl: *const Plan, circuits: []const Circuit) Allocator.Error![]const ?Place {
    const places = try arena.alloc(?Place, pl.pairs.layout.items.len);
    @memset(places, null);
    places[pl.order.items[0]] = .identity;
    for (pl.order.items) |p| {
        const at = places[p] orelse continue;
        var where: Where = .{};
        try layoutInto(arena, pl, circuits, p, &where);
        for (where.kept.items, where.kept_cell.items) |place, cell| {
            const slot = &places[pl.pairs.of_cell[@backingInt(cell)]];
            if (slot.* == null) slot.* = Place.compose(at, place orelse continue);
        }
    }
    return places;
}

// ---- private ----

fn walk(arena: Allocator, pl: *const Plan, circuits: []const Circuit, p: u32, cell: CellId, at: ?Place, row: *u32, out: *Where) Allocator.Error!void {
    const drawn = circuits[@backingInt(cell)].extracted.devices.len();
    if (drawn != 0) {
        try out.first.append(arena, row.*);
        try out.cell.append(arena, cell);
        try out.place.append(arena, at);
        row.* += drawn;
    }
    for (pl.work.cells[@backingInt(cell)].refs.items) |r| {
        const kept = pl.keeps(p, pl.pairs.of_cell[@backingInt(r.child)]);
        for (0..r.count()) |e| {
            const place: ?Place = if (at) |a| Place.compose(a, r.element(@intCast(e))) else null;
            if (kept) {
                try out.kept.append(arena, place);
                try out.kept_cell.append(arena, r.child);
            } else try walk(arena, pl, circuits, p, r.child, place, row, out);
        }
    }
}

fn instances(arena: Allocator, pl: *const Plan, p: u32, s: SubcktId, out: *std.ArrayList(u32)) Allocator.Error!void {
    for (pl.instancesOf(s)) |i| {
        const callee = pl.netlist.instance_of.items[i];
        if (pl.keeps(p, pl.pairs.of_subckt[@backingInt(callee)])) try out.append(arena, i) else try instances(arena, pl, p, callee, out);
    }
}
