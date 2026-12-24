//! `pex <layer> sheet unstated` end to end: a conductor whose process
//! states no sheet resistance joins nets as any other, and PEX, IR drop,
//! electromigration and point-to-point resistance leave out, by name, what
//! would need the number (gpurify/pex_unstated.zig, check/erc/check.zig).
//!
//! Contents:
//! - with no capacitance to ground, every element of the unstated run is one
//!   of the same layout's under a stated sheet resistance with the well's own
//!   left out, at the nominal stack, a corner and an edited corner; with it,
//!   the wires have what they have where no well is drawn
//! - a net in three pieces, one of them a pad whose only via is into the
//!   well, is one node with its stated capacitance; the rest is written
//! - a bulk and a port on a well alone get a node
//! - the notes, in SPICE, the database and the reports; `pex_select`; a
//!   field solve; the hierarchical route and its fallback; a substrate solve
//! - ERC (the thermal map too) and `report p2p` refuse such a net by name and keep the rest

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const geom = @import("geom");
const gpurify = @import("gpurify");
const extract = @import("extract");
const harness = @import("harness.zig");
const ParasiticNetwork = extract.network.ParasiticNetwork;
const Fixture = harness.Fixture;
const Layout = harness.Layout;
const gpa = testing.allocator;
const io = testing.io;
const ex = gpurify.@"export";

/// Layers sort by name and a net's closed form chains its shapes in that
/// order, each a resistor to the next one's node: the well's name comes
/// first, so no other layer's resistor ends on it.
const base =
    \\grid 1nm
    \\extraction rcc coupling_halo 10
    \\temperature 25C nominal 25C
    \\layer dnwell = gds(1, 0)
    \\layer diff = gds(2, 0)
    \\layer poly = gds(3, 0)
    \\layer wcont = gds(4, 0)
    \\layer met1 = gds(5, 0)
    \\layer via1 = gds(6, 0)
    \\layer met2 = gds(7, 0)
    \\layer mk = gds(8, 0)
    \\layer gate = diff and poly
    \\layer sd = diff not poly
    \\connect conductors [dnwell, sd, poly, met1, met2]
    \\connect touch_within_layer
    \\connect via wcont [dnwell, met1]
    \\connect via via1 [met1, met2]
    \\connect label dnwell names dnwell
    \\connect label met1 names met1
    \\connect label met2 names met2
    \\device mos gate model "pfet" terminals [poly, sd, sd, dnwell]
    \\device resistor mk model "load" terminals [met1, poly]
    \\pex sd thickness 100nm height 0nm sheet 20ohm dielectric 3.9 area_cap 90aF/um2 fringe_cap 10aF/um tc1 0/K tc2 0/K2
    \\pex poly thickness 100nm height 200nm sheet 10ohm dielectric 3.9 area_cap 60aF/um2 fringe_cap 20aF/um tc1 0/K tc2 0/K2
    \\pex wcont thickness 200nm height 100nm sheet 50ohm dielectric 3.9 area_cap 0aF/um2 fringe_cap 0aF/um tc1 0/K tc2 0/K2
    \\pex met1 thickness 100nm height 1000nm sheet 0.1ohm dielectric 3.9 area_cap 30aF/um2 fringe_cap 40aF/um tc1 3e-3/K tc2 1e-6/K2
    \\pex via1 thickness 100nm height 1100nm sheet 2ohm dielectric 3.9 area_cap 0aF/um2 fringe_cap 0aF/um tc1 0/K tc2 0/K2
    \\pex met2 thickness 100nm height 2000nm sheet 0.05ohm dielectric 3.9 area_cap 20aF/um2 fringe_cap 30aF/um tc1 0/K tc2 0/K2
    \\
;
const unstated = base ++ "pex dnwell sheet unstated\n";
const stated = base ++ "pex dnwell thickness 100nm height 0nm sheet 500ohm dielectric 3.9 area_cap 5aF/um2 fringe_cap 2aF/um tc1 0/K tc2 0/K2\n";

/// One element with its ends' nets and layers, comparable across runs.
const Element = struct {
    key: [6]u64,

    fn less(_: void, a: Element, b: Element) bool {
        return std.mem.order(u64, &a.key, &b.key) == .lt;
    }
};

