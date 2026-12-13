//! Port impedance over a list of frequencies, of each net alone between its
//! ends or of each net as a loop through the return conductors. In: the
//! signal nets, the options (frequencies, the return nets and how far to
//! search for them). Out: `PortMatrix`, `Z(f)` between the signals' ports.
//!
//! Alone, a net's port runs between its two electrical ends (`port.zig`),
//! as `extractInductanceInto`'s does: the partial impedance. As a loop
//! (Ruehli 1972, the loop as the sum of partial elements; FastHenry's
//! `.external` and `.equiv`), each signal's far end is shorted to a contact
//! on the return conductor and the port runs from its near end to the
//! near end's contact: the current goes out on the signal and comes back
//! however the return conductors share it, which the solve finds as the
//! distribution of least impedance at each frequency. A contact is a strip
//! across the wire's width on the return region under the end's edge, or,
//! with none under it, the nearest return cell. The return nets are
//! gridded with lines at the signals' edges (`network.zig`); a signal end
//! with no contact within `search_m` (straight-line distance from the end
//! to the contact) refuses the solve, naming the net and the distance. The
//! near end is the port end lower in node order.
//!
//! Every filament is cut across its section by the skin rule at the highest
//! frequency (`skin.zig`), so R and L follow skin and proximity effect;
//! where the skin depth exceeds every section the cut changes nothing.
//!
//! Contents:
//! - `pub const Loop = struct { returns: []const u32, search_m: f64 }`
//! - `pub const Options = struct { frequencies_hz, loop, face_fraction }`
//! - `pub const PortMatrix = struct`, `PortMatrix.empty`, `deinit`, `at(m, f: usize, q: usize, p: usize) Complex`
//! - `pub const Error = network.Error || error{ NoReturn, ReturnIsSignal }`
//! - `pub fn extractPortsInto(gpa: Allocator, threads: u16, problem: Problem, signals: []const u32, options: Options, out: *PortMatrix, refusal: *Refusal) Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const network = @import("network.zig");
const Builder = network.Builder;
const Problem = network.Problem;
const Refusal = network.Refusal;
const henry_solve = @import("solve.zig");
const Complex = henry_solve.Complex;
const FilamentSet = henry_solve.FilamentSet;
const skin = @import("skin.zig");
const filament = @import("../filament.zig");

/// The nets that may carry the return current and how far from a signal's
/// end the nearest of them may be, metres.
pub const Loop = struct { returns: []const u32, search_m: f64 };

/// What to solve: the frequencies (ascending, positive, at least one), the
/// loop (null: each net alone), and the skin rule's face fraction.
pub const Options = struct {
    frequencies_hz: []const f64,
    loop: ?Loop = null,
    face_fraction: f64 = skin.default_face_fraction,
};

/// `Z(f)` between the signals' ports: one row and column per signal net in
/// ascending order, one `n × n` block per frequency.
pub const PortMatrix = struct {
    net: std.ArrayList(u32) = .empty,
    frequency_hz: std.ArrayList(f64) = .empty,
    /// Row-major blocks: `z[f][q][p]`, the voltage across port `q` per unit
    /// current into port `p` at frequency `f`, every other port open.
    z: std.ArrayList(Complex) = .empty,
    /// Filaments before and after the skin cut.
    filaments: u32 = 0,
    sub_filaments: u32 = 0,

    pub const empty: PortMatrix = .{};

    pub fn deinit(m: *PortMatrix, gpa: Allocator) void {
        m.net.deinit(gpa);
        m.frequency_hz.deinit(gpa);
        m.z.deinit(gpa);
    }

    /// `Z_qp` at frequency index `f`. Asserts the indices are in range.
    pub fn at(m: *const PortMatrix, f: usize, q: usize, p: usize) Complex {
        const n = m.net.items.len;
        assert(f < m.frequency_hz.items.len);
        assert(q < n and p < n);
        return m.z.items[(f * n + q) * n + p];
    }
};

/// `network.Error`, and: `NoReturn`, a signal end has no return conductor
/// within the search distance (or no return net was named); `refusal`
/// names the net and the nearest distance. `ReturnIsSignal`: a net is named
/// both as a signal and as a return; `refusal` names it.
pub const Error = network.Error || error{ NoReturn, ReturnIsSignal };

/// The return node nearest a point and how far it is.
const Nearest = struct { node: u32, metres: f64 };

