//! `--checkpoint` and `--resume` end to end (report S10, catalog
//! FLOW-014): the built binary killed by a signal part way through a run,
//! then resumed in process; a damaged unit file; the refusals by code,
//! `--incremental` among them; `--early-rules` and a raised `--tile`.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const paths = @import("paths");
const bin = @import("bin");
const gds = @import("testgen").gds;
const main = @import("../../main.zig");
const runIn = main.runIn;

const io = testing.io;

/// The `grid` and GDS layer lines of tests/fixtures/params.deck.
const layer_map =
    \\grid 5nm
    \\layer nwell = gds(1, 0)
    \\layer diff = gds(2, 0)
    \\layer poly = gds(3, 0)
    \\layer licon = gds(4, 0)
    \\layer li = gds(5, 0)
    \\layer mcon = gds(6, 0)
    \\layer met1 = gds(7, 0)
    \\layer via1 = gds(8, 0)
    \\layer met2 = gds(9, 0)
    \\layer nsdm = gds(10, 0)
    \\layer psdm = gds(11, 0)
    \\layer diode = gds(14, 0)
    \\layer diff_label = gds(2, 5)
    \\layer poly_label = gds(3, 5)
    \\layer li_label = gds(5, 5)
    \\layer met1_label = gds(7, 5)
    \\layer met2_label = gds(9, 5)
    \\
;

/// A run with a unit of every kind: every asap7 DRC, ERC, LVS and PEX
/// row over a standard cell, one worker.
const run_args = [_][]const u8{ "all", "tests/fixtures/asap7/AOI21x1_ASAP7_75t_R.gds", "--deck", "asap7", "--format", "json", "--threads", "1" };

/// The rule count of the killed run's deck (`manyRules`).
const many_rules = 4000;

// ---- private ----

/// A deck of `many_rules` met1 spacing rules, 100 nm then 5 nm apart,
/// over the test fixtures' layer map.
fn manyRules(arena: Allocator) ![]const u8 {
    var out: std.Io.Writer.Allocating = .init(arena);
    try out.writer.writeAll(layer_map);
    for (0..many_rules) |k| try out.writer.print("rule s{d} space(met1) >= {d}nm\n", .{ k, 100 + 5 * k });
    return out.written();
}

/// `run_args` with `extra` after them.
fn argv(arena: Allocator, extra: []const []const u8) ![]const []const u8 {
    return std.mem.concat(arena, []const u8, &.{ &run_args, extra });
}

/// The `.unit` files directory `path` holds.
fn unitCount(path: []const u8) !u32 {
    var dir = std.Io.Dir.cwd().openDir(io, path, .{ .iterate = true }) catch |e| switch (e) {
        error.FileNotFound => return 0,
        else => return e,
    };
    defer dir.close(io);
    var n: u32 = 0;
    var it = dir.iterate();
    while (try it.next(io)) |entry| n += @intFromBool(std.mem.endsWith(u8, entry.name, ".unit"));
    return n;
}

/// Each `.unit` file of directory `path` and its inode, which a rewrite
/// (a new file renamed over it) changes.
fn inodes(arena: Allocator, path: []const u8) ![]const struct { []const u8, std.Io.File.INode } {
    var dir = try std.Io.Dir.cwd().openDir(io, path, .{ .iterate = true });
    defer dir.close(io);
    var out: std.ArrayList(struct { []const u8, std.Io.File.INode }) = .empty;
    var it = dir.iterate();
    while (try it.next(io)) |entry| if (std.mem.endsWith(u8, entry.name, ".unit")) {
        try out.append(arena, .{ try arena.dupe(u8, entry.name), (try dir.statFile(io, entry.name, .{})).inode });
    };
    return out.items;
}

// ---- tests ----