const Want = enum { whole, no_well };

// ---- private ----

/// VDD, a well with one tap under met1; BR, a well with three met1 pads
/// each cut into it alone, the last under a met2 strap; NW, a labelled
/// well with no tap, the bulk of a transistor; SIG, a met1 and met2 wire
/// beside them on no well.
fn drawn(a: Allocator, bridged: bool) !Layout {
    var l: Layout = .{};
    try l.rect(a, "dnwell", 0, 0, 4000, 2000);
    try l.rect(a, "wcont", 100, 100, 300, 300);
    try l.rect(a, "met1", 0, 0, 3000, 400);
    try l.label(a, "met1", 200, 200, "VDD");
    if (bridged) {
        try l.rect(a, "dnwell", 6000, 0, 12_000, 2000);
        for ([_]i64{ 6000, 8500, 11_000 }) |x| {
            try l.rect(a, "wcont", x + 100, 100, x + 300, 300);
            try l.rect(a, "met1", x, 0, x + 1000, 400);
        }
        try l.label(a, "met1", 6200, 200, "BR");
        try l.rect(a, "via1", 11_500, 100, 11_700, 300);
        try l.rect(a, "met2", 11_400, 0, 11_800, 3000);
    }
    try l.rect(a, "dnwell", 0, 5000, 4000, 8000);
    try l.label(a, "dnwell", 200, 7800, "NW");
    try l.rect(a, "diff", 1000, 6000, 3000, 7000);
    try l.rect(a, "poly", 1900, 5800, 2050, 7200);
    try l.rect(a, "met1", 0, 700, 12_000, 900);
    try l.rect(a, "via1", 50, 750, 150, 850);
    try l.rect(a, "met2", 0, 700, 300, 4000);
    try l.label(a, "met1", 5000, 800, "SIG");
    return l;
}

fn runOf(a: Allocator, deck: []const u8, tail: []const u8, layout: Layout) !gpurify.Run {
    var f: Fixture = .init("pex/unstated", &.{"PEX-020"}, try std.mem.concat(a, u8, &.{ deck, tail }), .{ .pex = true });
    f.layout = layout;
    return harness.run(a, &f);
}

/// `deck` with every `area_cap` and `fringe_cap` 0: walls and overlaps
/// alone couple. A stated well is metal under the wires over it, and takes
/// the ground capacitance an unstated one, which has no height, leaves them.
fn plates(a: Allocator, deck: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var words = std.mem.splitScalar(u8, deck, ' ');
    var zero = false;
    while (words.next()) |word| {
        if (zero) try out.append(a, '0');
        try out.appendSlice(a, if (zero) word[std.mem.findScalar(u8, word, 'a').?..] else word);
        zero = std.mem.eql(u8, word, "area_cap") or std.mem.eql(u8, word, "fringe_cap");
        try out.append(a, ' ');
    }
    return out.items;
}

/// `l` with no well drawn.
fn unwelled(a: Allocator, l: *const Layout) !Layout {
    var out: Layout = .{};
    for (l.shapes.items) |s| if (!std.mem.eql(u8, s.layer, "dnwell")) try out.shapes.append(a, s);
    for (l.labels.items) |t| if (!std.mem.eql(u8, t.layer, "dnwell")) try out.labels.append(a, t);
    return out;
}

fn netNamed(r: *const gpurify.Run, name: []const u8) u32 {
    const nets = r.extracted.ports.netsOf(r.loaded.strings.get(name).?);
    std.debug.assert(nets.len == 1);
    return @backingInt(nets[0]);
}

