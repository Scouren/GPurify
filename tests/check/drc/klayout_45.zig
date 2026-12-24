//! KLayout as the second checker of the DRC kinds extended to 45-degree
//! edges (D01): the edge kinds, the Euclidean region enclosure, the
//! opposite and adjacent enclosure, cut size, overlap, bend and the
//! one-axis sizing chain of the wide parts, and the counted `interacting`,
//! on random octilinear structures and a few drawn by hand, against the same rules stated in KLayout's own
//! operations (klayout_45.rb says which operation states which
//! reading). Findings are compared as name-and-place lists: per rule and
//! structure, the sorted values each tool reports. Every structure where
//! the two differ is a line of tests/xcheck/octilinear.differences.tsv with
//! its cause; an unrecorded difference, or a recorded one that is gone,
//! fails (`-Dupdate-goldens=true` rewrites the file for review and fails).
//! Built only with `-Dcomparison-tests=true`; it fails, never skips, when
//! `klayout` is not on `PATH`.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const paths = @import("paths");
const testgen = @import("testgen");
const common = @import("common.zig");
const Rng = testgen.Rng;
const io = testing.io;

/// Structures sit on a grid this far apart, each drawn within its first
/// 800 x 400, so no rule reaches from one to the next.
const pitch: i64 = 2000;
const per_row: u32 = 20;
const random: u32 = 200;
const structures: u32 = random + slotted.len;
const seeds = [_]u64{ 0xD01A, 0xD01B };
const ledger = "tests/xcheck/octilinear.differences.tsv";
const script = @embedFile("klayout_45.rb");

const rules =
    \\layer e1 = met1.edges()
    \\rule len length(e1) >= 60nm
    \\rule sp space(e1) >= 50nm
    \\rule w width(e1) >= 50nm
    \\rule fs facing_space(e1) >= 50nm
    \\rule fsp facing_space(e1; prl: 20nm) >= 50nm
    \\rule enc enclosure(e1, met2) >= 41nm
    \\rule ence enclosure(e1, met2, euclidean) >= 41nm
    \\rule encr enclosure(met1, met2, euclidean) >= 41nm
    \\rule encro enclosure(met1, met2, euclidean_outer) >= 41nm
    \\rule sepe space(met1, met2, euclidean) >= 41nm
    \\rule ov overlap(met1, met2) >= 40nm
    \\rule cs size(cut) == 100nm x 100nm
    \\rule bd bend(met1, met2)
    \\layer wsz_l = met1.sized(-20nm, 0nm).sized(0nm, -20nm).sized(20nm, 0nm).sized(0nm, 20nm)
    \\rule wsz area(wsz_l) >= 1000000nm2
    \\layer wch_l = wsz_l and met1
    \\rule wch area(wch_l) >= 1000000nm2
    \\layer two_l = met1.interacting(met2, 2, 2)
    \\rule two area(two_l) >= 1000000nm2
    \\layer notone_l = met1.not_interacting(met2, 1, 1)
    \\rule notone area(notone_l) >= 1000000nm2
    \\rule opp enclosure(met1, met2, opposite) >= 41nm
    \\rule adj enclosure(met1, met2, adjacent) >= 41nm
    \\
;
const rule_ids = [_][]const u8{ "len", "sp", "w", "fs", "fsp", "enc", "ence", "encr", "encro", "sepe", "ov", "cs", "bd", "wsz", "wch", "two", "notone", "opp", "adj" };
/// Rules whose findings are compared by count, not value.
const counted = [_][]const u8{ "enc", "bd" };

/// One polygon of a structure, counter-clockwise, in its own frame.
const Poly = struct { layer: []const u8, points: []const [2]i64 };

/// A bar 20 thick under a slot, or a hole, whose far side runs at 45 degrees:
/// (100, 30) of it is 30 from the bar's bottom, through the empty part, so
/// `width` reads the bar, 20, and never the 30. The slot stands four ways
/// round, so that either edge of the pair comes first in its ring.
const slot = [_][2]i64{ .{ 0, 0 }, .{ 400, 0 }, .{ 400, 20 }, .{ 100, 20 }, .{ 100, 30 }, .{ 200, 130 }, .{ 400, 130 }, .{ 400, 200 }, .{ 0, 200 } };
const slotted = [_][]const Poly{
    &.{.{ .layer = "met1", .points = &slot }},
    &.{.{ .layer = "met1", .points = &quarters(1) }},
    &.{.{ .layer = "met1", .points = &quarters(2) }},
    &.{.{ .layer = "met1", .points = &quarters(3) }},
    // The hole: the slot closed on the right.
    &.{ .{ .layer = "met1", .points = &slot }, .{ .layer = "met1", .points = &.{ .{ 300, 0 }, .{ 400, 0 }, .{ 400, 200 }, .{ 300, 200 } } } },
};

