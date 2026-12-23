//! KLayout as the second checker of `notch` and `width`: random structures of
//! boxes, of boxes with 45-degree figures and of figures at any angle, each
//! merged figure held to several distances by both tools (klayout_notch.rb).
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
const width = geom.width;
const Ring = []const [2]i64;

const structures: u32 = 3000;
/// The grid the figures are drawn on, 100 nm: no two distances between grid
/// points are nearer than a few nm, so KLayout's rounding decides nothing,
/// and (3, 4) puts corners at exactly 500.
const unit: i64 = 100;
const limits = [_]i64{ 101, 142, 200, 230, 300, 500 };
const Angles = enum { boxes, octilinear, any };

// ---- private ----

/// One figure on the grid: a bar, or by `angles` a 45-degree or slanted one.
fn figure(a: Allocator, rng: *Rng, angles: Angles) !Ring {
    const x = rng.range(0, 14);
    const y = rng.range(0, 14);
    const long = rng.range(2, 9);
    const wide = rng.range(1, 3);
    const w, const h = if (rng.below(2) == 0) .{ long, wide } else .{ wide, long };
    var pts: []const [2]i64 = &.{ .{ 0, 0 }, .{ w, 0 }, .{ w, h }, .{ 0, h } };
    if (angles != .boxes and rng.below(3) == 0) pts = switch (rng.below(3)) {
        0 => &.{ .{ 0, 0 }, .{ wide + 1, 0 }, .{ 0, wide + 1 } },
        1 => &.{ .{ 0, 0 }, .{ wide, 0 }, .{ wide + long, long }, .{ long, long } },
        2 => &.{ .{ wide, 0 }, .{ 2 * wide, wide }, .{ wide, 2 * wide }, .{ 0, wide } },
        else => unreachable, // below(3)
    };
    if (angles == .any and rng.below(3) == 0) pts = &.{ .{ 0, 0 }, .{ wide, 0 }, .{ wide + 1, long }, .{ 1, long } };
    const s = common.symmetries[@intCast(rng.below(common.symmetries.len))];
    const out = try a.alloc([2]i64, pts.len);
    for (pts, out) |p, *q| {
        const t = common.apply(s, p);
        q.* = .{ (t[0] + x) * unit, (t[1] + y) * unit };
    }
    // A mirrored figure runs clockwise.
    const turn = (out[1][0] - out[0][0]) * (out[2][1] - out[1][1]) - (out[1][1] - out[0][1]) * (out[2][0] - out[1][0]);
    if (turn < 0) std.mem.reverse([2]i64, out);
    return out;
}

/// Whether a figure is narrower than `limit`, as the rules measure it.
fn narrow(poly: geom.Polygon, gap: width.Gap, angles: Angles, limit: i64, scratch: *width.FacingScratch) !bool {
    return switch (angles) {
        .boxes => try width.narrowestUnder(gpa, poly, gap, limit, scratch) != null,
        .octilinear => try width.narrowestPair2(gpa, poly, gap, limit) != null,
        .any => try width.narrowestPairAny(gpa, poly, gap, limit) != null,
    };
}

fn flaggedInto(a: Allocator, index: usize, angles: Angles, drawn: []const Ring, out: *std.StringArrayHashMapUnmanaged(void)) !void {
    var lb: testgen.shapes.LayoutBuilder = .init(1);
    for (drawn) |ring| {
        var xs: [4]i64 = undefined;
        var ys: [4]i64 = undefined;
        for (ring, 0..) |p, i| {
            xs[i] = p[0];
            ys[i] = p[1];
        }
        _ = try lb.push(gpa, 0, xs[0..ring.len], ys[0..ring.len]);
    }
    var built = try common.finish(&lb);
    defer built.deinit();
    var raw: geom.ValidatedLayer = .empty;
    defer raw.deinit(gpa);
    try testing.expectEqual(null, try geom.view.validateLayer(gpa, &built.store, @fromBackingInt(0), .any, &raw));
    var merged: geom.ValidatedLayer = .empty;
    defer merged.deinit(gpa);
    try geom.derive.mergeInto(gpa, &raw, &merged);
    var scratch: width.FacingScratch = .{};
    defer scratch.deinit(gpa);
    for (0..merged.len()) |i| {
        const poly = merged.get(@intCast(i));
        const b = poly.bbox();
        for ([_]width.Gap{ .width, .notch }) |gap| for (limits) |limit| if (try narrow(poly, gap, angles, limit, &scratch)) {
            try out.put(a, try std.fmt.allocPrint(a, "{t} {d} {d} {d} {d} {d} {d}", .{ gap, index, limit, b.xlo, b.ylo, b.xhi, b.yhi }), {});
        };
    }
}

// ---- tests ----

test "KLayout's Euclidean notch and width flag the same figures on random shapes" {
    // Oracle: KLayout's `Region#notch_check` and `width_check`
    // (klayout_notch.rb), figure by figure at six distances, those measured
    // exactly among them. Each kind of structure has at least 25 figures
    // that only a pair of corners flags, by either measure.
    for ([_]Angles{ .boxes, .octilinear, .any }) |angles| {
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        const a = arena.allocator();
        var rng = Rng.init(0x707C + @as(u64, @backingInt(angles)));
        var input: std.Io.Writer.Allocating = .init(a);
        var ours: std.StringArrayHashMapUnmanaged(void) = .empty;
        for (0..structures) |i| {
            const drawn = try a.alloc(Ring, @intCast(rng.range(4, 12)));
            for (drawn) |*d| d.* = try figure(a, &rng, angles);
            try input.writer.print("S {d}\n", .{i});
            for (drawn) |ring| {
                try input.writer.writeByte('P');
                for (ring) |p| try input.writer.print(" {d} {d}", .{ p[0], p[1] });
                try input.writer.writeByte('\n');
            }
            try flaggedInto(a, i, angles, drawn, &ours);
        }

        var tmp = testing.tmpDir(.{});
        defer tmp.cleanup();
        try tmp.dir.writeFile(io, .{ .sub_path = "mirror.rb", .data = @embedFile("klayout_notch.rb") });
        try tmp.dir.writeFile(io, .{ .sub_path = "structures.txt", .data = input.written() });
        var diag: testgen.oracle.Diagnostic = .{};
        const list = std.fmt.comptimePrint("limits={d},{d},{d},{d},{d},{d}", .{ limits[0], limits[1], limits[2], limits[3], limits[4], limits[5] });
        const argv = [_][]const u8{ "klayout", "-b", "-r", "mirror.rb", "-rd", "input=structures.txt", "-rd", list };
        const stdout = try testgen.oracle.run(a, io, tmp.dir, &argv, 600, &diag);
        var corners: [2]u32 = .{ 0, 0 };
        var problems: u32 = 0;
        var lines = std.mem.tokenizeScalar(u8, stdout, '\n');
        while (lines.next()) |line| {
            var words = std.mem.splitScalar(u8, line, ' ');
            const corner = std.mem.eql(u8, words.next().?, "corner");
            const key = words.rest();
            corners[@intFromBool(std.mem.startsWith(u8, key, "notch"))] += @intFromBool(corner);
            if (ours.swapRemove(key)) continue;
            problems += 1;
            std.debug.print("{t}: KLayout alone: {s}\n", .{ angles, key });
        }
        for (ours.keys()) |key| std.debug.print("{t}: GPurify alone: {s}\n", .{ angles, key });
        try testing.expectEqual(@as(usize, 0), problems + ours.count());
        errdefer std.debug.print("{t}: corner pairs alone: {any}\n", .{ angles, corners });
        for (corners) |n| try testing.expect(n >= 25);
    }
}