/// The elements of `n` with no end on net `but`, sorted; `no_well` leaves
/// out one with an end on the well layer too.
fn elements(a: Allocator, r: *const gpurify.Run, n: *const ParasiticNetwork, but: u32, want: Want) ![]Element {
    const well = r.loaded.deck.deck.layers.id(&r.loaded.strings, "dnwell").?;
    var out: std.ArrayList(Element) = .empty;
    each: for (n.from.items, n.to.items, n.kind.items, n.value.items) |from, to, kind, value| {
        var key: [6]u64 = undefined;
        for ([2]extract.network.NodeId{ from, to }, 0..) |node, k| {
            key[2 * k] = std.math.maxInt(u64);
            key[2 * k + 1] = 0;
            if (node == .ground) continue;
            const net = n.node_net.items[@backingInt(node)];
            const layer = n.node_layer.items[@backingInt(node)];
            if (net == but or (want == .no_well and layer == well)) continue :each;
            key[2 * k] = net;
            key[2 * k + 1] = @backingInt(layer);
        }
        key[4] = @backingInt(kind);
        key[5] = @bitCast(value);
        try out.append(a, .{ .key = key });
    }
    std.mem.sort(Element, out.items, {}, Element.less);
    return out.items;
}

fn nodesOn(n: *const ParasiticNetwork, net: u32) u32 {
    var count: u32 = 0;
    for (n.node_net.items) |m| count += @intFromBool(m == net);
    return count;
}

/// The capacitance on `net` in fF, each of its couplings whole, but none
/// that ends on `layer`.
fn capacitanceOn(n: *const ParasiticNetwork, net: u32, layer: geom.LayerId) f64 {
    var sum: f64 = 0;
    for (n.from.items, n.to.items, n.kind.items, n.value.items) |from, to, kind, v| {
        if (kind != .ground_cap and kind != .coupling_cap) continue;
        var on = false;
        var off = false;
        for ([2]extract.network.NodeId{ from, to }) |node| if (node != .ground) {
            on = on or n.node_net.items[@backingInt(node)] == net;
            off = off or n.node_layer.items[@backingInt(node)] == layer;
        };
        if (on and !off) sum += v;
    }
    return sum;
}

fn expectHas(text: []const u8, parts: []const []const u8) !void {
    for (parts) |part| if (std.mem.find(u8, text, part) == null) {
        std.debug.print("{s}\nlacks: {s}\n", .{ text, part });
        return error.TestExpectedEqual;
    };
}

/// A layout of three placed cells, each a tapped well under met1 with a
/// wire over it; with `bridged`, the drawing above beside them.
fn placed(a: Allocator, bridged: bool) !Layout {
    var cell: Layout = .{};
    try cell.rect(a, "dnwell", 0, 0, 4000, 2000);
    try cell.rect(a, "wcont", 100, 100, 300, 300);
    try cell.rect(a, "met1", 0, 0, 3000, 400);
    try cell.rect(a, "met1", 0, 800, 3000, 1000);
    var l: Layout = if (bridged) try drawn(a, true) else .{};
    try l.cell(a, "tapped", cell);
    for (0..3) |k| try l.place(a, "tapped", .identity, @intCast(30_000 + 10_000 * k), 0);
    return l;
}

fn hierarchical(a: Allocator, deck: []const u8, layout: Layout) !gpurify.Run {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "f.deck", .data = deck });
    try tmp.dir.writeFile(io, .{ .sub_path = "f.gds", .data = try harness.written(a, deck, &layout) });
    var diag: gpurify.RunDiagnostic = .{};
    return gpurify.run(gpa, a, io, tmp.dir, .{ .layout = "f.gds", .deck = "f.deck" }, .{ .checks = .{ .pex = true }, .pex_hierarchical = true }, &.{}, &diag);
}

/// Two 20 um supply rails with loads at their ends: VCC one wire, VDD two
/// that only a well joins (`split`), or VCC alone.
fn rails(a: Allocator, split: bool) !Layout {
    var l: Layout = .{};
    for ([2]i64{ 0, 5000 }, [2][]const u8{ "VCC", "VDD" }, [2]bool{ false, true }) |y, name, cut| {
        if (cut and !split) continue;
        if (cut) {
            try l.rect(a, "met1", 0, y, 9000, y + 1000);
            try l.rect(a, "met1", 11_000, y, 20_000, y + 1000);
            try l.rect(a, "dnwell", 8000, y, 12_000, y + 1000);
            for ([_]i64{ 8300, 11_300 }) |x| try l.rect(a, "wcont", x, y + 300, x + 200, y + 500);
        } else try l.rect(a, "met1", 0, y, 20_000, y + 1000);
        try l.label(a, "met1", 5000, y + 500, name);
        for ([_]i64{ 1000, 18_000 }) |x| {
            try l.rect(a, "mk", x - 100, y - 100, x + 100, y + 100);
            try l.rect(a, "poly", x - 100, y - 400, x + 100, y - 50);
        }
    }
    return l;
}

