//! Which placements each compared pair keeps whole, and which pairs are
//! compared. A placement of a cell with no partner is inlined into its
//! parent on its side. A pair placed a different number of times in a
//! parent pair on the two sides (the layout expanded a placement it could
//! not keep, or the designer flattened a block) is inlined into that
//! parent on both sides, its own placements then counted in its place,
//! until every kept pair balances (Calibre's expand-unbalanced). The
//! pairs a compared pair keeps are compared in turn, from the tops down.
//!
//! Six questions:
//! 1. In/out: the pairs, the working layout hierarchy, the reference →
//!    `Plan`: the inlined (parent pair, child pair) set and the compared
//!    pairs, parents first.
//! 2. How many: at most pairs² inlined entries; one compared row per pair.
//! 3. How wide: pair rows `u32`; placement counts `u64`, saturating
//!    (a layout array of arrays places past 2^32).
//! 4. Access: `keeps(p, q)` by key; the per-subcircuit instance and net
//!    indexes by row.
//! 5. Lifetime: one LVS stage, in its arena.
//! 6. Parallel: none; each pair balances on its own, so pairs could.
//!
//! Contents:
//! - `pub const Plan = struct`, `Plan.keeps(pl: *const Plan, p: u32, q: u32) bool`,
//!   `Plan.instancesOf(pl: *const Plan, s: SubcktId) []const u32`, `Plan.netsOf(pl: *const Plan, s: SubcktId) []const u32`
//! - `pub const Switches = struct`
//! - `pub fn planInto(arena: Allocator, pairs: *const Pairs, work: *const Work, netlist: *const Netlist, switches: Switches, out: *Plan) Allocator.Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const CellId = geom.hier.CellId;
const ingest = @import("ingest");
const Netlist = ingest.netlist.Netlist;
const SubcktId = ingest.netlist.SubcktId;
const pairs_ = @import("pairs.zig");
const Pairs = pairs_.Pairs;
const none = pairs_.none;
const Work = @import("work.zig").Work;

/// The decisions (module doc) and the reference indexes the graphs read.
pub const Plan = struct {
    pairs: *const Pairs,
    work: *const Work,
    netlist: *const Netlist,
    /// Per subcircuit, its instance rows (CSR).
    inst_start: []u32 = &.{},
    inst: []u32 = &.{},
    /// Per subcircuit, its net rows in row order (CSR); per net row, its
    /// place among them (`fromReferenceInto`'s net numbering).
    net_start: []u32 = &.{},
    net_row: []u32 = &.{},
    rank: []u32 = &.{},
    /// `(parent pair << 32) | child pair` for each child inlined.
    inlined: std.AutoHashMapUnmanaged(u64, void) = .empty,
    /// The pairs compared, each after every pair placing it.
    order: std.ArrayList(u32) = .empty,
    /// Per pair, from the switches (`Switches`): compared inside its
    /// parents for being small; keeping nothing placed in it whole; kept
    /// whole whatever those say.
    small: []bool = &.{},
    inside: []bool = &.{},
    preserved: []bool = &.{},

    /// Whether pair `p`'s graphs keep a placement of a cell of pair `q`
    /// whole; never for a cell with no pair.
    pub fn keeps(pl: *const Plan, p: u32, q: u32) bool {
        assert(p < pl.pairs.count());
        if (q == none or pl.inlined.contains(key(p, q))) return false;
        return pl.preserved[q] or !(pl.small[q] or pl.inside[p]);
    }

    pub fn instancesOf(pl: *const Plan, s: SubcktId) []const u32 {
        const i = @backingInt(s);
        return pl.inst[pl.inst_start[i]..pl.inst_start[i + 1]];
    }

    pub fn netsOf(pl: *const Plan, s: SubcktId) []const u32 {
        const i = @backingInt(s);
        return pl.net_row[pl.net_start[i]..pl.net_start[i + 1]];
    }
};

