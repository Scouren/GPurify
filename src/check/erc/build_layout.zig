//! The layout-reading kinds' row builders: the latchup, supply and
//! topology kinds (`conditional_tie`, `forward_diode`, `guard_ring`,
//! `guard_ring_bias`, `latchup_victim`, `latchup_margin`, `pocket_spacing`,
//! `tie_area`,
//! `missing_tie`, `multiple_drivers`, `soft_connection`, `supply_short`,
//! `unconnected_pin`, `mixed_tag`, `floating_gate`, `floating_well`,
//! `fanout`, `supply_path`, `gate_path`, `net_type`). In: one deck row
//! (`Ctx`). Out: its columns pushed onto its kind's table, parameters read
//! in Rust's order. Ported from crates/check/src/erc/ruleset.rs
//! (`RuleSet::from_deck`, those arms).
//!
//! Contents:
//! - `pub fn conditionalTie(c: Ctx) Error!void`, `forwardDiode`, `guardRing`, `guardRingBias`, `latchupVictim`,
//!   `latchupMargin`, `pocketSpacing`, `tieArea`,
//!   `missingTie`, `multipleDrivers`, `softConnection`, `supplyShort`, `unconnectedPin`, `mixedTag`,
//!   `floatingGate`, `floatingWell`, `fanout`, `supplyPath`, `gatePath`, `netType`

const std = @import("std");
const geom = @import("geom");
const Error = @import("../drc/params.zig").Error;
const compile = @import("compile.zig");
const Ctx = compile.Ctx;
const pushCsr = compile.pushCsr;
const latchup = @import("latchup/root.zig").tables;
const topology = @import("topology/root.zig").tables;
const FanoutMeasure = topology.FanoutMeasure;
const conduct = @import("topology/conduct.zig");
const DeviceKind = @import("ingest").deck.DeviceKind;
const assert = std.debug.assert;

/// What selects an injector row's aggressors: the pad, the bias with its
/// `forward` (one condition: both or neither), and the pad's shoot (with
/// either of `overshoot` and `undershoot`, the other 0; only with a pad
/// and a bias).
const Injector = struct { pad: ?geom.LayerId, bias: ?latchup.Bias, shoot: ?latchup.Shoot };

pub fn conditionalTie(c: Ctx) Error!void {
    const row = c.row;
    const layers = try row.layers(4);
    const within = try row.length("within");
    const spacing = try row.lengths("spacing");
    const max_distance = try row.lengths("max_distance");
    const t = &c.rs.tables.conditional_tie;
    const gpa = c.gpa;
    try row.head(gpa, &t.head);
    try t.region.append(gpa, layers[0]);
    try t.tap.append(gpa, layers[1]);
    try t.well.append(gpa, layers[2]);
    try t.other.append(gpa, layers[3]);
    try t.within.append(gpa, within);
    try pushCsr(gpa, &t.spacing_start, &t.spacing, spacing);
    try pushCsr(gpa, &t.max_distance_start, &t.max_distance, max_distance);
}

pub fn forwardDiode(c: Ctx) Error!void {
    const layers = try c.row.layers(1);
    const models = try c.row.models("model");
    const t = &c.rs.tables.forward_diode;
    try c.row.head(c.gpa, &t.head);
    try t.marker.append(c.gpa, layers[0]);
    try pushCsr(c.gpa, &t.model_start, &t.model, models);
}

pub fn guardRing(c: Ctx) Error!void {
    const row = c.row;
    const layers = try row.layers(2);
    const max_space = try row.optLength("max_space");
    const min_width = try row.optLength("min_width");
    const pad = try row.optLayer("pad");
    // `near` and `within` are one condition: both or neither.
    const near_layer = try row.optLayer("near");
    const within = try row.optLength("within");
    if (near_layer != null and within == null) return row.missing("within");
    if (near_layer == null and within != null) return row.missing("near");
    const near: ?latchup.Near = if (near_layer) |l| .{ .layer = l, .within = within.? } else null;
    const t = &c.rs.tables.guard_ring;
    const gpa = c.gpa;
    try row.head(gpa, &t.head);
    try t.target.append(gpa, layers[0]);
    try t.ring.append(gpa, layers[1]);
    try t.max_space.append(gpa, max_space);
    try t.min_width.append(gpa, min_width);
    try t.pad.append(gpa, pad);
    try t.near.append(gpa, near);
    try t.clear.append(gpa, try row.optLayer("clear"));
}

