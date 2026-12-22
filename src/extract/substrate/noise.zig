//! Substrate noise (reports E30, P31): the circuit a substrate solve's
//! ports make, driven by currents at some nets with others held quiet, at
//! one frequency. In: a `Solved` (its admittance, junction capacitances
//! and, for a map, its top-face potentials), the quiet and driven nodes,
//! the angular frequency. Out: every node's complex voltage per unit
//! drive (a column of the transfer impedance), and the top face's
//! potential for a set of node voltages. New in GPurify: the Rust
//! original solved no circuit.
//!
//! A node is a port net or a junction's silicon side. The nodal matrix is
//! the ports' admittance, symmetrised as the written network is (each
//! `Y_pq` the mean of `Y_pq` and `Y_qp`), plus `jωC` across each junction
//! between its net and its silicon node; a quiet node is held at 0 V and
//! leaves the system. Gaussian elimination with partial pivoting solves
//! it; a pivot below `1e-12` of the largest diagonal entry is a node with
//! no path to a quiet node or a grounded backside at that frequency (a
//! well's net at DC, a floating backside with nothing quiet), refused.
//! The face's potential is `Σ_p V_p φ_p`: each port's top-face solution
//! at 1 V weighted by its node's voltage, which superposition makes exact.
//!
//! Contents:
//! - `pub const Complex = std.math.Complex(f64)`
//! - `pub const Circuit = struct`, `Circuit.empty`, `deinit`, `nodeCount`, `nodeOf`
//! - `pub const Error = error{Singular} || Allocator.Error`
//! - `pub fn circuitInto(gpa: Allocator, solved: *const Solved, out: *Circuit) Allocator.Error!void`
//! - `pub fn responseInto(gpa: Allocator, solved: *const Solved, circuit: *const Circuit, quiet: []const u32, drive: []const u32, omega: f64, out: *std.ArrayList(Complex), singular: *u32) Error!void`
//! - `pub fn faceInto(solved: *const Solved, circuit: *const Circuit, volts: []const Complex, out: []Complex) void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const Solved = @import("root.zig").Solved;

pub const Complex = std.math.Complex(f64);

/// The nodes of a solve: `nets.items[k]` is node `k`, junction `j`'s
/// silicon side node `nets.len + j`.
pub const Circuit = struct {
    /// The port nets, ascending, each once.
    nets: std.ArrayList(u32) = .empty,
    /// Each port's node: its net's for a contact, its silicon side's for a
    /// junction.
    port_node: std.ArrayList(u32) = .empty,
    /// Each junction's net node.
    junction_net: std.ArrayList(u32) = .empty,

    pub const empty: Circuit = .{};

    pub fn deinit(c: *Circuit, gpa: Allocator) void {
        c.nets.deinit(gpa);
        c.port_node.deinit(gpa);
        c.junction_net.deinit(gpa);
    }

    pub fn nodeCount(c: *const Circuit) usize {
        return c.nets.items.len + c.junction_net.items.len;
    }

    /// `net`'s node, null for a net on no port.
    pub fn nodeOf(c: *const Circuit, net: u32) ?u32 {
        const at = std.sort.lowerBound(u32, c.nets.items, net, order);
        return if (at < c.nets.items.len and c.nets.items[at] == net) @intCast(at) else null;
    }
};

pub const Error = error{
    /// A node has no path to a quiet node or a grounded backside;
    /// `singular` names it.
    Singular,
} || Allocator.Error;

/// `solved`'s circuit into `out` (cleared).
pub fn circuitInto(gpa: Allocator, solved: *const Solved, out: *Circuit) Allocator.Error!void {
    out.nets.clearRetainingCapacity();
    out.port_node.clearRetainingCapacity();
    out.junction_net.clearRetainingCapacity();
    try out.nets.appendSlice(gpa, solved.net.items);
    std.mem.sortUnstable(u32, out.nets.items, {}, std.sort.asc(u32));
    var distinct: usize = 0;
    for (out.nets.items) |net| {
        if (distinct > 0 and out.nets.items[distinct - 1] == net) continue;
        out.nets.items[distinct] = net;
        distinct += 1;
    }
    out.nets.shrinkRetainingCapacity(distinct);
    for (solved.net.items, 0..) |net, p| {
        if (p < solved.contacts) {
            try out.port_node.append(gpa, out.nodeOf(net).?);
        } else {
            try out.port_node.append(gpa, @intCast(distinct + out.junction_net.items.len));
            try out.junction_net.append(gpa, out.nodeOf(net).?);
        }
    }
    assert(out.port_node.items.len == solved.net.items.len and out.junction_net.items.len == solved.junctionCount());
}

