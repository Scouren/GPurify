//! The JSON check report, the machine-readable form. In: the header, the
//! violations (and waived ones), the rule records, the strings and grid
//! they need. Out: one JSON object, lengths in nm. Ported from
//! src/export/json.rs.
//!
//! Keys in this order: `header` (`tool_version`, `deck_path`,
//! `layout_path`, `timestamp` or `null`); `violations`, one object per row
//! (`rule`, `layer`, `layer_name`, `severity`, `at`, `measured`, `limit`,
//! `shapes`, each shape's `layer` by name and its `number` within that
//! layer from 0, or `null`, `labels`, a short's two label names, where the row has them,
//! `place`, where a short's row sits among its rows (`{"route", "routes",
//! "step", "steps"}` for a route's step, `{"cut_shape", "cut_size"}` for a
//! shape of its cut, `{"deferred", "pairs", "because"}` for the pairs of
//! names a net's row says were not searched), where the row has one,
//! `fix` where the row has a hint, and `load`, the simulated
//! `instance` and `terminal` loading it most, where the row has one);
//! `waived`, only when non-empty; `runs` (`rule`, `domain`, `outcome`,
//! `why` where a refused rule has a `refusals` row, `examined`,
//! `violations`, and `ports` where a `floating_gate` row took nets as ports
//! by their label alone: their `count` and the first 64 `names`); `thermal`, only when a `thermal_map` row converged and
//! the caller passes its map (thermal.zig: the wire temperature table);
//! `dynamic`, only when an RLC `dynamic_ir_drop` row walked and the caller
//! passes its report (dynamic.zig: the load and feed tables);
//! `summary`, the text report's `summary:`
//! block: `drc`, `erc`, `lvs`, `pex` each `{"status": ...}` with `"why"`
//! when skipped or refused, then `area_um` and `violations_outside_area`
//! (only for a run filtered to a window), `rules_skipped`, `rules_not_selected` (only when some rule was
//! not selected), `rules_clean`, `violations`, `errors`, `warnings`. Units: `nm`, `nm^2`,
//! `mV`, `uA`, `ohm`; a ratio or count has none. Floats are `{:.6}`
//! (geom.float). Keys are fixed, never a map's, so the bytes are
//! deterministic. A string escapes as serde_json does (RFC 8259 §7).
//!
//! Contents:
//! - `pub const Error = error{Unrepresentable} || std.Io.Writer.Error`
//! - `pub fn writeReport(w: *std.Io.Writer, header: *const Header, strings: *const StrTable, layers: *const LayerTable, grid: Grid, violations: *const Violations, waived: *const Violations, runs: []const RuleRun, run_domains: []const Domain, refusals: []const Refusal, summary: Summary) Error!void`
//! - `pub fn writeReportWith(w: *std.Io.Writer, header: *const Header, strings: *const StrTable, layers: *const LayerTable, grid: Grid, violations: *const Violations, waived: *const Violations, runs: []const RuleRun, run_domains: []const Domain, refusals: []const Refusal, summary: Summary, thermal: ?*const ThermalOut) Error!void`
//! - `pub const Extra = struct { spared, thermal, dynamic, debug, stale_waivers, whatif, pex_notes, lvs_notes }`, `pub fn writeReportExtra(w: *std.Io.Writer, header: *const Header, strings: *const StrTable,
//!   layers: *const LayerTable, grid: Grid, violations: *const Violations, waived: *const Violations, runs: []const RuleRun, run_domains: []const Domain,
//!   refusals: []const Refusal, summary: Summary, extra: Extra) Error!void`
//! - `pub fn writeString(w: *std.Io.Writer, text: []const u8) std.Io.Writer.Error!void`, `pub fn writeChars` alike
//! - `pub fn representable(violations: *const Violations, waived: *const Violations) bool`
//! - `pub fn writeMeasurement(w: *std.Io.Writer, grid: Grid, m: Measurement) std.Io.Writer.Error!void`

