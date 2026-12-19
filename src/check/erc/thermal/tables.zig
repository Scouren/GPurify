//! The `thermal_map` kind's rule table, one SoA row per deck row (catalog
//! ERC-E15): the map's layers bottom up with each slab's conductivity and
//! each layer's temperature coefficient of resistance (CSR), the cell, the
//! substrate, the boundary conditions, the device's thermal resistance, the
//! hottest a wire may run, and how the co-solve stops. In: rows pushed by
//! the deck builder or a test. Out: the columns check.zig reads.
//!
//! Contents:
//! - `pub const ThermalMapTable = struct`

const std = @import("std");
const geom = @import("geom");
const Dbu = geom.Dbu;
const LayerId = geom.LayerId;
const RuleHead = @import("../head.zig").RuleHead;
const Kelvin = @import("../electrical/root.zig").tables.Kelvin;

/// `thermal_map` rows. Invariant: `layer_start` has a row more than the
/// head, `layer`, `conductivity` and `tcr` are parallel, every other column
/// has a row per head row.
pub const ThermalMapTable = struct {
    head: RuleHead = .{},
    layer_start: std.ArrayList(u32) = .empty,
    /// The conductors the map holds, bottom up: each its slab's top.
    layer: std.ArrayList(LayerId) = .empty,
    /// W/(m·K): the slab from the layer below's top to this layer's top.
    conductivity: std.ArrayList(f64) = .empty,
    /// 1/K: the layer's resistance per kelvin over the sink's temperature.
    tcr: std.ArrayList(f64) = .empty,
    cell: std.ArrayList(Dbu) = .empty,
    substrate_thickness: std.ArrayList(Dbu) = .empty,
    /// W/(m·K).
    substrate_conductivity: std.ArrayList(f64) = .empty,
    sink_temperature: std.ArrayList(Kelvin) = .empty,
    ambient_temperature: std.ArrayList(Kelvin) = .empty,
    /// W/(m²·K) from the top slab to the ambient; 0 for none.
    film_coefficient: std.ArrayList(f64) = .empty,
    /// K/W: a device's channel over the substrate under it.
    device_thermal_resistance: std.ArrayList(f64) = .empty,
    max_temperature: std.ArrayList(Kelvin) = .empty,
    /// K: the largest change of any wire's temperature that ends the co-solve.
    tolerance: std.ArrayList(f64) = .empty,
    max_iterations: std.ArrayList(u32) = .empty,
};
