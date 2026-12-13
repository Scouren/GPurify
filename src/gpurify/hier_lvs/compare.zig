//! The comparison cell pair by cell pair (report ids L22, S02; catalog
//! LVS-010, LVS-017): the correspondence (pairs.zig), the balance
//! (plan.zig), then each compared pair's two graphs built from the top
//! down, so a pair knows which of its pins its parents use, and compared
//! from the bottom up with `lvs.compareTraced`, so a parent knows each
//! kept child's pins in the order of its reference ports: the reference
//! net a layout pin paired with names its position. A pin that paired
//! with no used port comes after the ports, so the parent cannot pair it
//! with any. A parent compares whatever its children concluded, each kept
//! placement a box on its pins.
//!
//! Six questions:
//! 1. In/out: the per-cell extraction, the reference, the deck's controls
//!    → `Compared`: per compared pair its graphs, its comparison and
//!    whether a cell it keeps failed; the verdict.
//! 2. How many: one row per compared pair; pin tables one entry per net
//!    class of each paired layout cell.
//! 3. How wide: pair rows `u32`; pin positions `u32`, at most
//!    `max_cell_pins` per cell (what a role holds).
//! 4. Access: rows in `Plan.order` (parents first), walked both ways.
//! 5. Lifetime: one LVS stage, in its arena.
//! 6. Parallel: none; a parent waits for its children's pins.
//!
//! Contents:
//! - `pub const Inputs = struct`, `pub const Error`
//! - `pub const Compared = struct`, `Compared.rowOf(c: *const Compared, pair: u32) u32`
//! - `pub fn compareInto(arena: Allocator, in: Inputs, out: *Compared) Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Grid = geom.Grid;
const StrId = geom.StrId;
const StrTable = geom.StrTable;
const CellId = geom.hier.CellId;
const ingest = @import("ingest");
const Netlist = ingest.netlist.Netlist;
const SubcktId = ingest.netlist.SubcktId;
const LvsControls = ingest.deck.LvsControls;
const lvs = @import("check").lvs;
const Graph = lvs.Graph;
const Circuit = @import("cells.zig").Circuit;
const Work = @import("work.zig").Work;
const pairs_ = @import("pairs.zig");
const Pairs = pairs_.Pairs;
const plan_ = @import("plan.zig");
const Plan = plan_.Plan;
const cellgraph = @import("cellgraph.zig");
const CellGraph = cellgraph.CellGraph;
const none = cellgraph.none;
const layout_graph = @import("layout_graph.zig");
const reference_graph = @import("reference_graph.zig");

/// What `compareInto` reads: the layout as `extractInto` left it (its
/// work hierarchy, circuits and the cells its top places), each layout
/// cell's name by row, the reference and its top, the deck's controls,
/// and the comparison options the flat comparison would take.
pub const Inputs = struct {
    work: *const Work,
    circuits: []const Circuit,
    order: []const CellId,
    layout_top: CellId,
    cell_name: []const StrId,
    netlist: *const Netlist,
    reference_top: SubcktId,
    controls: *const LvsControls,
    options: lvs.CompareOptions,
    strings: *const StrTable,
    grid: ?Grid,
};

pub const Error = reference_graph.Error || error{
    /// An `lvs swappable` row names a pin that is no port of its cell.
    UnknownSwappablePin,
};

/// The comparison (module doc). Rows are `plan.order`'s. Lives in the
/// arena `compareInto` took, and reads `Inputs.work`, which must outlive it.
pub const Compared = struct {
    pairs: *const Pairs = undefined,
    plan: *const Plan = undefined,
    verdict: lvs.Verdict = .match,
    layout: []CellGraph = &.{},
    reference: []CellGraph = &.{},
    traced: []lvs.Traced = &.{},
    /// Whether a placement the row keeps whole is of a pair that did not
    /// match, or holds one that did not.
    holds_failing: []bool = &.{},
    /// Per pair, the row it was compared in, or `none`.
    row_of: []u32 = &.{},

    pub fn rowOf(c: *const Compared, pair: u32) u32 {
        return c.row_of[pair];
    }
};

