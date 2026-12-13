//! The lowering's second half: once layers, rules, connectivity and devices
//! are resolved, the parasitic stack and its corners, the stages, waivers,
//! boundary, `lvs` controls, the cold models and the `matching` statements
//! → the finished `Deck`. Ported from crates/ingest/src/deck/source.rs
//! (`build_stack`, `temperature_factor`, `build_corners`, `build_stages`,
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
const Deck = tables.Deck;
const LayerTable = @import("../layers.zig").LayerTable;
const source = @import("../source.zig");
const DeckSource = source.DeckSource;
const Error = @import("../diagnostic.zig").Error;
const Ctx = @import("root.zig").Ctx;
const lower_lvs = @import("lvs.zig");
const expr = @import("../expr.zig");
const measure = @import("../measure.zig");
const hierarchy = @import("../hierarchy.zig");
const recipe = @import("../recipe.zig");
const patterns = @import("../pattern.zig");

/// Lowers what follows the devices and assembles the deck, in Rust's order.
pub fn finish(c: Ctx, doc: *const DeckSource, layers: LayerTable, rules: tables.RuleTable, connectivity: tables.Connectivity, devices: tables.DeviceRecognition) Error!Deck {
    const stack = try buildStack(c, doc, &layers);
    const corners = try buildCorners(c, doc, stack, &layers);
    const stages = try buildStages(c, doc);
    const waivers = try buildWaivers(c, doc, &layers);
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
            row.* = .{ .layer = try c.layerOf(&layers, pex.layer, "pex"), .sheet_ohm_sq = pex.row.sheet_res_ohm_sq, .tc1 = tc[0], .tc2 = tc[1] };
        }
        break :blk .{ .operating_k = t.operating_k, .nominal_k = t.nominal_k, .rows = rows };
    } else null;
    try checkPexModels(c, &doc.pex_models, &layers, connectivity);
    try checkEdits(c, &doc.edits, &layers);
    for (doc.pex_models.device.items, 0..) |device, at| {
        const mos = for (doc.devices.items) |d| {
            if (std.mem.eql(u8, d.model, device.model) and d.kind == .mos) break true;
        } else false;
        if (!mos) return c.malformed("pex_device \"{s}\": no `device mos` statement has that model", .{device.model});
        for (doc.pex_models.device.items[0..at]) |d| if (std.mem.eql(u8, d.model, device.model)) return c.malformed("pex_device \"{s}\": stated twice", .{device.model});
    }
    const matching = try buildMatching(c, doc);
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
        .rules = rules,
        .connectivity = connectivity,
        .devices = devices,
        .matching = matching,
        .stack = stack,
        .temperature = if (doc.temperature) |t| .{ .raw = t.operating_k } else null,
        .temperature_law = temperature_law,
        .lvs = lvs,
        .extraction = doc.extraction orelse .{},
        .corners = corners,
        .stages = stages,
        .waivers = waivers,
        .boundary = boundary,
        .pex_models = doc.pex_models,
        .edits = doc.edits,
        .reports = doc.reports,
        .measures = doc.measures,
        .hierarchy = try hierarchy.lower(c.arena, &doc.hierarchy, c.strings, c.gpa),
        .recipes = recipes,
        .layermaps = doc.layermaps.items,
        .patterns = doc.patterns,
        .layout = .{ .duplicate_cells = doc.duplicate_cells orelse .refuse, .text_depth = doc.text_depth orelse .top },
    };
}

