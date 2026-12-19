//! The `thermal_map` rule (catalog ERC-E15): the die's thermal map over the
//! supply grid the DC EM rules read, co-solved with it (couple.zig), and
//! what `em_thermal` then reads. In: the grid, the intent, the process
//! (the layers' `pex` heights and thicknesses), the die, the table. Out:
//! one finding per grid edge hotter than `max_temperature` (measured and
//! limit in kelvin), a finding at the hottest edge when the co-solve ran
//! away (the growth of its change against 1) or reached its pass cap (the
//! last change against `tolerance`), one run per row, and the map for
//! `em_thermal`: ready only when it converged.
//!
//! The stack: the substrate slab, then one slab per listed layer from the
//! top of the layer below (the substrate's top for the first) to the
//! layer's own top, `height + thickness`. A row refuses, failing closed,
//! when a listed layer states no positive thickness, the tops do not rise,
//! the die holds more than `map.max_cells` cells, or a current flows on a
//! layer the row does not list. As every grid rule, it refuses on a failed
//! grid solve or a budget the grid never reached, and skips without a
//! supply or usable intent.
//!
//! Contents:
//! - `pub const MapRead = union(enum) { none, failed, ready: Ready }`, `pub const Ready = struct`
//! - `pub fn checkThermalMap(r: Record, power: Power, intent: *const IntentMap, process: Process, die: Bbox, t: *const ThermalMapTable, heat: Heat, out: *Coupled, exported: ?*ThermalOut) Allocator.Error!MapRead`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Bbox = geom.Bbox;
const LayerId = geom.LayerId;
const Measurement = @import("../../report.zig").Measurement;
const Record = @import("../head.zig").Record;
const IntentMap = @import("../facts.zig").IntentMap;
const power_ = @import("../power/root.zig");
const Power = power_.grid.Power;
const PowerSolution = power_.grid.PowerSolution;
const PowerGrid = power_.grid.PowerGrid;
const PowerDiag = power_.grid.PowerDiag;
const Process = power_.grid.Process;
const discardedBudget = power_.extract.discardedBudget;
const current = @import("../electrical/current.zig");
const Head = current.Head;
const ThermalMapTable = @import("tables.zig").ThermalMapTable;
const map = @import("map.zig");
const Stack = map.Stack;
const couple = @import("couple.zig");
const Coupled = couple.Coupled;
const out_ = @import("out.zig");
const Heat = out_.Heat;
const ThermalOut = out_.ThermalOut;

/// What `em_thermal` reads of the map: none requested (each wire at its
/// own quasi-1-D rise), a map that could not be trusted (refused, ran away
/// or stopped at its cap: `em_thermal` refuses), or the converged map.
pub const MapRead = union(enum) { none, failed, ready: Ready };

/// A converged map: each grid edge's temperature, K, and the grid solved
/// at those temperatures' resistances.
pub const Ready = struct { edge_k: []const f64, solution: *const PowerSolution };

/// Runs the table's row (at most one: one map per run) into `out`, which
/// the returned `Ready` borrows, with the caller's `heat` on the die; a
/// converged map is also copied into `exported`, when given, for the
/// report.
pub fn checkThermalMap(r: Record, power: Power, intent: *const IntentMap, process: Process, die: Bbox, t: *const ThermalMapTable, heat: Heat, out: *Coupled, exported: ?*ThermalOut) Allocator.Error!MapRead {
    const rows = t.head.len();
    if (rows == 0) return .none;
    assert(rows == 1 and t.layer_start.items.len == 2);
    const id = t.head.rule.items[0];
    const head: Head = .{ .rule = id, .severity = t.head.severity.items[0] };
    const before = r.out.len();
    const grid = switch (power) {
        .failed => return refuse(r, id, before),
        .no_supply => return skip(r, t),
        .solved => |s| s.grid,
    };
    if (!intent.isUsable()) return skip(r, t);
    if (try discardedBudget(r.gpa, grid, intent)) return refuse(r, id, before);
    const gpa = r.gpa;
    const layers = t.layer.items;
    const slabs = layers.len + 1;
    const thickness = try gpa.alloc(f64, slabs);
    defer gpa.free(thickness);
    const conductivity = try gpa.alloc(f64, slabs);
    defer gpa.free(conductivity);
    var table_len: usize = process.stack.thickness_nm.len;
    for (grid.edge_layer.items) |l| table_len = @max(table_len, @as(usize, @backingInt(l)) + 1);
    for (grid.node_layer.items) |l| table_len = @max(table_len, @as(usize, @backingInt(l)) + 1);
    const slab_of_layer = try gpa.alloc(u8, table_len);
    defer gpa.free(slab_of_layer);
    const tcr = try gpa.alloc(f64, table_len);
    defer gpa.free(tcr);
    const stack = stackOf(process, die, t, thickness, conductivity, slab_of_layer, tcr) orelse return refuse(r, id, before);
    var diag: PowerDiag = .{};
    const c: couple.Coupling = .{ .slab_of_layer = slab_of_layer, .tcr = tcr, .device_k_per_w = t.device_thermal_resistance.items[0], .tolerance_k = t.tolerance.items[0], .max_iterations = t.max_iterations.items[0], .heat = heat };
    const verdict = couple.coupleInto(gpa, grid, stack, c, out, &diag) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return refuse(r, id, before),
    };
    // A grid without edges changes nothing, so converges on its first pass.
    switch (verdict) {
        .converged => {},
        .runaway => |growth| try current.edgeViolation(r, grid, @intCast(std.mem.indexOfMax(f64, out.edge_k.items)), head, Measurement.ratio(growth), Measurement.ratio(1.0)),
        .capped => |change| try current.edgeViolation(r, grid, @intCast(std.mem.indexOfMax(f64, out.edge_k.items)), head, Measurement.ratio(change), Measurement.ratio(c.tolerance_k)),
    }
    // A run away has no temperatures to hold a wire to.
    if (verdict != .runaway) try hotEdges(r, grid, head, out.edge_k.items, t.max_temperature.items[0].raw);
    try r.run(id, before, .ran, grid.edgeCount());
    if (verdict == .converged) if (exported) |e| try out_.fillInto(gpa, id, grid, stack, out, e);
    return switch (verdict) {
        .converged => .{ .ready = .{ .edge_k = out.edge_k.items, .solution = &out.solution } },
        .runaway, .capped => .failed,
    };
}