/// `values[rule][index]`, each list sorted, joined by commas ("-" if empty).
const Table = struct {
    lists: [rule_ids.len][structures]std.ArrayList(i64) = @splat(@splat(.empty)),

    fn add(t: *Table, a: Allocator, rule: []const u8, index: u32, value: i64) !void {
        const r = for (rule_ids, 0..) |id, k| {
            if (std.mem.eql(u8, id, rule)) break k;
        } else return error.TestUnexpectedRule;
        assert(index < structures);
        try t.lists[r][index].append(a, if (isCounted(rule)) 1 else value);
    }

    fn text(t: *Table, a: Allocator, r: usize, index: u32) ![]const u8 {
        const list = t.lists[r][index].items;
        if (list.len == 0) return "-";
        std.mem.sort(i64, list, {}, std.sort.asc(i64));
        var out: std.Io.Writer.Allocating = .init(a);
        for (list, 0..) |v, k| try out.writer.print("{s}{d}", .{ if (k == 0) "" else ",", v });
        return out.written();
    }
};

// ---- private ----

/// `slot` turned `n` quarters about the middle of a 400 square.
fn quarters(n: u32) [slot.len][2]i64 {
    var out = slot;
    for (0..n) |_| for (&out) |*p| {
        const x, const y = p.*;
        p.* = .{ 400 - y, x };
    };
    return out;
}

/// A structure's polygons: one to three on met1 and up to two on met2 in
/// a 400 square, mixing axis boxes with shapes that have 45-degree edges
/// (triangles: acute corners; chamfered boxes: obtuse; rising and falling
/// bands: opposite slopes), and a cut at x 600 in one structure of three.
/// Every 45-degree line in a structure has `x + y` of one parity, so two
/// such lines cross on the grid and merging stays exact; an axis box has
/// any coordinates, so a gap to a 45-degree edge can end half a unit off
/// the grid.
fn structure(a: Allocator, rng: *Rng, out: *std.ArrayList(Poly)) !void {
    out.clearRetainingCapacity();
    const parity = rng.range(0, 2);
    const n1 = rng.range(1, 4);
    const n2 = rng.range(0, 3);
    for (0..@intCast(n1 + n2)) |k| {
        const layer = if (k < n1) "met1" else "met2";
        try out.append(a, .{ .layer = layer, .points = try shape(a, rng, parity) });
    }
    if (rng.below(3) == 0) try out.append(a, .{ .layer = "cut", .points = try cut(a, rng) });
}

fn shape(a: Allocator, rng: *Rng, parity: i64) ![]const [2]i64 {
    var x = rng.range(0, 300);
    const y = rng.range(0, 300);
    const family = rng.below(5);
    if (family == 0) {
        const w = rng.range(10, 200);
        const h = rng.range(10, 200);
        return ccw(a, &.{ .{ x, y }, .{ x + w, y }, .{ x + w, y + h }, .{ x, y + h } });
    }
    if (@mod(x + y, 2) != parity) x += 1;
    const even = struct {
        fn draw(r: *Rng, lo: i64, hi: i64) i64 {
            return 2 * r.range(@divTrunc(lo, 2), @divTrunc(hi, 2));
        }
    }.draw;
    switch (family) {
        1 => { // A right isosceles triangle, its right angle at one of four corners.
            const l = even(rng, 20, 200);
            const corner = rng.below(4);
            const sx: i64 = if (corner & 1 == 0) 1 else -1;
            const sy: i64 = if (corner & 2 == 0) 1 else -1;
            return ccw(a, &.{ .{ x, y }, .{ x + sx * l, y }, .{ x, y + sy * l } });
        },
        2 => { // A box with each corner chamfered by 0 or an even step.
            const w = even(rng, 40, 200);
            const h = even(rng, 40, 200);
            var c: [4]i64 = undefined;
            for (&c) |*ci| ci.* = if (rng.below(3) == 0) 0 else even(rng, 2, @min(w, h) - 2);
            // Two chamfers along one side may not overlap.
            if (c[0] + c[1] >= w or c[2] + c[3] >= w or c[1] + c[2] >= h or c[3] + c[0] >= h) @memset(&c, 0);
            var pts: std.ArrayList([2]i64) = .empty;
            const corners = [4][2]i64{ .{ x, y }, .{ x + w, y }, .{ x + w, y + h }, .{ x, y + h } };
            const into = [4][2]i64{ .{ 1, 1 }, .{ -1, 1 }, .{ -1, -1 }, .{ 1, -1 } };
            for (corners, into, c, 0..) |p, d, ci, i| {
                // Arriving along the previous side, leaving along the next.
                const vertical_in = i % 2 == 0;
                if (ci == 0) {
                    try pts.append(a, p);
                } else if (vertical_in) {
                    try pts.appendSlice(a, &.{ .{ p[0], p[1] + d[1] * ci }, .{ p[0] + d[0] * ci, p[1] } });
                } else {
                    try pts.appendSlice(a, &.{ .{ p[0] + d[0] * ci, p[1] }, .{ p[0], p[1] + d[1] * ci } });
                }
            }
            return ccw(a, pts.items);
        },
        3 => { // A band rising or falling at 45 degrees.
            const l = even(rng, 20, 200);
            const t = even(rng, 10, 120);
            const s: i64 = if (rng.below(2) == 0) 1 else -1;
            return ccw(a, &.{ .{ x, y }, .{ x + l, y + s * l }, .{ x + l, y + s * l + t }, .{ x, y + t } });
        },
        else => { // A diamond.
            const h = even(rng, 10, 120);
            return ccw(a, &.{ .{ x + h, y }, .{ x + 2 * h, y + h }, .{ x + h, y + 2 * h }, .{ x, y + h } });
        },
    }
}

