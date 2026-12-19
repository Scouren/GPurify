//! thermal: the die's heat (catalog ERC-E15, ERC-E13). Only re-exports.
//!
//! Data decision. The map is a structured grid, so a cell is an index,
//! `(slab · ny + j) · nx + i`, and its temperature one `f64` in a flat
//! column; the slabs are two short columns (thickness, conductivity), the
//! network's conductances are generated from them and never stored apart
//! from the solve's CSR. The co-solve keeps per-edge columns parallel to
//! the supply grid's edges (temperature, resistance) and a CSR of the
//! cells each edge heats, built once per run.
//!
//! Contents:
//! - `map` (map.zig): `Stack`, `max_cells`, `no_slab`, `factor`, `solveInto`: the conduction solve
//! - `couple` (couple.zig): `Coupling`, `Verdict`, `Coupled`, `CoupleError`, `coupleInto`: the electro-thermal co-solve
//! - `fit` (fit.zig): `fitOf`, `budgetInto`: statistical EM in FIT
//! - `tables` (tables.zig): `ThermalMapTable`; `build` (build.zig): `thermalMap`; `validate` (validate.zig): `thermalMap`,
//!   `min_tolerance_k`, `max_passes`; `check` (check.zig): `MapRead`, `Ready`, `checkThermalMap`: the `thermal_map` rule
//! - `out` (out.zig): `Heat`, `ThermalOut`, `fillInto`: a caller's heat in, the map out for the report

pub const map = @import("map.zig");
pub const couple = @import("couple.zig");
pub const fit = @import("fit.zig");
pub const tables = @import("tables.zig");
pub const build = @import("build.zig");
pub const validate = @import("validate.zig");
pub const check = @import("check.zig");
pub const out = @import("out.zig");

// ---- tests ----

test {
    _ = map;
    _ = couple;
    _ = fit;
    _ = tables;
    _ = build;
    _ = validate;
    _ = check;
    _ = out;
}
