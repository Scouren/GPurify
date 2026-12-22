//! A bond's pillars (catalog PEX-015): two dies of three 2 µm bumps, die
//! B's drawn half a micrometre to the side, read through the real readers
//! and joined by `gpurify.system.checkSystem`. Each die is one layer of
//! closed-form nets, so a resistance from one die's nodes to the other's
//! is a pillar's, and a run without `reach_nm` gives the couplings that
//! are not.

const std = @import("std");
const Allocator = std.mem.Allocator;
const testing = std.testing;
const geom = @import("geom");
const ingest = @import("ingest");
const gpurify = @import("gpurify");
const harness = @import("harness.zig");
const Layout = harness.Layout;

/// Each die's deck, its extraction type left to the case.
const deck_head =
    \\grid 1nm
    \\layer bump = gds(3, 0)
    \\layer bump_label = gds(3, 5)
    \\connect conductors [bump]
    \\connect label bump_label names bump
    \\pex bump thickness 2000nm height 1600nm sheet 0.01ohm dielectric 3.9 area_cap 5aF/um2 fringe_cap 0aF/um
    \\lvs tolerance default relative 2%
    \\
;

/// The bumps' lower left corners, nm: pitches of 10 and 40 µm.
const corners = [3][2]i64{ .{ 0, 0 }, .{ 10_000, 0 }, .{ 50_000, 0 } };
/// The pillar's height, µm, resistivity, Ω·µm, contact, Ω·µm², and
/// underfill; and ε₀ in fF/µm (CODATA 2018).
const height = 20.0;
const resistivity = 0.13;
const contact = 2.0;
const underfill = 3.5;
const epsilon0 = 8.8541878128e-3;

/// What an assembly holds between its three nets: each pair's coupling,
/// `[0-1, 1-2, 0-2]`, the grounds summed, the couplings' count, and every
/// resistance between the dies.
const Held = struct { coupling: [3]f64 = .{ 0, 0, 0 }, ground: f64 = 0, couplings: u32 = 0, resistance: []const f64 = &.{} };

// ---- private ----

/// The pair with the bond's `keys`, on the `extraction` line `kind`.
fn held(a: Allocator, kind: []const u8, keys: []const u8) !Held {
    return heldAt(a, corners, 2_000, kind, keys);
}

/// `held` with the bumps' lower left corners at `at` and `tall` nm bumps; `error.Touching` when two
/// pillars meet.
fn heldAt(a: Allocator, at: [3][2]i64, tall: i64, kind: []const u8, keys: []const u8) !Held {
    return heldOn(a, try std.fmt.allocPrint(a, "{s}extraction {s}\n", .{ deck_head, kind }), "", at, tall, keys);
}

