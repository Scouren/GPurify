//! `zig build bench-e2e`: end-to-end DRC on synthetic layouts of 10^4 flat
//! shapes and up (tests/testgen/synth), timed per phase on one CPU thread
//! and on every thread, each report checked against the layout's injected
//! violation list: a benchmark that returns a wrong answer fails (exit 1).
//! In: `--out <dir>` (the build step passes a cache directory), and
//! optionally `--seed <n>`, `--max-shapes <n>` (default 1e9),
//! `--reserve-gb <n>` (memory kept free for other work, default 6), `--klayout`,
//! `--klayout-max-shapes <n>` (default 1e7), `--wide-fill` (draw each
//! dense block as one block-wide square) and `--hierarchy` (also run the
//! DRC per cell, `gpurify hier` rows). Out: one table on stdout.
//!
//! The sweep stops, saying which limit it hit, at the first size past the
//! tool's flat cap (GPurify is run and must refuse it, `TooManyPolygons`)
//! or past this machine's memory (the last size's peak, scaled by the flat
//! shape count, over what `/proc/meminfo` says is available). With
//! `--klayout`, KLayout runs the same rules on the same file flat (one
//! thread), tiled and deep (every thread); its findings must match the
//! injected list too, and its wall time and peak memory print beside ours.
//!
//! Contents:
//! - `pub fn main(init: std.process.Init) !u8`

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const ingest = @import("ingest");
const gpurify = @import("gpurify");
const synth = @import("testgen").synth;
const answer = synth.answer;
const pipeline = @import("pipeline.zig");
const klayout = @import("klayout.zig");

/// What the command line asks for.
const Options = struct {
    out: []const u8 = "",
    seed: u64 = 1,
    max_shapes: u64 = 1_000_000_000,
    reserve_gb: f64 = 6,
    klayout: bool = false,
    klayout_max_shapes: u64 = 10_000_000,
    wide_fill: bool = false,
    hierarchy: bool = false,
};

/// The sweep's target flat shape counts.
const targets = [_]u64{ 10_000, 100_000, 1_000_000, 3_000_000, 10_000_000, 30_000_000, 100_000_000, 300_000_000, 1_000_000_000 };

/// Growth allowed over a linear extrapolation of peak memory.
const memory_slack = 1.15;