/// A cut meant to be 100 x 100: right, a unit long or short, one corner cut
/// by one to three units, or a diamond in a 100 box.
fn cut(a: Allocator, rng: *Rng) ![]const [2]i64 {
    const x: i64 = 600;
    const y = rng.range(0, 200);
    return switch (rng.below(4)) {
        0 => ccw(a, &.{ .{ x, y }, .{ x + 100, y }, .{ x + 100, y + 100 }, .{ x, y + 100 } }),
        1 => blk: {
            const w = 100 + rng.range(-1, 2);
            const h = 100 + rng.range(-1, 2);
            break :blk ccw(a, &.{ .{ x, y }, .{ x + w, y }, .{ x + w, y + h }, .{ x, y + h } });
        },
        2 => blk: {
            const c = rng.range(1, 4);
            break :blk ccw(a, &.{ .{ x, y }, .{ x + 100, y }, .{ x + 100, y + 100 - c }, .{ x + 100 - c, y + 100 }, .{ x, y + 100 } });
        },
        else => ccw(a, &.{ .{ x + 50, y }, .{ x + 100, y + 50 }, .{ x + 50, y + 100 }, .{ x, y + 50 } }),
    };
}

/// `pts` as a counter-clockwise ring.
fn ccw(a: Allocator, pts: []const [2]i64) ![]const [2]i64 {
    var twice: i64 = 0;
    for (pts, 0..) |p, i| {
        const q = pts[(i + 1) % pts.len];
        twice += p[0] * q[1] - q[0] * p[1];
    }
    assert(twice != 0);
    const out = try a.dupe([2]i64, pts);
    if (twice < 0) std.mem.reverse([2]i64, out);
    return out;
}

fn origin(index: u32) [2]i64 {
    return .{ @as(i64, index % per_row) * pitch, @as(i64, index / per_row) * pitch };
}

fn isCounted(rule: []const u8) bool {
    for (counted) |c| if (std.mem.eql(u8, c, rule)) return true;
    return false;
}

