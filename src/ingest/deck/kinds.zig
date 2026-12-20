//! Every check kind the deck language spells, as data: one row per kind (and
//! per comparison, where the comparison picks the engine kind). A new engine
//! kind is one row here. In: nothing (comptime tables). Out: `kinds`, the
//! unit table (kept in units.zig) and the `pex` keys (edge_slots.zig: which
//! engine slots take edge layers).
//! Ported from crates/ingest/src/deck/kinds.rs; the rows are the Rust rows,
//! translated mechanically and in the same order (order decides ties).
//!
//! Contents:
//! - `pub const Dim = union(enum)`, `pub const Param`, `pub const Cmp`, `pub const Fixed`, `pub const Kind`
//! - `pub const tolerance: Param`
//! - `pub const Unit`, `pub const units: []const Unit` (from units.zig)
//! - `pub const kinds: []const Kind` (the rows: kinds/drc.zig, kinds/edge.zig, kinds/erc.zig; shared parameters and row constructors: kinds/params.zig)
//! - `pub const pex_keys`, `pub const optional_pex_keys`
//! - `pub fn dimName(dim: Dim) []const u8`, `pub fn elementOf(dim: Dim) ?Dim`

const std = @import("std");
const assert = std.debug.assert;
const units_table = @import("units.zig");
const drc_rows = @import("kinds/drc.zig");
const edge_rows = @import("kinds/edge.zig");
const erc_rows = @import("kinds/erc.zig");

/// What a value measures, and so which units it accepts. Each dimension
/// converts to the one unit the engine stores it in.
pub const Dim = union(enum) {
    /// Grid-checked, stored as grid units.
    length,
    /// Checked against the square of the grid, stored as square grid units.
    area,
    /// mV.
    voltage,
    /// uA.
    current,
    /// A/m.
    current_per_width,
    /// ohm.
    resistance,
    /// K.
    temperature,
    /// eV.
    energy,
    /// W/(m·K), written `W/mK`.
    thermal_conductivity,
    /// h.
    time,
    /// ns, a simulated time (`sim_floating_gate`).
    duration,
    /// V/um, an electric field (numerically mV/nm).
    field,
    /// aF/um2 (PEX only).
    cap_per_area,
    /// aF/um (PEX only).
    cap_per_length,
    /// 1/K, a first-order temperature coefficient (PEX only).
    per_kelvin,
    /// 1/K², a second-order temperature coefficient (PEX only).
    per_kelvin2,
    /// aF (an LVS tolerance on a capacitance).
    capacitance,
    /// nH (an inductor's inductance, an LVS tolerance on one).
    inductance,
    /// pH/um, an inductance per length of wire (numerically nH/mm).
    inductance_per_length,
    /// K/W, a lumped thermal resistance.
    thermal_resistance,
    /// pJ/K, a lumped heat capacity.
    heat_capacity,
    /// V·m (SI), written `mV·um`: a threshold-voltage mismatch area
    /// coefficient (`matching` only).
    voltage_length,
    /// m (SI, a fraction times a length), written `%·um`: a mismatch area
    /// coefficient of a ratio (`matching` only).
    fraction_length,
    /// V/m (SI), written `uV/um`: a threshold-voltage gradient (`matching` only).
    voltage_per_length,
    /// Ω·µm, written `ohm·um`: a contact's resistance times its width (PEX only).
    resistance_width,
    /// 0..=1, written bare or as `%`.
    fraction,
    /// deg, a whole number.
    angle,
    /// A bare number.
    scalar,
    /// A bare unsigned integer.
    count,
    /// `true` or `false`.
    bool,
    /// A declared layer.
    layer,
    /// `a x b`, two lengths; the second goes to the named engine param.
    length_pair: []const u8,
    /// `[0deg, 90deg]`; one engine param per element, in degrees.
    angle_list,
    /// `["model", ..]`, device model names; one engine param per element.
    models,
    /// `["name", ..]`, quoted names that are not device models (net types,
    /// type sets, `"!"`), never looked up among the `device` statements.
    names,
    /// `(name: value, ..)`, a nested set of params.
    group: []const Param,
    /// `same` or `different`; `same` is the engine flag.
    nets,
    /// `[a, b, ..]`, lengths; one engine param per element.
    length_list,
    /// `[a, b, ..]`, voltages; one engine param per element, in mV.
    voltage_list,
    /// MHz, a frequency.
    frequency,
    /// `[a, b, ..]`, frequencies; one engine param per element, in MHz.
    frequency_list,
    /// `[a, b, ..]`, resistances; one engine param per element, in ohm.
    resistance_list,
    /// `[a, b, ..]`, currents; one engine param per element, in uA.
    current_list,
    /// `[a, b, ..]`, thermal resistances; one engine param per element, in K/W.
    thermal_resistance_list,
    /// `[a, b, ..]`, heat capacities; one engine param per element, in pJ/K.
    heat_capacity_list,
    /// `[a, b, ..]`, inductances; one engine param per element, in nH.
    inductance_list,
    /// `[a, b, ..]`, inductances per length; one engine param per element, in pH/um.
    inductance_per_length_list,
    /// `[[a, b, ..], ..]`, rows of current per width; one engine param per
    /// cell, row by row, in A/m.
    current_per_width_rows,
    /// `[a, b, ..]`, fractions written bare or as `%`, from 0 to 1.
    fraction_list,
    /// `[a, b, ..]`, bare whole numbers; one engine param per element.
    count_list,
    /// `[a, b, ..]`, bare numbers; one engine param per element.
    scalar_list,
    /// `[a, b, ..]`, areas, in square grid units.
    area_list,
    /// `[[a, b, ..], ..]`, rows of lengths; one engine param per cell, row by row.
    length_rows,
    /// `[a x b, ..]`, pairs of lengths; per pair, the first to the param's
    /// engine name and the second to the named one.
    length_pair_list: []const u8,
    /// One of the listed bare words; the engine param is its index, a count.
    word: []const []const u8,
    /// `[(area, n), ..]`, a piecewise-linear table (LEF's `PWL`), areas
    /// rising strictly; per point, the area to the param's engine name and
    /// the number to the named one.
    area_table: []const u8,
    /// `[none, a, ..]`, lengths or `none`; one engine param per element, a
    /// length or, for `none`, the flag `false`.
    opt_length_list,
};

