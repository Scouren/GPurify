//! The deck dump (`gpurify deck <deck> --format json`): a compiled deck →
//! its tables and the deck query layer's answers as one JSON document, so
//! a layout generator reads GPurify's one parse of the deck and never the
//! deck language. In: a `CompiledDeck` compiled on a 1 nm grid and its
//! string table. Out: the document below. No spec clause: the format is
//! GPurify's own, versioned by `format`.
//!
//! Units. Lengths are integer nm (`_nm`), areas integer nm² (`_nm2`): the
//! deck is compiled on a 1 nm grid, so they are exact. Every other number
//! is in the unit its key's suffix names, or, in a rule parameter, its
//! `unit` field: the engine unit of its dimension (`mV`, `uA`, `A/m`,
//! `ohm`, `K`, `eV`, `W/mK`, `h`, `V/um`, `MHz`, `aF`, `nH`, `aF/um2`,
//! `aF/um`, `1/K`, `1/K2`, `deg`), SI for the mismatch coefficients
//! (`V*m`, `m`, `V/m`), and `1` for a fraction (0..1, `%` already divided),
//! a ratio or a count. A number is its shortest round-trip decimal. `null`
//! is "the deck states none", never 0. Ids are `LayerId`s: indexes into
//! `layers`. Every array is in the deck's own order (layers in id order),
//! so the bytes are a function of the deck text alone.
//!
//! The document, keys in this order; a top-level array has one element
//! per line:
//! - `format`: `"gpurify-deck/1"`. A consumer pins it: a key's meaning
//!   changes only with it.
//! - `deck`: the deck's name or path as given. `grid_nm`: its `grid`
//!   statement (`null` without one).
//! - `layers`: one per id, drawn ones first (ascending by name), then
//!   derived ones in declaration order, including the hidden layers a
//!   nested or inline expression makes (`x#1`, `<rule>@k`). `id`, `name`,
//!   and either `gds: [layer, datatype]` or `derived: {op, operands,
//!   ...}`: `op` as the deck spells it (`and`, `sized`, `not_interacting`,
//!   ...), `operands` the ids it reads (receiver first), and its
//!   parameters: `sized` `dx_nm`, `dy_nm`; `gaps` `below_nm` (exclusive);
//!   `corners` `reach_nm`; `with_area` `min_nm2`,
//!   `max_nm2`; `with_length`, `with_bbox_max|min` `min_nm`, `max_nm`
//!   (inclusive, `null` open); `with_holes` `min_holes`, `max_holes`
//!   (likewise); `with_width` `min_2w2_nm2`, `max_2w2_nm2`
//!   (inclusive bounds on 2·w·|w|, as stored); `with_rect|without_rect`
//!   `w_nm`, `h_nm`; `extended` `begin_nm`, `end_nm`, `out_nm`, `in_nm`;
//!   `with_text|without_text` `text`; `in_cells|not_in_cells` `cells`;
//!   `lele`, `sadp_mask`, `track_mask`, `track_cuts` as decompose.zig says.
//! - `rules`: `id`; `kind`, the engine kind (`min_width`, unique per check);
//!   `keyword`, the deck's spelling (`width`); `domain`, `drc` or `erc`
//!   (LVS and PEX are configured by `lvs` and `pex`, not rules);
//!   `severity`, `error` or `warning`; `layers`, ids in the order the
//!   engine kind takes them (an enclosure: outer, inner); `params`, each
//!   `{name, ...}` with the engine's parameter name (the comparison's
//!   value is `limit`) and one of: `value` + `unit` (a number; a length
//!   list's `none` is `value: null`), `value` (a boolean flag), `word` (a
//!   keyword: `same`/`different`, a corner kind), `layer` (an id),
//!   `model` (a device model) or `name` (a quoted non-model name). A list
//!   is one entry per element, in order; a parameter written `none` is
//!   absent. A `measure` rule also has `measure`, its source and its
//!   expressions as trees (program.zig).
//! - `recipes`: one per `recipe` statement, in the deck's order: `name`
//!   and `rules`, the rule ids it holds in deck order.
//! - `connectivity`: `conductors`, `vias` (`cut`, `connects: [a, b]`),
//!   `soft_vias` (`cut`, `connects: [upper, lower]`; only when the deck
//!   states one), `touch_within_layer`, `global`, `sheet_unstated` (the
//!   conductors of a `pex … sheet unstated` line; only when the deck has
//!   one), `labels` (`layer`, `names`).
//! - `devices`: `kind` (`mos`, `bjt`, `resistor`, `capacitor`, `diode`,
//!   `inductor`), `model`, `marker`, `terminals` (mos gate, source, drain
//!   [, bulk]; bjt base, emitter, collector [, bulk]; two-pin kinds pin 0,
//!   pin 1), `fins`, `measure` (`box`, `edges`, `path`, `plate`, `emitters`
//!   or `spiral`), then the stated values `sheet_ohm_sq`,
//!   `area_cap_af_um2`, `fringe_cap_af_um`, `inductance_nh`,
//!   `on_gate_min_mv`, `on_gate_max_mv`, `corner_squares`, `vth_mv`,
//!   `body_gamma` (sqrt(V)), `body_phi_mv`, `fin_width`, `fin_pitch` (grid
//!   units).
//! - `matching`: `model`, `basis` (`pair` or `single`), and `coefficients`
//!   as stated: `avt_v_m`, `abeta_m`, `ar_m`, `svt_v_per_m`, `ka_m`.
//! - `lvs`: every `lvs` control, under its `LvsControls` field name;
//!   models and names as strings, `tolerance` rows' `absolute` with its
//!   `absolute_unit` (as stated), `range` bounds as `{value, unit}`,
//!   `max_res_ohm`, `min_caps_af`, `lde` `max_nm` and `well`
//!   (`{layer, scref_nm}`), `netlist_scale_nm` and
//!   `netlist_scale_all`.
//! - `pex`: `temperature_k`, `nominal_k`; `extraction` (`kind`,
//!   `coupling_threshold_af`, `coupling_halo`, a ratio); `resistance`
//!   (`model`, `cell_nm`, `plate_ratio`, `mesh_nets`); `stack`, one row
//!   per layer with a `pex` line: `layer`, `thickness_nm`, `height_nm`,
//!   `sheet_ohm_sq` (at the operating temperature), `dielectric_k`,
//!   `area_cap_af_um2`, `fringe_cap_af_um`, then `sheet_nominal_ohm_sq`,
//!   `tc1_per_k`, `tc2_per_k2` (`null` without a `temperature`);
//!   `corners`, each `name` and its whole `stack` in the same rows less the
//!   last three.
//! - `answers`: answers.zig. `layers`, one per id: `layer`,
//!   `min_width_nm` (`minWidth`), `min_area_nm2`, `min_enclosed_area_nm2`,
//!   `min_step_nm`, `max_aspect_ratio`, `max_total_area_nm2`,
//!   `allowed_widths_nm`, `allowed_widths_from_nm`, `cut_classes_nm`
//!   (`[short, long]`), `spacing_nm` (`requiredSpacing` at the two
//!   queries `spacingQueries` names: `min_width`, `strictest`; of a cut
//!   with bar rules of its own, `min_width_nm` and this are its squares'),
//!   `cut_spacing_nm`, `cut_spacing_center_nm`, `max_via_stack`,
//!   `via_array_spacing` (`{cuts, spacing_nm}` at one past each threshold),
//!   `cut_class_spacing` (`short_nm`, `long_nm`, `space_nm` as
//!   `CutClassTable` stores them), `density` (`rule`, `window_nm: [side,
//!   step]` or `null` for the whole die, `limit`, `sense`), `antenna`
//!   (`rule`, `gate`, `max_ratio`, `sidewall_nm`, `null` for area,
//!   `diode`), `em` (`rule`, `max_density_a_per_m`,
//!   `max_current_per_cut_ua`), `unanswered` (the ids of the rules that
//!   constrain the layer, or a layer derived from it, and that no answer
//!   about it reflects: unanswered.zig). `enclosures`, one per (inner, outer) pair an
//!   enclosure rule names, and per (layer, outer) where its inner is that
//!   layer less a marker: `all_sides_nm`, `opposite_nm`,
//!   `noncoincident_nm`, `at_most_nm`, `full_width`. `projection_spacing`
//!   (`a`, `b`, `spacing_nm`), `contains` (`outer`, `inner`, `min`, `max`),
//!   `minimum_cuts` (`cut`, `wide`, `wire_width_nm` one past the rule's
//!   width, `cuts`). `models`, each device model: `model`,
//!   `gate_oxide_mv`, `drain_source_mv` (`fetLimits`), `matching` (the
//!   pair coefficients `matching` answers, or `null`).
//!
//! Not written: stages, waivers, the boundary layer, ignored stream pairs,
//! `unwritten` lines, the `pex_*` models, layout edits, reports, the `layout` controls and the
//! `derived_supply` statements.
//!
//! Contents:
//! - `pub const format = "gpurify-deck/1"`
//! - `pub const Error` (answers.zig)
//! - `pub fn writeDeck(w: *std.Io.Writer, scratch: Allocator, cd: *const CompiledDeck, strings: *const StrTable, name: []const u8) Error!void`
//! - `pub fn unrepresented(cd: *const CompiledDeck) ?[]const u8`