test "a run killed by a signal part way and resumed prints the uninterrupted run's bytes" {
    // Oracle: the same command line run whole without a checkpoint, in
    // process: its exit code, stdout and stderr. The killed process is the
    // built binary, sent SIGTERM once it has written its first unit; the
    // units it left keep their inodes through the resume, so the resume
    // read them and ran only the rest.
    //
    // The input is chosen so the signal cannot miss: 4000 met1 spacing
    // rules over DRC_MW_FAIL.gds, one worker, one unit per rule. Measured
    // by polling the directory every 0.5 ms, three runs each: Debug wrote
    // its first unit at 0.13 to 0.21 s and finished at 5.9 to 6.3 s (the
    // rest of the run is 29 to 43 times the time to the first unit);
    // ReleaseFast 17 to 21 ms and 1.2 to 1.8 s (57 to 106 times). The test
    // polls every 1 ms, so the signal lands well over 10 times sooner than
    // the run could end. Should the run end first anyway, the test fails
    // and says so.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var root = try std.Io.Dir.cwd().openDir(io, paths.root, .{});
    defer root.close(io);
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const base = try tmp.dir.realPathFileAlloc(io, ".", arena);
    const killed_dir = try std.fmt.allocPrint(arena, "{s}/killed", .{base});
    const deck = try std.fmt.allocPrint(arena, "{s}/many.deck", .{base});
    try tmp.dir.writeFile(io, .{ .sub_path = "many.deck", .data = try manyRules(arena) });
    const args = [_][]const u8{ "drc", "tests/fixtures/drc/DRC_MW_FAIL.gds", "--deck", deck, "--threads", "1" };

    const reference = try runIn(arena, root, &args);
    var child = try std.process.spawn(io, .{
        .argv = try std.mem.concat(arena, []const u8, &.{ &.{bin.gpurify}, &args, &.{ "--checkpoint", killed_dir } }),
        .cwd = .{ .path = paths.root },
        .stdin = .ignore,
        .stdout = .ignore,
        .stderr = .ignore,
    });
    // One check a millisecond, for at most a minute.
    for (0..60_000) |_| {
        if (try unitCount(killed_dir) >= 1) break;
        try io.sleep(.fromMilliseconds(1), .awake);
    } else {
        child.kill(io);
        return error.NoUnitWritten;
    }
    try std.posix.kill(child.id.?, .TERM);
    const term = try child.wait(io);
    const left = try unitCount(killed_dir);
    switch (term) {
        .signal => |sig| try testing.expectEqual(std.posix.SIG.TERM, sig),
        else => {
            std.debug.print("the run ended ({f}) before SIGTERM reached it, with {d} of {d} units written: the input no longer outlasts the signal\n", .{ term, left, many_rules });
            return error.RunEndedBeforeTheSignal;
        },
    }
    try testing.expect(left >= 1 and left < many_rules);
    const kept = try inodes(arena, killed_dir);

    const resumed = try runIn(arena, root, try std.mem.concat(arena, []const u8, &.{ &args, &.{ "--resume", killed_dir } }));
    try testing.expectEqual(reference[0], resumed[0]);
    try testing.expectEqualStrings(reference[1], resumed[1]);
    try testing.expectEqualStrings(reference[2], resumed[2]);
    try testing.expectEqual(many_rules, try unitCount(killed_dir));
    // The resume read the killed run's units and wrote none of them again.
    var dir = try std.Io.Dir.cwd().openDir(io, killed_dir, .{});
    defer dir.close(io);
    for (kept) |k| try testing.expectEqual(k[1], (try dir.statFile(io, k[0], .{})).inode);
}

test "a damaged unit is named and run again; a directory from another run refuses by code" {
    // Oracle: the uninterrupted run's stdout (as above) for the damaged
    // case; the coded refusals the reference page lists (E4604 for an
    // option, E4606 for --checkpoint on a used directory), before any
    // byte of stdout.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var root = try std.Io.Dir.cwd().openDir(io, paths.root, .{});
    defer root.close(io);
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try std.fmt.allocPrint(arena, "{s}/ck", .{try tmp.dir.realPathFileAlloc(io, ".", arena)});

    const reference = try runIn(arena, root, &run_args);
    _ = try runIn(arena, root, try argv(arena, &.{ "--checkpoint", dir }));
    // Flip one byte of the stage.erc unit's payload.
    const name = try std.fmt.allocPrint(arena, "{s}/stage.erc.unit", .{dir});
    const bytes = try std.Io.Dir.cwd().readFileAlloc(io, name, arena, .unlimited);
    bytes[bytes.len / 2] ^= 0x40;
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = name, .data = bytes });
    const resumed = try runIn(arena, root, try argv(arena, &.{ "--resume", dir }));
    try testing.expectEqual(reference[0], resumed[0]);
    try testing.expectEqualStrings(reference[1], resumed[1]);
    // The note, taken out, leaves the uninterrupted run's stderr.
    const note = "note: checkpoint: unit stage.erc (`erc`) was damaged (checksum); it runs again\n";
    const at = std.mem.indexOf(u8, resumed[2], note) orelse return error.NoNote;
    try testing.expectEqualStrings(reference[2], try std.mem.concat(arena, u8, &.{ resumed[2][0..at], resumed[2][at + note.len ..] }));

    const used = try runIn(arena, root, try argv(arena, &.{ "--checkpoint", dir }));
    try testing.expectEqual(1, used[0]);
    try testing.expectEqualStrings("", used[1]);
    try testing.expect(std.mem.startsWith(u8, used[2], "error: E4606: checkpoint "));

    const other = try runIn(arena, root, try argv(arena, &.{ "--resume", dir, "--skip-rule", "WELL.W.2" }));
    try testing.expectEqual(1, other[0]);
    try testing.expectEqualStrings("", other[1]);
    try testing.expect(std.mem.startsWith(u8, other[2], "error: E4604: checkpoint "));
}

