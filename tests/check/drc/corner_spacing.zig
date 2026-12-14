//! `corner_spacing` (DRC-032, D16, issue #3): `LEF58_CORNERSPACING`,
//! convex and concave corners held to their width's row. Held to
//! hand-worked cases under the eight grid symmetries, the deck's row, and
//! a brute-force reference over random rectangles. The reference reads
//! the definition of docs/src/reference/drc/spacing.md (DRC-032) on
//! rectangles directly: each corner of a rectangle looks out along its
//! diagonal; another rectangle is in its quadrant when it lies wholly on
//! the far side of both the corner's lines (touching them allowed); the
//! gaps are the rectangles' distances along x and along y; the corner's
//! row is the last whose width the rectangle's narrower side exceeds. It
//! shares no code with the kernel.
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
const RuleSet = drc.RuleSet;
const CornerRow = drc.rows.CornerRow;
const CornerSpacing = drc.rows.CornerSpacing;
const Measurement = check.report.Measurement;
const Rng = testgen.Rng;
const Found = pairs.Found;

/// The deck's row head on `met1`; each test states the rest.
const head = "rule c corner_space(met1; ";
/// Convex corners, one row of 50 both ways, no exceptions.
const plain = head ++ "corner: convex, width: [0nm], space: [50nm], space_y: none, corner_to_corner: false, except_eol: none, min_length: none, except_same: none)\n";

// ---- private ----

/// `plain`'s deck with `body` in place of its row.
fn deckOf(arena: std.mem.Allocator, body: []const u8) ![]const u8 {
    return common.oneLayerDeck(arena, body);
}

/// The brute-force reference of the module doc, on rectangles that neither
/// touch nor overlap: per pair, the smallest measured gap of any corner of
/// either one against the other, with the largest limit at that gap.
fn reference(boxes: []const [4]i64, rule: CornerSpacing) ![]Found {
    var out: std.ArrayList(Found) = .empty;
    errdefer out.deinit(gpa);
    for (boxes, 0..) |p, i| for (boxes, 0..) |q, j| {
        if (i == j) continue;
        // p's row: the last whose width p's narrower side exceeds.
        var need: ?CornerRow = null;
        for (rule.rows) |maybe| if (maybe) |row| {
            if (@min(p[2] - p[0], p[3] - p[1]) > row.width) need = row;
        };
        const row = need orelse continue;
        for ([2]i64{ -1, 1 }) |sx| for ([2]i64{ -1, 1 }) |sy| {
            const vx = if (sx > 0) p[2] else p[0];
            const vy = if (sy > 0) p[3] else p[1];
            // q wholly beyond both of the corner's lines.
            const dx = if (sx > 0) q[0] - vx else vx - q[2];
            const dy = if (sy > 0) q[1] - vy else vy - q[3];
            if (dx < 0 or dy < 0) continue;
            var got: [2]i64 = undefined;
            if (rule.corner_to_corner) {
                const d2 = dx * dx + dy * dy;
                if (d2 >= row.x * row.x) continue;
                got = .{ common.floorSqrt(d2), row.x };
            } else {
                if (dx >= row.x or dy >= row.y) continue;
                got = if (dx >= dy) .{ dx, row.x } else .{ dy, row.y };
            }
            try out.append(gpa, .{ .a = @intCast(@min(i, j)), .b = @intCast(@max(i, j)), .measured = got[0], .limit = got[1] });
        };
    };
    pairs.firstPerPair(&out);
    return out.toOwnedSlice(gpa);
}

// ---- tests ----

test "a convex corner holds a shape in its quadrant by the larger axis gap" {
    // Oracle: hand-worked from the definition (docs DRC-032). A 100 square
    // at the origin; a 100 square `(dx, dy)` past its upper right corner.
    // Held when both gaps are under 50, measuring the larger: (40, 40) 40,
    // (48, 10) 48; (50, 10) holds. Level with the corner's top (dy 0, no
    // run) is still a corner: (20, 0) measures 20. A run of 10 alongside
    // the corner's side, (20, -10), is side spacing: nothing.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const d = try deckOf(arena.allocator(), plain);
    const cases = [_]struct { [2]i64, ?i64 }{ .{ .{ 40, 40 }, 40 }, .{ .{ 48, 10 }, 48 }, .{ .{ 50, 10 }, null }, .{ .{ 20, 0 }, 20 }, .{ .{ 20, -10 }, null }, .{ .{ 10, 50 }, null } };
    for (cases) |cs| {
        const dx = cs[0][0];
        const dy = cs[0][1];
        const want = if (cs[1]) |m| common.opt(true, F.length(m).atHalf(200 + dx, 200 + dy)) else common.opt(false, F.any());
        try common.everywhere("convex", d, try common.met1(&.{ .{ 0, 0, 100, 100 }, .{ 100 + dx, 100 + dy, 200 + dx, 200 + dy } }), "c", want);
    }
}