const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const assert = std.debug.assert;
const geom = @import("geom");
const LayerId = geom.LayerId;
const StrId = geom.StrId;
const StrTable = geom.StrTable;
const ingest_deck = @import("ingest").deck;
const kinds = ingest_deck.kinds;
const Dim = kinds.Dim;
const Param = kinds.Param;
const ProcessStack = ingest_deck.ProcessStack;
const check = @import("check");
const CompiledDeck = check.deck.CompiledDeck;
const writeString = @import("../json.zig").writeString;
const answers = @import("answers.zig");
const units = @import("units.zig");
const program = @import("program.zig");
const dimOf = units.dimOf;
const unitOf = units.unitOf;
const number = answers.number;
const optNumber = answers.optNumber;
const optInt = answers.optInt;
const ids = answers.ids;
const item = answers.item;
const close = answers.close;

/// The format version every dump starts with.
pub const format = "gpurify-deck/1";

pub const Error = answers.Error;

/// The statement of `cd` the dump has no place for, as a phrase for the
/// refusal ("a `pattern` statement"), or null. `writeDeck` refuses a deck
/// that has one.
pub fn unrepresented(cd: *const CompiledDeck) ?[]const u8 {
    const d = &cd.deck;
    if (d.hierarchy.count() > 0) return "a `hierarchy` control";
    if (d.patterns.count() > 0) return "a `pattern` statement";
    return null;
}

