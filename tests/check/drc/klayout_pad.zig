//! KLayout as the second checker of `pad_shape` (D33, DRC-096): IHP's own
//! circle and octagon classes, stated in KLayout's region and edge
//! operations (klayout_pad.rb), against GPurify's on seeded octagons
//! (even, uneven and skewed corner cuts), regular polygons, flattened
//! circles, boxes and octagons drawn in two halves. Each structure's
//! verdict, flagged or not, is compared; every structure where the two
//! differ is a line of tests/xcheck/pad_shape.differences.tsv with its
//! cause, and an unrecorded difference, or a recorded one that is gone,
//! fails. Built only with `-Dcomparison-tests=true`; it fails, never
//! skips, when `klayout` is not on `PATH`.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const geom = @import("geom");
const paths = @import("paths");
const testgen = @import("testgen");
const common = @import("common.zig");
const Rng = testgen.Rng;
const io = testing.io;

/// Structures sit on a grid this far apart, each within its first 1300.
const pitch: i64 = 3000;
const per_row: u32 = 20;
const structures: u32 = 300;
const seeds = [_]u64{ 0xD33A, 0xD33B };
const ledger = "tests/xcheck/pad_shape.differences.tsv";
const script = @embedFile("klayout_pad.rb");
const rules = "rule ps pad_shape(met1; circle: true, octagon: true)\n";

// ---- private ----

/// An octagon in an `s` box whose corners are cut `(cx[k], cy[k])`,
/// counter-clockwise from the lower left.
fn octagon(a: Allocator, s: i64, cx: [4]i64, cy: [4]i64) ![]const [2]i64 {
    return a.dupe([2]i64, &.{
        .{ cx[0], 0 },     .{ s - cx[1], 0 }, .{ s, cy[1] },     .{ s, s - cy[2] },
        .{ s - cx[2], s }, .{ cx[3], s },     .{ 0, s - cy[3] }, .{ 0, cy[0] },
    });
}

/// One structure's polygons, each within `0..1300`.
fn structure(a: Allocator, rng: *Rng, out: *std.ArrayList([]const [2]i64)) !void {
    out.clearRetainingCapacity();
    const s = rng.range(40, 1000);
    switch (rng.below(7)) {
        0 => { // Even 45-degree cuts.
            const c = rng.range(1, @divTrunc(s, 2));
            try out.append(a, try octagon(a, s, @splat(c), @splat(c)));
        },
        1 => { // Uneven 45-degree cuts.
            var c: [4]i64 = undefined;
            for (&c) |*x| x.* = rng.range(1, @divTrunc(s, 2));
            try out.append(a, try octagon(a, s, c, c));
        },
        2 => { // Cuts off 45 degrees by up to a few units.
            const c = rng.range(10, @divTrunc(s, 2) - 3);
            var cy: [4]i64 = undefined;
            for (&cy) |*y| y.* = c + rng.range(-3, 4);
            try out.append(a, try octagon(a, s, @splat(c), cy));
        },
        3 => { // A regular polygon, rounded to the grid.
            const n = rng.range(8, 65);
            const radius: f64 = @floatFromInt(rng.range(50, 600));
            const ring = try a.alloc([2]i64, @intCast(n));
            for (ring, 0..) |*p, k| {
                const t = 2 * std.math.pi * @as(f64, @floatFromInt(k)) / @as(f64, @floatFromInt(n));
                p.* = .{ 650 + @as(i64, @intFromFloat(@round(radius * @cos(t)))), 650 + @as(i64, @intFromFloat(@round(radius * @sin(t)))) };
            }
            try out.append(a, ring);
        },
        4 => { // A circle flattened by geom.arc.
            var ring: std.ArrayList([2]i64) = .empty;
            try geom.arc.circleInto(a, rng.range(15, 600), &ring);
            for (ring.items) |*p| p.* = .{ p[0] + 650, p[1] + 650 };
            try out.append(a, ring.items);
        },
        5 => { // A box, square or not.
            const h = if (rng.below(2) == 0) s else rng.range(40, 1000);
            try out.append(a, try a.dupe([2]i64, &.{ .{ 0, 0 }, .{ s, 0 }, .{ s, h }, .{ 0, h } }));
        },
        else => { // An even octagon in two halves, split at a random height.
            const c = rng.range(1, @divTrunc(s, 2));
            const y = rng.range(c + 1, s - c);
            try out.append(a, try a.dupe([2]i64, &.{ .{ c, 0 }, .{ s - c, 0 }, .{ s, c }, .{ s, y }, .{ 0, y }, .{ 0, c } }));
            try out.append(a, try a.dupe([2]i64, &.{ .{ 0, y }, .{ s, y }, .{ s, s - c }, .{ s - c, s }, .{ c, s }, .{ 0, s - c } }));
        },
    }
}

fn origin(index: u32) [2]i64 {
    return .{ @as(i64, index % per_row) * pitch, @as(i64, index / per_row) * pitch };
}

