//! The lowering's second half: once layers, rules, connectivity and devices
//! are resolved, the parasitic stack and its corners (stack.zig), the stages, waivers,
//! boundary, `lvs` controls, the cold models, the `matching` and the
//! `derived_supply` statements → the finished `Deck`. Ported from crates/ingest/src/deck/source.rs
//! (`build_stages`,
//! `check_pex_models`, `check_edits`, the tail of `lower`) and mod.rs
//! (`build_lvs`); `buildMatching` is new (UW-ASIC/GPurify#84).
//!
//! Contents:
//! - `pub fn finish(c: Ctx, doc: *const DeckSource, layers: LayerTable, rules: tables.RuleTable, connectivity: tables.Connectivity, devices: tables.DeviceRecognition) Error!Deck`

const std = @import("std");
const Allocator = std.mem.Allocator;
const geom = @import("geom");
const LayerId = geom.LayerId;
const StrId = geom.StrId;
const tables = @import("../tables.zig");
const edits_ = @import("../edits.zig");
const Deck = tables.Deck;
const LayerTable = @import("../layers.zig").LayerTable;
const source = @import("../source.zig");
const DeckSource = source.DeckSource;
const Error = @import("../diagnostic.zig").Error;
const Ctx = @import("root.zig").Ctx;
const lower_lvs = @import("lvs.zig");
const lower_stack = @import("stack.zig");
const expr = @import("../expr.zig");
const measure = @import("../measure.zig");
const hierarchy = @import("../hierarchy.zig");
const recipe = @import("../recipe.zig");
const patterns = @import("../pattern.zig");
const unwritten = @import("../unwritten.zig");

/// The most `pex_doping` and `pex_trench` lines a deck states: the
/// substrate solve keeps a cell's rows as one 64-bit set
/// (extract.substrate's `max_regions`).
const substrate_regions = 64;

