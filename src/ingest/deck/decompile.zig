//! A lowered deck's tables → names again: the layers, connectivity, devices
//! and stack as a `DeckSource` (no rules), and the `lvs` controls as an
//! `LvsSrc`, so that `lower` resolves them to the same tables in the same
//! string table. What a compiled deck decompiles to. Ported from
//! crates/ingest/src/deck/source.rs (`DeckSource::from_tables`) and mod.rs
//! (`LvsSrc::from_controls`).
//!
//! Contents:
//! - `pub fn fromTables(arena: Allocator, layers: *const LayerTable, connectivity: tables.Connectivity, devices: tables.DeviceRecognition, stack: tables.ProcessStack, temperature: ?f64, strings: *const StrTable) Allocator.Error!DeckSource`
//! - `pub fn fromControls(arena: Allocator, controls: tables.LvsControls, devices: []const source.DeviceSource, strings: *const StrTable) Allocator.Error!source.LvsSrc`

const std = @import("std");
const Allocator = std.mem.Allocator;
const geom = @import("geom");
const LayerId = geom.LayerId;
const StrId = geom.StrId;
const StrTable = geom.StrTable;
const tables = @import("tables.zig");
const LayerTable = @import("layers.zig").LayerTable;
const source = @import("source.zig");
const DeckSource = source.DeckSource;

/// The layers, connectivity, devices and stack, back to names, and no rule.
/// A `pex` row is one whose thickness is stated. The sheet resistances are
/// already at `temperature`, so a deck with one is written at it: nominal
/// equal to operating and every row's coefficients zero, which lowers to
/// the same stack.
pub fn fromTables(arena: Allocator, layers: *const LayerTable, connectivity: tables.Connectivity, devices: tables.DeviceRecognition, stack: tables.ProcessStack, temperature: ?f64, strings: *const StrTable) Allocator.Error!DeckSource {
    var doc: DeckSource = .{};
    const n = layers.len();
    for (0..n) |i| {
        const id: LayerId = @fromBackingInt(@as(u16, @intCast(i)));
        if (!layers.isDerived(id)) try doc.layers.append(arena, .{ .name = strings.resolve(layers.name(id)), .stream = layers.streamOf(id) });
    }
    try doc.ignored.appendSlice(arena, layers.ignored.items);
    for (0..layers.derivedCount()) |k| {
        const id: LayerId = @fromBackingInt(@as(u16, @intCast(layers.derived_start + k)));
        // A via stack's hidden cut: its `connect via` line makes it again.
        if (hiddenCut(connectivity, id)) continue;
        try doc.derived.append(arena, .{ .name = strings.resolve(layers.name(id)), .op = layers.op(id).?, .layers = if (layers.op(id).? == .extent or layers.op(id).? == .placements) &.{} else try names(arena, layers, layers.operands(id), strings) });
    }
    try doc.texts.appendSlice(arena, layers.texts.items);
    const c = &doc.connectivity;
    try c.conductors.appendSlice(arena, try names(arena, layers, connectivity.conductors, strings));
    c.intra_layer_touch = connectivity.intra_layer_touch;
    try c.global.appendSlice(arena, try names(arena, layers, connectivity.global, strings));
    try c.unstated.appendSlice(arena, try names(arena, layers, connectivity.unstated, strings));
    // A stack's rows after its head are lower layers of the head's line.
    const head_at = try arena.alloc(u32, connectivity.via_cut.len);
    for (connectivity.via_cut, connectivity.via_connects, 0..) |cut, joins, row| {
        const head = if (connectivity.via_stack.len == 0) row else connectivity.via_stack[row];
        if (head != row) {
            const v = &c.vias.items[head_at[head]];
            v.below = try std.mem.concat(arena, []const u8, &.{ v.below, &.{name(layers, joins[1], strings)} });
            continue;
        }
        head_at[row] = @intCast(c.vias.items.len);
        try c.vias.append(arena, .{ .layer = name(layers, cut, strings), .connects = .{ name(layers, joins[0], strings), name(layers, joins[1], strings) } });
    }
    for (connectivity.soft_cut, connectivity.soft_connects) |cut, joins| {
        try c.soft_vias.append(arena, .{ .layer = name(layers, cut, strings), .connects = .{ name(layers, joins[0], strings), name(layers, joins[1], strings) } });
    }
    for (connectivity.label_layer, connectivity.label_names) |text, named| {
        try c.labels.append(arena, .{ .layer = name(layers, text, strings), .names = name(layers, named, strings) });
    }
    for (devices.kind, 0..) |kind, row| {
        const span = devices.terminal[devices.terminal_start[row]..devices.terminal_start[row + 1]];
        try doc.devices.append(arena, .{
            .kind = kind,
            .marker = name(layers, devices.marker[row], strings),
            .model = strings.resolve(devices.model[row]),
            .terminals = try names(arena, layers, span, strings),
            .value = if (row < devices.value.len) devices.value[row] else .{},
            .fins = if (row < devices.fins.len) if (devices.fins[row]) |f| name(layers, f, strings) else null else null,
            .measure = if (row < devices.measure.len) devices.measure[row] else .box,
            .subckt = devices.calls(devices.model[row]),
            .properties = if (row < devices.call.len) devices.call[row] else null,
        });
    }
    doc.netlist_scale_nm = devices.netlist_scale_nm;
    doc.netlist_scale_all = devices.netlist_scale_all;
    doc.netlist_positional_wl = devices.netlist_positional_wl;
    for (0..n) |at| {
        if (at >= stack.thickness_nm.len or !(stack.thickness_nm[at] > 0.0)) continue;
        const id: LayerId = @fromBackingInt(@as(u16, @intCast(at)));
        try doc.pex.append(arena, .{ .layer = name(layers, id, strings), .row = .{
            .thickness_nm = stack.thickness_nm[at],
            .height_nm = stack.height_nm[at],
            .sheet_res_ohm_sq = stack.sheet_res_ohm_sq[at],
            .area_cap_af_um2 = stack.area_cap_af_um2[at],
            .fringe_cap_af_um = stack.fringe_cap_af_um[at],
            .dielectric_k = stack.dielectric_k[at],
            .side_k = if (at < stack.side_k.len) stack.side_k[at] else 0,
            .tc = if (temperature != null) .{ 0, 0 } else null,
        } });
    }
    if (temperature) |kelvin| doc.temperature = .{ .operating_k = kelvin, .nominal_k = kelvin };
    return doc;
}

