//! KLayout as the second checker of the synthetic benchmark layouts: the
//! generator's KLayout script (testgen/synth/scripts.zig) run flat, tiled
//! and deep on the same GDSII must find exactly the injected list too.
//! Built only with `-Dcomparison-tests=true`; it fails, never skips, when
//! `klayout` is not on `PATH`.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const testgen = @import("testgen");
const synth = testgen.synth;
const answer = synth.answer;
const gpa = testing.allocator;
const io = testing.io;

/// KLayout's three evaluation modes, as the script's `-rd mode=` names them.
const modes = [_][]const u8{ "flat", "tiled", "deep" };

// ---- private ----

/// KLayout's findings on `s` in `mode`, read back from its report database.
fn klayout(arena: Allocator, s: *const synth.Synth, mode: []const u8) !answer.Found {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var script: std.Io.Writer.Allocating = .init(arena);
    try synth.scripts.klayoutScript(&script.writer, s.die, s.window, s.blocks);
    try tmp.dir.writeFile(io, .{ .sub_path = "synth.drc", .data = script.written() });
    var bytes: std.ArrayList(u8) = .empty;
    try synth.writeGds(arena, s, &bytes);
    try tmp.dir.writeFile(io, .{ .sub_path = "synth.gds", .data = bytes.items });
    var diag: testgen.oracle.Diagnostic = .{};
    const mode_arg = try std.fmt.allocPrint(arena, "mode={s}", .{mode});
    _ = try testgen.oracle.run(arena, io, tmp.dir, &.{ "klayout", "-b", "-r", "synth.drc", "-rd", "input=synth.gds", "-rd", "report=report.lyrdb", "-rd", mode_arg, "-rd", "threads=1" }, 600, &diag);
    return synth.scripts.readLyrdb(arena, try tmp.dir.readFileAlloc(io, "report.lyrdb", arena, .unlimited));
}

test "synthetic layouts: KLayout flat, tiled and deep find exactly the injected list" {
    // Oracle: construction (the injected markers), with KLayout as a second,
    // independent checker: its own geometry engine and its own reading of
    // the same six rules must agree with the list in every mode.
    for ([_]u64{ 1, 2 }) |seed| {
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        const a = arena.allocator();
        const s = try synth.generate(a, .{ .seed = seed, .shapes = 20_000 });
        const expected = try answer.expectedNames(a, s.kind, s.box);
        for (modes) |mode| {
            const got = try answer.foundNames(a, s.kind, s.box, try klayout(a, &s, mode));
            const same = expected.len == got.len and for (expected, got) |e, g| {
                if (!std.mem.eql(u8, e, g)) break false;
            } else true;
            if (same) continue;
            std.debug.print("seed {d}, KLayout {s}:\nexpected (injected):\n", .{ seed, mode });
            for (expected) |e| std.debug.print("  {s}\n", .{e});
            std.debug.print("got (KLayout):\n", .{});
            for (got) |g| std.debug.print("  {s}\n", .{g});
            return error.TestKLayoutDiffers;
        }
    }
}
