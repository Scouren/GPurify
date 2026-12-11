//! The short isolation options (catalog LVS-005; gap report L03): each
//! `--short-*` value reaches its field of the run's selection or inputs,
//! a malformed value is refused with its rule, and a command that checks
//! no layout's nets refuses them all. A hierarchical DRC run given
//! temporary labels builds the flat layout and says why.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const gpurify = @import("gpurify");
const args = @import("../args.zig");
const options = @import("../options.zig");
const gds = @import("testgen").gds;
const main = @import("../../main.zig");

// ---- tests ----

const Selection = @FieldType(gpurify.RunOptions, "shorts");

fn parsed(arena: Allocator, line: []const []const u8) !args.Cli {
    var message: []const u8 = "";
    return args.parse(arena, line, &message) catch |e| {
        std.debug.print("refused: {s}\n", .{message});
        return e;
    };
}

fn refused(arena: Allocator, line: []const []const u8) ![]const u8 {
    var message: []const u8 = "";
    if (args.parse(arena, line, &message)) |_| return error.TestUnexpectedResult else |e| try testing.expectEqual(error.Usage, e);
    return message;
}

test "each short option reaches its own field, the repeated ones in order" {
    // Oracle: construct-from-answer, against docs/src/reference/cli.md
    // (Options): every option is given a value no other one is, so a
    // value landing in the wrong field reads back wrong.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const cli = try parsed(arena, &.{ "drc", "t.gds", "--deck", "d", "--short-net", "VDD", "--short-net", "VSS", "--short-ignore", "poly", "--short-cut", "via1", "--short-cut", "via2", "--short-window", "0,-1.5,20,30", "--short-order", "supplies", "--short-labels", "l.txt" });
    const s = cli.options.shorts;
    try testing.expectEqual(2, s.nets.len);
    try testing.expectEqualStrings("VDD", s.nets[0]);
    try testing.expectEqualStrings("VSS", s.nets[1]);
    try testing.expectEqual(1, s.ignore_layers.len);
    try testing.expectEqualStrings("poly", s.ignore_layers[0]);
    try testing.expectEqual(2, s.cut_layers.len);
    try testing.expectEqualStrings("via1", s.cut_layers[0]);
    try testing.expectEqualStrings("via2", s.cut_layers[1]);
    try testing.expectEqual([4]f64{ 0, -1.5, 20, 30 }, s.window.?);
    try testing.expect(s.supplies_first);
    try testing.expectEqualStrings("l.txt", cli.inputs.short_labels.?);
    const names = try parsed(arena, &.{ "lvs", "t.gds", "--deck", "d", "--reference", "r", "--short-order", "names" });
    try testing.expectEqualDeep(Selection{}, names.options.shorts);
    try testing.expectEqual(null, names.inputs.short_labels);
}

test "a malformed short value is refused with its rule" {
    // Oracle: spec example: the messages docs/src/reference/cli.md's
    // options state, one per malformed value.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const drc = [_][]const u8{ "drc", "t.gds", "--deck", "d" };
    const cases = [_][2][]const u8{
        .{ "--short-window=0,0,1", "--short-window wants x0,y0,x1,y1 in um with x0 < x1 and y0 < y1, got 0,0,1" },
        .{ "--short-window=0,0,0,5", "--short-window wants x0,y0,x1,y1 in um with x0 < x1 and y0 < y1, got 0,0,0,5" },
        .{ "--short-window=5,0,1,5", "--short-window wants x0,y0,x1,y1 in um with x0 < x1 and y0 < y1, got 5,0,1,5" },
        .{ "--short-order=power", "unknown --short-order power; expected names or supplies" },
    };
    for (cases) |c| try testing.expectEqualStrings(c[1], try refused(arena, &(drc ++ [_][]const u8{c[0]})));
}

