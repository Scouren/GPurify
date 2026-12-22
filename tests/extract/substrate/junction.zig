//! The substrate network's ports from the layout (catalog PEX-013, report
//! P30): junction capacitance against Sze's depletion closed forms, wells
//! as held volumes, contact films and the network `addInto` writes.
//!
//! Contents: `Shape`, `storeOf`; helpers `netOf`, `add`; then the tests.

const std = @import("std");
const testing = std.testing;
const geom = @import("geom");
const extract = @import("extract");
const substrate = extract.substrate;
const network = extract.network;
const gpa = testing.allocator;

/// A rectangle on `layer` and `net`, dbu.
pub const Shape = struct { layer: u16, net: u32, rect: [4]i32 };

/// The silicon permittivity, F/cm (11.7 ε₀), and the electron charge, C.
const eps_si = 11.7 * 8.8541878128e-14;

const q_e = 1.602176634e-19;

/// The two layers of root.zig's series test, over a grounded backside.
const series: substrate.Profile = .{ .layers = &.{ .{ 2.0, 100.0 }, .{ 5.0, 1000.0 } }, .backside = .grounded };

/// `shapes` into `store` (layers 0 to 3) and their nets into `nets`.
pub fn storeOf(shapes: []const Shape, store: *geom.GeometryStore, nets: *std.ArrayList(u32)) !void {
    var b: geom.GeometryStoreBuilder = .empty;
    defer b.deinit(gpa);
    for (shapes) |s| {
        const r = s.rect;
        _ = try b.push(gpa, @fromBackingInt(s.layer), &.{ r[0], r[2], r[2], r[0] }, &.{ r[1], r[1], r[3], r[3] });
    }
    var perm: std.ArrayList(u32) = .empty;
    defer perm.deinit(gpa);
    try b.finish(gpa, 4, store, &perm);
    for (perm.items) |old| try nets.append(gpa, shapes[old].net);
}

// ---- private ----

/// A network of one node per net in `nets` (ascending), on layer 0.
fn netOf(nets: []const u32, out: *network.ParasiticNetwork) !void {
    for (nets) |net| {
        try out.node_net.append(gpa, net);
        try out.node_layer.append(gpa, @fromBackingInt(0));
    }
}

/// Runs `addInto` on `shapes` under `die` (dbu, 1000 a µm) into `n`.
fn add(shapes: []const Shape, die: [4]i32, model: substrate.Model, n: *network.ParasiticNetwork) !void {
    var store: geom.GeometryStore = .empty;
    defer store.deinit(gpa);
    var nets: std.ArrayList(u32) = .empty;
    defer nets.deinit(gpa);
    try storeOf(shapes, &store, &nets);
    var refusal: substrate.Refusal = .{};
    try substrate.addInto(gpa, 8, n, &store, nets.items, model, .{ .xlo = die[0], .ylo = die[1], .xhi = die[2], .yhi = die[3] }, .{ .dbu_per_um = 1000 }, &refusal);
}

test "junction capacitance follows the abrupt and graded depletion laws" {
    // Oracle: closed forms (Sze, Physics of Semiconductor Devices, §2.3),
    // from the doping, not the SPICE law the code evaluates: a one-sided
    // abrupt junction on 1e17 cm⁻³ depletes `W = √(2ε(φ + V) / qN)`, a
    // linearly graded one of gradient 1e21 cm⁻⁴ `W = ∛(12ε(φ + V) / qa)`,
    // and either holds `C = εA / W`; the deck states the zero-bias values
    // and the grading, the code must give the biased ones. 1 F/cm² is 1e7
    // fF/µm².
    const phi = 0.8;
    for ([_]f64{ 0.0, 0.5, 2.0, 5.0 }) |bias| {
        const abrupt = struct {
            fn w(v: f64) f64 {
                return @sqrt(2.0 * eps_si * (phi + v) / (q_e * 1e17));
            }
        };
        const graded = struct {
            fn w(v: f64) f64 {
                return std.math.cbrt(12.0 * eps_si * (phi + v) / (q_e * 1e21));
            }
        };
        const a: substrate.Junction = .{ .layer = @fromBackingInt(1), .depth = 1.0, .area = eps_si / abrupt.w(0.0) * 1e7, .sidewall = 0.0, .grading = 0.5, .potential = phi, .bias = bias };
        try testing.expectApproxEqRel(250.0 * eps_si / abrupt.w(bias) * 1e7, substrate.junctionCapacitance(a, 250.0, 0.0), 1e-12);
        const g: substrate.Junction = .{ .layer = @fromBackingInt(1), .depth = 1.0, .area = 0.0, .sidewall = eps_si / graded.w(0.0) * 1e7, .grading = 1.0 / 3.0, .potential = phi, .bias = bias };
        try testing.expectApproxEqRel(40.0 * eps_si / graded.w(bias) * 1e7, substrate.junctionCapacitance(g, 0.0, 40.0), 1e-12);
    }
}

