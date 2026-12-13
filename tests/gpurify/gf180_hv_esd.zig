//! GF180MCU's high-voltage guard rings and ESD-device rules on the shipped
//! deck, through the engine (catalog ERC-D6, ERC-C11). Each rule gets a
//! clean and a violating layout drawn by hand:
//! - MDN.17 and MDN.17.pcomp: the 10 V LDNMOS (NCOMP source, Poly2 gate
//!   under Dualgate, MVSD drain, all under LDMOS_XTOR) in the hole of a
//!   closed PCOMP ring, and its LDMOS region holding a PCOMP;
//! - MDP.17a and MDP.17c: the LDPMOS's MVPSD (in DNWELL, under LDMOS_XTOR)
//!   in the hole of an NCOMP ring in DNWELL when an outside NCOMP is
//!   within 40 um, and a DNWELL ring holding an NCOMP tap;
//! - LVESD.3a, 3b, 4b, 4c, 8b and 8c: one 3.3 V ESD_MK finger's channel
//!   length, finger width and drain-contact-to-gate space, each at its
//!   limit and one grid step past it.

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const geom = @import("geom");
const ingest = @import("ingest");
const testgen = @import("testgen");
const gpurify = @import("gpurify");
const gpa = testing.allocator;
const io = testing.io;

const Rect = struct { []const u8, i64, i64, i64, i64 };

/// The LDNMOS: source NCOMP 0..2 um, gate 2..3 um, MVSD drain 3..6 um
/// (its COMP N+ too), 2 um tall, under LDMOS_XTOR and Dualgate.
const ldnmos = [_]Rect{
    .{ "comp", 0, 0, 2000, 2000 },             .{ "nplus", -100, -100, 6100, 2100 },
    .{ "poly2", 2000, -200, 3000, 2200 },      .{ "comp", 3000, 0, 6000, 2000 },
    .{ "mvsd", 3000, 0, 6000, 2000 },          .{ "ldmos_xtor", -3000, -3000, 9000, 5000 },
    .{ "dualgate", -3000, -3000, 9000, 5000 },
};

/// A PCOMP ring, 500 nm wide, round (-1500, -1500)-(7500, 3500); its
/// hole is (-1000, -1000)-(7000, 3000).
const ring = [_]Rect{
    .{ "comp", -1500, -1500, 7500, -1000 }, .{ "comp", -1500, 3000, 7500, 3500 },
    .{ "comp", -1500, -1000, -1000, 3000 }, .{ "comp", 7000, -1000, 7500, 3000 },
    .{ "pplus", -1600, -1600, 7600, -900 }, .{ "pplus", -1600, 2900, 7600, 3600 },
    .{ "pplus", -1600, -900, -900, 2900 },  .{ "pplus", 6900, -900, 7600, 2900 },
};

/// The LDPMOS's MVPSD, 4 x 2 um, in a DNWELL, under LDMOS_XTOR.
const ldpmos = [_]Rect{
    .{ "mvpsd", 0, 0, 4000, 2000 }, .{ "dnwell", -5000, -5000, 9000, 7000 }, .{ "ldmos_xtor", -3000, -3000, 7000, 5000 },
};

/// An NCOMP ring in that DNWELL, 500 nm wide, its hole
/// (-1500, -1500)-(5500, 3500) holding the MVPSD.
const n_ring = [_]Rect{
    .{ "comp", -2000, -2000, 6000, -1500 }, .{ "comp", -2000, 3500, 6000, 4000 },
    .{ "comp", -2000, -1500, -1500, 3500 }, .{ "comp", 5500, -1500, 6000, 3500 },
    .{ "nplus", -2100, -2100, 6100, 4100 },
};

/// A DNWELL ring: four 3 um strips round (3000, 3000)-(17000, 17000).
const dn_ring = [_]Rect{
    .{ "dnwell", 0, 0, 20000, 3000 },    .{ "dnwell", 0, 17000, 20000, 20000 },
    .{ "dnwell", 0, 3000, 3000, 17000 }, .{ "dnwell", 17000, 3000, 20000, 17000 },
};

/// An NCOMP tap inside the DNWELL ring's left strip.
const dn_tap = [_]Rect{ .{ "comp", 500, 5000, 2500, 7000 }, .{ "nplus", 400, 4900, 2600, 7100 } };

// ---- private ----