/// Writes `cd` as the deck dump, `name` as its `deck`. `scratch` holds
/// the answers' query lists until return. Asserts `cd.grid` is 1 nm and
/// `name` is not empty.
/// `Unrepresentable`: a non-finite value, a rule parameter whose unit
/// the kind table does not state, a `measure` expression nested too deep
/// (program.zig), or a statement `unrepresented` names (the format has no
/// place for any of them); the output so far is partial.
pub fn writeDeck(w: *Writer, scratch: Allocator, cd: *const CompiledDeck, strings: *const StrTable, name: []const u8) Error!void {
    assert(cd.grid.dbu_per_um == 1000);
    assert(name.len > 0);
    const d = &cd.deck;
    if (unrepresented(cd) != null) return error.Unrepresentable;
    try w.print("{{\"format\":\"{s}\",\"deck\":", .{format});
    try writeString(w, name);
    try w.writeAll(",\"grid_nm\":");
    try optNumber(w, d.grid_nm);
    try w.writeAll(",\n\"layers\":[");
    try layers(w, cd, strings);
    try w.writeAll(",\n\"rules\":[");
    try rules(w, cd, strings);
    try w.writeAll(",\n\"recipes\":[");
    try recipes(w, cd, strings);
    try w.writeAll(",\n\"connectivity\":");
    try connectivity(w, cd);
    try w.writeAll(",\n\"devices\":[");
    try devices(w, cd, strings);
    try w.writeAll(",\n\"matching\":[");
    for (d.matching, 0..) |row, i| {
        try item(w, i);
        try w.writeAll("{\"model\":");
        try writeString(w, strings.resolve(row.model));
        try w.print(",\"basis\":\"{t}\",\"coefficients\":", .{row.basis});
        try answers.matchingObject(w, row.stated);
        try w.writeByte('}');
    }
    try close(w, d.matching.len);
    try w.writeAll(",\n\"lvs\":");
    try lvs(w, cd, strings);
    try w.writeAll(",\n\"pex\":");
    try pex(w, cd, strings);
    try w.writeAll(",\n\"answers\":");
    try answers.writeAnswers(w, scratch, cd, strings);
    try w.writeAll("}\n");
}

// ---- private ----

fn layers(w: *Writer, cd: *const CompiledDeck, strings: *const StrTable) Error!void {
    const t = &cd.deck.layers;
    for (0..t.len()) |i| {
        const id: LayerId = @fromBackingInt(@as(u16, @intCast(i)));
        try item(w, i);
        try w.print("{{\"id\":{d},\"name\":", .{i});
        try writeString(w, strings.resolve(t.name(id)));
        const op = t.op(id) orelse {
            const s = t.streamOf(id);
            try w.print(",\"gds\":[{d},{d}]}}", .{ s[0], s[1] });
            continue;
        };
        try w.print(",\"derived\":{{\"op\":\"{s}\",\"operands\":", .{opWord(op)});
        try ids(w, t.operands(id));
        switch (op) {
            .@"and", .@"or", .not, .interacting, .inside, .outside, .overlapping, .covering, .holes, .extents, .extent, .rectangles, .edges, .part, .oriented, .texts_outside, .nets_touching, .supply_nets => {},
            .touching => |n| try range(w, "shapes", n.lo, if (n.hi == std.math.maxInt(u32)) std.math.maxInt(i128) else n.hi),
            .sized => |s| try w.print(",\"dx_nm\":{d},\"dy_nm\":{d}", .{ s.dx, s.dy }),
            .gaps => |d| try w.print(",\"below_nm\":{d}", .{d}),
            .corners => |d| try w.print(",\"reach_nm\":{d}", .{d}),
            .with_area => |r| try range(w, "nm2", r.lo, r.hi),
            .with_width => |r| try range(w, "2w2_nm2", r.lo, r.hi),
            .with_length => |r| try range(w, "nm", r.lo, r.hi),
            .with_bbox => |b| try range(w, "nm", b.lo, b.hi),
            .with_holes => |r| try range(w, "holes", r.lo, r.hi),
            .with_rect => |r| try w.print(",\"w_nm\":{d},\"h_nm\":{d}", .{ r.w, r.h }),
            .extended => |e| try w.print(",\"begin_nm\":{d},\"end_nm\":{d},\"out_nm\":{d},\"in_nm\":{d}", .{ e.begin, e.end, e.outside, e.inside }),
            .with_text => |x| {
                try w.writeAll(",\"text\":");
                try writeString(w, t.text(x.text));
                if (x.any_case) try w.writeAll(",\"any_case\":true");
            },
            .in_cells, .placements => {
                try w.writeAll(",\"cells\":");
                try strs(w, t.cellSelection(op));
            },
            .nets => {
                try w.writeAll(",\"nets\":");
                try strs(w, t.netPatterns(op));
            },
            .decompose => |m| try @import("decompose.zig").writeDecompose(w, m),
        }
        try w.writeAll("}}");
    }
    try close(w, t.len());
}

/// A derived operation as the deck spells it (ingest deck/print/layers.zig `expr`).
fn opWord(op: ingest_deck.DerivedOp) []const u8 {
    return switch (op) {
        .covering => |keep| if (keep) "covering" else "not_covering",
        .interacting => |keep| if (keep) "interacting" else "not_interacting",
        .touching => |t| if (t.keep) "interacting" else "not_interacting",
        .part => |inside| if (inside) "inside_part" else "outside_part",
        .rectangles => |x| if (x.keep) (if (x.square) "squares" else "rectangles") else (if (x.square) "non_squares" else "non_rectangles"),
        .oriented => |vertical| if (vertical) "vertical" else "horizontal",
        .with_bbox => |b| if (b.longer) "with_bbox_max" else "with_bbox_min",
        .with_rect => |r| if (r.keep) "with_rect" else "without_rect",
        .with_text => |x| if (x.keep) "with_text" else "without_text",
        .in_cells => |c| if (c.keep) "in_cells" else "not_in_cells",
        .nets => |c| if (c.keep) "nets" else "not_nets",
        .nets_touching => |keep| if (keep) "nets_touching" else "nets_not_touching",
        .supply_nets => |keep| if (keep) "supply_nets" else "signal_nets",
        .decompose => |m| m.word(),
        .@"and", .@"or", .not, .sized, .gaps, .inside, .outside, .overlapping, .holes, .extents, .corners, .extent, .placements, .with_area, .with_width, .edges, .with_holes, .with_length, .texts_outside, .extended => @tagName(op),
    };
}

