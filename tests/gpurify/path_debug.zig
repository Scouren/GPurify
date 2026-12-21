//! The deck's `report path` line through a whole ERC run (catalog ERC-E16,
//! report E40): a drawn rail's `p2p_resistance` finding explained as its
//! least resistive path, its per-layer breakdown and its heat map, the
//! report writers' keys for them, an ESD clamp's resistance explained over
//! its stress network, and the refusal of a rule of another kind. The engine's laws on hand and random networks are
//! tests/check/erc/path_debug.zig's.

const std = @import("std");
const Allocator = std.mem.Allocator;
const testing = std.testing;
const gpurify = @import("gpurify");
const harness = @import("harness.zig");
const esd_netlist = @import("esd_netlist.zig");
const Fixture = harness.Fixture;
const Layout = harness.Layout;
const check = @import("check");
const Debug = check.erc.debug.Debug;
const Violations = check.report.Violations;

/// erc_currents.zig's process (met1 0.125 Ω/sq, met2 0.0625 Ω/sq), resistor
/// loads on `mk` whose far ends are poly stubs, a p2p limit every rail
/// breaks, and an `ir_drop` row of another kind.
const deck =
    \\grid 1nm
    \\layer met1 = gds(1, 0)
    \\layer via1 = gds(2, 0)
    \\layer met2 = gds(3, 0)
    \\layer poly = gds(4, 0)
    \\layer mk   = gds(5, 0)
    \\layer met1_text = gds(11, 0)
    \\connect conductors [met1, met2, poly]
    \\connect touch_within_layer
    \\connect via via1 [met1, met2]
    \\connect label met1_text names met1
    \\device resistor mk model "load" terminals [met1, poly]
    \\pex met1 thickness 100nm height 100nm sheet 0.125ohm dielectric 3.9 area_cap 1aF/um2 fringe_cap 1aF/um
    \\pex via1 thickness 100nm height 200nm sheet 0.0625ohm dielectric 3.9 area_cap 1aF/um2 fringe_cap 1aF/um
    \\pex met2 thickness 100nm height 300nm sheet 0.0625ohm dielectric 3.9 area_cap 1aF/um2 fringe_cap 1aF/um
    \\pex poly thickness 100nm height 50nm sheet 8ohm dielectric 3.9 area_cap 1aF/um2 fringe_cap 1aF/um
    \\rule p2p p2p_resistance(; max: 0.01ohm)
    \\rule ir ir_drop()
    \\
;

// ---- private ----

/// A 20 µm × 1 µm met1 rail named VDD with resistor loads at `loads` (µm
/// from its left end, nm here), each with its own poly far end; `strap`
/// adds a met2 strap over 6..14 µm joined by one via at each end.
fn rail(arena: Allocator, loads: []const i64, strap: bool) !Layout {
    var l: Layout = .{};
    try l.rect(arena, "met1", 0, 0, 20_000, 1000);
    try l.label(arena, "met1_text", 10_000, 500, "VDD");
    for (loads) |x| {
        try l.rect(arena, "mk", x - 100, -100, x + 100, 100);
        try l.rect(arena, "poly", x - 100, -400, x + 100, -50);
    }
    if (strap) {
        try l.rect(arena, "met2", 6000, 0, 14_000, 1000);
        try l.rect(arena, "via1", 6000, 400, 6200, 600);
        try l.rect(arena, "via1", 13_800, 400, 14_000, 600);
    }
    return l;
}

fn ercWith(arena: Allocator, layout: Layout, lines: []const u8) !gpurify.Run {
    var f: Fixture = .init("erc/path_debug", &.{"ERC-E16"}, try std.mem.concat(arena, u8, &.{ deck, lines }), .{ .erc = true });
    f.layout = layout;
    return harness.run(arena, &f);
}

/// Every finding of `rule`, kept and waived: what the debug explains.
fn findings(r: *const gpurify.Run, rule: []const u8) u32 {
    var n: u32 = 0;
    for ([_]*const @TypeOf(r.outputs.violations){ &r.outputs.violations, &r.outputs.waived }) |t| {
        for (t.rule.items) |id| n += @intFromBool(std.mem.eql(u8, r.loaded.strings.resolve(id), rule));
    }
    return n;
}