/// `rects` in `TOP`, DRC- and ERC-checked on gf180mcu through the engine:
/// rule `id`'s violations, the row having run.
fn violations(a: Allocator, id: []const u8, rects: []const Rect) !u32 {
    var strings: geom.StrTable = .empty;
    var diag: ingest.deck.Diag = .{};
    const d = try ingest.deck.parseDeck(a, a, gpurify.pdks.gf180mcu, try .init(1000), &strings, &diag);
    const boxes = try a.alloc(struct { u16, u16, [4]i32 }, rects.len);
    for (rects, boxes) |r, *b| {
        const pair = d.layers.streamOf(d.layers.id(&strings, r[0]).?);
        b.* = .{ pair[0], pair[1], .{ @intCast(r[1]), @intCast(r[2]), @intCast(r[3]), @intCast(r[4]) } };
    }
    var bytes: std.ArrayList(u8) = .empty;
    try testgen.gds.writeLibrary(a, &.{.{ .name = "TOP", .rects = boxes }}, &bytes);
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "top.gds", .data = bytes.items });
    var rdiag: gpurify.RunDiagnostic = .{};
    const r = try gpurify.run(gpa, a, io, tmp.dir, .{ .layout = "top.gds", .deck = "gf180mcu" }, .{ .checks = .{ .drc = true, .erc = true } }, &gpurify.pdks.decks, &rdiag);
    var found: u32 = 0;
    var seen = false;
    for (r.outputs.runs.items) |rr| if (std.mem.eql(u8, r.loaded.strings.resolve(rr.rule), id)) {
        seen = true;
        try testing.expect(rr.outcome == .ran);
        found += rr.violations;
    };
    try testing.expect(seen);
    return found;
}

/// One 3.3 V ESD_MK NMOS finger: its gate `l` long at x = 2000 across a
/// COMP 0..`w` tall that runs on 2 um past the drain contact, LVS_Source
/// over the source, and one 220 nm drain contact `dcgs` from the gate's
/// drain edge.
fn finger(a: Allocator, l: i64, w: i64, dcgs: i64) ![]const Rect {
    std.debug.assert(l > 0 and w > 0 and dcgs > 0);
    const g = 2000;
    const right = g + l + dcgs + 2000;
    const c = g + l + dcgs;
    return a.dupe(Rect, &.{
        .{ "comp", 0, 0, right, w },           .{ "nplus", -200, -200, right + 200, w + 200 },
        .{ "poly2", g, -500, g + l, w + 500 }, .{ "esd_mk", -1000, -1000, right + 1000, w + 1000 },
        .{ "lvs_source", 0, 0, g, w },         .{ "contact", c, 1000, c + 220, 1220 },
    });
}

/// Rule `id` on a finger (L, W, DCGS) `ok`, clean, and on `bad`, flagged
/// once.
fn lvesd(id: []const u8, ok: [3]i64, bad: [3]i64) !void {
    std.debug.assert(std.mem.startsWith(u8, id, "LVESD."));
    std.debug.assert(!std.mem.eql(i64, &ok, &bad));
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    try testing.expectEqual(0, try violations(a, id, try finger(a, ok[0], ok[1], ok[2])));
    try testing.expectEqual(1, try violations(a, id, try finger(a, bad[0], bad[1], bad[2])));
}

// ---- tests ----

test "MDN.17 wants the LDNMOS in the hole of an unbroken PCOMP ring" {
    // Oracle: spec example: gf180mcu_fd_pv klayout/drc/rule_decks/ldnmos.rb
    // MDN.17 (mdn17_l1): the LDNMOS's NCOMP, Poly2 and MVSD under
    // LDMOS_XTOR not inside the holes of PCOMP. Drawn by hand: the ring's
    // hole (-1000, -1000)-(7000, 3000) holds the device (-100..6000 by
    // -200..2200); with the ring's right side gone there is no hole.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    try testing.expectEqual(0, try violations(a, "MDN.17", &(ldnmos ++ ring)));
    try testing.expectEqual(1, try violations(a, "MDN.17", &ldnmos));
    const broken = [_]Rect{ ring[0], ring[1], ring[2], ring[4], ring[5], ring[6] };
    try testing.expectEqual(1, try violations(a, "MDN.17", &(ldnmos ++ broken)));
}