// ---- private ----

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
/// and `pex_fill` layer a conductor, each fill layer once.
fn checkPexModels(c: Ctx, models: *const tables.PexModels, layers: *const LayerTable, connectivity: tables.Connectivity) Error!void {
    for (models.tsv.items, 0..) |tsv, at| {
        const id = try c.layerOf(layers, tsv.layer, "pex_tsv");
        if (std.mem.indexOfScalar(LayerId, connectivity.via_cut, id) == null) return c.malformed("pex_tsv {s}: not a `connect via` cut layer", .{tsv.layer});
        for (models.tsv.items[0..at]) |e| if (std.mem.eql(u8, e.layer, tsv.layer)) return c.malformed("pex_tsv {s}: stated twice", .{tsv.layer});
    }
    if (models.substrate) |s| for (s.ports) |layer| {
        const id = try c.layerOf(layers, layer, "pex_substrate");
        if (std.mem.indexOfScalar(LayerId, connectivity.conductors, id) == null) return c.malformed("pex_substrate port {s}: not a `connect conductors` layer, so it holds no net", .{layer});
    };
    for (models.fill.items, 0..) |fill, at| {
        const id = try c.layerOf(layers, fill.layer, "pex_fill");
        if (std.mem.indexOfScalar(LayerId, connectivity.conductors, id) == null) return c.malformed("pex_fill {s}: not a `connect conductors` layer, so it holds no net", .{fill.layer});
        for (models.fill.items[0..at]) |e| if (std.mem.eql(u8, e.layer, fill.layer)) return c.malformed("pex_fill {s}: stated twice", .{fill.layer});
    }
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
            else => return c.malformed("rule {s}: `require` is not a comparison", .{row.rule}),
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
fn checkEdits(c: Ctx, edits: *const tables.Edits, layers: *const LayerTable) Error!void {
    for (edits.fill.items) |fill| {
        try drawnLayer(c, layers, fill.layer, "fill");
        _ = try c.layerOf(layers, fill.density, "fill");
        for (fill.avoid) |layer| _ = try c.layerOf(layers, layer, "fill");
    }
    for (edits.widen.items) |widen| try drawnLayer(c, layers, widen.layer, "widen");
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

/// The PEX stack, a column per parameter indexed by `LayerId`, each row's
/// sheet resistance moved from nominal to the operating temperature.
fn buildStack(c: Ctx, doc: *const DeckSource, layers: *const LayerTable) Error!tables.ProcessStack {
    if (doc.pex.items.len == 0) return .{};
    const stack = try zeroStack(c.arena, layers.len());
    for (doc.pex.items) |pex| {
        const name = try std.fmt.allocPrint(c.arena, "pex {s}", .{pex.layer});
        const factor = try temperatureFactor(c, name, doc.temperature, pex.row.tc);
        const at = @backingInt(try c.layerOf(layers, pex.layer, "pex"));
        stack.thickness_nm[at] = pex.row.thickness_nm;
        stack.height_nm[at] = pex.row.height_nm;
        stack.sheet_res_ohm_sq[at] = pex.row.sheet_res_ohm_sq * factor;
        stack.area_cap_af_um2[at] = pex.row.area_cap_af_um2;
        stack.fringe_cap_af_um[at] = pex.row.fringe_cap_af_um;
        stack.dielectric_k[at] = pex.row.dielectric_k;
    }
    return stack;
}

fn zeroStack(arena: Allocator, rows: usize) Allocator.Error!tables.ProcessStack {
    var stack: tables.ProcessStack = undefined;
    inline for (.{ "thickness_nm", "height_nm", "sheet_res_ohm_sq", "area_cap_af_um2", "fringe_cap_af_um", "dielectric_k" }) |f| {
        @field(stack, f) = try arena.alloc(f64, rows);
        @memset(@field(stack, f), 0);
    }
    return stack;
}

fn cloneStack(arena: Allocator, s: tables.ProcessStack) Allocator.Error!tables.ProcessStack {
    var out: tables.ProcessStack = undefined;
    inline for (.{ "thickness_nm", "height_nm", "sheet_res_ohm_sq", "area_cap_af_um2", "fringe_cap_af_um", "dielectric_k" }) |f| {
        @field(out, f) = try arena.dupe(f64, @field(s, f));
    }
    return out;
}

/// The factor `1 + tc1·ΔT + tc2·ΔT²` (the ngspice resistor law) moving a
/// sheet resistance stated at nominal to the operating temperature; 1
/// without a temperature. Refuses coefficients without a temperature, a
/// temperature without coefficients, and a factor that is not positive.
fn temperatureFactor(c: Ctx, name: []const u8, temperature: ?source.Temperature, tc: ?[2]f64) Error!f64 {
    const t = temperature orelse {
        if (tc == null) return 1.0;
        return c.malformed("{s}: tc1 and tc2 need a `temperature` statement to say how far from nominal the run is", .{name});
    };
    const coefficients = tc orelse return c.malformed("{s}: the deck states a temperature, so the row needs tc1 and tc2 (0/K and 0/K2 for a resistance that does not vary)", .{name});
    const delta = t.operating_k - t.nominal_k;
    const factor = 1.0 + coefficients[0] * delta + coefficients[1] * delta * delta;
    if (std.math.isFinite(factor) and factor > 0.0) return factor;
    return c.malformed("{s}: tc1 and tc2 scale its resistance by {d} at the deck's temperature; a resistance stays positive", .{ name, factor });
}

/// Each corner's stack: the nominal one with the corner's stated values in
/// place, corners in the order the deck first names them; a corner's
/// `sheet` moves to the operating temperature by its own `tc1`/`tc2` where
/// it gives both, else by the row's.
fn buildCorners(c: Ctx, doc: *const DeckSource, nominal: tables.ProcessStack, layers: *const LayerTable) Error![]const tables.ProcessCorner {
    var corners: std.ArrayList(tables.ProcessCorner) = .empty;
    var stated: std.ArrayList(std.ArrayList(tables.CornerStated)) = .empty;
    for (doc.corners.items) |line| {
        const name = try std.fmt.allocPrint(c.arena, "corner {s} {s}", .{ line.corner, line.layer });
        const base = for (doc.pex.items) |pex| {
            if (std.mem.eql(u8, pex.layer, line.layer)) break pex.row;
        } else return c.malformed("corner {s}: layer {s} has no pex row to vary", .{ line.corner, line.layer });
        const any = for (line.values) |v| {
            if (v != null) break true;
        } else false;
        if (!any) return c.malformed("{s}: states nothing", .{name});
        const at = for (corners.items, 0..) |corner, i| {
            if (std.mem.eql(u8, c.strings.resolve(corner.name), line.corner)) break i;
        } else blk: {
            try corners.append(c.arena, .{ .name = try c.strings.intern(c.gpa, line.corner), .stack = try cloneStack(c.arena, nominal), .stated = &.{} });
            try stated.append(c.arena, .empty);
            break :blk corners.items.len - 1;
        };
        const layer = try c.layerOf(layers, line.layer, name);
        for (stated.items[at].items) |s| if (s.layer == layer) return c.malformed("{s}: the layer is stated twice", .{name});
        try stated.items[at].append(c.arena, .{ .layer = layer, .values = line.values });
        const stack = corners.items[at].stack;
        const row = @backingInt(layer);
        const columns = [_][]f64{ stack.thickness_nm, stack.height_nm, stack.sheet_res_ohm_sq, stack.dielectric_k, stack.area_cap_af_um2, stack.fringe_cap_af_um };
        for (columns, line.values[0..6]) |column, value| if (value) |v| {
            column[row] = v;
        };
        const tc: ?[2]f64 = if (line.values[6] != null and line.values[7] != null)
            .{ line.values[6].?, line.values[7].? }
        else if (line.values[6] == null and line.values[7] == null)
            base.tc
        else
            return c.malformed("{s}: gives one of tc1 and tc2; give both, or neither", .{name});
        stack.sheet_res_ohm_sq[row] = (line.values[2] orelse base.sheet_res_ohm_sq) * try temperatureFactor(c, name, doc.temperature, tc);
    }
    for (corners.items, stated.items) |*corner, s| corner.stated = s.items;
    return corners.items;
}
