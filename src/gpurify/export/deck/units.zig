//! The deck dump's units: which dimension the kind table (ingest's
//! deck/kinds.zig) gives an engine parameter of a kind, and the engine unit
//! a number of that dimension is written in (root.zig's rule `params`). In:
//! an engine kind and parameter name, or a dimension. Out: the dimension,
//! or the unit's name; null when the table names none, or the dimension is
//! not a real number in a unit.
//!
//! Contents:
//! - `pub fn dimOf(kind: []const u8, name: []const u8) ?Dim`
//! - `pub fn unitOf(dim: Dim) ?[]const u8`

const std = @import("std");
const kinds = @import("ingest").deck.kinds;
const Dim = kinds.Dim;
const Param = kinds.Param;

/// The dimension the kind table gives engine parameter `name` of `kind`:
/// a row's limit or parameter, inside a group, or the second name of a
/// pair; null when no row of the kind names it.
pub fn dimOf(kind: []const u8, name: []const u8) ?Dim {
    for (kinds.kinds) |k| {
        if (!std.mem.eql(u8, k.engine, kind)) continue;
        if (k.limit) |l| if (dimIn(l, name)) |d| return d;
        for (k.params) |p| if (dimIn(p, name)) |d| return d;
    }
    return null;
}

/// The engine unit a real number of `dim` is stored in (kinds.zig `Dim`).
pub fn unitOf(dim: Dim) ?[]const u8 {
    return switch (dim) {
        .voltage, .voltage_list => "mV",
        .current, .current_list => "uA",
        .current_per_width, .current_per_width_rows => "A/m",
        .resistance, .resistance_list => "ohm",
        .temperature => "K",
        .energy => "eV",
        .thermal_conductivity => "W/mK",
        .time => "h",
        .duration => "ns",
        .field => "V/um",
        .cap_per_area => "aF/um2",
        .cap_per_length => "aF/um",
        .per_kelvin => "1/K",
        .per_kelvin2 => "1/K2",
        .capacitance => "aF",
        .inductance, .inductance_list => "nH",
        .inductance_per_length, .inductance_per_length_list => "pH/um",
        .thermal_resistance, .thermal_resistance_list => "K/W",
        .heat_capacity, .heat_capacity_list => "pJ/K",
        .voltage_length => "V*m",
        .fraction_length => "m",
        .voltage_per_length => "V/m",
        .resistance_width => "ohm*um",
        .frequency, .frequency_list => "MHz",
        .angle, .angle_list => "deg",
        .fraction, .fraction_list, .scalar, .scalar_list, .count, .count_list, .area_table => "1",
        .length, .area, .bool, .layer, .length_pair, .models, .names, .group, .nets, .length_list, .area_list, .length_rows, .length_pair_list, .word, .opt_length_list => null,
    };
}

// ---- private ----

fn dimIn(p: Param, name: []const u8) ?Dim {
    if (std.mem.eql(u8, p.engine, name)) return p.dim;
    return switch (p.dim) {
        .group => |inner| for (inner) |q| {
            if (dimIn(q, name)) |d| break d;
        } else null,
        .length_pair, .length_pair_list => |second| if (std.mem.eql(u8, second, name)) .length else null,
        .area_table => |second| if (std.mem.eql(u8, second, name)) .scalar else null,
        else => null, // else: no other dimension carries a second name
    };
}