test "--incremental with --checkpoint or --resume refuses by code and writes neither directory" {
    // Oracle: the reference page: a run keeps a checkpoint or an incremental
    // state, never both, and the refusal (E4608) comes before either
    // directory is made or any byte of stdout.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const layout = try std.fmt.allocPrint(arena, "{s}/tests/fixtures/asap7/AOI21x1_ASAP7_75t_R.gds", .{paths.root});
    for ([_][]const u8{ "--checkpoint", "--resume" }) |flag| {
        const got = try runIn(arena, tmp.dir, &.{ "drc", layout, "--deck", "asap7", "--incremental", "st", flag, "ck" });
        try testing.expectEqual(1, got[0]);
        try testing.expectEqualStrings("", got[1]);
        try testing.expect(std.mem.startsWith(u8, got[2], "error: E4608: checkpoint ck: --incremental cannot be given with --checkpoint or --resume"));
        try testing.expectError(error.FileNotFound, tmp.dir.access(io, "st", .{}));
        try testing.expectError(error.FileNotFound, tmp.dir.access(io, "ck", .{}));
    }
}

test "--early-rules, and --hierarchy tiled with a raised --tile, resume to the uninterrupted run's stdout and stderr" {
    // Oracle: the same command line without a checkpoint: exit code,
    // stdout and stderr, byte for byte, including the early subset's
    // listing and the note that the tile edge was raised (to 1.954 um, as
    // hierarchy.zig derives by hand). Each is checked three ways: a
    // checkpointed run, a resume of its whole directory (no rule runs),
    // and a resume after every other unit was deleted (what a kill leaves).
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var root = try std.Io.Dir.cwd().openDir(io, paths.root, .{});
    defer root.close(io);
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const base = try tmp.dir.realPathFileAlloc(io, ".", arena);
    const cells = [_]gds.Structure{
        .{ .name = "C", .rects = &.{ .{ 1, 0, .{ 0, 0, 20, 100 } }, .{ 1, 0, .{ 50, 0, 70, 100 } } } },
        .{ .name = "TOP", .refs = &.{ .{ .cell = "C", .at = .{ 0, 0 } }, .{ .cell = "C", .at = .{ 1_999_950, 0 } } } },
    };
    var bytes: std.ArrayList(u8) = .empty;
    try gds.writeLibrary(arena, &cells, &bytes);
    try tmp.dir.writeFile(io, .{ .sub_path = "t.gds", .data = bytes.items });
    try tmp.dir.writeFile(io, .{ .sub_path = "t.deck", .data = "grid 1nm\nlayer a = gds(1, 0)\nrule a.width width(a) >= 40nm\nrule a.space space(a) >= 50nm\n" });
    const Case = struct { dir: std.Io.Dir, args: []const []const u8, stderr_has: []const u8 };
    const cases = [_]Case{
        .{ .dir = root, .args = &.{ "drc", "tests/fixtures/asap7/AOI21x1_ASAP7_75t_R.gds", "--deck", "asap7", "--early-rules", "--threads", "1" }, .stderr_has = "" },
        .{ .dir = tmp.dir, .args = &.{ "drc", "t.gds", "--deck", "t.deck", "--hierarchy", "tiled", "--tile", "0.5" }, .stderr_has = "note: tile: --tile 0.5 um raised to 1.954 um" },
    };
    for (cases, 0..) |case, i| {
        const ck = try std.fmt.allocPrint(arena, "{s}/ck{d}", .{ base, i });
        const with = struct {
            fn args(a: Allocator, c: Case, flag: []const u8, path: []const u8) ![]const []const u8 {
                return std.mem.concat(a, []const u8, &.{ c.args, &.{ flag, path } });
            }
        }.args;
        const reference = try runIn(arena, case.dir, case.args);
        try testing.expect(std.mem.indexOf(u8, reference[2], case.stderr_has) != null);
        const runs = [_][]const u8{ "--checkpoint", "--resume", "--resume" };
        var units: u32 = 0;
        for (runs, 0..) |flag, r| {
            if (r == 2) for (try inodes(arena, ck), 0..) |unit, u| if (u % 2 == 0) {
                var d = try std.Io.Dir.cwd().openDir(io, ck, .{});
                defer d.close(io);
                try d.deleteFile(io, unit[0]);
            };
            const got = try runIn(arena, case.dir, try with(arena, case, flag, ck));
            try testing.expectEqual(reference[0], got[0]);
            try testing.expectEqualStrings(reference[1], got[1]);
            try testing.expectEqualStrings(reference[2], got[2]);
            if (r == 0) units = try unitCount(ck);
        }
        try testing.expect(units >= 2);
        try testing.expectEqual(units, try unitCount(ck));
    }
}
