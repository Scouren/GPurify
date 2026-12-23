//! Characterisation: the pattern tables measured by the field solver. In: a
//! process stack, the layers to describe, each one's line width and first
//! spacing. Out: `Tables`, the columns `table.Table` reads, and the error
//! bound their convergence check measured. New for P02.
//!
//! Every value is a boundary-element solve (field/capacitance.zig) of a
//! canonical pattern, run at two lengths whose difference cancels the two
//! ends, so a value per µm is a long line's, not a short one's:
//! - an isolated line at its width and twice it: `area_cap` (the slope in
//!   width) and `fringe_cap` (half the rest);
//! - two lines side by side at each spacing: `coupling` (the off-diagonal)
//!   and the fringe each facing edge keeps (its ground less the area and
//!   the outer edge's isolated fringe);
//! - per pair of layers, one above the other: a line over a wide plane at
//!   two widths (the plate and `fringe_down`), a line under one
//!   (`fringe_up` from its coupling, `fringe_under` from its ground), and
//!   two lines crossing (the `corner`, what the crossing leaves over the
//!   plate and the four edge runs, shared by its four corners).
//! Layers of one geometry (thickness, height, side dielectric, width,
//! spacing) share their solves. The order of solves and of rows is fixed:
//! the same stack and options give the same bytes.
//!
//! Contents:
//! - `pub const Options = struct { width_nm, spacing_nm, spacings, level, check }`
//! - `pub const Tables = struct`, `deinit`, `table(t: *const Tables) Table`, `mesh(t, buf) []const u8`
//! - `pub fn characteriseInto(gpa: Allocator, device: Device, stack: Stack, grid: Grid, layers: []const LayerId, options: Options, out: *Tables, diag: *Diagnostic) Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Bbox = geom.Bbox;
const Dbu = geom.Dbu;
const Device = geom.Device;
const Grid = geom.Grid;
const LayerId = geom.LayerId;
const GeometryStore = geom.GeometryStore;
const stack_mod = @import("../stack.zig");
const Stack = stack_mod.Stack;
const NetPolys = @import("../net_polys.zig").NetPolys;
const capacitance = @import("../field/capacitance.zig");
const CapMatrix = capacitance.CapMatrix;
const Diagnostic = capacitance.Diagnostic;
const Error = capacitance.Error;
const table_mod = @import("table.zig");
const Table = table_mod.Table;

/// What to characterise, per entry of `layers`: the line width (the
/// narrowest a layout draws) and the first spacing (the nearest two shapes
/// sit); each further spacing doubles it, `spacings` in all. `level`
/// refines the mesh (each panel split `2^level` ways a side); `check`
/// repeats every isolated line one level finer for the error bound.
pub const Options = struct {
    width_nm: []const f64,
    spacing_nm: []const f64,
    spacings: u8 = 5,
    level: u4 = 0,
    check: bool = true,
};

