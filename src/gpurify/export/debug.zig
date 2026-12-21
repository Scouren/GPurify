//! The path debug in the report (catalog ERC-E16, report E40). In: the
//! `Debug` table a run's `report path` lines filled (`Outputs.debug`).
//! Out: its lines in the text report and its `path_debug` and
//! `path_refused` keys in the JSON one. A run without `report path` lines
//! writes neither, so its bytes are as before.
//!
//! Text, after the violations, per explained finding:
//! - `path <rule> (<x> nm, <y> nm) to (<x> nm, <y> nm): reported <R> ohm, solved <R> ohm`
//! - per path step, `  segment <layer> (<x> nm, <y> nm) to (..): <r> ohm, share <s> ohm`
//! - per layer, `  layer <layer>: <r> ohm`
//! - per heat-map point, `  heat (<x> nm, <y> nm): <r> ohm`
//!
//! and per refusal `path <rule> refused: <why>`. JSON: `"path_debug":[{
//! "rule", "from", "to", "reported", "solved", "pitch", "segments":[{
//! "layer", "from", "to", "ohms", "share"}], "layers":[{"layer", "ohms"}],
//! "heat":[{"at", "ohms"}]}]` and `"path_refused":[{"rule", "why"}]`.
//! Numbers follow the other report tables: the text the shortest decimal
//! that reads back as the same `f64` (geom.float `display`), the JSON six
//! decimals of the exact value (`fixed6`), resistances in ohm, points and
//! the pitch in nm.
//!
//! Contents:
//! - `pub fn writeText(w: *std.Io.Writer, strings: *const StrTable, layers: *const LayerTable, grid: Grid, d: *const Debug) std.Io.Writer.Error!void`
//! - `pub fn writeJson(w: *std.Io.Writer, strings: *const StrTable, layers: *const LayerTable, grid: Grid, d: *const Debug) std.Io.Writer.Error!void`

const std = @import("std");
const Writer = std.Io.Writer;
const geom = @import("geom");
const Grid = geom.Grid;
const Point = geom.Point;
const StrTable = geom.StrTable;
const float = geom.float;
const LayerTable = @import("ingest").deck.LayerTable;
const Debug = @import("check").erc.debug.Debug;
const writeString = @import("json.zig").writeString;

/// The debug lines; nothing when the table is empty.
pub fn writeText(w: *Writer, strings: *const StrTable, layers: *const LayerTable, grid: Grid, d: *const Debug) Writer.Error!void {
    for (0..d.len()) |i| {
        const k: u32 = @intCast(i);
        try w.print("path {s} ", .{strings.resolve(d.rule.items[k])});
        try point(w, grid, d.from.items[k]);
        try w.writeAll(" to ");
        try point(w, grid, d.to.items[k]);
        try w.writeAll(": reported ");
        try float.display(w, d.reported.items[k].raw);
        try w.writeAll(" ohm, solved ");
        try float.display(w, d.solved.items[k].raw);
        try w.writeAll(" ohm\n");
        const seg = d.segmentsOf(k);
        for (seg.start..seg.end) |s| {
            try w.print("  segment {s} ", .{strings.resolve(layers.name(d.seg_layer.items[s]))});
            try point(w, grid, d.seg_from.items[s]);
            try w.writeAll(" to ");
            try point(w, grid, d.seg_to.items[s]);
            try w.writeAll(": ");
            try float.display(w, d.seg_ohms.items[s].raw);
            try w.writeAll(" ohm, share ");
            try float.display(w, d.seg_share.items[s].raw);
            try w.writeAll(" ohm\n");
        }
        const lay = d.layersOf(k);
        for (lay.start..lay.end) |r| {
            try w.print("  layer {s}: ", .{strings.resolve(layers.name(d.row_layer.items[r]))});
            try float.display(w, d.row_ohms.items[r].raw);
            try w.writeAll(" ohm\n");
        }
        const heat = d.heatOf(k);
        for (heat.start..heat.end) |h| {
            try w.writeAll("  heat ");
            try point(w, grid, d.heat_at.items[h]);
            try w.writeAll(": ");
            try float.display(w, d.heat_ohms.items[h].raw);
            try w.writeAll(" ohm\n");
        }
    }
    for (d.refused_rule.items, d.refused_why.items) |rule, why| try w.print("path {s} refused: {s}\n", .{ strings.resolve(rule), why });
}

