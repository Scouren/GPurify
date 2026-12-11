//! Violation density per window over the die (gap report F19). In: a run's
//! findings in canonical order, the layout's extent, and a window side.
//! Out: a grid of square windows from the extent's lower-left corner
//! holding every finding's point, the non-empty windows with their counts,
//! in total and per rule; written as JSON here and as a box category by
//! the `.lyrdb` writer. Cites: no Rust counterpart; the windows are the
//! half-open squares `[origin + k window, origin + (k + 1) window)`.
//!
//! Contents:
//! - `pub const HeatMap = struct`, `deinit(h: *HeatMap, gpa: Allocator) void`,
//!   `cellBox(h: *const HeatMap, cell: u32) [2]Point`, `cellOf(h: *const HeatMap, p: Point) u32`
//! - `pub const default_windows: Dbu`, `pub const Error`
//! - `pub fn windowOf(grid: Grid, um: f64) GridError!Dbu`
//! - `pub fn heatMapInto(gpa: Allocator, v: *const Violations, extent: Bbox, window: ?Dbu, out: *HeatMap) Error!void`
//! - `pub fn writeHeatMapJson(w: *Writer, h: *const HeatMap, strings: *const StrTable, grid: Grid) Writer.Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const assert = std.debug.assert;
const geom = @import("geom");
const Bbox = geom.Bbox;
const Dbu = geom.Dbu;
const Grid = geom.Grid;
const Point = geom.Point;
const StrId = geom.StrId;
const StrTable = geom.StrTable;
const float = geom.float;
const check = @import("check");
const Violations = check.report.Violations;
const json = @import("../json.zig");

/// Windows along the extent's longer side when no window is given.
pub const default_windows: Dbu = 32;

/// `TooManyWindows`: the window is so small for the extent that the grid's
/// cells would not number in a `u32`.
pub const Error = Allocator.Error || error{TooManyWindows};

/// The heat map. Window `cell` is column `cell % columns`, row
/// `cell / columns`. The non-empty windows are SoA, ascending by cell; the
/// per-rule ones are a CSR of the same shape, `rule_start` one longer than
/// `rule`.
pub const HeatMap = struct {
    origin: Point = .{ .x = 0, .y = 0 },
    window: Dbu = 1,
    columns: u32 = 0,
    rows: u32 = 0,
    cell: std.ArrayList(u32) = .empty,
    total: std.ArrayList(u32) = .empty,
    /// The rules with findings, in table order.
    rule: std.ArrayList(StrId) = .empty,
    rule_start: std.ArrayList(u32) = .empty,
    rule_cell: std.ArrayList(u32) = .empty,
    rule_count: std.ArrayList(u32) = .empty,

    pub fn deinit(h: *HeatMap, gpa: Allocator) void {
        h.cell.deinit(gpa);
        h.total.deinit(gpa);
        h.rule.deinit(gpa);
        h.rule_start.deinit(gpa);
        h.rule_cell.deinit(gpa);
        h.rule_count.deinit(gpa);
    }

    /// Window `cell`'s lower-left and upper-right corners.
    pub fn cellBox(h: *const HeatMap, cell: u32) [2]Point {
        assert(h.columns > 0);
        assert(cell / h.columns < h.rows);
        const lo: Point = .{
            .x = h.origin.x + @as(Dbu, cell % h.columns) * h.window,
            .y = h.origin.y + @as(Dbu, cell / h.columns) * h.window,
        };
        return .{ lo, .{ .x = lo.x + h.window, .y = lo.y + h.window } };
    }

    /// The window holding `p`, which lies in the grid.
    pub fn cellOf(h: *const HeatMap, p: Point) u32 {
        const column = @divFloor(p.x - h.origin.x, h.window);
        const row = @divFloor(p.y - h.origin.y, h.window);
        assert(column >= 0 and column < h.columns);
        assert(row >= 0 and row < h.rows);
        return @intCast(row * h.columns + column);
    }
};

