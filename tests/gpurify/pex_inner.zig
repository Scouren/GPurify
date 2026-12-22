//! Nodes inside devices on the network and cards `pex` writes (report
//! P13, catalog PEX-011): a `pex_device "<model>" gate_sheet <Ω>` line
//! gives each of the model's gates a node inside the device behind the
//! distributed gate's resistance, a `trench_contact <Ω·µm>` its source and
//! drain one each behind the contact's, and the card's terminals sit on
//! them. Stacked devices (a CFET) are refused by name.
//!
//! The drawing is lvs_circuit.zig's: an `nmos` per column, its channel `x`
//! 500..650 by `y` 0..W (L 150 nm), poly up to `y` W + 500 with the gate's
//! contact at `y` W + 250..W + 400, above the channel's top end.

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const gpurify = @import("gpurify");
const extract = @import("extract");
const NodeId = extract.network.NodeId;
const Terminal = extract.network.Terminal;
const harness = @import("harness.zig");
const Fixture = harness.Fixture;
const Symmetry = harness.Symmetry;
const circuit = @import("lvs_circuit.zig");
const Dev = circuit.Dev;
const Circuit = circuit.Circuit;
const pex_rows = @import("pex_lde.zig").pex_rows;
const gpa = testing.allocator;
const Subckt = gpurify.@"export".subckt.Subckt;

/// Where the first device's gate is contacted besides the drawer's
/// contact above its top end.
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

/// A terminal's resistance onto its node inside, and whether the card's
/// terminal sits on that node.
const Inner = struct { ohm: f64, on_card: bool };

// ---- private ----

/// `c` drawn under `s`, its first device fed as `feed`, run with
/// `line` and `extra` in the deck (an `extraction` line replaces the
/// fixture's).
fn runOf(arena: Allocator, c: *const Circuit, s: Symmetry, feed: Feed, line: []const u8, extra: []const u8) !gpurify.Run {
    var layout = try circuit.draw(arena, c);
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
    const base = try std.mem.concat(arena, u8, &.{ circuit.full_deck, pex_rows, line });
    const deck = if (std.mem.startsWith(u8, extra, "extraction "))
        try std.mem.replaceOwned(u8, arena, base, "extraction rc coupling_halo 10\n", extra)
    else
        try std.mem.concat(arena, u8, &.{ base, extra });
    var f: Fixture = .init("pex/inner", &.{"PEX-011"}, deck, .{ .pex = true });
    f.layout = try layout.transformed(arena, s, 0, 0);
    return harness.run(arena, &f);
}

/// Device `d`'s terminal `t` in `r`: the one resistance onto its node
/// inside and whether its card sits there; null with no node inside.
fn innerOf(arena: Allocator, r: *gpurify.Run, d: u32, t: Terminal) !?Inner {
    const network = &r.outputs.parasitics.?;
    const inner = network.innerNode(d, t) orelse return null;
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
    const on_card = std.mem.findScalar(NodeId, out.terminalsOf(d).nodes, inner) != null;
    return .{ .ohm = ohm, .on_card = on_card };
}

/// An `nmos` and, two columns on, a `pmos` crossed by two fins and sized by
/// them, run with `lines` in the deck.
fn finnedRun(arena: Allocator, lines: []const u8) !gpurify.Run {
    const c = try Circuit.init(arena, 6, &.{ Dev.mos(.n, 0, 1, 2), Dev.mos(.p, 3, 4, 5) });
    var layout = try circuit.draw(arena, &c);
    const x = circuit.column(1);
    for ([_]i64{ 200, 600 }) |y| try layout.rect(arena, "fin", x, y, x + 1150, y + 20);
    const pmos = "device mos gate_p model \"pmos\" terminals [poly, diff_active, diff_active]";
    const deck = try std.mem.replaceOwned(u8, arena, circuit.full_deck, pmos, "layer fin = gds(40, 0)\n" ++ pmos ++ " fins fin");
    var f: Fixture = .init("pex/finned", &.{"PEX-011"}, try std.mem.concat(arena, u8, &.{ deck, pex_rows, lines }), .{ .pex = true });
    f.layout = layout;
    const r = try harness.run(arena, &f);
    try testing.expect(r.summary.pex == .ran);
    try testing.expectEqual(2, r.extracted.devices.len());
    return r;
}

