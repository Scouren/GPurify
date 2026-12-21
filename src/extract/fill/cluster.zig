//! One cluster of floating fill pieces eliminated onto the network nodes
//! it touches (catalog PEX-012). In: the cluster's capacitance entries, by
//! piece. Out: the couplings and ground capacitances the elimination leaves
//! on those nodes, appended to the kept network.
//!
//! Two methods give one answer, the Schur complement of the pieces' rows
//! (Kron 1939). `dense` factors the cluster's nodal matrix (Cholesky) and
//! solves one column per node; its memory is the square of the cluster, so
//! root.zig takes it up to `max_dense` pieces. `star_mesh` eliminates one
//! piece at a time, fewest neighbours first: a piece with total
//! capacitance `Y` and neighbours `i` by `cᵢ` is replaced by `cᵢcⱼ/Y`
//! between each two neighbours and `cᵢ g/Y` to ground for its own ground
//! capacitance `g` (Rosen's star-mesh transform, 1924), each step exact.
//! A fill array's pieces touch a few neighbours each, so the couplings the
//! steps add stay near the array's own; `max_edges` bounds them.
//!
//! Contents:
//! - `pub const End`, `End.ground`, `End.eql(a: End, b: End) bool`, `pub const Entry = struct { piece: u32, there: End, ff: f64 }`
//! - `pub const Cluster = struct { entries, run_start, pieces, members, nodes }`
//! - `pub const Method = enum { dense, star_mesh }`, `pub const max_edges: usize`
//! - `pub fn reduceInto(gpa: Allocator, c: Cluster, method: Method, net_of: []const u32, kept: *ParasiticNetwork) (error{Cluster} || Allocator.Error)!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const cholesky = @import("../cholesky.zig");
const ParasiticNetwork = @import("../network.zig").ParasiticNetwork;

/// One end of a capacitance: a net's node, a fill piece (its net), or ground.
pub const End = struct {
    tag: enum(u8) { node, fill, ground },
    id: u32,

    pub const ground: End = .{ .tag = .ground, .id = 0 };

    pub fn eql(a: End, b: End) bool {
        return a.tag == b.tag and a.id == b.id;
    }
};

/// A floating piece's capacitance to another end, in the order found.
pub const Entry = struct { piece: u32, there: End, ff: f64 };

/// A view of one cluster: every floating piece's entries, grouped by piece
/// (`entries[run_start[k]..run_start[k + 1]]` are `pieces[k]`'s), the
/// cluster's members as indices into `pieces`, ascending, and the network
/// nodes they touch, ascending.
pub const Cluster = struct {
    entries: []const Entry,
    run_start: []const u32,
    pieces: []const u32,
    members: []const u32,
    nodes: []const u32,
};

pub const Method = enum { dense, star_mesh };

/// The most couplings a star-mesh elimination may hold at once, the
/// cluster's own and those its steps add: 16 Mi, about 400 MiB.
pub const max_edges: usize = 1 << 24;

/// One local vertex's neighbours and the capacitance to each, in the order
/// first joined.
const Row = std.AutoArrayHashMapUnmanaged(u32, f64);

/// Appends to `kept` what eliminating `c` by `method` leaves: for every
/// two of its nodes on different nets a coupling where it is positive, then
/// each node's capacitance to ground where positive, node by node. A
/// cluster with no capacitance to any node or to ground changes nothing.
/// Errors: `Cluster`, a star-mesh past `max_edges`, `kept` then holding
/// nothing of `c`.
pub fn reduceInto(gpa: Allocator, c: Cluster, method: Method, net_of: []const u32, kept: *ParasiticNetwork) (error{Cluster} || Allocator.Error)!void {
    assert(c.run_start.len == c.pieces.len + 1 and c.members.len > 0);
    const m = c.nodes.len;
    // `coupling[i * m + j]` and `ground[i]` for the nodes, then written.
    const coupling = try gpa.alloc(f64, m * m);
    defer gpa.free(coupling);
    @memset(coupling, 0.0);
    const ground = try gpa.alloc(f64, m);
    defer gpa.free(ground);
    @memset(ground, 0.0);
    switch (method) {
        .dense => try dense(gpa, c, coupling, ground),
        .star_mesh => try starMesh(gpa, c, coupling, ground),
    }
    for (0..m) |i| {
        for (i + 1..m) |j| {
            const mij = coupling[i * m + j];
            if (mij > 0.0 and net_of[c.nodes[i]] != net_of[c.nodes[j]]) try kept.push(gpa, .at(c.nodes[i]), .at(c.nodes[j]), .coupling_cap, mij);
        }
        if (ground[i] > 0.0) try kept.push(gpa, .at(c.nodes[i]), .ground, .ground_cap, ground[i]);
    }
}

// ---- private ----

