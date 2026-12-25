//! The LVS report a designer opens, as text and as JSON, both from one
//! `lvs_result.Report`. Sections in this fixed order, in both forms:
//! header and verdict (the verdict line says `early` in an early run),
//! `names no net carries` (only when a label on no shape leaves some),
//! `settings`, `left_out` (early only, every check left out), `counts`
//! (per side and model: given, ignored, filtered, each merge law's
//! merges and devices removed, compared; then each side's totals),
//! `cells` (the reference's, with placements), `matching`, `shorts and
//! opens`, `discrepancies` (per class, each entry once in its cell with
//! the placements that show it, at most `max_listed_per_class` entries
//! and `max_listed_paths` paths, the rest counted), `merges` (every group of
//! devices reduced to one, layout first). A comparison made
//! cell by cell (`lvs hierarchical`) prints the header, `settings`, then
//! `cell pairs` (`cell_pairs` in JSON) in place of the flat sections; a
//! hierarchical deck compared flat says why in its header
//! (`compared_flat_because`). Nothing here reads a
//! map's order, so the bytes do not depend on the thread count (gap
//! report L31; catalog LVS-080).
//!
//! Contents:
//! - `pub const Header = struct { layout, reference }`
//! - `pub fn writeText(w: *std.Io.Writer, header: Header, r: *const Report, strings: *const StrTable) std.Io.Writer.Error!void`
//! - `pub fn writeJson(w: *std.Io.Writer, header: Header, r: *const Report, strings: *const StrTable) std.Io.Writer.Error!void`

const std = @import("std");
const assert = std.debug.assert;
const Writer = std.Io.Writer;
const geom = @import("geom");
const StrTable = geom.StrTable;
const lvs_result = @import("../lvs_result/root.zig");
const Report = lvs_result.Report;
const Merges = @import("check").lvs.Merges;
const places = lvs_result.places;
const counts = lvs_result.counts;
const writeString = @import("json.zig").writeString;
const notes = @import("notes.zig");

/// The inputs as the report names them: file names as given.
pub const Header = struct { layout: []const u8, reference: []const u8 };

/// One side's merges and its graph rows' names.
const SideMerges = struct { name: []const u8, merges: *const Merges, device: []const []const u8 };

