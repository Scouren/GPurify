//! A deck back to text, the inverse of the parser: `parseSource` of
//! `print`'s text gives back an equivalent `DeckSource`, one that lowers to
//! the same `Deck` in the same string table. Every value is written in the
//! unit the engines store it in, as the shortest decimal that reads back to
//! the same number; a hidden layer is written back as the expression that
//! made it, where it was made, so every layer keeps its id. Ported from
//! crates/ingest/src/deck/print.rs (`print`, `deck`, `write_rule`,
//! `connectivity`, `devices`, `lvs`).
//!
//! Contents:
//! - `pub fn print(arena: Allocator, doc: *const DeckSource, grid: Grid, why: *[]const u8) PrintError![]const u8`
//! - `pub const print_layers` (layers.zig): the layer printer; deck.zig names its `PrintError`

const std = @import("std");
const Allocator = std.mem.Allocator;
const geom = @import("geom");
const Grid = geom.Grid;
const source = @import("../source.zig");
const DeckSource = source.DeckSource;
const RuleSource = source.RuleSource;
const kinds = @import("../kinds.zig");
const tables = @import("../tables.zig");
pub const print_layers = @import("layers.zig");
const Printer = print_layers.Printer;
const PrintError = print_layers.PrintError;
const print_rules = @import("rules.zig");
const print_pattern = @import("pattern.zig");
const print_process = @import("process.zig");
const print_fill = @import("fill.zig");
const devices = @import("../parse/root.zig").statements_mod.devices;