/// The deck's hierarchy switches (`LvsControls.flatten_small` and the
/// rest, ingest/deck/tables.zig), and each pair's layout cell name, which
/// the patterns match.
pub const Switches = struct {
    flatten_small: u32 = 0,
    expand_unbalanced: bool = true,
    flatten_inside: []const []const u8 = &.{},
    preserve_cells: []const []const u8 = &.{},
    names: []const []const u8,
};

/// Balances every pair under `switches` and lists the compared ones into
/// `out`.
pub fn planInto(arena: Allocator, pairs: *const Pairs, work: *const Work, netlist: *const Netlist, switches: Switches, out: *Plan) Allocator.Error!void {
    assert(switches.names.len == pairs.count());
    out.* = .{ .pairs = pairs, .work = work, .netlist = netlist };
    const cells = netlist.subcktCount();
    try groupInto(arena, netlist.instance_subckt.items, cells, &out.inst_start, &out.inst);
    try switchesInto(arena, out, switches);
    try groupInto(arena, netlist.net_subckt.items, cells, &out.net_start, &out.net_row);
    out.rank = try arena.alloc(u32, netlist.net_subckt.items.len);
    for (0..cells) |s| for (out.netsOf(@fromBackingInt(@intCast(s))), 0..) |row, k| {
        out.rank[row] = @intCast(k);
    };
    const n = pairs.count();
    const layout = try arena.alloc(u64, n);
    const reference = try arena.alloc(u64, n);
    // Per pair, its layout cell's place in `topo`: a parent's is later.
    const height = try arena.alloc(u32, n);
    @memset(height, 0);
    for (work.hs.topo.items, 0..) |cell, at| {
        const q = pairs.of_cell[@backingInt(cell)];
        if (q != none) height[q] = @intCast(at);
    }
    if (switches.expand_unbalanced) for (0..n) |p| {
        // Each round inlines one more pair, the highest unbalanced one:
        // its placements' contents may balance the pairs below it.
        var rounds: u32 = 0;
        while (rounds <= n) : (rounds += 1) {
            try countsInto(arena, out, @intCast(p), layout, reference);
            var pick: u32 = none;
            for (layout, reference, 0..) |l, r, q| {
                if (l == r or !out.keeps(@intCast(p), @intCast(q))) continue;
                if (pick == none or height[q] > height[pick]) pick = @intCast(q);
            }
            if (pick == none) break;
            try out.inlined.put(arena, key(@intCast(p), pick), {});
        } else unreachable;
    };
    // From the tops down: a pair is compared when a compared pair keeps it.
    const compared = try arena.alloc(bool, n);
    @memset(compared, false);
    compared[0] = true;
    var topo = std.mem.reverseIterator(work.hs.topo.items);
    while (topo.next()) |cell| {
        const p = pairs.of_cell[@backingInt(cell)];
        if (p == none or !compared[p]) continue;
        try out.order.append(arena, p);
        try countsInto(arena, out, p, layout, reference);
        for (layout, compared) |l, *c| c.* = c.* or l > 0;
    }
    assert(out.order.items[0] == 0);
}

// ---- private ----

/// Each pair's small, inside and preserved flags.
fn switchesInto(arena: Allocator, pl: *Plan, s: Switches) Allocator.Error!void {
    const n = pl.pairs.count();
    pl.small = try arena.alloc(bool, n);
    pl.inside = try arena.alloc(bool, n);
    pl.preserved = try arena.alloc(bool, n);
    const flat = try arena.alloc(?u64, pl.netlist.subcktCount());
    @memset(flat, null);
    for (pl.small, pl.inside, pl.preserved, s.names, pl.pairs.reference.items, 0..) |*small, *inside, *kept, name, subckt, q| {
        kept.* = for (s.preserve_cells) |pattern| (if (ingest.globMatches(pattern, name)) break true) else false;
        inside.* = for (s.flatten_inside) |pattern| (if (ingest.globMatches(pattern, name)) break true) else false;
        small.* = q != 0 and s.flatten_small > 0 and flatDevices(pl, subckt, flat) < s.flatten_small;
    }
}