/// The laws every explained entry keeps: its own solve is the finding's
/// value, the shares and the layer rows each sum to it, the path is a
/// chain from its first end to its second, and its own resistances sum to
/// at least it (Rayleigh).
fn expectLaws(d: *const Debug, k: u32) !void {
    const reported = d.reported.items[k].raw;
    try testing.expectApproxEqRel(reported, d.solved.items[k].raw, 1e-9);
    const seg = d.segmentsOf(k);
    try testing.expect(seg.end > seg.start);
    var shares: f64 = 0.0;
    var own: f64 = 0.0;
    for (seg.start..seg.end) |s| {
        shares += d.seg_share.items[s].raw;
        own += d.seg_ohms.items[s].raw;
        const next = if (s + 1 < seg.end) d.seg_from.items[s + 1] else d.to.items[k];
        try testing.expect(d.seg_to.items[s].eql(next));
    }
    try testing.expect(d.seg_from.items[seg.start].eql(d.from.items[k]));
    try testing.expectApproxEqRel(reported, shares, 1e-9);
    try testing.expect(own >= reported * (1.0 - 1e-12));
    const lay = d.layersOf(k);
    var layers: f64 = 0.0;
    for (lay.start..lay.end) |r| layers += d.row_ohms.items[r].raw;
    try testing.expectApproxEqRel(reported, layers, 1e-9);
}

fn lessText(_: void, x: []const u8, y: []const u8) bool {
    return std.mem.order(u8, x, y) == .lt;
}

/// Two name lists, compared in order.
fn expectNames(want: []const []const u8, got: []const []const u8) !void {
    const same = want.len == got.len and for (want, got) |w, g| {
        if (!std.mem.eql(u8, w, g)) break false;
    } else true;
    if (same) return;
    std.debug.print("want {any}\n got {any}\n", .{ want, got });
    return error.TestExpectedEqual;
}

test "report path explains a strapped rail's finding: shares and layers sum to it along a chain" {
    // Oracle: laws, independent of the debug's solve. Kirchhoff's voltage
    // law (the shares telescope to the finding's value, which the check
    // measured with its own Kron/Cholesky probe), Tellegen (the layer
    // rows, Σ i²r, sum to it), Rayleigh (the path's own resistances sum to
    // at least it) and geometry (each step starts where the last ended).
    // The strap carries current, so the layers are met1, met2 and via1.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const r = try ercWith(a, try rail(a, &.{ 2000, 18_000 }, true), "report path p2p\n");
    const d = &r.outputs.debug;
    try testing.expectEqual(@as(u32, 1), findings(&r, "p2p"));
    try testing.expectEqual(@as(u32, 1), d.len());
    try testing.expectEqual(@as(usize, 0), d.refused_rule.items.len);
    try expectLaws(d, 0);
    var names: std.ArrayList([]const u8) = .empty;
    const lay = d.layersOf(0);
    for (lay.start..lay.end) |k| try names.append(a, r.loaded.strings.resolve(r.loaded.deck.deck.layers.name(d.row_layer.items[k])));
    std.mem.sort([]const u8, names.items, {}, lessText);
    try expectNames(&.{ "met1", "met2", "via1" }, names.items);
}

test "report path on a plain rail is its bar's resistance and its heat map is zero at the end and symmetric" {
    // Oracle: closed form and symmetry. Loads 12 µm apart on a 1 µm met1
    // bar of 0.125 Ω/sq: 0.125 · 12 = 1.5 Ω, one path whose own
    // resistances are that sum (a tree: Rayleigh's bound is equality).
    // The heat map from the first end: R(o, o) = 0, and on a bar running
    // both ways from the end, points the same distance either side read
    // the same, 0.125 Ω per µm.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const r = try ercWith(a, try rail(a, &.{ 4000, 16_000 }, false), "report path p2p heatmap 1um\n");
    const d = &r.outputs.debug;
    try testing.expectEqual(@as(u32, 1), d.len());
    try expectLaws(d, 0);
    try testing.expectApproxEqRel(1.5, d.reported.items[0].raw, 1e-9);
    const heat = d.heatOf(0);
    try testing.expect(heat.end - heat.start >= 9);
    const origin = d.from.items[0];
    var zero = false;
    for (heat.start..heat.end) |h| {
        const at = d.heat_at.items[h];
        const ohms = d.heat_ohms.items[h].raw;
        if (at.eql(origin)) {
            zero = true;
            try testing.expectApproxEqAbs(0.0, ohms, 1e-12);
            continue;
        }
        const dx: f64 = @floatFromInt(@abs(at.x - origin.x));
        try testing.expectApproxEqRel(0.125 * dx / 1000.0, ohms, 1e-9);
        // Its mirror about the origin, where the bar is, reads the same.
        const mirror = 2 * origin.x - at.x;
        if (mirror < 0 or mirror > 20_000) continue;
        const twin = for (heat.start..heat.end) |t| {
            if (d.heat_at.items[t].x == mirror and d.heat_at.items[t].y == at.y) break d.heat_ohms.items[t].raw;
        } else return error.TestUnexpectedResult;
        try testing.expectApproxEqRel(ohms, twin, 1e-9);
    }
    try testing.expect(zero);
}

