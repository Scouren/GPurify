//! The coupling across a face-to-face bond (catalog PEX-015, `gpurify
//! system --format spef|dspf`): two dies, each a met1 plate its
//! `pex_field` policy solves, bonded at their `pad` faces with die B face
//! down, through the real readers and `gpurify.system.checkSystem`.
//!
//! Each die's met1 is 250 nm thick at 250 nm, its pad 250 nm thick at
//! 500 nm: the faces' tops at 750 nm meet, so die B's met1 lies at
//! `1500 − 250 − 250 = 1000` nm and the gap between the plates is 500 nm,
//! in one dielectric of 4. Every length is the mesh edge or a small
//! multiple of it, so each joint solve stays a few thousand panels.
//!
//! - The plates' coupling grows with their area as `ε₀ εr / g` (a
//!   parallel-plate pair, hand-worked), and the pair is bounded below by
//!   it (Thomson's principle).
//! - The same pair drawn as one flat stack, die B's substrate drawn as a
//!   plate held at ground, extracted by `gpurify pex` (a system of that
//!   one die), equals the assembly.
//! - With a pillar holding the faces apart, die B's rows drawn that much
//!   higher over the gap's dielectric equal the assembly.
//! - `joint_region: all` couples nets no `pex_field` line takes exactly as
//!   it couples field-solved ones, and moves their grounds by as much.
//! - On two coarse pads, one solve cheap enough for the default tier: an
//!   `rc` deck's ground moves by the net's own change, across a pillar.
//!
//! Contents: the tests, and for fastcap_3d.zig `pub const Pair`,
//! `pub fn bonded(arena: Allocator, w: i64) !Pair`.

const std = @import("std");
const Allocator = std.mem.Allocator;
const testing = std.testing;
const geom = @import("geom");
const ingest = @import("ingest");
const gpurify = @import("gpurify");
const paths = @import("paths");
const harness = @import("harness.zig");
const Layout = harness.Layout;

/// Two nets' ground capacitances and their coupling, fF.
pub const Pair = struct { ground: [2]f64, coupling: f64 };

/// Each die's deck: a met1 plate the field solver takes, and the pad face.
const die_deck =
    \\grid 1nm
    \\layer met1 = gds(1, 0)
    \\layer met1_label = gds(1, 5)
    \\layer pad = gds(3, 0)
    \\connect conductors [met1, pad]
    \\connect label met1_label names met1
    \\pex met1 thickness 250nm height 250nm sheet 0.1ohm dielectric 4 area_cap 10aF/um2 fringe_cap 2aF/um
    \\pex pad thickness 250nm height 500nm sheet 0.01ohm dielectric 4 area_cap 5aF/um2 fringe_cap 0aF/um
    \\pex_field layers [met1]
    \\extraction cc coupling_halo 10
    \\lvs tolerance default relative 2%
    \\
;

/// The same deck with every net left to the closed forms.
const closed_deck = blk: {
    const line = "pex_field layers [met1]\n";
    const at = std.mem.indexOf(u8, die_deck, line).?;
    break :blk die_deck[0..at] ++ die_deck[at + line.len ..];
};