/// The Schur complement by one factorisation: `M = Y_faᵀ Y_ff⁻¹ Y_fa`,
/// `M_ij` the capacitance node `i` sees to node `j` through the cluster,
/// and what it sees to the cluster less all of `M`'s row, to ground. A
/// singular cluster leaves both zero.
fn dense(gpa: Allocator, c: Cluster, coupling: []f64, ground: []f64) Allocator.Error!void {
    const k = c.members.len;
    const m = c.nodes.len;
    const yff = try gpa.alloc(f64, k * k);
    defer gpa.free(yff);
    @memset(yff, 0.0);
    const yfa = try gpa.alloc(f64, k * m);
    defer gpa.free(yfa);
    @memset(yfa, 0.0);
    for (c.members, 0..) |piece, a| {
        for (c.entries[c.run_start[piece]..c.run_start[piece + 1]]) |e| {
            yff[a * k + a] += e.ff;
            switch (e.there.tag) {
                .ground => {},
                .node => yfa[a * m + indexOf(c.nodes, e.there.id)] -= e.ff,
                .fill => yff[a * k + indexOf(c.members, @intCast(indexOf(c.pieces, e.there.id)))] -= e.ff,
            }
        }
    }
    if (!cholesky.factorInPlace(yff, k)) return;
    // X = Y_ff⁻¹ Y_fa, column `j` at `x[j * k ..]`.
    const x = try gpa.alloc(f64, m * k);
    defer gpa.free(x);
    for (0..m) |j| {
        const column = x[j * k ..][0..k];
        for (column, 0..) |*col, a| col.* = yfa[a * m + j];
        cholesky.solveInPlace(yff, k, column);
    }
    for (0..m) |i| {
        var to_cluster: f64 = 0.0;
        for (0..k) |a| to_cluster += -yfa[a * m + i];
        var through: f64 = 0.0;
        for (0..m) |j| {
            var mij: f64 = 0.0;
            for (0..k) |a| mij += -yfa[a * m + i] * -x[j * k + a];
            through += mij;
            coupling[i * m + j] = mij;
        }
        ground[i] = to_cluster - through;
    }
}

/// The Schur complement by star-mesh steps: local vertices `0..k` are the
/// members, `k..k + m` the nodes; pieces go fewest neighbours first, ties
/// by lowest index, from a heap of `(neighbours, vertex)` keys whose stale
/// keys are skipped.
fn starMesh(gpa: Allocator, c: Cluster, coupling: []f64, ground_out: []f64) (error{Cluster} || Allocator.Error)!void {
    const k = c.members.len;
    const m = c.nodes.len;
    const adj = try gpa.alloc(Row, k + m);
    for (adj) |*r| r.* = .empty;
    defer {
        for (adj) |*r| r.deinit(gpa);
        gpa.free(adj);
    }
    const ground = try gpa.alloc(f64, k + m);
    defer gpa.free(ground);
    @memset(ground, 0.0);
    var edges: usize = 0;
    for (c.members, 0..) |piece, a| {
        for (c.entries[c.run_start[piece]..c.run_start[piece + 1]]) |e| switch (e.there.tag) {
            .ground => ground[a] += e.ff,
            .node => {
                const b: u32 = @intCast(k + indexOf(c.nodes, e.there.id));
                edges += try join(gpa, &adj[a], b, e.ff);
                edges += try join(gpa, &adj[b], @intCast(a), e.ff);
            },
            // The other piece's entries hold the other direction.
            .fill => edges += try join(gpa, &adj[a], @intCast(indexOf(c.members, @intCast(indexOf(c.pieces, e.there.id)))), e.ff),
        };
    }
    var heap: std.ArrayList(u64) = .empty;
    defer heap.deinit(gpa);
    for (0..k) |a| try push(gpa, &heap, adj[a].count(), @intCast(a));
    const gone = try gpa.alloc(bool, k);
    defer gpa.free(gone);
    @memset(gone, false);
    var neighbour: std.ArrayList(u32) = .empty;
    defer neighbour.deinit(gpa);
    var weight: std.ArrayList(f64) = .empty;
    defer weight.deinit(gpa);
    var eliminated: usize = 0;
    while (heap.items.len > 0) {
        const key = pop(&heap);
        const p: u32 = @truncate(key);
        if (gone[p] or adj[p].count() != key >> 32) continue;
        gone[p] = true;
        eliminated += 1;
        neighbour.clearRetainingCapacity();
        weight.clearRetainingCapacity();
        try neighbour.appendSlice(gpa, adj[p].keys());
        try weight.appendSlice(gpa, adj[p].values());
        edges -= 2 * neighbour.items.len;
        adj[p].clearRetainingCapacity();
        for (neighbour.items) |i| assert(adj[i].orderedRemove(p));
        var y = ground[p];
        for (weight.items) |w| y += w;
        if (!(y > 0.0)) continue;
        for (neighbour.items, weight.items, 0..) |i, wi, at| {
            ground[i] += wi * ground[p] / y;
            for (neighbour.items[at + 1 ..], weight.items[at + 1 ..]) |j, wj| {
                edges += try join(gpa, &adj[i], j, wi * wj / y);
                edges += try join(gpa, &adj[j], i, wi * wj / y);
            }
        }
        if (edges > max_edges) return error.Cluster;
        for (neighbour.items) |i| if (i < k) try push(gpa, &heap, adj[i].count(), i);
    }
    assert(eliminated == k);
    for (0..m) |i| {
        ground_out[i] = ground[k + i];
        var it = adj[k + i].iterator();
        while (it.next()) |e| coupling[i * m + (e.key_ptr.* - k)] = e.value_ptr.*;
    }
}