test "report path names a rule of another kind as refused, and the writers carry both" {
    // Oracle: definition (fail closed): `ir` is an ir_drop rule, so its
    // line is a refusal naming it, never an empty answer; the text and
    // JSON reports and the results database carry the explained entry and
    // the refusal by name.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const r = try ercWith(a, try rail(a, &.{ 4000, 16_000 }, false), "report path p2p\nreport path ir\n");
    const d = &r.outputs.debug;
    var refused: std.ArrayList([]const u8) = .empty;
    for (d.refused_rule.items) |id| try refused.append(a, r.loaded.strings.resolve(id));
    try expectNames(&.{"ir"}, refused.items);
    try testing.expect(std.mem.indexOf(u8, d.refused_why.items[0], "ir is no p2p_resistance, esd_clamp_resistance or esd_bump_p2p rule") != null);
    const layers = &r.loaded.deck.deck.layers;
    var text: std.Io.Writer.Allocating = .init(a);
    try gpurify.@"export".debug.writeText(&text.writer, &r.loaded.strings, layers, r.loaded.grid, d);
    // The lines docs/src/reference/erc/electromigration.md (ERC-E16) shows.
    const head = "path p2p (4000 nm, 500 nm) to (16000 nm, 500 nm): reported 1.4999999999999998 ohm, solved 1.5 ohm\n" ++
        "  segment met1 (4000 nm, 500 nm) to (10000 nm, 500 nm): 0.75 ohm, share 0.75 ohm\n" ++
        "  segment met1 (10000 nm, 500 nm) to (16000 nm, 500 nm): 0.75 ohm, share 0.75 ohm\n  layer met1: 1.5 ohm\n";
    testing.expect(std.mem.startsWith(u8, text.written(), head)) catch |e| {
        std.debug.print("got:\n{s}\n", .{text.written()});
        return e;
    };
    try testing.expect(std.mem.indexOf(u8, text.written(), "\npath ir refused: ir is no p2p_resistance, esd_clamp_resistance or esd_bump_p2p rule") != null);
    var json: std.Io.Writer.Allocating = .init(a);
    try gpurify.@"export".debug.writeJson(&json.writer, &r.loaded.strings, layers, r.loaded.grid, d);
    try testing.expect(std.mem.startsWith(u8, json.written(), ",\"path_debug\":[{\"rule\":\"p2p\","));
    // JSON numbers as every report table writes them (geom.float fixed6),
    // the text's shortest form only in the text.
    try testing.expect(std.mem.indexOf(u8, json.written(), "\"reported\":1.500000,\"solved\":1.500000,\"pitch\":0.000000,") != null);
    try testing.expect(std.mem.indexOf(u8, json.written(), ",\"path_refused\":[{\"rule\":\"ir\",") != null);
    const empty: Violations = .{};
    const report: gpurify.@"export".rdb.Report = .{ .top = "top", .grid = r.loaded.grid, .strings = &r.loaded.strings, .rules = &r.loaded.deck.deck.rules, .layers = layers, .runs = &.{}, .violations = &empty, .debug = d };
    var db: std.Io.Writer.Allocating = .init(a);
    try gpurify.@"export".rdb.writeLyrdb(a, &db.writer, &report, null);
    try testing.expect(std.mem.indexOf(u8, db.written(), "<category>'gpurify.path'</category>") != null);
}