pub fn guardRingBias(c: Ctx) Error!void {
    const layers = try c.row.layers(1);
    const power = try c.row.flagOr("power", true);
    const t = &c.rs.tables.guard_ring_bias;
    try c.row.head(c.gpa, &t.head);
    try t.ring.append(c.gpa, layers[0]);
    try t.power.append(c.gpa, power);
}

pub fn latchupVictim(c: Ctx) Error!void {
    const row = c.row;
    const layers = try row.layers(3);
    const within = try row.length("within");
    const max_distance = try row.length("max_distance");
    const in = try injector(c);
    const t = &c.rs.tables.latchup_victim;
    const gpa = c.gpa;
    try row.head(gpa, &t.head);
    try t.aggressor.append(gpa, layers[0]);
    try t.region.append(gpa, layers[1]);
    try t.tap.append(gpa, layers[2]);
    try t.within.append(gpa, within);
    try t.max_distance.append(gpa, max_distance);
    try t.pad.append(gpa, in.pad);
    try t.bias.append(gpa, in.bias);
    try t.shoot.append(gpa, in.shoot);
}

pub fn latchupMargin(c: Ctx) Error!void {
    const row = c.row;
    const layers = try row.layers(3);
    const within = try row.length("within");
    const injection = try row.number("injection");
    const decay = try row.length("decay");
    const sheet = try row.number("sheet");
    const trigger = try row.number("trigger");
    const in = try injector(c);
    const t = &c.rs.tables.latchup_margin;
    const gpa = c.gpa;
    try row.head(gpa, &t.head);
    try t.aggressor.append(gpa, layers[0]);
    try t.region.append(gpa, layers[1]);
    try t.tap.append(gpa, layers[2]);
    try t.within.append(gpa, within);
    try t.pad.append(gpa, in.pad);
    try t.bias.append(gpa, in.bias);
    try t.shoot.append(gpa, in.shoot);
    try t.injection.append(gpa, .{ .raw = injection });
    try t.decay.append(gpa, decay);
    try t.sheet.append(gpa, .{ .raw = sheet });
    try t.trigger.append(gpa, .{ .raw = trigger });
}

pub fn pocketSpacing(c: Ctx) Error!void {
    const row = c.row;
    const layers = try row.layers(1);
    const space = try row.length("space");
    // `inner` and `outer` are one double ring: both or neither.
    const inner = try row.optLayer("inner");
    const outer = try row.optLayer("outer");
    if (inner != null and outer == null) return row.missing("outer");
    if (inner == null and outer != null) return row.missing("inner");
    const min_delta = try row.optNumber("min_delta");
    const t = &c.rs.tables.pocket_spacing;
    const gpa = c.gpa;
    try row.head(gpa, &t.head);
    try t.pocket.append(gpa, layers[0]);
    try t.space.append(gpa, space);
    try t.rings.append(gpa, if (inner) |i| .{ .inner = i, .outer = outer.? } else null);
    try t.min_delta.append(gpa, .{ .raw = min_delta orelse 0.0 });
}

pub fn tieArea(c: Ctx) Error!void {
    const layers = try c.row.layers(3);
    const min_ratio = try c.row.number("min_ratio");
    const t = &c.rs.tables.tie_area;
    try c.row.head(c.gpa, &t.head);
    try t.region.append(c.gpa, layers[0]);
    try t.contact.append(c.gpa, layers[1]);
    try t.channel.append(c.gpa, layers[2]);
    try t.min_ratio.append(c.gpa, min_ratio);
}

pub fn missingTie(c: Ctx) Error!void {
    const layers = try c.row.layers(2);
    const max_distance = try c.row.length("max_distance");
    const t = &c.rs.tables.missing_tie;
    try c.row.head(c.gpa, &t.head);
    try t.region.append(c.gpa, layers[0]);
    try t.tap.append(c.gpa, layers[1]);
    try t.max_distance.append(c.gpa, max_distance);
}

pub fn multipleDrivers(c: Ctx) Error!void {
    _ = try c.row.layers(0);
    const max_drivers = try c.row.count("max_drivers");
    const t = &c.rs.tables.multiple_drivers;
    try c.row.head(c.gpa, &t.head);
    try t.max_drivers.append(c.gpa, max_drivers);
}

