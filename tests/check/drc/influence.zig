//! `influence_spacing` (DRC-028, D12, issue #2): LEF `SPACINGTABLE
//! INFLUENCE`, two shapes near a wide wire held to the row's spacing. Held
//! to hand-worked stubs and free shapes, the deck's row, and a brute-force
//! reference over random rectangles. The reference reads the definition
//! of docs/src/reference/drc/spacing.md (DRC-028) on rectangles directly:
//! a rectangle is wide for a row when both its sides reach the row's
//! width; two rectangles neither wide for the row face each other when
//! their projections overlap on one axis and they are apart on the other;
//! the box between them is within reach when it shares area with a wide
//! rectangle grown by the row's `within`; the pair needs the largest
//! space of a row that reaches it and that its gap is under. It shares no
//! code with the kernel.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const geom = @import("geom");
const check = @import("check");
const testgen = @import("testgen");
const common = @import("common.zig");
const gpa = common.gpa;
const A = common.a;
const drc = check.drc;
const Rule = drc.Rule;
const RuleSet = drc.RuleSet;
const InfluenceRow = drc.rows.InfluenceRow;
const Measurement = check.report.Measurement;
const LayoutBuilder = testgen.shapes.LayoutBuilder;
const Rng = testgen.Rng;

/// One row: a part 1500 wide reaches 500; shapes it reaches need 500.
const one_row = [4]?InfluenceRow{ .{ .width = 1500, .within = 500, .space = 500 }, null, null, null };
/// Two rows: 1500 reaching 500 needs 500, 3000 reaching 1000 needs 1000.
const two_rows = [4]?InfluenceRow{ .{ .width = 1500, .within = 500, .space = 500 }, .{ .width = 3000, .within = 1000, .space = 1000 }, null, null };
/// The random layouts' rows, small enough for 3000-wide layouts.
const random_rows = [4]?InfluenceRow{ .{ .width = 300, .within = 150, .space = 140 }, .{ .width = 600, .within = 250, .space = 220 }, null, null };

/// One finding: the two rectangles (lower first, by index; equal for
/// two parts of one figure), the gap and the space it needed.
const Found = struct { a: u32, b: u32, measured: i64, limit: i64 };

/// A 2000-wide wire along x from 0 to 10000.
const wire = [4]i64{ 0, 0, 10000, 2000 };

// ---- private ----

/// Runs the rule over `boxes` and returns its findings, sorted.
fn findings(boxes: []const [4]i64, table: [4]?InfluenceRow) ![]Found {
    var lb = LayoutBuilder.init(1);
    var handles: std.ArrayList(testgen.shapes.Handle) = .empty;
    defer handles.deinit(gpa);
    for (boxes) |r| try handles.append(gpa, try lb.rect(gpa, 0, r[0], r[1], r[2], r[3]));
    var built = try common.finish(&lb);
    defer built.deinit();
    var set: RuleSet = .{};
    defer set.deinit(gpa);
    try set.push(gpa, common.rule_id, .{ .influence_spacing = .{ .layer = A, .rows = table } }, .@"error");
    var sink: common.Sink = .{};
    defer sink.deinit();
    try drc.run(gpa, .cpu, null, &set, &built.store, null, &sink.out, &sink.runs);
    var out: std.ArrayList(Found) = .empty;
    errdefer out.deinit(gpa);
    for (0..sink.out.len()) |k| {
        const v = sink.out.get(@intCast(k));
        const ia = indexOf(&built, handles.items, v.shape_a);
        const ib = indexOf(&built, handles.items, v.shape_b);
        try out.append(gpa, .{ .a = @min(ia, ib), .b = @max(ia, ib), .measured = lengthOf(v.measured), .limit = lengthOf(v.limit) });
    }
    std.mem.sortUnstable(Found, out.items, {}, lessFound);
    return out.toOwnedSlice(gpa);
}

/// The gaps and spaces of `findings`, for layouts whose shapes merge.
fn gaps(boxes: []const [4]i64, table: [4]?InfluenceRow) ![][2]i64 {
    const got = try findings(boxes, table);
    defer gpa.free(got);
    const out = try gpa.alloc([2]i64, got.len);
    for (got, out) |f, *o| o.* = .{ f.measured, f.limit };
    return out;
}