/// Writes `doc`, read for the layout grid `grid`, as deck text in `arena`:
/// the grid, drawn layers, ignored pairs, derived layers and rules in
/// declaration order (each rule where its first inline layer was made),
/// then connectivity, devices, `matching`, `lvs`, the stack, corners (a
/// corner's stack lines, then its temperature and edits), sensitivities,
/// waivers and the rest. `for` loops and `let` bindings are not reconstructed.
/// `Unprintable` for what the language cannot state; `why` says what.
pub fn print(arena: Allocator, doc: *const DeckSource, grid: Grid, why: *[]const u8) PrintError![]const u8 {
    const p: Printer = .{ .arena = arena, .source = doc, .grid = grid, .why = why };
    var out: std.ArrayList(u8) = .empty;
    try out.print(arena, "grid {s}\n", .{try p.length(1)});
    for (doc.layers.items) |l| try out.print(arena, "layer {s} = gds({d}, {d})\n", .{ l.name, l.stream[0], l.stream[1] });
    for (doc.ignored.items) |pair| try out.print(arena, "ignore gds({d}, {d})\n", .{ pair[0], pair[1] });
    // Rules in order; one whose inline layers were made between two derived
    // layers is written there, with every rule before it, so each layer
    // keeps its id.
    var written: usize = 0;
    var stage: usize = 0;
    for (doc.derived.items) |row| {
        if (std.mem.indexOfScalar(u8, row.name, '#') != null) continue;
        const at_sign = std.mem.indexOfScalar(u8, row.name, '@') orelse {
            try out.print(arena, "layer {s} = {s}\n", .{ row.name, try p.expr(row) });
            continue;
        };
        const owner = row.name[0..at_sign];
        const done = for (doc.rules.items[0..written]) |r| {
            if (std.mem.eql(u8, r.id, owner)) break true;
        } else false;
        if (done) continue;
        const at = for (doc.rules.items[written..], 0..) |r, i| {
            if (std.mem.eql(u8, r.id, owner)) break i;
        } else return p.unprintable("layer {s} belongs to no rule", .{row.name});
        for (doc.rules.items[written .. written + at + 1]) |r| try writeRule(&p, r, &stage, &out);
        written += at + 1;
    }
    for (doc.rules.items[written..]) |r| try writeRule(&p, r, &stage, &out);
    // Stages no rule is in, after the last rule.
    if (stage < doc.stages.items.len) for (doc.stages.items[stage..]) |s| try out.print(arena, "stage {s}\n", .{s.name});
    if (doc.temperature) |t| try out.print(arena, "temperature {s}K nominal {s}K\n", .{ try p.number(t.operating_k), try p.number(t.nominal_k) });
    try connectivity(&p, &out);
    try deviceLines(&p, &out);
    try matchingLines(&p, &out);
    try lvs(&p, &out);
    for (doc.pex.items) |row| {
        const r = row.row;
        try out.print(arena, "pex {s} thickness {s}nm height {s}nm sheet {s}ohm area_cap {s}aF/um2 fringe_cap {s}aF/um", .{ row.layer, try p.number(r.thickness_nm), try p.number(r.height_nm), try p.number(r.sheet_res_ohm_sq), try p.number(r.area_cap_af_um2), try p.number(r.fringe_cap_af_um) });
        if (r.dielectric_k != 0.0) try out.print(arena, " dielectric {s}", .{try p.number(r.dielectric_k)});
        if (r.tc) |tc| try out.print(arena, " tc1 {s}/K tc2 {s}/K2", .{ try p.number(tc[0]), try p.number(tc[1]) });
        if (r.dielectric_tc) |tc| try out.print(arena, " dielectric_tc {s}/K", .{try p.number(tc)});
        if (r.side_k != 0.0) try out.print(arena, " side_dielectric {s}", .{try p.number(r.side_k)});
        try out.append(arena, '\n');
    }
    for (doc.connectivity.unstated.items) |layer| try out.print(arena, "pex {s} sheet unstated\n", .{layer});
    try cornerLines(&p, &out);
    for (doc.sensitivities.items) |line| try out.print(arena, "sensitivity {s} {t} step {s}{s}\n", .{ line.layer, line.parameter, try p.number(line.step), if (line.parameter == .dielectric) "" else "nm" });
    for (doc.waivers.items) |w| try out.print(arena, "waive {s} {s}\n", .{ w.rule, w.layer });
    for (doc.keyed_waivers.items) |w| switch (w.key) {
        .net => |g| try out.print(arena, "waive {s} net {s}\n", .{ w.rule, try p.quoted(g) }),
        .device => |g| try out.print(arena, "waive {s} device {s}\n", .{ w.rule, try p.quoted(g) }),
        .path => |e| try out.print(arena, "waive {s} path ({s}, {s}) ({s}, {s})\n", .{ w.rule, try p.dbu(e[0][0]), try p.dbu(e[0][1]), try p.dbu(e[1][0]), try p.dbu(e[1][1]) }),
    };
    for (doc.unwritten.items) |u| {
        try out.print(arena, "unwritten {s} [{s}] {t} [", .{ u.id, try std.mem.join(arena, ", ", u.layers), u.what });
        for (u.names, 0..) |name, k| try out.print(arena, "{s}{s}", .{ if (k == 0) "" else ", ", try p.quoted(name) });
        try out.appendSlice(arena, "]\n");
    }
    if (doc.boundary) |b| try out.print(arena, "boundary {s}\n", .{b});
    for (doc.derived_supplies.items) |row| {
        try out.print(arena, "derived_supply {s} min {s}mV max {s}mV", .{ try p.quoted(row.net), try p.number(row.min_mv), try p.number(row.max_mv) });
        if (row.from) |f| try out.print(arena, " from {s}", .{try p.quoted(f)});
        try out.append(arena, '\n');
    }
    if (doc.netlist_scale_nm) |nm| try out.print(arena, "netlist_scale {s}nm{s}\n", .{ try p.number(nm), if (doc.netlist_scale_all) " all" else "" });
    if (doc.netlist_positional_wl) try out.appendSlice(arena, "netlist_positional_wl\n");
    if (doc.duplicate_cells) |d| try out.print(arena, "layout duplicate_cells {t}\n", .{d});
    if (doc.text_depth) |d| try out.print(arena, "layout text_depth {t}\n", .{d});
    if (doc.select_text_depth) |d| try out.print(arena, "layout select_text_depth {t}\n", .{d});
    if (doc.text_cut) |cut| try out.print(arena, "layout text_cut {s}\n", .{try p.quoted(cut)});
    if (doc.text_replace) |pair| try out.print(arena, "layout text_replace {s} {s}\n", .{ try p.quoted(pair[0]), try p.quoted(pair[1]) });
    if (doc.text_numeric) |n| try out.print(arena, "layout text_numeric {t}\n", .{n});
    const hier = &doc.hierarchy;
    if (hier.mode) |m| try out.print(arena, "hierarchy {t}\n", .{m});
    for (hier.rule.items, hier.rule_mode.items) |id, m| try out.print(arena, "hierarchy rule {s} {t}\n", .{ id, m });
    for (hier.cell.items, hier.cell_treatment.items) |pattern, t| try out.print(arena, "hierarchy cell {s} {t}\n", .{ try p.quoted(pattern), t });
    for (doc.recipes.items) |r| {
        try out.print(arena, "recipe {s} {{", .{r.name});
        for (r.patterns) |pattern| try out.print(arena, " {s}", .{pattern});
        try out.appendSlice(arena, " }\n");
    }
    try print_pattern.patterns(&p, &doc.patterns, &out);
    try models(&p, &out);
    return out.items;
}

// ---- private ----