/// `heldAt` with each die on `deck` and die A stated with `die_keys`;
/// `error.BackFace` when a joint region is asked of a face-to-back bond.
fn heldOn(a: Allocator, deck: []const u8, die_keys: []const u8, at: [3][2]i64, tall: i64, keys: []const u8) !Held {
    var strings: geom.StrTable = .empty;
    var read: [2]gpurify.Die = undefined;
    for (&read, [2]i64{ 0, 500 }) |*r, shift| {
        var l: Layout = .{};
        for (at, [3][]const u8{ "x", "y", "z" }) |corner, name| {
            const x, const y = corner;
            try l.rect(a, "bump", x + shift, y, x + shift + 2_000, y + tall);
            try l.label(a, "bump_label", x + shift + 1_000, y + 1_000, name);
        }
        var load_diag: gpurify.LoadDiagnostic = .{};
        r.* = try gpurify.readDie(a, try harness.written(a, deck, &l), deck, "d.deck", &strings, &load_diag);
    }
    const json = try std.fmt.allocPrint(a,
        \\{{ "dies": [ {{ "name": "XA", "layout": "a.gds", "deck": "d"{s} }}, {{ "name": "XB", "layout": "b.gds", "deck": "d" }} ],
        \\   "bonds": [ {{ "a": {{ "die": "XA", "layer": "bump" }}, "b": {{ "die": "XB", "layer": "bump" }}, {s} }} ] }}
    , .{ die_keys, keys });
    var system_diag: ingest.system.Diagnostic = .{};
    const spec = try ingest.system.parseSystem(a, json, "", &system_diag);
    const models = try gpurify.system.allModels(a, &read);
    var netlist_diag: ingest.netlist.Diagnostic = .{};
    const reference = try gpurify.reference.readReferenceText(a, ".subckt c x y z\n.ends\n.subckt top\nXA x y z c\nXB x y z c\n.ends\n", false, &models, &strings, &netlist_diag);
    var outputs: gpurify.Outputs = .{};
    var diag: gpurify.system.Diagnostic = .{};
    var assembly: gpurify.system.pex.Assembly = .{};
    _ = gpurify.system.checkSystem(testing.allocator, a, &spec, &read, &.{ null, null }, &reference, &strings, .{ .device = .cpu, .out = &assembly }, &outputs, &diag) catch |err| {
        if (std.mem.indexOf(u8, diag.why, "meets its neighbour") != null) return error.Touching;
        if (std.mem.indexOf(u8, diag.why, "joint_region all needs a face-to-face bond") != null) return error.BackFace;
        std.debug.print("system refused: {s}\n", .{diag.why});
        return err;
    };
    const net = &assembly.network;
    var ids: [3]u32 = undefined;
    for (&ids, [3][]const u8{ "XA.x", "XA.y", "XA.z" }) |*id, name| id.* = @backingInt(assembly.ports.netOf(strings.get(name).?).?);
    var out: Held = .{};
    var ohms: std.ArrayList(f64) = .empty;
    for (net.from.items, net.to.items, net.kind.items, net.value.items) |from, to, kind_, value| switch (kind_) {
        .resistance => {
            // A net's nodes are die A's, then as many of die B's.
            const nets = net.node_net.items;
            const id = nets[@backingInt(from)];
            const first = std.mem.indexOfScalar(u32, nets, id).?;
            const half = std.mem.count(u32, nets, &.{id}) / 2;
            if ((@backingInt(from) < first + half) != (@backingInt(to) < first + half)) try ohms.append(a, value);
        },
        .ground_cap => out.ground += value,
        .coupling_cap => {
            out.couplings += 1;
            const x = std.mem.indexOfScalar(u32, &ids, net.node_net.items[@backingInt(from)]).?;
            const y = std.mem.indexOfScalar(u32, &ids, net.node_net.items[@backingInt(to)]).?;
            // 0 with 1 is slot 0, 1 with 2 slot 1, 0 with 2 slot 2.
            const slot = [_]usize{ 9, 0, 2, 1 };
            out.coupling[slot[x + y]] += value;
        },
        else => {},
    };
    out.resistance = ohms.items;
    return out;
}

// ---- tests ----

test "a pillar's resistance and coupling follow from its shared area and height" {
    // Oracle: hand-worked. Two 2 µm bumps half a micrometre apart share
    // 1.5 × 2 = 3 µm², so each of the three pillars is (0.13·20 + 2)/3 =
    // 1.533333 Ω and a cylinder of radius a = √(3/π). Two equal cylinders
    // at pitch p couple as π ε₀ k h / ln(u + √(u² − 1)), u = p/2a (the
    // image-line form; the code evaluates the general acosh one): 10 µm
    // apart they couple, 40 and 50 µm apart they are past the 15 µm reach.
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const column = "\"pillar\": { \"height_nm\": 20000, \"resistivity_ohm_um\": 0.13, \"contact_ohm_um2\": 2, \"dielectric_k\": 3.5";
    const without = try held(a, "rcc coupling_halo 10", column ++ " }");
    const with = try held(a, "rcc coupling_halo 10", column ++ ", \"reach_nm\": 15000 }");
    try testing.expectEqual(3, with.resistance.len);
    for (with.resistance) |r| try testing.expectApproxEqRel((resistivity * height + contact) / 3.0, r, 1e-12);
    const radius = @sqrt(3.0 / std.math.pi);
    const u = 10.0 / (2.0 * radius);
    const want = std.math.pi * epsilon0 * underfill * height / @log(u + @sqrt(u * u - 1.0));
    try testing.expectApproxEqRel(want, with.coupling[0] - without.coupling[0], 1e-9);
    try testing.expectEqual(without.coupling[1], with.coupling[1]);
    try testing.expectEqual(without.coupling[2], with.coupling[2]);
    try testing.expectApproxEqRel(without.ground, with.ground, 1e-12);
    // A deck that keeps no coupling gets it as ground at both ends, and
    // one that keeps no capacitance gets none.
    const rc = try held(a, "rc coupling_halo 10", column ++ ", \"reach_nm\": 15000 }");
    const rc_without = try held(a, "rc coupling_halo 10", column ++ " }");
    try testing.expectEqual(0, rc.couplings);
    try testing.expectApproxEqRel(2.0 * want, rc.ground - rc_without.ground, 1e-9);
    const r_only = try held(a, "r", column ++ ", \"reach_nm\": 15000 }");
    try testing.expectEqual(0.0, r_only.ground);
    try testing.expectEqual(3, r_only.resistance.len);
}

