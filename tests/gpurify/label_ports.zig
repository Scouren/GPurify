//! `labels_are_ports: true`: a gate net the top cell labels is a port, and
//! the report counts and names every one it passed for its label alone; a
//! placed cell's own label makes none; and the flag is refused with
//! `layout text_depth all`, which would make every cell's pin text one.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const gpurify = @import("gpurify");
const gds = @import("testgen").gds;
const gpa = testing.allocator;
const io = testing.io;

const layers =
    \\grid 1nm
    \\layer diff = gds(1, 0)
    \\layer poly = gds(2, 0)
    \\layer text = gds(2, 1)
    \\layer gate = poly and diff
    \\layer sd = diff not poly
    \\connect conductors [sd, poly]
    \\connect touch_within_layer
    \\connect label text names poly
    \\device mos gate model "nfet" terminals [poly, sd, sd]
    \\
;
const labelled = "rule fg floating_gate(; labels_are_ports: true)\n";
const Rect = @typeInfo(@FieldType(gds.Structure, "rects")).pointer.child;
const Text = @typeInfo(@FieldType(gds.Structure, "texts")).pointer.child;

// ---- private ----

/// `gates` transistors in a row in the top cell, the first `named` with a
/// label (`n001`, .. from the last of them back, so that no order but the
/// names' own is theirs) on the gate, and one in a placed cell with a label of
/// its own. No net drives any gate.
fn layoutOf(a: Allocator, gates: u16, named: u16) ![]const u8 {
    var rects: std.ArrayList(Rect) = .empty;
    var texts: std.ArrayList(Text) = .empty;
    for (0..gates) |i| {
        const x: i32 = @intCast(1000 * i);
        try rects.append(a, .{ 1, 0, .{ x, 0, x + 500, 200 } });
        try rects.append(a, .{ 2, 0, .{ x + 200, -100, x + 300, 300 } });
        if (i < named) try texts.append(a, .{ 2, 1, x + 250, 250, try std.fmt.allocPrint(a, "n{d:0>3}", .{named - i}) });
    }
    var bytes: std.ArrayList(u8) = .empty;
    try gds.writeLibrary(a, &.{
        .{ .name = "CELL", .rects = &.{ .{ 1, 0, .{ 0, 0, 500, 200 } }, .{ 2, 0, .{ 200, -100, 300, 300 } } }, .texts = &.{.{ 2, 1, 250, 250, "PIN" }} },
        .{ .name = "TOP", .rects = rects.items, .texts = texts.items, .refs = &.{.{ .cell = "CELL", .at = .{ 0, 5000 } }} },
    }, &bytes);
    return bytes.items;
}

fn run(a: Allocator, dir: std.Io.Dir, layout: []const u8, deck: []const u8, hierarchical: bool, diag: *gpurify.RunDiagnostic) !gpurify.Run {
    try dir.writeFile(io, .{ .sub_path = "t.gds", .data = layout });
    try dir.writeFile(io, .{ .sub_path = "t.deck", .data = deck });
    return gpurify.run(gpa, a, io, dir, .{ .layout = "t.gds", .deck = "t.deck" }, .{ .checks = .{ .erc = true }, .erc_mode = if (hierarchical) .hierarchical else .flat }, &.{}, diag);
}

test "the report counts and names the gate nets it passed for their label alone" {
    // Oracle: construct-from-answer. No gate is driven, so each labelled in
    // the top cell is one passed for its label, and the rest are found: the
    // unlabelled ones, and the placed cell's, whose own label is no port.
    const Case = struct { gates: u16, named: u16, line: []const u8 };
    const cases = [_]Case{
        .{ .gates = 3, .named = 0, .line = "  fg: ran, examined 4 shapes, found 4 violations\n" },
        .{ .gates = 3, .named = 1, .line = "  fg: ran, examined 4 shapes, found 3 violations, 1 gate net nothing drives taken as a port by label alone: n001\n" },
        .{ .gates = 3, .named = 3, .line = "  fg: ran, examined 4 shapes, found 1 violations, 3 gate nets nothing drives taken as ports by label alone: n001, n002, n003\n" },
        .{ .gates = 70, .named = 66, .line = "n065, n066 and 2 more\n" },
    };
    for (cases) |case| for ([_]bool{ false, true }) |hierarchical| {
        errdefer std.debug.print("{d} of {d}, hierarchical {}\n", .{ case.named, case.gates, hierarchical });
        var state: std.heap.ArenaAllocator = .init(gpa);
        defer state.deinit();
        const a = state.allocator();
        var tmp = testing.tmpDir(.{});
        defer tmp.cleanup();
        var diag: gpurify.RunDiagnostic = .{};
        const r = try run(a, tmp.dir, try layoutOf(a, case.gates, case.named), layers ++ labelled, hierarchical, &diag);
        try testing.expectEqual(1, r.outputs.runs.items.len);
        const got = r.outputs.runs.items[0];
        const spared = r.outputs.spared.items;
        try testing.expectEqual(@as(usize, @intFromBool(case.named > 0)), spared.len);
        if (spared.len > 0) try testing.expectEqual(case.named, spared[0].count);
        try testing.expectEqual(case.gates + 1 - case.named, got.violations);
        var text: std.Io.Writer.Allocating = .init(a);
        try gpurify.@"export".text.writeRuns(&text.writer, &r.loaded.strings, r.outputs.runs.items, &.{}, spared);
        if (!std.mem.endsWith(u8, text.written(), case.line)) try testing.expectEqualStrings(case.line, text.written());
    };
}

test "labels as ports is refused where every cell's texts are labels" {
    // Oracle: the rule's own page (ERC-G1, ERC-G9): under `text_depth all` a
    // gate's own cell labels its net, so an undriven one would pass. Either
    // line alone runs.
    const all = "layout text_depth all\n";
    const path = "lvs supply \"VDD\"\nrule fg supply_path(; both: false, labels_are_ports: ";
    const Case = struct { rules: []const u8, refused: bool };
    const cases = [_]Case{
        .{ .rules = labelled, .refused = false },
        .{ .rules = all ++ labelled, .refused = true },
        .{ .rules = all ++ "rule fg floating_gate(; labels_are_ports: false)\n", .refused = false },
        .{ .rules = all ++ path ++ "true)\n", .refused = true },
        .{ .rules = all ++ path ++ "false)\n", .refused = false },
        .{ .rules = path ++ "true)\n", .refused = false },
    };
    for (cases) |case| {
        errdefer std.debug.print("{s}", .{case.rules});
        var state: std.heap.ArenaAllocator = .init(gpa);
        defer state.deinit();
        const a = state.allocator();
        var tmp = testing.tmpDir(.{});
        defer tmp.cleanup();
        var diag: gpurify.RunDiagnostic = .{};
        const ran = run(a, tmp.dir, try layoutOf(a, 2, 1), try std.mem.concat(a, u8, &.{ layers, case.rules }), false, &diag);
        if (!case.refused) {
            _ = try ran;
            continue;
        }
        try testing.expectError(error.BadTable, ran);
        try testing.expect(std.mem.indexOf(u8, diag.load.deck.rule.why, "text_depth") != null);
    }
}