/// One named argument: the deck's name, the engine's, and what it accepts.
pub const Param = struct {
    name: []const u8,
    engine: []const u8,
    dim: Dim,
    /// `none` is legal and leaves the engine param absent.
    none: bool = false,
    /// The row may leave it out, which reads as `none`: a parameter added
    /// to a kind after decks were written with it.
    omit: bool = false,
};

/// The comparison a kind is written with: `absent`, none (every value is a
/// named argument); `ge`, `>=`, a minimum; `le`, `<=`, a maximum; `eq`, `==`,
/// an exact value.
pub const Cmp = enum { absent, ge, le, eq };

/// An engine flag a kind row implies: its name and value.
pub const Fixed = struct { []const u8, bool };

/// One row of the kind table.
pub const Kind = struct {
    /// The deck's name, `width` in `width(met1) >= 140nm`.
    name: []const u8,
    /// A bare word among the layer arguments that selects this row (`opposite`).
    modifier: ?[]const u8 = null,
    cmp: Cmp,
    /// The engine kind name `check` matches on.
    engine: []const u8,
    /// Engine layer slot `i` takes deck layer argument `layers[i]`.
    layers: []const u8,
    /// Further layer arguments follow the fixed ones.
    more: bool = false,
    /// The engine param the comparison value fills.
    limit: ?Param = null,
    params: []const Param = &.{},
    /// Engine flag params the row implies.
    fixed: []const Fixed = &.{},
};

/// A rule's distance tolerance, `rule <id> tolerance <length> <kind>(..)`:
/// a finding whose reported length is within it of the limit is dropped.
/// Any kind with a length limit takes it; absent, it is off.
pub const tolerance: Param = .{ .name = "tolerance", .engine = "rule_tolerance", .dim = .length };

/// The units a deck number may carry (units.zig).
pub const Unit = units_table.Unit;
pub const units = units_table.units;

/// The PEX keys, each given at most once per `pex` statement, and every one
/// but the `optional_pex_keys` required. `side_dielectric` is the
/// dielectric beside the layer's shapes, from its height to its top, where
/// it differs from `dielectric` above them (extract `Stack.side_k`).
pub const pex_keys = [10]struct { []const u8, Dim }{
    .{ "thickness", .length },
    .{ "height", .length },
    .{ "sheet", .resistance },
    .{ "dielectric", .scalar },
    .{ "area_cap", .cap_per_area },
    .{ "fringe_cap", .cap_per_length },
    .{ "tc1", .per_kelvin },
    .{ "tc2", .per_kelvin2 },
    .{ "dielectric_tc", .per_kelvin },
    .{ "side_dielectric", .scalar },
};

/// The `pex_keys` a row may leave out: a dielectric or side dielectric the
/// process does not state (stated, it must be positive), and the
/// temperature coefficients (`tc1` and `tc2` together, exactly with a
/// `temperature`; `dielectric_tc` only with one).
pub const optional_pex_keys = [5][]const u8{ "dielectric", "tc1", "tc2", "dielectric_tc", "side_dielectric" };