test "CORNERTOCORNER measures the corners Euclidean" {
    // Oracle: hand-worked. (30, 30) is 42.4 apart (floored 42), under 50;
    // (30, 40) is exactly 50 and (40, 40) 56.6: both hold.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const d = try deckOf(arena.allocator(), head ++ "corner: convex, width: [0nm], space: [50nm], space_y: none, corner_to_corner: true, except_eol: none, min_length: none, except_same: none)\n");
    try common.everywhere("c2c.30", d, try common.met1(&.{ .{ 0, 0, 100, 100 }, .{ 130, 130, 230, 230 } }), "c", common.opt(true, F.length(42)));
    try common.everywhere("c2c.30_40", d, try common.met1(&.{ .{ 0, 0, 100, 100 }, .{ 130, 140, 230, 240 } }), "c", common.opt(false, F.any()));
    try common.everywhere("c2c.40", d, try common.met1(&.{ .{ 0, 0, 100, 100 }, .{ 140, 140, 240, 240 } }), "c", common.opt(false, F.any()));
}

test "the row is the last whose width the corner's shape exceeds" {
    // Oracle: hand-worked. Rows: width 0 needs 50, width 200 needs 100.
    // Two shapes 70 apart on both axes: two 100 squares hold (70 >= 50);
    // a 300 square and a 100 square do not (the wide one's corner needs
    // 100); a 200 square is not wider than 200 and holds; 201 does not.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const d = try deckOf(arena.allocator(), head ++ "corner: convex, width: [0nm, 200nm], space: [50nm, 100nm], space_y: none, corner_to_corner: false, except_eol: none, min_length: none, except_same: none)\n");
    for ([_]struct { i64, bool }{ .{ 100, false }, .{ 200, false }, .{ 201, true }, .{ 300, true } }) |cs| {
        const s = cs[0];
        const want = common.opt(cs[1], F.length(70).limitOf(.length(100)));
        try common.everywhere("width", d, try common.met1(&.{ .{ 0, 0, s, s }, .{ s + 70, s + 70, s + 170, s + 170 } }), "c", want);
    }
}

test "two spacings hold x and y separately" {
    // Oracle: hand-worked. One row, 50 across x and 30 across y: held when
    // dx < 50 and dy < 30, measuring the larger gap against its own axis's
    // spacing. (40, 20): 40 against 50. (20, 25): 25 against 30. (40, 30)
    // and (50, 10) hold. Axis-tied, so no quarter turns.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const d = try deckOf(arena.allocator(), head ++ "corner: convex, width: [0nm], space: [50nm], space_y: [30nm], corner_to_corner: false, except_eol: none, min_length: none, except_same: none)\n");
    const cases = [_]struct { [2]i64, ?[2]i64 }{ .{ .{ 40, 20 }, .{ 40, 50 } }, .{ .{ 20, 25 }, .{ 25, 30 } }, .{ .{ 40, 30 }, null }, .{ .{ 50, 10 }, null } };
    for (cases) |cs| {
        const dx = cs[0][0];
        const dy = cs[0][1];
        const want = if (cs[1]) |m| common.opt(true, F.length(m[0]).limitOf(.length(m[1]))) else common.opt(false, F.any());
        try common.axes("xy", d, try common.met1(&.{ .{ 0, 0, 100, 100 }, .{ 100 + dx, 100 + dy, 200 + dx, 200 + dy } }), "c", want);
    }
}

test "a concave corner holds a shape in its notch" {
    // Oracle: hand-worked. An L of two 100-wide arms 1000 long; its
    // concave corner at (100, 100) looks into the notch. A 100 square at
    // (130, 130) is 30 from it both ways: 30 under 50. The convex rule
    // does not see it (no convex corner faces it). With MINLENGTH 950 both
    // arms' inner edges (900) are too short: nothing.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const concave = try deckOf(a, head ++ "corner: concave, width: [0nm], space: [50nm], space_y: none, corner_to_corner: false, except_eol: none, min_length: none, except_same: none)\n");
    const long_edges = try deckOf(a, head ++ "corner: concave, width: [0nm], space: [50nm], space_y: none, corner_to_corner: false, except_eol: none, min_length: 950nm, except_same: none)\n");
    const short_edges = try deckOf(a, head ++ "corner: concave, width: [0nm], space: [50nm], space_y: none, corner_to_corner: false, except_eol: none, min_length: 900nm, except_same: none)\n");
    const l_and_square = [_][4]i64{ .{ 0, 0, 100, 1000 }, .{ 0, 0, 1000, 100 }, .{ 130, 130, 230, 230 } };
    try common.everywhere("concave", concave, try common.met1(&l_and_square), "c", common.opt(true, F.length(30).atHalf(230, 230)));
    try common.everywhere("convex_blind", try deckOf(a, plain), try common.met1(&.{ .{ 0, 0, 100, 1000 }, .{ 0, 0, 1000, 100 }, .{ 160, 160, 260, 260 } }), "c", common.opt(false, F.any()));
    try common.everywhere("min_length.950", long_edges, try common.met1(&l_and_square), "c", common.opt(false, F.any()));
    try common.everywhere("min_length.900", short_edges, try common.met1(&l_and_square), "c", common.opt(true, F.length(30)));
}