test "a well is its junction capacitance to a held volume" {
    // Oracle: closed forms: a 10 × 20 µm well 2 µm deep filling the die
    // over the series layers leaves `5 µm · 1000 Ω·µm / 200 µm² = 25 Ω` from
    // its silicon side to the backside (Ohm's law), and its capacitance is
    // `(200 · 0.5 + 60 · 0.2) fF / (1 + 1.6 / 0.8)^½ = 112 / √3 fF` (its
    // perimeter, the die's edge included, 60 µm). The new node is the
    // well's net's, after its existing one, and renumbers the net above.
    var n: network.ParasiticNetwork = .empty;
    defer n.deinit(gpa);
    try netOf(&.{ 0, 1, 2 }, &n);
    try n.push(gpa, .at(2), .ground, .ground_cap, 1.0);
    const well: substrate.Junction = .{ .layer = @fromBackingInt(1), .depth = 2.0, .area = 0.5, .sidewall = 0.2, .grading = 0.5, .potential = 0.8, .bias = 1.6 };
    try add(&.{.{ .layer = 1, .net = 1, .rect = .{ 0, 0, 10_000, 20_000 } }}, .{ 0, 0, 10_000, 20_000 }, .{ .profile = series, .ports = &.{@fromBackingInt(0)}, .junctions = &.{well} }, &n);
    try testing.expectEqualSlices(u32, &.{ 0, 1, 1, 2 }, n.node_net.items);
    try testing.expectEqual(3, n.elementCount());
    // Canonical order: by near node.
    try testing.expectEqual(network.Kind.junction_cap, n.kind.items[0]);
    try testing.expectEqual(network.NodeId.at(1), n.from.items[0]);
    try testing.expectEqual(network.NodeId.at(2), n.to.items[0]);
    try testing.expectApproxEqRel(112.0 / @sqrt(3.0), n.value.items[0], 1e-12);
    try testing.expectEqual(network.Kind.substrate_resistance, n.kind.items[1]);
    try testing.expectEqual(network.NodeId.at(2), n.from.items[1]);
    try testing.expectEqual(network.NodeId.ground, n.to.items[1]);
    try testing.expectApproxEqRel(25.0, n.value.items[1], 1e-9);
    try testing.expectEqual(network.Kind.ground_cap, n.kind.items[2]);
    try testing.expectEqual(network.NodeId.at(3), n.from.items[2]);
}