/// The brute-force reference of the module doc, on rectangles that
/// neither touch nor overlap.
fn reference(boxes: []const [4]i64, table: [4]?InfluenceRow) ![]Found {
    var out: std.ArrayList(Found) = .empty;
    errdefer out.deinit(gpa);
    for (boxes, 0..) |p, i| for (boxes[i + 1 ..], i + 1..) |q, j| {
        const over_x = @min(p[2], q[2]) - @max(p[0], q[0]);
        const over_y = @min(p[3], q[3]) - @max(p[1], q[1]);
        // The box between them, and their gap; diagonal pairs do not face.
        var between: [4]i64 = undefined;
        var gap: i64 = undefined;
        if (over_y > 0 and over_x < 0) {
            gap = -over_x;
            between = .{ @min(p[2], q[2]), @max(p[1], q[1]), @max(p[0], q[0]), @min(p[3], q[3]) };
        } else if (over_x > 0 and over_y < 0) {
            gap = -over_y;
            between = .{ @max(p[0], q[0]), @min(p[3], q[3]), @min(p[2], q[2]), @max(p[1], q[1]) };
        } else continue;
        var need: i64 = 0;
        for (table) |maybe| {
            const row = maybe orelse break;
            if (isWide(p, row.width) or isWide(q, row.width) or gap >= row.space) continue;
            for (boxes) |w| {
                if (!isWide(w, row.width)) continue;
                const grown = [4]i64{ w[0] - row.within, w[1] - row.within, w[2] + row.within, w[3] + row.within };
                if (@min(between[2], grown[2]) > @max(between[0], grown[0]) and @min(between[3], grown[3]) > @max(between[1], grown[1])) need = @max(need, row.space);
            }
        }
        if (need > 0) try out.append(gpa, .{ .a = @intCast(i), .b = @intCast(j), .measured = gap, .limit = need });
    };
    std.mem.sortUnstable(Found, out.items, {}, lessFound);
    return out.toOwnedSlice(gpa);
}

fn isWide(r: [4]i64, width: i64) bool {
    return @min(r[2] - r[0], r[3] - r[1]) >= width;
}

fn indexOf(built: *const common.Built, handles: []const testgen.shapes.Handle, id: geom.PolyId) u32 {
    for (handles, 0..) |h, k| if (built.of(h) == id) return @intCast(k);
    unreachable;
}

fn lengthOf(m: Measurement) i64 {
    std.debug.assert(m.kind == .length);
    return @intCast(m.exact());
}

fn lessFound(_: void, x: Found, y: Found) bool {
    const kx = [4]i64{ x.a, x.b, x.measured, x.limit };
    const ky = [4]i64{ y.a, y.b, y.measured, y.limit };
    return std.mem.order(i64, &kx, &ky) == .lt;
}

// ---- tests ----

test "two stubs on a wide wire need the row's space" {
    // Oracle: hand-worked from the definition (module doc). Two 200-wide
    // stubs rise 1000 from a 2000-wide wire (wide: 2000 >= 1500), `g`
    // apart: the box between them sits on the wire, inside its reach, so
    // they need 500. On a 1000-wide wire nothing is wide and nothing holds.
    for ([_][2]i64{ .{ 400, 1 }, .{ 499, 1 }, .{ 500, 0 }, .{ 900, 0 } }) |cs| {
        const g = cs[0];
        const got = try gaps(&.{ wire, .{ 2000, 2000, 2200, 3000 }, .{ 2200 + g, 2000, 2400 + g, 3000 } }, one_row);
        defer gpa.free(got);
        if (cs[1] == 1) try testing.expectEqualSlices([2]i64, &.{.{ g, 500 }}, got) else try testing.expectEqual(@as(usize, 0), got.len);
    }
    const narrow = try gaps(&.{ .{ 0, 0, 10000, 1000 }, .{ 2000, 1000, 2200, 2000 }, .{ 2600, 1000, 2800, 2000 } }, one_row);
    defer gpa.free(narrow);
    try testing.expectEqual(@as(usize, 0), narrow.len);
}

test "free shapes count where the gap between them is within reach" {
    // Oracle: hand-worked. The wire's reach ends 500 above its top, at
    // y = 2500. Two free 200 x 1000 shapes 400 apart starting at y = 2400
    // put the box between them over 2400..2500, inside: one finding 400.
    // Starting at y = 2500 the box only touches the reach: none. A shape
    // 300 above the wire faces the wire's own side: none (the wire's
    // spacing is another rule's).
    const inside = try gaps(&.{ wire, .{ 2000, 2400, 2200, 3400 }, .{ 2600, 2400, 2800, 3400 } }, one_row);
    defer gpa.free(inside);
    try testing.expectEqualSlices([2]i64, &.{.{ 400, 500 }}, inside);
    const touching = try gaps(&.{ wire, .{ 2000, 2500, 2200, 3500 }, .{ 2600, 2500, 2800, 3500 } }, one_row);
    defer gpa.free(touching);
    try testing.expectEqual(@as(usize, 0), touching.len);
    const above = try gaps(&.{ wire, .{ 2000, 2300, 2200, 3300 } }, one_row);
    defer gpa.free(above);
    try testing.expectEqual(@as(usize, 0), above.len);
}

