//! KLayout as the second checker of `.with_holes`: random structures of
//! rings, nested rings, holes that touch, holes that meet at a corner and
//! rings closed only by abutting shapes or only at a corner, and rings drawn
//! as one self-touching polygon, against KLayout's own merge and hole count
//! (klayout_holes.rb). Per rule and structure, the sorted areas of the
//! figures each tool keeps are equal; no difference is recorded.
//! Built only with `-Dcomparison-tests=true`; it fails, never skips, when
//! `klayout` is not on `PATH`.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const testgen = @import("testgen");
const common = @import("common.zig");
const Rng = testgen.Rng;
const io = testing.io;

/// Structures sit on a grid this far apart, each drawn within its first
/// `cells` x `cell` square.
const pitch: i64 = 2000;
const per_row: u32 = 20;
const structures: u32 = 400;
const cell: i64 = 100;
const cells: i64 = 9;

const rules =
    \\rule none forbidden(met1.with_holes(== 0))
    \\rule one forbidden(met1.with_holes(== 1))
    \\rule any forbidden(met1.with_holes(>= 1))
    \\rule many forbidden(met1.with_holes(> 1))
    \\rule few forbidden(met1.with_holes(>= 0, < 3))
    \\
;
const compared = [_][]const u8{ "none", "one", "any", "many", "few" };

/// The vertices of a ring drawn as one outline that runs in to its hole and
/// back out. KLayout reads the outline; GPurify gets what its readers make of
/// it (`ingest.gds`), the outer (vertices 1 to 4, counter-clockwise) with its
/// hole after it (6 to 9, clockwise). tests/gpurify/lay_classes.zig reads
/// such an outline from a GDSII file.
const slit_ring_len = 11;

/// Per compared rule and structure, the areas of the figures kept.
const Table = [compared.len][structures]std.ArrayList(i64);

// ---- private ----

fn add(t: *Table, a: Allocator, rule: []const u8, index: u32, area: i64) !void {
    assert(index < structures);
    const r = for (compared, 0..) |id, k| {
        if (std.mem.eql(u8, id, rule)) break k;
    } else return error.TestUnexpectedRule;
    try t[r][index].append(a, area);
}

/// A structure: every other one a random occupancy of a `cells` square
/// grid, two cells in three filled or one in three, each a box (so rings close
/// by abutting boxes, or only at a corner, and holes meet at corners); the
/// others two to four rings one inside the next, the gap between them 0 or
/// more, each drawn as one self-touching polygon or as four bars.
fn structure(a: Allocator, rng: *Rng, index: u32, out: *std.ArrayList([]const [2]i64)) !void {
    out.clearRetainingCapacity();
    if (index % 2 == 0) {
        const side: usize = cells;
        const dense = index % 4 == 0;
        for (0..side * side) |k| if ((rng.below(3) != 0) == dense) {
            const x = @as(i64, @intCast(k % side)) * cell;
            const y = @as(i64, @intCast(k / side)) * cell;
            try out.append(a, try box(a, .{ x, y, x + cell, y + cell }));
        };
        return;
    }
    var lo: i64 = 0;
    for (0..@intCast(rng.range(2, 5))) |_| {
        const wall = rng.range(1, 7) * 10;
        const hi = cells * cell - lo;
        const outer = [4]i64{ lo, lo, hi, hi };
        const hole = [4]i64{ lo + wall, lo + wall, hi - wall, hi - wall };
        assert(hole[0] < hole[2]);
        if (rng.below(2) == 0) {
            try out.append(a, try a.dupe([2]i64, &.{ .{ hole[0], outer[1] }, .{ outer[2], outer[1] }, .{ outer[2], outer[3] }, .{ outer[0], outer[3] }, .{ outer[0], outer[1] }, .{ hole[0], outer[1] }, .{ hole[0], hole[1] }, .{ hole[0], hole[3] }, .{ hole[2], hole[3] }, .{ hole[2], hole[1] }, .{ hole[0], hole[1] } }));
        } else {
            for ([_][4]i64{ .{ outer[0], outer[1], outer[2], hole[1] }, .{ outer[0], hole[3], outer[2], outer[3] }, .{ outer[0], hole[1], hole[0], hole[3] }, .{ hole[2], hole[1], outer[2], hole[3] } }) |b| try out.append(a, try box(a, b));
        }
        lo += wall + rng.range(0, 5) * 10;
    }
}