/// The text form.
pub fn writeText(w: *Writer, header: Header, r: *const Report, strings: *const StrTable) Writer.Error!void {
    assert(r.models.side.items.len == r.models.compared.items.len);
    const by_cell = r.cell_pairs.len() > 0;
    // Only a deck asking for the cell-by-cell comparison says how it ran.
    const how = if (by_cell) " (compared cell by cell)" else if (r.flat_because != null) " (compared flat: " else "";
    try w.print("lvs report\nlayout: {s}{s}{s}{s}\nreference: {s}, top {s}\n", .{ header.layout, how, r.flat_because orelse "", if (r.flat_because != null) ")" else "", header.reference, strings.resolve(r.reference_top) });
    try w.print("verdict: {s}{s}\n", .{ verdictName(r), if (r.mode == .early) " (early: blocks and top-level connectivity only)" else "" });
    try notes.writeText(w, "lvs", r.notes);

    if (r.lost.len > 0) {
        try w.writeAll("\nnames no net carries:\n");
        for (r.lost) |l| try w.print("  {s}, {s}\n", .{ strings.resolve(l.name), l.why });
    }

    try w.writeAll("\nsettings:\n");
    for (r.settings.name.items, r.settings.value.items, r.settings.source.items) |name, value, source| {
        try w.print("  {s} = {s} ({t})\n", .{ name, value, source });
    }
    if (r.mode == .early) {
        try w.writeAll("\nleft out (early):\n");
        for (lvs_result.early_left_out) |what| try w.print("  {s}\n", .{what});
    }
    if (by_cell) return cellPairsText(w, r, strings);

    try w.writeAll("\ncounts:\n  side       model                given  ignored  filtered  parallel  series  compared\n");
    const m = &r.models;
    for (0..m.len()) |k| {
        try w.print("  {s:<10} {s:<20} {d:>5}  {d:>7}  {d:>8}  {d:>8}  {d:>6}  {d:>8}\n", .{ @tagName(m.side.items[k]), strings.resolve(m.model.items[k]), m.given.items[k], m.ignored.items[k], m.filtered.items[k], m.parallel_removed.items[k], m.series_removed.items[k], m.compared.items[k] });
    }
    try w.writeAll("  (parallel and series: devices each law removed)\n");
    inline for (.{ "layout", "reference" }) |side| {
        const s: counts.SideCounts = @field(r, side);
        try w.print("  {s}: {d} devices, {d} nets, {d} pins; compared {d} devices, {d} nets\n", .{ side, s.devices, s.nets, s.pins, s.devices_compared, s.nets_compared });
    }

    try w.writeAll("\ncells (reference; the layout is compared flat):\n");
    if (r.cells.cell.items.len == 0) try w.writeAll("  none below the top\n");
    for (r.cells.cell.items, r.cells.placements.items, r.cells.devices.items) |cell, n, d| {
        try w.print("  {s}: {d} placement{s}, {d} device{s} each\n", .{ strings.resolve(cell), n, plural(n), d, plural(d) });
    }

    try w.print("\nmatching:\n  devices: {d} of {d} paired\n  nets: {d} of {d} paired\n", .{ r.reference.devices_paired, r.reference.devices_compared, r.reference.nets_paired, r.reference.nets_compared });

    try w.writeAll("\nshorts and opens:\n");
    if (r.shorts.a.items.len == 0 and r.shorts.rule.items.len == 0) try w.writeAll("  none\n");
    for (r.shorts.a.items, r.shorts.b.items, r.shorts.supply.items) |a, b, supply| {
        try w.print("  {s}: {s} and {s}\n", .{ if (supply) "supply short" else "short", strings.resolve(a), strings.resolve(b) });
    }
    for (r.shorts.rule.items, r.shorts.rows.items) |rule, rows| try w.print("  {s}: {d} rows\n", .{ strings.resolve(rule), rows });

    try w.writeAll("\ndiscrepancies:\n");
    var any = false;
    for (std.enums.values(places.Class)) |class| {
        const c = @backingInt(class);
        if (r.classes.found[c] == 0) continue;
        any = true;
        try w.print("  lvs.{t}: {d} found, {d} entries\n", .{ class, r.classes.found[c], r.classes.entries[c] });
        var listed: u32 = 0;
        for (0..r.entries.len()) |k| {
            if (r.entries.class.items[k] != class) continue;
            if (listed == r.classes.listed[c]) break;
            listed += 1;
            try w.writeAll("    ");
            try entryText(w, r, @intCast(k), strings);
        }
        const beyond = r.classes.entries[c] - r.classes.listed[c];
        if (beyond > 0) try w.print("    {d} more entries not listed (limit {d} per class)\n", .{ beyond, places.max_listed_per_class });
    }
    if (!any) try w.writeAll("  none\n");

    try w.writeAll("\nmerges:\n");
    if (r.layout_merges.len() + r.reference_merges.len() == 0) try w.writeAll("  none\n");
    for (mergesOf(r)) |side| for (0..side.merges.len()) |k| {
        try w.print("  {s} {t}, {s}: ", .{ side.name, side.merges.kind.items[k], strings.resolve(side.merges.model.items[k]) });
        for (side.merges.devicesOf(@intCast(k)), 0..) |row, at| try w.print("{s}{s}", .{ if (at > 0) ", " else "", side.device[row] });
        try w.writeAll(" are one\n");
    };
}

