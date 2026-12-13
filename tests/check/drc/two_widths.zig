//! `two_width_spacing_table` (DRC-027, D11): a negative run length, held to
//! hand-worked diagonal pairs and to a brute-force reference over random
//! rectangles. The reference reads the LEF text's definition directly: a
//! width applies to a rectangle strictly wider than it; a pair's run is
//! the overlap of the two rectangles' projections on the axis along which
//! they overlap, and, for a diagonal pair, minus the smaller of the two
//! axis gaps; a width with a run applies only where the pair's run exceeds
//! it; the pair needs the largest cell whose two widths apply and that its
//! Euclidean gap is under. It shares no code with the kernel.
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
const ClassTable = drc.tables.ClassTable;
const Measurement = check.report.Measurement;
const LayoutBuilder = testgen.shapes.LayoutBuilder;
const Rng = testgen.Rng;

const two_widths: Rule = .{ .two_width_spacing_table = .{ .layer = A, .table = 0 } };

/// Widths 0 and 250; the 250 width applies only where the run exceeds
/// -100, so a diagonal pair less than 100 out of line counts as running.
const diagonal: ClassTable = .{ .class = &.{ 0, 250 }, .prl = &.{ null, -100 }, .space = &.{ 150, 200, 200, 250 } };

/// Three widths with a negative and a positive run, for the random layouts.
const random_table: ClassTable = .{ .class = &.{ 0, 120, 300 }, .prl = &.{ null, -60, 40 }, .space = &.{ 100, 130, 180, 130, 160, 220, 180, 220, 260 } };

/// One finding as both sides state it: the two rectangles (lower first),
/// the floored gap and the cell.
const Found = struct { a: u32, b: u32, measured: i64, limit: i64 };

// ---- private ----

