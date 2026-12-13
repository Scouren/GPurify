//! KLayout's deep mode beside GPurify's hierarchical run without the flat
//! store, on layouts both finish: a synthetic benchmark layout of about ten
//! million flat shapes with its four local rules, and an interacting array
//! (hier_tiles.zig). Built only with `-Dcomparison-tests=true`; it fails,
//! never skips, when `klayout` is not on `PATH`.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const gpurify = @import("gpurify");
const testgen = @import("testgen");
const synth = testgen.synth;
const answer = synth.answer;
const tiles = @import("hier_tiles.zig");
const gpa = testing.allocator;
const io = testing.io;

/// `tiles.tile_deck`'s two rules in KLayout deep mode, markers flattened
/// to the top's frame.
const tile_script =
    \\source($input)
    \\report("tiles", $report)
    \\deep
    \\threads(4)
    \\a = input(1, 0)
    \\a.width(40.nm).flatten.output("a.width")
    \\a.space(50.nm).flatten.output("a.space")
    \\
;

// ---- private ----

/// KLayout deep's findings on `layout` with `script`, both under `dir`.
fn deep(arena: Allocator, dir: std.Io.Dir, script: []const u8, layout: []const u8) !answer.Found {
    try dir.writeFile(io, .{ .sub_path = "k.drc", .data = script });
    var diag: testgen.oracle.Diagnostic = .{};
    const input = try std.fmt.allocPrint(arena, "input={s}", .{layout});
    _ = try testgen.oracle.run(arena, io, dir, &.{ "klayout", "-b", "-r", "k.drc", "-rd", input, "-rd", "report=k.lyrdb", "-rd", "mode=deep", "-rd", "threads=4" }, 600, &diag);
    return synth.scripts.readLyrdb(arena, try dir.readFileAlloc(io, "k.lyrdb", arena, .unlimited));
}

/// Fails, printing both lists, unless they are equal.
fn expectSameNames(what: []const u8, expected: []const []const u8, got: []const []const u8) !void {
    const same = expected.len == got.len and for (expected, got) |e, g| {
        if (!std.mem.eql(u8, e, g)) break false;
    } else true;
    if (same) return;
    std.debug.print("{s}\nexpected:\n", .{what});
    for (expected) |e| std.debug.print("  {s}\n", .{e});
    std.debug.print("got:\n", .{});
    for (got) |g| std.debug.print("  {s}\n", .{g});
    return error.TestExpectedEqual;
}

// ---- tests ----

test "ten million shapes: GPurify without the flat store and KLayout deep find the injected list" {
    // Oracle: construction (the generator's injected local markers), with
    // KLayout deep as an independent second checker of the same file: its
    // own geometry engine and hierarchy must name the same findings, by
    // rule and place, as GPurify's run that never flattens.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const s = try synth.generate(a, .{ .seed = 1, .shapes = 10_000_000 });
    try testing.expect(s.flat_shapes > 9_000_000);
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var bytes: std.ArrayList(u8) = .empty;
    try synth.writeGds(a, &s, &bytes);
    try tmp.dir.writeFile(io, .{ .sub_path = "t.gds", .data = bytes.items });
    var text: std.Io.Writer.Allocating = .init(a);
    try synth.scripts.localDeckText(&text.writer);
    try tmp.dir.writeFile(io, .{ .sub_path = "t.deck", .data = text.written() });
    text.clearRetainingCapacity();
    try synth.scripts.klayoutLocalScript(&text.writer, s.window);
    const local = try answer.localOnly(a, s.kind, s.box);
    const expected = try answer.expectedNames(a, local.kind, local.box);

    var run_arena: std.heap.ArenaAllocator = .init(gpa);
    defer run_arena.deinit();
    var diag: gpurify.RunDiagnostic = .{};
    const r = try gpurify.run(gpa, run_arena.allocator(), io, tmp.dir, .{ .layout = "t.gds", .deck = "t.deck" }, .{ .checks = .{ .drc = true }, .drc_mode = .hierarchical }, &.{}, &diag);
    try testing.expect(r.loaded.hierarchy != null);
    const v = &r.outputs.violations;
    const rules = try a.alloc([]const u8, v.len());
    const at = try a.alloc([2]i64, v.len());
    for (rules, at, v.rule.items, v.at.items) |*name, *p, id, point| {
        name.* = try a.dupe(u8, r.loaded.strings.resolve(id));
        p.* = .{ point.x, point.y };
    }
    const ours = try answer.foundNames(a, local.kind, local.box, .{ .rule = rules, .at = at });
    const theirs = try answer.foundNames(a, local.kind, local.box, try deep(a, tmp.dir, text.written(), "t.gds"));
    try expectSameNames("GPurify, no flat store", expected, ours);
    try expectSameNames("KLayout deep", expected, theirs);
}

test "an interacting array: GPurify without the flat store and KLayout deep count the same findings" {
    // Oracle: construction (`tiles.counted`) and KLayout deep, independent
    // of each other and of GPurify: per rule, the three counts agree on an
    // array whose every element interacts with its neighbours.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const n: u16 = 64;
    const ours = try tiles.runTiles(a, n, .hierarchical);
    try testing.expect(ours.flatless);
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var bytes: std.ArrayList(u8) = .empty;
    try testgen.gds.writeLibrary(a, try tiles.cellsOf(a, n), &bytes);
    try tmp.dir.writeFile(io, .{ .sub_path = "t.gds", .data = bytes.items });
    const found = try deep(a, tmp.dir, tile_script, "t.gds");
    var theirs: tiles.Counts = .{ .width = 0, .space = 0 };
    for (found.rule) |rule| {
        if (std.mem.eql(u8, rule, "a.width")) theirs.width += 1 else theirs.space += 1;
    }
    try testing.expectEqual(tiles.counted(n), theirs);
    try testing.expectEqual(theirs, ours.counts);
}
