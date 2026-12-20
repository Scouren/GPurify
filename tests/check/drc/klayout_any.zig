//! KLayout as the second checker of the any-angle kinds (D02, D03) on
//! curved and any-angle structures: width, space and LEF's diagonal
//! width, space and edge length, on random triangles, slanted boxes
//! (sides along `(a, b)` for small whole `a`, `b`) and circles flattened
//! by `geom.arc`, against the same rules stated in KLayout's own
//! operations (klayout_any.rb says which operation states which reading).
//! Per rule and structure the least value each tool reports is compared;
//! every structure where the two differ is a line of
//! tests/xcheck/anyangle.differences.tsv with its cause; an unrecorded
//! difference, or a recorded one that is gone, fails
//! (`-Dupdate-goldens=true` rewrites the file for review and fails).
//! Built only with `-Dcomparison-tests=true`; it fails, never skips, when
//! `klayout` is not on `PATH`.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const paths = @import("paths");
const testgen = @import("testgen");
const common = @import("common.zig");
const Rng = testgen.Rng;
const io = testing.io;

/// Structures sit on a grid this far apart, each drawn within its first
/// 500 x 500, so no rule reaches from one to the next.
const pitch: i64 = 2000;
const per_row: u32 = 20;
const structures: u32 = 200;
const seeds = [_]u64{ 0xD02A, 0xD02B };
const ledger = "tests/xcheck/anyangle.differences.tsv";
const script = @embedFile("klayout_any.rb");

const rules =
    \\rule w width(met1) >= 60nm
    \\rule sp space(met1) >= 60nm
    \\rule dw diag_width(met1) >= 60nm
    \\rule ds diag_space(met1) >= 60nm
    \\rule de diag_edge_length(met1) >= 80nm
    \\
;
const rule_ids = [_][]const u8{ "w", "sp", "dw", "ds", "de" };

/// The least value per rule and structure, null where none.
const Table = struct {
    least: [rule_ids.len][structures]?i64 = @splat(@splat(null)),

    fn add(t: *Table, rule: []const u8, index: u32, value: i64) !void {
        const r = for (rule_ids, 0..) |id, k| {
            if (std.mem.eql(u8, id, rule)) break k;
        } else return error.TestUnexpectedRule;
        assert(index < structures);
        const old = t.least[r][index];
        t.least[r][index] = if (old) |o| @min(o, value) else value;
    }

    fn text(t: *const Table, a: Allocator, r: usize, index: u32) ![]const u8 {
        const v = t.least[r][index] orelse return "-";
        return std.fmt.allocPrint(a, "{d}", .{v});
    }
};

// ---- private ----

/// A structure: one to three met1 polygons in a 500 square, each a
/// triangle, a box slanted along `(a, b)`, a flattened circle or an axis
/// box.
fn structure(a: Allocator, rng: *Rng, out: *std.ArrayList([]const [2]i64)) !void {
    out.clearRetainingCapacity();
    for (0..@intCast(rng.range(1, 4))) |_| try out.append(a, try shape(a, rng));
}

fn shape(a: Allocator, rng: *Rng) ![]const [2]i64 {
    const x = rng.range(0, 250);
    const y = rng.range(0, 250);
    switch (rng.below(4)) {
        0 => while (true) { // A triangle of some area.
            const p = [3][2]i64{ .{ x, y }, .{ rng.range(0, 400), rng.range(0, 400) }, .{ rng.range(0, 400), rng.range(0, 400) } };
            const twice = (p[1][0] - p[0][0]) * (p[2][1] - p[0][1]) - (p[2][0] - p[0][0]) * (p[1][1] - p[0][1]);
            if (@abs(twice) >= 400) return ccw(a, &p);
        },
        1 => { // A box along (u0, u1), s long and t wide in steps of its length.
            const u = [2]i64{ rng.range(1, 8), rng.range(0, 8) };
            const s = rng.range(3, 30);
            const t = rng.range(1, 12);
            return ccw(a, &.{ .{ x, y }, .{ x + s * u[0], y + s * u[1] }, .{ x + s * u[0] - t * u[1], y + s * u[1] + t * u[0] }, .{ x - t * u[1], y + t * u[0] } });
        },
        2 => { // A circle, flattened.
            var ring: std.ArrayList([2]i64) = .empty;
            try geom.arc.circleInto(a, rng.range(15, 120), &ring);
            for (ring.items) |*p| p.* = .{ p[0] + x + 120, p[1] + y + 120 };
            return ring.items;
        },
        else => {
            const w = rng.range(10, 200);
            const h = rng.range(10, 200);
            return ccw(a, &.{ .{ x, y }, .{ x + w, y }, .{ x + w, y + h }, .{ x, y + h } });
        },
    }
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

/// Both tools on one seed's structures: a line per (rule, structure) where
/// their least values differ, as `rule  seed/index  gpurify  klayout`.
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
            const moved = try a.alloc([2]i64, p.len);
            for (moved, p) |*m, q| m.* = .{ q[0] + o[0], q[1] + o[1] };
            try layout.polygon("met1", moved);
            try input.writer.print("P met1", .{});
            for (moved) |m| try input.writer.print(" {d} {d}", .{ m[0], m[1] });
            try input.writer.writeByte('\n');
        }
    }
    var ours: Table = .{};
    var r = try common.run(try common.newDeck(a, &.{"met1"}, rules), &layout);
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
            try ours.add(id, line * per_row + col, @intCast(f.measured.raw));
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
        try theirs.add(rule, index, value);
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

test "any-angle DRC kinds: KLayout finds the same on random curved and slanted structures" {
    // Oracle: KLayout's own geometry engine and checks, each stating the
    // rule's reading (klayout_any.rb), the least value found by bisection
    // on the limit so KLayout decides it. Every difference is recorded with
    // its cause in tests/xcheck/anyangle.differences.tsv.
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