/// Solves `Z(f)` between the ports of `signals` into `out` (cleared), alone
/// or as loops per `options`. On error `out` is cleared and `refusal`
/// names the layer, net or distance. Asserts that the frequencies are
/// ascending and positive and the face fraction positive. Cost: the
/// partial inductances once, then a dense solve per frequency, O(B³) in the
/// sub-filaments.
pub fn extractPortsInto(gpa: Allocator, threads: u16, problem: Problem, signals: []const u32, options: Options, out: *PortMatrix, refusal: *Refusal) Error!void {
    const freqs = options.frequencies_hz;
    assert(freqs.len >= 1 and freqs[0] > 0.0);
    for (freqs[0 .. freqs.len - 1], freqs[1..]) |f0, f1| assert(f0 < f1);
    assert(options.face_fraction > 0.0);
    out.net.clearRetainingCapacity();
    out.frequency_hz.clearRetainingCapacity();
    out.z.clearRetainingCapacity();
    const order = try gpa.dupe(u32, signals);
    defer gpa.free(order);
    std.mem.sortUnstable(u32, order, {}, std.sort.asc(u32));
    const returns: []u32 = if (options.loop) |loop| try gpa.dupe(u32, loop.returns) else try gpa.alloc(u32, 0);
    defer gpa.free(returns);
    std.mem.sortUnstable(u32, returns, {}, std.sort.asc(u32));
    if (options.loop) |loop| {
        assert(loop.search_m > 0.0);
        for (returns) |r| {
            if (std.sort.binarySearch(u32, order, r, orderU32) != null) {
                refusal.net = r;
                return error.ReturnIsSignal;
            }
        }
        if (returns.len == 0) {
            refusal.* = .{ .net = order[0], .metres = std.math.inf(f64) };
            return error.NoReturn;
        }
    }

    var b: Builder = .init(gpa, problem, refusal);
    defer b.deinit();
    const keep = try gpa.alloc(bool, problem.store.layerCount());
    defer gpa.free(keep);
    network.keepInto(problem, keep);
    for (order) |net| try b.addNet(net, keep, .signal);
    for (returns) |net| try b.addNet(net, keep, .return_path);
    try b.checkCircuits();
    const port_a = try gpa.dupe(u32, b.port_a.items);
    defer gpa.free(port_a);
    const port_b = try gpa.dupe(u32, b.port_b.items);
    defer gpa.free(port_b);
    if (options.loop) |loop| try closeLoops(gpa, &b, order, loop.search_m, port_a, port_b);
    const nodes: u32 = @intCast(b.nodes.items.len);

    var cut: FilamentSet = .empty;
    defer cut.deinit(gpa);
    try skin.subdivideInto(gpa, &b.set, freqs[freqs.len - 1], options.face_fraction, &cut);
    const n = order.len;
    try out.z.resize(gpa, freqs.len * n * n);
    errdefer out.z.clearRetainingCapacity();
    try henry_solve.portImpedanceSweepInto(gpa, threads, &cut, nodes, port_a, port_b, freqs, out.z.items);
    try out.net.appendSlice(gpa, order);
    try out.frequency_hz.appendSlice(gpa, freqs);
    out.filaments = @intCast(b.set.len());
    out.sub_filaments = @intCast(cut.len());
    assert(out.z.items.len == out.frequency_hz.items.len * n * n);
}

// ---- private ----

fn orderU32(a: u32, b: u32) std.math.Order {
    return std.math.order(a, b);
}

/// Joins each signal's far end to its return contact (one node thereafter,
/// in `b.set`) and moves its port's negative terminal to its near end's
/// contact; refuses `NoReturn` when either contact is farther than
/// `search_m`. A contact is a strip on the return region nearest the end
/// among those under its edge (`contactInto`); with none under it, the
/// return cell nearest the end.
fn closeLoops(gpa: Allocator, b: *Builder, order: []const u32, search_m: f64, port_a: []u32, port_b: []u32) Error!void {
    assert(port_a.len == order.len and port_b.len == order.len);
    assert(b.port_edge.items.len == 2 * order.len);
    var contacts: [2]u32 = undefined;
    var joins: std.ArrayList([2]u32) = .empty;
    defer joins.deinit(gpa);
    for (order, port_a, port_b, 0..) |net, near, *far, k| {
        for ([_]u32{ near, far.* }, b.port_edge.items[2 * k ..][0..2], &contacts) |end, edge, *contact| {
            const found = try contactInto(gpa, b, b.nodes.items[end], edge);
            if (!(found.metres <= search_m)) {
                b.refusal.* = .{ .net = net, .metres = found.metres };
                return error.NoReturn;
            }
            contact.* = found.node;
        }
        // The far end and its contact become one node.
        try joins.append(gpa, .{ far.*, contacts[1] });
        far.* = contacts[0];
    }
    const parent = try gpa.alloc(u32, b.nodes.items.len);
    defer gpa.free(parent);
    for (parent, 0..) |*p, i| p.* = @intCast(i);
    for (joins.items) |j| join(parent, j[0], j[1]);
    for (b.set.n1.items, b.set.n2.items) |*n1, *n2| {
        n1.* = find(parent, n1.*);
        n2.* = find(parent, n2.*);
    }
    for (port_a, port_b) |*a, *c| {
        a.* = find(parent, a.*);
        c.* = find(parent, c.*);
        assert(a.* != c.*);
    }
}

