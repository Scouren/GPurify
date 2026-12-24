//! An LVS finding's row says what differs so that a person can go there:
//! the layout device's place and shapes, the reference's by its placement
//! path and card, and both nets of a wrong connection. One drawn design,
//! edits planted in its reference, and the rows each must give, by hand.
//!
//! The design: `TOP` with one transistor and the cell `BLK` placed twice,
//! first mirrored on nets n0 n1 n2, then a track higher on n1 n2 n3. `BLK`
//! holds an nmos in its first column and a pmos in its second.

const std = @import("std");
const Allocator = std.mem.Allocator;
const testing = std.testing;
const gpurify = @import("gpurify");
const lvs = @import("check").lvs;
const Symmetry = harness.Symmetry;
const harness = @import("harness.zig");
const Layout = harness.Layout;
const circuit = @import("lvs_circuit.zig");
const boxes = @import("lvs_boxes.zig");
const Dev = circuit.Dev;
const Circuit = circuit.Circuit;
const runReport = @import("lvs_report.zig").runReport;
const gpa = testing.allocator;

/// Where the two placements stand.
const first = [2]i64{ 11000, 0 };
const second = [2]i64{ 14000, 400 };

const Design = struct {
    top: Circuit,
    cell: Circuit,
    layout: Layout,

    fn init(arena: Allocator) !Design {
        const top = try Circuit.init(arena, 4, &.{Dev.mos(.n, 3, 0, 1)});
        const cell = try Circuit.init(arena, 3, &.{ Dev.mos(.n, 0, 1, 2), Dev.mos(.p, 2, 0, 1) });
        var layout = try circuit.draw(arena, &top);
        try layout.cell(arena, "BLK", try circuit.draw(arena, &cell));
        try layout.place(arena, "BLK", Symmetry.all[4], first[0], first[1]);
        try layout.place(arena, "BLK", .identity, second[0], second[1]);
        for (0..4) |k| try layout.rect(arena, "met2", -1000, circuit.track(k), second[0] + 500, circuit.track(k) + 200);
        return .{ .top = top, .cell = cell, .layout = layout };
    }

    /// The reference, `cell` its BLK and `on` the nets of its second.
    fn spice(d: *const Design, arena: Allocator, cell: *const Circuit, on: []const usize) ![]const u8 {
        return boxes.boxedSpice(arena, &d.top, "BLK", cell, &.{ &.{ 0, 1, 2 }, on });
    }
};

// ---- private ----

/// The box in nm of the gate of `BLK`'s device `k`, 1 um wide and 150 nm
/// long, in the first placement or the second.
fn gateBox(k: usize, mirrored: bool) [4]i64 {
    const x = circuit.column(k) + circuit.sd;
    return if (mirrored) .{ first[0] - x - 150, 0, first[0] - x, 1000 } else .{ second[0] + x, second[1], second[0] + x + 150, second[1] + 1000 };
}

/// Each LVS row of `r` as `<rule> at x0 y0 x1 y1: <sentence>`, `nowhere`
/// for a row the layout has no end of.
fn rowsOf(arena: Allocator, r: *const gpurify.Run) ![]const []const u8 {
    const v = &r.outputs.violations;
    var out: std.ArrayList([]const u8) = .empty;
    for (0..v.len()) |i| {
        const row: u32 = @intCast(i);
        const x = v.differences.of(row) orelse continue;
        var text: std.Io.Writer.Allocating = .init(arena);
        const w = &text.writer;
        const at = v.get(row);
        try w.print("{s} ", .{r.loaded.strings.resolve(at.rule)});
        if (v.markerOf(row)) |m| {
            try w.print("at {d} {d} {d} {d}: ", .{ m.points[0].x, m.points[0].y, m.points[1].x, m.points[1].y });
            try testing.expect(at.at.x >= m.points[0].x and at.at.x <= m.points[1].x and at.at.y >= m.points[0].y and at.at.y <= m.points[1].y);
        } else try w.writeAll("nowhere: ");
        try gpurify.@"export".difference.writeText(w, &r.loaded.strings, x, at.measured, at.limit);
        try out.append(arena, text.written());
    }
    return out.items;
}

fn line(arena: Allocator, comptime format: []const u8, box: [4]i64, sentence: []const u8) ![]const u8 {
    return std.fmt.allocPrint(arena, format ++ " at {d} {d} {d} {d}: {s}", .{ box[0], box[1], box[2], box[3], sentence });
}

fn expectRow(rows: []const []const u8, want: []const u8) !void {
    for (rows) |r| if (std.mem.eql(u8, r, want)) return;
    std.debug.print("no row \"{s}\" in:\n", .{want});
    for (rows) |r| std.debug.print("  {s}\n", .{r});
    return error.TestExpectedEqual;
}

// ---- tests ----