/// Every kind row, DRC then ERC, in the Rust table order: among rows alike
/// but for their named arguments, the first wins a tie. The rows live in
/// kinds/ by domain: polygon DRC, edge DRC, ERC.
pub const kinds: []const Kind = &(drc_rows.rows ++ edge_rows.rows ++ erc_rows.rows);

/// The rows `kinds` held when the table was split by domain
/// (kinds/order.golden); a row added or removed changes both.
const row_count = 268;

comptime {
    assert(kinds.len == row_count);
}

/// How a dimension reads in an error.
pub fn dimName(dim: Dim) []const u8 {
    return switch (dim) {
        .length => "a length",
        .area => "an area",
        .voltage => "a voltage",
        .current => "a current",
        .current_per_width => "a current per width",
        .resistance => "a resistance",
        .temperature => "a temperature",
        .energy => "an energy",
        .thermal_conductivity => "a thermal conductivity",
        .time => "a time",
        .duration => "a duration",
        .field => "an electric field",
        .cap_per_area => "a capacitance per area",
        .cap_per_length => "a capacitance per length",
        .per_kelvin => "a coefficient per kelvin",
        .per_kelvin2 => "a coefficient per kelvin squared",
        .capacitance => "a capacitance",
        .inductance => "an inductance",
        .inductance_per_length => "an inductance per length",
        .thermal_resistance => "a thermal resistance",
        .heat_capacity => "a heat capacity",
        .voltage_length => "a voltage times a length",
        .fraction_length => "a fraction times a length",
        .voltage_per_length => "a voltage per length",
        .resistance_width => "a resistance times a width",
        .fraction => "a fraction",
        .angle => "an angle",
        .scalar => "a number",
        .count => "a count",
        .bool => "true or false",
        .layer => "a layer",
        .length_pair => "a pair of lengths",
        .angle_list => "a list of angles",
        .models => "a list of model names",
        .names => "a list of names",
        .group => "named arguments",
        .nets => "same or different",
        .length_list => "a list of lengths",
        .length_rows => "a list of rows of lengths",
        .length_pair_list => "a list of pairs of lengths",
        .word => "one of the listed words",
        .voltage_list => "a list of voltages",
        .fraction_list => "a list of fractions",
        .count_list => "a list of counts",
        .scalar_list => "a list of numbers",
        .area_list => "a list of areas",
        .area_table => "a list of (area, number) points",
        .opt_length_list => "a list of lengths or none",
        .frequency => "a frequency",
        .frequency_list => "a list of frequencies",
        .resistance_list => "a list of resistances",
        .current_list => "a list of currents",
        .thermal_resistance_list => "a list of thermal resistances",
        .heat_capacity_list => "a list of heat capacities",
        .inductance_list => "a list of inductances",
        .inductance_per_length_list => "a list of inductances per length",
        .current_per_width_rows => "a list of rows of currents per width",
    };
}

/// The dimension of one element of a list of quantities; null for any
/// other dimension.
pub fn elementOf(dim: Dim) ?Dim {
    return switch (dim) {
        .voltage_list => .voltage,
        .frequency_list => .frequency,
        .resistance_list => .resistance,
        .current_list => .current,
        .thermal_resistance_list => .thermal_resistance,
        .heat_capacity_list => .heat_capacity,
        .inductance_list => .inductance,
        .inductance_per_length_list => .inductance_per_length,
        else => null, // else: no other dimension is a list of one quantity
    };
}

// ---- private ----

// ---- tests ----

/// One line per row of `kinds`: its name, modifier, comparison, engine,
/// layer slots, whether more layers follow, its limit's engine name, then
/// each parameter's deck and engine names and each fixed flag.
fn orderText(gpa: std.mem.Allocator) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    for (kinds) |k| {
        try out.print(gpa, "{s} {s} {t} {s} {any} more={any} limit={s}", .{ k.name, k.modifier orelse "-", k.cmp, k.engine, k.layers, k.more, if (k.limit) |l| l.engine else "-" });
        for (k.params) |prm| try out.print(gpa, " {s}:{s}", .{ prm.name, prm.engine });
        for (k.fixed) |f| try out.print(gpa, " ={s}:{any}", .{ f[0], f[1] });
        try out.append(gpa, '\n');
    }
    assert(out.items.len > kinds.len);
    return out.toOwnedSlice(gpa);
}

test "the rows keep the order and parameters they had in one file" {
    // Oracle: golden, kinds/order.golden, written by this `orderText` from
    // the one-file table at ba48a20 (the commit before the split), once;
    // row order decides ties, so a row moved between files must not move
    // in `kinds`. A row added at the end of a domain file changes it, and
    // the golden is regenerated with the row in its place.
    const gpa = std.testing.allocator;
    const text = try orderText(gpa);
    defer gpa.free(text);
    try std.testing.expectEqualStrings(@embedFile("kinds/order.golden"), text);
}