/// Each corner's lines, corners in the order the source first names them:
/// its stack lines as written, then its temperature, bias and shift lines.
fn cornerLines(p: *const Printer, out: *std.ArrayList(u8)) PrintError!void {
    const doc = p.source;
    const arena = p.arena;
    var names: std.ArrayList([]const u8) = .empty;
    for (doc.corner_names.items) |n| try addName(arena, &names, n);
    for (doc.corners.items) |line| try addName(arena, &names, line.corner);
    for (doc.corner_states.items) |line| try addName(arena, &names, line.corner);
    const corner_units = [_][]const u8{ "nm", "nm", "ohm", "", "aF/um2", "aF/um", "/K", "/K2", "/K", "" };
    for (names.items) |name| {
        for (doc.corners.items) |line| if (std.mem.eql(u8, line.corner, name)) {
            try out.print(arena, "corner {s} {s}", .{ line.corner, line.layer });
            for (kinds.pex_keys, line.values, corner_units) |key, value, unit| {
                if (value) |v| try out.print(arena, " {s} {s}{s}", .{ key[0], try p.number(v), unit });
            }
            try out.append(arena, '\n');
        };
        for (doc.corner_states.items) |line| if (std.mem.eql(u8, line.corner, name)) switch (line.state) {
            .temperature_k => |k| try out.print(arena, "corner {s} temperature {s}K\n", .{ line.corner, try p.number(k) }),
            .bias => |b| try out.print(arena, "corner {s} bias {s} {s}\n", .{ line.corner, b.layer, try p.length(@as(i128, b.per_side) * 2) }),
            .shift => |m| try out.print(arena, "corner {s} shift {s} {s} {s}\n", .{ line.corner, m.layer, try p.length(m.dx), try p.length(m.dy) }),
        };
    }
}

fn addName(arena: Allocator, names: *std.ArrayList([]const u8), name: []const u8) Allocator.Error!void {
    for (names.items) |n| if (std.mem.eql(u8, n, name)) return;
    try names.append(arena, name);
}

/// Writes `r`, headed by the `stage` lines up to its own (the last stage
/// for a rule no stage lists); `stage` counts the stages headed so far.
fn writeRule(p: *const Printer, r: RuleSource, stage: *usize, out: *std.ArrayList(u8)) PrintError!void {
    const stages = p.source.stages.items;
    if (stages.len == 0) return out.print(p.arena, "{s}\n", .{try print_rules.rule(p, r)});
    const own = for (stages, 0..) |s, i| {
        const listed = for (s.rules.items) |id| {
            if (std.mem.eql(u8, id, r.id)) break true;
        } else false;
        if (listed) break i;
    } else stages.len - 1;
    if (own + 1 < stage.*) return p.unprintable("rule {s} is in stage {s}, which an earlier rule's stage follows", .{ r.id, stages[own].name });
    while (stage.* <= own) : (stage.* += 1) try out.print(p.arena, "stage {s}\n", .{stages[stage.*].name});
    try out.print(p.arena, "{s}\n", .{try print_rules.rule(p, r)});
}

fn connectivity(p: *const Printer, out: *std.ArrayList(u8)) PrintError!void {
    const c = &p.source.connectivity;
    const a = p.arena;
    if (c.conductors.items.len > 0) try out.print(a, "connect conductors [{s}]\n", .{try std.mem.join(a, ", ", c.conductors.items)});
    if (c.intra_layer_touch) try out.appendSlice(a, "connect touch_within_layer\n");
    for (c.global.items) |g| try out.print(a, "connect global {s}\n", .{g});
    for (c.vias.items) |v| {
        try out.print(a, "connect via {s} [{s}, {s}", .{ v.layer, v.connects[0], v.connects[1] });
        for (v.below) |lower| try out.print(a, ", {s}", .{lower});
        try out.appendSlice(a, "]\n");
    }
    for (c.soft_vias.items) |v| try out.print(a, "connect soft_via {s} [{s}, {s}]\n", .{ v.layer, v.connects[0], v.connects[1] });
    for (c.labels.items) |l| try out.print(a, "connect label {s} names {s}\n", .{ l.layer, l.names });
}

fn deviceLines(p: *const Printer, out: *std.ArrayList(u8)) PrintError!void {
    const a = p.arena;
    for (p.source.devices.items) |d| {
        // A cell is in no device statement's table; `lvs blackbox` declares one.
        const kind = for (devices) |e| {
            if (e[1] == d.kind) break e[0];
        } else "cell";
        try out.print(a, "device {s} {s} model {s} terminals [{s}]", .{ kind, d.marker, try p.quoted(d.model), try std.mem.join(a, ", ", d.terminals) });
        const v = d.value;
        const values = [_]struct { []const u8, ?f64, []const u8 }{
            .{ "sheet", v.sheet_ohm_sq, "ohm" },
            .{ "area_cap", v.area_cap_af_um2, "aF/um2" },
            .{ "fringe_cap", v.fringe_cap_af_um, "aF/um" },
            .{ "inductance", v.inductance_nh, "nH" },
            .{ "on_gate_min", v.on_gate_min_mv, "mV" },
            .{ "on_gate_max", v.on_gate_max_mv, "mV" },
            .{ "corner", v.corner_squares, "" },
            .{ "vth", v.vth_mv, "mV" },
            .{ "gamma", v.body_gamma, "" },
            .{ "phi", v.body_phi_mv, "mV" },
        };
        for (values) |row| if (row[1]) |x| try out.print(a, " {s} {s}{s}", .{ row[0], try p.number(x), row[2] });
        if (d.fins) |f| try out.print(a, " fins {s}", .{f});
        if (v.fin_width) |x| try out.print(a, " fin_width {s}", .{try p.dbu(x)});
        if (v.fin_pitch) |x| try out.print(a, " fin_pitch {s}", .{try p.dbu(x)});
        if (d.measure != .box) try out.print(a, " measure {t}", .{d.measure});
        if (d.subckt) try out.appendSlice(a, " subckt");
        // ponytail: a property program (L11) prints once a round trip needs it.
        if (d.properties != null) return p.unprintable("device {s}: a property program", .{d.model});
        try out.append(a, '\n');
    }
}

