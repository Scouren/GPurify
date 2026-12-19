//! The process-stage and electrical kinds' row builders: `antenna`,
//! `antenna_electrical`, `antenna_well`, `antenna_technology`, `density_cmp`, `electromigration`, `em_rms`,
//! `em_peak`, `em_current_density`, `em_thermal`, `p2p_resistance`, and the
//! head-only kinds. In: one deck row (`Ctx`). Out: its columns pushed onto
//! its kind's table, parameters read in Rust's order (which decides the
//! first error). Ported from crates/check/src/erc/ruleset.rs
//! (`RuleSet::from_deck`, those arms).
//!
//! Contents:
//! - `pub fn antenna(c: Ctx) Error!void`, `antennaElectrical`, `antennaWell`, `antennaTechnology`, `densityCmp`, `electromigration`,
//!   `emAc(c: Ctx, t: *EmAcTable) Error!void`, `emCurrentDensity`, `emThermal`, `p2pResistance`,
//!   `dynamicIrDrop(c: Ctx) Error!void`, `noLayers(c: Ctx, h: *RuleHead) Error!void`

const std = @import("std");
const geom = @import("geom");
const LayerId = geom.LayerId;
const Error = @import("../drc/params.zig").Error;
const RuleHead = @import("head.zig").RuleHead;
const compile = @import("compile.zig");
const Ctx = compile.Ctx;
const pushCsr = compile.pushCsr;
const Row = @import("build_row.zig").Row;
const Oxide = @import("ingest").lefdef.Oxide;
const antenna_ = @import("antenna/root.zig").tables;
const AntennaMeasure = antenna_.AntennaMeasure;
const electrical = @import("electrical/root.zig").tables;
const EmAcTable = electrical.EmAcTable;
const CurrentDensity = electrical.CurrentDensity;

pub fn antenna(c: Ctx) Error!void {
    const row = c.row;
    const layers = try row.layersFrom(2);
    const max_ratio = try row.number("max_ratio");
    const measure = try row.antennaMeasure();
    const diode = try row.optLayer("diode_layer");
    const diode_area = try row.optArea("diode_area");
    const diode_min = try row.optArea("diode_min");
    const oxide = try oxideOf(row);
    const stage = try row.optLayer("stage_layer");
    const t = &c.rs.tables.antenna;
    try row.head(c.gpa, &t.head);
    try t.gate.append(c.gpa, layers[0]);
    try t.diode.append(c.gpa, diode);
    try t.diode_area.append(c.gpa, diode_area);
    try t.diode_min.append(c.gpa, diode_min);
    try t.oxide.append(c.gpa, oxide);
    try t.stage.append(c.gpa, stage);
    for (layers[1..]) |l| try t.collector_measure.append(c.gpa, cutByArea(c, l, measure));
    try t.max_ratio.append(c.gpa, max_ratio);
    try pushCsr(c.gpa, &t.collector_start, &t.collector, layers[1..]);
}

pub fn antennaElectrical(c: Ctx) Error!void {
    const row = c.row;
    const layers = try row.layersFrom(2);
    const max_ratio = try row.number("max_ratio");
    const measure = try row.antennaMeasure();
    const diode = try row.optLayer("diode_layer");
    const credit = try row.optNumber("diode_credit") orelse 0.0;
    const bonus = try row.optNumber("diode_bonus") orelse 0.0;
    const minus = try row.optNumber("area_minus_diode") orelse 0.0;
    const plus = try row.optNumber("gate_plus_diode") orelse 0.0;
    const reduce = try row.areaTable("diode_reduce_area", "diode_reduce");
    const diode_max = try row.areaTable("diode_max_ratio_area", "diode_max_ratio");
    const cut_factor = try row.number("cut_factor");
    const exempt = try row.optLayer("exempt_layer");
    const oxide = try oxideOf(row);
    const t = &c.rs.tables.antenna_electrical;
    const gpa = c.gpa;
    try row.head(gpa, &t.head);
    try t.gate.append(gpa, layers[0]);
    for (layers[1..]) |l| try t.collector_measure.append(gpa, cutByArea(c, l, measure));
    try pushCsr(gpa, &t.collector_start, &t.collector, layers[1..]);
    try t.cut_factor.append(gpa, cut_factor);
    try t.diode.append(gpa, diode);
    try t.diode_credit.append(gpa, credit);
    try t.diode_bonus.append(gpa, bonus);
    try t.area_minus_diode.append(gpa, minus);
    try t.gate_plus_diode.append(gpa, plus);
    try pushCsr(gpa, &t.diode_reduce_start, &t.diode_reduce, reduce);
    try pushCsr(gpa, &t.diode_max_ratio_start, &t.diode_max_ratio, diode_max);
    try t.exempt.append(gpa, exempt);
    try t.max_ratio.append(gpa, max_ratio);
    try t.oxide.append(gpa, oxide);
}