/// Lowers what follows the devices and assembles the deck, in Rust's order.
pub fn finish(c: Ctx, doc: *const DeckSource, layers: LayerTable, rules: tables.RuleTable, connectivity: tables.Connectivity, devices: tables.DeviceRecognition) Error!Deck {
    const stack = try lower_stack.buildStack(c, doc, &layers);
    const corners = try lower_stack.buildCorners(c, doc, &layers, connectivity);
    const sensitivities = try lower_stack.buildSensitivities(c, doc, &layers, connectivity);
    const stages = try buildStages(c, doc);
    const waivers = try buildWaivers(c, doc, &layers);
    const keyed_waivers = try c.arena.alloc(tables.KeyedWaiver, doc.keyed_waivers.items.len);
    for (doc.keyed_waivers.items, keyed_waivers) |w, *o| {
        if (!hasRule(doc, w.rule)) return c.malformed("waive {s}: no rule of the deck has that id", .{w.rule});
        o.* = .{ .rule = try c.strings.intern(c.gpa, w.rule), .key = w.key };
    }
    for (doc.reports.path.items) |r| if (!hasRule(doc, r.rule)) return c.malformed("report path {s}: no rule of the deck has that id", .{r.rule});
    const boundary: ?LayerId = if (doc.boundary) |name| blk: {
        const layer = try c.layerOf(&layers, name, "boundary");
        if (layers.isDerived(layer)) return c.malformed("boundary {s}: a derived layer; the die outline is drawn", .{name});
        break :blk layer;
    } else null;
    const lvs = try lower_lvs.buildLvs(c, &doc.lvs, doc.devices.items, &layers, connectivity.label_layer);
    const temperature_law: ?tables.TemperatureLaw = if (doc.temperature) |t| blk: {
        const rows = try c.arena.alloc(tables.TemperatureRow, doc.pex.items.len);
        for (doc.pex.items, rows) |pex, *row| {
            // `buildStack` refused a row without coefficients.
            const tc = pex.row.tc orelse .{ 0, 0 };
            row.* = .{ .layer = try c.layerOf(&layers, pex.layer, "pex"), .sheet_ohm_sq = pex.row.sheet_res_ohm_sq, .tc1 = tc[0], .tc2 = tc[1], .dielectric_tc = pex.row.dielectric_tc, .dielectric_k = pex.row.dielectric_k, .area_cap_af_um2 = pex.row.area_cap_af_um2, .fringe_cap_af_um = pex.row.fringe_cap_af_um };
        }
        break :blk .{ .operating_k = t.operating_k, .nominal_k = t.nominal_k, .rows = rows };
    } else null;
    try checkPexModels(c, &doc.pex_models, &layers, connectivity, &doc.edits);
    try checkReduction(c, doc.pex_models.reduction, (doc.extraction orelse tables.Extraction{}).kind, corners.len + sensitivities.len != 0);
    try checkEdits(c, &doc.edits, &layers, connectivity, &stack, doc.extraction orelse .{});
    for (doc.pex_models.device.items, 0..) |device, at| {
        const mos = for (doc.devices.items) |d| {
            if (std.mem.eql(u8, d.model, device.model) and d.kind == .mos) break true;
        } else false;
        if (!mos) return c.malformed("pex_device \"{s}\": no `device mos` statement has that model", .{device.model});
        for (doc.pex_models.device.items[0..at]) |d| if (std.mem.eql(u8, d.model, device.model)) return c.malformed("pex_device \"{s}\": stated twice", .{device.model});
        const measured = for (doc.lvs.lde.items) |row| {
            if (std.mem.eql(u8, row.model, device.model)) break true;
        } else false;
        if (device.lde and !measured) return c.malformed("pex_device \"{s}\" lde: no `lvs lde` row says how to measure that model", .{device.model});
    }
    const matching = try buildMatching(c, doc);
    const derived_supplies = try buildDerivedSupplies(c, doc);
    try checkMeasures(c, doc);
    // Property names are report strings: interned here, found by name at run time.
    for (doc.measures.properties.items) |prop| _ = try c.strings.intern(c.gpa, prop.name);
    const ids = try c.arena.alloc(geom.StrId, rules.spec.len);
    for (rules.spec, ids) |r, *id| id.* = r.id;
    const recipes = recipe.expand(c.arena, c.gpa, doc.recipes.items, ids, c.strings) catch |e| return switch (e) {
        error.OutOfMemory => error.OutOfMemory,
        error.RecipeTwice => c.malformed("recipe: a name stated twice", .{}),
        error.NoRule => c.malformed("recipe: an entry that matches no rule of the deck", .{}),
    };
    try checkHierarchy(c, doc);
    if (try patterns.problem(&doc.patterns, c.arena)) |why| return c.malformed("{s}", .{why});
    return .{
        .layers = layers,
        .unwritten = try unwritten.lower(c, doc, &layers),
        .rules = rules,
        .connectivity = connectivity,
        .devices = devices,
        .matching = matching,
        .stack = stack,
        .temperature = if (doc.temperature) |t| .{ .raw = t.operating_k } else null,
        .temperature_law = temperature_law,
        .lvs = lvs,
        .extraction = doc.extraction orelse .{},
        .resistance = doc.resistance,
        .corners = corners,
        .sensitivities = sensitivities,
        .stages = stages,
        .waivers = waivers,
        .keyed_waivers = keyed_waivers,
        .boundary = boundary,
        .pex_models = doc.pex_models,
        .edits = doc.edits,
        .reports = doc.reports,
        .measures = doc.measures,
        .programs = doc.programs,
        .hierarchy = try hierarchy.lower(c.arena, &doc.hierarchy, c.strings, c.gpa),
        .recipes = recipes,
        .layermaps = doc.layermaps.items,
        .patterns = doc.patterns,
        .layout = .{ .duplicate_cells = doc.duplicate_cells orelse .refuse, .text_depth = doc.text_depth orelse .top, .text = try textPolicy(c, doc) },
        .derived_supplies = derived_supplies,
    };
}

// ---- private ----