/// The JSON form: one object, keys in the text form's section order.
pub fn writeJson(w: *Writer, header: Header, r: *const Report, strings: *const StrTable) Writer.Error!void {
    try w.writeAll("{\"layout_file\":");
    try writeString(w, header.layout);
    try w.writeAll(",\"reference_file\":");
    try writeString(w, header.reference);
    try w.writeAll(",\"top\":");
    try writeString(w, strings.resolve(r.reference_top));
    try w.print(",\"verdict\":\"{s}\",\"mode\":\"{t}\",", .{ verdictName(r), r.mode });
    if (r.flat_because) |why| {
        try w.writeAll("\"compared_flat_because\":");
        try writeString(w, why);
        try w.writeByte(',');
    }
    if (r.lost.len > 0) {
        try w.writeAll("\"names_no_net_carries\":[");
        for (r.lost, 0..) |l, k| {
            try w.writeAll(if (k == 0) "{\"name\":" else ",{\"name\":");
            try writeString(w, strings.resolve(l.name));
            try w.writeAll(",\"why\":");
            try writeString(w, l.why);
            try w.writeByte('}');
        }
        try w.writeAll("],");
    }
    try w.writeAll("\"settings\":[");
    for (r.settings.name.items, r.settings.value.items, r.settings.source.items, 0..) |name, value, source, k| {
        try w.writeAll(if (k == 0) "{\"name\":" else ",{\"name\":");
        try writeString(w, name);
        try w.writeAll(",\"value\":");
        try writeString(w, value);
        try w.print(",\"source\":\"{t}\"}}", .{source});
    }
    try w.writeAll("],\"left_out\":[");
    if (r.mode == .early) for (lvs_result.early_left_out, 0..) |what, k| {
        if (k > 0) try w.writeByte(',');
        try writeString(w, what);
    };
    if (r.cell_pairs.len() > 0) return cellPairsJson(w, r, strings);
    try w.writeAll("],\"counts\":[");
    const m = &r.models;
    for (0..m.len()) |k| {
        if (k > 0) try w.writeByte(',');
        try w.print("{{\"side\":\"{t}\",\"model\":", .{m.side.items[k]});
        try writeString(w, strings.resolve(m.model.items[k]));
        try w.print(",\"given\":{d},\"ignored\":{d},\"filtered\":{d},\"parallel_merges\":{d},\"parallel_removed\":{d},\"series_merges\":{d},\"series_removed\":{d},\"compared\":{d}}}", .{ m.given.items[k], m.ignored.items[k], m.filtered.items[k], m.parallel_merges.items[k], m.parallel_removed.items[k], m.series_merges.items[k], m.series_removed.items[k], m.compared.items[k] });
    }
    try w.writeAll("]");
    inline for (.{ "layout", "reference" }) |side| {
        const s: counts.SideCounts = @field(r, side);
        try w.print(",\"{s}\":{{\"devices\":{d},\"nets\":{d},\"pins\":{d},\"devices_compared\":{d},\"nets_compared\":{d},\"devices_paired\":{d},\"nets_paired\":{d}}}", .{ side, s.devices, s.nets, s.pins, s.devices_compared, s.nets_compared, s.devices_paired, s.nets_paired });
    }
    try w.writeAll(",\"cells\":[");
    for (r.cells.cell.items, r.cells.placements.items, r.cells.devices.items, 0..) |cell, n, d, k| {
        try w.writeAll(if (k == 0) "{\"cell\":" else ",{\"cell\":");
        try writeString(w, strings.resolve(cell));
        try w.print(",\"placements\":{d},\"devices\":{d}}}", .{ n, d });
    }
    try w.writeAll("],\"shorts\":[");
    for (r.shorts.a.items, r.shorts.b.items, r.shorts.supply.items, 0..) |a, b, supply, k| {
        try w.writeAll(if (k == 0) "{\"a\":" else ",{\"a\":");
        try writeString(w, strings.resolve(a));
        try w.writeAll(",\"b\":");
        try writeString(w, strings.resolve(b));
        try w.print(",\"supply\":{}}}", .{supply});
    }
    try w.writeAll("],\"short_open_rules\":[");
    for (r.shorts.rule.items, r.shorts.rows.items, 0..) |rule, rows, k| {
        try w.writeAll(if (k == 0) "{\"rule\":" else ",{\"rule\":");
        try writeString(w, strings.resolve(rule));
        try w.print(",\"rows\":{d}}}", .{rows});
    }
    try w.writeAll("],\"discrepancies\":[");
    var first = true;
    for (std.enums.values(places.Class)) |class| {
        const c = @backingInt(class);
        if (r.classes.found[c] == 0) continue;
        if (!first) try w.writeByte(',');
        first = false;
        try w.print("{{\"class\":\"lvs.{t}\",\"found\":{d},\"entries\":{d},\"listed\":{d},\"limit\":{d},\"list\":[", .{ class, r.classes.found[c], r.classes.entries[c], r.classes.listed[c], places.max_listed_per_class });
        var listed: u32 = 0;
        for (0..r.entries.len()) |k| {
            if (r.entries.class.items[k] != class) continue;
            if (listed == r.classes.listed[c]) break;
            if (listed > 0) try w.writeByte(',');
            listed += 1;
            try entryJson(w, r, @intCast(k), strings);
        }
        try w.writeAll("]}");
    }
    try w.writeAll("],\"merges\":[");
    first = true;
    for (mergesOf(r)) |side| for (0..side.merges.len()) |k| {
        if (!first) try w.writeByte(',');
        first = false;
        try w.print("{{\"side\":\"{s}\",\"kind\":\"{t}\",\"model\":", .{ side.name, side.merges.kind.items[k] });
        try writeString(w, strings.resolve(side.merges.model.items[k]));
        try w.writeAll(",\"devices\":[");
        for (side.merges.devicesOf(@intCast(k)), 0..) |row, at| {
            if (at > 0) try w.writeByte(',');
            try writeString(w, side.device[row]);
        }
        try w.writeAll("]}");
    };
    try w.writeByte(']');
    try notes.writeJson(w, "lvs", r.notes);
    try w.writeAll("}\n");
}

// ---- private ----

fn mergesOf(r: *const Report) [2]SideMerges {
    return .{
        .{ .name = "layout", .merges = &r.layout_merges, .device = r.layout_device },
        .{ .name = "reference", .merges = &r.reference_merges, .device = r.reference_device_name },
    };
}