pub fn main(init: std.process.Init) !u8 {
    const gpa = std.heap.smp_allocator;
    const io = init.io;
    var buf: [4096]u8 = undefined;
    var stdout = Io.File.stdout().writer(io, &buf);
    const out = &stdout.interface;
    const options = parseArgs(try init.minimal.args.toSlice(init.arena.allocator())) orelse return 2;
    const threads: u16 = @intCast(@min(std.Thread.getCpuCount() catch 1, 64));
    const cwd = Io.Dir.cwd();
    try cwd.createDirPath(io, options.out);
    var root = try cwd.openDir(io, options.out, .{});
    defer root.close(io);

    try out.print("gpurify bench-e2e: DRC end to end on synthetic layouts (tests/testgen/synth), seed {d}{s}\n", .{ options.seed, if (options.wide_fill) ", dense blocks as one wide square" else "" });
    try out.print("machine: {d} CPU threads, {d:.1} GB memory available; files in {s}\n", .{ threads, gib(memAvailable(io) orelse 0), options.out });
    try out.print("rules: m1 width, m1 space, v1-in-m1 enclosure, m1 area, m1 window density min and max; every report is checked against the injected list\n\n", .{});
    try out.print("  {s:>8} {s:>12} {s:<13} {s:>3} {s:>8} {s:>8} {s:>8} {s:>8} {s:>8} {s:>9} {s:>8} {s:>12}  {s}\n", .{ "target", "flat shapes", "tool", "thr", "read s", "flat s", "nets s", "check s", "report s", "total s", "peak MB", "shapes/s", "answer" });
    try out.flush();

    var last: ?struct { shapes: u64, peak: u64 } = null;
    var wrong = false;
    var at_cap = false;
    for (targets) |target| {
        if (target > options.max_shapes) {
            try out.print("\nstopped: the next size, {d} shapes, is past --max-shapes {d}\n", .{ target, options.max_shapes });
            break;
        }
        var arena_state: std.heap.ArenaAllocator = .init(gpa);
        defer arena_state.deinit();
        const arena = arena_state.allocator();
        const s = try synth.generate(arena, .{ .seed = options.seed, .shapes = target, .wide_fill = options.wide_fill });
        const name = try std.fmt.allocPrint(arena, "{d}", .{target});
        try root.createDirPath(io, name);
        var dir = try root.openDir(io, name, .{});
        defer dir.close(io);
        try writeFiles(arena, io, dir, &s);

        // The flat cap: probed after the loop.
        if (s.flat_shapes > ingest.layout.max_flat_polygons) {
            at_cap = true;
            break;
        }
        // The machine: the last peak, scaled by the shape count.
        if (last) |l| {
            const need = @as(f64, @floatFromInt(l.peak)) * @as(f64, @floatFromInt(s.flat_shapes)) / @as(f64, @floatFromInt(l.shapes)) * memory_slack;
            const free = @as(f64, @floatFromInt(memAvailable(io) orelse 0)) - options.reserve_gb * (1 << 30);
            if (need > free) {
                try out.print("\nstopped at {d} ({d} flat shapes): limit hit: this machine's memory. {d} shapes peaked at {d:.2} GB, so this size needs about {d:.1} GB; {d:.1} GB is available beyond the {d} GB reserve\n", .{ target, s.flat_shapes, l.shapes, gib(l.peak), need / (1 << 30), @max(free, 0) / (1 << 30), options.reserve_gb });
                break;
            }
        }

        const expected = try answer.expectedNames(arena, s.kind, s.box);
        var peak: u64 = 0;
        const modes: []const gpurify.hier_drc.Mode = if (options.hierarchy) &.{ .flat, .hierarchical } else &.{.flat};
        for (modes) |mode| for ([_]u16{ 1, threads }) |n| {
            const t = try pipeline.run(gpa, arena, io, dir, n, mode);
            const ok = try verdict(arena, out, &s, expected, t.found);
            wrong = wrong or !ok;
            var total: f64 = 0;
            for (t.ms) |ms| total += ms;
            try out.print("  {d:>8} {d:>12} {s:<13} {d:>3}", .{ target, s.flat_shapes, if (mode == .flat) "gpurify" else "gpurify hier", n });
            for (t.ms) |ms| try out.print(" {d:>8.3}", .{ms / 1000});
            try row(out, total, t.peak_rss, s.flat_shapes, ok, expected.len);
            try memoryLine(out, &t);
            peak = @max(peak, t.peak_rss orelse 0);
            if (!ok) return 1;
        };
        last = .{ .shapes = s.flat_shapes, .peak = peak };

        if (options.klayout and s.flat_shapes <= options.klayout_max_shapes) {
            for ([_]struct { []const u8, u16 }{ .{ "flat", 1 }, .{ "tiled", threads }, .{ "deep", threads } }) |m| {
                const t = try klayout.run(arena, io, dir, m[0], m[1]);
                const ok = try verdict(arena, out, &s, expected, t.found);
                wrong = wrong or !ok;
                var tool: [16]u8 = undefined;
                const label = std.fmt.bufPrint(&tool, "klayout {s}", .{m[0]}) catch unreachable;
                try out.print("  {d:>8} {d:>12} {s:<13} {d:>3} {s:>8} {s:>8} {s:>8} {s:>8} {s:>8}", .{ target, s.flat_shapes, label, m[1], "-", "-", "-", "-", "-" });
                try row(out, t.ms, t.peak_rss, s.flat_shapes, ok, expected.len);
            }
        }
    }
    if (!try probeCap(gpa, io, root, options, at_cap, out)) return 1;
    try out.print("\nanswer: \"ok n\" means the report named exactly the n injected violations, by rule and place\n", .{});
    try out.flush();
    return if (wrong) 1 else 0;
}