fn ercOf(a: Allocator, split: bool) !gpurify.Run {
    const thermal = "rule th thermal_map(met1; cell: 5um, conductivity: [1.4], tcr: [0.0039], substrate_thickness: 10um, substrate_conductivity: 148W/mK, sink_temperature: 85C, ambient_temperature: 25C, film: 10, device_resistance: 0, max_temperature: 400C, tolerance: 0.001, max_iterations: 40)\n";
    const rules = thermal ++ "rule ir ir_drop()\nrule em em_current_density(met1; max_density: 1uA/um, max_current_per_cut: 1000uA, narrow: none)\nrule p2p p2p_resistance(; max: 1ohm)\n";
    var f: Fixture = .init("erc/unstated", &.{ "ERC-E01", "PEX-016" }, unstated ++ rules, .{ .erc = true });
    f.layout = try rails(a, split);
    f.intent =
        \\{"temperature_c":85,"domains":{"core":{"voltage_mv":1800}},"supplies":[{"net":"VDD","domain":"core","role":"power"},{"net":"VCC","domain":"core","role":"power"}],
        \\ "limits":[{"net":"VDD","budget_current_ua":3000,"max_drop_mv":0.5},{"net":"VCC","budget_current_ua":3000,"max_drop_mv":0.5}]}
    ;
    return harness.run(a, &f);
}

// ---- tests ----

test "an unstated well changes no element but its own" {
    // Oracle: metamorphic. The same layout under a deck stating the well's
    // sheet resistance is the reference: with the elements that end on the
    // well left out, it is the unstated run element for element and bit for
    // bit, on every net but the one only the well joins; at the nominal
    // stack, at a temperature corner and at one that widens met1. The rows
    // state no ground capacitance (`plates`), so nine are left: seven
    // resistances and two couplings.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const corners = "corner hot temperature 125C\ncorner wide bias met1 20nm\n";
    const u = try runOf(a, try plates(a, unstated), corners, try drawn(a, true));
    const s = try runOf(a, try plates(a, stated), corners, try drawn(a, true));
    const br = netNamed(&u, "BR");
    try testing.expectEqual(br, netNamed(&s, "BR"));
    try testing.expectEqual(2, u.outputs.corners.items.len);
    for (0..3) |k| {
        const mine = if (k == 0) &u.outputs.parasitics.? else &u.outputs.corners.items[k - 1].network;
        const theirs = if (k == 0) &s.outputs.parasitics.? else &s.outputs.corners.items[k - 1].network;
        const got = try elements(a, &u, mine, br, .whole);
        try testing.expectEqual(9, got.len);
        try testing.expectEqualSlices(Element, try elements(a, &s, theirs, br, .no_well), got);
    }
}

test "a wire over an unstated well has the capacitance it has where no well is drawn" {
    // Oracle: metamorphic. A layer without a height is no metal over or
    // under anything, so erasing the wells changes no capacitance: the
    // sorted values of every ground and coupling element are the same bits.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const l = try drawn(a, false);
    var values: [2]std.ArrayList(f64) = @splat(.empty);
    for ([_]Layout{ l, try unwelled(a, &l) }, &values) |layout, *out| {
        const r = try runOf(a, unstated, "", layout);
        const n = &r.outputs.parasitics.?;
        for (n.kind.items, n.value.items) |kind, v| if (kind != .resistance) try out.append(a, v);
        std.mem.sort(f64, out.items, {}, std.sort.asc(f64));
    }
    try testing.expect(values[0].items.len > 5);
    try testing.expectEqualSlices(f64, values[1].items, values[0].items);
}

