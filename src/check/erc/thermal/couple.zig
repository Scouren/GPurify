//! Electro-thermal co-solve (catalog ERC-E15): the supply grid and the
//! die's thermal map solved in turn until they agree. Each pass sets every
//! edge's resistance to its layer's linear temperature coefficient at the
//! edge's last temperature, `R = R₀ (1 + α (T − T_sink))` (`R₀` the grid's
//! resistance, read as at the sink's temperature), solves the grid, puts
//! each edge's Joule heat `I² R` into the cells it runs through and each
//! loaded node's device power `I V` and each of the caller's `Heat`
//! sources into the substrate cell under it, and solves the map. An edge
//! then runs at the hottest cell it crosses, and an edge on a loaded node
//! at least at that node's device temperature, the
//! substrate cell's plus `P θ_dev` (`θ_dev` a deck value, K/W: FinFET and
//! gate-all-around self-heating). In: a grid, a `Stack`, a `Coupling`. Out:
//! each cell's and each edge's temperature, the last grid solution, and a
//! `Verdict`.
//!
//! The pass is a fixed-point (Picard) iteration on the edge temperatures.
//! With constant currents it is linear in the rise, `θₖ = c + a θₖ₋₁`,
//! `a = α I² R₀ θ_th`: it converges when `a < 1` and runs away otherwise,
//! the closed form `θ = c / (1 − a)` (Kitchin 1995). The run stops when the
//! largest change of any edge's temperature is at most `tolerance_k`
//! (`converged`), refuses to go on once a change is no smaller than the one
//! before (`runaway`, the ratio of the two: a contraction shrinks every
//! change), and stops at `max_iterations` passes (`capped`, the last
//! change). Each change is the solved difference of two passes, so the
//! tolerance must exceed both solves' accuracy (1e-10 of their right-hand
//! sides), which the rule's validation holds it to.
//!
//! Contents:
//! - `pub const Coupling = struct`, `pub const Verdict = union(enum) { converged: u32, capped: f64, runaway: f64 }`
//! - `pub const Coupled = struct`, `deinit`
//! - `pub const CoupleError`
//! - `pub fn coupleInto(gpa: Allocator, grid: *const PowerGrid, s: Stack, c: Coupling, out: *Coupled, diag: *PowerDiag) (CoupleError || Allocator.Error)!Verdict`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Point = geom.Point;
const Ohms = @import("../../report.zig").Ohms;
const power = @import("../power/root.zig");
const PowerGrid = power.grid.PowerGrid;
const PowerSolution = power.grid.PowerSolution;
const PowerError = power.grid.PowerError;
const PowerDiag = power.grid.PowerDiag;
const SolveScratch = power.solve.SolveScratch;
const map = @import("map.zig");
const Stack = map.Stack;
const no_slab = map.no_slab;
const Heat = @import("out.zig").Heat;

/// What the coupling reads per grid layer, and how it stops.
pub const Coupling = struct {
    /// Each layer's slab of the stack, by `LayerId`; `no_slab` where the
    /// map holds none.
    slab_of_layer: []const u8,
    /// Each layer's first-order temperature coefficient of resistance,
    /// 1/K, by `LayerId`.
    tcr: []const f64,
    /// A device's channel above the substrate cell under it, K/W.
    device_k_per_w: f64,
    tolerance_k: f64,
    max_iterations: u32,
    /// Heat the caller places on the die besides the grid's, each in the
    /// substrate cell under its point.
    heat: Heat = .{},
};

/// How the passes ended.
pub const Verdict = union(enum) {
    /// The largest change fell to the tolerance on this pass (1-based).
    converged: u32,
    /// The pass cap was reached: the last largest change, K.
    capped: f64,
    /// A change was no smaller than the one before: their ratio, at least 1.
    runaway: f64,
};