/// The measured tables, owning their columns (`table.Table`'s meaning),
/// rows in ascending height (then layer) order, and the largest relative
/// change one mesh level made to an isolated line (0 unchecked).
pub const Tables = struct {
    layer: std.ArrayList(LayerId) = .empty,
    width_nm: std.ArrayList(f64) = .empty,
    area_af_um2: std.ArrayList(f64) = .empty,
    fringe_af_um: std.ArrayList(f64) = .empty,
    end_af: std.ArrayList(f64) = .empty,
    spacing_start: std.ArrayList(u32) = .empty,
    spacing_nm: std.ArrayList(f64) = .empty,
    coupling_af_um: std.ArrayList(f64) = .empty,
    shielded_af_um: std.ArrayList(f64) = .empty,
    pair_upper: std.ArrayList(u16) = .empty,
    pair_lower: std.ArrayList(u16) = .empty,
    plate_af_um2: std.ArrayList(f64) = .empty,
    down_af_um: std.ArrayList(f64) = .empty,
    up_af_um: std.ArrayList(f64) = .empty,
    under_af_um: std.ArrayList(f64) = .empty,
    corner_af: std.ArrayList(f64) = .empty,
    corner_upper_af: std.ArrayList(f64) = .empty,
    corner_lower_af: std.ArrayList(f64) = .empty,
    error_bound: f64 = 0.0,
    /// The finest and coarsest panel edge any solve used, nm, and the
    /// mesh level.
    edge_nm: [2]f64 = .{ 0.0, 0.0 },
    level: u4 = 0,

    pub fn deinit(t: *Tables, gpa: Allocator) void {
        inline for (.{ "layer", "width_nm", "area_af_um2", "fringe_af_um", "end_af", "spacing_start", "spacing_nm", "coupling_af_um", "shielded_af_um", "pair_upper", "pair_lower", "plate_af_um2", "down_af_um", "up_af_um", "under_af_um", "corner_af", "corner_upper_af", "corner_lower_af" }) |f| @field(t, f).deinit(gpa);
    }

    /// A view of the columns; valid while `t` is unchanged.
    pub fn table(t: *const Tables) Table {
        return .{
            .layer = t.layer.items,
            .width_nm = t.width_nm.items,
            .area_af_um2 = t.area_af_um2.items,
            .fringe_af_um = t.fringe_af_um.items,
            .end_af = t.end_af.items,
            .spacing_start = t.spacing_start.items,
            .spacing_nm = t.spacing_nm.items,
            .coupling_af_um = t.coupling_af_um.items,
            .shielded_af_um = t.shielded_af_um.items,
            .pair_upper = t.pair_upper.items,
            .pair_lower = t.pair_lower.items,
            .plate_af_um2 = t.plate_af_um2.items,
            .down_af_um = t.down_af_um.items,
            .up_af_um = t.up_af_um.items,
            .under_af_um = t.under_af_um.items,
            .corner_af = t.corner_af.items,
            .corner_upper_af = t.corner_upper_af.items,
            .corner_lower_af = t.corner_lower_af.items,
        };
    }

    /// The mesh settings as provenance text, written into `buf`.
    pub fn mesh(t: *const Tables, buf: []u8) []const u8 {
        return std.fmt.bufPrint(buf, "bem edge {d}-{d}nm graded {d} level {d}", .{ t.edge_nm[0], t.edge_nm[1], capacitance.default_grading, t.level }) catch buf[0..0];
    }
};

/// Layers by height, then by id.
const Lower = struct {
    stack: Stack,
    layers: []const LayerId,

    fn less(c: Lower, a: u32, b: u32) bool {
        const ha = stack_mod.value(c.stack.height_nm, @backingInt(c.layers[a]));
        const hb = stack_mod.value(c.stack.height_nm, @backingInt(c.layers[b]));
        return ha < hb or (ha == hb and @backingInt(c.layers[a]) < @backingInt(c.layers[b]));
    }
};

/// Ground and coupling of a pattern's net 0, aF per µm of run, and what
/// its two ends add to its ground past the run, aF; or, of one solve, net
/// 0's ground, the coupling and net 1's ground (`other`), aF.
const PerUm = struct { ground: f64, coupling: f64, ends: f64 = 0.0, other: f64 = 0.0 };