pub fn antennaWell(c: Ctx) Error!void {
    const row = c.row;
    const layers = try row.layers(3);
    const measure = try row.count("measure");
    if (measure >= @typeInfo(antenna_.WellMeasure).@"enum".field_names.len) return row.wrong("measure");
    const max_ratio = try row.number("max_ratio");
    const t = &c.rs.tables.antenna_well;
    try row.head(c.gpa, &t.head);
    try t.gate.append(c.gpa, layers[0]);
    try t.well.append(c.gpa, layers[1]);
    try t.junction.append(c.gpa, layers[2]);
    try t.measure.append(c.gpa, @fromBackingInt(@intCast(measure)));
    try t.max_ratio.append(c.gpa, max_ratio);
}

pub fn antennaTechnology(c: Ctx) Error!void {
    const row = c.row;
    const layers = try row.layersFrom(2);
    const technology = try row.count("technology");
    if (technology >= @typeInfo(antenna_.Technology).@"enum".field_names.len) return row.wrong("technology");
    const max_ratio = try row.optNumber("max_ratio");
    const gate_factor = try row.optNumber("gate_factor");
    const t = &c.rs.tables.antenna_technology;
    try row.head(c.gpa, &t.head);
    try t.gate.append(c.gpa, layers[0]);
    try t.technology.append(c.gpa, @fromBackingInt(@intCast(technology)));
    try t.max_ratio.append(c.gpa, max_ratio);
    try t.gate_factor.append(c.gpa, gate_factor);
    for (layers[1..]) |l| try t.collector_measure.append(c.gpa, cutByArea(c, l, .area));
    try pushCsr(c.gpa, &t.collector_start, &t.collector, layers[1..]);
}

pub fn densityCmp(c: Ctx) Error!void {
    const row = c.row;
    const layers = try row.layers(1);
    const window = [2]geom.Dbu{ try row.length("window_x"), try row.length("window_y") };
    const step = [2]geom.Dbu{ try row.length("step_x"), try row.length("step_y") };
    const min_density = try row.optNumber("min_density");
    const max_density = try row.optNumber("max_density");
    const max_delta = try row.optNumber("max_neighbour_delta");
    const partial = try row.flagOr("include_partial_windows", true);
    // The three coefficients are one model: all or none.
    const cmp: ?antenna_.CmpModel = if (row.r.stated("cmp_target_density")) .{
        .target_density = try row.number("cmp_target_density"),
        .thickness_sensitivity = try row.length("cmp_thickness_sensitivity"),
        .max_abs_thickness_delta = try row.length("cmp_max_abs_thickness_delta"),
    } else null;
    // A planarisation feeds the CMP model: none without one. Its kernel is
    // Ouma's elliptic one unless the deck says otherwise.
    const planarise: ?antenna_.Planarise = if (row.r.stated("cmp_planarisation_length")) blk: {
        if (cmp == null) return row.wrong("cmp_planarisation_length");
        const kernel = if (row.r.stated("cmp_kernel")) try row.count("cmp_kernel") else 0;
        if (kernel >= @typeInfo(antenna_.Kernel).@"enum".field_names.len) return row.wrong("cmp_kernel");
        break :blk .{
            .length = try row.length("cmp_planarisation_length"),
            .kernel = @fromBackingInt(@intCast(kernel)),
            .max_step = try row.optLength("cmp_max_step"),
            .max_gradient = try row.optNumber("cmp_max_gradient"),
        };
    } else null;
    const t = &c.rs.tables.density_cmp;
    const gpa = c.gpa;
    try row.head(gpa, &t.head);
    try t.layer.append(gpa, layers[0]);
    try t.window.append(gpa, window);
    try t.step.append(gpa, step);
    try t.min_density.append(gpa, min_density);
    try t.max_density.append(gpa, max_density);
    try t.max_neighbour_delta.append(gpa, max_delta);
    try t.cmp.append(gpa, cmp);
    try t.planarise.append(gpa, planarise);
    try t.include_partial_windows.append(gpa, partial);
}