const std = @import("std");
const Writer = std.Io.Writer;
const geom = @import("geom");
const Grid = geom.Grid;
const StrTable = geom.StrTable;
const LayerTable = @import("ingest").deck.LayerTable;
const report = @import("check").report;
const Measurement = report.Measurement;
const RuleRun = report.RuleRun;
const Violations = report.Violations;
const float = geom.float;
const Header = @import("header.zig").Header;
const text_ = @import("text.zig");
const Domain = text_.Domain;
const Refusal = text_.Refusal;
const StageStatus = text_.StageStatus;
const Summary = text_.Summary;
const ThermalOut = @import("check").erc.thermal.out.ThermalOut;
const thermal_ = @import("thermal.zig");
const dynamic_ = @import("dynamic.zig");
const debug_ = @import("debug.zig");
const notes_ = @import("notes.zig");
const difference = @import("difference.zig");
const Debug = @import("check").erc.debug.Debug;
const WhatifRow = @import("../whatif.zig").Row;
const DynamicOut = @import("check").erc.power.drops.DynamicOut;
const assert = std.debug.assert;

/// `Unrepresentable`: a measured value, limit or fix is NaN or infinite,
/// which JSON cannot carry (RFC 8259 §6), refused before the first byte.
pub const Error = error{Unrepresentable} || Writer.Error;

/// What a run may add: the nets a rule took as ports by label alone, in its
/// `runs` row, and the tables after `runs`: the thermal map's wires, the
/// dynamic IR drop report (dynamic.zig), the path debug (debug.zig) and
/// the stale waivers (stale.zig) and a what-if run's rows (whatif.zig);
/// null or empty writes none.
pub const Extra = struct { spared: []const report.Spared = &.{}, thermal: ?*const ThermalOut = null, dynamic: ?*const DynamicOut = null, debug: ?*const Debug = null, stale_waivers: []const []const u8 = &.{}, whatif: []const WhatifRow = &.{}, pex_notes: []const []const u8 = &.{}, lvs_notes: []const []const u8 = &.{} };

/// The report, rows in their tables' own order: sort them canonically first.
/// `strings` resolves every rule id; `grid` turns dbu into nm. `layer` is
/// the row's layer id, kept for older readers; `layer_name` is the name
/// `layers` (the run's deck's table) gives it, a hidden inner layer's
/// included (`x#1`, `<rule id>@k`), and `null` on `report.no_layer` (an
/// LVS or system finding). A run with no one deck (a system) passes an
/// empty table. A `shapes` entry is `{"layer": <name>, "number": <n>}`, the
/// shape's number within its layer (text.zig's `shapeOf`), or `null` for
/// `report.no_shape`.
/// `run_domains[i]` is `runs[i]`'s stage (`Outputs.run_domain`);
/// `refusals` says why a refused rule was refused, where the run can
/// (`Outputs.refusals`); `summary` is the run's. Asserts that every row's
/// layer is in `layers` or is `report.no_layer`, and that `run_domains`
/// is as long as `runs`.
pub fn writeReport(w: *Writer, header: *const Header, strings: *const StrTable, layers: *const LayerTable, grid: Grid, violations: *const Violations, waived: *const Violations, runs: []const RuleRun, run_domains: []const Domain, refusals: []const Refusal, summary: Summary) Error!void {
    return writeReportWith(w, header, strings, layers, grid, violations, waived, runs, run_domains, refusals, summary, null);
}

/// `writeReport`, and the run's thermal map's wire table under `thermal`
/// after `runs` when `thermal` is a converged map (`Outputs.thermal`).
pub fn writeReportWith(w: *Writer, header: *const Header, strings: *const StrTable, layers: *const LayerTable, grid: Grid, violations: *const Violations, waived: *const Violations, runs: []const RuleRun, run_domains: []const Domain, refusals: []const Refusal, summary: Summary, thermal: ?*const ThermalOut) Error!void {
    return writeReportExtra(w, header, strings, layers, grid, violations, waived, runs, run_domains, refusals, summary, .{ .thermal = thermal });
}