/// The `matching` statements. A value is stored in SI and written in its
/// key's unit: the SI value's shortest decimal with its exponent moved by
/// the unit's power of ten, which is exact, so the text reads back to it.
fn matchingLines(p: *const Printer, out: *std.ArrayList(u8)) PrintError!void {
    const a = p.arena;
    for (p.source.matching.items) |row| {
        try out.print(a, "matching {s} {s}", .{ try p.quoted(row.model), @tagName(row.basis) });
        inline for (tables.matching_keys) |k| if (@field(row.stated, k.name)) |si| {
            const shift = comptime for (kinds.units) |u| {
                if (std.mem.eql(u8, u.name, k.unit)) break u.shift;
            } else unreachable;
            const e = try p.number(si);
            const at = std.mem.indexOfScalar(u8, e, 'e').?;
            const exponent = std.fmt.parseInt(i32, e[at + 1 ..], 10) catch unreachable;
            try out.print(a, " {s} {s}e{d}{s}", .{ k.name, e[0..at], exponent - shift, k.unit });
        };
        try out.append(a, '\n');
    }
}

/// The `lvs` statements, a kind at a time, each kind in deck order.
fn lvs(p: *const Printer, out: *std.ArrayList(u8)) PrintError!void {
    const s = &p.source.lvs;
    const a = p.arena;
    if (s.default_tolerance) |f| try out.print(a, "lvs tolerance default relative {s}\n", .{try p.number(f)});
    for (s.tolerance.items) |row| {
        try out.print(a, "lvs tolerance {s} {s}", .{ try p.quoted(row.model), row.param });
        if (row.relative > 0.0 or row.absolute == 0.0) try out.print(a, " relative {s}", .{try p.number(row.relative)});
        if (row.absolute > 0.0) {
            const unit = @import("../tables.zig").absoluteUnit(row.param) orelse return p.unprintable("`{s}` takes no absolute tolerance", .{row.param});
            try out.print(a, " absolute {s}{s}", .{ try p.number(row.absolute), unit.unit });
        }
        try out.append(a, '\n');
    }
    for (s.ignore_parameter.items) |row| try out.print(a, "lvs ignore_parameter {s} {s}\n", .{ try p.quoted(row.a), row.b });
    for (s.asymmetric.items) |m| try out.print(a, "lvs asymmetric {s}\n", .{try p.quoted(m)});
    for (s.permute.items) |row| try out.print(a, "lvs permute {s} {s} {s}\n", .{ try p.quoted(row.model), row.a, row.b });
    for (s.ignore.items) |m| try out.print(a, "lvs ignore {s}\n", .{try p.quoted(m)});
    for (s.ignore_shorted.items) |m| try out.print(a, "lvs ignore_shorted {s}\n", .{try p.quoted(m)});
    if (s.ports_by_name) try out.appendSlice(a, "lvs ports_by_name\n");
    if (s.recognize_gates) try out.appendSlice(a, "lvs recognize_gates\n");
    if (s.split_gates) try out.appendSlice(a, "lvs split_gates\n");
    const both = std.mem.eql(tables.UnusedFilter, s.filter_unused.items, s.filter_unused_reference.items);
    for ([2][]const tables.UnusedFilter{ s.filter_unused.items, s.filter_unused_reference.items }, [2][]const u8{ "", " reference" }, 0..) |options, side, at| {
        if (options.len == 0 or (both and at == 1)) continue;
        var names: std.ArrayList([]const u8) = .empty;
        for (options) |o| try names.append(a, o.name());
        try out.print(a, "lvs filter_unused {s}{s}\n", .{ try std.mem.join(a, " ", names.items), if (both) " both" else side });
    }
    if (s.supply.items.len > 0) try out.print(a, "lvs supply {s}\n", .{try p.quotedAll(s.supply.items, " ")});
    if (s.power.items.len > 0) try out.print(a, "lvs power {s}\n", .{try p.quotedAll(s.power.items, " ")});
    if (s.ground.items.len > 0) try out.print(a, "lvs ground {s}\n", .{try p.quotedAll(s.ground.items, " ")});
    if (s.abort_on_supply_error) try out.appendSlice(a, "lvs abort_on_supply_error\n");
    if (s.port_text.items.len > 0) try out.print(a, "lvs port_text {s}\n", .{try std.mem.join(a, " ", s.port_text.items)});
    if (s.port_polygon.items.len > 0) try out.print(a, "lvs port_polygon {s}\n", .{try std.mem.join(a, " ", s.port_polygon.items)});
    if (s.ignore_ports) try out.appendSlice(a, "lvs ignore_ports\n");
    if (s.globals_are_ports) try out.appendSlice(a, "lvs globals_are_ports\n");
    if (s.open_names) |o| try out.print(a, "lvs open_names {t}\n", .{o});
    if (s.soft_check) |at| try out.print(a, "lvs soft_check {t}\n", .{at});
    if (s.abort_on_soft_check) try out.appendSlice(a, "lvs abort_on_soft_check\n");
    if (s.must_join_all_ports) try out.appendSlice(a, "lvs must_join_all_ports\n");
    if (s.virtual_colon) try out.appendSlice(a, "lvs virtual_connect colon\n");
    if (s.virtual_report) try out.appendSlice(a, "lvs virtual_connect report\n");
    for (s.blackbox.items, 0..) |pattern, row| {
        const side = if (row < s.blackbox_side.items.len) s.blackbox_side.items[row] else .both;
        try out.print(a, "lvs blackbox {s}{s}{s}\n", .{ try p.quoted(pattern), if (side == .both) "" else " ", if (side == .both) "" else @tagName(side) });
    }
    for (s.swappable.items) |row| {
        try out.print(a, "lvs swappable {s}", .{try p.quoted(row.cell)});
        for (row.pins) |pin| try out.print(a, " {s}", .{if (isWord(pin)) pin else try p.quoted(pin)});
        try out.append(a, '\n');
    }
    for (s.range.items) |row| {
        try out.print(a, "lvs range {s} {s}", .{ try p.quoted(row.model), row.param });
        for ([2]?@import("../tables.zig").LvsLimit{ row.min, row.max }, [2][]const u8{ ">=", "<=" }) |limit, cmp| {
            const l = limit orelse continue;
            const text = switch (l) {
                .length => |len| try p.dbu(len),
                .area => |ar| try p.area(ar),
                .count => |n| try std.fmt.allocPrint(a, "{d}", .{n}),
            };
            try out.print(a, " {s} {s}", .{ cmp, text });
        }
        try out.append(a, '\n');
    }
    if (s.topology) |relaxed| try out.print(a, "lvs topology {s}\n", .{if (relaxed) "relaxed" else "strict"});
    for (s.connect_implicit.items) |pattern| try out.print(a, "lvs connect_implicit {s}\n", .{try p.quoted(pattern)});
    for (s.connect_explicit.items) |group| try out.print(a, "lvs connect_explicit {s}\n", .{try p.quotedAll(group, " ")});
    if (s.max_res) |ohm| try out.print(a, "lvs max_res {s}ohm\n", .{try p.number(ohm)});
    if (s.min_caps) |af| try out.print(a, "lvs min_caps {s}aF\n", .{try p.number(af)});
    for (s.lde.items) |row| {
        try out.print(a, "lvs lde {s} od {s} max {s}", .{ try p.quoted(row.model), row.od, try p.dbu(row.max) });
        if (row.well) |w| try out.print(a, " well {s} scref {s}", .{ w.layer, try p.dbu(w.scref) });
        try out.append(a, '\n');
    }
    for (s.count.items) |row| {
        try out.print(a, "lvs count {s}", .{try p.quoted(row.model)});
        if (row.min) |n| try out.print(a, " >= {d}", .{n});
        if (row.max) |n| try out.print(a, " <= {d}", .{n});
        try out.append(a, '\n');
    }
    for (s.same_nets.items) |row| try out.print(a, "lvs same_nets {s} {s}\n", .{ try p.quoted(row.a), try p.quoted(row.b) });
    for (s.multiplier_name.items) |n| try out.print(a, "lvs multiplier_name {s}\n", .{try p.quoted(n)});
    if (s.reverse_wl) try out.appendSlice(a, "lvs reverse_wl\n");
    if (s.implied_diffusion_nm) |nm| try out.print(a, "lvs implied_mos_area {s}nm\n", .{try p.number(nm)});
    for (s.ignore_pin.items) |row| try out.print(a, "lvs ignore_pin {s} {s}\n", .{ try p.quoted(row.a), row.b });
    if (s.hierarchical) try out.appendSlice(a, "lvs hierarchical\n");
    for (s.same_cells.items) |row| try out.print(a, "lvs same_cells {s} {s}\n", .{ try p.quoted(row.a), try p.quoted(row.b) });
    if (s.flatten_small) |n| try out.print(a, "lvs flatten_small {d}\n", .{n});
    if (s.expand_unbalanced) |on| try out.print(a, "lvs expand_unbalanced {s}\n", .{if (on) "on" else "off"});
    for (s.flatten_inside.items) |pattern| try out.print(a, "lvs flatten_inside {s}\n", .{try p.quoted(pattern)});
    for (s.preserve_cells.items) |pattern| try out.print(a, "lvs preserve_cells {s}\n", .{try p.quoted(pattern)});
    try compareLines(p, out);
}