/// `min_<unit>` and `max_<unit>`, each `null` at its `i128` extreme.
fn range(w: *Writer, comptime unit: []const u8, lo: i128, hi: i128) Writer.Error!void {
    try w.writeAll(",\"min_" ++ unit ++ "\":");
    try optInt(w, if (lo == std.math.minInt(i128)) null else lo);
    try w.writeAll(",\"max_" ++ unit ++ "\":");
    try optInt(w, if (hi == std.math.maxInt(i128)) null else hi);
}

fn rules(w: *Writer, cd: *const CompiledDeck, strings: *const StrTable) Error!void {
    const t = cd.deck.rules;
    const warning = strings.get("warning");
    for (t.spec, 0..) |spec, i| {
        const kind = strings.resolve(spec.kind);
        const severity = if (warning) |id| (if (t.findParam(spec, id)) |v| v == .flag and v.flag else false) else false;
        try item(w, i);
        try w.writeAll("{\"id\":");
        try writeString(w, strings.resolve(spec.id));
        try w.writeAll(",\"kind\":");
        try writeString(w, kind);
        try w.writeAll(",\"keyword\":");
        const id = strings.resolve(spec.id);
        const measured = std.mem.eql(u8, kind, "measure");
        try writeString(w, if (measured) kind else keyword(kind) orelse return error.Unrepresentable);
        try w.print(",\"domain\":\"{s}\",\"severity\":\"{s}\",\"layers\":", .{
            if (if (measured) !program.isErc(&cd.deck.measures, id) else check.drc.kinds.byName(kind) != null) "drc" else "erc",
            if (severity) "warning" else "error",
        });
        try ids(w, t.layersOf(spec));
        try w.writeAll(",\"params\":[");
        for (t.paramsOf(spec), 0..) |p, k| {
            if (k > 0) try w.writeByte(',');
            try param(w, strings, kind, p);
        }
        try w.writeByte(']');
        if (measured) {
            try w.writeAll(",\"measure\":");
            try program.writeProgram(w, &cd.deck.measures, id);
        }
        try w.writeByte('}');
    }
    try close(w, t.spec.len);
}

fn recipes(w: *Writer, cd: *const CompiledDeck, strings: *const StrTable) Error!void {
    const t = &cd.deck.recipes;
    assert(t.start.len == t.len() + 1);
    for (0..t.len()) |i| {
        try item(w, i);
        try w.writeAll("{\"name\":");
        try writeString(w, strings.resolve(t.name[i]));
        try w.writeAll(",\"rules\":[");
        for (t.rules[t.start[i]..t.start[i + 1]], 0..) |rule, k| {
            if (k > 0) try w.writeByte(',');
            try writeString(w, strings.resolve(rule));
        }
        try w.writeAll("]}");
    }
    try close(w, t.len());
}

/// The deck spelling of engine kind `kind`: its first kind-table row's.
fn keyword(kind: []const u8) ?[]const u8 {
    for (kinds.kinds) |k| if (std.mem.eql(u8, k.engine, kind)) return k.name;
    return null;
}

/// One parameter, typed by its `ParamValue` tag and, for a number, the
/// dimension the kind table gives its name.
fn param(w: *Writer, strings: *const StrTable, kind: []const u8, p: ingest_deck.NamedValue) Error!void {
    const name = strings.resolve(p.name);
    try w.writeAll("{\"name\":");
    try writeString(w, name);
    const dim = dimOf(kind, name);
    switch (p.value) {
        .length => |v| try w.print(",\"value\":{d},\"unit\":\"nm\"", .{v}),
        .area => |v| try w.print(",\"value\":{d},\"unit\":\"nm2\"", .{v}),
        .layer => |l| try w.print(",\"layer\":{d}", .{@backingInt(l)}),
        .model => |m| {
            try w.writeAll(if (dim != null and dim.? == .names) ",\"name\":" else ",\"model\":");
            try writeString(w, strings.resolve(m));
        },
        .flag => |on| if (dim != null and dim.? == .nets) {
            try w.print(",\"word\":\"{s}\"", .{if (on) "same" else "different"});
        } else if (dim != null and dim.? == .opt_length_list and !on) {
            try w.writeAll(",\"value\":null,\"unit\":\"nm\"");
        } else try w.print(",\"value\":{}", .{on}),
        .count => |n| switch (dim orelse return error.Unrepresentable) {
            .word => |words| {
                if (n >= words.len) return error.Unrepresentable;
                try w.print(",\"word\":\"{s}\"", .{words[n]});
            },
            .angle, .angle_list => try w.print(",\"value\":{d},\"unit\":\"deg\"", .{n}),
            else => try w.print(",\"value\":{d},\"unit\":\"1\"", .{n}), // else: a count
        },
        .ratio => |v| {
            try w.writeAll(",\"value\":");
            try number(w, v);
            try w.print(",\"unit\":\"{s}\"", .{unitOf(dim orelse return error.Unrepresentable) orelse return error.Unrepresentable});
        },
    }
    try w.writeByte('}');
}

