//! The comparison cell pair by cell pair (report ids L22, S02; catalog
//! LVS-010, LVS-017): the correspondence (pairs.zig), the balance
//! (plan.zig), then each compared pair's two graphs built from the top
//! down, so a pair knows which of its pins its parents use, and compared
//! from the bottom up with `lvs.compareTraced`, so a parent knows each
//! kept child's pins in the order of its reference ports: the reference
//! net a layout pin paired with names its position. A pin that paired
//! with no port, on either side, takes one role shared by all such pins
//! (context.zig), so a parent compares a failing child as a black box by
//! its pins. Pins every parent joins outside share a net in the child's
//! own graphs, as the flat comparison sees them. A pin only a port of the
//! top reaches pairs nothing: the layout has that port only where a label
//! names it, the reference always, and the flat comparison pairs nets by
//! what is on them.
//!
//! Six questions:
//! 1. In/out: the per-cell extraction, the reference, the deck's controls
//!    → `Compared`: per compared pair its graphs, its comparison and
//!    whether a cell it keeps failed; the verdict.
//! 2. How many: one row per compared pair; pin tables one entry per net
//!    class of each paired layout cell.
//! 3. How wide: pair rows `u32`; pin positions `u32`, fewer than
//!    `context.wild` per kept cell (a role is `u16`).
//! 4. Access: rows in `Plan.order` (parents first), walked both ways.
//! 5. Lifetime: one LVS stage, in its arena.
//! 6. Parallel: none; a parent waits for its children's pins.
//!
//! Contents:
//! - `pub const Inputs = struct`, `pub const Error`
//! - `pub const Compared = struct`, `Compared.rowOf(c: *const Compared, pair: u32) u32`
//! - `pub fn compareInto(arena: Allocator, in: Inputs, out: *Compared) Error!void`
//! - `Drawn.bent(d: Drawn, row: u32) bool`, for `markBentGates`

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
const Use = cellgraph.Use;
const Port = cellgraph.Port;
const layout_graph = @import("layout_graph.zig");
const reference_graph = @import("reference_graph.zig");
const context = @import("context.zig");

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

/// Per pair and side, what its parents put on each of its pins.
const Marks = struct { layout: [][]Use, reference: [][]Use };

