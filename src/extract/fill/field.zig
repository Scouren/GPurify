//! Fill inside the field solve (catalog PEX-012). In: the analytical
//! network, its fill nets and the nets the field solver takes. Out: the
//! fill nets that join those nets in the field, the analytical elements the
//! field then replaces, and the solved Maxwell matrix reduced back onto the
//! solved nets by the fill's treatment.
//!
//! A cluster of fill pieces (pieces joined by capacitance, ignored ones
//! left out) enters the field when it couples to a solved net and to no
//! net the field leaves out: its every neighbour is then in the field, so
//! no piece's charge is split between the solve and the closed forms. A
//! cluster that also touches an unsolved net keeps its closed forms, as
//! fill did before. In the field, a grounded piece is a conductor held at
//! 0 V, its row and column dropped from the Maxwell matrix `C`, and a
//! floating one carries no charge: the solved nets' matrix becomes `C_aa −
//! C_af C_ff⁻¹ C_fa` (the floating rows' Schur complement, Kron 1939).
//!
//! Contents:
//! - `pub const Fill = struct { net: u32, treatment: FillTreatment }`
//! - `pub fn inFieldInto(gpa: Allocator, network: *const ParasiticNetwork, fills: []const Fill, solved: []const u32, out: *std.ArrayList(Fill)) Allocator.Error!void`
//! - `pub fn dropBetween(network: *ParasiticNetwork, solved: []const u32, in_field: []const Fill) void`
//! - `pub const MatrixError = error{Singular} || Allocator.Error`
//! - `pub fn reduceMatrix(gpa: Allocator, matrix: *CapMatrix, in_field: []const Fill) MatrixError!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const ingest = @import("ingest");
const cholesky = @import("../cholesky.zig");
const network_mod = @import("../network.zig");
const NodeId = network_mod.NodeId;
const ParasiticNetwork = network_mod.ParasiticNetwork;
const CapMatrix = @import("../field/capacitance.zig").CapMatrix;

/// One fill net and its treatment.
pub const Fill = struct { net: u32, treatment: ingest.deck.FillTreatment };

/// `Singular`: the floating pieces' block of the solved matrix is not
/// positive definite, so the solve gave no charge-free state for them.
pub const MatrixError = error{Singular} || Allocator.Error;

/// What a node's net is to the field (`classOf`).
const Class = union(enum) { fill: u32, solved, other, ignored };

/// Appends, ascending, every fill net of `fills` (ascending) whose cluster
/// couples to a net of `solved` (ascending) and to no other net that is
/// not fill; ignored fill joins no cluster and never enters, and fill the
/// field already takes by name is a solved net.
pub fn inFieldInto(gpa: Allocator, network: *const ParasiticNetwork, fills: []const Fill, solved: []const u32, out: *std.ArrayList(Fill)) Allocator.Error!void {
    if (fills.len == 0 or solved.len == 0) return;
    assert(std.sort.isSorted(u32, solved, {}, std.sort.asc(u32)));
    const parent = try gpa.alloc(u32, fills.len);
    defer gpa.free(parent);
    for (parent, 0..) |*x, i| x.* = @intCast(i);
    const flags = try gpa.alloc(packed struct(u8) { solved: bool, other: bool, _: u6 = 0 }, fills.len);
    defer gpa.free(flags);
    @memset(flags, .{ .solved = false, .other = false });
    // Join the clusters, then mark what each touches.
    for (0..2) |pass| {
        for (network.from.items, network.to.items, network.kind.items) |from, to, kind| {
            if (kind != .ground_cap and kind != .coupling_cap or to == .ground) continue;
            const a = classOf(network, fills, solved, from);
            const b = classOf(network, fills, solved, to);
            for ([2][2]Class{ .{ a, b }, .{ b, a } }) |pair| {
                const fill = switch (pair[0]) {
                    .fill => |f| f,
                    else => continue,
                };
                switch (pair[1]) {
                    .fill => |g| if (pass == 0) {
                        const ra = root(parent, fill);
                        const rb = root(parent, g);
                        parent[@max(ra, rb)] = @min(ra, rb);
                    },
                    .solved => if (pass == 1) {
                        flags[root(parent, fill)].solved = true;
                    },
                    .other => if (pass == 1) {
                        flags[root(parent, fill)].other = true;
                    },
                    .ignored => {},
                }
            }
        }
    }
    for (fills, 0..) |f, i| {
        if (f.treatment == .ignored or has(solved, f.net)) continue;
        const r = flags[root(parent, @intCast(i))];
        if (r.solved and !r.other) try out.append(gpa, f);
    }
}

/// Removes, in order, every element between a node of a `solved` net and a
/// node of an `in_field` net: the field solve holds that capacitance now.
pub fn dropBetween(network: *ParasiticNetwork, solved: []const u32, in_field: []const Fill) void {
    if (in_field.len == 0) return;
    const nets = network.node_net.items;
    var kept: usize = 0;
    const count = network.elementCount();
    for (0..count) |i| {
        const from = network.from.items[i];
        const to = network.to.items[i];
        const drop = to != .ground and blk: {
            const a = nets[@backingInt(from)];
            const b = nets[@backingInt(to)];
            break :blk (has(solved, a) and isFill(in_field, b)) or (has(solved, b) and isFill(in_field, a));
        };
        if (drop) continue;
        network.from.items[kept] = from;
        network.to.items[kept] = to;
        network.kind.items[kept] = network.kind.items[i];
        network.value.items[kept] = network.value.items[i];
        kept += 1;
    }
    assert(kept <= count);
    network.from.shrinkRetainingCapacity(kept);
    network.to.shrinkRetainingCapacity(kept);
    network.kind.shrinkRetainingCapacity(kept);
    network.value.shrinkRetainingCapacity(kept);
}

