//! The parasitic statements: `pex`, `corner`, `temperature`, `pex_fill`,
//! `pex_device`, `pex_tsv`, `pex_substrate`, `extraction`, `pex_reduce`
//! and `sensitivity` → their rows of
//! the `DeckSource`, every value one a process can have
//! (docs/src/reference/deck/extraction.md). Ported from
//! crates/ingest/src/deck/parse.rs (`pex`, `corner`, `pex_values`,
//! `temperature`, `pex_fill`, `pex_device`, `pex_tsv`, `pex_substrate`,
//! `extraction`, `kelvin`, `pex_keys`); a corner's `temperature`, `bias`
//! and `shift` lines and `sensitivity` are new (P19, P20, P22, P23), and
//! `pex_reduce` (P32, P33), `pex_select` and `pex_exclude` (P34),
//! `pex_scale` (P38), `pex_partial` (P36).
//!
//! Contents:
//! - `pub fn pex(p: *Parser) PErr!void`, `pub fn corner(p: *Parser) PErr!void`
//! - `pub fn temperature(p: *Parser, span: Span) PErr!void`
//! - `pub fn pexFill(p: *Parser) PErr!void`, `pub fn pexDevice(p: *Parser) PErr!void`,
//!   `pub fn pexTsv(p: *Parser) PErr!void`, `pub fn pexSubstrate(p: *Parser, span: Span) PErr!void`
//! - `pub fn extraction(p: *Parser, span: Span) PErr!void`
//! - `pub fn pexReduce(p: *Parser) PErr!void`
//! - `pub fn pexSelect(p: *Parser) PErr!void`, `pub fn pexExclude(p: *Parser) PErr!void`
//! - `pub fn pexPartial(p: *Parser) PErr!void`
//! - `pub fn pexScale(p: *Parser) PErr!void`
//! - `pub fn resistance(p: *Parser, span: Span) PErr!void`
//! - `pub fn sensitivity(p: *Parser) PErr!void`
//! - each statement's local `Reader.read`, the `keyed`/`minMax` callback

const std = @import("std");
const parser = @import("../parser.zig");
const Parser = parser.Parser;
const PErr = parser.PErr;
const Span = parser.Span;
const tables = @import("../tables.zig");
const kinds = @import("../kinds.zig");
const convert = @import("../convert.zig");
const source = @import("../source.zig");
const Dec = @import("../units.zig").Dec;

/// The `pex_keys` names, joined.
const pex_key_list = blk: {
    var s: []const u8 = "";
    for (kinds.pex_keys, 0..) |k, i| s = s ++ (if (i == 0) "" else ", ") ++ k[0];
    break :blk s;
};

/// `pex <layer> <key> <value> ..`: one row, every key but the optional ones
/// required; or `pex <layer> sheet unstated`, alone.
pub fn pex(p: *Parser) PErr!void {
    const layer = try p.layerWord();
    for (p.out.pex.items) |row| if (eql(row.layer, layer)) return p.failTok(p.toks[p.pos - 1], "`{s}` already has a pex row", .{layer});
    for (p.out.connectivity.unstated.items) |l| if (eql(l, layer)) return p.failTok(p.toks[p.pos - 1], "`{s}` already has a pex row, `sheet unstated`", .{layer});
    if (p.is("sheet") and p.pos + 1 < p.toks.len and eql(p.text(p.toks[p.pos + 1]), "unstated")) {
        p.pos += 2;
        if (!p.lineEnd()) return p.failTok(p.peek(), "pex `{s}` sheet unstated stands alone: the layer has no other value", .{layer});
        return p.out.connectivity.unstated.append(p.arena, layer);
    }
    const row = try pexValues(p, layer);
    var missing: std.ArrayList([]const u8) = .empty;
    for (kinds.pex_keys, row) |key, v| {
        const optional = for (kinds.optional_pex_keys) |o| {
            if (eql(o, key[0])) break true;
        } else false;
        if (v == null and !optional) try missing.append(p.scratch, key[0]);
    }
    if (missing.items.len > 0) return p.failTok(p.peek(), "pex `{s}` is missing {s}", .{ layer, try std.mem.join(p.scratch, ", ", missing.items) });
    // One coefficient alone is a resistance law half written.
    if ((row[6] == null) != (row[7] == null)) return p.failTok(p.peek(), "pex `{s}` gives one of tc1 and tc2; give both, or neither", .{layer});
    try p.out.pex.append(p.arena, .{ .layer = layer, .row = .{
        .thickness_nm = row[0] orelse 0,
        .height_nm = row[1] orelse 0,
        .sheet_res_ohm_sq = row[2] orelse 0,
        .dielectric_k = row[3] orelse 0,
        .area_cap_af_um2 = row[4] orelse 0,
        .fringe_cap_af_um = row[5] orelse 0,
        .tc = if (row[6]) |tc1| .{ tc1, row[7].? } else null,
        .dielectric_tc = row[8],
        .side_k = row[9] orelse 0,
    } });
}