/// The end's contact on the return conductors, and its straight-line
/// distance from the end at `at` (infinite with no return conductor). Of
/// the return regions spanning the end's edge line and overlapping its
/// width, the nearest takes a contact strip: a node on the line at the
/// middle of the shared width, joined to every cell beside the line within
/// it (`CellGrid.contactInto`), as a short across the wire's width would
/// be. Otherwise the return cell nearest the end is the contact.
fn contactInto(gpa: Allocator, b: *Builder, at: filament.Vec3, edge: network.Edge) Allocator.Error!Nearest {
    assert(edge.lo < edge.hi);
    var best: ?usize = null;
    var best_at: filament.Vec3 = undefined;
    var best_metres = std.math.inf(f64);
    for (b.returns.items, 0..) |rg, k| {
        const box = rg.box;
        const along_lo: f64 = @floatFromInt(if (edge.along_x) box.xlo else box.ylo);
        const along_hi: f64 = @floatFromInt(if (edge.along_x) box.xhi else box.yhi);
        const lo = @max(edge.lo, @as(f64, @floatFromInt(if (edge.along_x) box.ylo else box.xlo)));
        const hi = @min(edge.hi, @as(f64, @floatFromInt(if (edge.along_x) box.yhi else box.xhi)));
        if (!(along_lo <= edge.at and edge.at <= along_hi and lo < hi)) continue;
        const z = b.nodes.items[rg.grid.first][2];
        const mid = (lo + hi) / 2.0 * b.scale;
        const point: filament.Vec3 = if (edge.along_x) .{ edge.at * b.scale, mid, z } else .{ mid, edge.at * b.scale, z };
        const d = filament.norm(point - at);
        if (d < best_metres) {
            best = k;
            best_at = point;
            best_metres = d;
        }
    }
    if (best) |k| {
        const rg = b.returns.items[k];
        const box = rg.box;
        const lo = @max(edge.lo, @as(f64, @floatFromInt(if (edge.along_x) box.ylo else box.xlo)));
        const hi = @min(edge.hi, @as(f64, @floatFromInt(if (edge.along_x) box.yhi else box.xhi)));
        const node: u32 = @intCast(b.nodes.items.len);
        try b.nodes.append(gpa, best_at);
        const joined = try rg.grid.contactInto(gpa, edge.along_x, edge.at, lo, hi, node, b.scale, rg.thickness_m, rg.sigma, b.nodes.items, &b.set);
        // A strip narrower than every cell's centre spacing joins none; the
        // nearest cell stands in, and the new node stays alone.
        if (joined > 0) return .{ .node = node, .metres = best_metres };
    }
    return nearestReturn(b, at);
}

fn find(parent: []u32, x: u32) u32 {
    var r = x;
    while (parent[r] != r) r = parent[r];
    var c = x;
    while (parent[c] != r) {
        const next = parent[c];
        parent[c] = r;
        c = next;
    }
    return r;
}

/// Joins `y`'s set into `x`'s; the lower root represents both.
fn join(parent: []u32, x: u32, y: u32) void {
    const rx = find(parent, x);
    const ry = find(parent, y);
    if (rx == ry) return;
    if (rx < ry) parent[ry] = rx else parent[rx] = ry;
}

/// The return-conductor node nearest `at` (the lowest on a tie), and how
/// far; an infinite distance when there is none.
fn nearestReturn(b: *const Builder, at: filament.Vec3) Nearest {
    var best: Nearest = .{ .node = std.math.maxInt(u32), .metres = std.math.inf(f64) };
    for (b.span_role.items, b.span_from.items, b.span_to.items) |role, from, to| {
        if (role != .return_path) continue;
        for (from..to) |node| {
            const d = filament.norm(b.nodes.items[node] - at);
            if (d < best.metres) best = .{ .node = @intCast(node), .metres = d };
        }
    }
    if (best.node != std.math.maxInt(u32)) assert(best.metres >= 0.0);
    return best;
}