/// The statements that `lower` resolves to `controls`, for a deck whose
/// devices are `devices`.
pub fn fromControls(arena: Allocator, controls: tables.LvsControls, devices: []const source.DeviceSource, strings: *const StrTable) Allocator.Error!source.LvsSrc {
    var s: source.LvsSrc = .{ .default_tolerance = controls.default_tolerance };
    for (controls.tolerance) |row| try s.tolerance.append(arena, .{ .model = strings.resolve(row.model), .param = strings.resolve(row.param), .relative = row.relative, .absolute = row.stated });
    for (controls.ignore_parameter) |row| try s.ignore_parameter.append(arena, .{ .a = strings.resolve(row.model), .b = strings.resolve(row.param) });
    for (controls.asymmetric) |id| try s.asymmetric.append(arena, strings.resolve(id));
    for (controls.permute) |row| {
        const model = strings.resolve(row.model);
        const kind = for (devices) |d| {
            if (std.mem.eql(u8, d.model, model)) break d.kind;
        } else .mos;
        const pins = tables.pinNames(kind);
        try s.permute.append(arena, .{ .model = model, .a = pins[row.a], .b = pins[row.b] });
    }
    for (controls.ignore) |id| try s.ignore.append(arena, strings.resolve(id));
    for (controls.ignore_shorted) |id| try s.ignore_shorted.append(arena, strings.resolve(id));
    s.ports_by_name = controls.ports_by_name;
    s.recognize_gates = controls.recognize_gates;
    s.split_gates = controls.split_gates;
    try s.blackbox.appendSlice(arena, controls.blackbox);
    for (0..controls.blackbox.len) |row| try s.blackbox_side.append(arena, if (controls.blackbox_side.len == 0) .both else controls.blackbox_side[row]);
    for (controls.swappable) |row| {
        const pins = try arena.alloc([]const u8, row.pins.len);
        for (row.pins, pins) |id, *spelled| spelled.* = strings.resolve(id);
        try s.swappable.append(arena, .{ .cell = strings.resolve(row.cell), .pins = pins });
    }
    try s.filter_unused.appendSlice(arena, controls.filter_unused);
    for (controls.supply) |id| try s.supply.append(arena, strings.resolve(id));
    for (controls.power) |id| try s.power.append(arena, strings.resolve(id));
    for (controls.ground) |id| try s.ground.append(arena, strings.resolve(id));
    s.abort_on_supply_error = controls.abort_on_supply_error;
    for (controls.port_text) |id| try s.port_text.append(arena, strings.resolve(id));
    for (controls.port_polygon) |id| try s.port_polygon.append(arena, strings.resolve(id));
    s.ignore_ports = controls.ignore_ports;
    s.globals_are_ports = controls.globals_are_ports;
    s.open_names = if (controls.open_names == .keep_all) null else controls.open_names;
    s.soft_check = if (controls.soft_check == .lower) null else controls.soft_check;
    s.abort_on_soft_check = controls.abort_on_soft_check;
    s.must_join_all_ports = controls.must_join_all_ports;
    s.virtual_colon = controls.virtual_colon;
    s.virtual_report = controls.virtual_report;
    for (controls.lde) |row| try s.lde.append(arena, .{
        .model = strings.resolve(row.model),
        .od = strings.resolve(row.od),
        .max = row.max,
        .well = if (row.well) |w| .{ .layer = strings.resolve(w.layer), .scref = w.scref } else null,
    });
    for (controls.range) |row| try s.range.append(arena, .{ .model = strings.resolve(row.model), .param = strings.resolve(row.param), .min = row.min, .max = row.max });
    s.topology = if (controls.relaxed) true else null;
    try s.connect_implicit.appendSlice(arena, controls.connect_implicit);
    for (controls.connect_explicit) |group| {
        const out = try arena.alloc([]const u8, group.len);
        for (group, out) |id, *o| o.* = strings.resolve(id);
        try s.connect_explicit.append(arena, out);
    }
    s.max_res = controls.max_res;
    s.min_caps = controls.min_caps;
    for (controls.same_nets) |row| try s.same_nets.append(arena, .{ .a = strings.resolve(row.layout), .b = strings.resolve(row.reference) });
    s.hierarchical = controls.hierarchical;
    for (controls.same_cells) |row| try s.same_cells.append(arena, .{ .a = row.layout, .b = row.reference });
    if (controls.flatten_small != 0) s.flatten_small = controls.flatten_small;
    if (!controls.expand_unbalanced) s.expand_unbalanced = false;
    try s.flatten_inside.appendSlice(arena, controls.flatten_inside);
    try s.preserve_cells.appendSlice(arena, controls.preserve_cells);
    for (controls.count) |row| try s.count.append(arena, .{ .model = strings.resolve(row.model), .min = row.min, .max = row.max });
    for (controls.multiplier_name) |id| try s.multiplier_name.append(arena, strings.resolve(id));
    s.reverse_wl = controls.reverse_wl;
    s.implied_diffusion_nm = controls.implied_diffusion_nm;
    for (controls.ignore_pin) |row| {
        const model = strings.resolve(row.model);
        const kind = for (devices) |d| {
            if (std.mem.eql(u8, d.model, model)) break d.kind;
        } else unreachable; // lowering refuses an undeclared model
        try s.ignore_pin.append(arena, .{ .a = model, .b = tables.pinNames(kind)[row.position] });
    }
    try compareControls(arena, controls, strings, &s);
    return s;
}

