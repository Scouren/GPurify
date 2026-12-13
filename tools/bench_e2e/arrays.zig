//! `bench-e2e --array counted|quiet`: an interacting `n` x `n` array
//! (testgen/tiles.zig) from 10^2 to 10^8 elements, DRC flat and per cell,
//! each report's count per rule checked against the construction: a wrong
//! count fails the benchmark. In: the sweep's options. Out: one row per
//! size, tool and thread count on stdout, as the shape sweep prints them.
//!
//! The flat rows stop at the machine's memory (the last flat peak scaled
//! by the shape count) or the flat cap; the per-cell rows go on to 10^8
//! elements, also judged by their own last peak. With `--klayout`, KLayout
//! deep runs the same two rules on the same file up to
//! `--klayout-max-shapes` flat shapes.
//!
//! Contents:
//! - `pub fn sweep(gpa: Allocator, io: Io, root: Io.Dir, tile: Tile, o: Sweep, out: *Io.Writer) !bool`
//! - `pub const Sweep = struct`

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const assert = std.debug.assert;
const ingest = @import("ingest");
const gpurify = @import("gpurify");
const testgen = @import("testgen");
const tiles = testgen.tiles;
const Tile = tiles.Tile;
const answer = testgen.synth.answer;
const pipeline = @import("pipeline.zig");
const klayout = @import("klayout.zig");

/// What the sweep reads from the command line.
pub const Sweep = struct {
    threads: u16,
    max_shapes: u64,
    reserve_gb: f64,
    klayout: bool,
    klayout_max_shapes: u64,
    available: *const fn (io: Io) ?u64,
};

/// The array sides: 10^2 to 10^8 elements, a half decade apart.
const sides = [_]u16{ 10, 32, 100, 316, 1000, 3162, 10000 };

/// Growth allowed over a linear extrapolation of peak memory.
const memory_slack = 1.15;

/// Runs the sweep (module doc); false when a report's count was wrong.
pub fn sweep(gpa: Allocator, io: Io, root: Io.Dir, tile: Tile, o: Sweep, out: *Io.Writer) !bool {
    assert(o.threads > 0);
    try out.print("array: an n x n array of the {t} tile (testgen/tiles.zig), rules a.width and a.space; counts checked against the construction\n\n", .{tile});
    try out.print("  {s:>9} {s:>12} {s:<13} {s:>3} {s:>8} {s:>8} {s:>8} {s:>9} {s:>8}  {s}\n", .{ "elements", "flat shapes", "tool", "thr", "read s", "flat s", "check s", "total s", "peak MB", "answer" });
    var last: [2]?struct { shapes: u64, peak: u64 } = @splat(null);
    for (sides) |n| {
        const elements = @as(u64, n) * n;
        const shapes = 2 * elements;
        if (shapes > o.max_shapes) {
            try out.print("\nstopped: {d} elements is {d} flat shapes, past --max-shapes {d}\n", .{ elements, shapes, o.max_shapes });
            break;
        }
        var arena_state: std.heap.ArenaAllocator = .init(gpa);
        defer arena_state.deinit();
        const arena = arena_state.allocator();
        const name = try std.fmt.allocPrint(arena, "array{d}", .{n});
        try root.createDirPath(io, name);
        defer root.deleteTree(io, name) catch {};
        var dir = try root.openDir(io, name, .{});
        defer dir.close(io);
        try writeFiles(arena, io, dir, n, tile);
        const want = tiles.counted(n, tile);
        for ([_]gpurify.hier_drc.Mode{ .flat, .hierarchical }) |mode| {
            const label = if (mode == .flat) "gpurify" else "gpurify hier";
            if (mode == .flat and shapes > ingest.layout.max_flat_polygons) {
                try out.print("  {d:>9} {d:>12} {s:<13} limit hit: the flat cap (2^28 polygons)\n", .{ elements, shapes, label });
                continue;
            }
            if (last[@backingInt(mode)]) |l| {
                const need = @as(f64, @floatFromInt(l.peak)) * @as(f64, @floatFromInt(shapes)) / @as(f64, @floatFromInt(l.shapes)) * memory_slack;
                const free = @as(f64, @floatFromInt(o.available(io) orelse 0)) - o.reserve_gb * (1 << 30);
                if (need > free) {
                    try out.print("  {d:>9} {d:>12} {s:<13} limit hit: this machine's memory (about {d:.1} GB needed)\n", .{ elements, shapes, label, need / (1 << 30) });
                    continue;
                }
            }
            var peak: u64 = 0;
            for ([_]u16{ 1, o.threads }) |thr| {
                const t = try pipeline.run(gpa, arena, io, dir, thr, mode, false);
                const got = countOf(t.found);
                const total = t.ms[0] + t.ms[1] + t.ms[2] + t.ms[3] + t.ms[4];
                try out.print("  {d:>9} {d:>12} {s:<13} {d:>3} {d:>8.3} {d:>8.3} {d:>8.3} {d:>9.3}", .{ elements, shapes, label, thr, t.ms[0] / 1000, t.ms[1] / 1000, t.ms[3] / 1000, total / 1000 });
                if (!try tail(out, t.peak_rss, want, got)) return false;
                peak = @max(peak, t.peak_rss orelse 0);
            }
            last[@backingInt(mode)] = .{ .shapes = shapes, .peak = peak };
        }
        if (o.klayout and shapes <= o.klayout_max_shapes) {
            const t = try klayout.run(arena, io, dir, "deep", o.threads);
            try out.print("  {d:>9} {d:>12} {s:<13} {d:>3} {s:>8} {s:>8} {s:>8} {d:>9.3}", .{ elements, shapes, "klayout deep", o.threads, "-", "-", "-", t.ms / 1000 });
            if (!try tail(out, t.peak_rss, want, countOf(t.found))) return false;
        }
    }
    return true;
}

// ---- private ----

/// The array, deck and KLayout script into `dir` under the names the
/// pipeline and the KLayout runner read.
fn writeFiles(arena: Allocator, io: Io, dir: Io.Dir, n: u16, tile: Tile) !void {
    var gds: std.ArrayList(u8) = .empty;
    try testgen.gds.writeLibrary(arena, try tiles.cellsOf(arena, n, tile), &gds);
    try dir.writeFile(io, .{ .sub_path = "synth.gds", .data = gds.items });
    try dir.writeFile(io, .{ .sub_path = "synth.deck", .data = tiles.deck_text });
    try dir.writeFile(io, .{ .sub_path = "synth.drc", .data = tiles.klayout_script });
}

/// Findings per rule; a rule that did not run counts as a stray width.
fn countOf(found: answer.Found) tiles.Counts {
    var c: tiles.Counts = .{ .width = 0, .space = 0 };
    for (found.rule) |rule| {
        if (std.mem.eql(u8, rule, "a.space")) c.space += 1 else c.width += 1;
    }
    assert(c.width + c.space == found.rule.len);
    return c;
}

/// The row's peak and answer; false, after saying so, when `got` is not `want`.
fn tail(out: *Io.Writer, peak: ?u64, want: tiles.Counts, got: tiles.Counts) !bool {
    if (peak) |p| try out.print(" {d:>8.0}", .{@as(f64, @floatFromInt(p)) / (1 << 20)}) else try out.print(" {s:>8}", .{"-"});
    const ok = std.meta.eql(want, got);
    if (ok) {
        try out.print("  ok {d}+{d}\n", .{ got.width, got.space });
    } else try out.print("  WRONG: width {d} space {d}, construction {d} and {d}\n", .{ got.width, got.space, want.width, want.space });
    try out.flush();
    return ok;
}
