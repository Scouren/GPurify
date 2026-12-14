//! `on_track` (DRC-035, D19, issue #5): right-way wires centred on routing
//! tracks, LEF `PITCH` and `OFFSET`, `LEF58_PITCH`, DEF `TRACKS` and
//! `LEF58_RIGHTWAYONGRIDONLY`. Held to hand-worked cases, the deck's row,
//! and a brute-force reference over random rectangles. The reference
//! reads the definition of docs/src/reference/drc/spacing.md (DRC-035) on
//! rectangles directly: a rectangle longer along the preferred direction
//! than across it is a right-way wire; its centre line's distance to each
//! track, enumerated one by one, gives the nearest. It shares no code
//! with the kernel. Tracks are anchored at the origin, so the cases do not
//! move or mirror the layout.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const geom = @import("geom");
const check = @import("check");
const testgen = @import("testgen");
const common = @import("common.zig");
const pairs = @import("pairs.zig");
const gpa = common.gpa;
const A = common.a;
const F = common.Finding;
const drc = check.drc;
const OnTrack = drc.rows.OnTrack;
const Found = pairs.Found;
const Rng = testgen.Rng;

/// Horizontal tracks at y = 100 + 200 k.
const horizontal = "rule t on_track(met1, horizontal; pitch: 200nm, offset: 100nm, count: none)\n";

// ---- private ----

/// Runs `text` on `boxes` and checks its findings exactly, unmoved.
fn expect(name: []const u8, text: []const u8, boxes: []const [4]i64, findings: []const F) !void {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var l = try common.met1(boxes);
    defer l.deinit();
    try common.checkCase(name, try common.oneLayerDeck(arena.allocator(), text), &l, &.{.{ .id = "t", .findings = findings }});
}

/// The brute-force reference of the module doc.
fn reference(boxes: []const [4]i64, rule: OnTrack) ![]Found {
    var out: std.ArrayList(Found) = .empty;
    errdefer out.deinit(gpa);
    for (boxes, 0..) |b, i| {
        // along, then across the preferred direction.
        const along = if (rule.vertical) b[3] - b[1] else b[2] - b[0];
        const lo = if (rule.vertical) b[0] else b[1];
        const hi = if (rule.vertical) b[2] else b[3];
        if (along <= hi - lo) continue;
        var best: i64 = std.math.maxInt(i64);
        var k: i64 = 0;
        while (k < (rule.count orelse 1000)) : (k += 1) {
            const track = rule.offset + k * rule.pitch;
            best = @min(best, @as(i64, @intCast(@abs(lo + hi - 2 * track))));
        }
        if (best != 0) try out.append(gpa, .{ .a = @intCast(i), .b = @intCast(i), .measured = @divFloor(best + 1, 2), .limit = 0 });
    }
    std.mem.sortUnstable(Found, out.items, {}, pairs.lessFound);
    return out.toOwnedSlice(gpa);
}

// ---- tests ----

test "a right-way wire's centre line must lie on a track" {
    // Oracle: hand-worked from the definition (docs DRC-035). Tracks at
    // y = 100 + 200 k. A 50-wide wire along x centred on 100 or 300 is on
    // a track; at 105 it is 5 off; at 200, midway, 100 off; 51 wide from
    // 75, its centre 100.5 is half a unit off (reported 1). The marker is
    // the wire's centre.
    try expect("on.100", horizontal, &.{.{ 0, 75, 1000, 125 }}, &.{});
    try expect("on.300", horizontal, &.{.{ 0, 275, 1000, 325 }}, &.{});
    try expect("off.5", horizontal, &.{.{ 0, 80, 1000, 130 }}, &.{F.length(5).limitOf(.length(0)).atPoint(500, 105)});
    try expect("off.100", horizontal, &.{.{ 0, 175, 1000, 225 }}, &.{F.length(100)});
    try expect("off.half", horizontal, &.{.{ 0, 75, 1000, 126 }}, &.{F.length(1)});
}

test "only right-way wires are held" {
    // Oracle: hand-worked. On a horizontal layer a wire along y and a
    // square, both off every track, are not wires along the direction:
    // nothing, and nothing examined.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var l = try common.met1(&.{ .{ 0, 0, 50, 1000 }, .{ 500, 150, 560, 210 } });
    defer l.deinit();
    var r = try common.run(try common.oneLayerDeck(arena.allocator(), horizontal), &l);
    defer r.deinit();
    try testing.expectEqual(@as(usize, 0), r.row("t").findings.len);
    try testing.expectEqual(@as(u64, 0), r.row("t").examined);
}