/// Both tools on one seed's structures: a line per structure whose
/// verdicts differ, `seed/index  gpurify  klayout`.
fn differences(a: Allocator, seed: u64, out: *std.ArrayList([]const u8)) !void {
    var rng = Rng.init(seed);
    var layout: common.Layout = .{};
    defer layout.deinit();
    var input: std.Io.Writer.Allocating = .init(a);
    var polys: std.ArrayList([]const [2]i64) = .empty;
    for (0..structures) |i| {
        const index: u32 = @intCast(i);
        try structure(a, &rng, &polys);
        const o = origin(index);
        try input.writer.print("S {d}\n", .{index});
        for (polys.items) |p| {
            const at = try a.alloc([2]i64, p.len);
            for (at, p) |*m, q| m.* = .{ q[0] + o[0], q[1] + o[1] };
            try layout.polygon("met1", at);
            try input.writer.print("P met1", .{});
            for (at) |m| try input.writer.print(" {d} {d}", .{ m[0], m[1] });
            try input.writer.writeByte('\n');
        }
    }
    var ours: [structures]bool = @splat(false);
    var r = try common.run(try common.newDeck(a, &.{"met1"}, rules), &layout);
    defer r.deinit();
    const row = r.row("ps");
    if (row.outcome != .ran) return error.TestUnexpectedResult;
    for (row.findings) |f| {
        const col: u32 = @intCast(@divFloor(f.at[0] + pitch / 4, pitch));
        const line: u32 = @intCast(@divFloor(f.at[1] + pitch / 4, pitch));
        ours[line * per_row + col] = true;
    }
    var theirs: [structures]bool = @splat(false);
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "mirror.rb", .data = script });
    try tmp.dir.writeFile(io, .{ .sub_path = "structures.txt", .data = input.written() });
    var diag: testgen.oracle.Diagnostic = .{};
    const argv = [_][]const u8{ "klayout", "-b", "-r", "mirror.rb", "-rd", "input=structures.txt", "-rd", try std.fmt.allocPrint(a, "pitch={d}", .{pitch}), "-rd", try std.fmt.allocPrint(a, "per_row={d}", .{per_row}) };
    const stdout = try testgen.oracle.run(a, io, tmp.dir, &argv, 600, &diag);
    var lines = std.mem.tokenizeScalar(u8, stdout, '\n');
    while (lines.next()) |l| {
        if (!std.mem.startsWith(u8, l, "F ")) return error.TestBadMirrorLine;
        const index = try std.fmt.parseInt(u32, l[2..], 10);
        if (index >= structures) return error.TestBadMirrorLine;
        theirs[index] = true;
    }
    for (ours, theirs, 0..) |g, t, i| {
        if (g != t) try out.append(a, try std.fmt.allocPrint(a, "{x}/{d}\t{s}\t{s}", .{ seed, i, verdict(g), verdict(t) }));
    }
}

fn verdict(flagged: bool) []const u8 {
    return if (flagged) "flagged" else "clean";
}

/// The first three columns of a ledger line: what is compared.
fn key(line: []const u8) []const u8 {
    var tabs: usize = 0;
    for (line, 0..) |ch, i| if (ch == '\t') {
        tabs += 1;
        if (tabs == 3) return line[0..i];
    };
    return line;
}

// ---- tests ----

test "pad_shape: KLayout gives the same verdict on seeded pad openings" {
    // Oracle: IHP's own circle and octagon definitions run by KLayout's
    // engine (klayout_pad.rb); every difference is recorded with its cause
    // in tests/xcheck/pad_shape.differences.tsv.
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var found: std.ArrayList([]const u8) = .empty;
    for (seeds) |seed| try differences(a, seed, &found);
    const path = try std.fmt.allocPrint(a, "{s}/{s}", .{ paths.root, ledger });
    const text = try std.Io.Dir.cwd().readFileAlloc(io, path, a, .unlimited);
    var recorded: std.ArrayList([]const u8) = .empty;
    var lines = std.mem.tokenizeScalar(u8, text, '\n');
    while (lines.next()) |line| if (line[0] != '#') try recorded.append(a, line);
    var problems: usize = 0;
    for (recorded.items) |old| {
        const here = for (found.items) |line| {
            if (std.mem.eql(u8, key(old), line)) break true;
        } else false;
        if (!here or key(old).len == old.len) {
            std.debug.print("{s}: recorded difference gone, or without a cause: {s}\n", .{ ledger, old });
            problems += 1;
        }
    }
    for (found.items) |line| {
        const known = for (recorded.items) |old| {
            if (std.mem.eql(u8, key(old), line)) break true;
        } else false;
        if (!known) {
            std.debug.print("{s}: unrecorded difference: {s}\n", .{ ledger, line });
            problems += 1;
        }
    }
    try testing.expectEqual(@as(usize, 0), problems);
}