pub fn softConnection(c: Ctx) Error!void {
    const layers = try c.row.layersFrom(1);
    const t = &c.rs.tables.soft_connection;
    try c.row.head(c.gpa, &t.head);
    try pushCsr(c.gpa, &t.soft_start, &t.soft, layers);
}

pub fn supplyShort(c: Ctx) Error!void {
    const layers = try c.row.layersFrom(2);
    const t = &c.rs.tables.supply_short;
    try c.row.head(c.gpa, &t.head);
    try t.tap_a.append(c.gpa, layers[0]);
    try t.tap_b.append(c.gpa, layers[1]);
    try t.within.append(c.gpa, if (layers.len > 2) layers[2] else null);
}

pub fn unconnectedPin(c: Ctx) Error!void {
    const layers = try c.row.layersFrom(1);
    const exempt = try c.row.optLayer("exempt");
    const t = &c.rs.tables.unconnected_pin;
    try c.row.head(c.gpa, &t.head);
    try t.exempt.append(c.gpa, exempt);
    try pushCsr(c.gpa, &t.layer_start, &t.layer, layers);
}

pub fn mixedTag(c: Ctx) Error!void {
    const layers = try c.row.layers(2);
    const t = &c.rs.tables.mixed_tag;
    try c.row.head(c.gpa, &t.head);
    try t.layer.append(c.gpa, layers[0]);
    try t.tag.append(c.gpa, layers[1]);
}

pub fn floatingGate(c: Ctx) Error!void {
    _ = try c.row.layers(0);
    const labels = try labelsArePorts(c);
    const t = &c.rs.tables.floating_gate;
    try c.row.head(c.gpa, &t.head);
    try t.labels_are_ports.append(c.gpa, labels);
}

pub fn floatingWell(c: Ctx) Error!void {
    const layers = try c.row.layers(2);
    const t = &c.rs.tables.floating_well;
    try c.row.head(c.gpa, &t.head);
    try t.well.append(c.gpa, layers[0]);
    try t.tap.append(c.gpa, layers[1]);
}

pub fn fanout(c: Ctx) Error!void {
    const row = c.row;
    _ = try row.layers(0);
    const t = &c.rs.tables.fanout;
    const gpa = c.gpa;
    const area = try row.optArea("max_area");
    const load = try row.optNumber("max_load");
    const measure: FanoutMeasure = if (area != null) .gate_area else if (load != null) .load else .gates;
    const max_gates = if (measure == .gates) try row.count("max_gates") else 0;
    const models = try row.models("weight_model");
    const weights = try row.numbers("weight");
    if (models.len != weights.len) return row.badTable("fanout: `weight_models` and `weights` differ in length");
    try row.head(gpa, &t.head);
    try t.measure.append(gpa, measure);
    try t.max_gates.append(gpa, max_gates);
    try t.max_area.append(gpa, area orelse 0);
    try t.max_load.append(gpa, load orelse 0);
    try pushCsr(gpa, &t.weight_start, &t.weight_model, models);
    try t.weight.appendSlice(gpa, weights);
    assert(t.weight.items.len == t.weight_model.items.len);
}

pub fn supplyPath(c: Ctx) Error!void {
    _ = try c.row.layers(0);
    const both = try c.row.flagOr("both", false);
    const labels = try labelsArePorts(c);
    const through = try conductOf(c);
    const t = &c.rs.tables.supply_path;
    try c.row.head(c.gpa, &t.head);
    try t.both.append(c.gpa, both);
    try t.labels_are_ports.append(c.gpa, labels);
    try t.conduct.push(c.gpa, through);
}

pub fn gatePath(c: Ctx) Error!void {
    _ = try c.row.layers(0);
    const ground = try c.row.flagOr("ground", true);
    const max_devices = try c.row.count("max_devices");
    const through = try conductOf(c);
    const t = &c.rs.tables.gate_path;
    try c.row.head(c.gpa, &t.head);
    try t.ground.append(c.gpa, ground);
    try t.max_devices.append(c.gpa, max_devices);
    try t.conduct.push(c.gpa, through);
}