/// The flat stack: die A's rows, die B's turned over above them, and die
/// B's substrate as a plate `sub` at 1500 nm, as thick as the thickest row.
const flat_deck =
    \\grid 1nm
    \\layer am1 = gds(1, 0)
    \\layer am1_label = gds(1, 5)
    \\layer apad = gds(3, 0)
    \\layer bm1 = gds(11, 0)
    \\layer bm1_label = gds(11, 5)
    \\layer bpad = gds(13, 0)
    \\layer sub = gds(20, 0)
    \\layer sub_label = gds(20, 5)
    \\connect conductors [am1, apad, bm1, bpad, sub]
    \\connect label am1_label names am1
    \\connect label bm1_label names bm1
    \\connect label sub_label names sub
    \\pex am1 thickness 250nm height 250nm sheet 0.1ohm dielectric 4 area_cap 10aF/um2 fringe_cap 2aF/um
    \\pex apad thickness 250nm height 500nm sheet 0.01ohm dielectric 4 area_cap 5aF/um2 fringe_cap 0aF/um
    \\pex bm1 thickness 250nm height 1000nm sheet 0.1ohm dielectric 4 area_cap 10aF/um2 fringe_cap 2aF/um
    \\pex bpad thickness 250nm height 750nm sheet 0.01ohm dielectric 4 area_cap 5aF/um2 fringe_cap 0aF/um
    \\pex sub thickness 250nm height 1500nm sheet 0.01ohm dielectric 4 area_cap 0aF/um2 fringe_cap 0aF/um
    \\pex_field layers [am1, bm1, sub]
    \\extraction cc coupling_halo 10
    \\lvs tolerance default relative 2%
    \\
;

/// ε₀ in fF/µm (CODATA 2018).
const epsilon0_ff_per_um = 8.8541878128e-3;
/// The gap between the two plates, µm, and the dielectric.
const gap_um = 0.5;
const k = 4.0;
/// How far the joint region's plate reaches past the plates: twice the
/// joined height of 1500 nm.
const plate_grow = 3_000;
/// The bond key of a pillar 1001 nm tall in the pads' own dielectric.
const tall_pillar = ", \"pillar\": { \"height_nm\": 1001, \"resistivity_ohm_um\": 1, \"dielectric_k\": 4 }";
/// The closed form of one of `beside`'s pads, fF: area, fringe and the
/// facing 0.4 µm of its neighbour 0.15 µm away, 1 µm thick, 0.4 wide and
/// 1.001 up (the PEX page's form, PEX-003).
const pad_ff = 10e-3 * 0.16 + 2e-3 * 1.6 + epsilon0_ff_per_um * k * 0.4 *
    (1.0 / 0.15 * @exp(-0.0546 * 0.15 / 1.001) + 1.3 * 0.4 / (0.4 + 5.33 * 0.15) + 0.868 * std.math.pow(f64, 0.4 / 0.55, 0.235) * @exp(-0.644 * 0.15 / 1.001));
/// What the region's solve adds to it across that pillar: `beside(a, "rc",
/// tall_pillar)` as this repository gave it on 22 Dec 2026, 0.101269989816020,
/// less the closed form of that day, which had plates in place of the
/// facing form. The slow test of the `rcc` pair holds the sum to its ground
/// and coupling.
const region_ff = 0.101269989816020 - (10e-3 * 0.16 + 2e-3 * 1.6 + epsilon0_ff_per_um * k * 0.4 / 0.15);
const pillar_rc_ff = pad_ff + region_ff;
/// The host threads each solve runs on: the matrix does not depend on it.
const device: geom.Device = .{ .backend = .cpu, .min_work = .always, .threads = 4 };

/// One die of a system: its name, deck, layout and face.
const Die = struct { name: []const u8, deck: []const u8, layout: Layout, down: bool };

/// The bonded pair of `w` nm plates, assembled: each plate's ground
/// capacitance and their coupling, fF.
pub fn bonded(arena: Allocator, w: i64) !Pair {
    return bondedBy(arena, w, die_deck, "");
}

// ---- private ----

/// `bonded` with each die on `deck` and `keys` added to the bond.
fn bondedBy(arena: Allocator, w: i64, deck: []const u8, keys: []const u8) !Pair {
    var la: Layout = .{};
    try plate(arena, &la, "met1", "met1_label", w, "a");
    var lb: Layout = .{};
    try plate(arena, &lb, "met1", "met1_label", w, "b");
    const dies = [2]Die{ .{ .name = "XA", .deck = deck, .layout = la, .down = false }, .{ .name = "XB", .deck = deck, .layout = lb, .down = true } };
    var strings: geom.StrTable = .empty;
    var a: gpurify.system.pex.Assembly = .{};
    try assembled(arena, &dies, keys, &a, &strings);
    return pairOf(&a, &strings, .{ "XA.a", "XB.b" }, null);
}

