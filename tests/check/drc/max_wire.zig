//! `max_wire_spacing` (DRC-034, D18): every shape of a routing layer needs
//! another within a maximum spacing. No public rule states a value, so
//! the cases are hand-built, held under the eight grid symmetries, plus a
//! brute-force reference over random rectangles: each rectangle's
//! Euclidean box-to-box distance to every other one, the least of them,
//! rounded up. It shares no code with the kernel.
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
const Found = pairs.Found;
const Rng = testgen.Rng;

// ---- private ----

/// The deck with `max_wire_space(met1) <= limit`.
fn deckOf(arena: std.mem.Allocator, limit: i64) ![]const u8 {
    return common.oneLayerDeck(arena, try std.fmt.allocPrint(arena, "rule m max_wire_space(met1) <= {d}nm\n", .{limit}));
}

/// The brute-force reference of the module doc.
fn reference(boxes: []const [4]i64, limit: i64) ![]Found {
    var out: std.ArrayList(Found) = .empty;
    errdefer out.deinit(gpa);
    for (boxes, 0..) |p, i| {
        var best: ?i64 = null;
        for (boxes, 0..) |q, j| if (i != j) {
            const dx = @max(0, q[0] - p[2], p[0] - q[2]);
            const dy = @max(0, q[1] - p[3], p[1] - q[3]);
            const d2 = dx * dx + dy * dy;
            var root = common.floorSqrt(d2);
            if (root * root < d2) root += 1;
            best = if (best) |b| @min(b, root) else root;
        };
        if (best) |b| if (b > limit) try out.append(gpa, .{ .a = @intCast(i), .b = @intCast(i), .measured = b, .limit = limit });
    }
    std.mem.sortUnstable(Found, out.items, {}, pairs.lessFound);
    return out.toOwnedSlice(gpa);
}

// ---- tests ----

test "a wire with no other within the maximum spacing fails" {
    // Oracle: hand-worked. Three 100-wide wires: 200 apart, then 1600
    // apart. At 500 the far wire is lonely: 1600, at its centre (500,
    // 2050). At 200 the near pair holds (the limit included); at 199 all
    // three fail.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const wires = [_][4]i64{ .{ 0, 0, 1000, 100 }, .{ 0, 300, 1000, 400 }, .{ 0, 2000, 1000, 2100 } };
    const far = F.length(1600).limitOf(.length(500)).atPoint(500, 2050);
    try common.everywhere("500", try deckOf(a, 500), try common.met1(&wires), "m", common.opt(true, far));
    try common.everywhere("200", try deckOf(a, 200), try common.met1(&wires), "m", common.opt(true, F.length(1600)));
    try common.everywhere("199", try deckOf(a, 199), try common.met1(&wires), "m", &[_]F{ F.length(200), F.length(200), F.length(1600) });
}

test "the spacing is Euclidean, rounded up" {
    // Oracle: hand-worked. Two 100 squares 30 by 40 apart: 50 exactly,
    // held at 50 and not at 49 (each square fails); 30 by 41 apart is
    // 50.8, reported 51 against 50.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const at50 = [_][4]i64{ .{ 0, 0, 100, 100 }, .{ 130, 140, 230, 240 } };
    try common.everywhere("50", try deckOf(a, 50), try common.met1(&at50), "m", common.opt(false, F.any()));
    try common.everywhere("49", try deckOf(a, 49), try common.met1(&at50), "m", &[_]F{ F.length(50), F.length(50) });
    try common.everywhere("50.8", try deckOf(a, 50), try common.met1(&.{ .{ 0, 0, 100, 100 }, .{ 130, 141, 230, 241 } }), "m", &[_]F{ F.length(51), F.length(51) });
}

test "one figure is one wire, and a wire alone has no neighbour" {
    // Oracle: hand-worked. Two overlapping rectangles merge into one
    // figure: one finding, not two, a count of 0 neighbours against 1.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const alone = F{ .measured = .count(0), .limit = .count(1) };
    try common.everywhere("alone", try deckOf(arena.allocator(), 500), try common.met1(&.{ .{ 0, 0, 1000, 100 }, .{ 900, 0, 1000, 1000 } }), "m", common.opt(true, alone));
}

test "random rectangles: every finding equals the brute-force reference" {
    // Oracle: the module doc's brute-force reference over random layouts
    // of 16 rectangles that neither touch nor overlap.
    var rng = Rng.init(0xD18);
    var boxes: std.ArrayList([4]i64) = .empty;
    defer boxes.deinit(gpa);
    var flagged: usize = 0;
    for (0..40) |_| {
        try pairs.randomBoxes(&rng, 16, .{ 40, 300 }, &boxes);
        for ([_]i64{ 150, 400 }) |limit| {
            const got = try pairs.findings(boxes.items, .{ .max_wire_spacing = .{ .layer = A, .limit = limit } });
            defer gpa.free(got);
            const want = try reference(boxes.items, limit);
            defer gpa.free(want);
            try testing.expectEqualSlices(Found, want, got);
            flagged += got.len;
        }
    }
    try testing.expect(flagged > 20);
}

test "the deck reads the row and refuses a limit of zero" {
    // Oracle: the kind's contract (docs DRC-034): a positive limit.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var strings: geom.StrTable = .empty;
    defer strings.deinit(gpa);
    var diag: check.deck.compile.Diag = .{};
    const grid = try geom.Grid.init(1000);
    var ok = try check.deck.compile.compile(gpa, a, try deckOf(a, 2000), grid, &strings, &diag);
    defer ok.deinit(gpa);
    try testing.expectEqual(@as(i64, 2000), ok.drc.get(0).max_wire_spacing.limit);
    if (check.deck.compile.compile(gpa, a, try deckOf(a, 0), grid, &strings, &diag)) |held| {
        var zero = held;
        zero.deinit(gpa);
        return error.TestUnexpectedResult;
    } else |_| {}
}