/// Per pair and side, which of its pins its parents keep.
const Marks = struct { layout: [][]bool, reference: [][]bool };

/// Compares every pair the plan names into `out`.
pub fn compareInto(arena: Allocator, in: Inputs, out: *Compared) Error!void {
    out.* = .{};
    const pairs = try arena.create(Pairs);
    const plan = try arena.create(Plan);
    out.pairs = pairs;
    out.plan = plan;
    var reached: std.ArrayList(SubcktId) = .empty;
    try pairs_.reachedInto(arena, in.netlist, in.reference_top, &reached);
    try pairs_.pairInto(arena, .{
        .cell_name = in.cell_name,
        .cells = in.order,
        .layout_top = in.layout_top,
        .netlist = in.netlist,
        .subckts = reached.items,
        .reference_top = in.reference_top,
    }, in.controls.same_cells, in.strings, pairs);
    try plan_.planInto(arena, pairs, in.work, in.netlist, plan);
    const order = plan.order.items;
    const n = pairs.count();
    const models = try arena.alloc(StrId, n);
    for (models, pairs.reference.items) |*m, s| m.* = in.netlist.subckt_name.items[@backingInt(s)];
    const swap = try swapRoots(arena, in.netlist, pairs.reference.items, models, in.controls.swappable);
    var marks: Marks = .{ .layout = try arena.alloc([]bool, n), .reference = try arena.alloc([]bool, n) };
    for (0..n) |q| {
        marks.layout[q] = try arena.alloc(bool, in.circuits[@backingInt(pairs.layout.items[q])].netCount());
        marks.reference[q] = try arena.alloc(bool, in.netlist.portsOf(pairs.reference.items[q]).len);
        @memset(marks.layout[q], false);
        @memset(marks.reference[q], false);
    }
    out.row_of = try arena.alloc(u32, n);
    @memset(out.row_of, none);
    for (order, 0..) |p, row| out.row_of[p] = @intCast(row);

    // Top down: each pair's parents have marked the pins they use.
    out.layout = try arena.alloc(CellGraph, order.len);
    out.reference = try arena.alloc(CellGraph, order.len);
    var cache: layout_graph.Cache = try .init(arena, @intCast(in.circuits.len));
    const ref_cache = try arena.alloc(?Graph, in.netlist.subcktCount());
    @memset(ref_cache, null);
    for (order, out.layout, out.reference) |p, *lg, *rg| {
        try layout_graph.layoutInto(arena, plan, in.circuits, &cache, p, models, in.strings, in.grid, marks.layout[p], marks.layout, lg);
        try reference_graph.referenceInto(arena, plan, ref_cache, p, models, swap, marks.reference[p], marks.reference, rg);
    }

    // Bottom up: each kept child's pins in its reference ports' order.
    const role_of = try arena.alloc([]u16, n);
    out.traced = try arena.alloc(lvs.Traced, order.len);
    out.holds_failing = try arena.alloc(bool, order.len);
    var row = order.len;
    while (row > 0) {
        row -= 1;
        const p = order[row];
        const lg = &out.layout[row];
        try assignRoles(arena, lg, role_of, swap);
        out.traced[row] = .{};
        try lvs.compareTraced(arena, &lg.g, &out.reference[row].g, in.options, in.controls, &out.traced[row]);
        out.holds_failing[row] = false;
        for (lg.cell_pair.items) |q| {
            const r = out.row_of[q];
            out.holds_failing[row] = out.holds_failing[row] or out.traced[r].verdict != .match or out.holds_failing[r];
        }
        if (p != 0) role_of[p] = try rolesOf(arena, in.netlist, plan, p, lg, &out.reference[row], &out.traced[row], marks.layout[p]);
    }
    out.verdict = .match;
    for (out.traced) |t| switch (t.verdict) {
        .match => {},
        .mismatch => if (out.verdict == .match) {
            out.verdict = .mismatch;
        },
        .inconclusive => out.verdict = t.verdict,
    };
}