/// The devices subcircuit `s` holds flattened, saturating; `memo` per
/// subcircuit. The hierarchy is acyclic (the reader refuses a cycle).
fn flatDevices(pl: *const Plan, s: SubcktId, memo: []?u64) u64 {
    if (memo[@backingInt(s)]) |done| return done;
    const devices = pl.netlist.devicesOf(s);
    var sum: u64 = devices[1] - devices[0];
    for (pl.instancesOf(s)) |i| sum +|= flatDevices(pl, pl.netlist.instance_of.items[i], memo);
    memo[@backingInt(s)] = sum;
    return sum;
}

fn key(p: u32, q: u32) u64 {
    return (@as(u64, p) << 32) | q;
}

/// How many placements of each pair pair `p`'s graphs keep, per side.
fn countsInto(arena: Allocator, pl: *const Plan, p: u32, layout: []u64, reference: []u64) Allocator.Error!void {
    const memo_l = try arena.alloc(?[]u64, pl.work.cells.len);
    @memset(memo_l, null);
    const memo_r = try arena.alloc(?[]u64, pl.netlist.subcktCount());
    @memset(memo_r, null);
    @memcpy(layout, try layoutCounts(arena, pl, p, pl.pairs.layout.items[p], memo_l));
    @memcpy(reference, try referenceCounts(arena, pl, p, pl.pairs.reference.items[p], memo_r));
}

/// Per pair, the placements of it that `cell`'s content keeps once
/// placed in pair `p`'s layout graph: its own, and its inlined cells'.
fn layoutCounts(arena: Allocator, pl: *const Plan, p: u32, cell: CellId, memo: []?[]u64) Allocator.Error![]u64 {
    if (memo[@backingInt(cell)]) |done| return done;
    const out = try arena.alloc(u64, pl.pairs.count());
    @memset(out, 0);
    for (pl.work.cells[@backingInt(cell)].refs.items) |r| {
        const q = pl.pairs.of_cell[@backingInt(r.child)];
        if (pl.keeps(p, q)) {
            out[q] +|= r.count();
            continue;
        }
        assert(r.child != cell);
        const inner = try layoutCounts(arena, pl, p, r.child, memo);
        for (out, inner) |*o, i| o.* +|= i *| r.count();
    }
    memo[@backingInt(cell)] = out;
    return out;
}

/// `layoutCounts` for the reference.
fn referenceCounts(arena: Allocator, pl: *const Plan, p: u32, s: SubcktId, memo: []?[]u64) Allocator.Error![]u64 {
    if (memo[@backingInt(s)]) |done| return done;
    const out = try arena.alloc(u64, pl.pairs.count());
    @memset(out, 0);
    for (pl.instancesOf(s)) |i| {
        const callee = pl.netlist.instance_of.items[i];
        const q = pl.pairs.of_subckt[@backingInt(callee)];
        if (pl.keeps(p, q)) {
            out[q] +|= 1;
            continue;
        }
        assert(callee != s);
        const inner = try referenceCounts(arena, pl, p, callee, memo);
        for (out, inner) |*o, i_| o.* +|= i_;
    }
    memo[@backingInt(s)] = out;
    return out;
}

/// Rows `0..owner.len` grouped by owner, CSR, rows ascending in a group.
fn groupInto(arena: Allocator, owner: []const SubcktId, groups: u32, start: *[]u32, rows: *[]u32) Allocator.Error!void {
    start.* = try arena.alloc(u32, @as(usize, groups) + 1);
    @memset(start.*, 0);
    for (owner) |o| start.*[@backingInt(o) + 1] += 1;
    for (1..start.len) |g| start.*[g] += start.*[g - 1];
    rows.* = try arena.alloc(u32, owner.len);
    const cursor = try arena.dupe(u32, start.*[0..groups]);
    for (owner, 0..) |o, row| {
        rows.*[cursor[@backingInt(o)]] = @intCast(row);
        cursor[@backingInt(o)] += 1;
    }
    assert(start.*[groups] == owner.len);
}