/// `corner <name> <layer> <key> <value> ..`: a layer's `pex` values at a
/// process corner, at least one; each corner names each layer once. Or
/// `corner <name> temperature <T>`, `corner <name> bias <layer> <width
/// change>` (each edge moves half of it), `corner <name> shift <layer>
/// <dx> <dy>`: the corner's temperature, and its geometry edits.
pub fn corner(p: *Parser) PErr!void {
    const name = try p.ident("a corner name");
    for (p.out.corner_names.items) |n| {
        if (eql(n, name.name)) break;
    } else try p.out.corner_names.append(p.arena, name.name);
    for ([_][]const u8{ "temperature", "bias", "shift" }) |word| if (p.is(word)) return cornerState(p, name.name);
    const layer = try p.layerWord();
    const at = p.toks[p.pos - 1];
    for (p.out.corners.items) |line| if (eql(line.corner, name.name) and eql(line.layer, layer)) {
        return p.failTok(at, "corner `{s}` already states `{s}`", .{ name.name, layer });
    };
    const values = try pexValues(p, layer);
    for (values) |v| {
        if (v != null) break;
    } else return p.failTok(at, "corner `{s}` states nothing for `{s}`; expected {s}", .{ name.name, layer, pex_key_list });
    try p.out.corners.append(p.arena, .{ .corner = name.name, .layer = layer, .values = values });
}

/// `sensitivity <layer> width|thickness|height|dielectric step <step>`:
/// differentiate every R and C by the layer's parameter, by central
/// difference over `±step`; a length step positive and on the grid
/// (`width`'s half too, since each edge moves half of it), a dielectric
/// step positive.
pub fn sensitivity(p: *Parser) PErr!void {
    const layer = try p.layerWord();
    const word = try p.ident("width, thickness, height or dielectric");
    const parameter = std.meta.stringToEnum(tables.SensitivityParameter, word.name) orelse
        return p.fail(word.span, "unknown sensitivity parameter `{s}`; expected width, thickness, height or dielectric", .{word.name});
    for (p.out.sensitivities.items) |row| if (eql(row.layer, layer) and row.parameter == parameter) return p.fail(word.span, "sensitivity `{s}` {s} is already stated", .{ layer, word.name });
    _ = try p.expect("step");
    const v = try p.value();
    const step = switch (parameter) {
        .dielectric => try convert.physical(p, v, .scalar, "step"),
        .thickness, .height => (try convert.quantity(p, v, .length, "step")).toF64(),
        .width => blk: {
            const whole = try convert.length(p, v, "step");
            if (@rem(whole, 2) != 0) return p.fail(v.span(), "a width step moves each edge half of it, and half of {s} is off the grid", .{try v.shown(p.scratch)});
            break :blk (try convert.quantity(p, v, .length, "step")).toF64();
        },
    };
    if (!(step > 0.0 and std.math.isFinite(step))) return p.fail(v.span(), "a sensitivity step is positive and finite", .{});
    try p.out.sensitivities.append(p.arena, .{ .layer = layer, .parameter = parameter, .step = step });
}

/// `temperature <operating> nominal <nominal>`.
pub fn temperature(p: *Parser, span: Span) PErr!void {
    const operating = try kelvin(p, "temperature");
    _ = try p.expect("nominal");
    const nominal = try kelvin(p, "nominal");
    const was = p.out.temperature;
    p.out.temperature = .{ .operating_k = operating, .nominal_k = nominal };
    if (was != null) return p.fail(span, "the temperature is already stated", .{});
}