// ---- private ----

/// Sets each layout cell device's pin roles from its pair's `role_of`
/// row, a swappable port's as its class's (`swap`), and rebuilds the net
/// side.
fn assignRoles(arena: Allocator, lg: *CellGraph, role_of: []const []u16, swap: []const []const u16) Allocator.Error!void {
    const first = if (lg.cellCount() == 0) 0 else lg.pinsOf(0)[0];
    for (lg.cell_pair.items, 0..) |q, k| {
        const span = lg.pinsOf(@intCast(k));
        for (span[0]..span[1]) |t| {
            const role = role_of[q][lg.pin.items[t - first]];
            lg.g.terminal_role.items[t] = .{ .pin = if (role < swap[q].len) swap[q][role] else role };
        }
    }
    try lvs.graph.transposeInto(arena, &lg.g, lg.g.netCount());
    lg.g.assertValid();
}

/// Per pair, each reference port's role under the deck's `lvs swappable`
/// rows (report id L26): its own position, or its class's lowest.
fn swapRoots(arena: Allocator, netlist: *const Netlist, subckts: []const SubcktId, models: []const StrId, rows: []const ingest.deck.Swappable) Error![]const []const u16 {
    assert(subckts.len == models.len);
    const out = try arena.alloc([]u16, subckts.len);
    var names: std.ArrayList(StrId) = .empty;
    for (out, subckts, models) |*row, s, model| {
        const ports = netlist.portsOf(s);
        // Kept whole, such a cell is refused (`TooManyPins`) before a role.
        if (ports.len > ingest.netlist.max_cell_pins) {
            row.* = &.{};
            continue;
        }
        names.clearRetainingCapacity();
        for (ports) |port| try names.append(arena, netlist.net_name.items[@backingInt(port)]);
        if (lvs.swappable.unknownPin(rows, model, names.items) != null) return error.UnknownSwappablePin;
        row.* = try arena.alloc(u16, ports.len);
        _ = lvs.swappable.rootsInto(rows, model, names.items, row.*);
    }
    assert(out.len == subckts.len);
    return out;
}

/// Pair `p`'s pin role per net class of its layout cell: the position of
/// the reference port its comparison paired the class's net with, else,
/// for a class its parents use, a position past every port, by class.
fn rolesOf(arena: Allocator, netlist: *const Netlist, pl: *const Plan, p: u32, lg: *const CellGraph, rg: *const CellGraph, t: *const lvs.Traced, used: []const bool) Error![]u16 {
    const subckt = pl.pairs.reference.items[p];
    const ports = netlist.portsOf(subckt);
    const port_of_rank = try arena.alloc(u32, pl.netsOf(subckt).len);
    @memset(port_of_rank, none);
    for (ports, 0..) |port, k| port_of_rank[pl.rank[@backingInt(port)]] = @intCast(k);
    const position = try arena.alloc(u32, used.len);
    @memset(position, none);
    if (t.reference_mate.items.len > 0) {
        const ref_devices: u32 = @intCast(t.reference_row_start.items.len - 1);
        const layout_devices: u32 = @intCast(t.layout_row_start.items.len - 1);
        for (t.reference_net_origin.items, 0..) |given, reduced| {
            const rank = rg.net_of.items[given];
            if (rank == none or port_of_rank[rank] == none) continue;
            const mate = t.reference_mate.items[ref_devices + reduced];
            if (mate == lvs.compare.unpaired) continue;
            assert(mate >= layout_devices);
            const class = lg.net_of.items[t.layout_net_origin.items[mate - layout_devices]];
            if (class != none) position[class] = port_of_rank[rank];
        }
    }
    const roles = try arena.alloc(u16, used.len);
    var extra: usize = ports.len;
    for (roles, position, used) |*r, at, u| {
        const want = if (at != none) at else if (u) blk: {
            extra += 1;
            break :blk extra - 1;
        } else 0;
        if (want >= ingest.netlist.max_cell_pins) return error.TooManyPins;
        r.* = @intCast(want);
    }
    return roles;
}
