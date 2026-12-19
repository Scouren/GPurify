//! What a converged `thermal_map` row leaves for the report (catalog
//! ERC-E15): each supply wire's temperature, and the map itself, cell by
//! cell, with the stack it was solved on. In: the grid, the stack and the
//! co-solve. Out: a `ThermalOut` the caller owns and the report writers
//! read (gpurify/export/thermal.zig). The extra heat a caller adds, per
//! instance, goes the other way: `Heat`, into the co-solve.
//!
//! A wire's row is its grid edge: its layer, its two nodes' points (the
//! first is the marker a finding of it carries), its current and its
//! temperature, the very values `thermal_map` and `em_thermal` measured.
//!
//! Contents:
//! - `pub const Heat = struct { at: []const Point, watts: []const f64 }`
//! - `pub const ThermalOut = struct`, `deinit`, `wireCount`, `clone`
//! - `pub fn fillInto(gpa: Allocator, rule: StrId, grid: *const PowerGrid, s: Stack, c: *const Coupled, out: *ThermalOut) Allocator.Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Dbu = geom.Dbu;
const Grid = geom.Grid;
const LayerId = geom.LayerId;
const Point = geom.Point;
const StrId = geom.StrId;
const PowerGrid = @import("../power/root.zig").grid.PowerGrid;
const map = @import("map.zig");
const Stack = map.Stack;
const Coupled = @import("couple.zig").Coupled;

/// Heat a caller places on the die, W, each in the substrate cell under
/// its point: a device's dissipation the supply grid does not carry.
/// Invariant: the two slices are the same length, every watt finite.
pub const Heat = struct {
    at: []const Point = &.{},
    watts: []const f64 = &.{},
};

/// The map a run solved, or nothing (`solved` false: no `thermal_map`
/// row, or one that did not converge). Wires are SoA, one row per grid
/// edge; cells are the slabs bottom up, rows of `nx`, as `Stack.cellAt`
/// numbers them.
pub const ThermalOut = struct {
    solved: bool = false,
    rule: StrId = undefined,
    grid: Grid = undefined,
    wire_layer: std.ArrayList(LayerId) = .empty,
    wire_from: std.ArrayList(Point) = .empty,
    wire_to: std.ArrayList(Point) = .empty,
    /// µA.
    wire_current: std.ArrayList(f64) = .empty,
    /// K.
    wire_k: std.ArrayList(f64) = .empty,
    origin: Point = .{ .x = 0, .y = 0 },
    cell: Dbu = 0,
    nx: u32 = 0,
    ny: u32 = 0,
    /// Per slab, the substrate first: metres and W/(m·K).
    thickness_m: std.ArrayList(f64) = .empty,
    conductivity: std.ArrayList(f64) = .empty,
    sink_k: f64 = 0.0,
    film: f64 = 0.0,
    ambient_k: f64 = 0.0,
    /// Per cell: K, and the W dissipated in it on the last pass.
    cell_k: std.ArrayList(f64) = .empty,
    cell_w: std.ArrayList(f64) = .empty,

    pub fn deinit(t: *ThermalOut, gpa: Allocator) void {
        inline for (.{ "wire_layer", "wire_from", "wire_to", "wire_current", "wire_k", "thickness_m", "conductivity", "cell_k", "cell_w" }) |f| @field(t, f).deinit(gpa);
    }

    pub fn wireCount(t: *const ThermalOut) u32 {
        return @intCast(t.wire_k.items.len);
    }

    /// A copy in `allocator`'s memory, for a caller whose scratch `t` is in.
    pub fn clone(t: *const ThermalOut, allocator: Allocator) Allocator.Error!ThermalOut {
        const fields = .{ "wire_layer", "wire_from", "wire_to", "wire_current", "wire_k", "thickness_m", "conductivity", "cell_k", "cell_w" };
        var c = t.*;
        inline for (fields) |f| @field(c, f) = .empty;
        errdefer c.deinit(allocator);
        inline for (fields) |f| try @field(c, f).appendSlice(allocator, @field(t, f).items);
        return c;
    }
};

/// Copies the converged co-solve `c` of `grid` on `s` into `out`, row
/// `rule`'s. Asserts the co-solve covers the grid and the stack.
pub fn fillInto(gpa: Allocator, rule: StrId, grid: *const PowerGrid, s: Stack, c: *const Coupled, out: *ThermalOut) Allocator.Error!void {
    const edges = grid.edgeCount();
    assert(c.edge_k.items.len == edges and c.solution.branch_current.items.len == edges);
    assert(c.cell_k.items.len == s.cellCount() and c.power_w.items.len == s.cellCount());
    out.deinit(gpa);
    out.* = .{ .solved = true, .rule = rule, .grid = s.grid, .origin = s.origin, .cell = s.cell, .nx = s.nx, .ny = s.ny, .sink_k = s.sink_k, .film = s.film, .ambient_k = s.ambient_k };
    errdefer out.deinit(gpa);
    try out.wire_layer.appendSlice(gpa, grid.edge_layer.items);
    try out.wire_current.ensureTotalCapacity(gpa, edges);
    try out.wire_from.ensureTotalCapacity(gpa, edges);
    try out.wire_to.ensureTotalCapacity(gpa, edges);
    for (grid.edge_from.items, grid.edge_to.items, c.solution.branch_current.items) |from, to, i| {
        out.wire_from.appendAssumeCapacity(grid.node_at.items[from]);
        out.wire_to.appendAssumeCapacity(grid.node_at.items[to]);
        out.wire_current.appendAssumeCapacity(i.raw);
    }
    try out.wire_k.appendSlice(gpa, c.edge_k.items);
    try out.thickness_m.appendSlice(gpa, s.thickness_m);
    try out.conductivity.appendSlice(gpa, s.conductivity);
    try out.cell_k.appendSlice(gpa, c.cell_k.items);
    try out.cell_w.appendSlice(gpa, c.power_w.items);
}