/// `pex_fill <layer> floating|grounded|ignored [virtual]`.
pub fn pexFill(p: *Parser) PErr!void {
    const layer = try p.layerWord();
    const word = try p.ident("floating, grounded or ignored");
    const treatment = std.meta.stringToEnum(tables.FillTreatment, word.name) orelse
        return p.fail(word.span, "unknown fill treatment `{s}`; expected floating, grounded or ignored", .{word.name});
    try p.out.pex_models.fill.append(p.arena, .{ .layer = layer, .treatment = treatment, .virtual = p.eat("virtual") });
}

/// `pex_device "<model>" [gate_contact_cap <c> gate_diffusion_cap <c>]
/// [lde]`: the two capacitances together or neither, at least one key.
pub fn pexDevice(p: *Parser) PErr!void {
    const model = try p.model();
    const Reader = struct {
        values: [2]?f64 = .{ null, null },
        lde: bool = false,
        sheet: ?f64 = null,
        trench: ?f64 = null,
        pub fn read(r: *@This(), q: *Parser, at: usize, key: []const u8) PErr!bool {
            if (at == 2) {
                defer r.lde = true;
                return !r.lde;
            }
            const v = try q.value();
            if (at >= 3) {
                const ohm = (try convert.quantity(q, v, if (at == 3) .resistance else .resistance_width, key)).toF64();
                if (!(ohm > 0.0 and std.math.isFinite(ohm))) return q.fail(v.span(), "{s} must be positive", .{key});
                return replace(if (at == 3) &r.sheet else &r.trench, ohm);
            }
            const af = (try convert.quantity(q, v, .cap_per_length, key)).toF64();
            if (!(af >= 0.0 and std.math.isFinite(af))) return q.fail(v.span(), "{s} must be zero or more", .{key});
            return replace(&r.values[at], af);
        }
    };
    var r: Reader = .{};
    const keys = "gate_contact_cap, gate_diffusion_cap, lde, gate_sheet or trench_contact";
    const span = p.peek();
    try p.keyed("pex_device", &.{ "gate_contact_cap", "gate_diffusion_cap", "lde", "gate_sheet", "trench_contact" }, keys, keys, &r);
    if ((r.values[0] == null) != (r.values[1] == null)) return p.failTok(p.peek(), "pex_device states both gate_contact_cap and gate_diffusion_cap, or neither", .{});
    if (r.values[0] == null and !r.lde and r.sheet == null and r.trench == null) return p.failTok(span, "pex_device states the gate capacitances, lde, gate_sheet, trench_contact, or more than one", .{});
    try p.out.pex_models.device.append(p.arena, .{ .model = model, .gate_contact_af_um = r.values[0] orelse 0.0, .gate_diffusion_af_um = r.values[1] orelse 0.0, .lde = r.lde, .gate_sheet_ohm = r.sheet orelse 0.0, .trench_contact_ohm_um = r.trench orelse 0.0 });
}

