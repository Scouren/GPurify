//! The deck's units: each name, the dimension it measures, and its power
//! of ten to the engine unit that dimension is stored in. Split out of
//! kinds.zig, which re-exports both. In: nothing (a comptime table).
//!
//! Contents:
//! - `pub const Unit`, `pub const units: []const Unit`

const Dim = @import("kinds.zig").Dim;

/// A unit, the dimension it belongs to, and the power of ten to the engine
/// unit. `C` is not here: it is an offset, handled where temperatures are read.
pub const Unit = struct { name: []const u8, dim: Dim, shift: i32 };

/// Every unit the deck reads, by name.
pub const units: []const Unit = &.{
    .{ .name = "nm", .dim = .length, .shift = 0 },
    .{ .name = "um", .dim = .length, .shift = 3 },
    .{ .name = "mm", .dim = .length, .shift = 6 },
    .{ .name = "nm2", .dim = .area, .shift = 0 },
    .{ .name = "um2", .dim = .area, .shift = 6 },
    .{ .name = "mm2", .dim = .area, .shift = 12 },
    .{ .name = "mV", .dim = .voltage, .shift = 0 },
    .{ .name = "V", .dim = .voltage, .shift = 3 },
    .{ .name = "nA", .dim = .current, .shift = -3 },
    .{ .name = "uA", .dim = .current, .shift = 0 },
    .{ .name = "mA", .dim = .current, .shift = 3 },
    .{ .name = "A", .dim = .current, .shift = 6 },
    .{ .name = "uA/um", .dim = .current_per_width, .shift = 0 },
    .{ .name = "mA/um", .dim = .current_per_width, .shift = 3 },
    .{ .name = "A/m", .dim = .current_per_width, .shift = 0 },
    .{ .name = "Hz", .dim = .frequency, .shift = -6 },
    .{ .name = "kHz", .dim = .frequency, .shift = -3 },
    .{ .name = "MHz", .dim = .frequency, .shift = 0 },
    .{ .name = "GHz", .dim = .frequency, .shift = 3 },
    .{ .name = "mohm", .dim = .resistance, .shift = -3 },
    .{ .name = "ohm", .dim = .resistance, .shift = 0 },
    .{ .name = "kohm", .dim = .resistance, .shift = 3 },
    .{ .name = "Mohm", .dim = .resistance, .shift = 6 },
    .{ .name = "K", .dim = .temperature, .shift = 0 },
    .{ .name = "eV", .dim = .energy, .shift = 0 },
    .{ .name = "W/mK", .dim = .thermal_conductivity, .shift = 0 },
    .{ .name = "h", .dim = .time, .shift = 0 },
    .{ .name = "V/um", .dim = .field, .shift = 0 },
    .{ .name = "V/nm", .dim = .field, .shift = 3 },
    .{ .name = "MV/cm", .dim = .field, .shift = 2 },
    .{ .name = "aF/um2", .dim = .cap_per_area, .shift = 0 },
    .{ .name = "fF/um2", .dim = .cap_per_area, .shift = 3 },
    .{ .name = "aF/um", .dim = .cap_per_length, .shift = 0 },
    .{ .name = "fF/um", .dim = .cap_per_length, .shift = 3 },
    .{ .name = "/K", .dim = .per_kelvin, .shift = 0 },
    .{ .name = "/K2", .dim = .per_kelvin2, .shift = 0 },
    .{ .name = "aF", .dim = .capacitance, .shift = 0 },
    .{ .name = "fF", .dim = .capacitance, .shift = 3 },
    .{ .name = "pF", .dim = .capacitance, .shift = 6 },
    .{ .name = "pH", .dim = .inductance, .shift = -3 },
    .{ .name = "nH", .dim = .inductance, .shift = 0 },
    .{ .name = "uH", .dim = .inductance, .shift = 3 },
    .{ .name = "%", .dim = .fraction, .shift = -2 },
    .{ .name = "mV·um", .dim = .voltage_length, .shift = -9 },
    .{ .name = "mV.um", .dim = .voltage_length, .shift = -9 },
    .{ .name = "%·um", .dim = .fraction_length, .shift = -8 },
    .{ .name = "%.um", .dim = .fraction_length, .shift = -8 },
    .{ .name = "uV/um", .dim = .voltage_per_length, .shift = 0 },
    .{ .name = "deg", .dim = .angle, .shift = 0 },
};