fn connectivity(w: *Writer, cd: *const CompiledDeck) Writer.Error!void {
    const c = cd.deck.connectivity;
    try w.writeAll("{\"conductors\":");
    try ids(w, c.conductors);
    try w.writeAll(",\"vias\":[");
    for (c.via_cut, c.via_connects, 0..) |cut, joins, i| {
        try w.print("{s}{{\"cut\":{d},\"connects\":", .{ if (i > 0) "," else "", @backingInt(cut) });
        try ids(w, &joins);
        try w.writeByte('}');
    }
    try w.writeByte(']');
    // Only a deck stating one: every other deck's export keeps its bytes.
    if (c.soft_cut.len > 0) {
        try w.writeAll(",\"soft_vias\":[");
        for (c.soft_cut, c.soft_connects, 0..) |cut, joins, i| {
            try w.print("{s}{{\"cut\":{d},\"connects\":", .{ if (i > 0) "," else "", @backingInt(cut) });
            try ids(w, &joins);
            try w.writeByte('}');
        }
        try w.writeByte(']');
    }
    try w.print(",\"touch_within_layer\":{},\"global\":", .{c.intra_layer_touch});
    try ids(w, c.global);
    if (c.unstated.len > 0) {
        try w.writeAll(",\"sheet_unstated\":");
        try ids(w, c.unstated);
    }
    try w.writeAll(",\"labels\":[");
    for (c.label_layer, c.label_names, 0..) |l, n, i| {
        try w.print("{s}{{\"layer\":{d},\"names\":{d}}}", .{ if (i > 0) "," else "", @backingInt(l), @backingInt(n) });
    }
    try w.writeAll("]}");
}

fn devices(w: *Writer, cd: *const CompiledDeck, strings: *const StrTable) Error!void {
    const t = cd.deck.devices;
    for (t.kind, t.marker, t.model, 0..) |kind, marker, model, i| {
        try item(w, i);
        try w.print("{{\"kind\":\"{t}\",\"model\":", .{kind});
        try writeString(w, strings.resolve(model));
        try w.print(",\"marker\":{d},\"terminals\":", .{@backingInt(marker)});
        try ids(w, t.terminal[t.terminal_start[i]..t.terminal_start[i + 1]]);
        try w.writeAll(",\"fins\":");
        const fins: ?LayerId = if (i < t.fins.len) t.fins[i] else null;
        try optInt(w, if (fins) |f| @backingInt(f) else null);
        try w.print(",\"measure\":\"{t}\",\"subckt\":{}", .{ if (i < t.measure.len) t.measure[i] else .box, t.calls(model) });
        const v: ingest_deck.DeviceValue = if (i < t.value.len) t.value[i] else .{};
        try w.writeAll(",\"sheet_ohm_sq\":");
        try optNumber(w, v.sheet_ohm_sq);
        try w.writeAll(",\"area_cap_af_um2\":");
        try optNumber(w, v.area_cap_af_um2);
        try w.writeAll(",\"fringe_cap_af_um\":");
        try optNumber(w, v.fringe_cap_af_um);
        try w.writeAll(",\"inductance_nh\":");
        try optNumber(w, v.inductance_nh);
        try w.writeAll(",\"on_gate_min_mv\":");
        try optNumber(w, v.on_gate_min_mv);
        try w.writeAll(",\"on_gate_max_mv\":");
        try optNumber(w, v.on_gate_max_mv);
        try w.writeAll(",\"corner_squares\":");
        try optNumber(w, v.corner_squares);
        try w.writeAll(",\"vth_mv\":");
        try optNumber(w, v.vth_mv);
        try w.writeAll(",\"body_gamma\":");
        try optNumber(w, v.body_gamma);
        try w.writeAll(",\"body_phi_mv\":");
        try optNumber(w, v.body_phi_mv);
        try w.writeAll(",\"fin_width\":");
        try optInt(w, v.fin_width);
        try w.writeAll(",\"fin_pitch\":");
        try optInt(w, v.fin_pitch);
        try w.writeByte('}');
    }
    try close(w, t.kind.len);
}