/// The text form's cell pairs section, parents first, the last section of
/// a comparison made cell by cell.
fn cellPairsText(w: *Writer, r: *const Report, strings: *const StrTable) Writer.Error!void {
    const c = &r.cell_pairs;
    try w.writeAll("\ncell pairs (layout cell = reference subcircuit, parents first):\n");
    for (0..c.len()) |k| {
        try w.print("  {s} = {s}: {t}{s}; placed {d} time{s}; devices {d} layout, {d} reference; {d} placement{s} kept whole\n", .{
            strings.resolve(c.layout.items[k]), strings.resolve(c.reference.items[k]),
            c.verdict.items[k],                 if (c.holds_failing.items[k]) ", holds a failing cell compared by its pins" else "",
            c.placements.items[k],              if (c.placements.items[k] == 1) "" else "s",
            c.layout_devices.items[k],          c.reference_devices.items[k],
            c.kept.items[k],                    plural(c.kept.items[k]),
        });
        for (c.foundOf(@intCast(k))) |line| try w.print("    {s}\n", .{line});
    }
}

/// The JSON form's cell pairs, closing the object.
fn cellPairsJson(w: *Writer, r: *const Report, strings: *const StrTable) Writer.Error!void {
    const c = &r.cell_pairs;
    try w.writeAll("],\"cell_pairs\":[");
    for (0..c.len()) |k| {
        try w.writeAll(if (k == 0) "{\"layout\":" else ",{\"layout\":");
        try writeString(w, strings.resolve(c.layout.items[k]));
        try w.writeAll(",\"reference\":");
        try writeString(w, strings.resolve(c.reference.items[k]));
        try w.print(",\"verdict\":\"{t}\",\"holds_failing\":{},\"placements\":{d},\"layout_devices\":{d},\"reference_devices\":{d},\"kept\":{d},\"found\":[", .{ c.verdict.items[k], c.holds_failing.items[k], c.placements.items[k], c.layout_devices.items[k], c.reference_devices.items[k], c.kept.items[k] });
        for (c.foundOf(@intCast(k)), 0..) |line, at| {
            if (at > 0) try w.writeByte(',');
            try writeString(w, line);
        }
        try w.writeAll("]}");
    }
    try w.writeByte(']');
    try notes.writeJson(w, "lvs", r.notes);
    try w.writeAll("}\n");
}

fn plural(n: u32) []const u8 {
    return if (n == 1) "" else "s";
}

fn verdictName(r: *const Report) []const u8 {
    return switch (r.verdict) {
        .match => "match",
        .mismatch => "mismatch",
        .inconclusive => unreachable,
    };
}

fn entryText(w: *Writer, r: *const Report, k: u32, strings: *const StrTable) Writer.Error!void {
    const e = &r.entries;
    const place = e.place.items[k];
    if (place == places.none) {
        try w.writeAll("at the top: ");
    } else {
        const hit = e.hit.items[k];
        const of = e.of.items[k];
        const cell = strings.resolve(cellOf(r, k));
        if (hit == of) {
            try w.print("in cell {s}, {s} {d} placement{s} (", .{ cell, if (of == 1) "its" else "all", of, plural(of) });
        } else {
            try w.print("in cell {s}, {d} of {d} placements, context-dependent (", .{ cell, hit, of });
        }
        for (e.pathsOf(k), 0..) |path, j| try w.print("{s}{s}", .{ if (j > 0) ", " else "", strings.resolve(path) });
        if (e.paths_beyond.items[k] > 0) try w.print(" and {d} more", .{e.paths_beyond.items[k]});
        try w.writeAll("): ");
    }
    if (e.name.items[k].len > 0) try w.print("{s}: ", .{e.name.items[k]});
    try w.print("{s}", .{e.detail.items[k]});
    if (e.count.items[k] > e.hit.items[k]) try w.print(" ({d} times)", .{e.count.items[k]});
    try w.writeByte('\n');
}

fn entryJson(w: *Writer, r: *const Report, k: u32, strings: *const StrTable) Writer.Error!void {
    const e = &r.entries;
    const place = e.place.items[k];
    try w.writeAll("{\"cell\":");
    if (place == places.none) try w.writeAll("null") else try writeString(w, strings.resolve(cellOf(r, k)));
    try w.writeAll(",\"name\":");
    try writeString(w, e.name.items[k]);
    try w.writeAll(",\"detail\":");
    try writeString(w, e.detail.items[k]);
    try w.print(",\"count\":{d},\"placements\":{d},\"of\":{d},\"paths\":[", .{ e.count.items[k], e.hit.items[k], e.of.items[k] });
    for (e.pathsOf(k), 0..) |path, j| {
        if (j > 0) try w.writeByte(',');
        try writeString(w, strings.resolve(path));
    }
    try w.print("],\"paths_beyond\":{d}}}", .{e.paths_beyond.items[k]});
}

fn cellOf(r: *const Report, k: u32) geom.StrId {
    assert(r.entries.place.items[k] != places.none);
    return r.entries.cell.items[k];
}