/// The `layout text_*` statements as one policy: cut and replaced
/// characters printable and not blank, each once; one replacing character,
/// not among those it replaces; no colon cut while colon labels are virtual
/// connects, which read the colon.
fn textPolicy(c: Ctx, doc: *const DeckSource) Error!tables.TextPolicy {
    var out: tables.TextPolicy = .{ .numeric_ignored = doc.text_numeric == .ignore };
    if (doc.text_cut) |cut| {
        try badChars(c, "text_cut", cut);
        if (doc.lvs.virtual_colon and std.mem.indexOfScalar(u8, cut, ':') != null) {
            return c.malformed("layout text_cut cuts texts at a colon, and lvs virtual_connect colon reads the colon", .{});
        }
        out.cut = cut;
    }
    if (doc.text_replace) |pair| {
        try badChars(c, "text_replace", pair[0]);
        if (pair[1].len != 1 or !std.ascii.isPrint(pair[1][0]) or pair[1][0] == ' ') return c.malformed("layout text_replace: \"{s}\" is not one printable character", .{pair[1]});
        if (std.mem.indexOfScalar(u8, pair[0], pair[1][0]) != null) return c.malformed("layout text_replace: `{c}` replaces itself", .{pair[1][0]});
        out.replace = pair[0];
        out.replace_with = pair[1][0];
    }
    return out;
}

/// Refuses a character set that is empty, holds a blank or unprintable
/// character, or holds one twice.
fn badChars(c: Ctx, word: []const u8, chars: []const u8) Error!void {
    if (chars.len == 0) return c.malformed("layout {s}: no character given", .{word});
    for (chars, 0..) |ch, k| {
        if (!std.ascii.isPrint(ch) or ch == ' ') return c.malformed("layout {s}: \"{s}\" holds a blank or unprintable character", .{ word, chars });
        if (std.mem.indexOfScalar(u8, chars[0..k], ch) != null) return c.malformed("layout {s}: `{c}` is given twice", .{ word, ch });
    }
}

/// A source the parser did not read (a builder's, a decompiled one) holds
/// what the parser refuses with a code: a control for no rule, or twice.
fn checkHierarchy(c: Ctx, doc: *const DeckSource) Error!void {
    const src = &doc.hierarchy;
    if (src.rule.items.len != src.rule_mode.items.len or src.cell.items.len != src.cell_treatment.items.len) return c.malformed("hierarchy: a control without its mode", .{});
    for (src.rule.items, 0..) |id, at| {
        const known = for (doc.rules.items) |r| {
            if (std.mem.eql(u8, r.id, id)) break true;
        } else false;
        if (!known) return c.malformed("hierarchy rule {s}: no rule of the deck has that id", .{id});
        for (src.rule.items[0..at]) |e| if (std.mem.eql(u8, e, id)) return c.malformed("hierarchy rule {s}: stated twice", .{id});
    }
    for (src.cell.items, 0..) |pattern, at| {
        for (src.cell.items[0..at]) |e| if (std.mem.eql(u8, e, pattern)) return c.malformed("hierarchy cell \"{s}\": stated twice", .{pattern});
    }
}

/// A waiver for a rule the deck does not have would waive nothing, silently.
/// Whether the deck states a rule of id `id`.
fn hasRule(doc: *const DeckSource, id: []const u8) bool {
    for (doc.rules.items) |r| if (std.mem.eql(u8, r.id, id)) return true;
    return false;
}

fn buildWaivers(c: Ctx, doc: *const DeckSource, layers: *const LayerTable) Error![]const tables.Waiver {
    for (doc.waivers.items, 0..) |w, at| {
        const known = for (doc.rules.items) |r| {
            if (std.mem.eql(u8, r.id, w.rule)) break true;
        } else false;
        if (!known) return c.malformed("waive {s}: no rule of the deck has that id", .{w.rule});
        for (doc.waivers.items[0..at]) |e| {
            if (std.mem.eql(u8, e.rule, w.rule) and std.mem.eql(u8, e.layer, w.layer)) return c.malformed("waive {s}: {s} is stated twice", .{ w.rule, w.layer });
        }
    }
    const out = try c.arena.alloc(tables.Waiver, doc.waivers.items.len);
    for (doc.waivers.items, out) |w, *o| {
        const user = try std.fmt.allocPrint(c.arena, "waive {s}", .{w.rule});
        const layer = try c.layerOf(layers, w.layer, user);
        o.* = .{ .rule = try c.strings.intern(c.gpa, w.rule), .layer = layer };
    }
    return out;
}