test "every short option is refused by a command that checks no layout's nets" {
    // Oracle: the option table (options.zig) as the reference page states
    // it: `drc`, `erc`, `lvs`, `pex` and `all` take them; `xor`, `fill`,
    // `enhance`, `lib` and `system` refuse each with the table's message.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const lines = [_][]const []const u8{
        &.{ "xor", "a.gds", "b.gds", "--deck", "d" },
        &.{ "fill", "a.gds", "o.gds", "--deck", "d" },
        &.{ "enhance", "a.gds", "o.gds", "--deck", "d" },
        &.{ "lib", "a.gds", "--deck", "d", "--spec", "s.json", "--output-dir", "o" },
        &.{ "system", "s.json", "--reference", "r.sp" },
    };
    const flags = [_]options.Flag{ .@"short-net", .@"short-ignore", .@"short-cut", .@"short-window", .@"short-order", .@"short-labels" };
    const values = [_][]const u8{ "VDD", "poly", "via1", "0,0,1,1", "supplies", "l.txt" };
    for (lines) |line| for (flags, values) |f, v| {
        const name = options.spelling(f);
        const want = try std.fmt.allocPrint(arena, "{s} takes no {s}", .{ line[0], name });
        var argv: std.ArrayList([]const u8) = .empty;
        try argv.appendSlice(arena, line);
        try argv.appendSlice(arena, &.{ name, v });
        try testing.expectEqualStrings(want, try refused(arena, argv.items));
    };
    for ([_][]const u8{ "drc", "erc", "lvs", "pex", "all" }) |word| {
        const command = std.meta.stringToEnum(options.Command, word).?;
        for (flags) |f| try testing.expect(options.rows.get(f).takes.contains(command));
    }
}

test "drc --hierarchy hierarchical with temporary labels builds the flat layout, says why, and reports what flat does" {
    // Oracle: the condition in hier_drc/need.zig (temporary labels bind to
    // the flat layout's shapes) and the flat run as the reference: the
    // hierarchical run's exit code and stdout are the flat run's, its
    // stderr the flat run's after the one note naming the labels.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    // Two overlapping placements of one strap: one net, two shapes, no
    // text in the layout, so only the temporary labels name it.
    const cells = [_]gds.Structure{
        .{ .name = "C", .rects = &.{.{ 1, 0, .{ 0, 0, 600, 100 } }} },
        .{ .name = "TOP", .refs = &.{ .{ .cell = "C", .at = .{ 0, 0 } }, .{ .cell = "C", .at = .{ 500, 0 } } } },
    };
    var bytes: std.ArrayList(u8) = .empty;
    try gds.writeLibrary(arena, &cells, &bytes);
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "t.gds", .data = bytes.items });
    const deck = "grid 1nm\nlayer a = gds(1, 0)\nlayer lbl = gds(2, 0)\nconnect conductors [a]\nconnect touch_within_layer\nconnect label lbl names a\nrule a.width width(a) >= 40nm\n";
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "t.deck", .data = deck });
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "l.txt", .data = "VDD a 0.05 0.05\nVSS a 1.05 0.05\n" });
    var got: [2]struct { u8, []const u8, []const u8 } = undefined;
    for ([_][]const u8{ "flat", "hierarchical" }, &got) |mode, *g| {
        g.* = try main.runIn(arena, tmp.dir, &.{ "drc", "t.gds", "--deck", "t.deck", "--hierarchy", mode, "--short-labels", "l.txt" });
    }
    try testing.expect(std.mem.indexOf(u8, got[0][1], "lvs.short_routes") != null);
    try testing.expectEqual(got[0][0], got[1][0]);
    try testing.expectEqualStrings(got[0][1], got[1][1]);
    try testing.expect(std.mem.indexOf(u8, got[0][2], "note:") == null);
    const note = "note: hierarchy: the flat layout is built: temporary short labels are given, and they bind to the flat layout's shapes\n";
    try testing.expectEqualStrings(try std.mem.concat(arena, u8, &.{ note, got[0][2] }), got[1][2]);
}
