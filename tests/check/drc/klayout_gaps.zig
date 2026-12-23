//! KLayout as the second checker of `.gaps(< d)`: random structures of
//! boxes, and of boxes with 45-degree and other slanted figures, their gaps
//! against the edge pairs of KLayout's own space and separation checks
//! (klayout_gaps.rb), as areas: nothing drawn by one tool alone.
//! Built only with `-Dcomparison-tests=true`; it fails, never skips, when
//! `klayout` is not on `PATH`.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const geom = @import("geom");
const testgen = @import("testgen");
const common = @import("common.zig");
const gpa = testing.allocator;
const io = testing.io;
const Rng = testgen.Rng;
const ValidatedLayer = geom.ValidatedLayer;

const structures: u32 = 600;
const distance: i64 = 100;

// ---- private ----

/// A box on a 10 nm grid; every third structure has other shapes too, a
/// triangle or a slanted bar, on the 1 nm grid.
fn figure(a: Allocator, rng: *Rng, index: u32) ![]const [2]i64 {
    const x = rng.range(0, 36) * 10;
    const y = rng.range(0, 36) * 10;
    const w = rng.range(2, 14) * 10;
    const h = rng.range(2, 14) * 10;
    if (index % 3 == 0 and rng.below(2) == 0) {
        const s = common.symmetries[@intCast(rng.below(4))];
        const pts: []const [2]i64 = switch (rng.below(3)) {
            0 => &.{ .{ 0, 0 }, .{ w, 0 }, .{ 0, w } },
            1 => &.{ .{ 0, 0 }, .{ 30, 0 }, .{ 30 + w, w }, .{ w, w } },
            2 => &.{ .{ 0, 0 }, .{ w + 7, 3 }, .{ 11, h + 1 } },
            else => unreachable, // below(3)
        };
        const out = try a.alloc([2]i64, pts.len);
        for (pts, out) |p, *q| {
            const t = common.apply(s, p);
            q.* = .{ t[0] + x, t[1] + y };
        }
        return out;
    }
    return a.dupe([2]i64, &.{ .{ x, y }, .{ x + w, y }, .{ x + w, y + h }, .{ x, y + h } });
}

/// The figures as one merged layer.
fn merged(figures: []const []const [2]i64) !ValidatedLayer {
    var lb: testgen.shapes.LayoutBuilder = .init(1);
    for (figures) |f| {
        var xs: [4]i64 = undefined;
        var ys: [4]i64 = undefined;
        for (f, 0..) |p, i| {
            xs[i] = p[0];
            ys[i] = p[1];
        }
        _ = try lb.push(gpa, 0, xs[0..f.len], ys[0..f.len]);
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

/// A line per polygon of `layer`: `name`, its outline, then " /" and each hole.
fn writeLayer(w: *std.Io.Writer, name: []const u8, layer: *const ValidatedLayer) !void {
    for (0..layer.len()) |i| {
        const p = layer.get(@intCast(i));
        try w.writeAll(name);
        for (0..p.ringCount()) |k| {
            if (k > 0) try w.writeAll(" /");
            const ring = p.ring(@intCast(k));
            for (ring.xs, ring.ys) |x, y| try w.print(" {d} {d}", .{ x, y });
        }
        try w.writeByte('\n');
    }
}

// ---- tests ----

test "KLayout's space and separation pairs draw the same gaps on random shapes" {
    // Oracle: KLayout's edge pairs (klayout_gaps.rb): the facing part of a
    // pair as KLayout draws it under the projection metric, a corner pair
    // from the ends KLayout found, a slanted pair as KLayout draws it. Each
    // kind of pair is seen at least 20 times.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var rng = Rng.init(0x6A9);
    var input: std.Io.Writer.Allocating = .init(a);
    for (0..structures) |i| {
        try input.writer.print("S {d}\n", .{i});
        var drawn: [2]ValidatedLayer = .{ .empty, .empty };
        defer for (&drawn) |*l| l.deinit(gpa);
        for (&drawn, [2]i64{ 5, 3 }, [2][]const u8{ "A", "B" }) |*l, most, name| {
            const figures = try a.alloc([]const [2]i64, @intCast(rng.range(1, most + 1)));
            for (figures) |*f| f.* = try figure(a, &rng, @intCast(i));
            l.* = try merged(figures);
            try writeLayer(&input.writer, name, l);
        }
        var gaps: ValidatedLayer = .empty;
        defer gaps.deinit(gpa);
        try geom.derive.gapsInto(gpa, &drawn[0], null, distance, &gaps);
        try writeLayer(&input.writer, "G", &gaps);
        try geom.derive.gapsInto(gpa, &drawn[0], &drawn[1], distance, &gaps);
        try writeLayer(&input.writer, "H", &gaps);
    }

    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "mirror.rb", .data = @embedFile("klayout_gaps.rb") });
    try tmp.dir.writeFile(io, .{ .sub_path = "structures.txt", .data = input.written() });
    var diag: testgen.oracle.Diagnostic = .{};
    const argv = [_][]const u8{ "klayout", "-b", "-r", "mirror.rb", "-rd", "input=structures.txt", "-rd", std.fmt.comptimePrint("distance={d}", .{distance}) };
    const stdout = try testgen.oracle.run(a, io, tmp.dir, &argv, 600, &diag);
    var problems: u32 = 0;
    var seen: u32 = 0;
    var lines = std.mem.tokenizeScalar(u8, stdout, '\n');
    while (lines.next()) |line| {
        if (std.mem.startsWith(u8, line, "count ")) {
            const n = try std.fmt.parseInt(u32, line[std.mem.lastIndexOfScalar(u8, line, ' ').? + 1 ..], 10);
            if (n < 20) std.debug.print("{s}\n", .{line});
            seen += @intFromBool(n >= 20);
        } else {
            problems += 1;
            std.debug.print("{s}\n", .{line});
        }
    }
    try testing.expectEqual(@as(u32, 4), seen);
    try testing.expectEqual(@as(u32, 0), problems);
}