/// The models, checked: each `pex_tsv` a via cut once, each substrate port
/// and `pex_fill` layer a conductor, the substrate's own lines
/// (`checkSubstrateModels`), each fill layer once, each
/// `pex_exclude` marker a declared layer, each process effect on a
/// conductor (a `pex_via` on a cut) with declared masks and one sheet
/// source, each virtual fill layer drawn by a `fill` line.
fn checkPexModels(c: Ctx, models: *const tables.PexModels, layers: *const LayerTable, connectivity: tables.Connectivity, edits: *const tables.Edits) Error!void {
    for (models.tsv.items, 0..) |tsv, at| {
        const id = try c.layerOf(layers, tsv.layer, "pex_tsv");
        if (std.mem.indexOfScalar(LayerId, connectivity.via_cut, id) == null) return c.malformed("pex_tsv {s}: not a `connect via` cut layer", .{tsv.layer});
        for (models.tsv.items[0..at]) |e| if (std.mem.eql(u8, e.layer, tsv.layer)) return c.malformed("pex_tsv {s}: stated twice", .{tsv.layer});
    }
    if (models.substrate) |s| for (s.ports) |layer| {
        const id = try c.layerOf(layers, layer, "pex_substrate");
        if (std.mem.indexOfScalar(LayerId, connectivity.conductors, id) == null) return c.malformed("pex_substrate port {s}: not a `connect conductors` layer, so it holds no net", .{layer});
    };
    try checkSubstrateModels(c, models, layers, connectivity);
    for (models.exclude.items) |marker| _ = try c.layerOf(layers, marker, "pex_exclude");
    for (models.effects.items) |row| {
        const id = try c.layerOf(layers, row.layer, row.effect.word());
        if (std.mem.indexOfScalar(LayerId, connectivity.conductors, id) == null) return c.malformed("{s} {s}: not a `connect conductors` layer", .{ row.effect.word(), row.layer });
        if (row.effect == .colour) for (row.effect.colour.masks) |mask| {
            _ = try c.layerOf(layers, mask, "pex_colour mask");
        };
        if (row.effect == .sheet) for (models.effects.items) |e| if (e.effect == .colour and std.mem.eql(u8, e.layer, row.layer)) return c.malformed("pex_sheet and pex_colour {s}: two sheet resistances for one layer", .{row.layer});
    }
    for (models.via_effects.items) |row| {
        const id = try c.layerOf(layers, row.layer, "pex_via");
        if (std.mem.indexOfScalar(LayerId, connectivity.via_cut, id) == null) return c.malformed("pex_via {s}: not a `connect via` cut layer", .{row.layer});
    }
    // A pattern row describes a conductor; a pair's two layers each have
    // their own width row, and a spacing row extends its layer's.
    const t = &models.patterns;
    for (t.layer.items) |row| try conductorOf(c, layers, connectivity, row.layer, "pex_pattern");
    for (t.spacing.items) |row| if (!hasWidthRow(t, row.layer)) return c.malformed("pex_pattern {s} spacing: the layer has no width row", .{row.layer});
    for (t.pair.items) |row| for ([_][]const u8{ row.upper, row.lower }) |l| {
        if (!hasWidthRow(t, l)) return c.malformed("pex_pattern {s} over {s}: {s} has no width row", .{ row.upper, row.lower, l });
    };
    for (models.field.layers.items) |l| _ = try c.layerOf(layers, l, "pex_field");
    for (models.fill.items, 0..) |fill, at| {
        const id = try c.layerOf(layers, fill.layer, "pex_fill");
        if (std.mem.indexOfScalar(LayerId, connectivity.conductors, id) == null) return c.malformed("pex_fill {s}: not a `connect conductors` layer, so it holds no net", .{fill.layer});
        for (models.fill.items[0..at]) |e| if (std.mem.eql(u8, e.layer, fill.layer)) return c.malformed("pex_fill {s}: stated twice", .{fill.layer});
        const drawn = for (edits.fill.items) |f| (if (std.mem.eql(u8, f.layer, fill.layer)) break true) else false;
        if (fill.virtual and !drawn) return c.malformed("pex_fill {s} virtual: no `fill {s}` line draws it", .{ fill.layer, fill.layer });
        // A virtual square is a net of its own on one layer, drawn without
        // its ties and beside no second mask's fill.
        if (fill.virtual) for (edits.fill.items) |f| if (std.mem.eql(u8, f.layer, fill.layer) and (f.ground != null or f.masks.len > 0))
            return c.malformed("pex_fill {s} virtual: its `fill` line states {s}, which virtual fill does not draw; run `gpurify fill` and extract its output", .{ fill.layer, if (f.ground != null) "ground" else "masks" });
    }
}