/// A window side of `um` micrometres in grid units: exact, or refused
/// (`NotOnGrid` for a side off the grid, `OutOfRange` for none at all).
pub fn windowOf(grid: Grid, um: f64) geom.GridError!Dbu {
    assert(grid.dbu_per_um > 0);
    const side = try grid.toDbu(geom.Qty(.length, .micro){ .raw = um });
    if (side <= 0) return error.OutOfRange;
    return side;
}

/// Refills `out` from `v`'s points over `extent` (the die; widened to hold
/// every point), with square windows of side `window`, or the extent's
/// longer side over `default_windows` rounded up when null. Asserts the
/// rows are in canonical order and every finding lands in one window.
pub fn heatMapInto(gpa: Allocator, v: *const Violations, extent: Bbox, window: ?Dbu, out: *HeatMap) Error!void {
    if (window) |side| assert(side > 0);
    var box = extent;
    for (v.at.items) |p| box = box.include(p.x, p.y);
    if (box.isEmpty()) box = .point(0, 0);
    const longer = @max(box.xhi - box.xlo, box.yhi - box.ylo);
    const side = window orelse @max(1, std.math.divCeil(Dbu, longer, default_windows) catch unreachable); // positive divisor
    const columns = @divFloor(box.xhi - box.xlo, side) + 1;
    const rows = @divFloor(box.yhi - box.ylo, side) + 1;
    const count = std.math.mul(Dbu, columns, rows) catch return error.TooManyWindows;
    if (count > std.math.maxInt(u32)) return error.TooManyWindows;
    out.origin = .{ .x = box.xlo, .y = box.ylo };
    out.window = side;
    out.columns = @intCast(columns);
    out.rows = @intCast(rows);
    inline for (.{ "cell", "total", "rule", "rule_start", "rule_cell", "rule_count" }) |name| @field(out, name).clearRetainingCapacity();

    const cells = try gpa.alloc(u32, v.len());
    defer gpa.free(cells);
    for (v.at.items, cells) |p, *c| c.* = out.cellOf(p);
    try out.rule_start.append(gpa, 0);
    var row: u32 = 0;
    while (row < v.len()) {
        const rule = v.rule.items[row];
        const end: u32 = @intCast(std.mem.findNonePos(StrId, v.rule.items, row, &.{rule}) orelse v.len());
        assert(std.mem.findScalar(StrId, out.rule.items, rule) == null); // a rule's rows are one run
        std.mem.sortUnstable(u32, cells[row..end], {}, std.sort.asc(u32));
        try runLengths(gpa, cells[row..end], &out.rule_cell, &out.rule_count);
        try out.rule.append(gpa, rule);
        try out.rule_start.append(gpa, @intCast(out.rule_cell.items.len));
        row = end;
    }
    std.mem.sortUnstable(u32, cells, {}, std.sort.asc(u32));
    try runLengths(gpa, cells, &out.cell, &out.total);
    var sum: u64 = 0;
    for (out.total.items) |n| sum += n;
    assert(sum == v.len());
    assert(out.rule_start.items.len == out.rule.items.len + 1);
}

/// The heat map as one JSON object, lengths in nanometres:
/// `{"unit","window","origin","columns","rows","violations","cells","rules"}`,
/// each cell `{"column","row","violations"}`, each rule
/// `{"rule","violations","cells"}`.
pub fn writeHeatMapJson(w: *Writer, h: *const HeatMap, strings: *const StrTable, grid: Grid) Writer.Error!void {
    assert(h.cell.items.len == h.total.items.len);
    assert(h.rule_start.items.len == h.rule.items.len + 1);
    try w.writeAll("{\"unit\":\"nm\",\"window\":");
    try float.fixed6(w, grid.toLength(h.window).raw);
    try w.writeAll(",\"origin\":{\"x\":");
    try float.fixed6(w, grid.toLength(h.origin.x).raw);
    try w.writeAll(",\"y\":");
    try float.fixed6(w, grid.toLength(h.origin.y).raw);
    try w.print("}},\"columns\":{d},\"rows\":{d},\"violations\":{d},\"cells\":", .{ h.columns, h.rows, sumOf(h.total.items) });
    try writeCells(w, h, h.cell.items, h.total.items);
    try w.writeAll(",\"rules\":[");
    for (h.rule.items, 0..) |rule, k| {
        const lo = h.rule_start.items[k];
        const hi = h.rule_start.items[k + 1];
        if (k > 0) try w.writeByte(',');
        try w.writeAll("{\"rule\":");
        try json.writeString(w, strings.resolve(rule));
        try w.print(",\"violations\":{d},\"cells\":", .{sumOf(h.rule_count.items[lo..hi])});
        try writeCells(w, h, h.rule_cell.items[lo..hi], h.rule_count.items[lo..hi]);
        try w.writeByte('}');
    }
    try w.writeAll("]}\n");
}

