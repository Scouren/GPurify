//! `zig build synth -- --seed <n> --shapes <n> --out <dir>`: one synthetic
//! benchmark layout (tests/testgen/synth) written to disk, for running
//! `gpurify drc` or KLayout on it by hand. In: a seed and a target flat
//! shape count (`1e6` style accepted). Out, in `<dir>`: `synth.gds`,
//! `synth.deck` (GPurify), `synth.drc` (KLayout:
//! `klayout -b -r synth.drc -rd input=synth.gds -rd report=r.lyrdb -rd mode=flat`)
//! and `expected.txt`, the injected violations one per line, sorted, as
//! the benchmark compares them. A line on stdout states the flat count.
//!
//! Contents:
//! - `pub fn main(init: std.process.Init) !u8`

const std = @import("std");
const Io = std.Io;
const testgen = @import("testgen");
const synth = testgen.synth;

pub fn main(init: std.process.Init) !u8 {
    const arena = init.arena.allocator();
    const io = init.io;
    const argv = try init.minimal.args.toSlice(arena);
    var spec: synth.Spec = .{ .seed = 1, .shapes = 1_000_000 };
    var out_dir: ?[]const u8 = null;
    var i: usize = 1;
    while (i + 1 < argv.len) : (i += 2) {
        const flag = argv[i];
        const value = argv[i + 1];
        if (std.mem.eql(u8, flag, "--seed")) {
            spec.seed = std.fmt.parseInt(u64, value, 0) catch return usage("bad --seed");
        } else if (std.mem.eql(u8, flag, "--shapes")) {
            const n = std.fmt.parseFloat(f64, value) catch return usage("bad --shapes");
            if (!(n >= 1 and n <= 1e12)) return usage("--shapes must be from 1 to 1e12");
            spec.shapes = @intFromFloat(n);
        } else if (std.mem.eql(u8, flag, "--out")) {
            out_dir = value;
        } else return usage("unknown flag");
    }
    if (i != argv.len) return usage("a flag without a value");
    const path = out_dir orelse return usage("--out is required");

    const s = try synth.generate(arena, spec);
    const cwd = Io.Dir.cwd();
    try cwd.createDirPath(io, path);
    var dir = try cwd.openDir(io, path, .{});
    defer dir.close(io);
    var gds: std.ArrayList(u8) = .empty;
    try synth.writeGds(arena, &s, &gds);
    try dir.writeFile(io, .{ .sub_path = "synth.gds", .data = gds.items });
    var text: Io.Writer.Allocating = .init(arena);
    try synth.scripts.deckText(&text.writer, s.window);
    try dir.writeFile(io, .{ .sub_path = "synth.deck", .data = text.written() });
    text.clearRetainingCapacity();
    try synth.scripts.klayoutScript(&text.writer, s.die, s.window, s.blocks);
    try dir.writeFile(io, .{ .sub_path = "synth.drc", .data = text.written() });
    text.clearRetainingCapacity();
    for (try synth.answer.expectedNames(arena, s.kind, s.box)) |name| try text.writer.print("{s}\n", .{name});
    try dir.writeFile(io, .{ .sub_path = "expected.txt", .data = text.written() });

    var buf: [256]u8 = undefined;
    var stdout = Io.File.stdout().writer(io, &buf);
    try stdout.interface.print("seed {d}: {d} flat shapes, {d} injected violations, {d} bytes of GDSII, in {s}\n", .{ spec.seed, s.flat_shapes, s.kind.len, gds.items.len, path });
    try stdout.interface.flush();
    return 0;
}

// ---- private ----

fn usage(why: []const u8) u8 {
    std.debug.print("synth: {s}\nusage: zig build synth -- --seed <n> --shapes <n> --out <dir>\n", .{why});
    return 2;
}