test "a wrong size is a row at each gate drawn, by the card's placement and name" {
    // Oracle: by hand, `gateBox` from the drawing: the pmos of BLK is drawn
    // 1 um wide and written 2 um, so flat it is one row in each placement
    // and by cell one row, in the first. No other row.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const d: Design = try .init(arena);
    const wide = try Circuit.init(arena, 3, &.{ d.cell.devs[0], d.cell.devs[1].sized(2000, 150) });
    const reference = try d.spice(arena, &wide, &.{ 1, 2, 3 });

    const flat = try runReport(arena, circuit.full_deck, &d.layout, reference, .full);
    const rows = try rowsOf(arena, &flat);
    try testing.expectEqual(@as(usize, 2), rows.len);
    try expectRow(rows, try line(arena, "lvs.parameter_mismatch", gateBox(1, true), "w is 1e-6 on layout pmos, 2e-6 on reference X0.M1 (pmos)"));
    try expectRow(rows, try line(arena, "lvs.parameter_mismatch", gateBox(1, false), "w is 1e-6 on layout pmos, 2e-6 on reference X1.M1 (pmos)"));

    const cells = try runReport(arena, circuit.full_deck ++ "lvs hierarchical\n", &d.layout, reference, .full);
    try testing.expect(cells.outputs.lvs_cells != null);
    const one = try rowsOf(arena, &cells);
    try testing.expectEqual(@as(usize, 1), one.len);
    try expectRow(one, try line(arena, "lvs.parameter_mismatch", gateBox(1, true), "w is 1e-6 on layout pmos in cell BLK, 2e-6 on reference M1 (pmos) in cell BLK"));
}

test "a wrong connection names both nets, flat and cell by cell" {
    // Oracle: by hand. The second BLK is written on n1 n0 n3 where it is
    // drawn on n1 n2 n3. Names pair the nets, so flat its nmos has its
    // first channel end on n2 against n0 and its pmos the second: one row
    // each. By cell, or with BLK a black box, one row says it of the
    // placement's pin, over all that BLK draws there.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const d: Design = try .init(arena);
    const reference = try d.spice(arena, &d.cell, &.{ 1, 0, 3 });
    const deck = circuit.full_deck ++ "lvs equivalence_points\n";

    const flat = try rowsOf(arena, &try runReport(arena, deck, &d.layout, reference, .full));
    try testing.expectEqual(@as(usize, 2), flat.len);
    try expectRow(flat, try line(arena, "lvs.terminal_mismatch", gateBox(0, false), "the source of layout nmos is on net n2, of reference X1.M0 (nmos) on net n0"));
    try expectRow(flat, try line(arena, "lvs.terminal_mismatch", gateBox(1, false), "the drain of layout pmos is on net n2, of reference X1.M1 (pmos) on net n0"));

    // The first BLK, drawn mirrored on n0 n1 n2, is written on n0 n3 n2:
    // the other channel end of each.
    const other = try boxes.boxedSpice(arena, &d.top, "BLK", &d.cell, &.{ &.{ 0, 3, 2 }, &.{ 1, 2, 3 } });
    const upward = try rowsOf(arena, &try runReport(arena, deck, &d.layout, other, .full));
    try testing.expectEqual(@as(usize, 2), upward.len);
    try expectRow(upward, try line(arena, "lvs.terminal_mismatch", gateBox(0, true), "the drain of layout nmos is on net n1, of reference X0.M0 (nmos) on net n3"));
    try expectRow(upward, try line(arena, "lvs.terminal_mismatch", gateBox(1, true), "the source of layout pmos is on net n1, of reference X0.M1 (pmos) on net n3"));

    var box: [4]i64 = .{ std.math.maxInt(i64), std.math.maxInt(i64), std.math.minInt(i64), std.math.minInt(i64) };
    for (d.layout.cells.items[0].layout.shapes.items) |s| for (s.points) |p| {
        box = .{ @min(box[0], p[0] + second[0]), @min(box[1], p[1] + second[1]), @max(box[2], p[0] + second[0]), @max(box[3], p[1] + second[1]) };
    };
    for ([_][]const u8{ "lvs hierarchical\n", "lvs blackbox \"BLK\"\n" }, 0..) |how, k| {
        const r = try runReport(arena, try std.mem.concat(arena, u8, &.{ deck, how }), &d.layout, reference, .full);
        try testing.expectEqual(k == 0, r.outputs.lvs_cells != null);
        const rows = try rowsOf(arena, &r);
        const said = if (k == 0) "the pin 1 of layout BLK in cell TOP is on net n2, of reference X1 (BLK) in cell TOP on net n0" else "the pin 1 of layout BLK is on net n2, of reference X1 (BLK) on net n0";
        try expectRow(rows, try line(arena, "lvs.terminal_mismatch", box, said));
        try testing.expectEqual(@as(usize, 1), rows.len);
    }
}