/// Builds each pattern, solves it at two lengths, and returns the
/// difference per µm; a cache keyed on the geometry shares solves between
/// layers alike.
const Solver = struct {
    gpa: Allocator,
    device: Device,
    stack: Stack,
    grid: Grid,
    level: u4,
    /// The finest and coarsest panel edge any solve used, nm.
    edge_nm: [2]f64 = .{ std.math.inf(f64), 0.0 },
    cache: std.ArrayList(Entry) = .empty,

    const Entry = struct { key: [12]f64, value: PerUm };

    fn deinit(s: *Solver) void {
        s.cache.deinit(s.gpa);
    }

    fn dbu(s: *const Solver, nm: f64) Dbu {
        return @intFromFloat(@round(nm * @as(f64, @floatFromInt(s.grid.dbu_per_um)) / 1000.0));
    }

    /// Everything about a layer the field sees.
    fn shape(s: *const Solver, layer: LayerId) [3]f64 {
        const l = @backingInt(layer);
        return .{ stack_mod.value(s.stack.thickness_nm, l), stack_mod.value(s.stack.height_nm, l), stack_mod.value(s.stack.side_k, l) };
    }

    /// The two run lengths: the ends twice and four times the highest top
    /// apart, so the field of each end has died out before the other's
    /// (two lengths' per-µm values agreed within 0.4 % at 2 and 4 µm
    /// against 4 and 8 µm on sky130's met1, 1.75 µm up).
    fn lengths(s: *const Solver, top_layer: LayerId) [2]Dbu {
        const t = s.shape(top_layer);
        const reach = s.dbu(t[0] + t[1]);
        return .{ 2 * reach, 4 * reach };
    }

    fn cached(s: *const Solver, key: [12]f64) ?PerUm {
        for (s.cache.items) |e| if (std.mem.eql(f64, &e.key, &key)) return e.value;
        return null;
    }

    /// An isolated line `w` wide: its ground per µm and its ends.
    fn isolated(s: *Solver, layer: LayerId, w: f64, diag: *Diagnostic) Error!PerUm {
        const t = s.shape(layer);
        const key: [12]f64 = .{ 1, t[0], t[1], t[2], w, 0, 0, 0, 0, @floatFromInt(s.level), 0, 0 };
        if (s.cached(key)) |v| return v;
        const len = s.lengths(layer);
        var per: [2]PerUm = undefined;
        for (len, &per) |l, *p| {
            p.* = try s.solve(&.{.{ .layer = layer, .net = 0, .r = .{ .xlo = 0, .ylo = 0, .xhi = l, .yhi = s.dbu(w) } }}, diag);
        }
        const v = slope(per, len, s.grid);
        try s.cache.append(s.gpa, .{ .key = key, .value = v });
        return v;
    }

    /// Two lines `w` wide, `spacing` apart: line 0's ground and coupling.
    fn side(s: *Solver, layer: LayerId, w: f64, spacing: f64, diag: *Diagnostic) Error!PerUm {
        const t = s.shape(layer);
        const key: [12]f64 = .{ 2, t[0], t[1], t[2], w, spacing, 0, 0, 0, @floatFromInt(s.level), 0, 0 };
        if (s.cached(key)) |v| return v;
        const len = s.lengths(layer);
        const wd = s.dbu(w);
        const sd = s.dbu(spacing);
        var per: [2]PerUm = undefined;
        for (len, &per) |l, *p| p.* = try s.solve(&.{
            .{ .layer = layer, .net = 0, .r = .{ .xlo = 0, .ylo = 0, .xhi = l, .yhi = wd } },
            .{ .layer = layer, .net = 1, .r = .{ .xlo = 0, .ylo = wd + sd, .xhi = l, .yhi = 2 * wd + sd } },
        }, diag);
        const v = slope(per, len, s.grid);
        try s.cache.append(s.gpa, .{ .key = key, .value = v });
        return v;
    }

    /// How far a plane reaches past a line it shields: twice the pair's
    /// span from the lower bottom to the upper top.
    fn margin(s: *const Solver, upper: LayerId, lower: LayerId) Dbu {
        const u = s.shape(upper);
        const l = s.shape(lower);
        return s.dbu(2.0 * (u[0] + u[1] - l[1]));
    }

    fn pairKey(s: *const Solver, kind: f64, upper: LayerId, lower: LayerId, a: f64, b: f64) [12]f64 {
        const u = s.shape(upper);
        const l = s.shape(lower);
        return .{ kind, u[0], u[1], u[2], l[0], l[1], l[2], a, b, @floatFromInt(s.level), 0, 0 };
    }

    /// A line on `upper`, `w` wide, over a plane on `lower`: their
    /// coupling per µm.
    fn over(s: *Solver, upper: LayerId, lower: LayerId, w: f64, diag: *Diagnostic) Error!f64 {
        const key = s.pairKey(3, upper, lower, w, 0);
        if (s.cached(key)) |v| return v.coupling;
        const v = try s.plane(upper, lower, upper, w, diag);
        try s.cache.append(s.gpa, .{ .key = key, .value = v });
        return v.coupling;
    }

    /// A line on `lower`, `w` wide, under a plane on `upper`: its ground
    /// and their coupling per µm.
    fn under(s: *Solver, upper: LayerId, lower: LayerId, w: f64, diag: *Diagnostic) Error!PerUm {
        const key = s.pairKey(4, upper, lower, w, 0);
        if (s.cached(key)) |v| return v;
        const v = try s.plane(upper, lower, lower, w, diag);
        try s.cache.append(s.gpa, .{ .key = key, .value = v });
        return v;
    }

    /// A line on `line` (one of `upper`, `lower`) and a plane on the other,
    /// reaching `margin` past the line on every side.
    fn plane(s: *Solver, upper: LayerId, lower: LayerId, line: LayerId, w: f64, diag: *Diagnostic) Error!PerUm {
        const len = s.lengths(upper);
        const m = s.margin(upper, lower);
        const other = if (line == upper) lower else upper;
        const wd = s.dbu(w);
        var per: [2]PerUm = undefined;
        for (len, &per) |run, *p| p.* = try s.solve(&.{
            .{ .layer = line, .net = 0, .r = .{ .xlo = 0, .ylo = 0, .xhi = run, .yhi = wd } },
            .{ .layer = other, .net = 1, .r = .{ .xlo = -m, .ylo = -m, .xhi = run + m, .yhi = wd + m } },
        }, diag);
        return slope(per, len, s.grid);
    }

    /// A line on `upper`, `wu` wide, crossing one on `lower`, `wl` wide,
    /// at right angles through both middles, each `2 · margin` long: the
    /// upper's ground, their coupling and the lower's ground, aF.
    fn cross(s: *Solver, upper: LayerId, lower: LayerId, wu: f64, wl: f64, diag: *Diagnostic) Error!PerUm {
        const key = s.pairKey(5, upper, lower, wu, wl);
        if (s.cached(key)) |v| return v;
        const m = s.margin(upper, lower);
        const hu = @divFloor(s.dbu(wu), 2);
        const hl = @divFloor(s.dbu(wl), 2);
        const v = try s.solve(&.{
            .{ .layer = upper, .net = 0, .r = .{ .xlo = -m, .ylo = -hu, .xhi = m, .yhi = s.dbu(wu) - hu } },
            .{ .layer = lower, .net = 1, .r = .{ .xlo = -hl, .ylo = -m, .xhi = s.dbu(wl) - hl, .yhi = m } },
        }, diag);
        try s.cache.append(s.gpa, .{ .key = key, .value = v });
        return v;
    }

    const Box = struct { layer: LayerId, net: u32, r: Bbox };

    /// The boxes' Maxwell matrix: net 0's ground and its coupling to net 1
    /// (0 alone), aF.
    fn solve(s: *Solver, boxes: []const Box, diag: *Diagnostic) Error!PerUm {
        // Its own memory, given back whole: a stack takes hundreds of
        // solves, and a command's arena would hold every one of them.
        var scratch: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
        defer scratch.deinit();
        const gpa = scratch.allocator();
        var builder: geom.GeometryStoreBuilder = .empty;
        defer builder.deinit(gpa);
        for (boxes) |b| _ = try builder.push(gpa, b.layer, &.{ b.r.xlo, b.r.xhi, b.r.xhi, b.r.xlo }, &.{ b.r.ylo, b.r.ylo, b.r.yhi, b.r.yhi });
        var store: GeometryStore = .empty;
        defer store.deinit(gpa);
        var permutation: std.ArrayList(u32) = .empty;
        defer permutation.deinit(gpa);
        try builder.finish(gpa, @intCast(@max(s.stack.thickness_nm.len, s.stack.height_nm.len)), &store, &permutation);
        var poly_net: [2]u32 = undefined;
        for (permutation.items, 0..) |old, new| poly_net[new] = boxes[old].net;
        var nets: NetPolys = .empty;
        defer nets.deinit(gpa);
        try nets.buildInto(gpa, poly_net[0..boxes.len], @intCast(boxes.len));
        var m: CapMatrix = .empty;
        defer m.deinit(gpa);
        const selected = [_]u32{ 0, 1 };
        const problem: capacitance.Problem = .{ .store = &store, .nets = &nets, .global = &.{}, .stack = s.stack, .grid = s.grid };
        var meshing = try capacitance.meshOptions(gpa, problem, selected[0..boxes.len]);
        meshing.grading = capacitance.default_grading;
        meshing.level = s.level;
        const nm = @as(f64, @floatFromInt(meshing.max_edge)) * 1000.0 / @as(f64, @floatFromInt(s.grid.dbu_per_um));
        s.edge_nm = .{ @min(s.edge_nm[0], nm), @max(s.edge_nm[1], nm) };
        _ = try capacitance.extractMeshedInto(gpa, s.device, problem, selected[0..boxes.len], meshing, &m, diag);
        const v = m.value.items;
        const af = 1e18;
        return if (boxes.len == 1) .{ .ground = v[0] * af, .coupling = 0.0 } else .{ .ground = (v[0] + v[1]) * af, .coupling = -v[1] * af, .other = (v[2] + v[3]) * af };
    }
};