/// Whether `pin` reads back bare in `lvs swappable`: a word or a number.
fn isWord(pin: []const u8) bool {
    if (pin.len == 0) return false;
    for (pin) |ch| if (!(std.ascii.isAlphanumeric(ch) or ch == '_')) return false;
    return true;
}

/// The compare-control `lvs` statements (parse/compare.zig).
fn compareLines(p: *const Printer, out: *std.ArrayList(u8)) PrintError!void {
    const s = &p.source.lvs;
    const a = p.arena;
    for (s.reduce.items) |row| {
        try out.print(a, "lvs reduce {s} {t}{s}", .{ try target(p, row.target), row.mode, if (row.on) "" else " off" });
        if (row.gate.len > 0) try out.appendSlice(a, " tolerance");
        for (row.gate) |g| try out.print(a, " {s} {s}", .{ g.param, try p.number(g.relative) });
        try out.append(a, '\n');
    }
    if (s.reduction_priority) |r| try out.print(a, "lvs reduction_priority {t}\n", .{r});
    for (s.merge.items) |row| {
        std.debug.assert(row.program.len > 0);
        try out.print(a, "lvs merge {s} {t} {s} = ", .{ try target(p, row.target), row.mode, row.param });
        try expression(p, out, row.program, @intCast(row.program.len - 1));
        try out.append(a, '\n');
    }
    for (s.trace.items) |row| {
        try out.print(a, "lvs trace {s} {s} {s}", .{ try target(p, row.target), row.reference, row.layout });
        if (row.bounded and (row.relative > 0.0 or row.absolute == 0.0)) try out.print(a, " relative {s}", .{try p.number(row.relative)});
        if (row.bounded and row.absolute > 0.0) {
            const unit = tables.absoluteUnit(row.reference) orelse return p.unprintable("`{s}` takes no absolute tolerance", .{row.reference});
            try out.print(a, " absolute {s}{s}", .{ try p.number(row.absolute), unit.unit });
        }
        try out.append(a, '\n');
    }
    if (s.subtypes) |t| try out.print(a, "lvs subtypes {t}\n", .{t});
    for (s.filter.items) |row| try out.print(a, "lvs filter {s} {t} {t}\n", .{ try target(p, row.target), row.as, row.sides });
    if (s.non_user_name.items.len > 0) try out.print(a, "lvs non_user_name {s}\n", .{try p.quotedAll(s.non_user_name.items, " ")});
    if (s.equivalence_points) try out.appendSlice(a, "lvs equivalence_points\n");
}