test "a pillar's reach is a distance, not a step in x" {
    // Oracle: spec example, `reach_nm` is centre to centre. `z` is 5 µm in
    // x and 14.5 µm in y from `x` and from `y`: 15.34 µm, past the 15 µm
    // reach its step in x is well inside.
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const column = "\"pillar\": { \"height_nm\": 20000, \"resistivity_ohm_um\": 0.13, \"dielectric_k\": 3.5";
    const at = [3][2]i64{ .{ 0, 0 }, .{ 10_000, 0 }, .{ 5_000, 14_500 } };
    const without = try heldAt(a, at, 2_000, "rcc coupling_halo 10", column ++ " }");
    const with = try heldAt(a, at, 2_000, "rcc coupling_halo 10", column ++ ", \"reach_nm\": 15000 }");
    try testing.expect(with.coupling[0] > without.coupling[0]);
    try testing.expectEqual(without.coupling[1], with.coupling[1]);
    try testing.expectEqual(without.coupling[2], with.coupling[2]);
}

test "two pillars that meet are refused" {
    // Oracle: spec example. Bumps 6 µm tall share 1.5 × 6 = 9 µm², a circle
    // of radius 1.693 µm: at a pitch of 3 µm two such cylinders meet, where
    // the two-cylinder form has no value. Without a reach nothing asks.
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const column = "\"pillar\": { \"height_nm\": 20000, \"resistivity_ohm_um\": 0.13, \"dielectric_k\": 3.5";
    const near = [3][2]i64{ .{ 0, 0 }, .{ 3_000, 0 }, .{ 50_000, 0 } };
    try testing.expectError(error.Touching, heldAt(a, near, 6_000, "rcc coupling_halo 10", column ++ ", \"reach_nm\": 15000 }"));
    _ = try heldAt(a, near, 6_000, "rcc coupling_halo 10", column ++ " }");
}

test "a hybrid bond is its contact over the shared area, and has no column to couple" {
    // Oracle: hand-worked, 0.6 Ω·µm² over 3 µm² is 0.2 Ω; a pillar of no
    // height adds no capacitance, so the rest is the pair with no pillar's
    // coupling keys.
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const hybrid = try held(a, "rcc coupling_halo 10", "\"pillar\": { \"height_nm\": 0, \"contact_ohm_um2\": 0.6 }");
    const stated = try held(a, "rcc coupling_halo 10", "\"resistance_ohm\": 0.2, \"capacitance_ff\": 0");
    try testing.expectEqual(3, hybrid.resistance.len);
    for (hybrid.resistance, stated.resistance) |r, s| {
        try testing.expectApproxEqRel(0.2, r, 1e-12);
        try testing.expectApproxEqRel(s, r, 1e-12);
    }
    try testing.expectEqual(stated.coupling, hybrid.coupling);
    try testing.expectEqual(stated.ground, hybrid.ground);
}

test "joint_region all asks for a joint region where no net is field solved" {
    // Oracle: spec example. A joint region needs two front faces: with die
    // A's bumps its TSV back, the pair extracts under `field`, where these
    // closed-form nets ask for no region, and is refused under `all`.
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const one = "connect conductors [bump]\n";
    try testing.expectEqual(1, std.mem.count(u8, deck_head, one));
    const deck = try std.mem.concat(a, u8, &.{ try std.mem.replaceOwned(u8, a, deck_head, one, "layer met1 = gds(1, 0)\nlayer tsv = gds(2, 0)\nconnect conductors [met1, bump]\n"), "extraction rcc coupling_halo 10\n" });
    const tsv = ", \"tsv\": { \"layer\": \"tsv\", \"front\": \"met1\", \"back\": \"bump\" }";
    const column = "\"pillar\": { \"height_nm\": 0, \"contact_ohm_um2\": 0.6 }, \"joint_region\": ";
    _ = try heldOn(a, deck, tsv, corners, 2_000, column ++ "\"field\"");
    try testing.expectError(error.BackFace, heldOn(a, deck, tsv, corners, 2_000, column ++ "\"all\""));
}