test "the widest row that reaches a pair sets its space" {
    // Oracle: hand-worked. Stubs 800 apart: on a 3000-wide plate both rows
    // reach them and 1000 holds; on the 2000 wire only the first row
    // (500) reaches, which 800 passes.
    const plate = try gaps(&.{ .{ 0, 0, 10000, 3000 }, .{ 2000, 3000, 2200, 4000 }, .{ 3000, 3000, 3200, 4000 } }, two_rows);
    defer gpa.free(plate);
    try testing.expectEqualSlices([2]i64, &.{.{ 800, 1000 }}, plate);
    const thinner = try gaps(&.{ wire, .{ 2000, 2000, 2200, 3000 }, .{ 3000, 2000, 3200, 3000 } }, two_rows);
    defer gpa.free(thinner);
    try testing.expectEqual(@as(usize, 0), thinner.len);
}

test "a gap equal to a row's space passes and one unit under fails, inside another row's reach" {
    // Oracle: the LEF text's definition: a violation is a gap strictly
    // less than SPACING. With two rows the facing search reaches the
    // larger space (1000), so a gap of exactly the first row's 500 between
    // stubs on the 2000 wire (only the first row reaches it) is examined
    // and must pass; 499 fails at 500.
    for ([_][2]i64{ .{ 499, 1 }, .{ 500, 0 }, .{ 501, 0 } }) |cs| {
        const g = cs[0];
        const got = try gaps(&.{ wire, .{ 2000, 2000, 2200, 3000 }, .{ 2200 + g, 2000, 2400 + g, 3000 } }, two_rows);
        defer gpa.free(got);
        if (cs[1] == 1) try testing.expectEqualSlices([2]i64, &.{.{ g, 500 }}, got) else try testing.expectEqual(@as(usize, 0), got.len);
    }
}

test "random rectangles: every finding equals the brute-force reference" {
    // Oracle: the module doc's brute-force reference, pair by pair over 60
    // random layouts of 14 rectangles that neither touch nor overlap.
    var rng = Rng.init(0xD12);
    var flagged: usize = 0;
    for (0..60) |_| {
        var boxes: std.ArrayList([4]i64) = .empty;
        defer boxes.deinit(gpa);
        var tries: u32 = 0;
        while (boxes.items.len < 14 and tries < 2000) : (tries += 1) {
            const w = rng.range(40, 800);
            const h = rng.range(40, 800);
            const x = rng.range(0, 3000 - w);
            const y = rng.range(0, 3000 - h);
            const r = [4]i64{ x, y, x + w, y + h };
            var free = true;
            for (boxes.items) |q| free = free and (r[2] < q[0] or q[2] < r[0] or r[3] < q[1] or q[3] < r[1]);
            if (free) try boxes.append(gpa, r);
        }
        const got = try findings(boxes.items, random_rows);
        defer gpa.free(got);
        const want = try reference(boxes.items, random_rows);
        defer gpa.free(want);
        try testing.expectEqualSlices(Found, want, got);
        flagged += got.len;
    }
    // The layouts exercise the rule: some pairs are flagged.
    try testing.expect(flagged > 10);
}

test "the deck states the rows and refuses widths that do not rise" {
    // Oracle: the kind's contract (docs/src/reference/drc/spacing.md,
    // DRC-028): one to four rows, widths rising strictly; a falling list
    // is refused at load.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var strings: geom.StrTable = .empty;
    defer strings.deinit(gpa);
    var diag: check.deck.compile.Diag = .{};
    const head = "grid 1nm\nlayer met1 = gds(68, 20)\nrule i influence_space(met1; ";
    var deck = try check.deck.compile.compile(gpa, arena.allocator(), head ++ "width: [1500nm, 3000nm], within: [500nm, 1000nm], space: [500nm, 1000nm])\n", try geom.Grid.init(1000), &strings, &diag);
    defer deck.deinit(gpa);
    const r = deck.drc.get(0).influence_spacing;
    try testing.expectEqualSlices(?InfluenceRow, &two_rows, &r.rows);
    try testing.expectError(error.BadTable, check.deck.compile.compile(gpa, arena.allocator(), head ++ "width: [3000nm, 1500nm], within: [500nm, 1000nm], space: [500nm, 1000nm])\n", try geom.Grid.init(1000), &strings, &diag));
}