test "EXCEPTEOL exempts a line end's corners" {
    // Oracle: hand-worked. Two vertical wires 60 wide, one ending at
    // y = 1000, the other starting 30 past its upper right corner both
    // ways: their ends' corners face across 30. Each end (60 < 80, both
    // corners convex) is exempt with EXCEPTEOL 80; with 60 neither is (60
    // is not under 60) and the pair measures 30.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const wires = [_][4]i64{ .{ 0, 0, 60, 1000 }, .{ 90, 1030, 150, 2000 } };
    const eol80 = try deckOf(a, head ++ "corner: convex, width: [0nm], space: [50nm], space_y: none, corner_to_corner: false, except_eol: 80nm, min_length: none, except_same: none)\n");
    const eol60 = try deckOf(a, head ++ "corner: convex, width: [0nm], space: [50nm], space_y: none, corner_to_corner: false, except_eol: 60nm, min_length: none, except_same: none)\n");
    try common.everywhere("eol.80", eol80, try common.met1(&wires), "c", common.opt(false, F.any()));
    try common.everywhere("eol.60", eol60, try common.met1(&wires), "c", common.opt(true, F.length(30)));
}

test "same-metal corners are held unless EXCEPTSAMEMETAL or EXCEPTSAMENET" {
    // Oracle: hand-worked. One figure: a 100 square at the origin and one
    // 30 past its upper right corner both ways, joined by a path far
    // around (left, top, right, back in). The corners face across 30: one
    // finding by default, none with EXCEPTSAMEMETAL or EXCEPTSAMENET (one
    // figure is one net).
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const loop = [_][4]i64{ .{ 0, 0, 100, 100 }, .{ 0, 0, 20, 1000 }, .{ 0, 980, 500, 1000 }, .{ 480, 130, 500, 1000 }, .{ 130, 130, 500, 150 }, .{ 130, 130, 230, 230 } };
    const by_default = try deckOf(a, plain);
    try common.everywhere("same_metal", by_default, try common.met1(&loop), "c", common.opt(true, F.length(30)));
    for ([_][]const u8{ "metal", "net" }) |w| {
        const text = try std.fmt.allocPrint(a, "connect conductors [met1]\n" ++ head ++ "corner: convex, width: [0nm], space: [50nm], space_y: none, corner_to_corner: false, except_eol: none, min_length: none, except_same: {s})\n", .{w});
        try common.everywhere(w, try deckOf(a, text), try common.met1(&loop), "c", common.opt(false, F.any()));
    }
}

test "EXCEPTSAMENET skips two figures on one net and refuses without nets" {
    // Oracle: nets by construction. Two 100 squares 30 apart across their
    // corners, strapped through vias and met2 (one net: exempt) or not
    // (two nets: 30). With no connectivity the shapes are on no net: the
    // row is refused.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const row = head ++ "corner: convex, width: [0nm], space: [50nm], space_y: none, corner_to_corner: false, except_eol: none, min_length: none, except_same: net)\n";
    const d = try common.newDeck(a, &.{ "met1", "via1", "met2" }, "connect conductors [met1, met2]\nconnect touch_within_layer\nconnect via via1 [met1, met2]\n" ++ row);
    var strapped = try common.met1(&.{ .{ 0, 0, 100, 100 }, .{ 130, 130, 230, 230 } });
    defer strapped.deinit();
    try strapped.rects("via1", &.{ .{ 40, 40, 60, 60 }, .{ 170, 170, 190, 190 } });
    try strapped.rect("met2", 30, 30, 200, 200);
    try common.checkEverywhere("strapped", d, &strapped, &.{.{ .id = "c", .findings = &.{} }});
    var apart = try common.met1(&.{ .{ 0, 0, 100, 100 }, .{ 130, 130, 230, 230 } });
    defer apart.deinit();
    try common.checkEverywhere("apart", d, &apart, &.{.{ .id = "c", .findings = &.{F.length(30)} }});
    var r = try common.run(try deckOf(a, row), &apart);
    defer r.deinit();
    try testing.expectEqual(check.report.Outcome.refused, r.row("c").outcome);
}

