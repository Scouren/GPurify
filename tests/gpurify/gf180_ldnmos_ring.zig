//! GF180MCU's MDN.17 on the shipped deck, through the engine (catalog
//! ERC-D6): a 10 V LDNMOS (NCOMP source, Poly2 gate under Dualgate, MVSD
//! drain, all under LDMOS_XTOR) in the hole of a closed PCOMP ring is
//! clean; with no ring, or with the ring broken, it is flagged once.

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

// ---- private ----

/// `rects` in `TOP`, ERC-checked on gf180mcu through the engine: rule
/// `id`'s violations, the row having run.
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
    const r = try gpurify.run(gpa, a, io, tmp.dir, .{ .layout = "top.gds", .deck = "gf180mcu" }, .{ .checks = .{ .erc = true } }, &gpurify.pdks.decks, &rdiag);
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