fn target(p: *const Printer, t: source.TargetSrc) PrintError![]const u8 {
    return switch (t) {
        .model => |m| p.quoted(m),
        .kind => |k| @tagName(k),
    };
}

/// A merge rule's node `at` in infix, each operation in parentheses so
/// the text reads back to the same postfix program.
fn expression(p: *const Printer, out: *std.ArrayList(u8), program: []const source.MergeNodeSrc, at: u8) PrintError!void {
    std.debug.assert(at < program.len);
    const n = program[at];
    std.debug.assert(n.op.arity() == 0 or n.lhs < at);
    const a = p.arena;
    switch (n.op) {
        .number => try out.appendSlice(a, try p.number(n.value)),
        .param => try out.appendSlice(a, n.name),
        .count => try out.appendSlice(a, "count()"),
        .neg => {
            try out.appendSlice(a, "(-");
            try expression(p, out, program, n.lhs);
            try out.append(a, ')');
        },
        .sqrt, .sum, .smallest, .largest => {
            try out.print(a, "{s}(", .{n.op.word()});
            try expression(p, out, program, n.lhs);
            try out.append(a, ')');
        },
        .add, .sub, .mul, .div => {
            try out.append(a, '(');
            try expression(p, out, program, n.lhs);
            try out.print(a, " {s} ", .{n.op.word()});
            try expression(p, out, program, n.rhs);
            try out.append(a, ')');
        },
    }
}

