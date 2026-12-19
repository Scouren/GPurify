//! Whether a `thermal_map` row holds values its kind can (catalog
//! ERC-E15): one row per deck (a run has one die and one map); every
//! conductivity, length and temperature positive; every coefficient of
//! resistance finite; the film and the device's thermal resistance zero or
//! more; the tolerance at least `min_tolerance_k` and the pass cap from 1 to
//! `max_passes`. In: one row. Out: nothing, or the first failing value as
//! a named error with the row and parameter in the `Diagnostic`.
//!
//! Contents:
//! - `pub const min_tolerance_k: f64`, `pub const max_passes: u32`
//! - `pub fn thermalMap(c: Check, t: *const ThermalMapTable, r: u32) Error!void`

const std = @import("std");
const Error = @import("../../drc/params.zig").Error;
const more = @import("../validate/more.zig");
const Check = more.Check;
const span = more.span;
const ThermalMapTable = @import("tables.zig").ThermalMapTable;

/// The smallest tolerance a row may state, K: a change is the difference of
/// two solves, each accurate to 1e-10 of its right-hand side, and a
/// tolerance under that noise would read rounding as a runaway.
pub const min_tolerance_k: f64 = 1e-6;

/// The most passes a row may allow: past it a co-solve is not converging.
pub const max_passes: u32 = 10_000;

/// Row `r` of the `thermal_map` table.
pub fn thermalMap(c: Check, t: *const ThermalMapTable, r: u32) Error!void {
    if (r > 0) return c.badTable("a deck states one thermal_map: a run has one die and one map");
    const s = t.layer_start.items;
    for (span(t.conductivity.items, s, r), span(t.tcr.items, s, r)) |k, alpha| {
        try c.positive("conductivity", k);
        try c.finite("tcr", alpha);
    }
    try c.length("cell", t.cell.items[r]);
    try c.length("substrate_thickness", t.substrate_thickness.items[r]);
    try c.positive("substrate_conductivity", t.substrate_conductivity.items[r]);
    try c.positive("sink_temperature", t.sink_temperature.items[r].raw);
    try c.positive("ambient_temperature", t.ambient_temperature.items[r].raw);
    try c.notNegative("film_coefficient", t.film_coefficient.items[r]);
    try c.notNegative("device_thermal_resistance", t.device_thermal_resistance.items[r]);
    try c.positive("max_temperature", t.max_temperature.items[r].raw);
    try c.finite("tolerance", t.tolerance.items[r]);
    if (!(t.tolerance.items[r] >= min_tolerance_k)) return c.nonPositive("tolerance");
    const passes = t.max_iterations.items[r];
    if (passes == 0) return c.nonPositive("max_iterations");
    if (passes > max_passes) return c.wrong("max_iterations");
    std.debug.assert(t.conductivity.items.len == t.tcr.items.len);
}