fn lvs(w: *Writer, cd: *const CompiledDeck, strings: *const StrTable) Error!void {
    const c = cd.deck.lvs;
    try w.writeAll("{\"default_tolerance\":");
    try optNumber(w, c.default_tolerance);
    try w.writeAll(",\"tolerance\":[");
    for (c.tolerance, 0..) |row, i| {
        if (i > 0) try w.writeByte(',');
        try modelParam(w, strings, row.model, row.param);
        try w.writeAll(",\"relative\":");
        try number(w, row.relative);
        try w.writeAll(",\"absolute\":");
        try number(w, row.stated);
        const unit = ingest_deck.absoluteUnit(strings.resolve(row.param)) orelse return error.Unrepresentable;
        try w.print(",\"absolute_unit\":\"{s}\"}}", .{if (unit.unit.len == 0) "1" else unit.unit});
    }
    try w.writeAll("],\"ignore_parameter\":[");
    for (c.ignore_parameter, 0..) |row, i| {
        if (i > 0) try w.writeByte(',');
        try modelParam(w, strings, row.model, row.param);
        try w.writeByte('}');
    }
    try w.writeAll("],\"asymmetric\":");
    try names(w, strings, c.asymmetric);
    try w.writeAll(",\"permute\":[");
    for (c.permute, 0..) |row, i| {
        try w.writeAll(if (i > 0) ",{\"model\":" else "{\"model\":");
        try writeString(w, strings.resolve(row.model));
        try w.print(",\"a\":{d},\"b\":{d}}}", .{ row.a, row.b });
    }
    try w.writeAll("],\"ignore\":");
    try names(w, strings, c.ignore);
    try w.writeAll(",\"ignore_shorted\":");
    try names(w, strings, c.ignore_shorted);
    try w.print(",\"ports_by_name\":{},\"range\":[", .{c.ports_by_name});
    for (c.range, 0..) |row, i| {
        if (i > 0) try w.writeByte(',');
        try modelParam(w, strings, row.model, row.param);
        try w.writeAll(",\"min\":");
        try limit(w, row.min);
        try w.writeAll(",\"max\":");
        try limit(w, row.max);
        try w.writeByte('}');
    }
    try w.print("],\"relaxed\":{},\"connect_implicit\":", .{c.relaxed});
    try strs(w, c.connect_implicit);
    try w.writeAll(",\"connect_explicit\":[");
    for (c.connect_explicit, 0..) |group, i| {
        if (i > 0) try w.writeByte(',');
        try names(w, strings, group);
    }
    try w.writeAll("],\"max_res_ohm\":");
    try optNumber(w, c.max_res);
    try w.writeAll(",\"min_caps_af\":");
    try optNumber(w, c.min_caps);
    try w.writeAll(",\"same_nets\":[");
    for (c.same_nets, 0..) |row, i| {
        try w.writeAll(if (i > 0) ",{\"layout\":" else "{\"layout\":");
        try writeString(w, strings.resolve(row.layout));
        try w.writeAll(",\"reference\":");
        try writeString(w, strings.resolve(row.reference));
        try w.writeByte('}');
    }
    try w.writeAll("],\"count\":[");
    for (c.count, 0..) |row, i| {
        try w.writeAll(if (i > 0) ",{\"model\":" else "{\"model\":");
        try writeString(w, strings.resolve(row.model));
        try w.writeAll(",\"min\":");
        try optInt(w, row.min);
        try w.writeAll(",\"max\":");
        try optInt(w, row.max);
        try w.writeByte('}');
    }
    try w.writeAll("],\"lde\":[");
    for (c.lde, 0..) |row, i| {
        try w.writeAll(if (i > 0) ",{\"model\":" else "{\"model\":");
        try writeString(w, strings.resolve(row.model));
        try w.writeAll(",\"od\":");
        try writeString(w, strings.resolve(row.od));
        try w.print(",\"max_nm\":{d},\"well\":", .{row.max});
        if (row.well) |well| {
            try w.writeAll("{\"layer\":");
            try writeString(w, strings.resolve(well.layer));
            try w.print(",\"scref_nm\":{d}}}", .{well.scref});
        } else try w.writeAll("null");
        try w.writeByte('}');
    }
    try w.print("],\"recognize_gates\":{},\"split_gates\":{},\"blackbox\":", .{ c.recognize_gates, c.split_gates });
    try strs(w, c.blackbox);
    try w.writeAll(",\"filter_unused\":[");
    for (c.filter_unused, 0..) |f, i| try w.print("{s}\"{s}\"", .{ if (i > 0) "," else "", f.name() });
    try w.writeAll("],\"supply\":");
    try names(w, strings, c.supply);
    try w.writeAll(",\"netlist_scale_nm\":");
    try optNumber(w, cd.deck.devices.netlist_scale_nm);
    try w.print(",\"netlist_scale_all\":{}}}", .{cd.deck.devices.netlist_scale_all});
}

/// Opens a row object with its `model` and `param`; the caller closes it.
fn modelParam(w: *Writer, strings: *const StrTable, model: StrId, p: StrId) Writer.Error!void {
    try w.writeAll("{\"model\":");
    try writeString(w, strings.resolve(model));
    try w.writeAll(",\"param\":");
    try writeString(w, strings.resolve(p));
}

fn limit(w: *Writer, bound: ?ingest_deck.LvsLimit) Writer.Error!void {
    const b = bound orelse return w.writeAll("null");
    switch (b) {
        .length => |v| try w.print("{{\"value\":{d},\"unit\":\"nm\"}}", .{v}),
        .area => |v| try w.print("{{\"value\":{d},\"unit\":\"nm2\"}}", .{v}),
        .count => |v| try w.print("{{\"value\":{d},\"unit\":\"1\"}}", .{v}),
    }
}

fn pex(w: *Writer, cd: *const CompiledDeck, strings: *const StrTable) Error!void {
    const d = &cd.deck;
    const law = d.temperature_law;
    try w.writeAll("{\"temperature_k\":");
    try optNumber(w, if (d.temperature) |t| t.raw else null);
    try w.writeAll(",\"nominal_k\":");
    try optNumber(w, if (law) |l| l.nominal_k else null);
    try w.print(",\"extraction\":{{\"kind\":\"{t}\",\"coupling_threshold_af\":", .{d.extraction.kind});
    try number(w, d.extraction.coupling_threshold_af);
    try w.writeAll(",\"coupling_halo\":");
    try optNumber(w, d.extraction.coupling_halo);
    try w.print("}},\"resistance\":{{\"model\":\"{t}\",\"cell_nm\":{d},\"plate_ratio\":", .{ d.resistance.model, d.resistance.cell });
    try optNumber(w, d.resistance.plate_ratio);
    try w.writeAll(",\"mesh_nets\":[");
    for (d.resistance.mesh_nets, 0..) |n, i| {
        if (i > 0) try w.writeAll(",");
        try writeString(w, n);
    }
    try w.writeAll("]},\"stack\":[");
    try stackRows(w, d.stack, law, .nominal);
    try w.writeAll("],\"corners\":[");
    for (d.corners, 0..) |corner, i| {
        try w.writeAll(if (i > 0) ",{\"name\":" else "{\"name\":");
        try writeString(w, strings.resolve(corner.name));
        try w.writeAll(",\"stack\":[");
        try stackRows(w, corner.stack, law, .corner);
        try w.writeAll("]}");
    }
    try w.writeAll("]}");
}

