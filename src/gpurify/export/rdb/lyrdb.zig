//! KLayout's report database, `.lyrdb` XML (gap report F02). In: a run's
//! report and, optionally, its heat map. Out: one XML document: one
//! category per rule (with the deck's statement of it), the top cell, and
//! one item per finding holding its marker (`edge-pair:`, `edge:`, `box:`
//! or `polygon:`, micrometres at the grid's precision) and its numbers as
//! text (a difference LVS found, its sentence); a finding with no marker is
//! the degenerate edge at its point. A
//! heat map adds the category `gpurify.heatmap`, one box per window with
//! findings. A run's path debug (`report path`) adds `gpurify.path`, one
//! edge per step of each explained finding's least resistive path with its
//! resistance and share, and `gpurify.path_heat`, one point per heat-map
//! grid point with its resistance from the finding's first end. Cites: KLayout's report database format
//! (klayout.de/rdb_format.html), as `rdb::Database::save` writes it and
//! `RBA::ReportDatabase#load` reads it.
//!
//! Contents:
//! - `pub fn writeLyrdb(gpa: Allocator, w: *Writer, report: *const Report, heat: ?*const HeatMap) Error!void`
//! - `pub const Error = Allocator.Error || Writer.Error`

const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const assert = std.debug.assert;
const geom = @import("geom");
const Point = geom.Point;
const check = @import("check");
const Measurement = check.report.Measurement;
const Marker = check.report.Marker;
const difference = @import("../difference.zig");
const categories_ = @import("categories.zig");
const Report = categories_.Report;
const Categories = categories_.Categories;
const writeUm = categories_.writeUm;
const HeatMap = @import("heatmap.zig").HeatMap;
const Debug = check.erc.debug.Debug;
const float = geom.float;

pub const Error = Allocator.Error || Writer.Error;

/// The heat map's category name.
const heat_category = "gpurify.heatmap";
/// The path debug's category names.
const path_category = "gpurify.path";
const path_heat_category = "gpurify.path_heat";

/// Writes `report` (and `heat`, when given) as one `.lyrdb` document, items
/// in table order, so the bytes are a function of the report alone.
/// Asserts the findings are in canonical order.
pub fn writeLyrdb(gpa: Allocator, w: *Writer, report: *const Report, heat: ?*const HeatMap) Error!void {
    var cats: Categories = .{};
    defer cats.deinit(gpa);
    try categories_.categoriesInto(gpa, report, &cats);
    var described: Writer.Allocating = .init(gpa);
    defer described.deinit();
    try w.writeAll("<?xml version=\"1.0\" encoding=\"utf-8\"?>\n<report-database>\n <description>gpurify</description>\n <original-file/>\n <generator>gpurify</generator>\n <top-cell>");
    try xml(w, report.top);
    try w.writeAll("</top-cell>\n <tags>\n </tags>\n <categories>\n");
    for (cats.rule.items) |rule| {
        try w.writeAll("  <category>\n   <name>");
        try xml(w, report.strings.resolve(rule));
        try w.writeAll("</name>\n   <description>");
        described.clearRetainingCapacity();
        try categories_.writeDescription(&described.writer, report, rule);
        try xml(w, described.written());
        try w.writeAll("</description>\n   <categories>\n   </categories>\n  </category>\n");
    }
    if (heat) |h| {
        try w.print("  <category>\n   <name>{s}</name>\n   <description>violations per window, ", .{heat_category});
        try writeUm(w, h.window, report.grid.dbu_per_um);
        try w.writeAll(" um square</description>\n   <categories>\n   </categories>\n  </category>\n");
    }
    const debug: ?*const Debug = if (report.debug) |d| (if (d.len() > 0) d else null) else null;
    if (debug != null) {
        try w.print("  <category>\n   <name>{s}</name>\n   <description>least resistive path steps of report path, resistance and share in ohm</description>\n   <categories>\n   </categories>\n  </category>\n", .{path_category});
        try w.print("  <category>\n   <name>{s}</name>\n   <description>resistance in ohm from the finding's first end, per heat-map point</description>\n   <categories>\n   </categories>\n  </category>\n", .{path_heat_category});
    }
    try w.writeAll(" </categories>\n <cells>\n  <cell>\n   <name>");
    try xml(w, report.top);
    try w.writeAll("</name>\n   <variant/>\n   <layout-name/>\n   <references>\n   </references>\n  </cell>\n </cells>\n <items>\n");
    const v = report.violations;
    for (cats.rule.items, cats.first.items, cats.count.items) |rule, first, count| {
        for (first..first + count) |i| {
            const row: u32 = @intCast(i);
            assert(v.rule.items[row] == rule);
            try itemHead(w, report, report.strings.resolve(rule));
            const point = [2]Point{ v.at.items[row], v.at.items[row] };
            const marker: Marker = v.markerOf(row) orelse .{ .shape = .edge, .points = &point };
            try w.writeAll("    <value>");
            try value(w, marker, report.grid.dbu_per_um);
            const r = v.get(row);
            const place = v.placeOf(row);
            if (v.differences.of(row)) |x| {
                described.clearRetainingCapacity();
                try difference.writeText(&described.writer, report.strings, x, r.measured, r.limit);
                try w.writeAll("</value>\n    <value>text: ");
                try quoted(w, described.written());
                try w.writeAll("</value>\n   </values>\n  </item>\n");
            } else if (place == .none) {
                try w.print("</value>\n    <value>text: 'measured {f}, limit {f}'</value>\n   </values>\n  </item>\n", .{ r.measured, r.limit });
            } else {
                try w.writeAll("</value>\n    <value>text: '");
                try place.write(w, r.measured.exact(), r.limit.exact());
                try w.writeAll("'</value>\n   </values>\n  </item>\n");
            }
        }
    }
    if (heat) |h| for (h.cell.items, h.total.items) |cell, n| {
        try itemHead(w, report, heat_category);
        const box = h.cellBox(cell);
        try w.writeAll("    <value>");
        try value(w, .{ .shape = .box, .points = &box }, report.grid.dbu_per_um);
        try w.print("</value>\n    <value>text: '{d} violations'</value>\n   </values>\n  </item>\n", .{n});
    };
    if (debug) |d| try pathItems(w, report, d);
    try w.writeAll(" </items>\n</report-database>\n");
}

