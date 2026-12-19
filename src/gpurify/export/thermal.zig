//! The die's thermal map in the report (catalog ERC-E15). In: the
//! `ThermalOut` a converged `thermal_map` row left (check's
//! erc/thermal/out.zig). Out: the wire temperature table in the text
//! report and in the JSON one (its `thermal` key), and the plain grid file
//! `--thermal-map <path>` writes. A run without a converged map writes no
//! table, and the JSON report no `thermal` key, so its bytes are as before.
//!
//! The text table, after the violations: `thermal map <rule>: <n> wires`,
//! then a line per supply wire, `<layer> (<x> nm, <y> nm) to (<x> nm,
//! <y> nm) <current> uA <temperature> K`, the first point the one its
//! findings sit at. Numbers as the text report prints a measured value
//! (geom.float `display`), so a finding's temperature and its wire's row
//! read the same. In JSON: `"thermal":{"rule", "wires":[{"layer",
//! "from", "to", "current", "temperature"}]}`, numbers `fixed6`.
//!
//! The grid file is text, `#` a comment, one record per line:
//! - `gpurify-thermal-map 1`
//! - `cell <nm> origin <x nm> <y nm> nx <nx> ny <ny> slabs <nz>`
//! - `sink <K> ambient <K> film <W/(m²·K)>`
//! - per slab, the substrate first, `slab <z> thickness <m> conductivity <W/(m·K)>`
//! - per cell, slabs bottom up and rows of `nx`, `<z> <j> <i> <K> <W>`:
//!   its temperature and the heat dissipated in it.
//!
//! Every number is the shortest decimal that reads back as the same
//! `f64`, so the file read back is the map: its cells, and with the stack
//! lines the heat crossing its boundaries.
//!
//! Contents:
//! - `pub fn writeText(w: *std.Io.Writer, strings: *const StrTable, layers: *const LayerTable, t: *const ThermalOut) std.Io.Writer.Error!void`
//! - `pub fn writeJson(w: *std.Io.Writer, strings: *const StrTable, layers: *const LayerTable, t: *const ThermalOut) std.Io.Writer.Error!void`
//! - `pub fn writeGrid(w: *std.Io.Writer, t: *const ThermalOut) std.Io.Writer.Error!void`

const std = @import("std");
const Writer = std.Io.Writer;
const assert = std.debug.assert;
const geom = @import("geom");
const Grid = geom.Grid;
const Point = geom.Point;
const StrTable = geom.StrTable;
const float = geom.float;
const LayerTable = @import("ingest").deck.LayerTable;
const ThermalOut = @import("check").erc.thermal.out.ThermalOut;
const writeString = @import("json.zig").writeString;

/// The wire table; nothing when no map converged.
pub fn writeText(w: *Writer, strings: *const StrTable, layers: *const LayerTable, t: *const ThermalOut) Writer.Error!void {
    if (!t.solved) return;
    assertOut(t);
    try w.print("thermal map {s}: {d} wires\n", .{ strings.resolve(t.rule), t.wireCount() });
    for (t.wire_layer.items, t.wire_from.items, t.wire_to.items, t.wire_current.items, t.wire_k.items) |layer, from, to, current, kelvin| {
        try w.print("  {s} ", .{strings.resolve(layers.name(layer))});
        try point(w, t.grid, from);
        try w.writeAll(" to ");
        try point(w, t.grid, to);
        try w.writeByte(' ');
        try float.display(w, current);
        try w.writeAll(" uA ");
        try float.display(w, kelvin);
        try w.writeAll(" K\n");
    }
}

