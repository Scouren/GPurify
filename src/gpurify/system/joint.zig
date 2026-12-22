//! The coupling between two dies bonded face to face (catalog PEX-015):
//! one field solve over both dies' chosen nets in the stacks joined at the
//! bond, a gap between them where the bond's pillars stand (`extract.bond_stack`). In: each die's shapes, nets, stack,
//! placement, the nets to solve (its `pex_field` policy's, or every net),
//! and its face's height. Out: per solved net, the change the joint region makes to what
//! each die's own field solve gave: `joint − alone`, a Maxwell block in fF.
//!
//! The joint problem holds die `a`'s solved nets as placed, die `b`'s
//! turned over above the bond plane, and a grounded plate for `b`'s
//! substrate over the nets' footprint grown by twice the joined height
//! (between two grounds the field falls as `exp(−π x / Z)`, so past `2Z`
//! under 0.2 % of it is left). The plate is held at ground: its row and
//! column leave the matrix and its coupling counts as ground. `b`'s
//! junctions (shapes in its substrate's plane) stay as its own solve gave
//! them. Each die's own solve is redone here as `gpurify pex` did it, so
//! `alone + (joint − alone)` is the joint region's matrix; fill that a
//! die's solve took into the field is not in either (its effect stays as
//! that die solved it).
//!
//! Contents:
//! - `pub const Die = struct { store, poly_net, net_count, stack, rows, global, grid, placement, selected, face_nm }`
//! - `pub const Correction = struct { die: []const u8, net: []const u32, delta_ff: []const f64 }`
//! - `pub fn solveInto(arena: Allocator, device: Device, grid: Grid, dies: [2]Die, gap: ?bond_stack.Gap, out: *Correction, why: *[]const u8) Allocator.Error!bool`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Device = geom.Device;
const Dbu = geom.Dbu;
const Grid = geom.Grid;
const LayerId = geom.LayerId;
const GeometryStore = geom.GeometryStore;
const extract = @import("extract");
const capacitance = extract.capacitance;
const CapMatrix = capacitance.CapMatrix;
const bond_stack = extract.bond_stack;
const Placement = @import("bonds.zig").Placement;
const checks_pex = @import("../checks_pex.zig");

/// One die of the bond as its own extraction saw it, and where it sits.
pub const Die = struct {
    store: *const GeometryStore,
    poly_net: []const u32,
    net_count: u32,
    stack: extract.Stack,
    /// Its layer ids: the stack's rows or the store's layers, the more.
    rows: u16,
    global: []const LayerId,
    grid: Grid,
    placement: Placement,
    /// The nets the region solves, ascending.
    selected: []const u32,
    /// Its face layer's top above its substrate, nm.
    face_nm: f64,
};

/// Row `i` is die `die[i]`'s net `net[i]`; `delta_ff` is the `n × n`
/// change, row-major: its row sums change the ground capacitances and
/// minus its off-diagonal entries the couplings.
pub const Correction = struct {
    die: []const u8 = &.{},
    net: []const u32 = &.{},
    delta_ff: []const f64 = &.{},
};