/// One closed-form layer 1 µm thick, `height` up. No length of the joined
/// stack is under 1 µm, which is then the mesh. The extraction type
/// follows.
fn coarseHead(comptime height: []const u8) []const u8 {
    return "grid 1nm\nlayer pad = gds(3, 0)\nlayer pad_label = gds(3, 5)\n" ++
        "connect conductors [pad]\nconnect label pad_label names pad\n" ++
        "pex pad thickness 1000nm height " ++ height ++ " sheet 0.1ohm dielectric 4 area_cap 10aF/um2 fringe_cap 2aF/um\n" ++
        "lvs tolerance default relative 2%\n";
}

/// Two 0.4 µm pads 0.15 µm apart on die B over a die A of no shapes,
/// every net taken to the joint region, on an `extraction` of `kind` with
/// `keys` added to the bond. Die A's layer lies on its substrate: the
/// lower the joined stack, the smaller the plate and the cheaper the solve.
fn beside(arena: Allocator, comptime kind: []const u8, comptime keys: []const u8) !Pair {
    const tail = "extraction " ++ kind ++ " coupling_halo 10\n";
    var pads: Layout = .{};
    for ([2][]const u8{ "a", "b" }, [2]i64{ 0, 550 }) |name, x| {
        // Centred on y = 0, a face-down die lands where it is drawn.
        try pads.rect(arena, "pad", x, -200, x + 400, 200);
        try pads.label(arena, "pad_label", x + 200, 0, name);
    }
    const dies = [2]Die{
        .{ .name = "XA", .deck = comptime coarseHead("0nm") ++ tail, .layout = .{}, .down = false },
        .{ .name = "XB", .deck = comptime coarseHead("1001nm") ++ tail, .layout = pads, .down = true },
    };
    var strings: geom.StrTable = .empty;
    var a: gpurify.system.pex.Assembly = .{};
    try assembled(arena, &dies, ", \"joint_region\": \"all\"" ++ keys, &a, &strings);
    return pairOf(&a, &strings, .{ "XB.a", "XB.b" }, null);
}

/// One die's plate alone on `deck`: its ground capacitance, fF.
fn aloneFf(arena: Allocator, w: i64, deck: []const u8) !f64 {
    var l: Layout = .{};
    try plate(arena, &l, "met1", "met1_label", w, "a");
    var strings: geom.StrTable = .empty;
    var a: gpurify.system.pex.Assembly = .{};
    try assembled(arena, &.{.{ .name = "XA", .deck = deck, .layout = l, .down = false }}, "", &a, &strings);
    var ground: f64 = 0.0;
    for (a.network.kind.items, a.network.value.items) |kind, value| {
        if (kind == .ground_cap) ground += value;
    }
    return ground;
}

/// The pair drawn as one die on `deck` (`flat_deck`'s layers): its plates
/// and die B's substrate, `reach` nm past them.
fn flatPair(arena: Allocator, w: i64, deck: []const u8, reach: i64) !Pair {
    var l: Layout = .{};
    try plate(arena, &l, "am1", "am1_label", w, "a");
    try plate(arena, &l, "bm1", "bm1_label", w, "b");
    try plate(arena, &l, "sub", "sub_label", w + 2 * reach, "s");
    var strings: geom.StrTable = .empty;
    var flat: gpurify.system.pex.Assembly = .{};
    try assembled(arena, &.{.{ .name = "XF", .deck = deck, .layout = l, .down = false }}, "", &flat, &strings);
    return pairOf(&flat, &strings, .{ "XF.a", "XF.b" }, "XF.s");
}

/// A square plate of side `w` nm centred on the origin, labelled.
fn plate(arena: Allocator, l: *Layout, layer: []const u8, label_layer: []const u8, w: i64, label: []const u8) !void {
    try l.rect(arena, layer, -@divExact(w, 2), -@divExact(w, 2), @divExact(w, 2), @divExact(w, 2));
    try l.label(arena, label_layer, 0, 0, label);
}