test "report path explains an ESD clamp's resistance from the pad to the clamp, and refuses esd_path by name" {
    // Oracle: slab closed form: the pad strip (0.0625 Ω/sq, 1 µm wide) is
    // stressed from its tap at its centre, 10 µm, to the clamp's at 18
    // µm: 8 squares, 0.5 Ω; the path's shares and the layer rows each sum
    // to it (Kirchhoff, Tellegen). esd_path's stress is not rebuilt from
    // its finding: refused, naming why.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const d = esd_netlist.deck ++ "report path ecr\nreport path ep\n";
    const r = try esd_netlist.ercOf(a, d, try esd_netlist.strips(a, &.{18_000}), true);
    const dbg = &r.outputs.debug;
    var refused: std.ArrayList([]const u8) = .empty;
    for (dbg.refused_rule.items) |id| try refused.append(a, r.loaded.strings.resolve(id));
    try expectNames(&.{"ep"}, refused.items);
    try testing.expect(std.mem.indexOf(u8, dbg.refused_why.items[0], "ep is an esd_path rule: its stress spans every net") != null);
    try testing.expectEqual(@as(u32, 1), dbg.len());
    try testing.expectEqualStrings("ecr", r.loaded.strings.resolve(dbg.rule.items[0]));
    try testing.expectApproxEqRel(0.5, dbg.reported.items[0].raw, 1e-9);
    try testing.expectApproxEqRel(0.5, dbg.solved.items[0].raw, 1e-9);
    var shares: f64 = 0;
    for (dbg.seg_share.items) |s| shares += s.raw;
    try testing.expectApproxEqRel(0.5, shares, 1e-9);
    try testing.expectEqual(@as(usize, 1), dbg.row_layer.items.len);
    try testing.expectEqualStrings("pad", r.loaded.strings.resolve(r.loaded.deck.deck.layers.name(dbg.row_layer.items[0])));
    try testing.expectApproxEqRel(0.5, dbg.row_ohms.items[0].raw, 1e-9);
}

test "report path explains a bump pair's resistance over cuts and bar, and counts its current findings in one refusal" {
    // Oracle: closed form (tests/check/erc/esd_bumps.zig): bumps at 2 and
    // 18 µm on a 1 µm met1 bar of 0.125 Ω/sq, each through one 0.25 Ω cut:
    // 0.25 + 16 × 0.125 + 0.25 = 2.5 Ω, met1's share 2 Ω and the cuts'
    // 0.5 Ω (Tellegen). The 100 mA the pair carries breaks 50 mA/µm on
    // the bar: current findings, refused once, by count.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const d =
        \\grid 1nm
        \\layer pad = gds(1, 0)
        \\layer met1 = gds(2, 0)
        \\layer padv = gds(4, 0)
        \\layer m1txt = gds(2, 1)
        \\connect conductors [pad, met1]
        \\connect touch_within_layer
        \\connect via padv [met1, pad]
        \\connect label m1txt names met1
        \\pex pad thickness 100nm height 500nm sheet 0.0625ohm dielectric 3.9 area_cap 1aF/um2 fringe_cap 1aF/um
        \\pex met1 thickness 100nm height 100nm sheet 0.125ohm dielectric 3.9 area_cap 1aF/um2 fringe_cap 1aF/um
        \\pex padv thickness 100nm height 400nm sheet 0.25ohm dielectric 3.9 area_cap 1aF/um2 fringe_cap 1aF/um
        \\rule bp esd_bump_p2p(pad; nets: ["VSS"], current: 100mA, max_resistance: 0.1ohm, max_density: 50mA/um, max_current_per_cut: none)
        \\report path bp
        \\
    ;
    var l: Layout = .{};
    try l.rect(a, "met1", 0, 0, 20_000, 1000);
    try l.label(a, "m1txt", 100, 500, "VSS");
    for ([_]i64{ 2000, 18_000 }) |x| {
        try l.rect(a, "pad", x - 500, 0, x + 500, 1000);
        try l.rect(a, "padv", x - 100, 400, x + 100, 600);
    }
    var f: Fixture = .init("erc/path_debug/bumps", &.{"ERC-C7"}, d, .{ .erc = true });
    f.layout = l;
    const r = try harness.run(a, &f);
    const dbg = &r.outputs.debug;
    try testing.expectEqual(@as(u32, 1), dbg.len());
    try testing.expectApproxEqRel(dbg.reported.items[0].raw, dbg.solved.items[0].raw, 1e-9);
    try testing.expectApproxEqAbs(2.5, dbg.solved.items[0].raw, 1e-3);
    var by_layer: [2]f64 = .{ 0, 0 };
    for (dbg.row_layer.items, dbg.row_ohms.items) |id, ohms| {
        const name = r.loaded.strings.resolve(r.loaded.deck.deck.layers.name(id));
        if (std.mem.eql(u8, name, "met1")) by_layer[0] += ohms.raw;
        if (std.mem.eql(u8, name, "padv")) by_layer[1] += ohms.raw;
    }
    try testing.expectApproxEqAbs(2.0, by_layer[0], 1e-3);
    try testing.expectApproxEqAbs(0.5, by_layer[1], 1e-3);
    try testing.expectEqual(@as(usize, 1), dbg.refused_why.items.len);
    try testing.expect(std.mem.indexOf(u8, dbg.refused_why.items[0], " current findings measure no resistance, and are not explained") != null);
}