/// Reduces `matrix`, solved over its nets with `in_field`'s among them,
/// onto the rest: grounded rows and columns dropped, floating ones
/// eliminated by their Schur complement (the floating block symmetrised,
/// the rest read as solved). Errors: `Singular`, `matrix` then unchanged.
pub fn reduceMatrix(gpa: Allocator, matrix: *CapMatrix, in_field: []const Fill) MatrixError!void {
    if (in_field.len == 0) return;
    const n = matrix.dim();
    const v = matrix.value.items;
    assert(v.len == n * n);
    var kept: std.ArrayList(u32) = .empty;
    defer kept.deinit(gpa);
    var floating: std.ArrayList(u32) = .empty;
    defer floating.deinit(gpa);
    for (matrix.net.items, 0..) |net, i| {
        const t = treatmentOf(in_field, net) orelse {
            try kept.append(gpa, @intCast(i));
            continue;
        };
        if (t == .floating) try floating.append(gpa, @intCast(i));
    }
    const a = kept.items;
    const f = floating.items;
    const yff = try gpa.alloc(f64, f.len * f.len);
    defer gpa.free(yff);
    for (f, 0..) |r, x| for (f, 0..) |c, y| {
        yff[x * f.len + y] = (v[r * n + c] + v[c * n + r]) / 2.0;
    };
    if (f.len > 0 and !cholesky.factorInPlace(yff, f.len)) return error.Singular;
    // X = C_ff⁻¹ C_fa, column `j` at `x[j * f.len ..]`.
    const x = try gpa.alloc(f64, a.len * f.len);
    defer gpa.free(x);
    for (a, 0..) |c, j| {
        const column = x[j * f.len ..][0..f.len];
        for (f, column) |r, *slot| slot.* = v[r * n + c];
        if (f.len > 0) cholesky.solveInPlace(yff, f.len, column);
    }
    const out = try gpa.alloc(f64, a.len * a.len);
    defer gpa.free(out);
    for (a, 0..) |r, i| for (a, 0..) |c, j| {
        var through: f64 = 0.0;
        for (f, 0..) |k, at| through += v[r * n + k] * x[j * f.len + at];
        out[i * a.len + j] = v[r * n + c] - through;
    };
    for (a, 0..) |r, i| matrix.net.items[i] = matrix.net.items[r];
    matrix.net.shrinkRetainingCapacity(a.len);
    @memcpy(matrix.value.items[0..out.len], out);
    matrix.value.shrinkRetainingCapacity(out.len);
}

// ---- private ----

/// What a node's net is: a solved net (fill the field takes by name too),
/// a fill net (its index in `fills`), ignored fill, or another.
fn classOf(network: *const ParasiticNetwork, fills: []const Fill, solved: []const u32, node: NodeId) Class {
    const net = network.node_net.items[@backingInt(node)];
    if (has(solved, net)) return .solved;
    if (indexOf(fills, net)) |i| return if (fills[i].treatment == .ignored) .ignored else .{ .fill = @intCast(i) };
    return .other;
}

fn indexOf(fills: []const Fill, net: u32) ?usize {
    var lo: usize = 0;
    var hi: usize = fills.len;
    while (lo < hi) {
        const mid = lo + (hi - lo) / 2;
        if (fills[mid].net < net) lo = mid + 1 else hi = mid;
    }
    return if (lo < fills.len and fills[lo].net == net) lo else null;
}

fn treatmentOf(fills: []const Fill, net: u32) ?ingest.deck.FillTreatment {
    return if (indexOf(fills, net)) |i| fills[i].treatment else null;
}

fn isFill(fills: []const Fill, net: u32) bool {
    return indexOf(fills, net) != null;
}

fn has(sorted: []const u32, net: u32) bool {
    return std.sort.binarySearch(u32, sorted, net, struct {
        fn order(key: u32, item: u32) std.math.Order {
            return std.math.order(key, item);
        }
    }.order) != null;
}

/// The union-find root of `start`, halving the path.
fn root(parent: []u32, start: u32) u32 {
    var k = start;
    while (parent[k] != k) {
        parent[k] = parent[parent[k]];
        k = parent[k];
    }
    return k;
}

// ---- tests ----

test "a floating row of the field matrix reduces to series capacitors" {
    // Oracle: closed form: the Maxwell matrix of a capacitor network (a to
    // a piece 2 fF, the piece to b 3 fF and to ground 1 fF, a to b 0.5
    // fF) reduced by its floating row leaves a–b `0.5 + 2·3/6` fF and a
    // to ground `2·1/6`; grounded, the piece's couplings become ground and
    // a–b is 0.5 fF.
    const gpa = std.testing.allocator;
    // Rows a, piece, b: diagonal the total, off-diagonal minus the coupling.
    const c = [9]f64{ 2.5, -2.0, -0.5, -2.0, 6.0, -3.0, -0.5, -3.0, 3.5 };
    for ([_]struct { ingest.deck.FillTreatment, f64, f64 }{ .{ .floating, 1.5, 2.0 / 6.0 }, .{ .grounded, 0.5, 2.0 } }) |row| {
        var m: CapMatrix = .{};
        defer m.deinit(gpa);
        try m.net.appendSlice(gpa, &.{ 0, 1, 2 });
        try m.value.appendSlice(gpa, &c);
        try reduceMatrix(gpa, &m, &.{.{ .net = 1, .treatment = row[0] }});
        try std.testing.expectEqualSlices(u32, &.{ 0, 2 }, m.net.items);
        try std.testing.expectApproxEqAbs(row[1], -m.value.items[1], 1e-12);
        try std.testing.expectApproxEqAbs(row[2], m.value.items[0] + m.value.items[1], 1e-12);
    }
}
