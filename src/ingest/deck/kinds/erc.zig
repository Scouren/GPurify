//! The ERC kind rows, in the Rust table order, then the rows this port
//! adds, after the DRC rows (drc.zig, edge.zig). In: nothing (comptime).
//! Out: `rows`, the last part of `kinds` (kinds.zig).
//!
//! Contents:
//! - `pub const rows: [_]Kind`

const root = @import("../kinds.zig");
const Kind = root.Kind;
const Param = root.Param;
const params = @import("params.zig");
const oxide = params.oxide;
const esd_values = params.esd_values;
const channels = params.channels;
const voltage_space = params.voltage_space;
const em_density = params.em_density;
const em_ac = params.em_ac;
const esd_path = params.esd_path;
const cmp_model = params.cmp_model;
const p = params.p;
const opt = params.opt;
const omitted = params.omitted;
const erc = params.erc;
const over = params.over;

/// The rows, in table order (order decides ties); a new row goes at the end.
pub const rows = [_]Kind{
    erc("antenna", &.{ 0, 1 }, true, &.{ p("max_ratio", "max_ratio", .scalar), opt("sidewall", "sidewall_thickness", .length), opt("diode", "diode_layer", .layer), opt("diode_area", "diode_area", .area), opt("diode_min", "diode_min", .area), oxide, stage }),
    erc("antenna_electrical", &.{ 0, 1 }, true, &.{ p("max_ratio", "max_ratio", .scalar), opt("sidewall", "sidewall_thickness", .length), p("cut_factor", "cut_factor", .scalar), opt("diode", "diode_layer", .layer), p("diode_credit", "diode_credit", .scalar), p("diode_bonus", "diode_bonus", .scalar), p("area_minus_diode", "area_minus_diode", .scalar), p("gate_plus_diode", "gate_plus_diode", .scalar), opt("diode_reduce", "diode_reduce_area", .{ .area_table = "diode_reduce" }), opt("diode_max_ratio", "diode_max_ratio_area", .{ .area_table = "diode_max_ratio" }), opt("exempt", "exempt_layer", .layer), oxide }),
    // Path-based plasma damage over the well/diode graph (ERC-A16): the
    // gate, well and junction layers, the last two conductors.
    // A technology no public rule set covers (ERC-A18): SOI, FinFET, bonded
    // wafers. The limits are the deck's; `none` refuses the row.
    erc("antenna_technology", &.{ 0, 1 }, true, &.{ p("technology", "technology", .{ .word = &.{ "soi", "finfet", "bonded" } }), opt("max_ratio", "max_ratio", .scalar), opt("gate_factor", "gate_factor", .scalar) }),
    erc("antenna_well", &.{ 0, 1, 2 }, false, &.{ p("measure", "measure", .{ .word = &.{ "imbalance", "isolated", "unintended_diode" } }), p("max_ratio", "max_ratio", .scalar) }),
    erc("conditional_tie", &.{ 0, 1, 2, 3 }, false, &.{ p("within", "within", .length), p("spacing", "spacing", .length_list), p("max_distance", "max_distance", .length_list) }),
    erc("density_cmp", &.{0}, false, &.{ p("window", "window_x", .{ .length_pair = "window_y" }), p("step", "step_x", .{ .length_pair = "step_y" }), opt("min", "min_density", .fraction), opt("max", "max_density", .fraction), opt("max_delta", "max_neighbour_delta", .fraction), p("partial_windows", "include_partial_windows", .bool), opt("cmp", "", .{ .group = cmp_model }) }),
    erc("electromigration", &.{0}, true, &.{ p("max_density", "max_density", .current_per_width), p("max_current_per_cut", "max_current_per_cut", .current), p("blech_limit", "blech_limit", .current), p("reference_temperature", "reference_temperature", .temperature), p("activation_energy", "activation_energy_ev", .energy), p("current_exponent", "current_exponent", .scalar) }),
    erc("em_current_density", &.{0}, true, em_density),
    erc("em_rms", &.{0}, true, em_ac),
    erc("em_peak", &.{0}, true, em_ac),
    erc("esd_latchup", &.{ 0, 1 }, false, &.{ p("min_guard_ring_width", "min_guard_ring_width", .length), p("max_tap_distance", "max_tap_distance", .length), p("clamps", "clamp", .models) }),
    erc("esd_cross_domain", &.{}, false, &.{ p("diodes", "diode", .models), opt("local", "local", .models), opt("resistors", "resistor", .models), opt("min_series", "min_series", .resistance), opt("max_ground_resistance", "max_ground_resistance", .resistance), opt("coupling_resistance", "coupling_resistance", .resistance) }),
    erc("esd_exposed", &.{0}, false, &.{ p("clamps", "clamp", .models), opt("resistors", "resistor", .models), opt("rated", "rated", .models), opt("min_series", "min_series", .resistance) }),
    erc("esd_ground_coupling", &.{}, false, &.{p("diodes", "diode", .models)}),
    erc("esd_parasitic", &.{ 0, 1 }, false, &.{p("min_spacing", "min_spacing", .length)}),
    erc("esd_path", &.{0}, false, esd_path),
    // The current enters at a second layer's polygons: a guard ring under an
    // injection stress (JESD78).
    erc("esd_path", &.{ 0, 1 }, false, esd_path),
    erc("esd_topological", &.{0}, false, &.{p("clamps", "clamp", .models)}),
    erc("esd_stage", &.{0}, false, &.{p("patterns", "pattern", .names)}),
    erc("rail_clamp", &.{}, false, &.{p("patterns", "pattern", .names)}),
    erc("pattern_bounds", &.{}, false, &.{p("patterns", "pattern", .names)}),
    erc("floating_gate", &.{}, false, &.{p("labels_are_ports", "labels_are_ports", .bool)}),
    erc("floating_well", &.{ 0, 1 }, false, &.{}),
    erc("fanout", &.{}, false, &.{p("max", "max_gates", .count)}),
    erc("fanout", &.{}, false, &.{p("max_area", "max_area", .area)}),
    erc("fanout", &.{}, false, &.{ p("max_load", "max_load", .scalar), opt("weight_models", "weight_model", .models), opt("weights", "weight", .scalar_list) }),
    erc("net_type", &.{}, false, &.{ opt("net", "net", .names), opt("path", "path", .names), opt("break", "break", .names), opt("exclude", "exclude", .names) }),
    erc("gate_path", &.{}, false, &.{ p("ground", "ground", .bool), p("max_devices", "max_devices", .count) }),
    erc("supply_path", &.{}, false, &.{ p("both", "both", .bool), p("labels_are_ports", "labels_are_ports", .bool) }),
    erc("net_type", &.{}, false, &.{ opt("net", "net", .names), opt("path", "path", .names), opt("break", "break", .names), opt("exclude", "exclude", .names), p("through", "through", .names), opt("min_width", "min_width", .length), opt("pin_models", "pin_model", .models), opt("pin_pairs", "pin_pair", .count_list) }),
    erc("gate_path", &.{}, false, &.{ p("ground", "ground", .bool), p("max_devices", "max_devices", .count), p("through", "through", .names), opt("min_width", "min_width", .length), opt("pin_models", "pin_model", .models), opt("pin_pairs", "pin_pair", .count_list) }),
    erc("supply_path", &.{}, false, &.{ p("both", "both", .bool), p("labels_are_ports", "labels_are_ports", .bool), p("through", "through", .names), opt("min_width", "min_width", .length), opt("pin_models", "pin_model", .models), opt("pin_pairs", "pin_pair", .count_list) }),
    erc("combinational_loop", &.{}, false, &.{}),
    erc("floating_supply", &.{}, false, &.{}),
    erc("power_switch", &.{}, false, &.{p("models", "model", .models)}),
    erc("matching", &.{0}, false, &.{p("tolerance", "tolerance", .length)}),
    erc("esd_window", &.{0}, false, &([_]Param{ p("clamps", "clamp", .models), p("current", "current", .current), p("clamp_resistance", "clamp_resistance", .resistance) } ++ esd_values)),
    erc("esd_bump_p2p", &.{0}, false, &.{ p("nets", "net", .names), p("current", "current", .current), opt("max_resistance", "max_resistance", .resistance), opt("max_density", "max_density", .current_per_width), opt("max_current_per_cut", "max_current_per_cut", .current) }),
    erc("esd_transient", &.{0}, false, &.{
        p("pulse", "pulse", .{ .word = &.{ "hbm", "cdm" } }),
        p("voltage", "voltage", .voltage),
        p("clamps", "clamp", .models),
        p("trigger", "trigger", .voltage_list),
        p("holding", "holding", .voltage_list),
        p("on_resistance", "on_resistance", .resistance_list),
        p("failure_current", "failure_current", .current_list),
        omitted("thermal_resistance", "thermal_resistance", .thermal_resistance_list),
        omitted("heat_capacity", "heat_capacity", .heat_capacity_list),
        omitted("max_temperature_rise", "max_temperature_rise", .temperature),
        p("protected", "protected", .models),
        p("failure", "failure", .voltage_list),
        omitted("bus_inductance", "bus_inductance", .inductance_per_length),
        omitted("package_inductance", "package_inductance", .inductance),
        omitted("body_capacitance", "body_capacitance", .capacitance),
        omitted("discharge_resistance", "discharge_resistance", .resistance),
    }),
    erc("esd_pin_pair", &.{0}, false, &.{ p("clamps", "clamp", .models), p("current", "current", .current), p("clamp_resistance", "clamp_resistance", .resistance), p("max_resistance", "max_resistance", .resistance) }),
    erc("esd_clamp_resistance", &.{0}, false, &.{ p("clamps", "clamp", .models), p("max_resistance", "max_resistance", .resistance) }),
    erc("forward_diode", &.{0}, false, &.{p("models", "model", .models)}),
    erc("guard_ring", &.{ 0, 1 }, false, &.{ opt("max_space", "max_space", .length), opt("min_width", "min_width", .length), opt("pad", "pad", .layer), opt("near", "near", .layer), opt("within", "within", .length), opt("clear", "clear", .layer) }),
    erc("guard_ring_bias", &.{0}, false, &.{p("power", "power", .bool)}),
    erc("hv_domain", &.{}, false, &.{ p("max_delta", "max_domain_delta", .voltage), opt("isolation", "isolation", .layer) }),
    erc("ir_drop", &.{}, false, &.{}),
    erc("dynamic_ir_drop", &.{}, false, &.{}),
    erc("em_thermal", &.{0}, true, &.{ p("max_density", "max_density", .current_per_width), p("max_current_per_cut", "max_current_per_cut", .current), p("blech_limit", "blech_limit", .current), p("reference_temperature", "reference_temperature", .temperature), p("activation_energy", "activation_energy_ev", .energy), p("current_exponent", "current_exponent", .scalar), p("thermal_conductivity", "thermal_conductivity", .thermal_conductivity), p("spreading", "heat_spreading", .scalar), p("sigma", "sigma", .scalar), p("limit_failure", "limit_failure", .fraction), p("max_failure", "max_failure", .fraction), omitted("lifetime", "lifetime_hours", .time), omitted("max_fit", "max_fit", .scalar) }),
    erc("latchup_victim", &.{ 0, 1, 2 }, false, &.{ p("within", "within", .length), p("max_distance", "max_distance", .length), opt("pad", "pad", .layer), opt("bias", "bias", .layer), opt("forward", "forward", .{ .word = &.{ "above", "below" } }), shoot[0], shoot[1] }),
    erc("missing_tie", &.{ 0, 1 }, false, &.{p("max_distance", "max_distance", .length)}),
    erc("multiple_drivers", &.{}, false, &.{p("max", "max_drivers", .count)}),
    erc("p2p_resistance", &.{}, false, &.{p("max", "max_resistance", .resistance)}),
    erc("reliability", &.{}, false, &.{ p("required_lifetime", "required_lifetime_hours", .time), p("reference_lifetime", "reference_lifetime_hours", .time), p("reference_stress", "reference_stress", .voltage), p("stress_exponent", "stress_exponent", .scalar), p("reference_temperature", "reference_temperature", .temperature), p("activation_energy", "activation_energy_ev", .energy), p("max_abs_voltage", "max_abs_voltage", .voltage), p("duty_cycle", "duty_cycle", .fraction) }),
    erc("soft_connection", &.{0}, true, &.{}),
    erc("supply_short", &.{ 0, 1 }, false, &.{}),
    erc("supply_short", &.{ 0, 1, 2 }, false, &.{}),
    erc("tie_area", &.{ 0, 1, 2 }, false, &.{p("min_ratio", "min_ratio", .fraction)}),
    erc("tie_high_low", &.{}, false, &.{}),
    erc("unconnected_pin", &.{0}, true, &.{omitted("exempt", "exempt", .layer)}),
    erc("gate_oxide", &.{}, false, &.{ p("models", "model", .models), p("max", "max_voltage", .voltage) }),
    erc("drain_source", &.{}, false, &.{ p("models", "model", .models), p("max", "max_voltage", .voltage) }),
    erc("hot_carrier", &.{}, false, &.{ p("models", "model", .models), p("max_length", "max_length", .length) }),
    erc("hot_carrier_stress", &.{}, false, &.{ p("models", "model", .models), p("channel", "channel", .{ .word = channels }), p("max_vds", "max_vds", .voltage), p("min_vgs", "min_vgs", .voltage) }),
    erc("safe_operating_area", &.{}, false, &.{ p("models", "model", .models), p("channel", "channel", .{ .word = channels }), p("vgs", "vgs", .voltage_list), p("vds", "vds", .voltage_list) }),
    erc("sim_dc_path", &.{}, false, &.{ p("max_current", "max_current", .current), p("shunt", "shunt", .resistance) }),
    erc("sim_floating_gate", &.{}, false, &.{ p("start", "start", .voltage), p("time", "time", .duration), p("max_drift", "max_drift", .voltage), p("shunt", "shunt", .resistance) }),
    erc("sim_operating", &.{}, false, &.{ p("models", "model", .models), opt("max_vgs", "max_vgs", .voltage), opt("max_vds", "max_vds", .voltage), p("shunt", "shunt", .resistance) }),
    // A transistor whose LDE distance, as `lvs lde` measures it, is under a
    // minimum: `lde_limit(; models: ["nfet"], measure: sa, min: 300nm)`.
    erc("lde_limit", &.{}, false, &.{ p("models", "model", .models), p("measure", "measure", .{ .word = &.{ "sa", "sb", "sd", "well" } }), p("min", "min", .length) }),
    erc("well_sharing", &.{}, false, &.{ p("models", "model", .models), p("resistors", "resistors", .bool) }),
    erc("well_bias", &.{}, false, &.{ opt("pmos", "pmos", .models), opt("nmos", "nmos", .models) }),
    erc("missing_level_shifter", &.{}, false, &.{opt("shifters", "shifter", .models)}),
    erc("domain_crossing", &.{}, false, &.{}),
    // A high-voltage figure of a conductor lies inside its tag (sky130 hv.X.1,
    // hv.X.4, hvnwell.11); a net holds no tagged and untagged figure at once
    // (hvnwell.10).
    erc("hv_tag", &.{ 0, 1 }, false, &.{p("voltage", "voltage", .voltage)}),
    erc("mixed_tag", &.{ 0, 1 }, false, &.{}),
    // In the intent's power states: a gate left floating (ERC-F8), and a
    // powered transistor with a floating gate, not an isolation cell (ERC-F7).
    erc("undriven_gate", &.{}, false, &.{}),
    erc("missing_isolation", &.{}, false, &.{opt("isolation", "isolation", .models)}),
    // The power intent's cells and strategies on the right supplies
    // (ERC-F14): the intent states every parameter.
    erc("retention_supply", &.{}, false, &.{}),
    erc("isolation_supply", &.{}, false, &.{}),
    erc("always_on_supply", &.{}, false, &.{}),
    erc("domain_supply", &.{}, false, &.{}),
    // The field across the dielectric between two nets' shapes (JEP159A,
    // IC Validator): lateral on one layer, through the stack between two.
    erc("dielectric_field", &.{0}, false, &.{p("max_field", "max_field", .field)}),
    erc("dielectric_field", &.{ 0, 1 }, false, &.{p("max_field", "max_field", .field)}),
    // Spacing that grows with the worst-case voltage between two nets
    // (LEF58_VOLTAGESPACING, sky130 hvnwell.8): one layer, or two.
    over(erc("voltage_space", &.{0}, false, voltage_space), .{ .engine = "voltage_spacing" }),
    over(erc("voltage_space", &.{ 0, 1 }, false, voltage_space), .{ .engine = "voltage_spacing" }),
    // The voltage a first-order lateral injection raises at a victim's
    // well, against the voltage that turns its junction on (ERC-D5).
    erc("latchup_margin", &.{ 0, 1, 2 }, false, &.{ p("within", "within", .length), p("injection", "injection", .current_per_width), p("decay", "decay", .length), p("sheet", "sheet", .resistance), p("trigger", "trigger", .voltage), omitted("pad", "pad", .layer), omitted("bias", "bias", .layer), omitted("forward", "forward", .{ .word = &.{ "above", "below" } }), shoot[0], shoot[1] }),
    // Pockets at different voltages apart, or a double guard ring between
    // them (ERC-D6, GF180MCU §14.3.4).
    erc("pocket_spacing", &.{0}, false, &.{ p("space", "space", .length), omitted("inner", "inner", .layer), omitted("outer", "outer", .layer), omitted("min_delta", "min_delta", .voltage) }),
    // The analog matching constraints over the same group marker (catalog
    // ERC-H2): current direction, dummies, surroundings, well proximity,
    // placement, and the `matching` statements' predicted mismatch.
    erc("matching_current", &.{0}, false, &.{p("balanced", "balanced", .bool)}),
    erc("matching_dummies", &.{0}, false, &.{ p("within", "within", .length), omitted("ties", "tie", .names) }),
    erc("matching_surroundings", &.{ 0, 1 }, true, &.{ p("window", "window", .length), p("mirror", "mirror", .bool) }),
    erc("matching_well", &.{ 0, 1, 2 }, false, &.{ p("tolerance", "tolerance", .length), p("max", "max", .length) }),
    erc("matching_symmetry", &.{0}, false, &.{ p("axis", "axis", .{ .word = &.{ "vertical", "horizontal", "point" } }), p("tolerance", "tolerance", .length) }),
    erc("matching_alignment", &.{0}, false, &.{p("tolerance", "tolerance", .length)}),
    erc("matching_cluster", &.{0}, false, &.{p("radius", "radius", .length)}),
    erc("matching_mismatch", &.{0}, false, &.{ omitted("max_sigma_vt", "max_sigma_vt", .voltage), omitted("max_sigma_beta", "max_sigma_beta", .fraction) }),
    // The die's electro-thermal co-solve (ERC-E15): a slab per listed layer
    // over the substrate, the supply grid re-solved at each wire's temperature.
    erc("thermal_map", &.{0}, true, &.{ p("cell", "cell", .length), p("conductivity", "conductivity", .scalar_list), p("tcr", "tcr", .scalar_list), p("substrate_thickness", "substrate_thickness", .length), p("substrate_conductivity", "substrate_conductivity", .thermal_conductivity), p("sink_temperature", "sink_temperature", .temperature), p("ambient_temperature", "ambient_temperature", .temperature), p("film", "film_coefficient", .scalar), p("device_resistance", "device_thermal_resistance", .scalar), p("max_temperature", "max_temperature", .temperature), p("tolerance", "tolerance", .scalar), p("max_iterations", "max_iterations", .count) }),
    // Dynamic IR drop on the RLC walk (ERC-E11, E22, E23): each feed's
    // series inductance, by default and by intent feed name; one lumped
    // package per supply net; and the wire inductance of the layers given.
    erc("dynamic_ir_drop", &.{}, true, &.{
        omitted("feed_inductance", "feed_inductance", .inductance),
        omitted("feeds", "feed", .names),
        omitted("feed_inductances", "feed_inductance_each", .inductance_list),
        omitted("package_resistance", "package_resistance", .resistance),
        omitted("package_inductance", "package_inductance", .inductance),
        omitted("package_capacitance", "package_capacitance", .capacitance),
        omitted("wire_inductance", "wire_inductance", .inductance_per_length_list),
    }),
    // Substrate noise (E30, P31): each aggressor net's current injected
    // into the PEX substrate network, the quiet nets held at 0 V, each
    // victim's noise at each frequency (absent: DC) held to `max`.
    erc("substrate_noise", &.{}, false, &.{ p("aggressors", "aggressor", .names), p("currents", "current", .current_list), p("victims", "victim", .names), omitted("quiet", "quiet", .names), omitted("frequencies", "frequency", .frequency_list), p("max", "max", .voltage) }),
};

/// A pad's off-chip over- and undershoot (ERC-D5), each omittable.
const shoot = [2]Param{ .{ .name = "overshoot", .engine = "overshoot", .dim = .voltage, .none = true, .omit = true }, .{ .name = "undershoot", .engine = "undershoot", .dim = .voltage, .none = true, .omit = true } };
/// The conductor at whose etch stage every collector of an antenna row is
/// measured, summed into one ratio; left out, each at its own stage.
const stage: Param = .{ .name = "stage", .engine = "stage_layer", .dim = .layer, .none = true, .omit = true };
