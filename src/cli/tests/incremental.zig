//! `--incremental <dir>` end to end through the command line
//! (cli/incremental.zig): each run over an edited layout prints what a run
//! without state prints; a state of another deck or other options is
//! refused before the report's first byte; a damaged state is set aside
//! with a note; an unchanged layout leaves the same state bytes.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const testgen = @import("testgen");
const gds = testgen.gds;
const main = @import("../../main.zig");
const runIn = main.runIn;
const Rect = @typeInfo(@FieldType(gds.Structure, "rects")).pointer.child;

// ---- tests ----

test "drc --incremental: each run after an edit reports what a run without state does" {
    // Oracle: the run without `--incremental` of the same edited file,
    // stdout and exit code byte for byte, text and JSON, over five rounds
    // of seeded edits to forty sky130 met1 and via squares; the second
    // run of an unchanged file reuses regions (its note says how many).
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var rng: testgen.Rng = .init(17);
    var rects: std.ArrayList(Rect) = .empty;
    for (0..40) |_| try rects.append(arena, square(&rng));
    for (0..5) |round| {
        try write(arena, tmp.dir, rects.items);
        for ([_][]const u8{ "text", "json" }) |format| {
            const full = try runIn(arena, tmp.dir, &.{ "drc", "t.gds", "--deck", "sky130", "--format", format });
            const again = try runIn(arena, tmp.dir, &.{ "drc", "t.gds", "--deck", "sky130", "--format", format, "--incremental", "st" });
            try testing.expectEqual(full[0], again[0]);
            try testing.expectEqualStrings(full[1], again[1]);
            try testing.expect(std.mem.indexOf(u8, again[2], "note: incremental: ") != null);
            if (round > 0 or std.mem.eql(u8, format, "json")) try testing.expect(std.mem.indexOf(u8, again[2], " 0 regions reused") == null);
        }
        // An edit: one square moved, one added.
        rects.items[rng.below(rects.items.len)] = square(&rng);
        try rects.append(arena, square(&rng));
    }
}

test "drc --incremental refuses another deck's or another option set's state, by name" {
    // Oracle: the spec (module doc of cli/incremental.zig). A state of
    // sky130 read by a gf180mcu run, and a state without markers read by
    // a run with --rdb: exit 1, nothing on stdout, the reason on stderr.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var rng: testgen.Rng = .init(3);
    try write(arena, tmp.dir, &.{ square(&rng), square(&rng) });
    _ = try runIn(arena, tmp.dir, &.{ "drc", "t.gds", "--deck", "sky130", "--incremental", "st" });
    const deck = try runIn(arena, tmp.dir, &.{ "drc", "t.gds", "--deck", "gf180mcu", "--incremental", "st" });
    try testing.expectEqual(1, deck[0]);
    try testing.expectEqualStrings("", deck[1]);
    try testing.expectStringStartsWith(deck[2], "error: --incremental st: the state there was written for another deck");
    const options = try runIn(arena, tmp.dir, &.{ "drc", "t.gds", "--deck", "sky130", "--incremental", "st", "--rdb", "t.lyrdb" });
    try testing.expectEqual(1, options[0]);
    try testing.expectEqualStrings("", options[1]);
    try testing.expectStringStartsWith(options[2], "error: --incremental st: the state there was written with other options (findings without markers: no --rdb or --area; this run is findings with markers)");
}

test "drc --incremental sets a damaged state aside, says so, and reports what a whole run does" {
    // Oracle: the run without state's stdout; the note names the damage
    // (state.zig's decode: a cut file is truncated, a flipped byte fails
    // the digest); the state written after is whole again (it reads back).
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var rng: testgen.Rng = .init(5);
    try write(arena, tmp.dir, &.{ square(&rng), square(&rng), square(&rng) });
    const full = try runIn(arena, tmp.dir, &.{ "drc", "t.gds", "--deck", "sky130" });
    _ = try runIn(arena, tmp.dir, &.{ "drc", "t.gds", "--deck", "sky130", "--incremental", "st" });
    const good = try tmp.dir.readFileAlloc(testing.io, "st/state", arena, .unlimited);
    const flipped = try arena.dupe(u8, good);
    flipped[flipped.len - 1] ^= 1;
    const Case = struct { bytes: []const u8, note: []const u8 };
    for ([_]Case{
        .{ .bytes = good[0 .. good.len - 3], .note = "note: incremental: the state in st is truncated; this run checks everything and replaces it\n" },
        .{ .bytes = flipped, .note = "note: incremental: the state in st is corrupt (the state's bytes do not match its digest); this run checks everything and replaces it\n" },
    }) |case| {
        try tmp.dir.writeFile(testing.io, .{ .sub_path = "st/state", .data = case.bytes });
        const got = try runIn(arena, tmp.dir, &.{ "drc", "t.gds", "--deck", "sky130", "--incremental", "st" });
        try testing.expectEqual(full[0], got[0]);
        try testing.expectEqualStrings(full[1], got[1]);
        try testing.expectStringStartsWith(got[2], case.note);
        try testing.expectEqualSlices(u8, good, try tmp.dir.readFileAlloc(testing.io, "st/state", arena, .unlimited));
    }
}