/// `,"thermal":{...}`, to follow a JSON key; nothing when no map converged.
pub fn writeJson(w: *Writer, strings: *const StrTable, layers: *const LayerTable, t: *const ThermalOut) Writer.Error!void {
    if (!t.solved) return;
    assertOut(t);
    try w.writeAll(",\"thermal\":{\"rule\":");
    try writeString(w, strings.resolve(t.rule));
    try w.writeAll(",\"wires\":[");
    for (t.wire_layer.items, t.wire_from.items, t.wire_to.items, t.wire_current.items, t.wire_k.items, 0..) |layer, from, to, current, kelvin, i| {
        if (i > 0) try w.writeByte(',');
        try w.writeAll("{\"layer\":");
        try writeString(w, strings.resolve(layers.name(layer)));
        try w.writeAll(",\"from\":");
        try jsonPoint(w, t.grid, from);
        try w.writeAll(",\"to\":");
        try jsonPoint(w, t.grid, to);
        try w.writeAll(",\"current\":{\"unit\":\"uA\",\"value\":");
        try float.fixed6(w, current);
        try w.writeAll("},\"temperature\":{\"unit\":\"K\",\"value\":");
        try float.fixed6(w, kelvin);
        try w.writeAll("}}");
    }
    try w.writeAll("]}");
}

/// The grid file (module doc). Asserts a converged map.
pub fn writeGrid(w: *Writer, t: *const ThermalOut) Writer.Error!void {
    assert(t.solved);
    assertOut(t);
    const slabs = t.thickness_m.items.len;
    try w.writeAll("gpurify-thermal-map 1\ncell ");
    try float.display(w, t.grid.toLength(t.cell).raw);
    try w.writeAll(" origin ");
    try float.display(w, t.grid.toLength(t.origin.x).raw);
    try w.writeByte(' ');
    try float.display(w, t.grid.toLength(t.origin.y).raw);
    try w.print(" nx {d} ny {d} slabs {d}\nsink ", .{ t.nx, t.ny, slabs });
    try float.display(w, t.sink_k);
    try w.writeAll(" ambient ");
    try float.display(w, t.ambient_k);
    try w.writeAll(" film ");
    try float.display(w, t.film);
    try w.writeByte('\n');
    for (t.thickness_m.items, t.conductivity.items, 0..) |thickness, k, z| {
        try w.print("slab {d} thickness ", .{z});
        try float.display(w, thickness);
        try w.writeAll(" conductivity ");
        try float.display(w, k);
        try w.writeByte('\n');
    }
    try w.writeAll("# slab row column kelvin watts\n");
    const per_slab = @as(usize, t.nx) * t.ny;
    for (t.cell_k.items, t.cell_w.items, 0..) |kelvin, watts, c| {
        try w.print("{d} {d} {d} ", .{ c / per_slab, c % per_slab / t.nx, c % t.nx });
        try float.display(w, kelvin);
        try w.writeByte(' ');
        try float.display(w, watts);
        try w.writeByte('\n');
    }
}

// ---- private ----

fn assertOut(t: *const ThermalOut) void {
    const n = t.wire_k.items.len;
    assert(t.wire_layer.items.len == n and t.wire_from.items.len == n and t.wire_to.items.len == n and t.wire_current.items.len == n);
    assert(t.thickness_m.items.len == t.conductivity.items.len and t.thickness_m.items.len > 0);
    assert(t.cell_k.items.len == t.cell_w.items.len and t.cell_k.items.len == @as(usize, t.nx) * t.ny * t.thickness_m.items.len);
}

/// `(x nm, y nm)`.
fn point(w: *Writer, grid: Grid, p: Point) Writer.Error!void {
    try w.writeByte('(');
    try float.display(w, grid.toLength(p.x).raw);
    try w.writeAll(" nm, ");
    try float.display(w, grid.toLength(p.y).raw);
    try w.writeAll(" nm)");
}

/// `{"unit":"nm","x":…,"y":…}`, as a finding's `at`.
fn jsonPoint(w: *Writer, grid: Grid, p: Point) Writer.Error!void {
    try w.writeAll("{\"unit\":\"nm\",\"x\":");
    try float.fixed6(w, grid.toLength(p.x).raw);
    try w.writeAll(",\"y\":");
    try float.fixed6(w, grid.toLength(p.y).raw);
    try w.writeByte('}');
}