/// Every node's voltage with 1 A into each `drive` node in turn and the
/// `quiet` nodes at 0 V, at `omega` rad/s, into `out` (`[d * nodes +
/// node]`). A drive node that is quiet reads 0 V. Errors: `Singular`, with
/// `singular` the node (module doc).
pub fn responseInto(gpa: Allocator, solved: *const Solved, circuit: *const Circuit, quiet: []const u32, drive: []const u32, omega: f64, out: *std.ArrayList(Complex), singular: *u32) Error!void {
    const nodes = circuit.nodeCount();
    assert(circuit.port_node.items.len == solved.net.items.len and omega >= 0.0);
    for (quiet) |q| assert(q < nodes);
    for (drive) |d| assert(d < nodes);
    // Each node's row among the free ones, or `held`.
    const held = std.math.maxInt(u32);
    const row = try gpa.alloc(u32, nodes);
    defer gpa.free(row);
    @memset(row, 0);
    for (quiet) |q| row[q] = held;
    var m: u32 = 0;
    for (row) |*r| {
        if (r.* == held) continue;
        r.* = m;
        m += 1;
    }
    const cols = m + drive.len;
    const a = try gpa.alloc(Complex, @as(usize, m) * cols);
    defer gpa.free(a);
    @memset(a, .init(0.0, 0.0));
    const y = &solved.admittance;
    for (circuit.port_node.items, 0..) |pn, p| {
        if (row[pn] == held) continue;
        for (circuit.port_node.items, 0..) |qn, q| {
            if (row[qn] == held) continue;
            a[row[pn] * cols + row[qn]].re += 0.5 * (y.at(p, q) + y.at(q, p));
        }
    }
    for (circuit.junction_net.items, solved.junction_ff.items, 0..) |net_node, ff, j| {
        const b = omega * ff * 1e-15;
        const ends = [2]u32{ net_node, @intCast(circuit.nets.items.len + j) };
        for (ends) |e| for (ends) |f| {
            if (row[e] == held or row[f] == held) continue;
            a[row[e] * cols + row[f]].im += if (e == f) b else -b;
        };
    }
    for (drive, 0..) |d, k| {
        if (row[d] != held) a[row[d] * cols + m + k] = .init(1.0, 0.0);
    }
    var stuck: u32 = 0;
    eliminate(a, m, cols, &stuck) catch |err| {
        singular.* = @intCast(std.mem.indexOfScalar(u32, row, stuck).?);
        return err;
    };
    try out.resize(gpa, drive.len * nodes);
    for (0..drive.len) |k| {
        for (row, out.items[k * nodes ..][0..nodes]) |r, *v| v.* = if (r == held) .init(0.0, 0.0) else a[r * cols + m + k];
    }
}

/// The top face's potential, `out[i * ny + j]`, with the circuit's nodes
/// at `volts`. Asserts `solved` kept its face.
pub fn faceInto(solved: *const Solved, circuit: *const Circuit, volts: []const Complex, out: []Complex) void {
    const n = solved.lines.x.items.len * solved.lines.y.items.len;
    assert(out.len == n and volts.len == circuit.nodeCount());
    assert(solved.face.items.len == solved.net.items.len * n);
    @memset(out, .init(0.0, 0.0));
    for (circuit.port_node.items, 0..) |node, p| {
        const v = volts[node];
        for (out, solved.face.items[p * n ..][0..n]) |*o, phi| o.* = o.add(v.mul(.init(phi, 0.0)));
    }
}

// ---- private ----

fn order(a: u32, b: u32) std.math.Order {
    return std.math.order(a, b);
}

/// Gauss-Jordan on `a` (`m` rows of `cols`, the last `cols - m` the right
/// sides) with partial pivoting, leaving the solutions in those columns.
/// On `Singular`, `stuck` is the unknown that found no pivot.
fn eliminate(a: []Complex, m: u32, cols: usize, stuck: *u32) error{Singular}!void {
    assert(a.len == @as(usize, m) * cols and cols >= m);
    var scale: f64 = 0.0;
    for (0..m) |i| scale = @max(scale, a[i * cols + i].magnitude());
    for (0..m) |k| {
        var best = k;
        for (k..m) |i| {
            if (a[i * cols + k].magnitude() > a[best * cols + k].magnitude()) best = i;
        }
        if (!(a[best * cols + k].magnitude() > 1e-12 * scale)) {
            stuck.* = @intCast(k);
            return error.Singular;
        }
        if (best != k) for (0..cols) |c| std.mem.swap(Complex, &a[k * cols + c], &a[best * cols + c]);
        const inv = Complex.init(1.0, 0.0).div(a[k * cols + k]);
        for (k..cols) |c| a[k * cols + c] = a[k * cols + c].mul(inv);
        for (0..m) |i| {
            if (i == k) continue;
            const f = a[i * cols + k];
            if (f.re == 0.0 and f.im == 0.0) continue;
            for (k..cols) |c| a[i * cols + c] = a[i * cols + c].sub(f.mul(a[k * cols + c]));
        }
    }
}
