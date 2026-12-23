//! The queries on a layer whose general rule stands on a region of it, the
//! layer less a marked area with numbers of its own or a cut's squares
//! (check/deck/region.zig): sky130's layers and its SRAM core, IHP's Cont,
//! and one deck per form of region.

const std = @import("std");
const testing = std.testing;
const check = @import("check");
const common = @import("common.zig");
const q = check.deck.query;
const Compiled = common.Compiled;

// ---- private ----

/// The space two lines of `layer`'s narrowest width must keep side by side.
fn space(c: *const Compiled, name: []const u8) ?i64 {
    const layer = c.cd.deck.layers.id(&c.strings, name).?;
    const w = q.minWidth(&c.cd, layer) orelse 0;
    return q.requiredSpacing(&c.cd, layer, .{ .width_a = w, .width_b = w, .run_length = 100 * w });
}

fn width(c: *const Compiled, name: []const u8) ?i64 {
    return q.minWidth(&c.cd, c.cd.deck.layers.id(&c.strings, name).?);
}

fn enclosure(c: *const Compiled, inner: []const u8, outer: []const u8) q.Enclosure {
    return q.enclosure(&c.cd, c.cd.deck.layers.id(&c.strings, inner).?, c.cd.deck.layers.id(&c.strings, outer).?);
}

// ---- tests ----

test "sky130's layers answer with the periphery's numbers, never the core's or a capacitor's" {
    // Oracle: the SkyWater periphery rules, by the rule each row cites (nm);
    // where a layer has none, null. Magic's sky130.tech states dnwell,
    // nwell, poly, met1 to met5 and capm the same. The core's numbers
    // (diff 140, nsdm and psdm 290, li 140/140, poly 160, via in met2 45)
    // and the vpp capacitor's li 140 are smaller, so a line drawn at one is
    // illegal elsewhere.
    const Row = struct { layer: []const u8, width: ?i64, space: ?i64 };
    const rows = [_]Row{
        .{ .layer = "dnwell", .width = 3000, .space = 6300 }, // dnwell.2, dnwell.3
        .{ .layer = "nwell", .width = 840, .space = 1270 }, // nwell.1, nwell.2a
        .{ .layer = "hvtp", .width = 380, .space = 380 }, // hvtp.1, hvtp.2
        .{ .layer = "hvtr", .width = 380, .space = null }, // hvtr.1
        .{ .layer = "lvtn", .width = 380, .space = 380 }, // lvtn.1a, lvtn.2
        .{ .layer = "ncm", .width = 380, .space = 380 }, // ncm.1, ncm.2a
        .{ .layer = "hvi", .width = 600, .space = 700 }, // hvi.1, hvi.2a
        .{ .layer = "hvntm", .width = 700, .space = 700 }, // hvntm.1, hvntm.2
        .{ .layer = "diff", .width = 150, .space = null }, // difftap.1; difftap.3 is on diff and tap
        .{ .layer = "tap", .width = 150, .space = null }, // difftap.1
        .{ .layer = "difftap", .width = null, .space = 270 }, // difftap.3
        .{ .layer = "poly", .width = 150, .space = 210 }, // poly.1a, poly.2
        .{ .layer = "rpm", .width = 1270, .space = 840 }, // rpm.1a, rpm.2
        .{ .layer = "npc", .width = 270, .space = 270 }, // npc.1, npc.2
        .{ .layer = "nsdm", .width = 380, .space = 380 }, // nsd.1, nsd.2
        .{ .layer = "psdm", .width = 380, .space = 380 }, // psd.1, psd.2
        .{ .layer = "licon", .width = null, .space = 170 }, // licon.2
        .{ .layer = "li_not_vpp", .width = 170, .space = null }, // li.1
        .{ .layer = "li_vpp", .width = 140, .space = null }, // li.1a
        .{ .layer = "li", .width = null, .space = 170 }, // li.3; li.1 and li.1a split it by cell
        .{ .layer = "mcon", .width = null, .space = 190 }, // ct.2
        .{ .layer = "met1", .width = 140, .space = 140 }, // m1.1, m1.2
        .{ .layer = "via", .width = null, .space = 170 }, // via.2
        .{ .layer = "met2", .width = 140, .space = 140 }, // m2.1, m2.2
        .{ .layer = "via2", .width = null, .space = 200 }, // via2.2
        .{ .layer = "met3", .width = 300, .space = 300 }, // m3.1, m3.2
        .{ .layer = "via3", .width = null, .space = 200 }, // via3.2
        .{ .layer = "met4", .width = 300, .space = 300 }, // m4.1, m4.2
        .{ .layer = "via4", .width = null, .space = 800 }, // via4.2
        .{ .layer = "met5", .width = 1600, .space = 1600 }, // m5.1, m5.2
        .{ .layer = "capm", .width = 1000, .space = 840 }, // capm.1, capm.2a
        .{ .layer = "cap2m", .width = 1000, .space = 840 }, // cap2m.1, cap2m.2a
        .{ .layer = "nsm", .width = 3000, .space = 4000 }, // nsm.1, nsm.2
        .{ .layer = "pad", .width = null, .space = 1270 }, // pad.2
        .{ .layer = "ldntm", .width = null, .space = null }, // its rules hold the core alone
    };
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var c = try common.compileText(try common.shippedText(arena.allocator(), "sky130"), 1000);
    defer c.deinit();
    var wrong: u32 = 0;
    for (rows) |r| {
        const got = .{ width(&c, r.layer), space(&c, r.layer) };
        if (got[0] == r.width and got[1] == r.space) continue;
        wrong += 1;
        std.debug.print("{s}: width {?d}, space {?d}; the manual {?d}, {?d}\n", .{ r.layer, got[0], got[1], r.width, r.space });
    }
    try testing.expectEqual(@as(u32, 0), wrong);
    // m2.4 and m2.5, and licon.15 on the poly licons.
    try testing.expectEqual(q.Enclosure{ .all_sides = 55, .opposite = 85 }, enclosure(&c, "via", "met2"));
    try testing.expectEqual(q.Enclosure{ .all_sides = 100 }, enclosure(&c, "poly_licon", "npc"));
}

