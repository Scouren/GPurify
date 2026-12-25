//! IHP SG13G2's protection-diode rules on the shipped deck, through the
//! engine: Ant.h and Ant.i (catalog ERC-A10), a diode in the well its
//! kind may not sit in flagged, the same diode in the right well, under
//! recog_esd, or (Ant.h) in a labelled isolation box clean; and Ant.g
//! (ERC-A9), the diode's least size. And which n-wells nBuLay or their ties make
//! one net, read through NW.b1 and NBL.c.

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
const Text = struct { []const u8, i64, i64, []const u8 };

/// A 1 um square diode Activ under recog_diode.
const diode = [_]Rect{ .{ "activ", 0, 0, 1000, 1000 }, .{ "recog_diode", -100, -100, 1100, 1100 } };
const p_plus = [_]Rect{.{ "psd", -200, -200, 1200, 1200 }};
const in_nwell = [_]Rect{.{ "nwell", -500, -500, 1500, 1500 }};
const esd = [_]Rect{.{ "recog_esd", -150, -150, 1150, 1150 }};
const nbl = [_]Rect{.{ "nbulay", -600, -600, 1600, 1600 }};

// ---- private ----

/// `rects` and `texts` in `TOP`, DRC-checked on ihp_sg13g2 through the
/// engine: rule `id`'s violations, every row having run.
fn violations(a: Allocator, id: []const u8, rects: []const Rect, texts: []const Text) !u32 {
    var strings: geom.StrTable = .empty;
    var diag: ingest.deck.Diag = .{};
    const d = try ingest.deck.parseDeck(a, a, gpurify.pdks.ihp_sg13g2, try .init(1000), &strings, &diag);
    const boxes = try a.alloc(struct { u16, u16, [4]i32 }, rects.len);
    for (rects, boxes) |r, *b| {
        const pair = d.layers.streamOf(d.layers.id(&strings, r[0]).?);
        b.* = .{ pair[0], pair[1], .{ @intCast(r[1]), @intCast(r[2]), @intCast(r[3]), @intCast(r[4]) } };
    }
    const labels = try a.alloc(struct { u16, u16, i32, i32, []const u8 }, texts.len);
    for (texts, labels) |t, *l| {
        const pair = d.layers.streamOf(d.layers.id(&strings, t[0]).?);
        l.* = .{ pair[0], pair[1], @intCast(t[1]), @intCast(t[2]), t[3] };
    }
    var bytes: std.ArrayList(u8) = .empty;
    try testgen.gds.writeLibrary(a, &.{.{ .name = "TOP", .rects = boxes, .texts = labels }}, &bytes);
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "top.gds", .data = bytes.items });
    var rdiag: gpurify.RunDiagnostic = .{};
    const r = try gpurify.run(gpa, a, io, tmp.dir, .{ .layout = "top.gds", .deck = "ihp_sg13g2" }, .{ .checks = .{ .drc = true } }, &gpurify.pdks.decks, &rdiag);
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

test "Ant.h flags an n+ diode in NWell unless it is ESD or in a labelled isolation box" {
    // Oracle: spec example: IHP SG13G2 rule deck antenna.drc, Ant.h:
    // nactiv_con and recog_diode not recog_esd, not interacting an
    // isolbox (NBuLay over the diode and over n+ Activ in NWell, labelled
    // "isolbox" in any case), and NWell. Each layout states its verdict by hand.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    try testing.expectEqual(1, try violations(a, "Ant.h", &(diode ++ in_nwell), &.{}));
    try testing.expectEqual(0, try violations(a, "Ant.h", &diode, &.{}));
    try testing.expectEqual(0, try violations(a, "Ant.h", &(diode ++ in_nwell ++ esd), &.{}));
    try testing.expectEqual(0, try violations(a, "Ant.h", &(diode ++ in_nwell ++ nbl), &.{.{ "text", 1500, 1500, "isolbox" }}));
    try testing.expectEqual(1, try violations(a, "Ant.h", &(diode ++ in_nwell ++ nbl), &.{.{ "text", 1500, 1500, "core" }}));
    // antenna.drc reads the label case-blind (glob_to_case_insensitive_glob).
    try testing.expectEqual(0, try violations(a, "Ant.h", &(diode ++ in_nwell ++ nbl), &.{.{ "text", 1500, 1500, "IsolBox" }}));
    // A p+ diode is Ant.i's, not Ant.h's.
    try testing.expectEqual(0, try violations(a, "Ant.h", &(diode ++ p_plus ++ in_nwell), &.{}));
}