/// The system file: the dies at the origin, die B face down, and the
/// pads bonded, with `keys`, when there are two.
fn systemJson(arena: Allocator, dies: []const Die, keys: []const u8) ![]const u8 {
    var text: std.Io.Writer.Allocating = .init(arena);
    try text.writer.writeAll("{ \"dies\": [");
    for (dies, 0..) |d, i| try text.writer.print("{s}{{ \"name\": \"{s}\", \"layout\": \"{s}.gds\", \"deck\": \"d.deck\", \"face\": \"{s}\" }}", .{ if (i == 0) "" else ", ", d.name, d.name, if (d.down) "down" else "up" });
    try text.writer.writeAll("]");
    if (dies.len == 2) try text.writer.print(", \"bonds\": [{{ \"a\": {{ \"die\": \"{s}\", \"layer\": \"pad\" }}, \"b\": {{ \"die\": \"{s}\", \"layer\": \"pad\" }}{s} }}]", .{ dies[0].name, dies[1].name, keys });
    try text.writer.writeAll(" }");
    return text.written();
}

/// The assembly's parasitics of `dies`.
fn assembled(arena: Allocator, dies: []const Die, keys: []const u8, out: *gpurify.system.pex.Assembly, strings: *geom.StrTable) !void {
    const read = try arena.alloc(gpurify.Die, dies.len);
    var netlist: std.Io.Writer.Allocating = .init(arena);
    for (dies, read) |d, *r| {
        var load_diag: gpurify.LoadDiagnostic = .{};
        r.* = try gpurify.readDie(arena, try harness.written(arena, d.deck, &d.layout), d.deck, "d.deck", strings, &load_diag);
        try netlist.writer.print(".subckt c{s}\n.ends\n", .{d.name});
    }
    try netlist.writer.writeAll(".subckt top\n");
    for (dies) |d| try netlist.writer.print("{s} c{s}\n", .{ d.name, d.name });
    try netlist.writer.writeAll(".ends\n");
    const intents = try arena.alloc(?ingest.intent.DesignIntent, dies.len);
    @memset(intents, null);
    var system_diag: ingest.system.Diagnostic = .{};
    const spec = try ingest.system.parseSystem(arena, try systemJson(arena, dies, keys), "", &system_diag);
    const models = try gpurify.system.allModels(arena, read);
    var netlist_diag: ingest.netlist.Diagnostic = .{};
    const reference = try gpurify.reference.readReferenceText(arena, netlist.written(), false, &models, strings, &netlist_diag);
    var outputs: gpurify.Outputs = .{};
    var diag: gpurify.system.Diagnostic = .{};
    _ = gpurify.system.checkSystem(testing.allocator, arena, &spec, read, intents, &reference, strings, .{ .device = device, .out = out }, &outputs, &diag) catch |err| {
        std.debug.print("system refused: {s}\n", .{diag.why});
        return err;
    };
}

/// The ground capacitance of the nets named `names` and their coupling,
/// a third name's coupling to each counted as ground when given.
fn pairOf(a: *const gpurify.system.pex.Assembly, strings: *const geom.StrTable, names: [2][]const u8, grounded: ?[]const u8) !Pair {
    var nets: [3]?u32 = .{ null, null, null };
    const all = [3][]const u8{ names[0], names[1], grounded orelse "" };
    for (all, &nets) |name, *n| {
        const id = strings.get(name) orelse continue;
        if (a.ports.netOf(id)) |net| n.* = @backingInt(net);
    }
    if (nets[0] == null or nets[1] == null) return error.TestUnexpectedResult;
    const net = &a.network;
    var out: Pair = .{ .ground = .{ 0, 0 }, .coupling = 0 };
    for (net.from.items, net.to.items, net.kind.items, net.value.items) |from, to, kind, value| {
        const x = net.node_net.items[@backingInt(from)];
        const y: ?u32 = if (to == .ground) null else net.node_net.items[@backingInt(to)];
        for (0..2) |side| {
            const me = nets[side].?;
            const other = nets[1 - side].?;
            switch (kind) {
                .ground_cap => if (x == me) {
                    out.ground[side] += value;
                },
                .coupling_cap => {
                    const far = (if (x == me) y else if (y == me) x else continue) orelse continue;
                    if (far == other and side == 0) out.coupling += value;
                    if (nets[2] != null and far == nets[2].?) out.ground[side] += value;
                },
                else => {},
            }
        }
    }
    return out;
}