pub fn electromigration(c: Ctx) Error!void {
    const row = c.row;
    const layers = try row.layersFrom(1);
    const max_density: CurrentDensity = .{ .raw = try row.number("max_density") };
    const per_cut = try row.number("max_current_per_cut");
    const blech = try row.number("blech_limit");
    const reference = try row.number("reference_temperature");
    const activation = try row.number("activation_energy_ev");
    const exponent = try row.number("current_exponent");
    const t = &c.rs.tables.electromigration;
    const gpa = c.gpa;
    try row.head(gpa, &t.head);
    try t.max_density.appendNTimes(gpa, max_density, layers.len);
    try t.max_current_per_cut.appendNTimes(gpa, .{ .raw = per_cut }, layers.len);
    try t.blech_limit.appendNTimes(gpa, .{ .raw = blech }, layers.len);
    try t.reference_temperature.append(gpa, .{ .raw = reference });
    try t.activation_energy_ev.append(gpa, activation);
    try t.current_exponent.append(gpa, exponent);
    try pushCsr(gpa, &t.layer_start, &t.layer, layers);
}

pub fn emAc(c: Ctx, t: *EmAcTable) Error!void {
    const row = c.row;
    const layers = try row.layersFrom(1);
    const frequency = try row.numbers("frequency");
    const width = try row.lengths("width");
    const density = try row.numbers("density");
    const per_cut = try row.number("max_current_per_cut");
    const gpa = c.gpa;
    try row.head(gpa, &t.head);
    try pushCsr(gpa, &t.layer_start, &t.layer, layers);
    try pushCsr(gpa, &t.frequency_start, &t.frequency, frequency);
    try pushCsr(gpa, &t.width_start, &t.width, width);
    if (t.density_start.items.len == 0) try t.density_start.append(gpa, 0);
    for (density) |v| try t.density.append(gpa, .{ .raw = v });
    try t.density_start.append(gpa, @intCast(t.density.items.len));
    try t.max_current_per_cut.append(gpa, .{ .raw = per_cut });
}

pub fn emCurrentDensity(c: Ctx) Error!void {
    const row = c.row;
    const layers = try row.layersFrom(1);
    const max_density = try row.number("max_density");
    const per_cut = try row.number("max_current_per_cut");
    // The band's width and current are one statement: both or none.
    const narrow: ?electrical.Narrow = if (try row.optLength("narrow_width")) |w| .{ .width = w, .current = .{ .raw = try row.number("narrow_current") } } else null;
    const t = &c.rs.tables.em_current_density;
    const gpa = c.gpa;
    try row.head(gpa, &t.head);
    try t.max_density.appendNTimes(gpa, .{ .raw = max_density }, layers.len);
    try t.max_current_per_cut.appendNTimes(gpa, .{ .raw = per_cut }, layers.len);
    try t.narrow.appendNTimes(gpa, narrow, layers.len);
    try pushCsr(gpa, &t.layer_start, &t.layer, layers);
}

pub fn emThermal(c: Ctx) Error!void {
    const row = c.row;
    const layers = try row.layersFrom(1);
    const max_density = try row.number("max_density");
    const per_cut = try row.number("max_current_per_cut");
    const blech = try row.number("blech_limit");
    const reference = try row.number("reference_temperature");
    const activation = try row.number("activation_energy_ev");
    const exponent = try row.number("current_exponent");
    const conductivity = try row.number("thermal_conductivity");
    const spreading = try row.number("heat_spreading");
    const sigma = try row.number("sigma");
    const limit_failure = try row.number("limit_failure");
    const max_failure = try row.number("max_failure");
    const lifetime = try row.optNumber("lifetime_hours");
    const max_fit = try row.optNumber("max_fit");
    const t = &c.rs.tables.em_thermal;
    const gpa = c.gpa;
    try row.head(gpa, &t.head);
    try t.max_density.appendNTimes(gpa, .{ .raw = max_density }, layers.len);
    try t.max_current_per_cut.appendNTimes(gpa, .{ .raw = per_cut }, layers.len);
    try t.blech_limit.appendNTimes(gpa, .{ .raw = blech }, layers.len);
    try t.reference_temperature.append(gpa, .{ .raw = reference });
    try t.activation_energy_ev.append(gpa, activation);
    try t.current_exponent.append(gpa, exponent);
    try t.thermal_conductivity.append(gpa, conductivity);
    try t.heat_spreading.append(gpa, spreading);
    try t.sigma.append(gpa, sigma);
    try t.limit_failure.append(gpa, limit_failure);
    try t.max_failure.append(gpa, max_failure);
    try t.lifetime_h.append(gpa, lifetime);
    try t.max_fit.append(gpa, max_fit);
    try pushCsr(gpa, &t.layer_start, &t.layer, layers);
}