test "MDN.17.pcomp wants a PCOMP inside the LDNMOS's LDMOS region" {
    // Oracle: spec example: ldnmos.rb mdn17_l2, LDMOS_XTOR and Dualgate
    // over MVSD not covering a PCOMP. Drawn by hand: the ring (inside the
    // -3000..9000 by -3000..5000 region) is that PCOMP; without it the
    // region holds none.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    try testing.expectEqual(0, try violations(a, "MDN.17.pcomp", &(ldnmos ++ ring)));
    try testing.expectEqual(1, try violations(a, "MDN.17.pcomp", &ldnmos));
}

test "MDP.17a wants the LDPMOS in an NCOMP ring in DNWELL when an outside NCOMP is within 40 um" {
    // Oracle: spec example: ldpmos.rb MDP.17a, MVPSD in DNWELL under
    // LDMOS_XTOR within 40 um of NCOMP outside DNWELL and Nwell, unless in
    // a hole of NCOMP and DNWELL. Drawn by hand: an outside NCOMP 16 um
    // from the MVPSD's right edge (4 um to 20 um): with the ring clean,
    // without it flagged once; the same NCOMP 46 um away, no ring: clean.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const near = [_]Rect{ .{ "comp", 20000, 0, 21000, 1000 }, .{ "nplus", 19900, -100, 21100, 1100 } };
    const far = [_]Rect{ .{ "comp", 50000, 0, 51000, 1000 }, .{ "nplus", 49900, -100, 51100, 1100 } };
    try testing.expectEqual(0, try violations(a, "MDP.17a", &(ldpmos ++ n_ring ++ near)));
    try testing.expectEqual(1, try violations(a, "MDP.17a", &(ldpmos ++ near)));
    try testing.expectEqual(0, try violations(a, "MDP.17a", &(ldpmos ++ far)));
}

test "MDP.17c wants an NCOMP tap in a DNWELL ring" {
    // Oracle: spec example: ldpmos.rb MDP.17c, DNWELL with holes not
    // covering NCOMP. Drawn by hand: the four-strip DNWELL ring with an
    // NCOMP inside its left strip is clean, without it flagged once; a
    // DNWELL with no hole and no NCOMP is no ring: clean.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    try testing.expectEqual(0, try violations(a, "MDP.17c", &(dn_ring ++ dn_tap)));
    try testing.expectEqual(1, try violations(a, "MDP.17c", &dn_ring));
    try testing.expectEqual(0, try violations(a, "MDP.17c", &.{.{ "dnwell", 0, 0, 20000, 20000 }}));
}

// The LVESD rows: GF180MCU DRM 14.4.1, table "3.3V LV SAB MOSFET Device
// Rules". Each takes a finger (L, W, DCGS) at the rule's limit, which must
// pass, and one 5 nm (one grid step) past it, which must be flagged once.

test "LVESD.3a holds an ESD_MK finger's channel length to 0.3 um at least" {
    // Oracle: spec value, LVESD.3(a) (recommended), 0.3 um.
    try lvesd("LVESD.3a", .{ 300, 30000, 1000 }, .{ 295, 30000, 1000 });
}

test "LVESD.3b holds an ESD_MK finger's channel length to 0.5 um at most" {
    // Oracle: spec value, LVESD.3(b), 0.5 um.
    try lvesd("LVESD.3b", .{ 500, 30000, 1000 }, .{ 505, 30000, 1000 });
}

test "LVESD.4b holds an ESD_MK finger's width to 20 um at least" {
    // Oracle: spec value, LVESD.4(b), 20 um.
    try lvesd("LVESD.4b", .{ 300, 20000, 1000 }, .{ 300, 19995, 1000 });
}

test "LVESD.4c holds an ESD_MK finger's width to 60 um at most" {
    // Oracle: spec value, LVESD.4(c), 60 um.
    try lvesd("LVESD.4c", .{ 300, 60000, 1000 }, .{ 300, 60005, 1000 });
}

test "LVESD.8b holds an ESD_MK finger's drain contact 1 um from the gate at least" {
    // Oracle: spec value, LVESD.8(b), DCGS 1 um.
    try lvesd("LVESD.8b", .{ 300, 30000, 1000 }, .{ 300, 30000, 995 });
}

test "LVESD.8c wants an ESD_MK finger's nearest drain contact 4 um from the gate at most" {
    // Oracle: spec value, LVESD.8(c), DCGS 4 um for the nearest contact.
    try lvesd("LVESD.8c", .{ 300, 30000, 4000 }, .{ 300, 30000, 4005 });
}
