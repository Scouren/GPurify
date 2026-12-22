//! Networks of one design at several process states, aligned slot for
//! slot (`alignInto`), and the envelope SPEF's default triplet takes from
//! them: per slot, the smallest value, the nominal's, and the largest,
//! written `min:typ:max` (`envelopeInto`). Ported from
//! src/export/parasitic.rs (`slots`, `envelope`); `alignInto` is new
//! (P21: the IEEE 1481 triplet of three named corners, and P23's
//! differences, read aligned networks).
//!
//! A slot is canonical order's key less the value: near node, far node
//! (ground first), kind. Elements sharing a slot combine first:
//! capacitances and mutual inductances add, resistances and inductances
//! (substrate included) combine in parallel, folded in row order. A
//! capacitance a network lacks reads 0 there (a coupling a corner's
//! thinner layer leaves out of the closed forms' reach); any other missing
//! element is refused.
//!
//! The envelope is not one physical state: the min R and the min C of one
//! net may come from different corners. A self-consistent triplet is three
//! named corners' aligned networks (spef.zig `writeSpefTriplet`).
//!
//! Contents:
//! - `pub fn alignInto(gpa: Allocator, networks: []const *const ParasiticNetwork, out: []ParasiticNetwork, diag: *Diagnostic) Error!void`
//! - `pub fn envelopeInto(gpa: Allocator, nominal: *const ParasiticNetwork, corners: []const *const ParasiticNetwork, out: *[3]ParasiticNetwork, diag: *Diagnostic) Error!void`
//! - `pub fn derivativesInto(gpa: Allocator, nominal: *const ParasiticNetwork, ends: []const [2]*const ParasiticNetwork, steps: []const f64, out: []ParasiticNetwork, diag: *Diagnostic) Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const network_mod = @import("extract").network;
const Kind = network_mod.Kind;
const NodeId = network_mod.NodeId;
const ParasiticNetwork = network_mod.ParasiticNetwork;
const header = @import("header.zig");
const Error = header.Error;
const Diagnostic = header.Diagnostic;

/// One slot of one network: `from << 72 | far << 8 | kind`, far 0 for
/// ground and node + 1 otherwise, so keys sort as canonical order does.
const Slot = struct { key: u128, value: f64 };

/// Fills `out[k]` (each cleared) with `networks[k]`'s values on every slot
/// any of them holds, ascending, on `networks[0]`'s nodes: element `i` of
/// every `out[k]` is the same slot. Refused (`Unrepresentable`) when a
/// resistance or inductance is in one network and not another. Asserts
/// `out` and `networks` have one length, at least one, and every network
/// has `networks[0]`'s nodes. `gpa` holds scratch until return.
pub fn alignInto(gpa: Allocator, networks: []const *const ParasiticNetwork, out: []ParasiticNetwork, diag: *Diagnostic) Error!void {
    assert(networks.len == out.len);
    assert(networks.len > 0);
    for (networks[1..]) |n| assert(std.mem.eql(u32, n.node_net.items, networks[0].node_net.items));
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const all = try arena.alloc([]const Slot, networks.len);
    for (networks, all) |n, *s| s.* = try slots(arena, n);
    var keys: std.ArrayList(u128) = .empty;
    for (all) |s| for (s) |slot| try keys.append(arena, slot.key);
    std.mem.sortUnstable(u128, keys.items, {}, std.sort.asc(u128));
    for (out) |*n| {
        n.clear();
        try n.node_net.appendSlice(gpa, networks[0].node_net.items);
        try n.node_layer.appendSlice(gpa, networks[0].node_layer.items);
    }
    const cursor = try arena.alloc(usize, all.len);
    @memset(cursor, 0);
    for (keys.items, 0..) |key, i| {
        if (i > 0 and keys.items[i - 1] == key) continue;
        const kind: Kind = @fromBackingInt(@intCast(@as(u8, @truncate(key))));
        const from: NodeId = @fromBackingInt(@intCast(key >> 72));
        const far_plus: u64 = @truncate(key >> 8);
        const to: NodeId = if (far_plus == 0) .ground else @fromBackingInt(@intCast(far_plus - 1));
        for (all, cursor, out) |s, *at, *n| {
            const value = if (at.* < s.len and s[at.*].key == key) blk: {
                at.* += 1;
                break :blk s[at.* - 1].value;
            } else switch (kind) {
                // A coupling out of reach at one stack is no coupling there.
                .ground_cap, .coupling_cap => 0.0,
                .resistance, .inductance, .mutual_inductance, .substrate_resistance, .junction_cap => {
                    diag.what = "a resistance or inductance at one process corner and not another";
                    return error.Unrepresentable;
                },
            };
            try n.push(gpa, from, to, kind, value);
        }
    }
    for (all, cursor) |s, at| assert(at == s.len);
}