/// `pex_tsv <layer> length <l> liner <t> liner_k <k> [resistivity <ρ>]
/// [doping <N> substrate p|n bias <V>] [coupling_reach <d>]`: the first
/// three required, every length, `liner_k`, `resistivity` and `doping`
/// positive, the depletion's three keys together or none.
pub fn pexTsv(p: *Parser) PErr!void {
    const layer = try p.layerWord();
    const Reader = struct {
        /// length, liner, liner_k, resistivity, doping, bias, coupling_reach.
        values: [7]?f64 = @splat(null),
        substrate: ?@FieldType(tables.TsvDepletion, "substrate") = null,
        pub fn read(r: *@This(), q: *Parser, at: usize, key: []const u8) PErr!bool {
            if (at == 7) {
                const word = try q.ident("p or n");
                const kind = std.meta.stringToEnum(@FieldType(tables.TsvDepletion, "substrate"), word.name) orelse
                    return q.fail(word.span, "unknown substrate `{s}`; expected p or n", .{word.name});
                defer r.substrate = kind;
                return r.substrate == null;
            }
            const v = try q.value();
            const dim: kinds.Dim = switch (at) {
                0, 1, 6 => .length,
                2, 4 => .scalar,
                3 => .resistance_width,
                5 => .voltage,
                else => unreachable,
            };
            const number = try convert.physical(q, v, dim, key);
            if (!std.math.isFinite(number)) return q.fail(v.span(), "{s} must be finite", .{key});
            if (at != 5 and !(number > 0.0)) return q.fail(v.span(), "{s} must be positive", .{key});
            return replace(&r.values[at], number);
        }
    };
    var r: Reader = .{};
    const keys = "length, liner, liner_k, resistivity, doping, bias, coupling_reach or substrate";
    try p.keyed("pex_tsv", &.{ "length", "liner", "liner_k", "resistivity", "doping", "bias", "coupling_reach", "substrate" }, keys, keys, &r);
    const v = r.values;
    if (v[0] == null or v[1] == null or v[2] == null) return p.failTok(p.peek(), "pex_tsv states length, liner and liner_k", .{});
    const stated = @as(u2, @intFromBool(v[4] != null)) + @intFromBool(v[5] != null) + @intFromBool(r.substrate != null);
    if (stated != 0 and stated != 3) return p.failTok(p.peek(), "pex_tsv states doping, substrate and bias together, or none of them", .{});
    const depletion: ?tables.TsvDepletion = if (stated == 3) .{ .doping_per_cm3 = v[4].?, .substrate = r.substrate.?, .bias_mv = v[5].? } else null;
    try p.out.pex_models.tsv.append(p.arena, .{ .layer = layer, .length_nm = v[0].?, .liner_nm = v[1].?, .liner_k = v[2].?, .resistivity_ohm_um = v[3], .depletion = depletion, .coupling_reach_nm = v[6] });
}

/// `pex_substrate ports [layers] backside grounded|floating profile
/// [(thickness, resistivity Ω·cm), ..]`, at most once, every key required.
pub fn pexSubstrate(p: *Parser, span: Span) PErr!void {
    if (p.out.pex_models.substrate != null) return p.fail(span, "pex_substrate is stated twice", .{});
    const Reader = struct {
        ports: ?[]const []const u8 = null,
        grounded: ?bool = null,
        layers: ?[]const [2]f64 = null,
        pub fn read(r: *@This(), q: *Parser, at: usize, _: []const u8) PErr!bool {
            switch (at) {
                0 => {
                    const was = r.ports;
                    r.ports = try q.layerList();
                    return was == null;
                },
                1 => {
                    const word = try q.ident("grounded or floating");
                    const grounded = if (eql(word.name, "grounded")) true else if (eql(word.name, "floating")) false else return q.fail(word.span, "unknown backside `{s}`; expected grounded or floating", .{word.name});
                    const was = r.grounded;
                    r.grounded = grounded;
                    return was == null;
                },
                else => {
                    const was = r.layers;
                    r.layers = try profile(q);
                    return was == null;
                },
            }
        }
    };
    var r: Reader = .{};
    const keys = "ports, backside or profile";
    try p.keyed("pex_substrate", &.{ "ports", "backside", "profile" }, keys, keys, &r);
    if (r.ports == null or r.grounded == null or r.layers == null) return p.failTok(p.peek(), "pex_substrate states ports, backside and profile", .{});
    p.out.pex_models.substrate = .{ .ports = r.ports.?, .grounded = r.grounded.?, .layers = r.layers.? };
}