pub fn p2pResistance(c: Ctx) Error!void {
    _ = try c.row.layers(0);
    const max_resistance = try c.row.number("max_resistance");
    const t = &c.rs.tables.p2p_resistance;
    try c.row.head(c.gpa, &t.head);
    try t.max_resistance.append(c.gpa, .{ .raw = max_resistance });
}

/// `dynamic_ir_drop`: the RLC walk's values when the row states any
/// (rlc_grid's `Package`), each at least 0 and finite; `feeds` and
/// `feed_inductances` the same length, as are the layers and
/// `wire_inductance`; `package_capacitance` only beside a series package
/// value.
pub fn dynamicIrDrop(c: Ctx) Error!void {
    const row = c.row;
    const layers = try row.layersFrom(0);
    const feed_nh = try row.optNumber("feed_inductance");
    const feeds = try row.models("feed");
    const each = try row.numbers("feed_inductance_each");
    const ohms = try row.optNumber("package_resistance");
    const nh = try row.optNumber("package_inductance");
    const af = try row.optNumber("package_capacitance");
    const wire = try row.numbers("wire_inductance");
    if (feeds.len != each.len) return row.badTable("`feeds` and `feed_inductances` must list as many values");
    if (layers.len != wire.len) return row.badTable("`wire_inductance` needs one value per layer given");
    for ([_]?f64{ feed_nh, ohms, nh, af }) |v| if (v) |x| if (!(x >= 0.0 and std.math.isFinite(x))) return row.badTable("an inductance, resistance or capacitance is negative or not finite");
    for ([2][]const f64{ each, wire }) |list| for (list) |x| if (!(x >= 0.0)) return row.badTable("an inductance is negative");
    if (af != null and (ohms orelse 0.0) == 0.0 and (nh orelse 0.0) == 0.0) return row.badTable("`package_capacitance` needs `package_resistance` or `package_inductance`: with neither the ideal supply shorts it");
    const t = &c.rs.tables.dynamic_ir_drop;
    try row.head(c.gpa, &t.head);
    const stated = layers.len > 0 or feeds.len > 0 or feed_nh != null or ohms != null or nh != null or af != null;
    try t.rlc.append(c.gpa, stated);
    try t.feed_nh.append(c.gpa, feed_nh orelse 0.0);
    try pushCsr(c.gpa, &t.named_start, &t.named_feed, feeds);
    try t.named_nh.appendSlice(c.gpa, each);
    try t.package_ohms.append(c.gpa, ohms orelse 0.0);
    try t.package_nh.append(c.gpa, nh orelse 0.0);
    // aF to pF.
    try t.package_pf.append(c.gpa, (af orelse 0.0) * 1e-6);
    try pushCsr(c.gpa, &t.wire_start, &t.wire_layer, layers);
    try t.wire_ph_per_um.appendSlice(c.gpa, wire);
}

/// A kind with no layer and no parameter: the head alone.
pub fn noLayers(c: Ctx, h: *RuleHead) Error!void {
    _ = try c.row.layers(0);
    try c.row.head(c.gpa, h);
}

// ---- private ----

/// A cut collects by its area whatever the row's measure: LEF's cut
/// layers "do not use side area modelling".
fn cutByArea(c: Ctx, layer: LayerId, measure: AntennaMeasure) AntennaMeasure {
    return if (std.mem.indexOfScalar(LayerId, c.deck.connectivity.via_cut, layer) != null) .area else measure;
}

/// The row's `oxide`, the index of its word; OXIDE1 when left out.
fn oxideOf(row: Row) Error!Oxide {
    const v = row.r.optional("oxide") orelse return .oxide1;
    return switch (v) {
        .count => |at| if (at < 4) @fromBackingInt(@intCast(at)) else row.wrong("oxide"),
        .length, .ratio, .flag, .area, .layer, .model => row.wrong("oxide"),
    };
}