fn relative(a: f64, b: f64) f64 {
    return @abs(a - b) / @max(@abs(a), @abs(b));
}

// ---- tests ----

test "a plate pair across a face-to-face bond couples as eps A over the gap" {
    // Oracle: hand-worked closed form and a law. Two facing plates of side
    // `W` couple as `ε₀εr W²/g` plus an edge term `βW` and a corner term
    // `γ`, so the second difference over `W = 2, 3, 4 µm` is
    // `2 ε₀εr (1 µm)² / g = 0.14167 fF` whatever the fringe (to 5 %: the
    // edge term is constant only once `W` is several gaps, and the mesh
    // is 250 nm; the grounds a gap above and below confine the fringe). Thomson's principle bounds each pair's two-terminal
    // capacitance below by `ε₀εr W²/g`. Three joint solves of up to 18k
    // panels: run under -Dslow-tests.
    if (!paths.slow_tests) return;
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var c: [3]f64 = undefined;
    for ([_]i64{ 2_000, 3_000, 4_000 }, &c) |w, *slot| {
        const p = try bonded(a, w);
        const w_um: f64 = @as(f64, @floatFromInt(w)) / 1e3;
        const plate_ff = epsilon0_ff_per_um * k * w_um * w_um / gap_um;
        const pair = p.coupling + p.ground[0] * p.ground[1] / (p.ground[0] + p.ground[1]);
        try testing.expect(pair >= plate_ff);
        slot.* = p.coupling;
    }
    const want = 2.0 * epsilon0_ff_per_um * k / gap_um;
    const got = c[2] - 2.0 * c[1] + c[0];
    if (relative(got, want) > 0.05) std.debug.print("couplings {any}: second difference {d} fF against {d}\n", .{ c, got, want });
    try testing.expect(relative(got, want) <= 0.05);
}

test "a face-to-face pair as one flat stack equals the assembly" {
    // Oracle: a reference composition. The pair drawn as one die whose
    // stack is die A's rows under die B's turned over, with die B's
    // substrate a plate on `sub` over the plates grown by twice the
    // joined height, extracted by `gpurify pex` (a system of that one
    // die), with the plate's couplings counted as ground, equals the
    // assembly: the same field solved twice in another conductor order,
    // to 1e-6 (GMRES stops at a 1e-10 residual). Slow tier: 280 s of CPU
    // in Debug, with plates of 1 µm, two gaps wide.
    if (!paths.slow_tests) return;
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const w = 1_000;
    const want = try bonded(a, w);
    const got = try flatPair(a, w, flat_deck, plate_grow);
    try testing.expect(want.coupling > 0.0);
    for ([3]f64{ want.ground[0], want.ground[1], want.coupling }, [3]f64{ got.ground[0], got.ground[1], got.coupling }) |x, y| {
        if (relative(x, y) > 1e-6) std.debug.print("assembly {any} flat {any}\n", .{ want, got });
        try testing.expect(relative(x, y) <= 1e-6);
    }
}