/// A cell graph's own devices, each in the circuit of the cell that drew it
/// (`lvs.records.markBentGates`).
const Drawn = struct {
    cell: *const CellGraph,
    circuits: []const Circuit,

    pub fn bent(d: Drawn, row: u32) bool {
        if (row >= d.cell.own) return false;
        const devices = &d.circuits[d.cell.origin_cell.items[row]].extracted.devices;
        return lvs.records.isBent(devices, @fromBackingInt(d.cell.origin_row.items[row]));
    }
};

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
    const names = try arena.alloc([]const u8, pairs.count());
    for (names, pairs.layout.items) |*name, cell| name.* = in.strings.resolve(in.cell_name[@backingInt(cell)]);
    try plan_.planInto(arena, pairs, in.work, in.netlist, .{
        .flatten_small = in.controls.flatten_small,
        .expand_unbalanced = in.controls.expand_unbalanced,
        .flatten_inside = in.controls.flatten_inside,
        .preserve_cells = in.controls.preserve_cells,
        .names = names,
    }, plan);
    const order = plan.order.items;
    const n = pairs.count();
    const models = try arena.alloc(StrId, n);
    for (models, pairs.reference.items) |*m, s| m.* = in.netlist.subckt_name.items[@backingInt(s)];
    const swap = try swapRoots(arena, in.netlist, pairs.reference.items, models, in.controls.swappable);
    var marks: Marks = .{ .layout = try arena.alloc([]Use, n), .reference = try arena.alloc([]Use, n) };
    for (0..n) |q| {
        marks.layout[q] = try arena.alloc(Use, in.circuits[@backingInt(pairs.layout.items[q])].netCount());
        marks.reference[q] = try arena.alloc(Use, in.netlist.portsOf(pairs.reference.items[q]).len);
        @memset(marks.layout[q], .unused);
        @memset(marks.reference[q], .unused);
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
    // First each pair's rows, its pins joined as its parents' rows join
    // them; then each graph, its ports the pins its parents' graphs keep.
    const joined = try arena.alloc(context.Joined, n);
    const joined_layout = try arena.alloc([]const u32, n);
    const joined_reference = try arena.alloc([]const u32, n);
    @memset(joined_layout, &.{});
    @memset(joined_reference, &.{});
    const lb = try arena.alloc(cellgraph.Builder, order.len);
    const rb = try arena.alloc(cellgraph.Builder, order.len);
    for (order, 0..) |p, row| {
        if (p != 0) {
            joined_layout[p] = try context.joinedInto(arena, lb[0..row], p, marks.layout[p].len);
            joined_reference[p] = try context.joinedInto(arena, rb[0..row], p, marks.reference[p].len);
        }
        joined[p] = .{ .layout = joined_layout[p], .reference = joined_reference[p] };
        try layout_graph.layoutInto(arena, plan, in.circuits, &cache, p, models, in.strings, in.grid, joined[p].layout, &lb[row]);
        try reference_graph.referenceInto(arena, plan, ref_cache, p, models, joined[p].reference, &rb[row]);
    }
    const top_layout = try topPortsOf(arena, &lb[0], &rb[0], in.controls.equivalence_points);
    const top_reference = try topPortsOf(arena, &rb[0], &lb[0], in.controls.equivalence_points);
    for (order, lb, rb, out.layout, out.reference) |p, *l, *r, *lg, *rg| {
        const pins_model: ?StrId = if (p == 0) null else models[p];
        lg.* = try l.finish(arena, if (p == 0) top_layout else try pinPortsOf(arena, l, marks.layout[p]), marks.layout, pins_model, joined_layout);
        rg.* = try r.finish(arena, if (p == 0) top_reference else try pinPortsOf(arena, r, marks.reference[p]), marks.reference, pins_model, joined_reference);
    }

    // Bottom up: each kept child's pins in its reference ports' order.
    const role_of = try arena.alloc(context.Roles, n);
    out.traced = try arena.alloc(lvs.Traced, order.len);
    out.holds_failing = try arena.alloc(bool, order.len);
    var row = order.len;
    while (row > 0) {
        row -= 1;
        const p = order[row];
        const lg = &out.layout[row];
        try assignRoles(arena, lg, role_of, swap, .layout);
        try assignRoles(arena, &out.reference[row], role_of, swap, .reference);
        out.traced[row] = .{};
        try lvs.compareTraced(arena, &lg.g, &out.reference[row].g, in.options, in.controls, &out.traced[row]);
        lvs.records.markBentGates(&out.traced[row], in.options.params, Drawn{ .cell = lg, .circuits = in.circuits });
        out.holds_failing[row] = false;
        for (lg.cell_pair.items) |q| {
            const r = out.row_of[q];
            out.holds_failing[row] = out.holds_failing[row] or out.traced[r].verdict != .match or out.holds_failing[r];
        }
        if (p != 0) role_of[p] = try context.rolesOf(arena, in.netlist, plan, p, lg, &out.reference[row], &out.traced[row], joined[p]);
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

/// A pair's pins below the top as its graph's ports.
fn pinPortsOf(arena: Allocator, b: *const cellgraph.Builder, used: []const Use) Allocator.Error![]const Port {
    assert(used.len == b.pin_net.len);
    var ports: std.ArrayList(Port) = .empty;
    for (used, b.pin_net) |u, net| if (u != .unused) try ports.append(arena, .{ .net = net, .use = u });
    return ports.items;
}

/// The top's ports on side `b`: its own, and a net a port of `other` is
/// named after, as the flat comparison protects one (`lvs.compareTraced`).
/// Each is a `.top_port`, unless `decisive` names pair nets (`lvs
/// equivalence_points`) and `other` has its name: that one pairs.
fn topPortsOf(arena: Allocator, b: *const cellgraph.Builder, other: *const cellgraph.Builder, decisive: bool) Allocator.Error![]const Port {
    const theirs = try arena.alloc(StrId, other.nets);
    const port_row = try arena.alloc(StrId, other.top_ports.len);
    const named = namesInto(theirs, other.net_name.items);
    var k: usize = 0;
    for (other.top_ports) |net| if (other.net_name.items[net]) |name| {
        port_row[k] = name;
        k += 1;
    };
    const port_names = port_row[0..k];
    std.mem.sortUnstable(StrId, port_names, {}, lessId);
    var ports: std.ArrayList(Port) = .empty;
    for (b.top_ports) |net| {
        const name = b.net_name.items[net];
        const pairs = decisive and name != null and contains(named, name.?);
        try ports.append(arena, .{ .net = net, .use = if (pairs) .joined else .top_port });
    }
    for (b.net_name.items, 0..) |name, net| if (name) |id| {
        if (contains(port_names, id)) try ports.append(arena, .{ .net = @intCast(net), .use = if (decisive) .joined else .top_port });
    };
    return ports.items;
}

/// The names of `from`, ascending, at the head of `into`.
fn namesInto(into: []StrId, from: []const ?StrId) []const StrId {
    assert(into.len == from.len);
    var k: usize = 0;
    for (from) |name| if (name) |id| {
        into[k] = id;
        k += 1;
    };
    std.mem.sortUnstable(StrId, into[0..k], {}, lessId);
    return into[0..k];
}

fn lessId(_: void, a: StrId, b: StrId) bool {
    return @backingInt(a) < @backingInt(b);
}

fn contains(sorted: []const StrId, id: StrId) bool {
    return std.sort.binarySearch(StrId, sorted, id, struct {
        fn order(want: StrId, item: StrId) std.math.Order {
            return std.math.order(@backingInt(want), @backingInt(item));
        }
    }.order) != null;
}

/// Sets each cell device's pin roles on `side` from its pair's
/// `role_of` row, a swappable port's as its class's (`swap`, report id
/// L26; `wild` stays), and rebuilds the net side.
fn assignRoles(arena: Allocator, cg: *CellGraph, role_of: []const context.Roles, swap: []const []const u16, side: lvs.Side) Allocator.Error!void {
    const first = if (cg.cellCount() == 0) 0 else cg.pinsOf(0)[0];
    for (cg.cell_pair.items, 0..) |q, k| {
        const roles = switch (side) {
            .layout => role_of[q].layout,
            .reference => role_of[q].reference,
        };
        const span = cg.pinsOf(@intCast(k));
        for (span[0]..span[1]) |t| {
            const role = roles[cg.pin.items[t - first]];
            cg.g.terminal_role.items[t] = .{ .pin = if (role < swap[q].len) swap[q][role] else role };
        }
    }
    try lvs.graph.transposeInto(arena, &cg.g, cg.g.netCount());
    cg.g.assertValid();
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
        if (ports.len >= context.wild) {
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