test "a device one side lacks: the layout's by its place, the reference's by its card" {
    // Oracle: by hand. BLK's nmos left out of the reference is drawn twice
    // and has no partner; a third transistor written in BLK has none
    // either, and no place. By cell each is once.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const d: Design = try .init(arena);
    const less = try Circuit.init(arena, 3, d.cell.devs[1..]);
    const more = try Circuit.init(arena, 3, &.{ d.cell.devs[0], d.cell.devs[1], Dev.mos(.h, 0, 1, 2) });
    const Case = struct { how: []const u8, cell: *const Circuit, want: []const []const u8 };
    for ([_]Case{
        .{ .how = "", .cell = &less, .want = &.{
            try line(arena, "lvs.unpaired_device", gateBox(0, true), "layout nmos has no partner"),
            try line(arena, "lvs.unpaired_device", gateBox(0, false), "layout nmos has no partner"),
        } },
        .{ .how = "", .cell = &more, .want = &.{
            "lvs.unpaired_device nowhere: reference X0.M2 (nmos_hvt) has no partner",
            "lvs.unpaired_device nowhere: reference X1.M2 (nmos_hvt) has no partner",
        } },
        .{ .how = "lvs hierarchical\n", .cell = &less, .want = &.{
            try line(arena, "lvs.unpaired_device", gateBox(0, true), "layout nmos in cell BLK has no partner"),
        } },
        .{ .how = "lvs hierarchical\n", .cell = &more, .want = &.{
            "lvs.unpaired_device nowhere: reference M2 (nmos_hvt) in cell BLK has no partner",
        } },
    }) |c| {
        const r = try runReport(arena, try std.mem.concat(arena, u8, &.{ circuit.full_deck, "lvs equivalence_points\n", c.how }), &d.layout, try d.spice(arena, c.cell, &.{ 1, 2, 3 }), .full);
        const rows = try rowsOf(arena, &r);
        for (c.want) |want| try expectRow(rows, want);
        try testing.expectEqual(c.want.len, rows.len);
    }
}

test "a merged device says how many it stands for" {
    // Oracle: by hand. Three fingers of 1 um are one device of 3 um, at the
    // first of them, 500 nm into its column.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const fingers = try Circuit.init(arena, 3, &.{ Dev.mos(.n, 0, 1, 2), Dev.mos(.n, 0, 1, 2), Dev.mos(.n, 0, 1, 2) });
    const whole = try Circuit.init(arena, 3, &.{Dev.mos(.n, 0, 1, 2).sized(2000, 150)});
    const rows = try rowsOf(arena, &try runReport(arena, circuit.full_deck, &try circuit.draw(arena, &fingers), try circuit.spice(arena, &whole), .full));
    try expectRow(rows, "lvs.parameter_mismatch at 500 0 650 1000: w is 3e-6 on layout nmos (2 more merged), 2e-6 on reference M0 (nmos)");
    try testing.expectEqual(@as(usize, 1), rows.len);
}

test "of alike rows the text lists twenty and counts the rest, the report has all" {
    // Oracle: by hand. 23 transistors 1 um wide, no two on the same nets,
    // written 2 um: 23 rows of the table say so, the text has 20 of them and
    // the place of the 21st.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var drawn: [23]Dev = undefined;
    var written: [23]Dev = undefined;
    for (&drawn, &written, 0..) |*d, *w, k| {
        d.* = Dev.mos(.n, k, k + 1, k + 2);
        w.* = d.sized(2000, 150);
    }
    const reference = try circuit.spice(arena, &try Circuit.init(arena, 25, &written));
    const r = try runReport(arena, circuit.full_deck ++ "lvs equivalence_points\n", &try circuit.draw(arena, &try Circuit.init(arena, 25, &drawn)), reference, .full);
    const v = &r.outputs.violations;
    try testing.expectEqual(@as(usize, 23), v.len());

    const exported = gpurify.@"export";
    var text: std.Io.Writer.Allocating = .init(arena);
    try exported.text.writeViolations(&text.writer, &r.loaded.strings, &r.loaded.deck.deck.layers, r.loaded.grid, v, &r.outputs.waived);
    try testing.expectEqual(@as(usize, 20), std.mem.count(u8, text.written(), ": w is 1e-6 on layout nmos, 2e-6 on reference M"));
    const at = v.get(20).at;
    const rest = try std.fmt.allocPrint(arena, "rows left out here, all in the JSON report: 3\n  lvs.parameter_mismatch: 3 more, w of layout nmos, reference nmos, the first at ({d} nm, {d} nm)\n", .{ at.x, at.y });
    try testing.expect(std.mem.endsWith(u8, text.written(), rest));
}