test "drc --incremental over an unchanged layout writes the same state bytes" {
    // Oracle: round trip. The state a run reads back and writes again,
    // nothing edited, is the bytes it read; on one thread and on four.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var rng: testgen.Rng = .init(11);
    var rects: [30]Rect = undefined;
    for (&rects) |*r| r.* = square(&rng);
    try write(arena, tmp.dir, &rects);
    _ = try runIn(arena, tmp.dir, &.{ "drc", "t.gds", "--deck", "sky130", "--incremental", "st" });
    const first = try tmp.dir.readFileAlloc(testing.io, "st/state", arena, .unlimited);
    for ([_][]const u8{ "1", "4" }) |threads| {
        _ = try runIn(arena, tmp.dir, &.{ "drc", "t.gds", "--deck", "sky130", "--incremental", "st", "--threads", threads });
        try testing.expectEqualSlices(u8, first, try tmp.dir.readFileAlloc(testing.io, "st/state", arena, .unlimited));
    }
}

test "all --incremental keeps apart a run with case and one without" {
    // Oracle: the same run without state. The deck picks the net `N1` for a
    // width rule and the layout labels one narrow wire so and one `n1`: with
    // case one is picked, without case both, and one state serves both in turn.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "t.deck", .data =
        \\grid 1nm
        \\layer a = gds(1, 0)
        \\layer a_label = gds(1, 5)
        \\layer s = a.nets("N1")
        \\connect conductors [a]
        \\connect label a_label names a
        \\rule a.width width(a) >= 30nm
        \\rule s.width width(s) >= 50nm
        \\
    });
    var bytes: std.ArrayList(u8) = .empty;
    try gds.writeLibrary(arena, &.{.{ .name = "TOP", .rects = &.{ .{ 1, 0, .{ 0, 0, 40, 400 } }, .{ 1, 0, .{ 5000, 0, 5040, 400 } } }, .texts = &.{ .{ 1, 5, 20, 20, "N1" }, .{ 1, 5, 5020, 20, "n1" } } }}, &bytes);
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "t.gds", .data = bytes.items });
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "t.spice", .data = ".subckt TOP N1\n.ends\n" });
    const base = [_][]const u8{ "all", "t.gds", "--reference", "t.spice", "--deck", "t.deck", "--case" };
    var last: ?[]const u8 = null;
    for ([_][]const u8{ "sensitive", "insensitive", "sensitive" }) |case| {
        const whole = try runIn(arena, tmp.dir, &(base ++ .{case}));
        const again = try runIn(arena, tmp.dir, &(base ++ .{ case, "--incremental", "st" }));
        try testing.expectEqual(whole[0], again[0]);
        try testing.expectEqualStrings(whole[1], again[1]);
        try testing.expectEqual(@as(usize, if (std.mem.eql(u8, case, "insensitive")) 2 else 1), std.mem.count(u8, whole[1], "  s.width error"));
        if (last) |l| try testing.expect(!std.mem.eql(u8, l, whole[1]));
        last = whole[1];
    }
}

/// A sky130 met1 (68/20) or via (68/44) square, 100 nm to 1 um a side, in
/// a 20 um field.
fn square(rng: *testgen.Rng) Rect {
    const side: i32 = @intCast(rng.range(10, 100) * 10);
    const x: i32 = @intCast(rng.range(0, 2000) * 10);
    const y: i32 = @intCast(rng.range(0, 2000) * 10);
    const datatype: u16 = if (rng.below(4) == 0) 44 else 20;
    return .{ 68, datatype, .{ x, y, x + side, y + side } };
}

fn write(arena: Allocator, dir: std.Io.Dir, rects: []const Rect) !void {
    var bytes: std.ArrayList(u8) = .empty;
    try gds.writeLibrary(arena, &.{.{ .name = "TOP", .rects = rects }}, &bytes);
    try dir.writeFile(testing.io, .{ .sub_path = "t.gds", .data = bytes.items });
}