/// `extraction <type> [coupling_threshold <capacitance>] [coupling_halo <ratio>]`, at most once.
pub fn extraction(p: *Parser, span: Span) PErr!void {
    const word = try p.ident("an extraction type");
    const kind = std.meta.stringToEnum(tables.ExtractionKind, word.name) orelse
        return p.fail(word.span, "unknown extraction type `{s}`; expected r, c, cc, rc or rcc", .{word.name});
    var threshold: ?f64 = null;
    var halo: ?f64 = null;
    while (!p.lineEnd()) {
        const key = try p.ident("`coupling_threshold` or `coupling_halo`");
        if (eql(key.name, "coupling_halo")) {
            const v = try p.value();
            const ratio = (try convert.quantity(p, v, .scalar, "coupling_halo")).toF64();
            if (!(ratio > 0.0)) return p.fail(v.span(), "coupling_halo must be positive", .{});
            if (kind == .r) return p.fail(key.span, "coupling_halo is how far capacitance is looked for, and `r` keeps none", .{});
            if (!replace(&halo, ratio)) return p.fail(key.span, "`coupling_halo` is given twice", .{});
            continue;
        }
        if (!eql(key.name, "coupling_threshold")) return p.fail(key.span, "unknown extraction key `{s}`; expected coupling_threshold or coupling_halo", .{key.name});
        const v = try p.value();
        const af = (try convert.quantity(p, v, .capacitance, "coupling_threshold")).toF64();
        if (!(af >= 0.0)) return p.fail(v.span(), "coupling_threshold must be zero or more", .{});
        if (af > 0.0 and !kind.keepsCoupling()) return p.fail(key.span, "coupling_threshold grounds the coupling below it, and `{s}` keeps no coupling", .{word.name});
        if (!replace(&threshold, af)) return p.fail(key.span, "`coupling_threshold` is given twice", .{});
    }
    const was = p.out.extraction;
    p.out.extraction = .{ .kind = kind, .coupling_threshold_af = threshold orelse 0, .coupling_halo = halo };
    if (was != null) return p.fail(span, "the extraction type is already stated", .{});
}

/// `pex_reduce coupling_ratio <fraction> | r_only | series
/// [max_resistance <R>] | ticer <time> | pi`, each method at most once.
pub fn pexReduce(p: *Parser) PErr!void {
    const Method = enum { coupling_ratio, r_only, series, ticer, pi };
    const word = try p.ident("coupling_ratio, r_only, series, ticer or pi");
    const method = std.meta.stringToEnum(Method, word.name) orelse
        return p.fail(word.span, "unknown pex_reduce method `{s}`; expected coupling_ratio, r_only, series, ticer or pi", .{word.name});
    const r = &p.out.pex_models.reduction;
    const was = r.*;
    switch (method) {
        .coupling_ratio => {
            const v = try p.value();
            const f = (try convert.quantity(p, v, .fraction, "coupling_ratio")).toF64();
            if (!(f > 0.0 and f < 1.0)) return p.fail(v.span(), "coupling_ratio is a fraction of a net's capacitance, above 0 and below 1", .{});
            r.coupling_ratio = f;
            if (was.coupling_ratio != 0.0) return p.fail(word.span, "`pex_reduce coupling_ratio` is given twice", .{});
        },
        .r_only => {
            r.r_only = true;
            if (was.r_only) return p.fail(word.span, "`pex_reduce r_only` is given twice", .{});
        },
        .series => {
            var max: f64 = std.math.inf(f64);
            if (!p.lineEnd()) {
                _ = try p.expect("max_resistance");
                const v = try p.value();
                max = (try convert.quantity(p, v, .resistance, "max_resistance")).toF64();
                if (!(max > 0.0 and std.math.isFinite(max))) return p.fail(v.span(), "max_resistance must be positive", .{});
            }
            r.series_max_ohm = max;
            if (was.series_max_ohm != null) return p.fail(word.span, "`pex_reduce series` is given twice", .{});
        },
        .ticer => {
            const v = try p.value();
            const fs = try femtoseconds(p, v);
            if (!(fs > 0.0 and std.math.isFinite(fs))) return p.fail(v.span(), "the ticer time constant must be positive", .{});
            r.ticer_fs = fs;
            if (was.ticer_fs != null) return p.fail(word.span, "`pex_reduce ticer` is given twice", .{});
        },
        .pi => {
            r.pi = true;
            if (was.pi) return p.fail(word.span, "`pex_reduce pi` is given twice", .{});
        },
    }
}

/// `pex_select nets "<net>" ..` or `pex_select active`, each form any
/// number of times; the outputs keep the union (P34).
pub fn pexSelect(p: *Parser) PErr!void {
    const word = try p.ident("nets or active");
    const s = &p.out.pex_models.select;
    if (eql(word.name, "active")) return if (p.lineEnd()) {
        s.active = true;
    } else p.failTok(p.peek(), "pex_select active takes nothing after it", .{});
    if (!eql(word.name, "nets")) return p.fail(word.span, "unknown pex_select form `{s}`; expected nets or active", .{word.name});
    const was = s.nets.items.len;
    while (p.peek().tok == .str) {
        const t = p.peek();
        const name = try p.quoted("a net name in quotes");
        if (name.len == 0) return p.failTok(t, "a net name is not empty", .{});
        try s.nets.append(p.arena, name);
    }
    if (s.nets.items.len == was) return p.fail(word.span, "pex_select nets names one or more nets in quotes", .{});
}