test "Ant.i flags a p+ diode outside NWell unless it is ESD" {
    // Oracle: spec example: IHP SG13G2 rule deck antenna.drc, Ant.i:
    // pactiv_con and recog_diode not recog_esd, not NWell or PWell:block.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    try testing.expectEqual(1, try violations(a, "Ant.i", &(diode ++ p_plus), &.{}));
    try testing.expectEqual(0, try violations(a, "Ant.i", &(diode ++ p_plus ++ in_nwell), &.{}));
    try testing.expectEqual(0, try violations(a, "Ant.i", &(diode ++ p_plus ++ esd), &.{}));
    try testing.expectEqual(0, try violations(a, "Ant.i", &(diode ++ p_plus ++ [_]Rect{.{ "pwell_block", -500, -500, 1500, 1500 }}), &.{}));
    try testing.expectEqual(0, try violations(a, "Ant.i", &diode, &.{}));
}

test "Ant.g holds a protection diode to 0.16 um2" {
    // Oracle: spec example: IHP SG13G2 Layout Rules 7.1 Ant.g, a diode
    // Activ under recog_diode of at least 0.16 um2: 300 nm square is
    // 0.09 um2, 400 nm square exactly 0.16 um2, 500 nm square 0.25 um2.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const marker: Rect = .{ "recog_diode", -100, -100, 600, 600 };
    try testing.expectEqual(1, try violations(a, "Ant.g", &.{ .{ "activ", 0, 0, 300, 300 }, marker }, &.{}));
    try testing.expectEqual(0, try violations(a, "Ant.g", &.{ .{ "activ", 0, 0, 400, 400 }, marker }, &.{}));
    try testing.expectEqual(0, try violations(a, "Ant.g", &.{ .{ "activ", 0, 0, 500, 500 }, marker }, &.{}));
}

test "n-wells over one drawn nBuLay are one net, and generated nBuLay joins none" {
    // Oracle: spec example: [LR] 5.1 NW.b1 holds 1.80 um between wells on two
    // nets, and nBuLay is n-type, so a drawn one under two wells makes them one
    // net (ihp-sg13g2.drc connects nbulay_drw to nwell_drw). [LR] 4.2 generates
    // nBuLay within each well 3 um wide or more: wells apart keep their nets.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const wells = [_]Rect{ .{ "nwell", 0, 0, 4000, 4000 }, .{ "nwell", 5000, 0, 9000, 4000 } };
    try testing.expectEqual(1, try violations(a, "NW.b1", &wells, &.{}));
    try testing.expectEqual(0, try violations(a, "NW.b1", &(wells ++ [_]Rect{.{ "nbulay", 500, 500, 8500, 3500 }}), &.{}));
    try testing.expectEqual(1, try violations(a, "NW.b1", &(wells ++ [_]Rect{.{ "nbulay", 500, 500, 3500, 3500 }}), &.{}));
}

test "a tie IHP's LVS reads as an ntap1 still joins its well for DRC" {
    // Oracle: 5_3_nbulay.drc holds NBL.c, 3.20 um, between nBuLay on different
    // nets, and ihp-sg13g2.drc joins every N+ tie to its well whatever its
    // text. tap_derivations.lvs reads the tie of a well labelled "well" as the
    // device ntap1. Two such wells 2.5 um apart, on one metal and on two.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const wells = [_]Rect{
        .{ "nwell", 0, 0, 4000, 4000 },       .{ "nbulay", 0, 0, 4000, 4000 },
        .{ "activ", 1500, 1500, 2500, 2500 }, .{ "cont", 1920, 1920, 2080, 2080 },
        .{ "nwell", 6500, 0, 10500, 4000 },   .{ "nbulay", 6500, 0, 10500, 4000 },
        .{ "activ", 8000, 1500, 9000, 2500 }, .{ "cont", 8420, 1920, 8580, 2080 },
    };
    const joined = wells ++ [_]Rect{.{ "metal1", 1800, 1800, 8700, 2200 }};
    const apart = wells ++ [_]Rect{ .{ "metal1", 1800, 1800, 2200, 2200 }, .{ "metal1", 8300, 1800, 8700, 2200 } };
    for ([_][]const Text{ &.{}, &.{ .{ "text", 500, 500, "well" }, .{ "text", 7000, 500, "well" } } }) |texts| {
        try testing.expectEqual(0, try violations(a, "NBL.c", &joined, texts));
        try testing.expectEqual(1, try violations(a, "NBL.c", &apart, texts));
    }
}