/// Both tools on one seed's structures: a line per (rule, structure) where
/// their lists differ, as `rule  seed/index  gpurify  klayout`.
fn differences(a: Allocator, seed: u64, out: *std.ArrayList([]const u8)) !void {
    var rng = Rng.init(seed);
    var layout: common.Layout = .{};
    defer layout.deinit();
    var input: std.Io.Writer.Allocating = .init(a);
    var polys: std.ArrayList(Poly) = .empty;
    for (0..structures) |i| {
        const index: u32 = @intCast(i);
        if (index < random) {
            try structure(a, &rng, &polys);
        } else {
            polys.clearRetainingCapacity();
            try polys.appendSlice(a, slotted[index - random]);
        }
        const o = origin(index);
        try input.writer.print("S {d}\n", .{index});
        for (polys.items) |p| {
            const moved = try a.alloc([2]i64, p.points.len);
            for (moved, p.points) |*m, q| m.* = .{ q[0] + o[0], q[1] + o[1] };
            try layout.polygon(p.layer, moved);
            try input.writer.print("P {s}", .{p.layer});
            for (moved) |m| try input.writer.print(" {d} {d}", .{ m[0], m[1] });
            try input.writer.writeByte('\n');
        }
    }
    var ours: Table = .{};
    var r = try common.run(try common.newDeck(a, &.{ "met1", "met2", "cut" }, rules), &layout);
    defer r.deinit();
    for (rule_ids) |id| {
        const row = r.row(id);
        if (row.outcome != .ran) {
            std.debug.print("seed {x}: {s} did not run: {any}\n", .{ seed, id, row.outcome });
            return error.TestUnexpectedResult;
        }
        for (row.findings) |f| {
            const col: u32 = @intCast(@divFloor(f.at[0] + pitch / 4, pitch));
            const line: u32 = @intCast(@divFloor(f.at[1] + pitch / 4, pitch));
            try ours.add(a, id, line * per_row + col, @intCast(f.measured.raw));
        }
    }
    var theirs: Table = .{};
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "mirror.rb", .data = script });
    try tmp.dir.writeFile(io, .{ .sub_path = "structures.txt", .data = input.written() });
    var diag: testgen.oracle.Diagnostic = .{};
    const stdout = try testgen.oracle.run(a, io, tmp.dir, &.{ "klayout", "-b", "-r", "mirror.rb", "-rd", "input=structures.txt" }, 600, &diag);
    var lines = std.mem.tokenizeScalar(u8, stdout, '\n');
    while (lines.next()) |line| {
        var f = std.mem.tokenizeScalar(u8, line, ' ');
        const rule = f.next() orelse return error.TestBadMirrorLine;
        const index = try std.fmt.parseInt(u32, f.next() orelse return error.TestBadMirrorLine, 10);
        const value = try std.fmt.parseInt(i64, f.next() orelse return error.TestBadMirrorLine, 10);
        try theirs.add(a, rule, index, value);
    }
    for (rule_ids, 0..) |id, k| for (0..structures) |i| {
        const index: u32 = @intCast(i);
        const g = try ours.text(a, k, index);
        const t = try theirs.text(a, k, index);
        if (!std.mem.eql(u8, g, t)) try out.append(a, try std.fmt.allocPrint(a, "{s}\t{x}/{d}\t{s}\t{s}", .{ id, seed, index, g, t }));
    };
}

fn lessText(_: void, x: []const u8, y: []const u8) bool {
    return std.mem.order(u8, x, y) == .lt;
}

/// The first four columns of a ledger line: what is compared.
fn key(line: []const u8) []const u8 {
    var tabs: usize = 0;
    for (line, 0..) |ch, i| if (ch == '\t') {
        tabs += 1;
        if (tabs == 4) return line[0..i];
    };
    return line;
}

test "45-degree DRC kinds: KLayout finds the same on random octilinear structures" {
    // Oracle: KLayout's own geometry engine and checks, each stating the
    // rule's reading (klayout_45.rb); values it reports are worked
    // exactly from the original edges it paired. Every difference is
    // recorded with its cause in tests/xcheck/octilinear.differences.tsv.
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var found: std.ArrayList([]const u8) = .empty;
    for (seeds) |seed| try differences(a, seed, &found);
    std.mem.sort([]const u8, found.items, {}, lessText);
    const path = try std.fmt.allocPrint(a, "{s}/{s}", .{ paths.root, ledger });
    const text = std.Io.Dir.cwd().readFileAlloc(io, path, a, .unlimited) catch |err| switch (err) {
        error.FileNotFound => "",
        else => return err,
    };
    var header: std.ArrayList(u8) = .empty;
    var recorded: std.ArrayList([]const u8) = .empty;
    var lines = std.mem.tokenizeScalar(u8, text, '\n');
    while (lines.next()) |line| if (line[0] == '#') try header.print(a, "{s}\n", .{line}) else try recorded.append(a, line);
    if (paths.update_goldens) {
        for (found.items) |line| {
            const cause = for (recorded.items) |old| {
                if (std.mem.eql(u8, key(old), line)) break old[line.len..];
            } else "\t(cause to be written)";
            try header.print(a, "{s}{s}\n", .{ line, cause });
        }
        try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = header.items });
        std.debug.print("{s}: rewritten (-Dupdate-goldens); review it\n", .{ledger});
        return error.TestGoldenRewritten;
    }
    var problems: usize = 0;
    for (recorded.items) |old| {
        if (std.mem.indexOf(u8, old, "(cause to be written)") != null or key(old).len == old.len) {
            std.debug.print("{s}: no cause: {s}\n", .{ ledger, old });
            problems += 1;
        }
        const here = for (found.items) |line| {
            if (std.mem.eql(u8, key(old), line)) break true;
        } else false;
        if (!here) {
            std.debug.print("{s}: recorded difference gone: {s}\n", .{ ledger, old });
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