// ---- tests ----

test "a pair placed once more on one side is inlined there, its children then balance, and the switches say otherwise" {
    // Oracle: hand-worked. Layout TOP places A twice and B once (one A
    // expanded by the extraction: its B came up into TOP); reference TOP
    // places A three times; A places B once on both sides. TOP keeps A
    // twice against three: unbalanced, so A is inlined into TOP on both
    // sides, leaving B three times on each; A is not compared; B is.
    const gpa = std.testing.allocator;
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var hs: geom.hier.HierStore = .empty;
    try hs.topo.appendSlice(arena, &.{ @fromBackingInt(2), @fromBackingInt(1), @fromBackingInt(0) });
    const cells = try arena.alloc(@import("work.zig").Cell, 3);
    for (cells) |*c| c.* = .{};
    const ref = struct {
        fn of(child: u32, cols: u32) @import("work.zig").Ref {
            return .{ .child = @fromBackingInt(child), .place = .identity, .cols = cols, .rows = 1, .col_step = .{ 10, 0 }, .row_step = .{ 0, 0 } };
        }
    };
    try cells[0].refs.appendSlice(arena, &.{ ref.of(1, 2), ref.of(2, 1) });
    try cells[1].refs.append(arena, ref.of(2, 1));
    const work: Work = .{ .hs = &hs, .cells = cells };
    var n: Netlist = .{};
    for (0..3) |s| {
        try n.subckt_name.append(arena, @fromBackingInt(@intCast(s)));
    }
    // Instances: TOP places A three times, A places B.
    for ([_][2]u32{ .{ 1, 0 }, .{ 1, 0 }, .{ 1, 0 }, .{ 2, 1 } }) |i| {
        try n.instance_of.append(arena, @fromBackingInt(i[0]));
        try n.instance_subckt.append(arena, @fromBackingInt(i[1]));
    }
    const of = try arena.dupe(u32, &.{ 0, 1, 2 });
    var pairs: Pairs = .{ .of_cell = of, .of_subckt = of };
    for (0..3) |k| {
        try pairs.layout.append(arena, @fromBackingInt(@intCast(k)));
        try pairs.reference.append(arena, @fromBackingInt(@intCast(k)));
    }
    var pl: Plan = undefined;
    try planInto(arena, &pairs, &work, &n, .{ .names = &.{ "TOP", "A", "B" } }, &pl);
    try std.testing.expect(!pl.keeps(0, 1));
    try std.testing.expect(pl.keeps(0, 2));
    try std.testing.expect(pl.keeps(1, 2));
    try std.testing.expectEqualSlices(u32, &.{ 0, 2 }, pl.order.items);
    // Switches. Unbalanced pairs kept: every placement whole.
    const names: []const []const u8 = &.{ "TOP", "A", "B" };
    try planInto(arena, &pairs, &work, &n, .{ .expand_unbalanced = false, .names = names }, &pl);
    try std.testing.expect(pl.keeps(0, 1) and pl.keeps(0, 2) and pl.keeps(1, 2));
    try std.testing.expectEqualSlices(u32, &.{ 0, 1, 2 }, pl.order.items);
    // Flattened inside TOP: nothing kept, only TOP compared.
    try planInto(arena, &pairs, &work, &n, .{ .flatten_inside = &.{"T*"}, .names = names }, &pl);
    try std.testing.expect(!pl.keeps(0, 1) and !pl.keeps(0, 2));
    try std.testing.expectEqualSlices(u32, &.{0}, pl.order.items);
    // A preserved cell stays a placement inside a flattened one.
    try planInto(arena, &pairs, &work, &n, .{ .expand_unbalanced = false, .flatten_inside = &.{"TOP"}, .preserve_cells = &.{"?"}, .names = names }, &pl);
    try std.testing.expect(pl.keeps(0, 1) and pl.keeps(0, 2));
}