test "a vertical layer's tracks run along y" {
    // Oracle: hand-worked. Tracks at x = 100 + 200 k; a wire along y
    // centred on x = 105 is 5 off, marked at its centre (105, 500); one on
    // x = 300 holds; the same wire along x is not right-way.
    const vertical = "rule t on_track(met1, vertical; pitch: 200nm, offset: 100nm, count: none)\n";
    try expect("v.off", vertical, &.{.{ 80, 0, 130, 1000 }}, &.{F.length(5).atPoint(105, 500)});
    try expect("v.on", vertical, &.{.{ 275, 0, 325, 1000 }}, &.{});
    try expect("v.across", vertical, &.{.{ 0, 80, 1000, 130 }}, &.{});
}

test "DEF TRACKS: a count ends the tracks" {
    // Oracle: hand-worked, DEF `TRACKS Y 100 DO 2 STEP 200`: tracks at 100
    // and 300 only. A wire centred on 500 is 200 from the last track; on
    // -100, 200 from the first.
    const two = "rule t on_track(met1, horizontal; pitch: 200nm, offset: 100nm, count: 2)\n";
    try expect("count.500", two, &.{.{ 0, 475, 1000, 525 }}, &.{F.length(200)});
    try expect("count.-100", two, &.{.{ 0, -125, 1000, -75 }}, &.{F.length(200)});
    try expect("count.300", two, &.{.{ 0, 275, 1000, 325 }}, &.{});
    try expect("open.500", horizontal, &.{.{ 0, 475, 1000, 525 }}, &.{});
}

test "a wire is a piece of constant cross-section" {
    // Oracle: hand-worked. One figure: a wire along x (y 80..130, centre
    // 105) with a stub up from its right end (x 950..1000 to y 1000): the
    // stub's column is not a wire along x; the wire, 950 long, is 5 off,
    // marked at (475, 105). A wire whose right half is 100 wide (y
    // 50..150, centre 100) and left half 50 wide (y 80..130, centre 105):
    // two wires, the narrow one 5 off at (250, 105).
    try expect("stub", horizontal, &.{ .{ 0, 80, 1000, 130 }, .{ 950, 80, 1000, 1000 } }, &.{F.length(5).atPoint(475, 105)});
    try expect("jog", horizontal, &.{ .{ 0, 80, 500, 130 }, .{ 500, 50, 1000, 150 } }, &.{F.length(5).atPoint(250, 105)});
}

test "random rectangles: every finding equals the brute-force reference" {
    // Oracle: the module doc's brute-force reference over random layouts
    // of 16 rectangles that neither touch nor overlap, under a horizontal
    // and a vertical lattice, open and counted.
    var rng = Rng.init(0xD19);
    const rules = [_]OnTrack{
        .{ .layer = A, .vertical = false, .pitch = 40, .offset = 20, .count = null },
        .{ .layer = A, .vertical = true, .pitch = 30, .offset = -7, .count = null },
        .{ .layer = A, .vertical = false, .pitch = 50, .offset = 300, .count = 20 },
    };
    var boxes: std.ArrayList([4]i64) = .empty;
    defer boxes.deinit(gpa);
    var flagged: usize = 0;
    var clean: usize = 0;
    for (0..40) |_| {
        try pairs.randomBoxes(&rng, 16, .{ 20, 600 }, &boxes);
        for (rules) |rule| {
            const got = try pairs.findings(boxes.items, .{ .on_track = rule });
            defer gpa.free(got);
            const want = try reference(boxes.items, rule);
            defer gpa.free(want);
            try testing.expectEqualSlices(Found, want, got);
            flagged += got.len;
            clean += boxes.items.len - got.len;
        }
    }
    try testing.expect(flagged > 40 and clean > 40);
}

test "the deck reads the lattice and refuses CHECKMASK by name" {
    // Oracle: the kind's contract (docs DRC-035): CHECKMASK needs mask
    // colours (NeedsMasks); a pitch must be positive.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var strings: geom.StrTable = .empty;
    defer strings.deinit(gpa);
    var diag: check.deck.compile.Diag = .{};
    const grid = try geom.Grid.init(1000);
    var ok = try check.deck.compile.compile(gpa, a, try common.oneLayerDeck(a, "rule t on_track(met1, vertical; pitch: 200nm, offset: -40nm, count: 7, check_mask: false)\n"), grid, &strings, &diag);
    defer ok.deinit(gpa);
    try testing.expectEqual(OnTrack{ .layer = ok.drc.get(0).on_track.layer, .vertical = true, .pitch = 200, .offset = -40, .count = 7 }, ok.drc.get(0).on_track);
    try testing.expectError(error.NeedsMasks, check.deck.compile.compile(gpa, a, try common.oneLayerDeck(a, "rule t on_track(met1, vertical; pitch: 200nm, offset: 0nm, count: none, check_mask: true)\n"), grid, &strings, &diag));
    if (check.deck.compile.compile(gpa, a, try common.oneLayerDeck(a, "rule t on_track(met1, vertical; pitch: 0nm, offset: 0nm, count: none)\n"), grid, &strings, &diag)) |held| {
        var zero = held;
        zero.deinit(gpa);
        return error.TestUnexpectedResult;
    } else |_| {}
}