/// `writeReport`, and what `extra` holds: `spared` in `runs`, then each table
/// after it, in field order.
pub fn writeReportExtra(w: *Writer, header: *const Header, strings: *const StrTable, layers: *const LayerTable, grid: Grid, violations: *const Violations, waived: *const Violations, runs: []const RuleRun, run_domains: []const Domain, refusals: []const Refusal, summary: Summary, extra: Extra) Error!void {
    assert(run_domains.len == runs.len);
    if (!representable(violations, waived)) return error.Unrepresentable;
    try w.writeAll("{\"header\":{\"tool_version\":");
    try writeString(w, header.tool_version);
    try w.writeAll(",\"deck_path\":");
    try writeString(w, header.deck_path);
    try w.writeAll(",\"layout_path\":");
    try writeString(w, header.layout_path);
    try w.writeAll(",\"timestamp\":");
    if (header.timestamp) |stamp| try writeString(w, stamp) else try w.writeAll("null");
    try w.writeAll("},\"violations\":[");
    try writeRows(w, strings, layers, grid, violations);
    // Only a deck with waivers has any; a report without them reads as before.
    if (waived.len() > 0) {
        try w.writeAll("],\"waived\":[");
        try writeRows(w, strings, layers, grid, waived);
    }
    try w.writeAll("],\"runs\":[");
    for (runs, run_domains, 0..) |run, domain, i| {
        if (i > 0) try w.writeByte(',');
        try w.writeAll("{\"rule\":");
        try writeString(w, strings.resolve(run.rule));
        try w.print(",\"domain\":\"{t}\",\"outcome\":\"", .{domain});
        try w.writeAll(switch (run.outcome) {
            .ran => "ran",
            .refused => "refused",
            .skipped => |why| switch (why) {
                .no_design_intent => "skipped:no_design_intent",
                .not_in_deck => "skipped:not_in_deck",
                .empty_layer => "skipped:empty_layer",
                .earlier_stage => "skipped:earlier_stage",
                .not_selected => "not_selected",
                .not_early => "not_selected:early",
                .over_budget => "not_reached:budget",
                .needs_layout => "skipped:needs_layout",
            },
        });
        try w.writeByte('"');
        if (run.outcome == .refused) for (refusals) |r| if (r.rule == run.rule) {
            try w.writeAll(",\"why\":");
            try writeString(w, r.why);
        };
        try w.print(",\"examined\":{d},\"violations\":{d}", .{ run.examined, run.violations });
        if (report.Spared.of(extra.spared, run.rule)) |s| {
            try w.print(",\"ports\":{{\"count\":{d},\"names\":[", .{s.count});
            var buf: [report.Spared.most]geom.StrId = undefined;
            for (s.sorted(strings, &buf), 0..) |name, k| {
                if (k > 0) try w.writeByte(',');
                try writeString(w, strings.resolve(name));
            }
            try w.writeAll("]}");
        }
        try w.writeByte('}');
    }
    try w.writeByte(']');
    if (extra.thermal) |t| try thermal_.writeJson(w, strings, layers, t);
    if (extra.dynamic) |d| try dynamic_.writeJson(w, strings, d);
    if (extra.debug) |d| try debug_.writeJson(w, strings, layers, grid, d);
    try @import("stale.zig").writeJson(w, extra.stale_waivers);
    try @import("../whatif.zig").writeJson(w, strings, grid, extra.whatif);
    try notes_.writeJson(w, "pex", extra.pex_notes);
    try notes_.writeJson(w, "lvs", extra.lvs_notes);
    try w.writeAll(",\"summary\":{");
    const stages = [_]struct { []const u8, StageStatus }{ .{ "drc", summary.drc }, .{ "erc", summary.erc }, .{ "lvs", summary.lvs }, .{ "pex", summary.pex } };
    for (stages) |stage| {
        try w.print("\"{s}\":{{\"status\":\"{t}\"", .{ stage[0], stage[1] });
        switch (stage[1]) {
            .ran, .not_selected => {},
            .skipped, .refused => |why| {
                try w.writeAll(",\"why\":");
                try writeString(w, why);
            },
        }
        try w.writeAll("},");
    }
    if (summary.area_um) |a| {
        try w.writeAll("\"area_um\":[");
        for (a, 0..) |v, k| {
            if (k > 0) try w.writeByte(',');
            try float.display(w, v);
        }
        try w.print("],\"violations_outside_area\":{d},", .{summary.violations_outside_area});
    }
    try w.print("\"rules_skipped\":{d},", .{summary.rules_skipped});
    if (summary.rules_not_selected > 0) try w.print("\"rules_not_selected\":{d},", .{summary.rules_not_selected});
    try w.print("\"rules_clean\":{d},\"violations\":{d},\"errors\":{d},\"warnings\":{d}}}}}", .{ summary.rules_clean, summary.violations, summary.errors, summary.warnings });
}