fn box(a: Allocator, b: [4]i64) ![]const [2]i64 {
    return a.dupe([2]i64, &.{ .{ b[0], b[1] }, .{ b[2], b[1] }, .{ b[2], b[3] }, .{ b[0], b[3] } });
}

/// The structure whose square holds a marker.
fn indexOf(at: [2]i64) u32 {
    return @intCast(@divFloor(at[1], pitch) * per_row + @divFloor(at[0], pitch));
}

// ---- tests ----

test "KLayout keeps the same figures by hole count on random rings" {
    // Oracle: KLayout's `with_holes` after its own merge (klayout_holes.rb),
    // figure by figure. The structures must hold figures of no hole, one,
    // and more.
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var rng = Rng.init(0x401E5);
    var layout: common.Layout = .{};
    defer layout.deinit();
    var input: std.Io.Writer.Allocating = .init(a);
    var polys: std.ArrayList([]const [2]i64) = .empty;
    for (0..structures) |i| {
        const index: u32 = @intCast(i);
        try structure(a, &rng, index, &polys);
        try input.writer.print("S {d}\n", .{index});
        const x0 = @as(i64, index % per_row) * pitch;
        const y0 = @as(i64, index / per_row) * pitch;
        for (polys.items) |p| {
            const moved = try a.alloc([2]i64, p.len);
            for (moved, p) |*m, q| m.* = .{ q[0] + x0, q[1] + y0 };
            if (moved.len == 4) try layout.polygon("met1", moved) else {
                assert(moved.len == slit_ring_len);
                try layout.polygon("met1", moved[1..5]);
                try layout.polygon("met1", moved[6..10]);
            }
            try input.writer.writeByte('P');
            for (moved) |m| try input.writer.print(" {d} {d}", .{ m[0], m[1] });
            try input.writer.writeByte('\n');
        }
    }
    var ours: Table = @splat(@splat(.empty));
    var r = try common.run(try common.newDeck(a, &.{"met1"}, rules), &layout);
    defer r.deinit();
    for (compared) |id| {
        const row = r.row(id);
        try testing.expect(row.outcome == .ran);
        for (row.findings) |f| try add(&ours, a, id, indexOf(f.at), @intCast(f.measured.raw));
    }

    var theirs: Table = @splat(@splat(.empty));
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "mirror.rb", .data = @embedFile("klayout_holes.rb") });
    try tmp.dir.writeFile(io, .{ .sub_path = "structures.txt", .data = input.written() });
    var diag: testgen.oracle.Diagnostic = .{};
    const stdout = try testgen.oracle.run(a, io, tmp.dir, &.{ "klayout", "-b", "-r", "mirror.rb", "-rd", "input=structures.txt" }, 600, &diag);
    var lines = std.mem.tokenizeScalar(u8, stdout, '\n');
    while (lines.next()) |line| {
        var f = std.mem.tokenizeScalar(u8, line, ' ');
        const rule = f.next() orelse return error.TestBadMirrorLine;
        const index = try std.fmt.parseInt(u32, f.next() orelse return error.TestBadMirrorLine, 10);
        try add(&theirs, a, rule, index, try std.fmt.parseInt(i64, f.next() orelse return error.TestBadMirrorLine, 10));
    }
    var problems: u32 = 0;
    for (compared, &ours, &theirs) |id, *mine, *other| {
        var kept: usize = 0;
        for (mine, other, 0..) |g, t, i| {
            std.mem.sort(i64, g.items, {}, std.sort.asc(i64));
            std.mem.sort(i64, t.items, {}, std.sort.asc(i64));
            kept += t.items.len;
            if (std.mem.eql(i64, g.items, t.items)) continue;
            problems += 1;
            std.debug.print("{s} {d}: gpurify {any}, klayout {any}\n", .{ id, i, g.items, t.items });
        }
        if (kept < 40) std.debug.print("{s}: klayout keeps {d} figures only\n", .{ id, kept });
        try testing.expect(kept >= 40);
    }

    try testing.expectEqual(@as(u32, 0), problems);
}