/// Refuses `name` unless it is a `connect conductors` layer.
fn conductorOf(c: Ctx, layers: *const LayerTable, connectivity: tables.Connectivity, name: []const u8, statement: []const u8) Error!void {
    const id = try c.layerOf(layers, name, statement);
    if (std.mem.indexOfScalar(LayerId, connectivity.conductors, id) == null) return c.malformed("{s} {s}: not a `connect conductors` layer, so it holds no net", .{ statement, name });
}

/// Whether the tables state a width row for layer `name`.
fn hasWidthRow(t: *const @import("../cap_patterns.zig").CapPatterns, name: []const u8) bool {
    for (t.layer.items) |row| if (std.mem.eql(u8, row.layer, name)) return true;
    return false;
}

/// The `measure` rules, checked as a trust boundary for a source built in
/// code: each `measure` rule has one program and each program one rule, and
/// every node reads earlier nodes of its rule with the types it states.
fn checkMeasures(c: Ctx, doc: *const DeckSource) Error!void {
    const m = &doc.measures;
    const e = m.exprs.slice();
    for (doc.rules.items) |r| {
        const is_measure = std.mem.eql(u8, r.kind, "measure");
        const found = m.find(r.id);
        if (is_measure != (found != null)) return c.malformed("rule {s}: a `measure` rule and its program come together", .{r.id});
    }
    for (m.rules.items, 0..) |row, at| {
        if (m.find(row.rule).? != at) return c.malformed("rule {s}: two measure programs", .{row.rule});
        const ok_roots = row.require < e.tag.len and row.first <= row.require and (row.where == measure.no_node or (row.where >= row.first and row.where < row.require));
        if (!ok_roots) return c.malformed("rule {s}: the measure program's nodes are out of order", .{row.rule});
        switch (e.tag[row.require]) {
            .lt, .le, .gt, .ge, .eq, .ne => {},
            // A rule over nets or devices may require a bare condition.
            else => if (!(row.source.isErc() and e.ty[row.require].condition)) return c.malformed("rule {s}: `require` is not a comparison", .{row.rule}),
        }
        if (!(row.last >= row.require and row.last < e.tag.len)) return c.malformed("rule {s}: the measure program's nodes are out of order", .{row.rule});
        for (row.first..row.last + 1) |i| if (!nodeFits(e, row, @intCast(i))) return c.malformed("rule {s}: measure node {d} is malformed", .{ row.rule, i });
        if (row.props_len > measure.max_properties or row.props + row.props_len > m.properties.items.len) return c.malformed("rule {s}: its properties are out of range", .{row.rule});
        for (m.propertiesOf(row)) |prop| {
            const fits = prop.node >= row.first and prop.node <= row.last and !e.ty[prop.node].condition and e.ty[prop.node].length >= 0 and e.ty[prop.node].length <= 2;
            if (!fits) return c.malformed("rule {s}: property {s} is not a number of the rule", .{ row.rule, prop.name });
        }
    }
}

/// Whether node `i` reads only earlier nodes of its rule, names a column
/// of the rule's source, and has the type its operands give it.
fn nodeFits(e: expr.ExprTable, row: measure.MeasureRule, i: u32) bool {
    const n = e.node(i);
    const earlier = struct {
        fn f(r: measure.MeasureRule, at: u32, k: u32) bool {
            return k >= r.first and k < at;
        }
    }.f;
    switch (n.tag) {
        .number => return n.lhs < e.numbers.len and std.math.isFinite(e.numbers[n.lhs]),
        .column => return n.lhs < measure.columns.len and measure.columns[n.lhs].source == row.source and std.meta.eql(measure.columns[n.lhs].ty, n.ty),
        .select => {
            if (n.rhs + 1 >= e.extra.len) return false;
            const a = e.extra[n.rhs];
            const b = e.extra[n.rhs + 1];
            if (!(earlier(row, i, n.lhs) and earlier(row, i, a) and earlier(row, i, b) and e.ty[n.lhs].condition)) return false;
            return typeIs(expr.resultOf(.select, e.ty[a], e.ty[b]), n.ty);
        },
        else => {
            if (!earlier(row, i, n.lhs)) return false;
            if (n.tag.arity() == 1) return typeIs(expr.resultOf(n.tag, e.ty[n.lhs], e.ty[n.lhs]), n.ty);
            if (!earlier(row, i, n.rhs)) return false;
            return typeIs(expr.resultOf(n.tag, e.ty[n.lhs], e.ty[n.rhs]), n.ty);
        },
    }
}