// ---- private ----

/// The path debug's items: each step as an edge, each heat point as a
/// degenerate edge, entry by entry.
fn pathItems(w: *Writer, report: *const Report, d: *const Debug) Writer.Error!void {
    const per_um = report.grid.dbu_per_um;
    for (0..d.len()) |i| {
        const k: u32 = @intCast(i);
        const rule = report.strings.resolve(d.rule.items[k]);
        const seg = d.segmentsOf(k);
        for (seg.start..seg.end) |s| {
            try itemHead(w, report, path_category);
            try w.writeAll("    <value>");
            const ends = [2]Point{ d.seg_from.items[s], d.seg_to.items[s] };
            try value(w, .{ .shape = .edge, .points = &ends }, per_um);
            try w.writeAll("</value>\n    <value>text: '");
            try xml(w, rule);
            try w.writeAll(" ");
            try xml(w, report.strings.resolve(report.layers.name(d.seg_layer.items[s])));
            try w.writeAll(" ");
            try float.display(w, d.seg_ohms.items[s].raw);
            try w.writeAll(" ohm, share ");
            try float.display(w, d.seg_share.items[s].raw);
            try w.writeAll(" ohm'</value>\n   </values>\n  </item>\n");
        }
        const heat = d.heatOf(k);
        for (heat.start..heat.end) |h| {
            try itemHead(w, report, path_heat_category);
            try w.writeAll("    <value>");
            const at = [2]Point{ d.heat_at.items[h], d.heat_at.items[h] };
            try value(w, .{ .shape = .edge, .points = &at }, per_um);
            try w.writeAll("</value>\n    <value>text: '");
            try xml(w, rule);
            try w.writeAll(" ");
            try float.display(w, d.heat_ohms.items[h].raw);
            try w.writeAll(" ohm'</value>\n   </values>\n  </item>\n");
        }
    }
}

/// An item's fixed lines, up to its first value.
fn itemHead(w: *Writer, report: *const Report, category: []const u8) Writer.Error!void {
    try w.writeAll("  <item>\n   <tags/>\n   <category>");
    try quoted(w, category);
    try w.writeAll("</category>\n   <cell>");
    try xml(w, report.top);
    try w.writeAll("</cell>\n   <visited>false</visited>\n   <multiplicity>1</multiplicity>\n   <values>\n");
}

/// A marker as KLayout's value text: `edge-pair: (x,y;x,y)/(x,y;x,y)`.
fn value(w: *Writer, m: Marker, dbu_per_um: i64) Writer.Error!void {
    assert(m.shape.fits(m.points.len));
    switch (m.shape) {
        .edge_pair => {
            try w.writeAll("edge-pair: ");
            try points(w, m.points[0..2], dbu_per_um);
            try w.writeByte('/');
            try points(w, m.points[2..4], dbu_per_um);
        },
        .edge => {
            try w.writeAll("edge: ");
            try points(w, m.points, dbu_per_um);
        },
        .box => {
            try w.writeAll("box: ");
            try points(w, m.points, dbu_per_um);
        },
        .polygon => {
            try w.writeAll("polygon: ");
            try points(w, m.points, dbu_per_um);
        },
    }
}

/// `(x,y;x,y;...)` in micrometres.
fn points(w: *Writer, ps: []const Point, dbu_per_um: i64) Writer.Error!void {
    assert(ps.len > 0);
    try w.writeByte('(');
    for (ps, 0..) |p, i| {
        if (i > 0) try w.writeByte(';');
        try writeUm(w, p.x, dbu_per_um);
        try w.writeByte(',');
        try writeUm(w, p.y, dbu_per_um);
    }
    try w.writeByte(')');
}

/// Text in an XML element: `&`, `<` and `>` escaped.
fn xml(w: *Writer, text: []const u8) Writer.Error!void {
    for (text) |c| try xmlByte(w, c);
}

fn xmlByte(w: *Writer, c: u8) Writer.Error!void {
    switch (c) {
        '&' => try w.writeAll("&amp;"),
        '<' => try w.writeAll("&lt;"),
        '>' => try w.writeAll("&gt;"),
        else => try w.writeByte(c),
    }
}

/// A category reference or a text as KLayout reads one: single-quoted, `'` and `\`
/// backslash-escaped (so a `.` in a rule id never reads as a sub-category),
/// then XML-escaped.
fn quoted(w: *Writer, name: []const u8) Writer.Error!void {
    try w.writeByte('\'');
    for (name) |c| {
        if (c == '\'' or c == '\\') try w.writeByte('\\');
        try xmlByte(w, c);
    }
    try w.writeByte('\'');
}
