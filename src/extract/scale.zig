//! What-if RC scaling (P38): a parasitic network's values multiplied by a
//! factor per kind of element, on every net or on some nets, as StarRC's
//! what-if analysis scales R and C to see what a change would do. In: a
//! network, the factors, and a flag per net or none. Out: the same
//! network, its values scaled in place; nodes and elements unchanged. New.
//!
//! Resistance and substrate resistance take the resistance factor, every
//! capacitance the capacitance factor, a coupling the coupling factor on
//! top of it, and inductance and mutual inductance the inductance factor.
//! With nets flagged, an element is scaled when its near node's net is
//! flagged, or, for an element between two nets, when either is.
//!
//! Contents:
//! - `pub const Factors = struct { resistance, capacitance, coupling, inductance }`
//! - `pub fn scale(n: *ParasiticNetwork, f: Factors, nets: ?[]const bool) void`

const std = @import("std");
const assert = std.debug.assert;
const network = @import("network.zig");
const ParasiticNetwork = network.ParasiticNetwork;

/// One factor per kind of value; 1 changes nothing.
pub const Factors = struct {
    resistance: f64 = 1,
    capacitance: f64 = 1,
    coupling: f64 = 1,
    inductance: f64 = 1,
};

/// `n`'s values scaled by `f` (module doc); `nets`, when set, flags the
/// nets scaled, one flag per net past every net `n` holds.
pub fn scale(n: *ParasiticNetwork, f: Factors, nets: ?[]const bool) void {
    inline for (@typeInfo(Factors).@"struct".field_names) |name| assert(@field(f, name) > 0 and std.math.isFinite(@field(f, name)));
    const node_net = n.node_net.items;
    for (n.from.items, n.to.items, n.kind.items, n.value.items) |from, to, kind, *value| {
        if (nets) |flags| {
            const near = flags[node_net[@backingInt(from)]];
            const far = to != .ground and flags[node_net[@backingInt(to)]];
            if (!near and !far) continue;
        }
        value.* *= switch (kind) {
            .resistance, .substrate_resistance => f.resistance,
            .ground_cap, .junction_cap => f.capacitance,
            .coupling_cap => f.capacitance * f.coupling,
            .inductance, .mutual_inductance => f.inductance,
        };
    }
}

// ---- tests ----

const testing = std.testing;

test "scale multiplies each kind by its factor, on the flagged nets only" {
    // Oracle: a hand count. Net 0: R 10, C 2, a coupling 4 to net 1; net 1:
    // R 6. Resistance ×2, capacitance ×3, coupling ×0.5 on net 0 only:
    // R 20, C 6, coupling 4·3·0.5 = 6 (net 0 is one of its nets), net 1's
    // R 6 unchanged. Planted fault: scaling a coupling by the coupling
    // factor alone gives 2 (red).
    const gpa = testing.allocator;
    var n: ParasiticNetwork = .empty;
    defer n.deinit(gpa);
    try n.node_net.appendSlice(gpa, &.{ 0, 0, 1, 1 });
    try n.node_layer.appendNTimes(gpa, @fromBackingInt(0), 4);
    try n.push(gpa, .at(0), .at(1), .resistance, 10);
    try n.push(gpa, .at(0), .ground, .ground_cap, 2);
    try n.push(gpa, .at(1), .at(2), .coupling_cap, 4);
    try n.push(gpa, .at(2), .at(3), .resistance, 6);
    scale(&n, .{ .resistance = 2, .capacitance = 3, .coupling = 0.5 }, &.{ true, false });
    try testing.expectEqualSlices(f64, &.{ 20, 6, 6, 6 }, n.value.items);
    scale(&n, .{ .inductance = 7 }, null);
    try testing.expectEqualSlices(f64, &.{ 20, 6, 6, 6 }, n.value.items);
}