/// Fills `out` (each cleared) with the low, nominal and high networks on
/// `nominal`'s nodes. `corners` must have `nominal`'s nodes; `gpa` holds
/// scratch until return.
pub fn envelopeInto(gpa: Allocator, nominal: *const ParasiticNetwork, corners: []const *const ParasiticNetwork, out: *[3]ParasiticNetwork, diag: *Diagnostic) Error!void {
    const all = try gpa.alloc(*const ParasiticNetwork, corners.len + 1);
    defer gpa.free(all);
    all[0] = nominal;
    @memcpy(all[1..], corners);
    const aligned = try gpa.alloc(ParasiticNetwork, all.len);
    defer gpa.free(aligned);
    @memset(aligned, .empty);
    defer for (aligned) |*n| n.deinit(gpa);
    try alignInto(gpa, all, aligned, diag);
    for (out) |*n| {
        n.clear();
        try n.node_net.appendSlice(gpa, nominal.node_net.items);
        try n.node_layer.appendSlice(gpa, nominal.node_layer.items);
    }
    const first = &aligned[0];
    for (first.from.items, first.to.items, first.kind.items, 0..) |from, to, kind, row| {
        var low = std.math.inf(f64);
        var high = -std.math.inf(f64);
        for (aligned) |n| {
            low = @min(low, n.value.items[row]);
            high = @max(high, n.value.items[row]);
        }
        for (out, [3]f64{ low, first.value.items[row], high }) |*n, raw| try n.push(gpa, from, to, kind, raw);
    }
    assert(out[0].elementCount() == first.elementCount());
}

/// `out[0]` the nominal aligned on every slot any network holds, and
/// `out[1 + k]` on the same slots the central difference
/// `(ends[k][0] − ends[k][1]) / (2·steps[k])`: each value's derivative by
/// parameter `k`, from its value at `+step` and at `−step`. Refused as
/// `alignInto` refuses. Asserts one step per pair, each positive and
/// finite, and `out` one longer than `ends`.
pub fn derivativesInto(gpa: Allocator, nominal: *const ParasiticNetwork, ends: []const [2]*const ParasiticNetwork, steps: []const f64, out: []ParasiticNetwork, diag: *Diagnostic) Error!void {
    assert(ends.len == steps.len and out.len == ends.len + 1);
    for (steps) |h| assert(h > 0.0 and std.math.isFinite(h));
    const all = try gpa.alloc(*const ParasiticNetwork, 1 + 2 * ends.len);
    defer gpa.free(all);
    all[0] = nominal;
    for (ends, 0..) |pair, k| {
        all[1 + 2 * k] = pair[0];
        all[2 + 2 * k] = pair[1];
    }
    const aligned = try gpa.alloc(ParasiticNetwork, all.len);
    defer gpa.free(aligned);
    @memset(aligned, .empty);
    defer for (aligned) |*n| n.deinit(gpa);
    try alignInto(gpa, all, aligned, diag);
    for (out, 0..) |*n, k| {
        n.clear();
        inline for (@typeInfo(ParasiticNetwork).@"struct".field_names) |f| try @field(n, f).appendSlice(gpa, @field(aligned[0], f).items);
        if (k == 0) continue;
        const plus = aligned[2 * k - 1].value.items;
        const minus = aligned[2 * k].value.items;
        for (n.value.items, plus, minus) |*v, a, b| v.* = (a - b) / (2.0 * steps[k - 1]);
    }
    assert(out[0].elementCount() == aligned[0].elementCount());
}

// ---- private ----

/// `network`'s elements by slot, ascending, those sharing one combined in
/// row order (the sort is stable).
fn slots(arena: Allocator, network: *const ParasiticNetwork) Allocator.Error![]const Slot {
    const raw = try arena.alloc(Slot, network.elementCount());
    for (raw, network.from.items, network.to.items, network.kind.items, network.value.items) |*s, from, to, kind, value| {
        const far: u128 = if (to == .ground) 0 else @as(u128, @backingInt(to)) + 1;
        s.* = .{ .key = @as(u128, @backingInt(from)) << 72 | far << 8 | @backingInt(kind), .value = value };
    }
    std.mem.sort(Slot, raw, {}, keyLess);
    var n: usize = 0;
    for (raw) |s| {
        if (n > 0 and raw[n - 1].key == s.key) {
            const a = raw[n - 1].value;
            raw[n - 1].value = switch (@as(Kind, @fromBackingInt(@intCast(@as(u8, @truncate(s.key)))))) {
                .resistance, .inductance, .substrate_resistance => a * s.value / (a + s.value),
                .ground_cap, .coupling_cap, .mutual_inductance, .junction_cap => a + s.value,
            };
        } else {
            raw[n] = s;
            n += 1;
        }
    }
    return raw[0..n];
}

fn keyLess(_: void, a: Slot, b: Slot) bool {
    return a.key < b.key;
}
