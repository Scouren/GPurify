//! Fixtures the brute-force reference tests share: one rule run straight
//! over rectangles, each its own figure, its findings as pairs of
//! rectangle indices; and random layouts of rectangles that neither touch
//! nor overlap.
//!
//! Contents:
//! - `pub const Found`, `pub fn lessFound(_: void, x: Found, y: Found) bool`
//! - `pub fn findings(boxes: []const [4]i64, rule: drc.Rule) ![]Found`
//! - `pub fn firstPerPair(out: *std.ArrayList(Found)) void`
//! - `pub fn dropTouching(boxes: *std.ArrayList([4]i64)) void`
//! - `pub fn randomBoxes(rng: *Rng, count: usize, sides: [2]i64, out: *std.ArrayList([4]i64)) !void`

const std = @import("std");
const assert = std.debug.assert;
const geom = @import("geom");
const check = @import("check");
const testgen = @import("testgen");
const common = @import("common.zig");
const gpa = common.gpa;
const drc = check.drc;
const RuleSet = drc.RuleSet;
const LayoutBuilder = testgen.shapes.LayoutBuilder;
const Rng = testgen.Rng;

/// One finding: the two rectangles (lower first), the gap and its limit.
pub const Found = struct { a: u32, b: u32, measured: i64, limit: i64 };

/// By pair, then smallest gap, then largest limit.
pub fn lessFound(_: void, x: Found, y: Found) bool {
    return std.mem.order(i64, &.{ x.a, x.b, x.measured, -x.limit }, &.{ y.a, y.b, y.measured, -y.limit }) == .lt;
}

/// Runs `rule` over `boxes` (each its own figure) and returns its findings,
/// sorted (a finding naming one shape has it as both); the caller frees
/// them.
pub fn findings(boxes: []const [4]i64, rule: drc.Rule) ![]Found {
    assert(boxes.len < std.math.maxInt(u32));
    var lb = LayoutBuilder.init(1);
    var handles: std.ArrayList(testgen.shapes.Handle) = .empty;
    defer handles.deinit(gpa);
    for (boxes) |r| try handles.append(gpa, try lb.rect(gpa, 0, r[0], r[1], r[2], r[3]));
    var built = try common.finish(&lb);
    defer built.deinit();
    var set: RuleSet = .{};
    defer set.deinit(gpa);
    try set.push(gpa, common.rule_id, rule, .@"error");
    var sink: common.Sink = .{};
    defer sink.deinit();
    try drc.run(gpa, .cpu, null, &set, &built.store, null, &sink.out, &sink.runs);
    var out: std.ArrayList(Found) = .empty;
    errdefer out.deinit(gpa);
    for (0..sink.out.len()) |k| {
        const v = sink.out.get(@intCast(k));
        const ia = indexOf(&built, handles.items, v.shape_a);
        const ib = if (v.shape_b == check.report.no_shape) ia else indexOf(&built, handles.items, v.shape_b);
        try out.append(gpa, .{ .a = @min(ia, ib), .b = @max(ia, ib), .measured = @intCast(v.measured.exact()), .limit = @intCast(v.limit.exact()) });
    }
    std.mem.sortUnstable(Found, out.items, {}, lessFound);
    return out.toOwnedSlice(gpa);
}

/// Sorts `out` and keeps the first finding of each pair: its smallest gap
/// with the largest limit at it, as a rule reports one pair.
pub fn firstPerPair(out: *std.ArrayList(Found)) void {
    std.mem.sortUnstable(Found, out.items, {}, lessFound);
    var kept: usize = 0;
    for (out.items) |f| {
        if (kept > 0 and out.items[kept - 1].a == f.a and out.items[kept - 1].b == f.b) continue;
        out.items[kept] = f;
        kept += 1;
    }
    assert(kept <= out.items.len);
    out.shrinkRetainingCapacity(kept);
}

/// `count` random rectangles in a 3000 square that neither touch nor
/// overlap, each side from `sides[0]` to `sides[1]`.
pub fn randomBoxes(rng: *Rng, count: usize, sides: [2]i64, out: *std.ArrayList([4]i64)) !void {
    assert(sides[0] > 0 and sides[1] < 3000);
    out.clearRetainingCapacity();
    var tries: u32 = 0;
    while (out.items.len < count and tries < 4000) : (tries += 1) {
        const w = rng.range(sides[0], sides[1]);
        const h = rng.range(sides[0], sides[1]);
        const x = rng.range(0, 3000 - w);
        const y = rng.range(0, 3000 - h);
        const r = [4]i64{ x, y, x + w, y + h };
        if (clear(out.items, r)) try out.append(gpa, r);
    }
}

/// Drops each rectangle that touches or overlaps an earlier one.
pub fn dropTouching(boxes: *std.ArrayList([4]i64)) void {
    var kept: usize = 0;
    for (boxes.items) |r| {
        if (!clear(boxes.items[0..kept], r)) continue;
        boxes.items[kept] = r;
        kept += 1;
    }
    assert(kept <= boxes.items.len);
    boxes.shrinkRetainingCapacity(kept);
}

// ---- private ----

/// Whether `r` neither touches nor overlaps any of `others`.
fn clear(others: []const [4]i64, r: [4]i64) bool {
    var free = true;
    for (others) |q| free = free and (r[2] < q[0] or q[2] < r[0] or r[3] < q[1] or q[3] < r[1]);
    return free;
}

fn indexOf(built: *const common.Built, handles: []const testgen.shapes.Handle, id: geom.PolyId) u32 {
    for (handles, 0..) |h, k| if (built.of(h) == id) return @intCast(k);
    unreachable;
}