// ---- private ----

/// Appends each run of equal values in sorted `cells` as a cell and count.
fn runLengths(gpa: Allocator, cells: []const u32, cell: *std.ArrayList(u32), count: *std.ArrayList(u32)) Allocator.Error!void {
    const before = cell.items.len;
    var i: usize = 0;
    while (i < cells.len) {
        const end = std.mem.findNonePos(u32, cells, i, &.{cells[i]}) orelse cells.len;
        assert(cell.items.len == before or cell.items[cell.items.len - 1] < cells[i]);
        try cell.append(gpa, cells[i]);
        try count.append(gpa, @intCast(end - i));
        i = end;
    }
    assert(cell.items.len == count.items.len);
}

fn writeCells(w: *Writer, h: *const HeatMap, cells: []const u32, counts: []const u32) Writer.Error!void {
    assert(cells.len == counts.len);
    assert(h.columns > 0 or cells.len == 0);
    try w.writeByte('[');
    for (cells, counts, 0..) |c, n, i| {
        if (i > 0) try w.writeByte(',');
        try w.print("{{\"column\":{d},\"row\":{d},\"violations\":{d}}}", .{ c % h.columns, c / h.columns, n });
    }
    try w.writeByte(']');
}

fn sumOf(counts: []const u32) u64 {
    var sum: u64 = 0;
    for (counts) |n| sum += n;
    return sum;
}

// ---- tests ----

const testing = std.testing;
const report = check.report;

test "every finding lands in exactly one window, per rule and in total" {
    // Oracle: conservation and containment, checked against the boxes, not
    // the division: each window's count is the number of points its box
    // `[lo, hi)` holds, counted by scanning every point, and the counts sum
    // to the finding count.
    const gpa = testing.allocator;
    var v: Violations = .{};
    defer v.deinit(gpa);
    const rules = [_]StrId{ @fromBackingInt(@intCast(1)), @fromBackingInt(@intCast(2)) };
    // 59 and 60 sit either side of the first window edge (origin -40).
    const xs = [_]Dbu{ 0, 59, 60, 99, 100, 250, 999, -40, 500, 500 };
    for (xs, 0..) |x, i| try v.push(gpa, testRow(rules[i / 5], .{ .x = x, .y = @intCast(i * 29) }));
    var h: HeatMap = .{};
    defer h.deinit(gpa);
    try heatMapInto(gpa, &v, .{ .xlo = 0, .ylo = 0, .xhi = 1000, .yhi = 300 }, 100, &h);
    try testing.expectEqual(Point{ .x = -40, .y = 0 }, h.origin);
    try testing.expectEqual(@as(u64, xs.len), sumOf(h.total.items));
    for (h.cell.items, h.total.items) |c, n| {
        const box = h.cellBox(c);
        var held: u32 = 0;
        for (v.at.items) |p| held += @intFromBool(p.x >= box[0].x and p.x < box[1].x and p.y >= box[0].y and p.y < box[1].y);
        try testing.expectEqual(held, n);
    }
    try testing.expectEqualSlices(StrId, &rules, h.rule.items);
    for (0..rules.len) |k| try testing.expectEqual(@as(u64, 5), sumOf(h.rule_count.items[h.rule_start.items[k]..h.rule_start.items[k + 1]]));
}

