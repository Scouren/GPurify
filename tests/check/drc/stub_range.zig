//! `attached_wide_spacing` with a stub range (DRC-028, D12, issue #2): LEF
//! `SPACING minSpacing RANGE minWidth maxWidth INFLUENCE value RANGE
//! stubMinWidth stubMaxWidth`. Held to the LEF/DEF 5.8 INFLUENCE example
//! with a stub range added, its boundaries one unit either side, the
//! deck's row, and a brute-force reference over random stubs.
//!
//! The reference reads the definition of docs/src/reference/drc/spacing.md
//! (DRC-028) on a wire and perpendicular stubs directly: the wire is the
//! wide part; a stub of width `w` lies in one maximal rectangle, its own
//! column down through the wire, whose narrow side is `w`; it is held over
//! its first `attached` above the wire when `w` is in the range (both ends
//! included), and not at all otherwise (the wire's own pair measures its
//! base); each held piece is measured to each free rectangle by the Euclidean distance
//! between the two boxes. It shares no code with the kernel.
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
const RuleSet = drc.RuleSet;
const Measurement = check.report.Measurement;
const LayoutBuilder = testgen.shapes.LayoutBuilder;
const Rng = testgen.Rng;

/// One finding: the two rectangles (lower index first), the gap (floored)
/// and the limit.
const Found = struct { a: u32, b: u32, measured: i64, limit: i64 };

/// The LEF example's wire (2.01 µm wide) and its 0.2 µm stub, 2 µm long.
const wire = [4]i64{ 0, 0, 10_000, 2_010 };
const stub = [4]i64{ 5_000, 2_010, 5_200, 4_010 };

// ---- private ----