/// The co-solve's result and workspace, reused run after run.
/// Invariant after `coupleInto`: `cell_k` has a row per cell, `edge_k` and
/// `resistance` a row per grid edge.
pub const Coupled = struct {
    /// Each cell's temperature, K, the slabs bottom up, rows of `nx`.
    cell_k: std.ArrayList(f64) = .empty,
    /// Each grid edge's temperature, K.
    edge_k: std.ArrayList(f64) = .empty,
    /// The grid solved at the last pass's resistances.
    solution: PowerSolution = .{},
    /// Each grid edge's resistance on the last pass.
    resistance: std.ArrayList(Ohms) = .empty,
    /// Workspace: per cell watts; per edge the previous temperatures; the
    /// cells each edge heats (CSR) and its share of its heat in each.
    power_w: std.ArrayList(f64) = .empty,
    previous_k: std.ArrayList(f64) = .empty,
    reach_start: std.ArrayList(u32) = .empty,
    reach_cell: std.ArrayList(u32) = .empty,
    reach_share: std.ArrayList(f64) = .empty,
    /// Workspace: the grid's and the map's linear solves.
    electrical: SolveScratch = .{},
    thermal: SolveScratch = .{},

    pub fn deinit(c: *Coupled, gpa: Allocator) void {
        inline for (@typeInfo(Coupled).@"struct".field_names) |f| @field(c, f).deinit(gpa);
    }
};

/// Why a co-solve could not run: the grid's or the map's solve refused, or
/// edge `diag.at` lies on a layer the map holds no slab for (its heat has
/// nowhere to go).
pub const CoupleError = PowerError || error{NoSlab};

/// Solves the grid and the map in turn (see the header). Errors leave
/// `out` partly written. Asserts the coupling's per-layer tables cover
/// every grid layer and its stop is positive.
pub fn coupleInto(gpa: Allocator, grid: *const PowerGrid, s: Stack, c: Coupling, out: *Coupled, diag: *PowerDiag) (CoupleError || Allocator.Error)!Verdict {
    assert(c.slab_of_layer.len == c.tcr.len);
    assert(c.tolerance_k > 0.0 and c.max_iterations > 0);
    assert(c.heat.at.len == c.heat.watts.len);
    const edges = grid.edgeCount();
    const cells = s.cellCount();
    try reachInto(gpa, grid, s, c.slab_of_layer, out, diag);
    try map.factor(gpa, s, &out.thermal);
    inline for (.{ &out.edge_k, &out.previous_k }) |list| {
        try list.resize(gpa, edges);
        @memset(list.items, s.sink_k);
    }
    try out.cell_k.resize(gpa, cells);
    try out.power_w.resize(gpa, cells);
    try out.resistance.resize(gpa, edges);
    // The grid as solved, its resistances replaced each pass.
    var hot = grid.*;
    var last_change = std.math.inf(f64);
    for (1..c.max_iterations + 1) |pass| {
        for (out.resistance.items, grid.edge_resistance.items, grid.edge_layer.items, out.edge_k.items) |*r, r0, layer, t| {
            r.* = .{ .raw = r0.raw * (1.0 + c.tcr[@backingInt(layer)] * (t - s.sink_k)) };
        }
        hot.edge_resistance = out.resistance;
        try power.solve.solveInto(gpa, &hot, &out.electrical, &out.solution, diag);
        heatInto(grid, s, c.heat, out);
        try map.solveInto(gpa, s, out.power_w.items, &out.thermal, out.cell_k.items, diag);
        @memcpy(out.previous_k.items, out.edge_k.items);
        edgeTemperatures(grid, s, c.device_k_per_w, out);
        var change: f64 = 0.0;
        for (out.edge_k.items, out.previous_k.items) |now, before| change = @max(change, @abs(now - before));
        if (change <= c.tolerance_k) return .{ .converged = @intCast(pass) };
        if (pass >= 2 and change >= last_change) return .{ .runaway = change / last_change };
        last_change = change;
    }
    return .{ .capped = last_change };
}

// ---- private ----

