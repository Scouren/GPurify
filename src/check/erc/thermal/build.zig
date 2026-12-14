//! The `thermal_map` kind's row builder (catalog ERC-E15). In: one deck row
//! (`Ctx`). Out: its columns pushed onto `ThermalMapTable`, the layers
//! bottom up with one conductivity and one temperature coefficient each.
//! A list that does not give one value per layer is a `BadTable`.
//!
//! Contents:
//! - `pub fn thermalMap(c: Ctx) Error!void`

const std = @import("std");
const Error = @import("../../drc/params.zig").Error;
const compile = @import("../compile.zig");
const Ctx = compile.Ctx;
const pushCsr = compile.pushCsr;

/// One `thermal_map` row, parameters read in their deck order.
pub fn thermalMap(c: Ctx) Error!void {
    const row = c.row;
    const layers = try row.layersFrom(1);
    const cell = try row.length("cell");
    const conductivity = try row.numbers("conductivity");
    const tcr = try row.numbers("tcr");
    if (conductivity.len != layers.len) return row.badTable("conductivity needs one value per layer");
    if (tcr.len != layers.len) return row.badTable("tcr needs one value per layer");
    const substrate_thickness = try row.length("substrate_thickness");
    const substrate_conductivity = try row.number("substrate_conductivity");
    const sink = try row.number("sink_temperature");
    const ambient = try row.number("ambient_temperature");
    const film = try row.number("film_coefficient");
    const device = try row.number("device_thermal_resistance");
    const max_temperature = try row.number("max_temperature");
    const tolerance = try row.number("tolerance");
    const max_iterations = try row.count("max_iterations");
    const t = &c.rs.tables.thermal_map;
    const gpa = c.gpa;
    try row.head(gpa, &t.head);
    try t.conductivity.appendSlice(gpa, conductivity);
    try t.tcr.appendSlice(gpa, tcr);
    try t.cell.append(gpa, cell);
    try t.substrate_thickness.append(gpa, substrate_thickness);
    try t.substrate_conductivity.append(gpa, substrate_conductivity);
    try t.sink_temperature.append(gpa, .{ .raw = sink });
    try t.ambient_temperature.append(gpa, .{ .raw = ambient });
    try t.film_coefficient.append(gpa, film);
    try t.device_thermal_resistance.append(gpa, device);
    try t.max_temperature.append(gpa, .{ .raw = max_temperature });
    try t.tolerance.append(gpa, tolerance);
    try t.max_iterations.append(gpa, max_iterations);
    try pushCsr(gpa, &t.layer_start, &t.layer, layers);
    std.debug.assert(t.layer.items.len == t.conductivity.items.len);
}
