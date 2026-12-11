//! The results-database writers read by KLayout (gap report F02, F19):
//! `RBA::ReportDatabase#load` on the `.lyrdb` (with its heat map) and on
//! the ASCII file of the three-finding layout lists the same categories,
//! item counts and geometry. Built only with `-Dcomparison-tests=true`,
//! inside `nix develop .#comparison`; it fails, never skips, when
//! `klayout` is not on `PATH`.
//!
//! Contents: tests only.

const std = @import("std");
const gpurify = @import("gpurify");
const harness = @import("../harness.zig");
const testing = std.testing;
const gpa = testing.allocator;
const io = testing.io;
const Allocator = std.mem.Allocator;
const rdb = gpurify.@"export".rdb;

/// Prints what KLayout read: the top cell, each category with its
/// description and item count, then each item's values.
const script =
    \\rdb = RBA::ReportDatabase.new("x")
    \\rdb.load($f)
    \\puts "top=#{rdb.top_cell_name}"
    \\rdb.each_category { |c| puts "cat #{c.name} desc=#{c.description.inspect} n=#{c.num_items}" }
    \\rdb.each_item { |i|
    \\  cat = rdb.category_by_id(i.category_id).name
    \\  i.each_value { |v| puts "#{cat}: #{v.to_s}" }
    \\}
    \\
;

const deck =
    \\grid 1nm
    \\layer met1 = gds(68, 20)
    \\rule m1.w width(met1) >= 140nm
    \\rule m1.s space(met1) >= 250nm
    \\rule m1.a area(met1) >= 30000nm2
    \\
;

// ---- private ----

/// What `read.rb` prints for `file`, both in `dir`.
fn klayout(arena: Allocator, dir: std.Io.Dir, file: []const u8) ![]const u8 {
    const define = try std.fmt.allocPrint(arena, "f={s}", .{file});
    const ran = try std.process.run(arena, io, .{ .argv = &.{ "klayout", "-b", "-rd", define, "-r", "read.rb" }, .cwd = .{ .dir = dir } });
    if (ran.term != .exited or ran.term.exited != 0) {
        std.debug.print("klayout on {s}:\n{s}\n", .{ file, ran.stderr });
        return error.TestKLayoutFailed;
    }
    return ran.stdout;
}

// ---- tests ----

test "KLayout reads both results databases as written" {
    // Oracle: KLayout's own reader, against hand-worked values in its
    // notation: the strip's width pair, the strip-to-block gap, the square
    // (KLayout lists a polygon clockwise from its lowest-left point), and
    // one 10 um heat-map window from the origin holding all three findings.
    // The ASCII file carries no text values and no heat map.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var drawn: harness.Layout = .{};
    try drawn.rect(arena, "met1", 0, 0, 100, 1000);
    try drawn.rect(arena, "met1", 300, 0, 1300, 1000);
    try drawn.rect(arena, "met1", 5000, 0, 5150, 150);
    try tmp.dir.writeFile(io, .{ .sub_path = "t.deck", .data = deck });
    try tmp.dir.writeFile(io, .{ .sub_path = "t.gds", .data = try harness.written(arena, deck, &drawn) });
    var diag: gpurify.RunDiagnostic = .{};
    const r = try gpurify.run(gpa, arena, io, tmp.dir, .{ .layout = "t.gds", .deck = "t.deck" }, .{ .checks = .{ .drc = true }, .markers = true }, &.{}, &diag);
    const rep: rdb.Report = .{ .top = "TOP", .grid = r.loaded.grid, .strings = &r.loaded.strings, .rules = &r.loaded.deck.deck.rules, .layers = &r.loaded.deck.deck.layers, .runs = r.outputs.runs.items, .violations = &r.outputs.violations };
    var heat: rdb.HeatMap = .{};
    try rdb.heatMapInto(arena, &r.outputs.violations, gpurify.designExtent(&r.loaded), 10_000, &heat);
    var lyrdb: std.Io.Writer.Allocating = .init(arena);
    try rdb.writeLyrdb(arena, &lyrdb.writer, &rep, &heat);
    var ascii: std.Io.Writer.Allocating = .init(arena);
    try rdb.writeAscii(arena, &ascii.writer, &rep);
    try tmp.dir.writeFile(io, .{ .sub_path = "t.lyrdb", .data = lyrdb.written() });
    try tmp.dir.writeFile(io, .{ .sub_path = "t.db", .data = ascii.written() });
    try tmp.dir.writeFile(io, .{ .sub_path = "read.rb", .data = script });

    try testing.expectEqualStrings(
        \\top=TOP
        \\cat m1.w desc="min_width(met1)" n=1
        \\cat m1.s desc="min_spacing(met1)" n=1
        \\cat m1.a desc="min_area(met1)" n=1
        \\cat gpurify.heatmap desc="violations per window, 10 um square" n=1
        \\m1.w: edge-pair: (0,1;0,0)/(0.1,0;0.1,1)
        \\m1.w: text: 'measured 100 dbu, limit 140 dbu'
        \\m1.s: edge-pair: (0.1,0;0.1,1)/(0.3,1;0.3,0)
        \\m1.s: text: 'measured 200 dbu, limit 250 dbu'
        \\m1.a: polygon: (5,0;5,0.15;5.15,0.15;5.15,0)
        \\m1.a: text: 'measured 22500 dbu^2, limit 30000 dbu^2'
        \\gpurify.heatmap: box: (0,0;10,10)
        \\gpurify.heatmap: text: '3 violations'
        \\
    , try klayout(arena, tmp.dir, "t.lyrdb"));
    try testing.expectEqualStrings(
        \\top=TOP
        \\cat m1.w desc="min_width(met1)" n=1
        \\cat m1.s desc="min_spacing(met1)" n=1
        \\cat m1.a desc="min_area(met1)" n=1
        \\m1.w: edge-pair: (0,1;0,0)/(0.1,0;0.1,1)
        \\m1.s: edge-pair: (0.1,0;0.1,1)/(0.3,1;0.3,0)
        \\m1.a: polygon: (5,0;5,0.15;5.15,0.15;5.15,0)
        \\
    , try klayout(arena, tmp.dir, "t.db"));
}