/// The joint region of `dies` (die 0 below, die 1 turned over above it,
/// `gap` between their faces),
/// every allocation in `arena`, its correction into `out`; false with
/// `why` set when a solve refuses or is not reciprocal.
pub fn solveInto(arena: Allocator, device: Device, grid: Grid, dies: [2]Die, gap: ?bond_stack.Gap, out: *Correction, why: *[]const u8) Allocator.Error!bool {
    assert(dies[0].selected.len + dies[1].selected.len > 0);
    var alone: [2]CapMatrix = .{ .{}, .{} };
    var junction: [2][]f64 = .{ &.{}, &.{} };
    for (&dies, &alone, &junction) |*d, *m, *j| {
        if (d.selected.len == 0) continue;
        var nets: extract.NetPolys = .empty;
        try nets.buildInto(arena, d.poly_net, d.net_count);
        const problem: capacitance.Problem = .{ .store = d.store, .nets = &nets, .global = d.global, .stack = d.stack, .grid = d.grid };
        if (!try solve(arena, device, problem, d.selected, m, why)) return false;
        j.* = try arena.alloc(f64, d.selected.len);
        var refused: LayerId = @fromBackingInt(0);
        capacitance.junctionsFarad(arena, problem, d.selected, j.*, &refused) catch |err| return refuse(arena, why, err);
    }
    var joined: bond_stack.Joined = undefined;
    bond_stack.joinInto(arena, .{ .stack = dies[0].stack, .rows = dies[0].rows, .face_nm = dies[0].face_nm }, .{ .stack = dies[1].stack, .rows = dies[1].rows, .face_nm = dies[1].face_nm }, gap, &joined) catch |err| {
        why.* = switch (err) {
            error.DielectricConflict => "the joint region across the bond: a die's pex rows state two dielectrics at one height",
            error.NoDielectric => "the joint region across the bond: a die's pex rows state no dielectric",
            error.TooManyRows => "the joint region across the bond: the two dies' layers pass 65535",
            error.OutOfMemory => return error.OutOfMemory,
        };
        return false;
    };
    // The joint shapes: every kept shape of a solved net, placed.
    var builder: geom.GeometryStoreBuilder = .empty;
    var arrival_net: std.ArrayList(u32) = .empty;
    var rows_die: std.ArrayList(u8) = .empty;
    var rows_net: std.ArrayList(u32) = .empty;
    var rows_at: std.ArrayList(u32) = .empty;
    var reach: geom.Bbox = .empty;
    for (&dies, 0..) |*d, side| {
        var nets: extract.NetPolys = .empty;
        try nets.buildInto(arena, d.poly_net, d.net_count);
        const shift: u16 = if (side == 0) 0 else dies[0].rows;
        for (d.selected, 0..) |net, at| {
            var any = false;
            for (nets.polysOf(net)) |poly| {
                const layer = d.store.polyLayer(poly);
                const joint_layer: LayerId = @fromBackingInt(@backingInt(layer) + shift);
                if (extract.isGlobal(d.global, layer) or !joined.kept(joint_layer)) continue;
                const ring = d.store.polyVerts(poly);
                const xs = try arena.alloc(Dbu, ring.xs.len);
                const ys = try arena.alloc(Dbu, ring.xs.len);
                for (ring.xs, ring.ys, 0..) |x, y, i| {
                    // A reflection turns a ring over; reversed, an outer
                    // stays counter-clockwise.
                    const to = if (d.placement.mirror) ring.xs.len - 1 - i else i;
                    const p = d.placement.apply(.{ .x = x, .y = y });
                    xs[to] = p.x;
                    ys[to] = p.y;
                    reach = reach.include(p.x, p.y);
                }
                _ = try builder.push(arena, joint_layer, xs, ys);
                try arrival_net.append(arena, @intCast(rows_net.items.len));
                any = true;
            }
            if (!any) continue;
            try rows_die.append(arena, @intCast(side));
            try rows_net.append(arena, net);
            try rows_at.append(arena, @intCast(at));
        }
    }
    const k = rows_net.items.len;
    out.* = .{ .die = rows_die.items, .net = rows_net.items };
    if (k == 0) return true;
    // b's substrate: a plate over the footprint grown by twice the height.
    const grow: Dbu = @intFromFloat(@ceil(2.0 * joined.top_nm * @as(f64, @floatFromInt(grid.dbu_per_um)) / 1_000.0));
    const xs = [_]Dbu{ reach.xlo - grow, reach.xhi + grow, reach.xhi + grow, reach.xlo - grow };
    const ys = [_]Dbu{ reach.ylo - grow, reach.ylo - grow, reach.yhi + grow, reach.yhi + grow };
    _ = try builder.push(arena, joined.plate, &xs, &ys);
    try arrival_net.append(arena, @intCast(k));
    var store: GeometryStore = .empty;
    var permutation: std.ArrayList(u32) = .empty;
    try builder.finish(arena, @intCast(joined.stack.height_nm.len), &store, &permutation);
    const poly_net = try arena.alloc(u32, permutation.items.len);
    for (poly_net, permutation.items) |*n, old| n.* = arrival_net.items[old];
    var nets: extract.NetPolys = .empty;
    try nets.buildInto(arena, poly_net, @intCast(k + 1));
    var global: std.ArrayList(LayerId) = .empty;
    for (&dies, 0..) |*d, side| for (d.global) |l| {
        const shift: u16 = if (side == 0) 0 else dies[0].rows;
        try global.append(arena, @fromBackingInt(@backingInt(l) + shift));
    };
    const selected = try arena.alloc(u32, k + 1);
    for (selected, 0..) |*s, i| s.* = @intCast(i);
    var joint: CapMatrix = .{};
    const problem: capacitance.Problem = .{ .store = &store, .nets = &nets, .global = global.items, .stack = joined.stack, .grid = grid };
    if (!try solve(arena, device, problem, selected, &joint, why)) return false;
    // joint − alone, the plate dropped; b's junctions are its own.
    const delta = try arena.alloc(f64, k * k);
    const n = k + 1;
    for (0..k) |i| for (0..k) |j| {
        var d = joint.value.items[i * n + j];
        const di = rows_die.items[i];
        if (di == rows_die.items[j]) {
            const m = &alone[di];
            const s = m.dim();
            d -= m.value.items[rows_at.items[i] * s + rows_at.items[j]];
            if (i == j and di == 1) d += junction[1][rows_at.items[i]];
        }
        delta[i * k + j] = d * 1e15;
    };
    out.delta_ff = delta;
    return true;
}

// ---- private ----

/// `selected` field-solved into `matrix`; false with `why` set.
fn solve(arena: Allocator, device: Device, problem: capacitance.Problem, selected: []const u32, matrix: *CapMatrix, why: *[]const u8) Allocator.Error!bool {
    var diag: capacitance.Diagnostic = .{};
    const accuracy = capacitance.extractInto(arena, device, problem, selected, matrix, &diag) catch |err| return refuse(arena, why, err);
    if (try checks_pex.reciprocityRefusal(arena, accuracy)) |r| {
        why.* = try std.fmt.allocPrint(arena, "the joint region across the bond: {s}", .{r});
        return false;
    }
    return true;
}

fn refuse(arena: Allocator, why: *[]const u8, err: capacitance.Error) Allocator.Error!bool {
    if (err == error.OutOfMemory) return error.OutOfMemory;
    why.* = try std.fmt.allocPrint(arena, "the joint region across the bond: the field solve refused ({t})", .{err});
    return false;
}