test "a substrate solve beside an unstated well is the stated one" {
    // Oracle: metamorphic, as above, with the silicon solved between the
    // diffusions: its resistors join ports, which a well is not, so the
    // well's own resistance changes none of them. No ground capacitance.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const line = "pex_substrate ports [sd] backside grounded profile [(3um, 10), (50um, 0.1)]\n";
    const u = try runOf(a, try plates(a, unstated), line, try drawn(a, true));
    const s = try runOf(a, try plates(a, stated), line, try drawn(a, true));
    const dry = try runOf(a, try plates(a, unstated), "", try drawn(a, true));
    const br = netNamed(&u, "BR");
    const got = try elements(a, &u, &u.outputs.parasitics.?, br, .whole);
    try testing.expect(got.len > (try elements(a, &dry, &dry.outputs.parasitics.?, br, .whole)).len);
    try testing.expectEqualSlices(Element, try elements(a, &s, &s.outputs.parasitics.?, br, .no_well), got);
}

test "a net only the well joins is one node with its other layers' capacitance, named in every output" {
    // Oracle: the elements of BR's three pads and the strap, summed, where no
    // well is drawn and they are three nets farther apart than they couple:
    // merging nodes loses no charge. The pads touch nothing but the well,
    // so BR has no resistance here; the bare well NW has one node, which
    // the transistor's bulk and the port sit on.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const u = try runOf(a, unstated, "corner hot temperature 125C\n", try drawn(a, true));
    const s = try runOf(a, stated, "", try drawn(a, true));
    const n = &u.outputs.parasitics.?;
    const br = netNamed(&u, "BR");
    const well = u.loaded.deck.deck.layers.id(&u.loaded.strings, "dnwell").?;
    try testing.expectEqual(1, nodesOn(n, br));
    try testing.expect(nodesOn(&s.outputs.parasitics.?, br) > 4);
    for (n.from.items, n.kind.items) |from, kind| if (kind == .resistance) try testing.expect(n.node_net.items[@backingInt(from)] != br);
    const l = try drawn(a, true);
    var apart = try unwelled(a, &l);
    try apart.label(a, "met1", 8700, 200, "BR2");
    try apart.label(a, "met1", 11_200, 200, "BR3");
    const p = try runOf(a, unstated, "", apart);
    var sum: f64 = 0;
    for ([_][]const u8{ "BR", "BR2", "BR3" }) |name| sum += capacitanceOn(&p.outputs.parasitics.?, netNamed(&p, name), well);
    try testing.expectApproxEqRel(sum, capacitanceOn(n, br, well), 1e-12);
    const nw = netNamed(&u, "NW");
    try testing.expectEqual(1, nodesOn(n, nw));

    // The netlist: the bulk on NW's node, and the notes.
    var sub: ex.subckt.Subckt = .{};
    var why: []const u8 = "";
    try gpurify.subckt_build.buildInto(a, &u.loaded, &u.extracted, &u.outputs, "f.gds", n, &sub, &why);
    try testing.expectEqual(n.firstNode(nw).?, sub.pin_node.items[nw]);
    const bulk = for (u.extracted.devices.kind.items, 0..) |kind, d| {
        if (kind == .mos) break u.extracted.devices.terminalsOf(@fromBackingInt(@as(u32, @intCast(d)))).nets[3];
    } else return error.TestExpectedEqual;
    try testing.expectEqual(nw, @backingInt(bulk));
    var spice: std.Io.Writer.Allocating = .init(a);
    var d: ex.Diagnostic = .{};
    const head: ex.Header = .{ .tool_version = "0", .deck_path = "d", .layout_path = "f.gds", .notes = u.outputs.left_out };
    try ex.netlist.writeSpice(&spice.writer, a, n, &sub, "nominal", &head, &d);
    try expectHas(spice.written(), &.{ "note: layer dnwell: its sheet resistance is unstated", "its capacitance and the vias into it are not in this file", "note: net BR: one node with no resistance: only layer dnwell joins" });
    try testing.expectEqual(2, u.outputs.left_out.len);
    const hot = u.outputs.corners.items[0].notes;
    try testing.expectEqualStrings(u.outputs.left_out[1], hot[hot.len - 1]);
    var json: std.Io.Writer.Allocating = .init(a);
    try ex.notes.writeJson(&json.writer, "pex", u.outputs.left_out);
    try expectHas(json.written(), &.{ ",\"pex_notes\":[\"layer dnwell: ", "\",\"net BR: " });
    try testing.expectEqual(0, s.outputs.left_out.len);
}

