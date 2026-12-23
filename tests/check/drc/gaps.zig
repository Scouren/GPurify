//! `.gaps(< d)` against the rules that measure the same pairs: over random
//! layouts, a layer has a gap under `d` exactly where `space` or `notch` at
//! `d` finds one, and two layers exactly where `space(a, b)` does, once
//! shapes that touch or overlap are left out (`space(a, b)` reports them at
//! 0; a gap has an area). Each finding lies on a gap.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const testgen = @import("testgen");
const common = @import("common.zig");
const gpa = testing.allocator;
const Rng = testgen.Rng;
const ValidatedLayer = geom.ValidatedLayer;

const Points = []const [2]i64;

/// Structures sit on a grid this far apart, drawn within `side` of its lines.
const pitch: i64 = 2000;
const per_row: u32 = 25;
const structures: u32 = 500;
const side: i64 = 400;
const distance: i64 = 100;

const layers = [_][]const u8{ "a", "b" };
const rules =
    \\rule shapes forbidden(a or a)
    \\rule gap forbidden(a.gaps(< 100nm))
    \\rule space space(a) >= 100nm
    \\rule cross_gap forbidden(a.gaps(b, < 100nm))
    \\rule cross_space space(a or a, b) >= 100nm
    \\rule meet forbidden(a.interacting(b))
    \\
;
/// `notch` as well, which takes no slanted side.
const notch_rule = "rule notch notch(a) >= 100nm\n";

/// The findings of one rule by structure.
const PerStructure = [structures]u32;

// ---- private ----

/// A box, an L, a U or (`slanted`, whose layouts no `notch` reads) in its
/// place a right triangle, on a 10 nm grid,
/// turned by one of the square's symmetries, its corner at a random place.
fn figure(a: Allocator, rng: *Rng, slanted: bool) !Points {
    const w = rng.range(4, 20) * 10;
    const h = rng.range(4, 20) * 10;
    // An arm and a gap of a U, both within its width.
    const arm = rng.range(1, 4) * 10;
    const pts: Points = switch (rng.below(3)) {
        0 => &.{ .{ 0, 0 }, .{ w, 0 }, .{ w, h }, .{ 0, h } },
        1 => &.{ .{ 0, 0 }, .{ w, 0 }, .{ w, arm }, .{ arm, arm }, .{ arm, h }, .{ 0, h } },
        2 => if (slanted) &.{ .{ 0, 0 }, .{ w, 0 }, .{ 0, h } } else &.{ .{ 0, 0 }, .{ w + 80, 0 }, .{ w + 80, h }, .{ w + 80 - arm, h }, .{ w + 80 - arm, 10 }, .{ arm, 10 }, .{ arm, h }, .{ 0, h } },
        else => unreachable, // below(3)
    };
    const s = common.symmetries[@intCast(rng.below(8))];
    const at = [2]i64{ rng.range(0, side / 10) * 10, rng.range(0, side / 10) * 10 };
    const out = try a.alloc([2]i64, pts.len);
    for (pts, out) |p, *q| {
        const t = common.apply(s, p);
        q.* = .{ t[0] + at[0], t[1] + at[1] };
    }
    if (s.mirror) std.mem.reverse([2]i64, out);
    return out;
}

/// The structure whose lines a place lies near.
fn indexOf(at: [2]i64) u32 {
    const half = @divExact(pitch, 2);
    return @intCast(@divFloor(at[1] + half, pitch) * per_row + @divFloor(at[0] + half, pitch));
}

fn count(r: *const common.Run, id: []const u8) PerStructure {
    var out: PerStructure = @splat(0);
    const row = r.row(id);
    assert(row.outcome == .ran);
    for (row.findings) |f| out[indexOf(f.at)] += 1;
    return out;
}

/// One layer of `layout`, merged.
fn merged(layout: *const common.Layout, name: []const u8) !ValidatedLayer {
    var lb: testgen.shapes.LayoutBuilder = .init(1);
    for (layout.layer.items, layout.xs.items, layout.ys.items) |l, xs, ys| {
        if (std.mem.eql(u8, l, name)) _ = try lb.push(gpa, 0, xs, ys);
    }
    var built = try common.finish(&lb);
    defer built.deinit();
    var raw: ValidatedLayer = .empty;
    defer raw.deinit(gpa);
    try testing.expectEqual(null, try geom.view.validateLayer(gpa, &built.store, @fromBackingInt(0), .any, &raw));
    var out: ValidatedLayer = .empty;
    errdefer out.deinit(gpa);
    try geom.derive.mergeInto(gpa, &raw, &out);
    return out;
}

/// The figures of structure `i`, so that a failure can be drawn by hand.
fn printStructure(layout: *const common.Layout, i: usize) void {
    for (0..3) |k| {
        std.debug.print("  {s}", .{layout.layer.items[3 * i + k]});
        for (layout.xs.items[3 * i + k], layout.ys.items[3 * i + k]) |x, y| std.debug.print(" {d} {d}", .{ x, y });
        std.debug.print("\n", .{});
    }
}