fn typeIs(t: expr.Typing, ty: expr.Ty) bool {
    return t == .ok and std.meta.eql(t.ok, ty);
}

/// The edits, checked: every layer named is the deck's, and the layers an
/// edit draws on are drawn layers.
/// Refuses a `pex_reduce` method the extraction type leaves nothing for:
/// node elimination without resistance (`c`, `cc`), a time constant or a
/// pi model without capacitance (`r`), a coupling ratio without coupling.
fn checkReduction(c: Ctx, r: tables.Reduction, kind: tables.ExtractionKind, varied: bool) Error!void {
    const lumped = kind == .c or kind == .cc;
    if (lumped and (r.r_only or r.series_max_ohm != null or r.ticer_fs != null))
        return c.malformed("pex_reduce: r_only, series and ticer eliminate nodes through resistance, and `extraction {t}` keeps one node per net and no resistance", .{kind});
    if (kind == .r and (r.ticer_fs != null or r.pi))
        return c.malformed("pex_reduce: ticer and pi weigh capacitance, and `extraction r` keeps none; r_only reduces a resistance-only network exactly", .{});
    if (r.coupling_ratio > 0.0 and !kind.keepsCoupling())
        return c.malformed("pex_reduce coupling_ratio grounds the coupling below it, and `extraction {t}` keeps no coupling", .{kind});
    if (r.pi and kind != .rc)
        return c.malformed("pex_reduce pi writes each net as a pi model, which holds no coupling and needs resistance: it needs `extraction rc`, not `{t}`", .{kind});
    if (r.pi and varied)
        return c.malformed("pex_reduce pi: the deck states process corners or sensitivities, and a reduced net's pi model and delays are written for the nominal stack only", .{});
}

/// Every layer an edit names is declared and draws where it must. A
/// timing-aware `fill` line estimates the coupling it adds as the
/// analytical extraction does (E3006): the deck states a `coupling_halo`,
/// an `avoid` layer is a conductor, and each conductor it avoids has a
/// stack row with a thickness and a dielectric.
fn checkEdits(c: Ctx, edits: *const tables.Edits, layers: *const LayerTable, connectivity: tables.Connectivity, stack: *const tables.ProcessStack, extraction: tables.Extraction) Error!void {
    for (edits.fill.items) |fill| {
        try drawnLayer(c, layers, fill.layer, "fill");
        _ = try c.layerOf(layers, fill.density, "fill");
        for (fill.avoid) |layer| _ = try c.layerOf(layers, layer, "fill");
        for (fill.masks) |m| {
            _ = try c.layerOf(layers, m.layer, "fill masks");
            try drawnLayer(c, layers, m.fill, "fill masks");
        }
        if (fill.ground) |g| {
            try drawnLayer(c, layers, g.tie, "fill tie");
            if (fill.masks.len == 0) try tiedBy(c, layers, connectivity, g.tie, fill.layer);
            for (fill.masks) |m| try tiedBy(c, layers, connectivity, g.tie, m.fill);
        }
        if (fill.critical == null) continue;
        if (extraction.coupling_halo == null) return c.malformed("E3006: fill {s} critical: the deck states no `coupling_halo` on its `extraction` line, so no coupling reach is the deck's", .{fill.layer});
        var conductors: usize = 0;
        for (fill.avoid) |name| {
            const id = layers.id(c.strings, name).?;
            if (std.mem.indexOfScalar(LayerId, connectivity.conductors, id) == null) continue;
            conductors += 1;
            const row = @backingInt(id);
            const t = if (row < stack.thickness_nm.len) stack.thickness_nm[row] else 0;
            const k = if (row < stack.dielectric_k.len) stack.dielectric_k[row] else 0;
            if (!(t > 0 and k > 0)) return c.malformed("E3006: fill {s} critical: conductor {s} has no `pex` thickness and dielectric, so its coupling to fill cannot be estimated", .{ fill.layer, name });
        }
        if (conductors == 0) return c.malformed("E3006: fill {s} critical: no avoid layer is a `connect conductors` layer, so no net is near the fill", .{fill.layer});
    }
    for (edits.widen.items) |widen| try drawnLayer(c, layers, widen.layer, "widen");
}