// ---- private ----

/// The options, or null after printing why they cannot be read.
fn parseArgs(argv: []const []const u8) ?Options {
    var o: Options = .{};
    var i: usize = 1;
    while (i < argv.len) : (i += 1) {
        const flag = argv[i];
        if (std.mem.eql(u8, flag, "--klayout") or std.mem.eql(u8, flag, "--wide-fill") or std.mem.eql(u8, flag, "--hierarchy")) {
            switch (flag[2]) {
                'k' => o.klayout = true,
                'w' => o.wide_fill = true,
                else => o.hierarchy = true,
            }
            continue;
        }
        i += 1;
        if (i == argv.len) return usage(flag, "needs a value");
        const value = argv[i];
        if (std.mem.eql(u8, flag, "--out")) {
            o.out = value;
        } else if (std.mem.eql(u8, flag, "--seed")) {
            o.seed = std.fmt.parseInt(u64, value, 0) catch return usage(flag, value);
        } else if (std.mem.eql(u8, flag, "--reserve-gb")) {
            o.reserve_gb = std.fmt.parseFloat(f64, value) catch return usage(flag, value);
        } else if (std.mem.eql(u8, flag, "--max-shapes") or std.mem.eql(u8, flag, "--klayout-max-shapes")) {
            const n = std.fmt.parseFloat(f64, value) catch return usage(flag, value);
            if (!(n >= 0 and n <= 1e15)) return usage(flag, value);
            if (flag.len == "--max-shapes".len) o.max_shapes = @intFromFloat(n) else o.klayout_max_shapes = @intFromFloat(n);
        } else return usage(flag, "is not an option");
    }
    if (o.out.len == 0) return usage("--out", "is required");
    return o;
}

fn usage(flag: []const u8, why: []const u8) ?Options {
    std.debug.print("bench-e2e: {s}: {s}\nusage: bench-e2e --out <dir> [--seed n] [--max-shapes n] [--reserve-gb n] [--klayout] [--klayout-max-shapes n] [--wide-fill] [--hierarchy]\n", .{ flag, why });
    return null;
}

/// The first sweep size past the flat cap, which GPurify must refuse
/// before it allocates (`error.TooManyPolygons`): the limit the sweep hit
/// when `hit`, else the one past where it stopped. False if GPurify ran it.
fn probeCap(gpa: Allocator, io: Io, root: Io.Dir, options: Options, hit: bool, out: *Io.Writer) !bool {
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    for (targets) |target| {
        const s = try synth.generate(arena, .{ .seed = options.seed, .shapes = target, .wide_fill = options.wide_fill });
        if (s.flat_shapes <= ingest.layout.max_flat_polygons) continue;
        const name = try std.fmt.allocPrint(arena, "{d}", .{target});
        try root.createDirPath(io, name);
        var dir = try root.openDir(io, name, .{});
        defer dir.close(io);
        try writeFiles(arena, io, dir, &s);
        if (pipeline.run(gpa, arena, io, dir, 1, .flat)) |_| {
            try out.print("\nwrong: {d} flat shapes is past the flat cap, yet GPurify ran it\n", .{s.flat_shapes});
            return false;
        } else |e| if (e != error.TooManyPolygons) return e;
        if (hit) {
            try out.print("\nstopped at {d} ({d} flat shapes): limit hit: the tool's flat cap", .{ target, s.flat_shapes });
        } else try out.print("\nbeyond the stop, at {d} ({d} flat shapes), the tool's flat cap holds", .{ target, s.flat_shapes });
        try out.print(": GPurify refuses past 2^28 = {d} polygons (error.TooManyPolygons, src/ingest/flat_count.zig)\n", .{ingest.layout.max_flat_polygons});
        return true;
    }
    unreachable; // the last target is past the cap
}