/// One row per layer whose thickness is stated (decompile.zig's `pex`
/// rows); a `.nominal` row also its sheet at the nominal temperature and
/// its coefficients, from `law`.
fn stackRows(w: *Writer, s: ProcessStack, law: ?ingest_deck.TemperatureLaw, row_kind: enum { nominal, corner }) Error!void {
    var written: usize = 0;
    for (s.thickness_nm, 0..) |thickness, at| {
        if (!(thickness > 0.0)) continue;
        if (written > 0) try w.writeByte(',');
        written += 1;
        try w.print("{{\"layer\":{d},\"thickness_nm\":", .{at});
        try number(w, thickness);
        try w.writeAll(",\"height_nm\":");
        try number(w, s.height_nm[at]);
        try w.writeAll(",\"sheet_ohm_sq\":");
        try number(w, s.sheet_res_ohm_sq[at]);
        try w.writeAll(",\"dielectric_k\":");
        try optNumber(w, if (s.dielectric_k[at] > 0.0) s.dielectric_k[at] else null);
        try w.writeAll(",\"area_cap_af_um2\":");
        try number(w, s.area_cap_af_um2[at]);
        try w.writeAll(",\"fringe_cap_af_um\":");
        try number(w, s.fringe_cap_af_um[at]);
        if (row_kind == .nominal) {
            const row = if (law) |l| for (l.rows) |r| {
                if (@backingInt(r.layer) == at) break r;
            } else null else null;
            try w.writeAll(",\"sheet_nominal_ohm_sq\":");
            try optNumber(w, if (row) |r| r.sheet_ohm_sq else null);
            try w.writeAll(",\"tc1_per_k\":");
            try optNumber(w, if (row) |r| r.tc1 else null);
            try w.writeAll(",\"tc2_per_k2\":");
            try optNumber(w, if (row) |r| r.tc2 else null);
        }
        try w.writeByte('}');
    }
}

fn names(w: *Writer, strings: *const StrTable, list: []const StrId) Writer.Error!void {
    try w.writeByte('[');
    for (list, 0..) |s, i| {
        if (i > 0) try w.writeByte(',');
        try writeString(w, strings.resolve(s));
    }
    try w.writeByte(']');
}

fn strs(w: *Writer, list: []const []const u8) Writer.Error!void {
    try w.writeByte('[');
    for (list, 0..) |s, i| {
        if (i > 0) try w.writeByte(',');
        try writeString(w, s);
    }
    try w.writeByte(']');
}

// ---- tests ----