/// `pex_exclude <marker layer>`, zero or more, each layer once (P34).
pub fn pexExclude(p: *Parser) PErr!void {
    const t = p.peek();
    const layer = try p.layerWord();
    for (p.out.pex_models.exclude.items) |e| if (eql(e, layer)) return p.failTok(t, "pex_exclude {s} is stated twice", .{layer});
    try p.out.pex_models.exclude.append(p.arena, layer);
}

/// `pex_partial`, at most once (P36).
pub fn pexPartial(p: *Parser) PErr!void {
    const t = p.toks[p.pos - 1];
    if (p.out.pex_models.partial) return p.failTok(t, "pex_partial is stated twice", .{});
    if (!p.lineEnd()) return p.failTok(p.peek(), "pex_partial takes nothing after it", .{});
    p.out.pex_models.partial = true;
}

/// `pex_scale [resistance <f>] [capacitance <f>] [coupling <f>]
/// [inductance <f>] [nets "<net>" ..]`: at least one factor, each positive
/// and at most once a line; zero or more lines (P38).
pub fn pexScale(p: *Parser) PErr!void {
    var row: tables.ScaleRow = .{};
    var stated: [4]bool = @splat(false);
    var nets: std.ArrayList([]const u8) = .empty;
    while (!p.lineEnd()) {
        const key = try p.ident("resistance, capacitance, coupling, inductance or nets");
        if (eql(key.name, "nets")) {
            while (p.peek().tok == .str) {
                const t = p.peek();
                const name = try p.quoted("a net name in quotes");
                if (name.len == 0) return p.failTok(t, "a net name is not empty", .{});
                try nets.append(p.arena, name);
            }
            if (nets.items.len == 0) return p.fail(key.span, "nets names one or more nets in quotes", .{});
            continue;
        }
        const at = for (tables.ScaleRow.keys, 0..) |k, i| (if (eql(k, key.name)) break i) else return p.fail(key.span, "unknown pex_scale key `{s}`; expected resistance, capacitance, coupling, inductance or nets", .{key.name});
        const v = try p.value();
        const f = (try convert.quantity(p, v, .fraction, key.name)).toF64();
        if (!(f > 0.0 and std.math.isFinite(f))) return p.fail(v.span(), "a pex_scale factor is positive", .{});
        if (stated[at]) return p.fail(key.span, "pex_scale states {s} twice", .{key.name});
        stated[at] = true;
        row.factors[at] = f;
    }
    if (std.mem.findScalar(bool, &stated, true) == null) return p.failTok(p.peek(), "pex_scale states at least one factor: resistance, capacitance, coupling or inductance", .{});
    row.nets = nets.items;
    try p.out.pex_models.scale.append(p.arena, row);
}