/// `text` as a JSON string: `"` and `\` escaped, `\b \f \n \r \t`, any
/// other byte below 0x20 as `\u00xx`; everything else as is.
pub fn writeString(w: *Writer, text: []const u8) Writer.Error!void {
    try w.writeByte('"');
    try writeChars(w, text);
    try w.writeByte('"');
}

/// `text` as `writeString` writes it, without the quotes.
pub fn writeChars(w: *Writer, text: []const u8) Writer.Error!void {
    for (text) |c| switch (c) {
        '"' => try w.writeAll("\\\""),
        '\\' => try w.writeAll("\\\\"),
        0x08 => try w.writeAll("\\b"),
        0x0c => try w.writeAll("\\f"),
        '\n' => try w.writeAll("\\n"),
        '\r' => try w.writeAll("\\r"),
        '\t' => try w.writeAll("\\t"),
        0...0x07, 0x0b, 0x0e...0x1f => try w.print("\\u{x:0>4}", .{c}),
        else => try w.writeByte(c),
    };
}

/// Whether `writeReport` can write these tables: every measured value,
/// limit and fix finite. A caller that must refuse before its own first
/// byte asks this first.
pub fn representable(violations: *const Violations, waived: *const Violations) bool {
    return allFinite(violations) and allFinite(waived);
}

/// One measurement tagged with its kind and unit; lengths in nm, areas nm^2.
pub fn writeMeasurement(w: *Writer, grid: Grid, m: Measurement) Writer.Error!void {
    const unit = switch (m.kind) {
        .length => "nm",
        .area => "nm^2",
        .ratio, .count => "",
        .voltage => "mV",
        .current => "uA",
        .resistance => "ohm",
    };
    try w.print("{{\"kind\":\"{s}\",\"unit\":\"{s}\",\"value\":", .{ @tagName(m.kind), unit });
    switch (m.kind) {
        .length => try float.fixed6(w, grid.toLength(@intCast(m.raw)).raw),
        .area => {
            const per_dbu = 1000.0 / @as(f64, @floatFromInt(grid.dbu_per_um));
            try float.fixed6(w, @as(f64, @floatFromInt(m.raw)) * per_dbu * per_dbu);
        },
        .count => try w.print("{d}", .{m.raw}),
        .ratio, .voltage, .current, .resistance => try float.fixed6(w, m.float()),
    }
    try w.writeByte('}');
}

// ---- private ----

fn allFinite(v: *const Violations) bool {
    for (v.kind.items, v.measured.items, v.limit.items) |kind, measured, limit| {
        const m: Measurement = .{ .kind = kind, .raw = measured };
        const l: Measurement = .{ .kind = kind, .raw = limit };
        if (!m.isFinite() or !l.isFinite()) return false;
    }
    for (v.fix_value.items) |fix| if (!fix.isFinite()) return false;
    return true;
}