/// Every finding of `ids` lies on a figure of `gaps` or within a unit of one,
/// but at most one in 50: a rule marks two gaps alike in the middle between
/// them, so inside the box round the structure's gaps.
fn expectOnGaps(layout: *const common.Layout, r: *const common.Run, ids: []const []const u8, gaps: *const ValidatedLayer, meet: *const PerStructure) !void {
    var near: ValidatedLayer = .empty;
    defer near.deinit(gpa);
    try geom.derive.sizedInto(gpa, gaps, 1, 1, &near);
    var off: u32 = 0;
    var total: u32 = 0;
    var between: u32 = 0;
    for (ids) |id| for (r.row(id).findings) |f| {
        if (meet[indexOf(f.at)] > 0) continue;
        total += 1;
        var own = geom.Bbox.empty;
        const on = for (0..near.len()) |i| {
            const box = near.bboxes()[i];
            if (indexOf(.{ box.xlo, box.ylo }) != indexOf(f.at)) continue;
            own = own.merge(box);
            const ring = near.get(@intCast(i)).ring(0);
            if (geom.ops.pointInRing(ring.xs, ring.ys, .{ .x = f.at[0], .y = f.at[1] })) break true;
        } else false;
        if (on) continue;
        if (own.xlo <= f.at[0] and f.at[0] <= own.xhi and own.ylo <= f.at[1] and f.at[1] <= own.yhi) {
            between += 1;
            continue;
        }
        off += 1;
        std.debug.print("{s}: ({d}, {d}) in structure {d} lies on no gap\n", .{ id, f.at[0], f.at[1], indexOf(f.at) });
        printStructure(layout, indexOf(f.at));
    };
    try testing.expectEqual(@as(u32, 0), off);
    try testing.expect(50 * between <= total);
}

fn agree(seed: u64, slanted: bool) !void {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var rng = Rng.init(seed);
    var layout: common.Layout = .{};
    defer layout.deinit();
    for (0..structures) |i| {
        const at = [2]i64{ @as(i64, @intCast(i % per_row)) * pitch, @as(i64, @intCast(i / per_row)) * pitch };
        for ([_][]const u8{ "a", "a", "b" }) |name| {
            const pts = try a.dupe([2]i64, try figure(a, &rng, slanted));
            for (pts) |*p| p.* = .{ p[0] + at[0], p[1] + at[1] };
            try layout.polygon(name, pts);
        }
    }
    const text = try std.mem.concat(a, u8, &.{ rules, if (slanted) "" else notch_rule });
    var r = try common.run(try common.newDeck(a, &layers, text), &layout);
    defer r.deinit();
    const shapes = count(&r, "shapes");
    const gap = count(&r, "gap");
    const space = count(&r, "space");
    const cross_gap = count(&r, "cross_gap");
    const cross_space = count(&r, "cross_space");
    const meet = count(&r, "meet");
    const notch: PerStructure = if (slanted) @splat(0) else count(&r, "notch");

    var wrong: u32 = 0;
    var both: [2]u32 = @splat(0);
    var neither: [2]u32 = @splat(0);
    for (0..structures) |i| {
        // Figures that merged may face themselves corner to corner, which
        // `notch` does not read and a gap does, as KLayout's `space`.
        if (shapes[i] == 2) {
            const found = space[i] + notch[i] > 0;
            if (found) both[0] += 1 else neither[0] += 1;
            if (found != (gap[i] > 0)) {
                wrong += 1;
                std.debug.print("structure {d}: space {d}, notch {d}, gaps {d}\n", .{ i, space[i], notch[i], gap[i] });
                printStructure(&layout, i);
            }
        }
        if (meet[i] == 0) {
            if (cross_space[i] > 0) both[1] += 1 else neither[1] += 1;
            if ((cross_space[i] > 0) != (cross_gap[i] > 0)) {
                wrong += 1;
                std.debug.print("structure {d}: space(a, b) {d}, gaps {d}\n", .{ i, cross_space[i], cross_gap[i] });
                printStructure(&layout, i);
            }
        }
    }
    try testing.expectEqual(@as(u32, 0), wrong);
    for (both ++ neither) |n| try testing.expect(n >= 40);

    var one = try merged(&layout, "a");
    defer one.deinit(gpa);
    var other = try merged(&layout, "b");
    defer other.deinit(gpa);
    var gaps: ValidatedLayer = .empty;
    defer gaps.deinit(gpa);
    try geom.derive.gapsInto(gpa, &one, null, distance, &gaps);
    try expectOnGaps(&layout, &r, if (slanted) &.{"space"} else &.{ "space", "notch" }, &gaps, &@splat(0));
    try geom.derive.gapsInto(gpa, &one, &other, distance, &gaps);
    try expectOnGaps(&layout, &r, &.{"cross_space"}, &gaps, &meet);
}

// ---- tests ----

test "a layer has a gap exactly where space or notch finds one" {
    // Oracle: metamorphic, against `space`, `notch` and `space(a, b)` at the
    // same distance, whose own oracles are spacing_rules.zig's: on 500
    // random structures of two figures on one layer and one on another, the
    // same structures fire, and every finding of a spacing rule lies on a
    // gap. At least 40 structures fire and 40 do not, each way.
    try agree(0x6A95, false);
}

test "a layer with slanted sides has a gap exactly where space finds one" {
    // Oracle: as above, with right triangles among the figures, whose
    // slanted sides run at any angle (`space` compares them exactly).
    try agree(0x6A96, true);
}