/// The one-`nmos` circuit, gate net 0, source 1, drain 2.
fn one(arena: Allocator) !Circuit {
    return Circuit.init(arena, 3, &.{Dev.mos(.n, 0, 1, 2)});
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
    const c = try one(arena);
    const want = [_]struct { Feed, f64 }{
        .{ .top, sheet * 1000.0 / (3.0 * 150.0) },
        .{ .both, sheet * 1000.0 / (12.0 * 150.0) },
        .{ .middle, sheet * (500.0 / 450.0 + 500.0 / 1800.0) / 4.0 },
    };
    for (Symmetry.all) |s| for (want) |w| {
        var r = try runOf(arena, &c, s, w[0], "pex_device \"nmos\" gate_sheet 10ohm\n", "");
        const gate = try innerOf(arena, &r, 0, .gate) orelse {
            std.debug.print("no node inside the gate, fed {t}, under {any}\n", .{ w[0], s });
            return error.TestExpectedEqual;
        };
        try testing.expectApproxEqRel(w[1], gate.ohm, 1e-12);
        try testing.expect(gate.on_card);
    };
}

test "pex: a pex_device line on a gate that is no box is refused by name" {
    // Oracle: spec example (catalog LVS-060's box rule): a gate stepped 50
    // wider over its lower half has no width by its box, and its fringe
    // capacitance, per width, is then unknown; the same line on the straight
    // gate runs.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const c = try one(arena);
    for ([2]bool{ false, true }) |stepped| {
        var layout = try circuit.draw(arena, &c);
        if (stepped) try layout.rect(arena, "poly", 650, 0, 700, 500);
        const deck = try std.mem.concat(arena, u8, &.{ circuit.full_deck, pex_rows, "pex_device \"nmos\" gate_contact_cap 0.3aF/um gate_diffusion_cap 0.3aF/um\n" });
        var f: Fixture = .init("pex/inner", &.{"PEX-011"}, deck, .{ .pex = true });
        f.layout = layout;
        const r = try harness.run(arena, &f);
        if (!stepped) {
            try testing.expect(r.outputs.parasitics != null);
            continue;
        }
        try testing.expect(r.outputs.parasitics == null);
        const why = r.summary.pex.refused;
        for ([_][]const u8{ "pex_device: MOS device 0 (nmos)", "not a rectangle", "`measure edges`" }) |part| try testing.expect(std.mem.find(u8, why, part) != null);
    }
}

test "pex: fingers in parallel give the distributed gate's Rsh·W/(3·L·n²)" {
    // Oracle: the multi-finger closed form, `Rsh·W/(3·L·n²)` for a total
    // width W in n fingers each contacted at one end: two fingers of 500
    // nm, 10 · 1000/(3 · 150 · 4) = 5.556 Ω. Each finger is its own card
    // with its own node inside, `Rsh·(W/n)/(3·L)` = 11.11 Ω; at low
    // frequency fingers in parallel combine weighted by their share of
    // the gate squared (gate_ngspice.zig), so the cards' sum of
    // `R·(1/n)²` is the closed form.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const finger = Dev.mos(.n, 0, 1, 2).sized(500, 150);
    const two = try Circuit.init(arena, 3, &.{ finger, finger });
    var r = try runOf(arena, &two, Symmetry.identity, .top, "pex_device \"nmos\" gate_sheet 10ohm\n", "");
    var combined: f64 = 0.0;
    for (0..2) |d| {
        const gate = try innerOf(arena, &r, @intCast(d), .gate) orelse return error.TestExpectedEqual;
        try testing.expectApproxEqRel(sheet * 500.0 / (3.0 * 150.0), gate.ohm, 1e-12);
        try testing.expect(gate.on_card);
        combined += gate.ohm / 4.0;
    }
    try testing.expectApproxEqRel(sheet * 1000.0 / (3.0 * 150.0 * 4.0), combined, 1e-12);
}

test "pex: a trench_contact line puts the contact's resistance between each diffusion and the card's source and drain" {
    // Oracle: the definition, `trench_contact / W`: 50 Ω·µm over a 1 µm
    // gate is 50 Ω on the source and on the drain, under every symmetry;
    // the gate keeps its terminal on its region with no `gate_sheet`.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const c = try one(arena);
    for (Symmetry.all) |s| {
        var r = try runOf(arena, &c, s, .top, "pex_device \"nmos\" trench_contact 50ohm·um\n", "");
        for ([_]Terminal{ .source, .drain }) |t| {
            const side = try innerOf(arena, &r, 0, t) orelse return error.TestExpectedEqual;
            try testing.expectApproxEqRel(50.0, side.ohm, 1e-12);
            try testing.expect(side.on_card);
        }
        try testing.expectEqual(null, try innerOf(arena, &r, 0, .gate));
    }
}