/// `resistance <path|mesh> cell <len> [plate <ratio>] [nets "<net>" ..]`,
/// at most once (catalog PEX-001, PEX-016): `plate` and `nets` choose,
/// under `path`, the regions and nets meshed at `cell`.
pub fn resistance(p: *Parser, span: Span) PErr!void {
    const word = try p.ident("a resistance model, path or mesh");
    const model = std.meta.stringToEnum(tables.ResistanceModel, word.name) orelse
        return p.fail(word.span, "unknown resistance model `{s}`; expected path or mesh", .{word.name});
    if (model == .region) return p.fail(word.span, "`region` is the model without a resistance statement; state path or mesh", .{});
    var cell: ?f64 = null;
    var plate: ?f64 = null;
    var nets: std.ArrayList([]const u8) = .empty;
    var named = false;
    while (!p.lineEnd()) {
        const key = try p.ident("`cell`, `plate` or `nets`");
        if (eql(key.name, "cell")) {
            const v = try p.value();
            const pitch = try convert.length(p, v, "cell");
            if (pitch <= 0) return p.fail(v.span(), "cell must be positive", .{});
            if (!replace(&cell, @floatFromInt(pitch))) return p.fail(key.span, "`cell` is given twice", .{});
        } else if (eql(key.name, "plate")) {
            if (model != .path) return p.fail(key.span, "plate chooses the regions `path` meshes, and `mesh` meshes every region", .{});
            const v = try p.value();
            const ratio = (try convert.quantity(p, v, .scalar, "plate")).toF64();
            if (!(ratio > 0.0 and ratio <= 1.0)) return p.fail(v.span(), "plate is a width over a length, above 0 and at most 1", .{});
            if (!replace(&plate, ratio)) return p.fail(key.span, "`plate` is given twice", .{});
        } else if (eql(key.name, "nets")) {
            if (model != .path) return p.fail(key.span, "nets chooses the nets `path` meshes, and `mesh` meshes every net", .{});
            if (named) return p.fail(key.span, "`nets` is given twice", .{});
            named = true;
            while (p.peek().tok == .str) {
                const t = p.peek();
                const name = try p.quoted("a net name in quotes");
                if (name.len == 0) return p.failTok(t, "a net name is not empty", .{});
                try nets.append(p.arena, name);
            }
            if (nets.items.len == 0) return p.fail(key.span, "nets names one or more nets in quotes", .{});
        } else return p.fail(key.span, "unknown resistance key `{s}`; expected cell, plate or nets", .{key.name});
    }
    const pitch = cell orelse return p.fail(span, "resistance states its `cell`: the mesh pitch, and the side of a point's contact", .{});
    const was = p.out.resistance.model;
    p.out.resistance = .{ .model = model, .cell = @intFromFloat(pitch), .plate_ratio = plate, .mesh_nets = nets.items };
    if (was != .region) return p.fail(span, "the resistance model is already stated", .{});
}

// ---- private ----

/// `corner <name> temperature <T>`, `bias <layer> <width change>` or
/// `shift <layer> <dx> <dy>`, the keyword next: each once per corner (per
/// layer for an edit), a bias moving each edge by a grid multiple.
fn cornerState(p: *Parser, name: []const u8) PErr!void {
    const word = try p.ident("temperature, bias or shift");
    const Tag = std.meta.Tag(@FieldType(source.CornerState, "state"));
    const tag: Tag = if (eql(word.name, "temperature")) .temperature_k else if (eql(word.name, "bias")) .bias else .shift;
    const layer: ?[]const u8 = if (tag == .temperature_k) null else try p.layerWord();
    for (p.out.corner_states.items) |line| if (eql(line.corner, name) and std.meta.activeTag(line.state) == tag) {
        const again = switch (line.state) {
            .temperature_k => true,
            .bias => |b| eql(b.layer, layer.?),
            .shift => |s| eql(s.layer, layer.?),
        };
        if (again) return p.fail(word.span, "corner `{s}` already states its {s}{s}{s}", .{ name, word.name, if (layer == null) "" else " of ", layer orelse "" });
    };
    const state: @FieldType(source.CornerState, "state") = switch (tag) {
        .temperature_k => .{ .temperature_k = try kelvin(p, "temperature") },
        .bias => blk: {
            const v = try p.value();
            const whole = try convert.length(p, v, "bias");
            if (@rem(whole, 2) != 0) return p.fail(v.span(), "a bias moves each edge half of the width change, and half of {s} is off the grid", .{try v.shown(p.scratch)});
            if (whole == 0) return p.fail(v.span(), "a bias of 0 changes nothing", .{});
            break :blk .{ .bias = .{ .layer = layer.?, .per_side = @divExact(whole, 2) } };
        },
        .shift => blk: {
            const dx = try convert.length(p, try p.value(), "shift x");
            const dy = try convert.length(p, try p.value(), "shift y");
            if (dx == 0 and dy == 0) return p.fail(word.span, "a shift of (0, 0) changes nothing", .{});
            break :blk .{ .shift = .{ .layer = layer.?, .dx = dx, .dy = dy } };
        },
    };
    try p.out.corner_states.append(p.arena, .{ .corner = name, .state = state });
}

fn eql(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}

/// Sets `slot`; whether it was empty.
fn replace(slot: *?f64, v: f64) bool {
    const was = slot.*;
    slot.* = v;
    return was == null;
}