/// The cold models and edits: `pex_fill`, `pex_tsv`, `pex_substrate` and
/// its junction, contact, doping and trench lines, the process effects, `fill`, `widen`, `report`, `pex_device`, `extraction`,
/// in Rust's order.
fn models(p: *const Printer, out: *std.ArrayList(u8)) PrintError!void {
    const d = p.source;
    const a = p.arena;
    for (d.pex_models.fill.items) |f| try out.print(a, "pex_fill {s} {s}{s}\n", .{ f.layer, f.treatment.word(), if (f.virtual) " virtual" else "" });
    for (d.pex_models.tsv.items) |t| {
        try out.print(a, "pex_tsv {s} length {s}nm liner {s}nm liner_k {s}", .{ t.layer, try p.number(t.length_nm), try p.number(t.liner_nm), try p.number(t.liner_k) });
        if (t.resistivity_ohm_um) |rho| try out.print(a, " resistivity {s}ohm·um", .{try p.number(rho)});
        if (t.depletion) |dep| try out.print(a, " doping {s} substrate {t} bias {s}mV", .{ try p.number(dep.doping_per_cm3), dep.substrate, try p.number(dep.bias_mv) });
        if (t.coupling_reach_nm) |reach| try out.print(a, " coupling_reach {s}nm", .{try p.number(reach)});
        try out.append(a, '\n');
    }
    if (d.pex_models.substrate) |s| {
        const layers = try a.alloc([]const u8, s.layers.len);
        for (s.layers, layers) |l, *text| text.* = try std.fmt.allocPrint(a, "({s}nm, {s})", .{ try p.number(l[0]), try p.number(l[1]) });
        try out.print(a, "pex_substrate ports [{s}] backside {s} profile [{s}]\n", .{ try std.mem.join(a, ", ", s.ports), if (s.grounded) "grounded" else "floating", try std.mem.join(a, ", ", layers) });
    }
    for (d.pex_models.junctions.items) |j| try out.print(a, "pex_junction {s} depth {s}nm area {s}aF/um2 sidewall {s}aF/um grading {s} potential {s}mV bias {s}mV\n", .{ j.layer, try p.number(j.depth_nm), try p.number(j.area_af_um2), try p.number(j.sidewall_af_um), try p.number(j.grading), try p.number(j.potential_mv), try p.number(j.bias_mv) });
    for (d.pex_models.contacts.items) |k| try out.print(a, "pex_contact {s} resistivity {s}\n", .{ k.layer, try p.number(k.ohm_um2) });
    for (d.pex_models.regions.items) |r| {
        if (std.math.isInf(r.ohm_cm)) {
            try out.print(a, "pex_trench {s} depth {s}nm\n", .{ r.layer, try p.number(r.depth_nm) });
        } else try out.print(a, "pex_doping {s} depth {s}nm resistivity {s}\n", .{ r.layer, try p.number(r.depth_nm), try p.number(r.ohm_cm) });
    }
    try print_process.effects(p, &d.pex_models, out);
    for (d.edits.fill.items) |f| try print_fill.fill(p, f, out);
    for (d.edits.widen.items) |w| try out.print(a, "widen {s} net {s} by {s}\n", .{ w.layer, try p.quoted(w.net), try p.dbu(w.by) });
    for (d.reports.p2p.items) |r| {
        const points = try a.alloc([]const u8, r.points.len);
        for (r.points, points) |pt, *text| text.* = try std.fmt.allocPrint(a, "({s}, {s})", .{ try p.dbu(pt[0]), try p.dbu(pt[1]) });
        try out.print(a, "report p2p {s} at [{s}]{s}\n", .{ try p.quoted(r.net), try std.mem.join(a, ", ", points), if (r.transfer) " transfer" else "" });
    }
    for (d.reports.coupling.items) |c| try out.print(a, "report coupling {s} {s}\n", .{ try p.quoted(c.a), try p.quoted(c.b) });
    if (d.reports.cluster) |reach| try out.print(a, "report cluster {s}\n", .{try p.dbu(reach)});
    for (d.reports.path.items) |r| {
        try out.print(a, "report path {s}", .{r.rule});
        if (r.pitch > 0) try out.print(a, " heatmap {s}", .{try p.dbu(r.pitch)});
        try out.append(a, '\n');
    }
    for (d.pex_models.device.items) |dev| {
        try out.print(a, "pex_device {s}", .{try p.quoted(dev.model)});
        const caps = dev.gate_contact_af_um != 0.0 or dev.gate_diffusion_af_um != 0.0 or !(dev.lde or dev.gate_sheet_ohm > 0.0 or dev.trench_contact_ohm_um > 0.0);
        if (caps) try out.print(a, " gate_contact_cap {s}aF/um gate_diffusion_cap {s}aF/um", .{ try p.number(dev.gate_contact_af_um), try p.number(dev.gate_diffusion_af_um) });
        if (dev.lde) try out.appendSlice(a, " lde");
        if (dev.gate_sheet_ohm > 0.0) try out.print(a, " gate_sheet {s}ohm", .{try p.number(dev.gate_sheet_ohm)});
        if (dev.trench_contact_ohm_um > 0.0) try out.print(a, " trench_contact {s}ohm·um", .{try p.number(dev.trench_contact_ohm_um)});
        try out.append(a, '\n');
    }
    if (d.resistance.model != .region) {
        const r = d.resistance;
        try out.print(a, "resistance {t} cell {s}", .{ r.model, try p.dbu(r.cell) });
        if (r.plate_ratio) |ratio| try out.print(a, " plate {s}", .{try p.number(ratio)});
        if (r.mesh_nets.len > 0) try out.appendSlice(a, " nets");
        for (r.mesh_nets) |n| try out.print(a, " {s}", .{try p.quoted(n)});
        try out.append(a, '\n');
    }
    if (d.extraction) |e| {
        try out.print(a, "extraction {s}", .{@tagName(e.kind)});
        if (e.coupling_threshold_af != 0.0) try out.print(a, " coupling_threshold {s}aF", .{try p.number(e.coupling_threshold_af)});
        if (e.coupling_halo) |h| try out.print(a, " coupling_halo {s}", .{try p.number(h)});
        try out.append(a, '\n');
    }
    const r = d.pex_models.reduction;
    if (r.coupling_ratio != 0.0) try out.print(a, "pex_reduce coupling_ratio {s}\n", .{try p.number(r.coupling_ratio)});
    if (r.r_only) try out.appendSlice(a, "pex_reduce r_only\n");
    if (r.series_max_ohm) |max| {
        if (std.math.isInf(max)) try out.appendSlice(a, "pex_reduce series\n") else try out.print(a, "pex_reduce series max_resistance {s}ohm\n", .{try p.number(max)});
    }
    if (r.ticer_fs) |fs| try out.print(a, "pex_reduce ticer {s}fs\n", .{try p.number(fs)});
    if (r.pi) try out.appendSlice(a, "pex_reduce pi\n");
    const s = d.pex_models.select;
    if (s.nets.items.len != 0) {
        try out.appendSlice(a, "pex_select nets");
        for (s.nets.items) |n| try out.print(a, " {s}", .{try p.quoted(n)});
        try out.append(a, '\n');
    }
    if (s.active) try out.appendSlice(a, "pex_select active\n");
    for (d.pex_models.exclude.items) |l| try out.print(a, "pex_exclude {s}\n", .{l});
    if (d.pex_models.partial) try out.appendSlice(a, "pex_partial\n");
    const patterns = &d.pex_models.patterns;
    if (patterns.provenance) |v| try out.print(a, "pex_patterns stack {s} solver {s} mesh {s} error {s}\n", .{ try p.quoted(v.stack), try p.quoted(v.solver), try p.quoted(v.mesh), try p.number(v.error_bound) });
    for (patterns.layer.items) |row| try out.print(a, "pex_pattern {s} width {s}nm area_cap {s}aF/um2 fringe_cap {s}aF/um corner {s}aF\n", .{ row.layer, try p.number(row.width_nm), try p.number(row.area_af_um2), try p.number(row.fringe_af_um), try p.number(row.corner_af) });
    for (patterns.spacing.items) |row| try out.print(a, "pex_pattern {s} spacing {s}nm coupling {s}aF/um fringe_cap {s}aF/um\n", .{ row.layer, try p.number(row.spacing_nm), try p.number(row.coupling_af_um), try p.number(row.fringe_af_um) });
    for (patterns.pair.items) |row| try out.print(a, "pex_pattern {s} over {s} area_cap {s}aF/um2 fringe_down {s}aF/um fringe_up {s}aF/um fringe_under {s}aF/um corner {s}aF corner_upper {s}aF corner_lower {s}aF\n", .{ row.upper, row.lower, try p.number(row.area_af_um2), try p.number(row.down_af_um), try p.number(row.up_af_um), try p.number(row.under_af_um), try p.number(row.corner_af), try p.number(row.corner_upper_af), try p.number(row.corner_lower_af) });
    const field = &d.pex_models.field;
    if (field.nets.items.len != 0) {
        try out.appendSlice(a, "pex_field nets");
        for (field.nets.items) |n| try out.print(a, " {s}", .{try p.quoted(n)});
        try out.append(a, '\n');
    }
    if (field.layers.items.len != 0) try out.print(a, "pex_field layers [{s}]\n", .{try std.mem.join(a, ", ", field.layers.items)});
    if (field.uncovered) try out.appendSlice(a, "pex_field uncovered\n");
    for (d.pex_models.scale.items) |row| {
        try out.appendSlice(a, "pex_scale");
        // A line of factors of 1 changes nothing; it prints as one.
        if (std.mem.allEqual(f64, &row.factors, 1.0)) try out.appendSlice(a, " resistance 1");
        for (tables.ScaleRow.keys, row.factors) |k, f| if (f != 1.0) try out.print(a, " {s} {s}", .{ k, try p.number(f) });
        if (row.nets.len != 0) try out.appendSlice(a, " nets");
        for (row.nets) |n| try out.print(a, " {s}", .{try p.quoted(n)});
        try out.append(a, '\n');
    }
}