test "pex: a reduction keeps the nodes inside, and a c extraction makes none" {
    // Oracle: definition. A node inside is a device terminal's, which a
    // reduction keeps (`subckt_build.anchorsInto`); a lumped extraction
    // keeps no resistance, so no device has a node inside.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const c = try one(arena);
    const line = "pex_device \"nmos\" gate_sheet 10ohm trench_contact 50ohm·um\n";
    var reduced = try runOf(arena, &c, Symmetry.identity, .top, line, "pex_reduce r_only\n");
    const gate = try innerOf(arena, &reduced, 0, .gate) orelse return error.TestExpectedEqual;
    try testing.expectApproxEqRel(sheet * 1000.0 / 450.0, gate.ohm, 1e-12);
    try testing.expect(gate.on_card);
    const drain = try innerOf(arena, &reduced, 0, .drain) orelse return error.TestExpectedEqual;
    try testing.expectApproxEqRel(50.0, drain.ohm, 1e-12);
    const lumped = try runOf(arena, &c, Symmetry.identity, .top, line, "extraction c coupling_halo 10\n");
    try testing.expectEqual(0, lumped.outputs.parasitics.?.inner_node.items.len);
}

test "pex: a transistor sized by its fins gets no gate parasitics and refuses nothing" {
    // Oracle: metamorphic. Two transistors apart, a planar `nmos` and a
    // `pmos` with two fins (so no width to take its line's values by): the
    // network with a line on each is the network with the `nmos` line
    // alone, element for element. The `nmos` line itself adds, by hand,
    // (0.3 + 0.2) aF/um over its 1 um on each of its two sides, which an
    // `rc` extraction grounds at both ends.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const planar = "pex_device \"nmos\" gate_contact_cap 0.3aF/um gate_diffusion_cap 0.2aF/um\n";
    const none = try finnedRun(arena, "");
    const one_line = try finnedRun(arena, planar);
    const both = try finnedRun(arena, planar ++ "pex_device \"pmos\" gate_contact_cap 0.3aF/um gate_diffusion_cap 0.2aF/um gate_sheet 10ohm trench_contact 50ohm·um\n");
    const a = &one_line.outputs.parasitics.?;
    const b = &both.outputs.parasitics.?;
    try testing.expectEqualSlices(NodeId, a.from.items, b.from.items);
    try testing.expectEqualSlices(NodeId, a.to.items, b.to.items);
    try testing.expectEqualSlices(f64, a.value.items, b.value.items);
    try testing.expectEqual(0, b.inner_node.items.len);
    var added: f64 = 0.0;
    for (a.value.items) |v| added += v;
    for (none.outputs.parasitics.?.value.items) |v| added -= v;
    try testing.expectApproxEqAbs(2.0 * 2.0 * 0.0005, added, 1e-9);
}

test "pex: a transistor left out for its fins is said to be, at every corner" {
    // Oracle: definition. The network with the finned `pmos` left out names
    // the model, how many and why, once, on the nominal network and on the
    // corner's; a line on the planar `nmos` alone leaves nothing out.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const corner = "corner hot met1 sheet 0.12ohm\n";
    const planar = try finnedRun(arena, "pex_device \"nmos\" gate_sheet 10ohm\n" ++ corner);
    try testing.expectEqual(0, planar.outputs.pex_notes.len);
    const finned = try finnedRun(arena, "pex_device \"pmos\" gate_sheet 10ohm\n" ++ corner);
    try testing.expectEqual(1, finned.outputs.pex_notes.len);
    const note = finned.outputs.pex_notes[0];
    try testing.expect(std.mem.startsWith(u8, note, "pex_device pmos: 1 MOS device sized by its fins"));
    const hot = finned.outputs.corners.items[0].notes;
    try testing.expectEqualStrings(note, hot[hot.len - 1]);
    try testing.expectEqual(hot.len - 1, planar.outputs.corners.items[0].notes.len);
}

test "pex: stacked transistors (a CFET) are refused by name" {
    // Oracle: definition (pex_inner.zig): an `nmos` and a `pmos` drawn on
    // one channel, both implants over it, overlap in plan; with a
    // `pex_device` line on either model the stage is refused naming the
    // pair as a CFET. Without the line PEX runs.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const c = try one(arena);
    var layout = try circuit.draw(arena, &c);
    try layout.rect(arena, "psdm", -200, -300, 1350, 1200);
    for ([_]bool{ true, false }) |modelled| {
        const line: []const u8 = if (modelled) "pex_device \"nmos\" gate_sheet 10ohm\n" else "";
        var f: Fixture = .init("pex/cfet", &.{"PEX-011"}, try std.mem.concat(arena, u8, &.{ circuit.full_deck, pex_rows, line }), .{ .pex = true });
        f.layout = layout;
        const r = try harness.run(arena, &f);
        try testing.expectEqual(2, r.extracted.devices.len());
        if (!modelled) {
            try testing.expect(r.summary.pex == .ran);
            continue;
        }
        try testing.expect(r.summary.pex == .refused);
        try testing.expect(std.mem.find(u8, r.summary.pex.refused, "CFET") != null);
    }
}
