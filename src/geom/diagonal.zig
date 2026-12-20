//! The measures LEF 5.8 states for diagonal edges apart from the axis ones
//! (`DIAGWIDTH`, `DIAGSPACING`, `DIAGMINEDGELENGTH`, D03), at any angle.
//! A diagonal edge is one neither horizontal nor vertical. In: polygons in
//! GPurify's orientation (material left of travel). Out: exact distances as
//! a `Twice` (twice the square, floored, and whether a fraction is left),
//! never a rounded root. Each pair is KLayout's Euclidean edge relation
//! (`relation.pairThresholdAny`) restricted to two diagonal edges, so a
//! layer without a diagonal edge has nothing to measure. Every product is
//! exact for coordinates inside `ops`' domain (differences below `2^41`;
//! `relation` widens to `i256`). New: no Rust original.
//!
//! Contents:
//! - `pub fn isDiagonal(s: Seg) bool`
//! - `pub fn edgesInto(gpa: Allocator, poly: Polygon, out: *std.ArrayList(Seg)) Allocator.Error!void`
//! - `pub fn narrowestWidth(gpa: Allocator, poly: Polygon, limit: Dbu) Allocator.Error!?FoundAny`
//! - `pub fn spaceTwice2(e: Seg, f: Seg) ?Twice`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const dbu = @import("dbu.zig");
const Dbu = dbu.Dbu;
const ops = @import("ops.zig");
const Point = ops.Point;
const Seg = ops.Seg;
const Twice = ops.Twice;
const Polygon = @import("view.zig").Polygon;
const relation = @import("relation.zig");
const width = @import("width.zig");
const FoundAny = width.FoundAny;

/// Whether `s` is neither horizontal nor vertical (a 45-degree edge or one
/// at any other angle); a point is not.
pub fn isDiagonal(s: Seg) bool {
    return s.a.x != s.b.x and s.a.y != s.b.y;
}

/// Every diagonal edge of `poly`, holes included, into `out` (cleared),
/// ascending by least x: the order `narrowestWidth`'s scan breaks on.
pub fn edgesInto(gpa: Allocator, poly: Polygon, out: *std.ArrayList(Seg)) Allocator.Error!void {
    out.clearRetainingCapacity();
    var it = width.polyEdges(poly);
    var all: usize = 0;
    while (it.next()) |s| : (all += 1) {
        if (isDiagonal(s)) try out.append(gpa, s);
    }
    std.mem.sort(Seg, out.items, {}, lessXlo);
    assert(out.items.len <= all);
}

/// The least width of `poly` between two of its diagonal edges, KLayout's
/// Euclidean `width` restricted to them (`relation.pairThresholdAny` under
/// `.width`, both orders): two edges at more than 90 degrees, each read on
/// the other's material side; an acute tip between two diagonal edges is
/// 0. Null when no pair is below `limit`. `at` is the midpoint of the
/// pair's nearest points, floored.
pub fn narrowestWidth(gpa: Allocator, poly: Polygon, limit: Dbu) Allocator.Error!?FoundAny {
    assert(limit >= 0);
    var edges: std.ArrayList(Seg) = .empty;
    defer edges.deinit(gpa);
    try edgesInto(gpa, poly, &edges);
    const bound = 2 * dbu.mulWide(limit, limit);
    var best: ?FoundAny = null;
    for (edges.items, 0..) |e, i| {
        const reach = @max(e.a.x, e.b.x) + limit;
        for (edges.items[i + 1 ..]) |f| {
            if (@min(f.a.x, f.b.x) > reach) break;
            for ([2][2]Seg{ .{ e, f }, .{ f, e } }) |pq| {
                const d2 = relation.pairThresholdAny(.width, .when_touching, reversed(pq[0]), reversed(pq[1])) orelse continue;
                keep(&best, bound, d2, e, f);
            }
        }
    }
    assert(best == null or best.?.d2.floor < bound);
    return best;
}

/// The least distance at which KLayout's Euclidean `space` reports two
/// diagonal edges of different figures (`relation.pairThresholdAny` under
/// `.space`, the lesser of both orders); null when it never does (they run
/// at 90 degrees or less once facing, or neither faces the other).
pub fn spaceTwice2(e: Seg, f: Seg) ?Twice {
    assert(isDiagonal(e) and isDiagonal(f));
    const ef = relation.pairThresholdAny(.space, .when_touching, reversed(e), reversed(f));
    const fe = relation.pairThresholdAny(.space, .when_touching, reversed(f), reversed(e));
    if (ef == null) return fe;
    if (fe == null) return ef;
    return ef.?.min(fe.?);
}

// ---- private ----

fn lessXlo(_: void, a: Seg, b: Seg) bool {
    const ka = [4]i64{ @min(a.a.x, a.b.x), a.a.x, a.a.y, a.b.x };
    const kb = [4]i64{ @min(b.a.x, b.b.x), b.a.x, b.a.y, b.b.x };
    return std.mem.order(i64, &ka, &kb) == .lt;
}

fn reversed(s: Seg) Seg {
    return .{ .a = s.b, .b = s.a };
}

fn keep(best: *?FoundAny, bound: i128, d2: Twice, e: Seg, f: Seg) void {
    if (d2.floor >= bound) return;
    if (best.*) |b| if (!d2.lessThan(b.d2)) return;
    const n = ops.segSegNear2(e, f);
    best.* = .{ .d2 = d2, .at = .{ .x = @divFloor(n.on_p2.x + n.on_q2.x, 4), .y = @divFloor(n.on_p2.y + n.on_q2.y, 4) } };
}

// ---- tests ----

const testing = std.testing;

test "a diagonal edge is neither horizontal nor vertical" {
    // Oracle: the definition, on one edge of each class and a point.
    try testing.expect(isDiagonal(.{ .a = .{ .x = 0, .y = 0 }, .b = .{ .x = 3, .y = 4 } }));
    try testing.expect(isDiagonal(.{ .a = .{ .x = 0, .y = 0 }, .b = .{ .x = -1, .y = 1 } }));
    try testing.expect(!isDiagonal(.{ .a = .{ .x = 0, .y = 0 }, .b = .{ .x = 5, .y = 0 } }));
    try testing.expect(!isDiagonal(.{ .a = .{ .x = 2, .y = 0 }, .b = .{ .x = 2, .y = 7 } }));
    try testing.expect(!isDiagonal(.{ .a = .{ .x = 2, .y = 2 }, .b = .{ .x = 2, .y = 2 } }));
}

test "two antiparallel diagonal edges are spaced by their gap" {
    // Oracle: hand-derived. The lines `y = x` and `y = x + 10` are `10/√2`
    // apart, twice squared 100. The lower edge runs down-left (material on
    // its left, below it), the upper up-right (material above it): they
    // face across empty space and space reads 100, whole.
    const lower: Seg = .{ .a = .{ .x = 20, .y = 20 }, .b = .{ .x = 0, .y = 0 } };
    const upper: Seg = .{ .a = .{ .x = 0, .y = 10 }, .b = .{ .x = 20, .y = 30 } };
    const got = spaceTwice2(lower, upper).?;
    try testing.expectEqual(@as(i128, 100), got.floor);
    try testing.expect(!got.inexact);
}