pub fn netType(c: Ctx) Error!void {
    const row = c.row;
    _ = try row.layers(0);
    const net = try row.condition("net");
    const path = try row.condition("path");
    const breaks = try row.condition("break");
    const exclude = try row.models("exclude");
    const through = try conductOf(c);
    const t = &c.rs.tables.net_type;
    const gpa = c.gpa;
    try row.head(gpa, &t.head);
    try pushCsr(gpa, &t.net_start, &t.net, net);
    try pushCsr(gpa, &t.path_start, &t.path, path);
    try pushCsr(gpa, &t.break_start, &t.breaks, breaks);
    try pushCsr(gpa, &t.exclude_start, &t.exclude, exclude);
    try t.conduct.push(gpa, through);
}

// ---- private ----

/// `labels_are_ports` of a row. A port is a net the top cell labels. With
/// every placed cell's texts read as labels too, a net has the label of
/// each pin it lands on: an undriven gate net would pass `floating_gate`,
/// and a `supply_path` would stop at the next cell.
fn labelsArePorts(c: Ctx) Error!bool {
    const labels = try c.row.flagOr("labels_are_ports", false);
    if (labels and c.deck.layout.text_depth == .all) return c.row.badTable("`labels_are_ports: true` takes the top cell's labels as ports, and `layout text_depth all` makes labels of every cell's pin texts; use `text_depth top`, or `labels_are_ports: false`");
    return labels;
}

fn injector(c: Ctx) Error!Injector {
    const row = c.row;
    const pad = try row.optLayer("pad");
    const forward: ?bool = if (row.r.optional("forward")) |v| switch (v) {
        .count => |at| at == 0,
        .length, .ratio, .flag, .area, .layer, .model => return row.wrong("forward"),
    } else null;
    const bias_layer = try row.optLayer("bias");
    if (bias_layer != null and forward == null) return row.missing("forward");
    if (bias_layer == null and forward != null) return row.missing("bias");
    const over = try row.optNumber("overshoot");
    const under = try row.optNumber("undershoot");
    const shoot: ?latchup.Shoot = if (over != null or under != null) .{ .over = .{ .raw = over orelse 0.0 }, .under = .{ .raw = under orelse 0.0 } } else null;
    if (shoot != null and pad == null) return row.missing("pad");
    if (shoot != null and bias_layer == null) return row.missing("bias");
    const bias: ?latchup.Bias = if (bias_layer) |l| .{ .layer = l, .above = forward.? } else null;
    assert(shoot == null or (pad != null and bias != null));
    return .{ .pad = pad, .bias = bias, .shoot = shoot };
}

/// A path row's conducting devices: `default` with no `through`, else the
/// kinds it names, its `min_width`, and its `pin_models` with their
/// `pin_pairs` taken two by two (in the reader's scratch). A name that is
/// no device kind, or pairs not two per model, is a wrong table.
fn conductOf(c: Ctx) Error!conduct.Conduct {
    const row = c.row;
    const named = try row.r.list(.model, "through");
    const pin_model = try row.models("pin_model");
    const pins = try row.r.list(.count, "pin_pair");
    const min_width = try row.optLength("min_width");
    if (named.len == 0) {
        if (pin_model.len > 0 or pins.len > 0 or min_width != null) return row.missing("through");
        return conduct.default;
    }
    var kinds: conduct.KindSet = .empty;
    for (named) |id| {
        const kind = inline for (comptime std.enums.values(DeviceKind)) |k| {
            if (k != .cell and row.r.strings.get(@tagName(k)) == id) break k;
        } else return row.badTable("`through` names a device kind: mos, bjt, resistor, capacitor, diode or inductor");
        kinds.insert(kind);
    }
    if (pins.len != 2 * pin_model.len) return row.badTable("`pin_pairs` holds two pin positions per `pin_models` entry");
    const pairs = row.r.scratch.alloc([2]u8, pin_model.len) catch return error.OutOfMemory;
    for (pairs, 0..) |*pair, i| {
        const a = pins[2 * i];
        const b = pins[2 * i + 1];
        if (a == b or a > std.math.maxInt(u8) or b > std.math.maxInt(u8)) return row.badTable("a pin pair is two different pin positions below 256");
        pair.* = .{ @intCast(a), @intCast(b) };
    }
    if (min_width) |w| if (w <= 0) return row.wrong("min_width");
    assert(pairs.len == pin_model.len);
    return .{ .kinds = kinds, .pin_model = pin_model, .pin_pair = pairs, .min_width = min_width };
}