test "pex_select, a field solve and the hierarchical route follow the unstated layer or say why not" {
    // Oracle: the statement's rule. `pex_select` keeps the same single
    // node; a field solve of BR is refused naming net and layer; cells
    // with tapped wells extract per master to the flat run's totals; with a
    // net only the well joins, the run is flat and says so.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const picked = try runOf(a, unstated, "pex_select nets \"BR\" \"SIG\"\n", try drawn(a, true));
    try testing.expectEqual(1, nodesOn(&picked.outputs.parasitics.?, netNamed(&picked, "BR")));

    var f: Fixture = .init("pex/unstated", &.{"PEX-020"}, unstated, .{ .pex = true });
    f.layout = try drawn(a, true);
    f.quasistatic = &.{"BR"};
    const solved = try harness.run(a, &f);
    try testing.expect(solved.outputs.parasitics == null);
    try expectHas(solved.summary.pex.refused, &.{ "net BR", "layer dnwell", "sheet unstated" });

    const tapped = try hierarchical(a, unstated, try placed(a, false));
    try testing.expectEqual(null, tapped.outputs.pex_flat_because);
    try testing.expectEqual(1, tapped.outputs.pex_trace.masters);
    try testing.expectEqual(1, tapped.outputs.left_out.len);
    const flat = try runOf(a, unstated, "", try placed(a, false));
    const none = extract.none;
    const x = try elements(a, &tapped, &tapped.outputs.parasitics.?, none, .whole);
    const y = try elements(a, &flat, &flat.outputs.parasitics.?, none, .whole);
    try testing.expectEqual(y.len, x.len);
    for (x, y) |p, q| {
        try testing.expectEqualSlices(u64, q.key[0..5], p.key[0..5]);
        try testing.expectApproxEqRel(@as(f64, @bitCast(q.key[5])), @as(f64, @bitCast(p.key[5])), 1e-12);
    }
    const broken = try hierarchical(a, unstated, try placed(a, true));
    try expectHas(broken.outputs.pex_flat_because.?, &.{ "net BR", "layer dnwell" });
    try testing.expectEqual(1, nodesOn(&broken.outputs.parasitics.?, netNamed(&broken, "BR")));
}

test "ERC refuses a supply only the well joins by name and keeps the findings on the rest" {
    // Oracle: metamorphic. VCC's findings are those of the layout without
    // VDD, and there the four rules run; with VDD split over a well each
    // is refused, its reason naming VDD and the layer. `report p2p` of VDD
    // is refused the same way and VCC's end-to-end resistance is by hand
    // 0.1 ohm · 10 um / 1 um.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const alone = try ercOf(a, false);
    for (alone.outputs.runs.items) |run| try testing.expectEqual(.ran, run.outcome);
    try testing.expect(alone.outputs.violations.len() > 0);
    const split = try ercOf(a, true);
    try testing.expectEqual(4, split.outputs.runs.items.len);
    for (split.outputs.runs.items) |run| try testing.expectEqual(.refused, run.outcome);
    try testing.expectEqual(4, split.outputs.refusals.items.len);
    for (split.outputs.refusals.items) |r| try expectHas(r.why, &.{ "net VDD", "layer dnwell" });
    try testing.expectEqual(alone.outputs.violations.len(), split.outputs.violations.len());

    var pairs: std.ArrayList(gpurify.p2p.Pair) = .empty;
    var why: []const u8 = "";
    const ends = [_][2]geom.Dbu{ .{ 5000, 500 }, .{ 15_000, 500 } };
    try gpurify.p2p.resistanceInto(a, a, &split.loaded, &split.extracted, "VCC", &ends, &pairs, &why);
    try testing.expectApproxEqRel(1.0, pairs.items[0].ohms, 1e-9);
    const far = [_][2]geom.Dbu{ .{ 5000, 5500 }, .{ 15_000, 5500 } };
    try testing.expectError(error.Refused, gpurify.p2p.resistanceInto(a, a, &split.loaded, &split.extracted, "VDD", &far, &pairs, &why));
    try expectHas(why, &.{ "net VDD", "layer dnwell" });
}