// ---- private ----

fn refuse(r: Record, id: geom.StrId, before: u32) Allocator.Error!MapRead {
    try r.run(id, before, .refused, 0);
    return .failed;
}

fn skip(r: Record, t: *const ThermalMapTable) Allocator.Error!MapRead {
    try r.skipRows(&t.head);
    return .failed;
}

/// The row's stack over the die, its slabs' thicknesses and conductivities
/// into the two slices, and each layer's slab and coefficient into the
/// per-layer ones; null when the row cannot pose one (see the header).
fn stackOf(process: Process, die: Bbox, t: *const ThermalMapTable, thickness: []f64, conductivity: []f64, slab_of_layer: []u8, tcr: []f64) ?Stack {
    const layers = t.layer.items;
    assert(thickness.len == layers.len + 1 and slab_of_layer.len == tcr.len);
    if (die.isEmpty() or layers.len + 1 >= map.no_slab) return null;
    @memset(slab_of_layer, map.no_slab);
    @memset(tcr, 0.0);
    thickness[0] = process.grid.toLength(t.substrate_thickness.items[0]).raw * 1e-9;
    conductivity[0] = t.substrate_conductivity.items[0];
    var below: f64 = 0.0;
    for (layers, t.conductivity.items, t.tcr.items, 1..) |layer, k, alpha, slab| {
        const l = @backingInt(layer);
        if (l >= process.stack.thickness_nm.len or l >= process.stack.height_nm.len) return null;
        const own = process.stack.thickness_nm[l];
        const top = process.stack.height_nm[l] + own;
        if (!(own > 0.0 and top > below and std.math.isFinite(top))) return null;
        thickness[slab] = (top - below) * 1e-9;
        conductivity[slab] = k;
        below = top;
        slab_of_layer[l] = @intCast(slab);
        tcr[l] = alpha;
    }
    const cell = t.cell.items[0];
    const nx: u64 = @intCast(@divFloor(die.xhi - die.xlo + cell - 1, cell));
    const ny: u64 = @intCast(@divFloor(die.yhi - die.ylo + cell - 1, cell));
    if (@max(nx, 1) * @max(ny, 1) * thickness.len > map.max_cells) return null;
    return .{
        .grid = process.grid,
        .origin = .{ .x = die.xlo, .y = die.ylo },
        .cell = cell,
        .nx = @intCast(@max(nx, 1)),
        .ny = @intCast(@max(ny, 1)),
        .thickness_m = thickness,
        .conductivity = conductivity,
        .sink_k = t.sink_temperature.items[0].raw,
        .film = t.film_coefficient.items[0],
        .ambient_k = t.ambient_temperature.items[0].raw,
    };
}

/// One finding per edge hotter than `max_k`.
fn hotEdges(r: Record, grid: *const PowerGrid, head: Head, edge_k: []const f64, max_k: f64) Allocator.Error!void {
    const limit = Measurement.ratio(max_k);
    for (edge_k, 0..) |k, e| {
        const measured = Measurement.ratio(k);
        if (measured.violates(limit, .maximum)) try current.edgeViolation(r, grid, @intCast(e), head, measured, limit);
    }
}