test "a small deck dumps to the bytes worked out by hand from its text" {
    // Oracle: hand-worked from `small_deck` and the language
    // (docs/src/reference/deck/README.md, Units): drawn ids ascend by name
    // (met1 0, poly 1, via 2), the derived layer follows (3); lengths are nm on
    // the 1 nm grid (0.083 um2 is 83000 nm2, 700 um is 700000); 77% is 0.77,
    // 1.8 V is 1800 mV, 5 mV·um is 5e-9 V·m and 2% is 0.02; an enclosure's
    // engine layers are outer then inner; a parser row lists named params, then
    // the comparison's `limit`, then the kind's fixed flags, then `warning`.
    // The answers follow each query's definition: met1's narrowest width 140,
    // its one spacing 140 at either query, its density row a maximum; via in
    // met1 30 on all sides; nfet's oxide limit 1800 mV and its pair coefficient
    // as stated; the recipe `m1.*` holds the four m1 rules in deck order.
    // Each rule on a layer is one of its answers, so none is unanswered.
    // Every other answer is null or empty.
    const small_deck =
        \\grid 5nm
        \\layer met1 = gds(68, 20)
        \\layer poly = gds(66, 20)
        \\layer via = gds(68, 44)
        \\layer met1_big = met1.sized(10nm)
        \\rule m1.1 width(met1) >= 140nm
        \\rule m1.2 warning space(met1) >= 140nm
        \\rule m1.6 area(met1) >= 0.083um2
        \\rule m1.d density(met1; window: 700um, step: 70um) <= 77%
        \\rule via.e enclosure(via, met1) >= 30nm
        \\rule GOX gate_oxide(; models: ["nfet"], max: 1.8V)
        \\connect conductors [poly, met1]
        \\connect via via [poly, met1]
        \\device mos met1_big model "nfet" terminals [poly, met1, met1]
        \\matching "nfet" pair avt 5mV·um
        \\lvs tolerance default relative 2%
        \\lvs range "nfet" w >= 420nm
        \\pex met1 thickness 360nm height 1000nm sheet 0.125ohm dielectric 4 area_cap 25aF/um2 fringe_cap 40aF/um
        \\corner slow met1 sheet 0.15ohm
        \\recipe metal { m1.* }
        \\
    ;
    const testing = std.testing;
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var strings: StrTable = .empty;
    var diag: check.deck.compile.Diag = .{};
    const cd = try check.deck.compile.compile(arena, arena, small_deck, .{ .dbu_per_um = 1000 }, &strings, &diag);
    var out: Writer.Allocating = .init(arena);
    try writeDeck(&out.writer, arena, &cd, &strings, "t.deck");
    const none_layer =
        \\"min_width_nm":null,"min_area_nm2":null,"min_enclosed_area_nm2":null,"min_step_nm":null,"max_aspect_ratio":null,"max_total_area_nm2":null,"allowed_widths_nm":null,"allowed_widths_from_nm":null,"cut_classes_nm":null,"spacing_nm":{"min_width":null,"strictest":null},"cut_spacing_nm":null,"cut_spacing_center_nm":null,"max_via_stack":null,"via_array_spacing":[],"cut_class_spacing":null,"density":[],"antenna":[],"em":[],"unanswered":[]}
    ;
    const want =
        \\{"format":"gpurify-deck/1","deck":"t.deck","grid_nm":5,
        \\"layers":[
        \\{"id":0,"name":"met1","gds":[68,20]},
        \\{"id":1,"name":"poly","gds":[66,20]},
        \\{"id":2,"name":"via","gds":[68,44]},
        \\{"id":3,"name":"met1_big","derived":{"op":"sized","operands":[0],"dx_nm":10,"dy_nm":10}}
        \\],
        \\"rules":[
        \\{"id":"m1.1","kind":"min_width","keyword":"width","domain":"drc","severity":"error","layers":[0],"params":[{"name":"limit","value":140,"unit":"nm"}]},
        \\{"id":"m1.2","kind":"min_spacing","keyword":"space","domain":"drc","severity":"warning","layers":[0],"params":[{"name":"limit","value":140,"unit":"nm"},{"name":"warning","value":true}]},
        \\{"id":"m1.6","kind":"min_area","keyword":"area","domain":"drc","severity":"error","layers":[0],"params":[{"name":"limit","value":83000,"unit":"nm2"}]},
        \\{"id":"m1.d","kind":"density","keyword":"density","domain":"drc","severity":"error","layers":[0],"params":[{"name":"window","value":700000,"unit":"nm"},{"name":"step","value":70000,"unit":"nm"},{"name":"limit","value":0.77,"unit":"1"},{"name":"maximum","value":true}]},
        \\{"id":"via.e","kind":"min_enclosure","keyword":"enclosure","domain":"drc","severity":"error","layers":[0,2],"params":[{"name":"limit","value":30,"unit":"nm"}]},
        \\{"id":"GOX","kind":"gate_oxide","keyword":"gate_oxide","domain":"erc","severity":"error","layers":[],"params":[{"name":"model","model":"nfet"},{"name":"max_voltage","value":1800,"unit":"mV"}]}
        \\],
        \\"recipes":[
        \\{"name":"metal","rules":["m1.1","m1.2","m1.6","m1.d"]}
        \\],
        \\"connectivity":{"conductors":[1,0],"vias":[{"cut":2,"connects":[1,0]}],"touch_within_layer":false,"global":[],"labels":[]},
        \\"devices":[
        \\{"kind":"mos","model":"nfet","marker":3,"terminals":[1,0,0],"fins":null,"measure":"box","subckt":false,"sheet_ohm_sq":null,"area_cap_af_um2":null,"fringe_cap_af_um":null,"inductance_nh":null,"on_gate_min_mv":null,"on_gate_max_mv":null,"corner_squares":null,"vth_mv":null,"body_gamma":null,"body_phi_mv":null,"fin_width":null,"fin_pitch":null}
        \\],
        \\"matching":[
        \\{"model":"nfet","basis":"pair","coefficients":{"avt_v_m":0.000000005,"abeta_m":null,"ar_m":null,"svt_v_per_m":null,"ka_m":null}}
        \\],
        \\"lvs":{"default_tolerance":0.02,"tolerance":[],"ignore_parameter":[],"asymmetric":[],"permute":[],"ignore":[],"ignore_shorted":[],"ports_by_name":false,"range":[{"model":"nfet","param":"w","min":{"value":420,"unit":"nm"},"max":null}],"relaxed":false,"connect_implicit":[],"connect_explicit":[],"max_res_ohm":null,"min_caps_af":null,"same_nets":[],"count":[],"lde":[],"recognize_gates":false,"split_gates":false,"blackbox":[],"filter_unused":[],"supply":[],"netlist_scale_nm":null,"netlist_scale_all":false},
        \\"pex":{"temperature_k":null,"nominal_k":null,"extraction":{"kind":"rcc","coupling_threshold_af":0,"coupling_halo":null},"resistance":{"model":"region","cell_nm":0,"plate_ratio":null,"mesh_nets":[]},"stack":[{"layer":0,"thickness_nm":360,"height_nm":1000,"sheet_ohm_sq":0.125,"dielectric_k":4,"area_cap_af_um2":25,"fringe_cap_af_um":40,"sheet_nominal_ohm_sq":null,"tc1_per_k":null,"tc2_per_k2":null}],"corners":[{"name":"slow","stack":[{"layer":0,"thickness_nm":360,"height_nm":1000,"sheet_ohm_sq":0.15,"dielectric_k":4,"area_cap_af_um2":25,"fringe_cap_af_um":40}]}]},
        \\"answers":{"layers":[
        \\{"layer":0,"min_width_nm":140,"min_area_nm2":83000,"min_enclosed_area_nm2":null,"min_step_nm":null,"max_aspect_ratio":null,"max_total_area_nm2":null,"allowed_widths_nm":null,"allowed_widths_from_nm":null,"cut_classes_nm":null,"spacing_nm":{"min_width":140,"strictest":140},"cut_spacing_nm":null,"cut_spacing_center_nm":null,"max_via_stack":null,"via_array_spacing":[],"cut_class_spacing":null,"density":[{"rule":"m1.d","window_nm":[700000,70000],"edge":"over","limit":0.77,"sense":"maximum"}],"antenna":[],"em":[],"unanswered":[]},
        \\{"layer":1,
    ++ none_layer ++ ",\n{\"layer\":2," ++ none_layer ++ ",\n{\"layer\":3," ++ none_layer ++ "\n" ++
        \\],"enclosures":[
        \\{"inner":2,"outer":0,"all_sides_nm":30,"opposite_nm":null,"noncoincident_nm":null,"at_most_nm":null,"full_width":false}
        \\],"projection_spacing":[],"contains":[],"minimum_cuts":[],"models":[
        \\{"model":"nfet","gate_oxide_mv":1800,"drain_source_mv":null,"matching":{"avt_v_m":0.000000005,"abeta_m":null,"ar_m":null,"svt_v_per_m":null,"ka_m":null}}
        \\]}}
        \\
    ;
    try testing.expectEqualStrings(want, out.written());
}