/// Refuses a grounded `fill` whose cut layer joins its fill layer `on` to
/// no conductor (E3009).
fn tiedBy(c: Ctx, layers: *const LayerTable, connectivity: tables.Connectivity, tie: []const u8, on: []const u8) Error!void {
    if (edits_.tieOf(layers, connectivity, layers.id(c.strings, tie).?, layers.id(c.strings, on).?) != null) return;
    return c.malformed("E3009: fill {s} ground: no `connect via {s} [..]` joins {s}, or a conductor it is part of, to another conductor, so no cut ties a square to the net", .{ on, tie, on });
}

fn drawnLayer(c: Ctx, layers: *const LayerTable, name: []const u8, what: []const u8) Error!void {
    const id = try c.layerOf(layers, name, what);
    if (layers.isDerived(id)) return c.malformed("{s} {s}: a derived layer, which a layout cannot draw on", .{ what, name });
}

/// Each `matching` statement, its model interned: one per model, stating
/// something, every value positive and finite, and the model declared by a
/// `device` statement of each stated key's kind (a misspelt model would
/// leave its coefficients unknown, silently).
fn buildMatching(c: Ctx, doc: *const DeckSource) Error![]const tables.MatchingRow {
    const out = try c.arena.alloc(tables.MatchingRow, doc.matching.items.len);
    for (doc.matching.items, out, 0..) |row, *o, at| {
        for (doc.matching.items[0..at]) |e| if (std.mem.eql(u8, e.model, row.model)) return c.malformed("matching \"{s}\": stated twice", .{row.model});
        var stated: usize = 0;
        inline for (tables.matching_keys) |k| if (@field(row.stated, k.name)) |v| {
            stated += 1;
            if (!(v > 0.0 and std.math.isFinite(v))) return c.malformed("matching \"{s}\": {s} must be positive", .{ row.model, k.name });
            const declared = for (doc.devices.items) |d| {
                if (d.kind == k.kind and std.mem.eql(u8, d.model, row.model)) break true;
            } else false;
            if (!declared) return c.malformed("matching \"{s}\": {s} needs a `device {s}` statement with that model", .{ row.model, k.name, @tagName(k.kind) });
        };
        if (stated == 0) return c.malformed("matching \"{s}\": states nothing", .{row.model});
        o.* = .{ .model = try c.strings.intern(c.gpa, row.model), .basis = row.basis, .stated = row.stated };
    }
    return out;
}

/// Each `derived_supply` statement, its names interned: one per net, a
/// finite range whose min is at most its max, never made from itself.
fn buildDerivedSupplies(c: Ctx, doc: *const DeckSource) Error![]const tables.DerivedSupply {
    const out = try c.arena.alloc(tables.DerivedSupply, doc.derived_supplies.items.len);
    for (doc.derived_supplies.items, out, 0..) |row, *o, at| {
        for (doc.derived_supplies.items[0..at]) |e| if (std.mem.eql(u8, e.net, row.net)) return c.malformed("derived_supply \"{s}\": stated twice", .{row.net});
        if (!(std.math.isFinite(row.min_mv) and std.math.isFinite(row.max_mv) and row.min_mv <= row.max_mv)) return c.malformed("derived_supply \"{s}\": its range is not a finite min at most its max", .{row.net});
        if (row.from) |f| if (std.mem.eql(u8, f, row.net)) return c.malformed("derived_supply \"{s}\": made from itself", .{row.net});
        o.* = .{
            .net = try c.strings.intern(c.gpa, row.net),
            .min_mv = row.min_mv,
            .max_mv = row.max_mv,
            .from = if (row.from) |f| try c.strings.intern(c.gpa, f) else null,
        };
    }
    return out;
}