test "abutting wells on one net are one junction" {
    // Oracle: closed form: two abutting 5 × 10 µm halves on one net are one
    // 10 × 10 µm well, area 100 µm², perimeter 40 µm (the shared edge is
    // not sidewall); on two nets each is its own, 50 µm² and 30 µm.
    const well: substrate.Junction = .{ .layer = @fromBackingInt(1), .depth = 1.0, .area = 1.0, .sidewall = 1000.0, .grading = 0.5, .potential = 1.0, .bias = 0.0 };
    const model: substrate.Model = .{ .profile = series, .ports = &.{@fromBackingInt(0)}, .junctions = &.{well} };
    const die = [4]i32{ -5_000, -5_000, 15_000, 15_000 };
    {
        var n: network.ParasiticNetwork = .empty;
        defer n.deinit(gpa);
        try netOf(&.{1}, &n);
        try add(&.{ .{ .layer = 1, .net = 1, .rect = .{ 0, 0, 5_000, 10_000 } }, .{ .layer = 1, .net = 1, .rect = .{ 5_000, 0, 10_000, 10_000 } } }, die, model, &n);
        var caps: std.ArrayList(f64) = .empty;
        defer caps.deinit(gpa);
        for (n.kind.items, n.value.items) |k, v| if (k == .junction_cap) try caps.append(gpa, v);
        // Within the rounding of summing the cells' areas and edges.
        try testing.expectEqual(1, caps.items.len);
        try testing.expectApproxEqRel(100.0 + 40.0 * 1000.0, caps.items[0], 1e-12);
    }
    {
        var n: network.ParasiticNetwork = .empty;
        defer n.deinit(gpa);
        try netOf(&.{ 1, 2 }, &n);
        try add(&.{ .{ .layer = 1, .net = 1, .rect = .{ 0, 0, 5_000, 10_000 } }, .{ .layer = 1, .net = 2, .rect = .{ 5_000, 0, 10_000, 10_000 } } }, die, model, &n);
        var caps: std.ArrayList(f64) = .empty;
        defer caps.deinit(gpa);
        for (n.kind.items, n.value.items) |k, v| if (k == .junction_cap) try caps.append(gpa, v);
        try testing.expectEqual(2, caps.items.len);
        for (caps.items) |cap| try testing.expectApproxEqRel(50.0 + 30.0 * 1000.0, cap, 1e-12);
    }
}

test "a tap behind a contact resistivity adds it over its area" {
    // Oracle: closed form (Ohm's law in series): root.zig's 52 Ω tap behind
    // 300 Ω·µm² over its 100 µm² is 55 Ω.
    var n: network.ParasiticNetwork = .empty;
    defer n.deinit(gpa);
    try netOf(&.{0}, &n);
    try add(&.{.{ .layer = 0, .net = 0, .rect = .{ 0, 0, 10_000, 10_000 } }}, .{ 0, 0, 10_000, 10_000 }, .{ .profile = series, .ports = &.{@fromBackingInt(0)}, .contacts = &.{.{ .layer = @fromBackingInt(0), .resistivity = 300.0 }} }, &n);
    try testing.expectEqual(1, n.elementCount());
    try testing.expectApproxEqRel(55.0, n.value.items[0], 1e-9);
}

test "a model's empty junction, region and contact layers change nothing" {
    // Oracle: reduction to the layered engine, bit for bit: a junction,
    // a doping region and a trench on layers with no shapes, and a contact
    // resistivity on a layer that is no port's, leave the 52 Ω tap's
    // network as it is without them (the same grid, the same solve).
    var plain: network.ParasiticNetwork = .empty;
    defer plain.deinit(gpa);
    var full: network.ParasiticNetwork = .empty;
    defer full.deinit(gpa);
    const tap = [_]Shape{ .{ .layer = 0, .net = 0, .rect = .{ 1_000, 2_000, 4_000, 3_000 } }, .{ .layer = 0, .net = 1, .rect = .{ 6_000, 6_000, 7_000, 9_000 } } };
    const die = [4]i32{ 0, 0, 10_000, 10_000 };
    for ([_]*network.ParasiticNetwork{ &plain, &full }) |n| try netOf(&.{ 0, 1 }, n);
    try add(&tap, die, .{ .profile = series, .ports = &.{@fromBackingInt(0)} }, &plain);
    const well: substrate.Junction = .{ .layer = @fromBackingInt(1), .depth = 1.0, .area = 1.0, .sidewall = 1.0, .grading = 0.5, .potential = 1.0, .bias = 0.0 };
    try add(&tap, die, .{ .profile = series, .ports = &.{@fromBackingInt(0)}, .junctions = &.{well}, .regions = &.{ .{ .layer = @fromBackingInt(2), .depth = 1.0, .resistivity = 5.0 }, .{ .layer = @fromBackingInt(3), .depth = 1.0, .resistivity = std.math.inf(f64) } }, .contacts = &.{.{ .layer = @fromBackingInt(3), .resistivity = 1.0 }} }, &full);
    try testing.expectEqual(3, plain.elementCount());
    try testing.expectEqualSlices(network.NodeId, plain.from.items, full.from.items);
    try testing.expectEqualSlices(network.NodeId, plain.to.items, full.to.items);
    try testing.expectEqualSlices(f64, plain.value.items, full.value.items);
}
