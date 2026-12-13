//! `forbidden_spacing` with wire spans and a preferred direction (DRC-033,
//! D17, issue #4): `LEF58_TWOWIRESFORBIDDENSPACING`'s `MINSPANLENGTH`,
//! `MAXSPANLENGTH` and `EXACTSPANLENGTH` on a layer with a preferred
//! direction. Held to hand-worked cases under the grid symmetries the
//! rule keeps, the deck's row, and a brute-force reference over random
//! rectangles. The reference reads the definition of
//! docs/src/reference/drc/spacing.md (DRC-033) on rectangles directly:
//! two rectangles overlapping along one axis by more than the run face
//! across the gap on the other; a wire's span is its extent across that
//! gap; the pair is held when one span meets the minimum and the other
//! the maximum, either way round. It shares no code with the kernel.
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
const ForbiddenSpacing = drc.rows.ForbiddenSpacing;
const Found = pairs.Found;
const Rng = testgen.Rng;

/// The row head: gaps 100 to 150 forbidden over runs longer than 200.
const head = "rule f forbidden_space(met1; min: 100nm, max: 150nm, prl: 200nm, ";

// ---- private ----

/// The row with spans `a` (at least) and `b` (at most), each exact when
/// flagged, along `along`.
fn row(arena: std.mem.Allocator, a: i64, a_exact: bool, b: i64, b_exact: bool, along: []const u8) ![]const u8 {
    return common.oneLayerDeck(arena, try std.fmt.allocPrint(arena, head ++ "span: (min: {d}nm, min_exact: {s}, max: {d}nm, max_exact: {s}), along: {s})\n", .{ a, bool_(a_exact), b, bool_(b_exact), along }));
}

/// Two wires along x, 1000 long, `wa` and `wb` wide, 120 apart.
fn twoWires(wa: i64, wb: i64) !common.Layout {
    return common.met1(&.{ .{ 0, 0, 1000, wa }, .{ 0, wa + 120, 1000, wa + 120 + wb } });
}

/// The brute-force reference of the module doc, one finding per pair.
fn reference(boxes: []const [4]i64, rule: ForbiddenSpacing) ![]Found {
    var out: std.ArrayList(Found) = .empty;
    errdefer out.deinit(gpa);
    for (boxes, 0..) |p, i| for (boxes, 0..) |q, j| {
        if (i >= j) continue;
        // axis 0: a gap across y between wires along x; axis 1: across x.
        for ([2]u1{ 0, 1 }) |axis| {
            const along: drc.rows.Along = if (axis == 0) .horizontal else .vertical;
            if (rule.along != .both and rule.along != along) continue;
            const u: usize = if (axis == 0) 0 else 1; // the run's axis
            const v: usize = 1 - u; // the gap's axis
            const run = @min(p[u + 2], q[u + 2]) - @max(p[u], q[u]);
            const gap = @max(q[v] - p[v + 2], p[v] - q[v + 2]);
            if (run <= rule.prl or gap < rule.min or gap > rule.max) continue;
            if (rule.span) |sp| {
                const sa = p[v + 2] - p[v];
                const sb = q[v + 2] - q[v];
                if (!(admits(sp, sa, sb) or admits(sp, sb, sa))) continue;
            }
            try out.append(gpa, .{ .a = @intCast(i), .b = @intCast(j), .measured = gap, .limit = rule.max + 1 });
        }
    };
    pairs.firstPerPair(&out);
    return out.toOwnedSlice(gpa);
}

fn bool_(b: bool) []const u8 {
    return if (b) "true" else "false";
}

fn admits(sp: drc.rows.SpanPair, wide: i64, narrow: i64) bool {
    const w = if (sp.min_exact) wide == sp.min else wide >= sp.min;
    const n = if (sp.max_exact) narrow == sp.max else narrow <= sp.max;
    return w and n;
}

// ---- tests ----

test "one wire at least MINSPANLENGTH and the other at most MAXSPANLENGTH" {
    // Oracle: hand-worked from the definition (docs DRC-033), matching
    // OpenROAD TritonRoute's verdicts on the same widths. Two wires 120
    // apart over a 1000 run; spans at least 200 and at most 100. (300, 80)
    // and (80, 300) are held either way round; the bounds are inclusive:
    // (200, 100) is held; (150, 80) has no wide wire, (300, 120) no narrow
    // one. A held pair measures 120 against 151, midway across the gap.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const d = try row(arena.allocator(), 200, false, 100, false, "none");
    for ([_]struct { i64, i64, bool }{ .{ 300, 80, true }, .{ 80, 300, true }, .{ 200, 100, true }, .{ 150, 80, false }, .{ 300, 120, false } }) |cs| {
        const want = common.opt(cs[2], F.length(120).limitOf(.length(151)).atHalf(1000, 2 * cs[0] + 120));
        try common.everywhere("span", d, try twoWires(cs[0], cs[1]), "f", want);
    }
}

test "EXACTSPANLENGTH holds only that span" {
    // Oracle: hand-worked, as TritonRoute reads EXACTSPANLENGTH (equal).
    // Spans exactly 200 and exactly 100: (200, 100) held; (300, 100) and
    // (200, 80) not.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const d = try row(arena.allocator(), 200, true, 100, true, "none");
    for ([_]struct { i64, i64, bool }{ .{ 200, 100, true }, .{ 300, 100, false }, .{ 200, 80, false } }) |cs| {
        try common.everywhere("exact", d, try twoWires(cs[0], cs[1]), "f", common.opt(cs[2], F.length(120)));
    }
}

