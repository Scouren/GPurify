//! The ASCII results database (gap report F02), the plain-text marker format
//! layout viewers read beside `.lyrdb`. In: a run's report. Out: a header
//! line `<top> <precision>` (grid units per micrometre), then per rule its
//! name, a `<count> <count> <lines>` line, that many description lines,
//! and one record per finding in integer grid units: `p <n> <vertices>`
//! with one `x y` line per vertex for a polygon or box, `e <n> <edges>`
//! with one `x1 y1 x2 y2` line per edge for an edge or edge pair; a finding
//! with no marker is the degenerate edge at its point. A difference LVS found
//! has one property line under its record's head, `differs <sentence>`, which
//! KLayout reads past. Cites: the ASCII
//! DRC results format as KLayout's `rdb` reader takes it
//! (`dbRdbASCIIReader`): a missing date on the count line, an empty rule
//! and a zero-length edge all read back.
//!
//! Contents:
//! - `pub fn writeAscii(gpa: Allocator, w: *Writer, report: *const Report) Error!void`
//! - `pub const Error = Allocator.Error || Writer.Error`

const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const assert = std.debug.assert;
const geom = @import("geom");
const Point = geom.Point;
const check = @import("check");
const Marker = check.report.Marker;
const difference = @import("../difference.zig");
const categories_ = @import("categories.zig");
const Report = categories_.Report;
const Categories = categories_.Categories;

pub const Error = Allocator.Error || Writer.Error;

/// Writes `report` as one ASCII results database, rules in category order
/// and findings in table order, so the bytes are a function of the report.
/// Asserts the top cell is one word, as the header line needs.
pub fn writeAscii(gpa: Allocator, w: *Writer, report: *const Report) Error!void {
    assert(report.top.len > 0);
    assert(std.mem.findAny(u8, report.top, " \t\r\n") == null);
    var cats: Categories = .{};
    defer cats.deinit(gpa);
    try categories_.categoriesInto(gpa, report, &cats);
    var described: Writer.Allocating = .init(gpa);
    defer described.deinit();
    try w.print("{s} {d}\n", .{ report.top, report.grid.dbu_per_um });
    const v = report.violations;
    for (cats.rule.items, cats.first.items, cats.count.items) |rule, first, count| {
        described.clearRetainingCapacity();
        try categories_.writeDescription(&described.writer, report, rule);
        const lines: u32 = @intFromBool(described.written().len > 0);
        try w.print("{s}\n{d} {d} {d}\n", .{ report.strings.resolve(rule), count, count, lines });
        if (lines > 0) try w.print("{s}\n", .{described.written()});
        for (first..first + count, 1..) |i, ordinal| {
            const row: u32 = @intCast(i);
            assert(v.rule.items[row] == rule);
            const point = [2]Point{ v.at.items[row], v.at.items[row] };
            described.clearRetainingCapacity();
            if (v.differences.of(row)) |x| {
                const r = v.get(row);
                try described.writer.writeAll("differs ");
                try difference.writeText(&described.writer, report.strings, x, r.measured, r.limit);
                try described.writer.writeByte('\n');
            }
            try record(w, ordinal, v.markerOf(row) orelse .{ .shape = .edge, .points = &point }, described.written());
        }
    }
}

// ---- private ----

/// One finding's record: `p` for an area, `e` for edges, the `property`
/// line between its head and its points.
fn record(w: *Writer, ordinal: usize, m: Marker, property: []const u8) Writer.Error!void {
    assert(ordinal > 0);
    assert(m.shape.fits(m.points.len));
    switch (m.shape) {
        .polygon => {
            try w.print("p {d} {d}\n{s}", .{ ordinal, m.points.len, property });
            for (m.points) |p| try w.print("{d} {d}\n", .{ p.x, p.y });
        },
        .box => {
            const lo = m.points[0];
            const hi = m.points[1];
            try w.print("p {d} 4\n{s}{d} {d}\n{d} {d}\n{d} {d}\n{d} {d}\n", .{ ordinal, property, lo.x, lo.y, hi.x, lo.y, hi.x, hi.y, lo.x, hi.y });
        },
        .edge, .edge_pair => {
            const edges = m.points.len / 2;
            try w.print("e {d} {d}\n{s}", .{ ordinal, edges, property });
            for (0..edges) |k| try w.print("{d} {d} {d} {d}\n", .{ m.points[2 * k].x, m.points[2 * k].y, m.points[2 * k + 1].x, m.points[2 * k + 1].y });
        },
    }
}