/// The cells each edge heats, once per run: a metal edge's run from node
/// to node in its layer's slab cut into pieces at most half a cell long,
/// each piece's cell taking an equal share; any other edge half at each
/// node, in the node's layer's slab.
fn reachInto(gpa: Allocator, grid: *const PowerGrid, s: Stack, slab_of_layer: []const u8, out: *Coupled, diag: *PowerDiag) (error{NoSlab} || Allocator.Error)!void {
    out.reach_start.clearRetainingCapacity();
    out.reach_cell.clearRetainingCapacity();
    out.reach_share.clearRetainingCapacity();
    try out.reach_start.append(gpa, 0);
    const at = grid.node_at.items;
    // A run inside the die crosses at most every cell of a row and a column.
    const max_pieces: u64 = 2 * (@as(u64, s.nx) + s.ny) + 2;
    for (0..grid.edgeCount()) |e| {
        const from = grid.edge_from.items[e];
        const to = grid.edge_to.items[e];
        if (grid.edge_kind.items[e] == .metal) {
            const slab = slab_of_layer[@backingInt(grid.edge_layer.items[e])];
            if (slab == no_slab) return noSlab(diag, e);
            const dx: f64 = @floatFromInt(at[to].x - at[from].x);
            const dy: f64 = @floatFromInt(at[to].y - at[from].y);
            const half: f64 = @floatFromInt(s.cell);
            const pieces: u64 = @max(1, @min(max_pieces, @as(u64, @intFromFloat(@ceil(2.0 * @sqrt(dx * dx + dy * dy) / half)))));
            const share = 1.0 / @as(f64, @floatFromInt(pieces));
            for (0..pieces) |k| {
                const f = (@as(f64, @floatFromInt(k)) + 0.5) * share;
                const p: Point = .{ .x = at[from].x + @as(i64, @intFromFloat(@round(f * dx))), .y = at[from].y + @as(i64, @intFromFloat(@round(f * dy))) };
                try out.reach_cell.append(gpa, s.cellAt(p, slab));
                try out.reach_share.append(gpa, share);
            }
        } else for ([2]u32{ from, to }) |n| {
            const slab = slab_of_layer[@backingInt(grid.node_layer.items[n])];
            if (slab == no_slab) return noSlab(diag, e);
            try out.reach_cell.append(gpa, s.cellAt(at[n], slab));
            try out.reach_share.append(gpa, 0.5);
        }
        try out.reach_start.append(gpa, @intCast(out.reach_cell.items.len));
    }
}

fn noSlab(diag: *PowerDiag, edge: usize) error{NoSlab} {
    diag.at = @intCast(edge);
    return error.NoSlab;
}

/// Each cell's watts from the last grid solve: every edge's `I² R` over the
/// cells it reaches, every loaded node's `I V` and every `heat` source in
/// the substrate cell under it (µA² Ω is 1e-12 W, µA mV 1e-9 W).
fn heatInto(grid: *const PowerGrid, s: Stack, heat: Heat, out: *Coupled) void {
    const w = out.power_w.items;
    @memset(w, 0.0);
    const reach = out.reach_start.items;
    for (out.solution.branch_current.items, out.resistance.items, 0..) |i, r, e| {
        const joule = i.raw * i.raw * r.raw * 1e-12;
        for (reach[e]..reach[e + 1]) |k| w[out.reach_cell.items[k]] += joule * out.reach_share.items[k];
    }
    for (grid.node_load.items, out.solution.node_voltage.items, grid.node_at.items) |load, v, at| {
        w[s.cellAt(at, 0)] += load.raw * v.raw * 1e-9;
    }
    for (heat.at, heat.watts) |at, watts| w[s.cellAt(at, 0)] += watts;
}

/// Each edge's temperature: the hottest cell it reaches, raised to the
/// device temperature of a loaded node at either end.
fn edgeTemperatures(grid: *const PowerGrid, s: Stack, device_k_per_w: f64, out: *Coupled) void {
    const t = out.cell_k.items;
    const reach = out.reach_start.items;
    const loads = grid.node_load.items;
    const volts = out.solution.node_voltage.items;
    const at = grid.node_at.items;
    for (out.edge_k.items, 0..) |*edge, e| {
        var hottest: f64 = 0.0;
        for (out.reach_cell.items[reach[e]..reach[e + 1]]) |cell| hottest = @max(hottest, t[cell]);
        for ([2]u32{ grid.edge_from.items[e], grid.edge_to.items[e] }) |n| {
            const device_w = loads[n].raw * volts[n].raw * 1e-9;
            if (device_w > 0.0) hottest = @max(hottest, t[s.cellAt(at[n], 0)] + device_w * device_k_per_w);
        }
        edge.* = hottest;
    }
}