/// Characterises `layers` (each with a positive thickness and a height above
/// the substrate in `stack`) into `out` (cleared): every row, every
/// spacing, and a pair row for every two layers one above the other.
/// Errors are the field solve's, `diag` naming the layer.
pub fn characteriseInto(gpa: Allocator, device: Device, stack: Stack, grid: Grid, layers: []const LayerId, options: Options, out: *Tables, diag: *Diagnostic) Error!void {
    assert(options.width_nm.len == layers.len and options.spacing_nm.len == layers.len);
    assert(options.spacings >= 1);
    out.deinit(gpa);
    out.* = .{ .level = options.level };
    // Rows in height order: a fixed order whatever the caller's.
    const order = try gpa.alloc(u32, layers.len);
    defer gpa.free(order);
    for (order, 0..) |*o, i| o.* = @intCast(i);
    std.mem.sort(u32, order, Lower{ .stack = stack, .layers = layers }, Lower.less);
    var s: Solver = .{ .gpa = gpa, .device = device, .stack = stack, .grid = grid, .level = options.level };
    defer s.deinit();
    try out.spacing_start.append(gpa, 0);
    for (order) |i| {
        const layer = layers[i];
        const l = @backingInt(layer);
        assert(stack_mod.value(stack.thickness_nm, l) > 0.0 and stack_mod.value(stack.height_nm, l) > 0.0);
        const w = snap(options.width_nm[i], grid);
        const s0 = snap(options.spacing_nm[i], grid);
        try out.layer.append(gpa, layer);
        try out.width_nm.append(gpa, w);
        const line = try s.isolated(layer, w, diag);
        const one = line.ground;
        const two = (try s.isolated(layer, 2.0 * w, diag)).ground;
        const area = (two - one) / (w / 1000.0);
        const edge = 0.5 * (one - area * w / 1000.0);
        try out.area_af_um2.append(gpa, area);
        try out.fringe_af_um.append(gpa, edge);
        // Two ends, four convex corners, past the end edges' own fringe.
        try out.end_af.append(gpa, 0.25 * (line.ends - 2.0 * edge * w / 1000.0));
        if (options.check) {
            s.level = options.level + 1;
            const fine = (try s.isolated(layer, w, diag)).ground;
            s.level = options.level;
            out.error_bound = @max(out.error_bound, @abs(fine - one) / one);
        }
        var spacing = s0;
        for (0..options.spacings) |_| {
            const pair = try s.side(layer, w, spacing, diag);
            try out.spacing_nm.append(gpa, spacing);
            try out.coupling_af_um.append(gpa, pair.coupling);
            const fringe = out.fringe_af_um.items[out.fringe_af_um.items.len - 1];
            try out.shielded_af_um.append(gpa, pair.ground - area * w / 1000.0 - fringe);
            spacing *= 2.0;
        }
        try out.spacing_start.append(gpa, @intCast(out.spacing_nm.items.len));
    }
    for (0..order.len) |u| for (0..order.len) |l| {
        const upper = out.layer.items[u];
        const lower = out.layer.items[l];
        if (!above(stack, upper, lower)) continue;
        const wu = out.width_nm.items[u];
        const wl = out.width_nm.items[l];
        const one = try s.over(upper, lower, wu, diag);
        const two = try s.over(upper, lower, 2.0 * wu, diag);
        const plate = (two - one) / (wu / 1000.0);
        const down = 0.5 * (one - plate * wu / 1000.0);
        const under = try s.under(upper, lower, wl, diag);
        const up = 0.5 * (under.coupling - plate * wl / 1000.0);
        const ground = 0.5 * (under.ground - out.area_af_um2.items[l] * wl / 1000.0);
        const crossing = try s.cross(upper, lower, wu, wl, diag);
        // What the pieces price the crossing pattern at, corners aside:
        // each line `run` long, the upper's area and edges over the lower
        // to it, the lower's edges under the upper to it and the substrate.
        const run = 2.0 * @as(f64, @floatFromInt(s.margin(upper, lower))) / @as(f64, @floatFromInt(grid.dbu_per_um));
        const u_um = wu / 1000.0;
        const l_um = wl / 1000.0;
        const model = plate * u_um * l_um + 2.0 * down * l_um + 2.0 * up * u_um;
        const model_upper = out.area_af_um2.items[u] * u_um * (run - l_um) + out.fringe_af_um.items[u] * (2.0 * (run - l_um) + 2.0 * u_um) + 4.0 * out.end_af.items[u];
        const model_lower = out.area_af_um2.items[l] * l_um * run + out.fringe_af_um.items[l] * (2.0 * (run - u_um) + 2.0 * l_um) + 2.0 * ground * u_um + 4.0 * out.end_af.items[l];
        try out.pair_upper.append(gpa, @intCast(u));
        try out.pair_lower.append(gpa, @intCast(l));
        try out.plate_af_um2.append(gpa, plate);
        try out.down_af_um.append(gpa, down);
        try out.up_af_um.append(gpa, up);
        try out.under_af_um.append(gpa, ground);
        try out.corner_af.append(gpa, 0.25 * (crossing.coupling - model));
        try out.corner_upper_af.append(gpa, 0.25 * (crossing.ground - model_upper));
        try out.corner_lower_af.append(gpa, 0.25 * (crossing.other - model_lower));
    };
    out.edge_nm = s.edge_nm;
}