/// Runs `wide_space(width, attached, stub) >= limit` over `boxes`.
fn findings(boxes: []const [4]i64, width: i64, attached: i64, range: ?[2]i64, limit: i64) ![]Found {
    var lb = LayoutBuilder.init(1);
    var handles: std.ArrayList(testgen.shapes.Handle) = .empty;
    defer handles.deinit(gpa);
    for (boxes) |r| try handles.append(gpa, try lb.rect(gpa, 0, r[0], r[1], r[2], r[3]));
    var built = try common.finish(&lb);
    defer built.deinit();
    var set: RuleSet = .{};
    defer set.deinit(gpa);
    try set.push(gpa, common.rule_id, .{ .attached_wide_spacing = .{ .layer = A, .width_threshold = width, .attached = attached, .limit = limit, .stub = range } }, .@"error");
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

/// The LEF example with a line `g` right of the stub, from y = 2510.
fn example(g: i64, range: ?[2]i64) ![]Found {
    return findings(&.{ wire, stub, .{ 5_200 + g, 2_510, 5_400 + g, 4_000 } }, 2_010, 1_000, range, 500);
}

/// The reference (module doc): `boxes[0]` the wire, `boxes[1..stubs + 1]`
/// stubs standing on its top, the rest free rectangles.
fn reference(boxes: []const [4]i64, stubs: usize, attached: i64, range: [2]i64, limit: i64) ![]Found {
    var out: std.ArrayList(Found) = .empty;
    errdefer out.deinit(gpa);
    const w = boxes[0];
    for (boxes[0 .. stubs + 1], 0..) |p, i| {
        // The held piece of rectangle i: the wire whole; a stub's first
        // `attached` when its width is in range, else none.
        const width = p[2] - p[0];
        const held: [4]i64 = if (i == 0) w else .{ p[0], p[1], p[2], @min(p[3], w[3] + attached) };
        if (i > 0 and (width < range[0] or width > range[1])) continue;
        for (boxes[stubs + 1 ..], stubs + 1..) |q, j| {
            const best = gap2(held, q);
            if (best < @as(i128, limit) * limit) try out.append(gpa, .{ .a = @intCast(i), .b = @intCast(j), .measured = @intCast(std.math.sqrt(@as(u128, @intCast(best)))), .limit = limit });
        }
    }
    std.mem.sortUnstable(Found, out.items, {}, lessFound);
    return out.toOwnedSlice(gpa);
}

/// Squared Euclidean distance between two closed boxes.
fn gap2(p: [4]i64, q: [4]i64) i128 {
    const dx: i128 = @max(0, @max(q[0] - p[2], p[0] - q[2]));
    const dy: i128 = @max(0, @max(q[1] - p[3], p[1] - q[3]));
    return dx * dx + dy * dy;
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

/// Whether `r` stays at least 1 apart from every one of `boxes`.
fn apart(r: [4]i64, boxes: []const [4]i64) bool {
    for (boxes) |q| if (!(r[2] < q[0] or q[2] < r[0] or r[3] < q[1] or q[3] < r[1])) return false;
    return true;
}

// ---- tests ----

test "the LEF influence example holds a stub whose width is in the range, both ends included" {
    // Oracle: LEF/DEF 5.8, "Using Spacing Rules": `SPACING 0.5 RANGE 2.01
    // 2000.0 INFLUENCE 1.000`, "Stub wires <= 1.0 um from wide wires >=
    // 2.01 require 0.5 um spacing", and `INFLUENCE .. RANGE stubMinWidth
    // stubMaxWidth`, a range of stub widths (inclusive, as LEF's RANGE
    // reads). The 0.2 µm stub with a line 0.45 µm beside its first micron:
    // flagged at 450 while 200 is in the range ([100, 200], [200, 300]),
    // clean once the range stops one unit short ([100, 199], [201, 300]);
    // the wire itself is 500 below the line, not under 500.
    for ([_]struct { ?[2]i64, bool }{ .{ null, true }, .{ .{ 100, 200 }, true }, .{ .{ 200, 300 }, true }, .{ .{ 100, 199 }, false }, .{ .{ 201, 300 }, false } }) |cs| {
        const got = try example(450, cs[0]);
        defer gpa.free(got);
        if (cs[1]) try testing.expectEqualSlices(Found, &.{.{ .a = 1, .b = 2, .measured = 450, .limit = 500 }}, got) else try testing.expectEqual(@as(usize, 0), got.len);
    }
}

test "a stub in range passes at the spacing and fails one unit under" {
    // Oracle: the LEF text's definition: a violation is a spacing strictly
    // less than minSpacing. The line 500 beside the held stub passes; 499
    // fails, measured 499.
    const at = try example(500, .{ 100, 200 });
    defer gpa.free(at);
    try testing.expectEqual(@as(usize, 0), at.len);
    const under = try example(499, .{ 100, 200 });
    defer gpa.free(under);
    try testing.expectEqualSlices(Found, &.{.{ .a = 1, .b = 2, .measured = 499, .limit = 500 }}, under);
}

test "random stubs: every finding equals the brute-force reference" {
    // Oracle: the module doc's brute-force reference over 80 random wires
    // with up to 6 stubs and 8 free rectangles, stub ranges drawn at random.
    var rng = Rng.init(0x5D12);
    var flagged: usize = 0;
    var out_of_range: usize = 0;
    for (0..80) |_| {
        var boxes: std.ArrayList([4]i64) = .empty;
        defer boxes.deinit(gpa);
        try boxes.append(gpa, .{ 0, 0, 6000, 1000 });
        var stubs: usize = 0;
        var tries: u32 = 0;
        while (stubs < 6 and tries < 200) : (tries += 1) {
            const sw = rng.range(40, 600);
            const x = rng.range(0, 6000 - sw);
            const r = [4]i64{ x, 1000, x + sw, 1000 + rng.range(100, 1500) };
            // Stubs stay 50 apart: each its own column.
            if (!apart(.{ r[0] - 49, r[1] + 1, r[2] + 49, r[3] }, boxes.items[1..])) continue;
            try boxes.append(gpa, r);
            stubs += 1;
        }
        tries = 0;
        while (boxes.items.len < stubs + 9 and tries < 2000) : (tries += 1) {
            const fw = rng.range(40, 600);
            const fh = rng.range(40, 600);
            const x = rng.range(-1000, 7000 - fw);
            const y = rng.range(-1000, 3000 - fh);
            const r = [4]i64{ x, y, x + fw, y + fh };
            if (apart(r, boxes.items)) try boxes.append(gpa, r);
        }
        const lo = rng.range(0, 400);
        const range = [2]i64{ lo, lo + rng.range(0, 300) };
        const got = try findings(boxes.items, 1000, 400, range, 300);
        defer gpa.free(got);
        const want = try reference(boxes.items, stubs, 400, range, 300);
        defer gpa.free(want);
        try testing.expectEqualSlices(Found, want, got);
        flagged += got.len;
        for (boxes.items[1 .. stubs + 1]) |s| {
            if (s[2] - s[0] < range[0] or s[2] - s[0] > range[1]) out_of_range += 1;
        }
    }
    // The layouts exercise the rule: pairs flagged, stubs out of range.
    try testing.expect(flagged > 40);
    try testing.expect(out_of_range > 40);
}

test "the deck states a stub range and refuses one that ends before it starts" {
    // Oracle: the kind's contract (docs/src/reference/drc/spacing.md,
    // DRC-028): `stub: (min, max)` read as given, min <= max; a falling
    // range is refused at load.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var strings: geom.StrTable = .empty;
    defer strings.deinit(gpa);
    var diag: check.deck.compile.Diag = .{};
    const head = "grid 1nm\nlayer met1 = gds(68, 20)\nrule w wide_space(met1; width: 2010nm, attached: 1000nm, ";
    var deck = try check.deck.compile.compile(gpa, arena.allocator(), head ++ "stub: (min: 100nm, max: 200nm)) >= 500nm\n", try geom.Grid.init(1000), &strings, &diag);
    defer deck.deinit(gpa);
    const r = deck.drc.get(0).attached_wide_spacing;
    try testing.expectEqual(@as(?[2]i64, .{ 100, 200 }), r.stub);
    try testing.expectError(error.BadTable, check.deck.compile.compile(gpa, arena.allocator(), head ++ "stub: (min: 300nm, max: 200nm)) >= 500nm\n", try geom.Grid.init(1000), &strings, &diag));
}