/// Runs the table over `boxes` and returns its findings, sorted, by
/// rectangle index.
fn findings(boxes: []const [4]i64, table: ClassTable) ![]Found {
    var lb = LayoutBuilder.init(1);
    var handles: std.ArrayList(testgen.shapes.Handle) = .empty;
    defer handles.deinit(gpa);
    for (boxes) |r| try handles.append(gpa, try lb.rect(gpa, 0, r[0], r[1], r[2], r[3]));
    var built = try common.finish(&lb);
    defer built.deinit();
    var set: RuleSet = .{};
    defer set.deinit(gpa);
    _ = try set.addClassTable(gpa, table);
    try set.push(gpa, common.rule_id, two_widths, .@"error");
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

/// The brute-force reference of the module doc.
fn reference(boxes: []const [4]i64, table: ClassTable) ![]Found {
    var out: std.ArrayList(Found) = .empty;
    errdefer out.deinit(gpa);
    const n = table.class.len;
    for (boxes, 0..) |p, i| for (boxes[i + 1 ..], i + 1..) |q, j| {
        const dx = @max(0, @max(q[0] - p[2], p[0] - q[2]));
        const dy = @max(0, @max(q[1] - p[3], p[1] - q[3]));
        const over_x = @min(p[2], q[2]) - @max(p[0], q[0]);
        const over_y = @min(p[3], q[3]) - @max(p[1], q[1]);
        const run = @max(over_x, over_y);
        const d2 = dx * dx + dy * dy;
        var worst: i64 = 0;
        for (0..n) |row| for (0..n) |col| {
            if (!applies(table, row, p, run) or !applies(table, col, q, run)) continue;
            const need = table.space[row * n + col];
            if (d2 < need * need) worst = @max(worst, need);
        };
        if (worst > 0) try out.append(gpa, .{ .a = @intCast(i), .b = @intCast(j), .measured = common.floorSqrt(d2), .limit = worst });
    };
    std.mem.sortUnstable(Found, out.items, {}, lessFound);
    return out.toOwnedSlice(gpa);
}

/// Whether width `class` applies to rectangle `r` of a pair running `run`.
fn applies(table: ClassTable, class: usize, r: [4]i64, run: i64) bool {
    if (@min(r[2] - r[0], r[3] - r[1]) <= table.class[class]) return class == 0;
    return if (table.prl[class]) |prl| run > prl else true;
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

test "a diagonal pair runs negatively by its smaller axis gap" {
    // Oracle: hand-worked. Two 300 wide plates offset 160 across and `dy`
    // along: the run is -min(160, dy). Under -100 exceeded (dy 50, 99) the
    // 250 cell holds them, gap floor(sqrt(160^2 + dy^2)) = 167, 188; at
    // dy 100 the run -100 does not exceed -100 and the 150 cell holds them,
    // which their 188 gap passes; at dy 120 likewise (200 apart: a run read
    // as 0 for every diagonal pair would hold it to 250 and fail it).
    for ([_][3]i64{ .{ 50, 167, 250 }, .{ 99, 188, 250 }, .{ 100, 0, 0 }, .{ 120, 0, 0 } }) |cs| {
        const got = try findings(&.{ .{ 0, 0, 300, 2000 }, .{ 460, 2000 + cs[0], 760, 4000 } }, diagonal);
        defer gpa.free(got);
        if (cs[2] == 0) {
            try testing.expectEqual(@as(usize, 0), got.len);
        } else {
            try testing.expectEqualSlices(Found, &.{.{ .a = 0, .b = 1, .measured = cs[1], .limit = cs[2] }}, got);
        }
    }
}

test "random rectangles: every finding equals the brute-force reference" {
    // Oracle: the module doc's brute-force reference, pair by pair over 40
    // random layouts of 12 rectangles; the finding lists must be equal.
    var rng = Rng.init(0xD11);
    for (0..40) |_| {
        var boxes: [12][4]i64 = undefined;
        var n: usize = 0;
        var tries: u32 = 0;
        while (n < boxes.len and tries < 10_000) : (tries += 1) {
            const w = rng.range(40, 400);
            const h = rng.range(40, 400);
            const x = rng.range(0, 2500);
            const y = rng.range(0, 2500);
            const box = [4]i64{ x, y, x + w, y + h };
            const free = for (boxes[0..n]) |o| {
                if (box[0] <= o[2] and o[0] <= box[2] and box[1] <= o[3] and o[1] <= box[3]) break false;
            } else true;
            if (!free) continue;
            boxes[n] = box;
            n += 1;
        }
        const got = try findings(boxes[0..n], random_table);
        defer gpa.free(got);
        const want = try reference(boxes[0..n], random_table);
        defer gpa.free(want);
        try testing.expectEqualSlices(Found, want, got);
    }
}

test "the deck takes a negative run and refuses runs that fall" {
    // Oracle: the kind's contract (docs/src/reference/drc/spacing.md,
    // DRC-027): runs start with none and never fall among those stated, a
    // negative run included; a falling list is refused at load.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var strings: geom.StrTable = .empty;
    defer strings.deinit(gpa);
    var diag: check.deck.compile.Diag = .{};
    const head = "grid 1nm\nlayer met1 = gds(68, 20)\nrule t two_width_table(met1; width: [0nm, 250nm, 400nm], ";
    var deck = try check.deck.compile.compile(gpa, arena.allocator(), head ++ "prl: [none, -100nm, 0nm], space: [[150nm, 200nm, 250nm], [200nm, 250nm, 300nm], [250nm, 300nm, 350nm]])\n", try geom.Grid.init(1000), &strings, &diag);
    defer deck.deinit(gpa);
    try testing.expectEqualSlices(?i64, &.{ null, -100, 0 }, deck.drc.classTable(0).prl);
    try testing.expectError(error.BadTable, check.deck.compile.compile(gpa, arena.allocator(), head ++ "prl: [none, 0nm, -100nm], space: [[150nm, 200nm, 250nm], [200nm, 250nm, 300nm], [250nm, 300nm, 350nm]])\n", try geom.Grid.init(1000), &strings, &diag));
}