test "findings in one window make one hot cell" {
    // Oracle: hand-worked. Five points inside [200, 300) x [0, 100) on a
    // 1000 x 1000 die with 100-unit windows: one cell, column 2, row 0,
    // count 5; the default window is 1000 / 32 rounded up, 32.
    const gpa = testing.allocator;
    var v: Violations = .{};
    defer v.deinit(gpa);
    for (0..5) |i| try v.push(gpa, testRow(@fromBackingInt(@intCast(1)), .{ .x = 200 + @as(Dbu, @intCast(i)) * 20, .y = 50 }));
    var h: HeatMap = .{};
    defer h.deinit(gpa);
    const die: Bbox = .{ .xlo = 0, .ylo = 0, .xhi = 1000, .yhi = 1000 };
    try heatMapInto(gpa, &v, die, 100, &h);
    try testing.expectEqualSlices(u32, &.{2}, h.cell.items);
    try testing.expectEqualSlices(u32, &.{5}, h.total.items);
    try heatMapInto(gpa, &v, die, null, &h);
    try testing.expectEqual(@as(Dbu, 32), h.window);
    try testing.expectEqual(@as(u32, 32), h.columns);
}

test "a window side converts exactly or not at all" {
    // Oracle: arithmetic on a 1 nm grid: 2.5 um is 2500 units, 0.0005 um
    // is half a unit, and 0 is no window.
    const grid: Grid = .{ .dbu_per_um = 1000 };
    try testing.expectEqual(@as(Dbu, 2500), try windowOf(grid, 2.5));
    try testing.expectError(error.NotOnGrid, windowOf(grid, 0.0005));
    try testing.expectError(error.OutOfRange, windowOf(grid, 0));
}

test "a window too small for the die is refused" {
    // Oracle: arithmetic. A 2^31-unit die at window 1 has 2^62 cells, past
    // a u32.
    const gpa = testing.allocator;
    const v: Violations = .{};
    var h: HeatMap = .{};
    defer h.deinit(gpa);
    try testing.expectError(error.TooManyWindows, heatMapInto(gpa, &v, .{ .xlo = 0, .ylo = 0, .xhi = 1 << 31, .yhi = 1 << 31 }, 1, &h));
}

test "the JSON states the grid, the cells and the rules" {
    // Oracle: a hand-written expected document for two findings of one
    // rule in one 100 nm window on a 1 nm grid.
    const gpa = testing.allocator;
    var strings: StrTable = .empty;
    defer strings.deinit(gpa);
    const rule = try strings.intern(gpa, "M1.W.1");
    var v: Violations = .{};
    defer v.deinit(gpa);
    try v.push(gpa, testRow(rule, .{ .x = 10, .y = 10 }));
    try v.push(gpa, testRow(rule, .{ .x = 20, .y = 20 }));
    var h: HeatMap = .{};
    defer h.deinit(gpa);
    try heatMapInto(gpa, &v, .{ .xlo = 0, .ylo = 0, .xhi = 150, .yhi = 50 }, 100, &h);
    var out: Writer.Allocating = .init(gpa);
    defer out.deinit();
    try writeHeatMapJson(&out.writer, &h, &strings, .{ .dbu_per_um = 1000 });
    try testing.expectEqualStrings(
        \\{"unit":"nm","window":100.000000,"origin":{"x":0.000000,"y":0.000000},"columns":2,"rows":1,"violations":2,"cells":[{"column":0,"row":0,"violations":2}],"rules":[{"rule":"M1.W.1","violations":2,"cells":[{"column":0,"row":0,"violations":2}]}]}
        \\
    , out.written());
}

fn testRow(rule: StrId, at: Point) report.Violation {
    return .{ .rule = rule, .layer = report.no_layer, .severity = .@"error", .at = at, .measured = .length(1), .limit = .length(2), .shape_a = report.no_shape, .shape_b = report.no_shape };
}