/// The `path_debug` and `path_refused` keys, each with a leading comma;
/// nothing when the table is empty.
pub fn writeJson(w: *Writer, strings: *const StrTable, layers: *const LayerTable, grid: Grid, d: *const Debug) Writer.Error!void {
    if (d.len() > 0) {
        try w.writeAll(",\"path_debug\":[");
        for (0..d.len()) |i| {
            const k: u32 = @intCast(i);
            if (k > 0) try w.writeByte(',');
            try w.writeAll("{\"rule\":");
            try writeString(w, strings.resolve(d.rule.items[k]));
            try w.writeAll(",\"from\":");
            try jsonPoint(w, grid, d.from.items[k]);
            try w.writeAll(",\"to\":");
            try jsonPoint(w, grid, d.to.items[k]);
            try w.writeAll(",\"reported\":");
            try float.fixed6(w, d.reported.items[k].raw);
            try w.writeAll(",\"solved\":");
            try float.fixed6(w, d.solved.items[k].raw);
            try w.writeAll(",\"pitch\":");
            try float.fixed6(w, grid.toLength(d.pitch.items[k]).raw);
            try w.writeAll(",\"segments\":[");
            const seg = d.segmentsOf(k);
            for (seg.start..seg.end) |s| {
                if (s > seg.start) try w.writeByte(',');
                try w.writeAll("{\"layer\":");
                try writeString(w, strings.resolve(layers.name(d.seg_layer.items[s])));
                try w.writeAll(",\"from\":");
                try jsonPoint(w, grid, d.seg_from.items[s]);
                try w.writeAll(",\"to\":");
                try jsonPoint(w, grid, d.seg_to.items[s]);
                try w.writeAll(",\"ohms\":");
                try float.fixed6(w, d.seg_ohms.items[s].raw);
                try w.writeAll(",\"share\":");
                try float.fixed6(w, d.seg_share.items[s].raw);
                try w.writeByte('}');
            }
            try w.writeAll("],\"layers\":[");
            const lay = d.layersOf(k);
            for (lay.start..lay.end) |r| {
                if (r > lay.start) try w.writeByte(',');
                try w.writeAll("{\"layer\":");
                try writeString(w, strings.resolve(layers.name(d.row_layer.items[r])));
                try w.writeAll(",\"ohms\":");
                try float.fixed6(w, d.row_ohms.items[r].raw);
                try w.writeByte('}');
            }
            try w.writeAll("],\"heat\":[");
            const heat = d.heatOf(k);
            for (heat.start..heat.end) |h| {
                if (h > heat.start) try w.writeByte(',');
                try w.writeAll("{\"at\":");
                try jsonPoint(w, grid, d.heat_at.items[h]);
                try w.writeAll(",\"ohms\":");
                try float.fixed6(w, d.heat_ohms.items[h].raw);
                try w.writeByte('}');
            }
            try w.writeAll("]}");
        }
        try w.writeByte(']');
    }
    if (d.refused_rule.items.len == 0) return;
    try w.writeAll(",\"path_refused\":[");
    for (d.refused_rule.items, d.refused_why.items, 0..) |rule, why, i| {
        if (i > 0) try w.writeByte(',');
        try w.writeAll("{\"rule\":");
        try writeString(w, strings.resolve(rule));
        try w.writeAll(",\"why\":");
        try writeString(w, why);
        try w.writeByte('}');
    }
    try w.writeByte(']');
}

// ---- private ----

fn point(w: *Writer, grid: Grid, p: Point) Writer.Error!void {
    try w.writeByte('(');
    try float.display(w, grid.toLength(p.x).raw);
    try w.writeAll(" nm, ");
    try float.display(w, grid.toLength(p.y).raw);
    try w.writeAll(" nm)");
}

fn jsonPoint(w: *Writer, grid: Grid, p: Point) Writer.Error!void {
    try w.writeAll("{\"unit\":\"nm\",\"x\":");
    try float.fixed6(w, grid.toLength(p.x).raw);
    try w.writeAll(",\"y\":");
    try float.fixed6(w, grid.toLength(p.y).raw);
    try w.writeByte('}');
}