test "a span is the wire's own width behind the facing stretch" {
    // Oracle: hand-worked. One figure: a 300-tall block (x 0..500) and an
    // 80-wide wire on from it (x 500..1500), tops level at y = 300. A wire
    // 300 wide 120 above it over x 600..1400 faces the narrow part: spans
    // 80 and 300, held. Over x 0..400 it faces the block: spans 300 and
    // 300, no narrow wire, clean.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const d = try row(arena.allocator(), 200, false, 100, false, "none");
    const base = [_][4]i64{ .{ 0, 0, 500, 300 }, .{ 500, 220, 1500, 300 } };
    try common.everywhere("narrow_part", d, try common.met1(&(base ++ [_][4]i64{.{ 600, 420, 1400, 720 }})), "f", common.opt(true, F.length(120).atHalf(2000, 720)));
    try common.everywhere("block", d, try common.met1(&(base ++ [_][4]i64{.{ 0, 420, 400, 720 }})), "f", common.opt(false, F.any()));
}

test "a preferred direction holds only wires along it" {
    // Oracle: hand-worked, as TritonRoute holds only wires along the
    // layer's preferred direction. Two wires along x (300 and 80 wide, 120
    // apart) are held on a horizontal layer and not on a vertical one; the
    // same wires turned along y the other way round. Tied to the axes: no
    // quarter turns.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const flat = [_][4]i64{ .{ 0, 0, 1000, 300 }, .{ 0, 420, 1000, 500 } };
    const tall = [_][4]i64{ .{ 0, 0, 300, 1000 }, .{ 420, 0, 500, 1000 } };
    try common.axes("h.flat", try row(a, 200, false, 100, false, "horizontal"), try common.met1(&flat), "f", common.opt(true, F.length(120)));
    try common.axes("h.tall", try row(a, 200, false, 100, false, "horizontal"), try common.met1(&tall), "f", common.opt(false, F.any()));
    try common.axes("v.flat", try row(a, 200, false, 100, false, "vertical"), try common.met1(&flat), "f", common.opt(false, F.any()));
    try common.axes("v.tall", try row(a, 200, false, 100, false, "vertical"), try common.met1(&tall), "f", common.opt(true, F.length(120)));
}

test "random rectangles: every finding equals the brute-force reference" {
    // Oracle: the module doc's brute-force reference, pair by pair over
    // random layouts of 16 rectangles that neither touch nor overlap,
    // under four rules: no spans, spans as bounds, exact spans, and a
    // horizontal preferred direction.
    var rng = Rng.init(0xD17);
    const sp: drc.rows.SpanPair = .{ .min = 150, .min_exact = false, .max = 120, .max_exact = false };
    const rules = [_]ForbiddenSpacing{
        .{ .layer = A, .min = 30, .max = 200, .prl = 50 },
        .{ .layer = A, .min = 30, .max = 200, .prl = 50, .span = sp },
        .{ .layer = A, .min = 30, .max = 200, .prl = 50, .span = .{ .min = 200, .min_exact = true, .max = 100, .max_exact = true } },
        .{ .layer = A, .min = 30, .max = 200, .prl = 50, .span = sp, .along = .horizontal },
    };
    var boxes: std.ArrayList([4]i64) = .empty;
    defer boxes.deinit(gpa);
    var flagged: [rules.len]usize = @splat(0);
    for (0..40) |_| {
        try pairs.randomBoxes(&rng, 16, .{ 60, 400 }, &boxes);
        // Round some sides to the exact spans so EXACTSPANLENGTH is met.
        for (boxes.items, 0..) |*b, k| if (k % 3 == 0) {
            b[3] = b[1] + @as(i64, if (k % 2 == 0) 200 else 100);
        };
        pairs.dropTouching(&boxes);
        for (rules, &flagged) |rule, *n| {
            const got = try pairs.findings(boxes.items, .{ .forbidden_spacing = rule });
            defer gpa.free(got);
            const want = try reference(boxes.items, rule);
            defer gpa.free(want);
            try testing.expectEqualSlices(Found, want, got);
            n.* += got.len;
        }
    }
    // Every rule flags pairs in these layouts.
    for (flagged) |n| try testing.expect(n > 0);
}

test "the deck reads spans and a direction and refuses a span of zero" {
    // Oracle: the kind's contract (docs DRC-033): the span group is all or
    // nothing, a span must be positive; without span or direction the row
    // is the plain range.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var strings: geom.StrTable = .empty;
    defer strings.deinit(gpa);
    var diag: check.deck.compile.Diag = .{};
    const grid = try geom.Grid.init(1000);
    var ok = try check.deck.compile.compile(gpa, a, try row(a, 200, true, 100, false, "vertical"), grid, &strings, &diag);
    defer ok.deinit(gpa);
    const r = ok.drc.get(0).forbidden_spacing;
    try testing.expectEqual(drc.rows.Along.vertical, r.along);
    try testing.expectEqual(drc.rows.SpanPair{ .min = 200, .min_exact = true, .max = 100, .max_exact = false }, r.span.?);
    var plain = try check.deck.compile.compile(gpa, a, try common.oneLayerDeck(a, "rule f forbidden_space(met1; min: 100nm, max: 150nm, prl: 200nm)\n"), grid, &strings, &diag);
    defer plain.deinit(gpa);
    try testing.expectEqual(drc.rows.Along.both, plain.drc.get(0).forbidden_spacing.along);
    try testing.expect(plain.drc.get(0).forbidden_spacing.span == null);
    try testing.expectError(error.BadTable, check.deck.compile.compile(gpa, a, try row(a, 0, false, 100, false, "none"), grid, &strings, &diag));
}