test "a pillar holds the faces apart in the joint region" {
    // Oracle: a reference composition, as above, with a 250 nm pillar in a
    // dielectric of 4: the flat stack draws die B's rows 250 nm higher and
    // its substrate at 1750 nm, grown by twice that. The gap's own
    // permittivity is `extract.bond_stack`'s test, on the profile. Slow
    // tier: two joint solves.
    if (!paths.slow_tests) return;
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const want = try bondedBy(a, 1_000, die_deck, ", \"pillar\": { \"height_nm\": 250, \"resistivity_ohm_um\": 1, \"dielectric_k\": 4 }");
    var deck: []const u8 = flat_deck;
    for ([_][2][]const u8{ .{ "pex sub thickness 250nm height 1500nm", "pex sub thickness 250nm height 1750nm" }, .{ "pex bm1 thickness 250nm height 1000nm", "pex bm1 thickness 250nm height 1250nm" }, .{ "pex bpad thickness 250nm height 750nm", "pex bpad thickness 250nm height 1000nm" } }) |edit| {
        try testing.expectEqual(1, std.mem.count(u8, deck, edit[0]));
        deck = try std.mem.replaceOwned(u8, a, deck, edit[0], edit[1]);
    }
    const got = try flatPair(a, 1_000, deck, 3_500);
    for ([3]f64{ want.ground[0], want.ground[1], want.coupling }, [3]f64{ got.ground[0], got.ground[1], got.coupling }) |x, y| {
        if (relative(x, y) > 1e-6) std.debug.print("assembly {any} flat {any}\n", .{ want, got });
        try testing.expect(relative(x, y) <= 1e-6);
    }
}

test "joint_region all couples closed-form nets as the region solves them" {
    // Oracle: a metamorphic relation. The region's solve does not depend on
    // who priced the nets inside a die, so on decks with no `pex_field`
    // line the plates couple exactly as the field-solved pair's, and each
    // ground moves from its closed-form value by what the region moved the
    // field-solved pair's from its own; without the key nothing couples.
    // Slow tier: two joint solves; system_pillar.zig holds that the key
    // reaches the region.
    if (!paths.slow_tests) return;
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const w = 1_000;
    const field = try bonded(a, w);
    const closed = try bondedBy(a, w, closed_deck, ", \"joint_region\": \"all\"");
    const apart = try bondedBy(a, w, closed_deck, "");
    try testing.expectEqual(0.0, apart.coupling);
    try testing.expectApproxEqRel(field.coupling, closed.coupling, 1e-12);
    const moved = field.ground[0] - try aloneFf(a, w, die_deck);
    const alone = try aloneFf(a, w, closed_deck);
    try testing.expect(@abs(alone + moved - field.ground[0]) > 1e-3);
    try testing.expectApproxEqRel(alone, apart.ground[0], 1e-12);
    try testing.expectApproxEqRel(alone + moved, closed.ground[0], 1e-9);
}

test "an rc deck's ground moves by the region's own-net change, across a pillar" {
    // Oracle: a recorded value, which the slow test below holds to a law, and
    // one law here: a grounded conductor brought near raises a net's total
    // capacitance (its field energy at 1 V can only grow), so each total
    // passes its closed form.
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const rc = try beside(arena.allocator(), "rc", tall_pillar);
    try testing.expectEqual(0.0, rc.coupling);
    for (rc.ground) |got| {
        try testing.expect(got > pad_ff);
        try testing.expectApproxEqRel(pillar_rc_ff, got, 1e-6);
    }
}

test "an rc pair's grounds are the rcc pair's grounds and coupling" {
    // Oracle: two laws. An `rc` deck keeps no coupling and every net its
    // total capacitance, so the recorded `rc` grounds are the `rcc` pair's
    // ground and coupling together; and die A's substrate moved a pillar's
    // height away takes less. Slow tier: two more joint solves.
    if (!paths.slow_tests) return;
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const apart = try beside(a, "rcc", tall_pillar);
    const near = try beside(a, "rcc", "");
    for (apart.ground, near.ground) |ground, close| {
        try testing.expectApproxEqRel(pillar_rc_ff, ground + apart.coupling, 1e-6);
        try testing.expect(pillar_rc_ff < close + near.coupling);
    }
}