/// Adds `ff` to `row`'s capacitance to `to`; 1 when the neighbour is new.
fn join(gpa: Allocator, row: *Row, to: u32, ff: f64) Allocator.Error!usize {
    const got = try row.getOrPut(gpa, to);
    if (got.found_existing) {
        got.value_ptr.* += ff;
        return 0;
    }
    got.value_ptr.* = ff;
    return 1;
}

/// A binary min-heap of `(neighbours << 32) | vertex` keys.
fn push(gpa: Allocator, heap: *std.ArrayList(u64), degree: usize, vertex: u32) Allocator.Error!void {
    try heap.append(gpa, (@as(u64, @intCast(degree)) << 32) | vertex);
    var at = heap.items.len - 1;
    while (at > 0) {
        const up = (at - 1) / 2;
        if (heap.items[up] <= heap.items[at]) break;
        std.mem.swap(u64, &heap.items[up], &heap.items[at]);
        at = up;
    }
}

fn pop(heap: *std.ArrayList(u64)) u64 {
    const top = heap.items[0];
    const last = heap.pop().?;
    if (heap.items.len == 0) return top;
    heap.items[0] = last;
    var at: usize = 0;
    while (true) {
        const l = 2 * at + 1;
        if (l >= heap.items.len) break;
        const r = l + 1;
        const child = if (r < heap.items.len and heap.items[r] < heap.items[l]) r else l;
        if (heap.items[at] <= heap.items[child]) break;
        std.mem.swap(u64, &heap.items[at], &heap.items[child]);
        at = child;
    }
    return top;
}

fn indexOf(sorted: []const u32, key: u32) usize {
    return std.sort.binarySearch(u32, sorted, key, orderU32).?;
}

fn orderU32(key: u32, item: u32) std.math.Order {
    return std.math.order(key, item);
}

// ---- tests ----

test "star-mesh steps equal the dense Schur complement" {
    // Oracle: a reference implementation by another algorithm: random
    // clusters (pieces coupled at random to each other, to five nodes on
    // three nets and to ground) reduced by one Cholesky factorisation and
    // by sequential star-mesh steps give the same couplings and grounds.
    const gpa = std.testing.allocator;
    var prng = std.Random.DefaultPrng.init(0x3d1c);
    const random = prng.random();
    for (0..20) |_| {
        const k = 2 + random.uintLessThan(u32, 40);
        var entries: std.ArrayList(Entry) = .empty;
        defer entries.deinit(gpa);
        for (0..k) |a| {
            for (0..k) |b| if (a < b and random.float(f64) < 0.15) {
                const ff = 0.1 + random.float(f64);
                try entries.append(gpa, .{ .piece = @intCast(a), .there = .{ .tag = .fill, .id = @intCast(b) }, .ff = ff });
                try entries.append(gpa, .{ .piece = @intCast(b), .there = .{ .tag = .fill, .id = @intCast(a) }, .ff = ff });
            };
            if (random.boolean()) try entries.append(gpa, .{ .piece = @intCast(a), .there = End.ground, .ff = random.float(f64) });
            try entries.append(gpa, .{ .piece = @intCast(a), .there = .{ .tag = .node, .id = random.uintLessThan(u32, 5) }, .ff = 0.5 + random.float(f64) });
        }
        std.mem.sort(Entry, entries.items, {}, struct {
            fn less(_: void, x: Entry, y: Entry) bool {
                return x.piece < y.piece;
            }
        }.less);
        const run_start = try gpa.alloc(u32, k + 1);
        defer gpa.free(run_start);
        @memset(run_start, 0);
        for (entries.items) |e| run_start[e.piece + 1] += 1;
        for (1..k + 1) |i| run_start[i] += run_start[i - 1];
        const ids = try gpa.alloc(u32, k);
        defer gpa.free(ids);
        for (ids, 0..) |*x, i| x.* = @intCast(i);
        const c: Cluster = .{ .entries = entries.items, .run_start = run_start, .pieces = ids, .members = ids, .nodes = &.{ 0, 1, 2, 3, 4 } };
        var got: [2][6][6]f64 = @splat(@splat(@splat(0.0)));
        for (&got, [2]Method{ .dense, .star_mesh }) |*g, method| {
            var n: ParasiticNetwork = .empty;
            defer n.deinit(gpa);
            try reduceInto(gpa, c, method, &.{ 0, 0, 1, 1, 2 }, &n);
            for (n.from.items, n.to.items, n.value.items) |f, t, v| g[@backingInt(f)][if (t == .ground) 5 else @backingInt(t)] += v;
        }
        for (got[0], got[1]) |r0, r1| for (r0, r1) |v0, v1| try std.testing.expectApproxEqAbs(v0, v1, 1e-9);
    }
}