/// Each row of `v` as a JSON object, comma-separated.
fn writeRows(w: *Writer, strings: *const StrTable, layers: *const LayerTable, grid: Grid, v: *const Violations) Writer.Error!void {
    // The sentinel sits past every table, so it never reads as a name.
    assert(layers.len() <= @backingInt(report.no_layer));
    for (0..v.len()) |i| {
        const row: u32 = @intCast(i);
        const r = v.get(row);
        if (r.layer != report.no_layer) assert(@backingInt(r.layer) < layers.len());
        if (row > 0) try w.writeByte(',');
        try w.writeAll("{\"rule\":");
        try writeString(w, strings.resolve(r.rule));
        try w.print(",\"layer\":{d},\"layer_name\":", .{@backingInt(r.layer)});
        if (r.layer == report.no_layer) try w.writeAll("null") else try writeString(w, strings.resolve(layers.name(r.layer)));
        try w.print(",\"severity\":\"{s}\",\"at\":{{\"unit\":\"nm\",\"x\":", .{@tagName(r.severity)});
        try float.fixed6(w, grid.toLength(r.at.x).raw);
        try w.writeAll(",\"y\":");
        try float.fixed6(w, grid.toLength(r.at.y).raw);
        try w.writeAll("},\"measured\":");
        try writeMeasurement(w, grid, r.measured);
        try w.writeAll(",\"limit\":");
        try writeMeasurement(w, grid, r.limit);
        try w.writeAll(",\"shapes\":[");
        try writeShape(w, strings, text_.shapeOf(v, r.shape_a));
        try w.writeByte(',');
        try writeShape(w, strings, text_.shapeOf(v, r.shape_b));
        try w.writeByte(']');
        if (v.differences.of(row)) |x| {
            const box: ?[2]geom.Point = if (v.markerOf(row)) |m| m.points[0..2].* else null;
            try difference.writeJson(w, strings, grid, x, box);
        }
        if (v.labelsOf(row)) |names| {
            try w.writeAll(",\"labels\":[");
            try writeString(w, strings.resolve(names[0]));
            try w.writeByte(',');
            try writeString(w, strings.resolve(names[1]));
            try w.writeByte(']');
        }
        switch (v.placeOf(row)) {
            .none => {},
            .step => |s| try w.print(",\"place\":{{\"route\":{d},\"routes\":{d},\"step\":{d},\"steps\":{d}}}", .{ s.route, s.routes, r.measured.exact(), r.limit.exact() }),
            .cut => try w.print(",\"place\":{{\"cut_shape\":{d},\"cut_size\":{d}}}", .{ r.measured.exact(), r.limit.exact() }),
            .deferred => |why| try w.print(",\"place\":{{\"deferred\":{d},\"pairs\":{d},\"because\":\"{t}\"}}", .{ r.measured.exact(), r.limit.exact(), why }),
        }
        if (v.fixOf(row)) |fix| {
            try w.writeAll(",\"fix\":");
            try writeMeasurement(w, grid, fix);
        }
        if (v.loadOf(row)) |load| {
            try w.writeAll(",\"load\":{\"instance\":");
            try writeString(w, strings.resolve(load.instance));
            try w.writeAll(",\"terminal\":");
            try writeString(w, strings.resolve(load.terminal));
            try w.writeByte('}');
        }
        if (v.subjectOf(row)) |x| {
            try w.print(",\"{t}\":", .{x.what});
            try writeString(w, strings.resolve(x.name));
            if (x.layer) |layer| {
                try w.writeAll(",\"label_layer\":");
                try writeString(w, strings.resolve(layer));
            }
            if (x.cell) |cell| {
                try w.writeAll(",\"cell\":");
                try writeString(w, strings.resolve(cell));
            }
        }
        try writeProperties(w, strings, grid, v, row);
        try w.writeByte('}');
    }
}

/// Row `row`'s properties as `,"properties":{"name":<measurement>,...}`,
/// in the order the rule added them; nothing when it has none.
/// ponytail: a scan of every property per row, as `fixOf` scans; index
/// by row if a report with many properties makes this slow.
fn writeProperties(w: *Writer, strings: *const StrTable, grid: Grid, v: *const Violations, row: u32) Writer.Error!void {
    assert(v.prop_row.items.len == v.props.items.len);
    var first = true;
    for (v.prop_row.items, v.props.items) |r, p| {
        if (r != row) continue;
        try w.writeAll(if (first) ",\"properties\":{" else ",");
        first = false;
        try writeString(w, strings.resolve(p.name));
        try w.writeByte(':');
        try writeMeasurement(w, grid, p.value);
    }
    if (!first) try w.writeByte('}');
}

/// `shape`'s layer and its number there, or `null` for no shape.
fn writeShape(w: *Writer, strings: *const StrTable, shape: ?report.LayerShape) Writer.Error!void {
    const s = shape orelse return w.writeAll("null");
    try w.writeAll("{\"layer\":");
    try writeString(w, strings.resolve(s.layer));
    try w.print(",\"number\":{d}}}", .{s.number});
}