test "a rule on a layer less a marker answers for the layer, one inside the marker or cut by material does not" {
    // Oracle: the region a set expression names, by hand. A shape of `a` off
    // the marker `m` lies in each of `not`, `outside`, `not_interacting` and
    // the shapes reaching out of `m`, so their limit holds it; the limits
    // inside `m` hold no such shape and count only beside one that does,
    // the larger being legal in both. `d not p` with `p` a conductor is a
    // source or drain, and a rule on the layer itself is the general one.
    const head = "grid 1nm\nlayer a = gds(1, 0)\nlayer m = gds(2, 0)\nlayer p = gds(3, 0)\nlayer o = gds(4, 0)\nlayer p_c = p not o\nconnect conductors [p_c]\n";
    const Case = struct { rules: []const u8, width: ?i64 };
    for ([_]Case{
        .{ .rules = "rule r width(a not m) >= 30nm\n", .width = 30 },
        .{ .rules = "rule r width(a.outside(m)) >= 30nm\n", .width = 30 },
        .{ .rules = "rule r width(a.not_interacting(m)) >= 30nm\n", .width = 30 },
        .{ .rules = "rule r width(a.interacting(a not m)) >= 30nm\n", .width = 30 },
        .{ .rules = "rule r width(a not m not o) >= 30nm\n", .width = 30 },
        .{ .rules = "rule r width(a and m) >= 20nm\n", .width = null },
        .{ .rules = "rule r width(m and a) >= 20nm\n", .width = null },
        .{ .rules = "rule r width(a.inside(m)) >= 20nm\n", .width = null },
        .{ .rules = "rule r width(a.interacting(m)) >= 20nm\n", .width = null },
        .{ .rules = "rule r width(a.interacting(m not a)) >= 20nm\n", .width = null },
        .{ .rules = "rule r width(a.sized(5nm)) >= 20nm\n", .width = null },
        .{ .rules = "rule r width(a not m) >= 30nm\nrule s width(a and m) >= 20nm\n", .width = 30 },
        .{ .rules = "rule r width(a not m) >= 30nm\nrule s width(m and a) >= 50nm\n", .width = 50 },
        .{ .rules = "rule r width(a.interacting(a not m)) >= 30nm\nrule s width(a.inside(m)) >= 50nm\n", .width = 50 },
        .{ .rules = "rule r width(a not m) >= 30nm\nrule s width(a and o) >= 50nm\n", .width = 30 },
        .{ .rules = "rule r width(a) >= 10nm\nrule s width(a not m) >= 30nm\n", .width = 10 },
        .{ .rules = "rule r width(a not p) >= 30nm\n", .width = null },
        .{ .rules = "rule r width(a.outside(p)) >= 30nm\n", .width = null },
    }) |case| {
        errdefer std.debug.print("{s}\n", .{case.rules});
        const text = try std.mem.concat(testing.allocator, u8, &.{ head, case.rules });
        defer testing.allocator.free(text);
        var c = try common.compileText(text, 1000);
        defer c.deinit();
        try testing.expectEqual(case.width, width(&c, "a"));
    }
}