test "random rectangles: every finding equals the brute-force reference" {
    // Oracle: the module doc's brute-force reference, pair by pair over
    // random layouts of 16 rectangles that neither touch nor overlap, under
    // three rules: one row, a width table with two spacings, Euclidean.
    var rng = Rng.init(0xD16);
    const rules = [_]CornerSpacing{
        .{ .layer = A, .concave = false, .corner_to_corner = false, .except_eol = null, .min_length = null, .except_same = .none, .rows = .{ .{ .width = 0, .x = 120, .y = 120 }, null, null, null } },
        .{ .layer = A, .concave = false, .corner_to_corner = false, .except_eol = null, .min_length = null, .except_same = .none, .rows = .{ .{ .width = 0, .x = 60, .y = 90 }, .{ .width = 150, .x = 140, .y = 110 }, .{ .width = 300, .x = 200, .y = 220 }, null } },
        .{ .layer = A, .concave = false, .corner_to_corner = true, .except_eol = null, .min_length = null, .except_same = .none, .rows = .{ .{ .width = 0, .x = 90, .y = 90 }, .{ .width = 200, .x = 160, .y = 160 }, null, null } },
    };
    var boxes: std.ArrayList([4]i64) = .empty;
    defer boxes.deinit(gpa);
    var flagged: usize = 0;
    for (0..40) |_| {
        try pairs.randomBoxes(&rng, 16, .{ 40, 400 }, &boxes);
        for (rules) |rule| {
            const got = try pairs.findings(boxes.items, .{ .corner_spacing = rule });
            defer gpa.free(got);
            const want = try reference(boxes.items, rule);
            defer gpa.free(want);
            try testing.expectEqualSlices(Found, want, got);
            flagged += got.len;
        }
    }
    // The layouts exercise the rule: many pairs are flagged.
    try testing.expect(flagged > 40);
}

test "the deck refuses SAMEMASK by name and tables out of order" {
    // Oracle: the kind's contract (docs DRC-032): SAMEMASK needs mask
    // colours (NeedsMasks); widths must rise; CORNERTOCORNER needs one
    // spacing per row; EXCEPTEOL is for convex corners only.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var strings: geom.StrTable = .empty;
    defer strings.deinit(gpa);
    var diag: check.deck.compile.Diag = .{};
    const grid = try geom.Grid.init(1000);
    const pre = "grid 1nm\nlayer met1 = gds(68, 20)\n" ++ head;
    var ok = try check.deck.compile.compile(gpa, arena.allocator(), pre ++ "corner: concave, width: [0nm, 200nm], space: [50nm, 100nm], space_y: [40nm, 90nm], corner_to_corner: false, except_eol: none, min_length: 30nm, except_same: metal, same_mask: false)\n", grid, &strings, &diag);
    defer ok.deinit(gpa);
    const r = ok.drc.get(0).corner_spacing;
    try testing.expect(r.concave);
    try testing.expectEqual(drc.rows.ExceptSame.metal, r.except_same);
    try testing.expectEqualSlices(?CornerRow, &.{ .{ .width = 0, .x = 50, .y = 40 }, .{ .width = 200, .x = 100, .y = 90 }, null, null }, &r.rows);
    const bad = [_]struct { []const u8, anyerror }{
        .{ "corner: convex, width: [0nm], space: [50nm], space_y: none, corner_to_corner: false, except_eol: none, min_length: none, except_same: none, same_mask: true)\n", error.NeedsMasks },
        .{ "corner: convex, width: [200nm, 0nm], space: [50nm, 100nm], space_y: none, corner_to_corner: false, except_eol: none, min_length: none, except_same: none)\n", error.BadTable },
        .{ "corner: convex, width: [0nm], space: [50nm], space_y: [40nm], corner_to_corner: true, except_eol: none, min_length: none, except_same: none)\n", error.BadTable },
        .{ "corner: concave, width: [0nm], space: [50nm], space_y: none, corner_to_corner: false, except_eol: 60nm, min_length: none, except_same: none)\n", error.BadTable },
    };
    for (bad) |b| {
        const text = try std.fmt.allocPrint(arena.allocator(), "{s}{s}", .{ pre, b[0] });
        try testing.expectError(b[1], check.deck.compile.compile(gpa, arena.allocator(), text, grid, &strings, &diag));
    }
}