// ---- private ----

/// The compare controls (lower/compare.zig's rows), back to names.
fn compareControls(arena: Allocator, controls: tables.LvsControls, strings: *const StrTable, s: *source.LvsSrc) Allocator.Error!void {
    try s.filter_unused_reference.appendSlice(arena, controls.filter_unused_reference);
    for (controls.reduce) |row| {
        const gate = try arena.alloc(source.GateSrc, row.gate.len);
        for (row.gate, gate) |g, *o| o.* = .{ .param = strings.resolve(g.param), .relative = g.relative };
        try s.reduce.append(arena, .{ .target = target(row.target, strings), .mode = row.mode, .on = row.on, .gate = gate });
    }
    s.reduction_priority = if (controls.reduction_priority == .parallel) null else controls.reduction_priority;
    for (controls.merge) |row| {
        const program = try arena.alloc(source.MergeNodeSrc, row.program.len);
        for (row.program, program) |n, *o| o.* = .{ .op = n.op, .lhs = n.lhs, .rhs = n.rhs, .name = if (n.op == .param) strings.resolve(n.name) else "", .value = n.value };
        try s.merge.append(arena, .{ .target = target(row.target, strings), .mode = row.mode, .param = strings.resolve(row.param), .program = program });
    }
    for (controls.trace) |row| try s.trace.append(arena, .{ .target = target(row.target, strings), .reference = strings.resolve(row.reference), .layout = strings.resolve(row.layout), .bounded = row.bounded, .relative = row.relative, .absolute = row.stated });
    s.subtypes = if (controls.subtypes == .strict) null else controls.subtypes;
    for (controls.filter) |row| try s.filter.append(arena, .{ .target = target(row.target, strings), .as = row.as, .sides = row.sides });
    try s.non_user_name.appendSlice(arena, controls.non_user_name);
    s.equivalence_points = controls.equivalence_points;
}

fn target(t: tables.LvsTarget, strings: *const StrTable) source.TargetSrc {
    return switch (t) {
        .model => |m| .{ .model = strings.resolve(m) },
        .kind => |k| .{ .kind = k },
    };
}

/// Whether `layer` is the cut of a via stack's row past its head: a
/// hidden layer lowering makes from the stack's `connect via` line.
fn hiddenCut(connectivity: tables.Connectivity, layer: LayerId) bool {
    for (connectivity.via_stack, connectivity.via_cut[0..connectivity.via_stack.len], 0..) |head, cut, row| {
        if (head != row and cut == layer) return true;
    }
    return false;
}

fn name(layers: *const LayerTable, id: LayerId, strings: *const StrTable) []const u8 {
    return strings.resolve(layers.name(id));
}

fn names(arena: Allocator, layers: *const LayerTable, ids: []const LayerId, strings: *const StrTable) Allocator.Error![]const []const u8 {
    const out = try arena.alloc([]const u8, ids.len);
    for (ids, out) |id, *o| o.* = name(layers, id, strings);
    return out;
}