/// The stages, each rule id resolved to its stage.
fn buildStages(c: Ctx, doc: *const DeckSource) Error!tables.Stages {
    var names: std.ArrayList(StrId) = .empty;
    var of_rule: std.ArrayList(tables.StageOf) = .empty;
    var seen: std.StringHashMapUnmanaged(void) = .empty;
    for (doc.stages.items, 0..) |stage, at| {
        for (doc.stages.items[0..at]) |e| if (std.mem.eql(u8, e.name, stage.name)) return c.malformed("stage {s} is stated twice", .{stage.name});
        if (at > std.math.maxInt(u16)) return c.malformed("a deck has at most 65535 stages", .{});
        try names.append(c.arena, try c.strings.intern(c.gpa, stage.name));
        for (stage.rules.items) |id| {
            if (seen.contains(id)) return c.malformed("stage {s}: rule {s} is already in a stage", .{ stage.name, id });
            const known = for (doc.rules.items) |r| {
                if (std.mem.eql(u8, r.id, id)) break true;
            } else false;
            if (!known) return c.malformed("stage {s}: no rule {s}", .{ stage.name, id });
            try seen.put(c.arena, id, {});
            try of_rule.append(c.arena, .{ .rule = try c.strings.intern(c.gpa, id), .stage = @intCast(at) });
        }
    }
    return .{ .name = names.items, .of_rule = of_rule.items };
}

/// `pex_junction`, `pex_contact`, `pex_doping` and `pex_trench`: each needs
/// `pex_substrate` and a declared layer; a junction a conductor that is no
/// substrate port, a contact one of its ports; no `pex_tsv` layer a port
/// or a junction; at most
/// `substrate_regions` region lines.
fn checkSubstrateModels(c: Ctx, models: *const tables.PexModels, layers: *const LayerTable, connectivity: tables.Connectivity) Error!void {
    const ports: []const []const u8 = if (models.substrate) |s| s.ports else &.{};
    for (models.junctions.items) |j| {
        if (models.substrate == null) return c.malformed("pex_junction {s}: no pex_substrate states the silicon it sits in", .{j.layer});
        const id = try c.layerOf(layers, j.layer, "pex_junction");
        if (std.mem.indexOfScalar(LayerId, connectivity.conductors, id) == null) return c.malformed("pex_junction {s}: not a `connect conductors` layer, so it holds no net", .{j.layer});
        for (ports) |port| if (std.mem.eql(u8, port, j.layer)) return c.malformed("pex_junction {s}: also a pex_substrate port; a layer is a contact or a junction, not both", .{j.layer});
    }
    for (models.contacts.items) |k| {
        if (models.substrate == null) return c.malformed("pex_contact {s}: no pex_substrate states the silicon it contacts", .{k.layer});
        _ = try c.layerOf(layers, k.layer, "pex_contact");
        for (ports) |port| {
            if (std.mem.eql(u8, port, k.layer)) break;
        } else return c.malformed("pex_contact {s}: not a pex_substrate port", .{k.layer});
    }
    for (models.regions.items) |r| {
        const statement = if (std.math.isInf(r.ohm_cm)) "pex_trench" else "pex_doping";
        if (models.substrate == null) return c.malformed("{s} {s}: no pex_substrate states the silicon it changes", .{ statement, r.layer });
        _ = try c.layerOf(layers, r.layer, statement);
    }
    // A TSV's liner insulates it from the silicon, whose depletion around
    // it is its `pex_tsv` line's (extract/tsv.zig): it is no substrate
    // port, contact or junction, or the depletion would count twice.
    for (models.tsv.items) |tsv| {
        for (ports) |port| if (std.mem.eql(u8, port, tsv.layer)) return c.malformed("pex_tsv {s}: also a pex_substrate port; a TSV's liner insulates it from the silicon, its depletion is the pex_tsv line's", .{tsv.layer});
        for (models.junctions.items) |j| if (std.mem.eql(u8, j.layer, tsv.layer)) return c.malformed("pex_tsv {s}: also a pex_junction layer; a TSV's depletion is the pex_tsv line's", .{tsv.layer});
    }
    if (models.regions.items.len > substrate_regions) return c.malformed("{d} pex_doping and pex_trench lines; one deck states at most {d}", .{ models.regions.items.len, substrate_regions });
}