/// The `key value` pairs of a `pex` row or a `corner` line, each key at
/// most once, each value one a process can have; null for a key not given.
fn pexValues(p: *Parser, layer: []const u8) PErr!tables.CornerValues {
    const Reader = struct {
        layer: []const u8,
        row: tables.CornerValues = @splat(null),
        pub fn read(r: *@This(), q: *Parser, at: usize, key: []const u8) PErr!bool {
            if (eql(key, "sheet") and q.is("unstated")) return q.failTok(q.peek(), "`sheet unstated` stands alone on a `pex <layer>` line: `{s}` has another value here, or this is a corner", .{r.layer});
            const v = try q.value();
            const number = (try convert.quantity(q, v, kinds.pex_keys[at][1], key)).toF64();
            // A thickness, and a dielectric that is stated, are positive; a
            // temperature coefficient takes either sign; nothing else is
            // below zero. Past f64's range a decimal reads as infinite.
            const finite = std.math.isFinite(number);
            const positive = eql(key, "thickness") or eql(key, "dielectric") or eql(key, "side_dielectric");
            const signed = eql(key, "tc1") or eql(key, "tc2") or eql(key, "dielectric_tc");
            const physical = finite and (signed or number > 0.0 or (!positive and number >= 0.0));
            const bound: []const u8 = if (positive) "positive and finite" else if (signed) "finite" else "zero or more, and finite";
            if (!physical) return q.fail(v.span(), "pex `{s}`: {s} must be {s}", .{ r.layer, key, bound });
            return replace(&r.row[at], number);
        }
    };
    var r: Reader = .{ .layer = layer };
    var names: [kinds.pex_keys.len][]const u8 = undefined;
    for (kinds.pex_keys, &names) |k, *n| n.* = k[0];
    try p.keyed("pex", &names, "a pex key", pex_key_list, &r);
    return r.row;
}

/// A temperature, absolute, above absolute zero.
fn kelvin(p: *Parser, label: []const u8) PErr!f64 {
    const v = try p.value();
    const k = try convert.physical(p, v, .temperature, label);
    if (k > 0.0) return k;
    return p.fail(v.span(), "{s} must be above absolute zero", .{label});
}

/// `[(thickness, resistivity), ..]`, each layer's values positive.
fn profile(q: *Parser) PErr![]const [2]f64 {
    const v = try q.value();
    if (v != .list) return q.fail(v.span(), "expected a profile [(thickness, resistivity), ..]", .{});
    const rows = try q.arena.alloc([2]f64, v.list.items.len);
    for (v.list.items, rows) |item, *row| {
        if (item != .tuple) return q.fail(item.span(), "expected a layer (thickness, resistivity in ohm·cm)", .{});
        if (item.tuple.items.len != 2) return q.fail(item.tuple.span, "a substrate layer is (thickness, resistivity in ohm·cm)", .{});
        const t = try convert.physical(q, item.tuple.items[0], .length, "thickness");
        const rho = try convert.physical(q, item.tuple.items[1], .scalar, "resistivity");
        if (!(t > 0.0 and std.math.isFinite(t) and rho > 0.0 and std.math.isFinite(rho))) return q.fail(item.tuple.span, "a substrate layer's thickness and resistivity are positive", .{});
        row.* = .{ t, rho };
    }
    if (rows.len == 0) return q.fail(v.span(), "a profile has at least one layer", .{});
    return rows;
}

/// A time constant in femtoseconds: a number with `fs`, `ps` or `ns`
/// (the deck's `h` measures lifetimes, not delays).
fn femtoseconds(p: *Parser, v: parser.Val) PErr!f64 {
    if (v != .num) return p.wrong(v, "a time in fs, ps or ns", "ticer");
    const shift: i32 = if (eql(v.num.unit, "fs")) 0 else if (eql(v.num.unit, "ps")) 3 else if (eql(v.num.unit, "ns")) 6 else return p.fail(v.num.span, "ticer needs a time in fs, ps or ns, got {s}{s}", .{ v.num.text, v.num.unit });
    const d = Dec.parse(v.num.text, v.num.neg) orelse return p.fail(v.num.span, "number too long", .{});
    return d.shifted(shift).toF64();
}