test "a cut's squares answer for the cut, its bars never" {
    // Oracle: by hand. A via is a square, so a limit on the squares of the
    // cut `v` holds it, whatever drawn marker `m` the rule leaves out; one
    // on the bars holds no square, and `rectangles` keeps the bars (sky130's
    // licon_slot is that with bounds). `a` is no cut: its squares are a part
    // of it. A rule on the cut itself is the general one.
    const head = "grid 1nm\nlayer v = gds(1, 0)\nlayer m = gds(2, 0)\nlayer a = gds(3, 0)\nlayer b = gds(4, 0)\nconnect conductors [a, b]\nconnect via v [a, b]\n";
    const Case = struct { rules: []const u8, of: []const u8 = "v", width: ?i64 };
    for ([_]Case{
        .{ .rules = "rule r width(v.squares()) >= 30nm\n", .width = 30 },
        .{ .rules = "rule r width(v.squares().outside(m)) >= 30nm\n", .width = 30 },
        .{ .rules = "rule r width((v not m).squares()) >= 30nm\n", .width = 30 },
        .{ .rules = "rule r width(v.squares().interacting(v.squares() not m)) >= 30nm\n", .width = 30 },
        .{ .rules = "rule r width(v.squares()) >= 30nm\nrule s width(v.non_squares()) >= 50nm\n", .width = 30 },
        .{ .rules = "rule r width(v) >= 20nm\nrule s width(v.squares()) >= 30nm\n", .width = 20 },
        .{ .rules = "rule r width(v.non_squares()) >= 50nm\n", .width = null },
        .{ .rules = "rule r width(v.non_squares().outside(m)) >= 50nm\n", .width = null },
        .{ .rules = "rule r width(v.rectangles()) >= 50nm\n", .width = null },
        .{ .rules = "rule r width(v.rectangles().with_bbox_min(== 50nm).with_bbox_max(== 90nm)) >= 50nm\n", .width = null },
        .{ .rules = "rule r width(v.squares().inside(m)) >= 50nm\n", .width = null },
        .{ .rules = "rule r width(a.squares()) >= 30nm\n", .of = "a", .width = null },
    }) |case| {
        errdefer std.debug.print("{s}\n", .{case.rules});
        const text = try std.mem.concat(testing.allocator, u8, &.{ head, case.rules });
        defer testing.allocator.free(text);
        var c = try common.compileText(text, 1000);
        defer c.deinit();
        try testing.expectEqual(case.width, width(&c, case.of));
    }
}

test "IHP's Cont answers with a square contact's numbers" {
    // Oracle: the SG13G2 layout rules, Cnt.a 0.16 um and Cnt.b 0.18 um; the
    // ContBar's CntB.b is 0.28 um.
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var c = try common.compileText(try common.shippedText(arena.allocator(), "ihp_sg13g2"), 1000);
    defer c.deinit();
    try testing.expectEqual(@as(?i64, 160), width(&c, "cont"));
    try testing.expectEqual(@as(?i64, 180), space(&c, "cont"));
}

test "an enclosure's region answers for its own outer layer alone" {
    // Oracle: by hand, as above: the via's rule in `m` stands on the via
    // less the marker, its rule in `n` on the via itself.
    var c = try common.compileText(
        \\grid 1nm
        \\layer v = gds(1, 0)
        \\layer m = gds(2, 0)
        \\layer n = gds(3, 0)
        \\layer k = gds(4, 0)
        \\rule e1 enclosure(v not k, m) >= 30nm
        \\rule e2 enclosure(v and k, m) >= 10nm
        \\rule e3 enclosure(v, n) >= 20nm
        \\rule e4 enclosure(v and k, n) >= 40nm
        \\
    , 1000);
    defer c.deinit();
    try testing.expectEqual(q.Enclosure{ .all_sides = 30 }, enclosure(&c, "v", "m"));
    try testing.expectEqual(q.Enclosure{ .all_sides = 20 }, enclosure(&c, "v", "n"));
}