/// The layout, deck and KLayout script for `s`, into `dir`.
fn writeFiles(arena: Allocator, io: Io, dir: Io.Dir, s: *const synth.Synth) !void {
    var gds: std.ArrayList(u8) = .empty;
    try synth.writeGds(arena, s, &gds);
    try dir.writeFile(io, .{ .sub_path = "synth.gds", .data = gds.items });
    var text: Io.Writer.Allocating = .init(arena);
    try synth.scripts.deckText(&text.writer, s.window);
    try dir.writeFile(io, .{ .sub_path = "synth.deck", .data = text.written() });
    text.clearRetainingCapacity();
    try synth.scripts.klayoutScript(&text.writer, s.die, s.window, s.blocks);
    try dir.writeFile(io, .{ .sub_path = "synth.drc", .data = text.written() });
}

/// Whether `found` names exactly the injected list; if not, prints both
/// lists (at most 20 lines each) under the table.
fn verdict(arena: Allocator, out: *Io.Writer, s: *const synth.Synth, expected: []const []const u8, found: answer.Found) !bool {
    const got = try answer.foundNames(arena, s.kind, s.box, found);
    const same = expected.len == got.len and for (expected, got) |e, g| {
        if (!std.mem.eql(u8, e, g)) break false;
    } else true;
    if (same) return true;
    try out.print("\nwrong answer: expected {d} findings, got {d}\n  expected:\n", .{ expected.len, got.len });
    for (expected[0..@min(expected.len, 20)]) |e| try out.print("    {s}\n", .{e});
    try out.print("  got:\n", .{});
    for (got[0..@min(got.len, 20)]) |g| try out.print("    {s}\n", .{g});
    return false;
}

/// The row's tail: total seconds, peak MB, shapes per second, the answer.
fn row(out: *Io.Writer, total_ms: f64, peak: ?u64, shapes: u64, ok: bool, n: usize) !void {
    try out.print(" {d:>9.3}", .{total_ms / 1000});
    if (peak) |p| try out.print(" {d:>8.0}", .{@as(f64, @floatFromInt(p)) / (1 << 20)}) else try out.print(" {s:>8}", .{"-"});
    try out.print(" {d:>12.0}  {s} {d}\n", .{ @as(f64, @floatFromInt(shapes)) / (total_ms / 1000), if (ok) "ok" else "WRONG", n });
    try out.flush();
}

/// Where a run's memory sat: resident MB after each phase, the flat
/// store's own columns, and the peak.
fn memoryLine(out: *Io.Writer, t: *const pipeline.Timed) !void {
    try out.print("  {s:>8} {s:>12} resident MB after", .{ "", "" });
    for (t.rss, std.enums.values(pipeline.Phase)) |r, phase| {
        if (r) |bytes| try out.print(" {s} {d:.0},", .{ @tagName(phase), mb(bytes) }) else try out.print(" {s} -,", .{@tagName(phase)});
    }
    try out.print(" flat store {d:.0}, peak {d:.0}\n", .{ mb(t.store_bytes), mb(t.peak_rss orelse 0) });
}

fn mb(bytes: u64) f64 {
    return @as(f64, @floatFromInt(bytes)) / (1 << 20);
}

/// `MemAvailable` from `/proc/meminfo`, in bytes; null where it is absent.
fn memAvailable(io: Io) ?u64 {
    var buf: [8192]u8 = undefined;
    const info = Io.Dir.cwd().readFile(io, "/proc/meminfo", &buf) catch return null;
    const at = std.mem.indexOf(u8, info, "MemAvailable:") orelse return null;
    var fields = std.mem.tokenizeAny(u8, info[at + "MemAvailable:".len ..], " \t\n");
    const kb = std.fmt.parseInt(u64, fields.next() orelse return null, 10) catch return null;
    return kb * 1024;
}

fn gib(bytes: u64) f64 {
    return @as(f64, @floatFromInt(bytes)) / (1 << 30);
}
