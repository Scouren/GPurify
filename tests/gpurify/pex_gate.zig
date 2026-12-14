//! Gate resistance by contact position on the network and cards `pex`
//! writes (report P13, catalog PEX-011): a `pex_device "<model>"
//! gate_sheet <Ω>` line gives each of the model's gates a node inside the
//! device, joined to its poly region by the distributed gate's resistance,
//! and the card's gate sits on that node.
//!
//! The drawing is lvs_circuit.zig's: one `nmos`, its channel `x` 500..650
//! by `y` 0..1000 (W 1000 nm, L 150 nm), poly up to `y` 1500 with the
//! gate's contact at `y` 1250..1400, above the channel's top end.

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const gpurify = @import("gpurify");
const extract = @import("extract");
const ParasiticNetwork = extract.network.ParasiticNetwork;
const harness = @import("harness.zig");
const Fixture = harness.Fixture;
const Symmetry = harness.Symmetry;
const circuit = @import("lvs_circuit.zig");
const Dev = circuit.Dev;
const Circuit = circuit.Circuit;
const pex_rows = @import("pex_lde.zig").pex_rows;
const gpa = testing.allocator;
const Subckt = gpurify.@"export".subckt.Subckt;

/// Where the gate is contacted besides the drawer's contact above the top end.
const Feed = enum {
    /// The drawer's contact only.
    top,
    /// A second contact below the bottom end, on poly carried down to
    /// `y` -700 and routed in met1 to the gate's track.
    both,
    /// A second contact over the channel's middle, `x` 525..625 by `y`
    /// 450..550 (clear of the diffusion beside the gate), its met1
    /// running up to the gate's stub.
    middle,
};

/// The deck's gate sheet resistance, Ω per square.
const sheet = 10.0;

/// The gate's resistance and whether the card's gate is on its node.
const Gate = struct { ohm: f64, on_card: bool };

// ---- private ----

/// The one gate's resistance under `s`, fed as `feed`, with `extra` in the
/// deck; null when the network puts no node inside the gate.
fn gateOf(arena: Allocator, s: Symmetry, feed: Feed, extra: []const u8) !?Gate {
    const one = try Circuit.init(arena, 3, &.{Dev.mos(.n, 0, 1, 2)});
    var layout = try circuit.draw(arena, &one);
    switch (feed) {
        .top => {},
        .both => {
            try layout.rect(arena, "poly", 500, -700, 650, -200);
            try layout.rect(arena, "cont", 500, -650, 650, -500);
            try layout.rect(arena, "met1", -800, -650, 650, -500);
            try layout.rect(arena, "met1", -800, -650, -500, circuit.track(0) + 200);
            try layout.rect(arena, "via1", -800, circuit.track(0), -500, circuit.track(0) + 200);
        },
        .middle => {
            try layout.rect(arena, "cont", 525, 450, 625, 550);
            try layout.rect(arena, "met1", 500, 450, 650, 1250);
        },
    }
    const base = try std.mem.concat(arena, u8, &.{ circuit.full_deck, pex_rows, "pex_device \"nmos\" gate_sheet 10ohm\n" });
    // An `extraction` line replaces the fixture's; any other is added.
    const deck = if (std.mem.startsWith(u8, extra, "extraction "))
        try std.mem.replaceOwned(u8, arena, base, "extraction rc coupling_halo 10\n", extra)
    else
        try std.mem.concat(arena, u8, &.{ base, extra });
    var f: Fixture = .init("pex/gate", &.{"PEX-011"}, deck, .{ .pex = true });
    f.layout = try layout.transformed(arena, s, 0, 0);
    var r = try harness.run(arena, &f);
    const network = &r.outputs.parasitics.?;
    const inner = network.innerNode(0, .gate) orelse return null;
    var ohm: f64 = 0.0;
    var found: usize = 0;
    for (network.from.items, network.to.items, network.kind.items, network.value.items) |from, to, kind, v| {
        if (kind != .resistance or (from != inner and to != inner)) continue;
        ohm = v;
        found += 1;
    }
    try testing.expectEqual(1, found);
    var out: Subckt = .{};
    var why: []const u8 = "";
    try gpurify.subckt_build.buildInto(arena, &r.loaded, &r.extracted, &r.outputs, "fixture.gds", network, &out, &why);
    const on_card = std.mem.findScalar(extract.network.NodeId, out.terminalsOf(0).nodes, inner) != null;
    return .{ .ohm = ohm, .on_card = on_card };
}

// ---- tests ----

test "pex: a gate_sheet line puts the distributed gate's resistance between the poly and the card's gate, under every symmetry" {
    // Oracle: the closed forms of the distributed gate (Razavi, Yan and
    // Lee, IEEE TCAS-I 41(11), 1994): fed at one end `Rsh·W/(3·L)` = 10 ·
    // 1000/450 = 22.22 Ω; at both ends `Rsh·W/(12·L)` = 5.556 Ω; at the
    // middle and the top end, an end stretch of 500 nm and an inner one
    // of 500 nm, each charging half the gate, `(500/450 + 500/1800)/4 ·
    // 10` = 3.472 Ω (the weighting ngspice confirms, gate_ngspice.zig).
    // A turn or a mirror of the layout changes none (metamorphic).
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const want = [_]struct { Feed, f64 }{
        .{ .top, sheet * 1000.0 / (3.0 * 150.0) },
        .{ .both, sheet * 1000.0 / (12.0 * 150.0) },
        .{ .middle, sheet * (500.0 / 450.0 + 500.0 / 1800.0) / 4.0 },
    };
    for (Symmetry.all) |s| for (want) |w| {
        const gate = try gateOf(arena, s, w[0], "") orelse {
            std.debug.print("no node inside the gate, fed {t}, under {any}\n", .{ w[0], s });
            return error.TestExpectedEqual;
        };
        try testing.expectApproxEqRel(w[1], gate.ohm, 1e-12);
        try testing.expect(gate.on_card);
    };
}

test "pex: a reduction keeps the gate's inner node, and a c extraction makes none" {
    // Oracle: definition. The inner node is a device terminal's, which a
    // reduction keeps (`subckt_build.anchorsInto`); a lumped extraction
    // keeps no resistance, so no device has a node inside.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const reduced = try gateOf(arena, Symmetry.identity, .top, "pex_reduce r_only\n") orelse return error.TestExpectedEqual;
    try testing.expectApproxEqRel(sheet * 1000.0 / 450.0, reduced.ohm, 1e-12);
    try testing.expect(reduced.on_card);
    try testing.expectEqual(null, try gateOf(arena, Symmetry.identity, .top, "extraction c coupling_halo 10\n"));
}