// ---- private ----

/// Whether `upper`'s bottom is at or above `lower`'s top.
fn above(stack: Stack, upper: LayerId, lower: LayerId) bool {
    const l = @backingInt(lower);
    const top = stack_mod.value(stack.height_nm, l) + stack_mod.value(stack.thickness_nm, l);
    return upper != lower and stack_mod.value(stack.height_nm, @backingInt(upper)) >= top;
}

/// `nm` on the grid, at least one unit.
fn snap(nm: f64, grid: Grid) f64 {
    const per = 1000.0 / @as(f64, @floatFromInt(grid.dbu_per_um));
    return @max(@round(nm / per), 1.0) * per;
}

/// Per µm from two solves `len` long: the difference over the difference;
/// and net 0's ground the shorter solve has past its run, its two ends.
fn slope(per: [2]PerUm, len: [2]Dbu, grid: Grid) PerUm {
    const um = @as(f64, @floatFromInt(len[1] - len[0])) / @as(f64, @floatFromInt(grid.dbu_per_um));
    assert(um > 0.0);
    const ground = (per[1].ground - per[0].ground) / um;
    const first = @as(f64, @floatFromInt(len[0])) / @as(f64, @floatFromInt(grid.dbu_per_um));
    return .{ .ground = ground, .coupling = (per[1].coupling - per[0].coupling) / um, .ends = per[0].ground - ground * first };
}
