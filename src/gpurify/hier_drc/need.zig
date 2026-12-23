//! Whether a run needs the flat store, and why: the one place that states
//! the condition under which a hierarchical run reads the hierarchy alone.
//! In: what the run will check (a `Plan`), the compiled deck, whether the
//! layout is a DEF, the hierarchy (null when its reader refused the
//! layout) and whether a root cell's label lies on a label layer. Out:
//! null when nothing the run does reads the flat store, else the first
//! reason it must be built, which the run prints.
//!
//! The flat store is skipped only when every one of these holds, each
//! read from the code that would otherwise read the flat store:
//! - the run is hierarchical (`root.modeOf`) and checks no LVS or PEX,
//!   which read the flat store; ERC, when selected, runs hierarchical too
//!   (its own mode, `Request.erc_mode`), reads no side input (intent,
//!   currents, power, switching activity bind to flat nets), and every
//!   rule of its deck routes per cell (`hier_erc.kinds.allCell`); load then
//!   checks those rules cell by cell before it settles (`erc_cells`); and no
//!   `unwritten .. devices` line, which an ERC run reports, names a derived layer;
//! - the caller reads no flat layout after the run: a heat map takes the
//!   die from it (`designExtent`), a derived-layer dump copies it;
//! - no temporary short labels are given: they bind to the flat layout's
//!   shapes (`short_labels.bindInto`);
//! - the layout is GDSII or OASIS: a DEF's reader flattens it into one
//!   cell, and its integration checks read the design;
//! - the deck has no custom or `measure` rule (both read the flat store),
//!   no waiver (`applyWaivers` covers a finding by its layer's flat
//!   shapes) and no black box (its pins become labels to bind);
//! - extraction cannot refuse or report: no MOS recogniser whose marker
//!   and source/drain conductor may overlap (both layers drawn and empty,
//!   or the conductor not a conductor), and no root label on a label
//!   layer (labels bind to nets, and a short between labelled nets fails
//!   every run, whatever is selected); with ERC selected, its cell-by-cell
//!   extraction refuses a cell's conducting channel in place of the first;
//! - the hierarchical reader accepts the layout;
//! - every DRC rule runs per cell (`ruleNeed`), when DRC is selected: a local kind
//!   (`kinds.route`), reading only drawn layers, free of slanted edges
//!   unless the kind measures any angle alike (`kinds.anyAngle`). A rule
//!   on a derived layer computed cell by cell (`localDerived`: booleans,
//!   selections, sizings and one figure's own measures of drawn layers,
//!   edges and their booleans and selections, or such layers of such
//!   layers in turn) runs per cell
//!   too, as does one reading a cell selection of a drawn layer
//!   (`in_cells`, `not_in_cells`), which the evaluation holds as a layer
//!   of its own (`select`), or figures holding a text (`with_text`). One that reads a derived polygon layer names its shapes by the
//!   flat store's numbers, which hold the derived polygon layers' rings
//!   after the drawn ones, layer by layer: they are counted cell by cell
//!   when every derived polygon layer up to the one it reads is computed
//!   so (`chainOf`) over drawn layers free of slanted edges, else the rule
//!   needs the flat store (`derived_ids`). An edge has no number.
//!
//! Every `Why` is reachable from `load`, and the reasons table in
//! tests/gpurify/hier_flatless.zig holds a case for each, checked at
//! compile time. A custom rule reaches it through a deck the binary
//! carries (`NamedDeck`, built with `DeckBuilder.custom`).
//!
//! Contents:
//! - `pub const max_derived`
//! - `pub const Request = struct { others, mode, layout_out, short_labels, drc, erc, erc_mode, erc_inputs }`, `pub const Why = enum`, `pub const Need = struct`,
//!   `Need.write(n: Need, w: *Writer, rs: *const RuleSet, strings: *const StrTable) Writer.Error!void`
//! - `pub const RuleLayers = struct`, `RuleLayers.slice(l: *const RuleLayers) []const LayerId`, `RuleLayers.derivedSlice(l: *const RuleLayers) []const LayerId`
//! - `pub fn flatNeed(request: Request, deck: *const CompiledDeck, def: bool, hs: ?*const HierStore, root_labelled: bool) ?Need`
//! - `pub fn deckNeed(request: Request, deck: *const CompiledDeck, def: bool) ?Need`
//! - `pub fn ruleNeed(rs: *const RuleSet, table: *const LayerTable, at: u32, hs: *const HierStore, layers: *RuleLayers) ?Why`
//! - `pub fn deckRuleNeed(rs: *const RuleSet, table: *const LayerTable, at: u32, drawn: u32) ?Why`
//! - `pub fn localDerived(table: *const LayerTable, layer: LayerId, drawn: u32) bool`
//! - `pub fn chainOf(table: *const LayerTable, layer: LayerId, drawn: u32, layers: *RuleLayers) bool`
//! - `pub fn drawnLayers(rs: *const RuleSet, layer_count: u32) u32`

const std = @import("std");
const Writer = std.Io.Writer;
const assert = std.debug.assert;
const geom = @import("geom");
const LayerId = geom.LayerId;
const StrTable = geom.StrTable;
const HierStore = geom.hier.HierStore;
const check = @import("check");
const CompiledDeck = check.deck.compile.CompiledDeck;
const LayerTable = @import("ingest").deck.LayerTable;
const onDerived = @import("ingest").deck.unwritten.onDerived;
const RuleSet = check.drc.RuleSet;
const layersOf = check.drc.rule_layers.layersOf;
const kinds = @import("kinds.zig");
const max_layers = @import("cells.zig").max_layers;
const root = @import("root.zig");
const Select = @import("../reads.zig").Select;
const Mode = root.Mode;
const erc_kinds = @import("../hier_erc/kinds.zig");

/// The derived layers one rule computes per frame, those it reads and
/// those they are made from: asap7's two-sided gate edges take eight,
/// ihp_sg13g2's Ant.h twenty (its `with_text` over a chain of nineteen).
/// A derived layer costs an evaluation nothing per cell.
pub const max_derived = 20;

/// What a run will do, as far as the flat store is concerned: what a
/// caller asks load for before the deck is read.
pub const Request = struct {
    /// LVS or PEX is selected.
    others: bool,
    /// The command line's mode for DRC, or for ERC when DRC is not
    /// selected; null leaves it to the deck (`root.modeOf`).
    mode: ?Mode,
    /// The caller reads the flat layout after the run (a heat map's die,
    /// a derived-layer dump).
    layout_out: bool = false,
    /// Temporary short labels are given (`Inputs.short_labels`); load
    /// sets it from its inputs.
    short_labels: bool = false,
    /// DRC is selected: its rules decide too (`ruleNeed`).
    drc: bool = true,
    /// ERC is selected, in `erc_mode` (null: the deck's).
    erc: bool = false,
    erc_mode: ?Mode = null,
    /// ERC reads design intent, currents, power or switching activity;
    /// load sets it from its inputs.
    erc_inputs: bool = false,
    /// The rules the run selects, when load may leave out the derived
    /// layers nothing in it reads (`reads.unreadOf`); null when something
    /// outside the deck may read any.
    select: ?Select = null,
};

/// Why a run builds the flat store; each names what reads it.
pub const Why = enum(u8) {
    flat_mode,
    other_checks,
    layout_output,
    short_labels,
    def_layout,
    custom_rule,
    measure_rule,
    waiver,
    black_box,
    conducting_channel,
    root_label,
    hierarchy_refused,
    flat_kind,
    derived_layer,
    derived_ids,
    slanted_layer,
    all_level_text,
    erc_rule,
    erc_inputs,
    erc_cells,
    unwritten_part,

    /// The reason, as the run prints it after "flattening: ".
    fn text(why: Why) []const u8 {
        return switch (why) {
            .flat_mode => "the run is flat",
            .other_checks => "ERC runs flat, or LVS or PEX is selected, and each reads the flat layout",
            .layout_output => "a heat map or a derived-layer dump is asked for, and each reads the flat layout",
            .short_labels => "temporary short labels are given, and they bind to the flat layout's shapes",
            .def_layout => "the layout is a DEF, which its reader flattens",
            .custom_rule => "the deck has a custom rule, which reads the flat layout",
            .measure_rule => "the deck has a measure rule, which reads the flat layout",
            .waiver => "the deck has a waiver, which covers findings by its layer's flat shapes",
            .black_box => "the deck names a black box, whose pins bind to nets",
            .conducting_channel => "a MOS recogniser's channel marker may overlap its source/drain conductor, which extraction refuses",
            .root_label => "a top-cell label lies on a label layer, and labels bind to nets",
            .hierarchy_refused => "the hierarchical reader refused the layout",
            .flat_kind => "its kind runs on the flat layout",
            .derived_layer => "it reads a derived layer",
            .derived_ids => "it reads a derived layer, whose shape numbers come from the flat layout",
            .slanted_layer => "it reads a layer with a slanted edge",
            .all_level_text => "the deck places every cell's text as a label (`layout text_depth all`), and labels bind to nets",
            .erc_rule => "an ERC rule's kind, or a `measure` rule, runs on the flat extraction",
            .erc_inputs => "ERC reads design intent, currents, power or switching activity, which bind to the flat layout's nets",
            .erc_cells => "ERC's rules could not be checked cell by cell without it",
            .unwritten_part => "an `unwritten .. devices` line names a derived layer, which only the flat layout holds",
        };
    }
};

/// The first reason found, and for a rule's reason its row in the deck's
/// DRC set.
pub const Need = struct {
    why: Why,
    rule: ?u32 = null,

    /// One line: the rule named first when there is one.
    pub fn write(n: Need, w: *Writer, rs: *const RuleSet, strings: *const StrTable) Writer.Error!void {
        if (n.rule) |at| {
            assert(at < rs.len());
            try w.print("rule {s}: ", .{strings.resolve(rs.id.items[at])});
        }
        try w.writeAll(n.why.text());
    }
};

/// The distinct drawn layers one rule reads, ascending: its own and the
/// operands of the derived layers it reads, those in `derived`. A cell
/// selection of a drawn layer is among `ids` too, after the drawn ones:
/// the evaluation holds its rings as a drawn layer's (`select`).
pub const RuleLayers = struct {
    ids: [max_layers]LayerId = undefined,
    len: u8 = 0,
    derived: [max_derived]LayerId = undefined,
    derived_len: u8 = 0,
    /// The highest derived polygon layer the rule reads: its findings name
    /// figures there, numbered after every derived polygon layer below it
    /// (`numberable`). Null for none.
    top: ?LayerId = null,

    comptime {
        assert(@sizeOf(RuleLayers) <= (max_layers + max_derived) * @sizeOf(LayerId) + 8);
    }

    pub fn slice(l: *const RuleLayers) []const LayerId {
        return l.ids[0..l.len];
    }

    /// The derived layers, ascending (`localDerived` each).
    pub fn derivedSlice(l: *const RuleLayers) []const LayerId {
        return l.derived[0..l.derived_len];
    }
};

/// Whether a run asked as `request` over `deck` reads the flat store
/// (module doc): null when it does not, else the first reason. `hs` is
/// the finished hierarchy, null when its reader refused the layout;
/// `root_labelled` whether a root cell's text lies on a label layer
/// (`ingest.layout.rootLabelsOn`).
pub fn flatNeed(request: Request, deck: *const CompiledDeck, def: bool, hs: ?*const HierStore, root_labelled: bool) ?Need {
    if (deckNeed(request, deck, def)) |n| return n;
    if (root_labelled) return .{ .why = .root_label };
    const h = hs orelse return .{ .why = .hierarchy_refused };
    // With ERC, load extracts each cell as it checks ERC's rules
    // (`hier_erc.checkCells`); that extraction refuses a conducting channel
    // as the flat one does, and load then builds the store.
    if (!request.erc and mayConduct(deck, h)) return .{ .why = .conducting_channel };
    var layers: RuleLayers = .{};
    if (request.drc) for (0..deck.drc.len()) |at| {
        if (ruleNeed(&deck.drc, &deck.deck.layers, @intCast(at), h, &layers)) |why| return .{ .why = why, .rule = @intCast(at) };
    };
    return null;
}

/// The part of `flatNeed` the layout does not enter: what is asked, the
/// layout's format and the deck. Null leaves the hierarchy to decide.
pub fn deckNeed(request: Request, deck: *const CompiledDeck, def: bool) ?Need {
    const d = &deck.deck;
    if (root.modeOf(request.mode, &d.hierarchy) == .flat) return .{ .why = .flat_mode };
    if (request.others) return .{ .why = .other_checks };
    if (request.erc) {
        if (root.modeOf(request.erc_mode, &d.hierarchy) != .hierarchical) return .{ .why = .other_checks };
        if (request.erc_inputs) return .{ .why = .erc_inputs };
        if (!erc_kinds.allCell(&deck.erc)) return .{ .why = .erc_rule };
        if (onDerived(d.unwritten, &d.layers)) return .{ .why = .unwritten_part };
    }
    if (request.layout_out) return .{ .why = .layout_output };
    if (request.short_labels) return .{ .why = .short_labels };
    if (def) return .{ .why = .def_layout };
    if (deck.custom.items.len != 0) return .{ .why = .custom_rule };
    if (deck.measures.items.len != 0) return .{ .why = .measure_rule };
    if (d.waivers.len != 0) return .{ .why = .waiver };
    if (d.lvs.blackbox.len != 0) return .{ .why = .black_box };
    if (d.layout.text_depth == .all) return .{ .why = .all_level_text };
    return null;
}

/// Why rule `at` of `rs` runs on the flat store, or null when it runs per
/// cell of `hs`, its layers then in `layers`: a local kind, every layer
/// drawn (below the first derived layer), and free of slanted edges unless
/// the kind measures at any angle alike (`kinds.anyAngle`): the other
/// kernels choose their method by the whole layer's angles, which one
/// cell's shapes do not show. A rule that also reads derived layers
/// computed cell by cell (`localDerived`) has those layers and every
/// derived layer they are made from in `layers.derived`, and the drawn
/// layers under them among `layers.ids`, which must then be free of
/// slanted edges whatever the kind; `derived_ids` when its figures'
/// numbers cannot be counted cell by cell (module doc): it runs per cell
/// only where the flat store gives them.
pub fn ruleNeed(rs: *const RuleSet, table: *const LayerTable, at: u32, hs: *const HierStore, layers: *RuleLayers) ?Why {
    assert(at < rs.len());
    const rule = rs.get(at);
    const drawn = drawnLayers(rs, hs.layer_count);
    if (kinds.haloOf(rule) == null) return .flat_kind;
    const why = collect(table, at, rs, drawn, layers);
    if (why == .derived_layer) return why;
    const any_angle = kinds.anyAngle(std.meta.activeTag(rule));
    const read = layersOf(rule);
    for (read.main ++ read.more) |maybe| if (maybe) |l| {
        if (@backingInt(l) < drawn and !any_angle and hs.isSlanted(l)) return .slanted_layer;
    };
    // A selection's operand, whatever the kind: derived layers may read it.
    for (layers.slice()) |l| {
        if (@backingInt(l) >= drawn and hs.isSlanted(sourceOf(table, l, drawn))) return .slanted_layer;
    }
    for (layers.derivedSlice()) |l| for (table.operands(l)) |o| {
        if (@backingInt(o) < drawn and hs.isSlanted(o)) return .slanted_layer;
    };
    // Numbered cell by cell, every lower layer's figures are counted.
    if (why == null) if (layers.top) |top| if (!numberable(table, top, drawn, hs)) return .derived_ids;
    // Every per-cell kind's row names its main layer (`layersOf`).
    assert(layers.len != 0);
    return why;
}

/// The part of `ruleNeed` the layout does not enter: `flat_kind`, or
/// `derived_layer` for a derived layer not computed cell by cell (or more
/// layers under it than a rule evaluates), or `derived_ids` when every
/// derived layer it reads is (`localDerived`) but a derived polygon layer
/// up to the highest it reads is not, so its figures' numbers come from
/// the flat store, for rule `at` of `rs` whose first `drawn` layers of
/// `table` are drawn; else null (the rule runs per cell unless a layer
/// under it is slanted).
pub fn deckRuleNeed(rs: *const RuleSet, table: *const LayerTable, at: u32, drawn: u32) ?Why {
    assert(at < rs.len());
    if (kinds.haloOf(rs.get(at)) == null) return .flat_kind;
    var layers: RuleLayers = .{};
    return collect(table, at, rs, drawn, &layers);
}

/// Whether derived layer `layer` of `table` (its first `drawn` layers
/// drawn) is computed cell by cell where a rule reads it: a boolean
/// (`and`, `or`, `not`) or a selection of whole figures (`interacting`,
/// `not_interacting`, either with a count, `inside`, `outside`, `overlapping`, `covering`,
/// `not_covering`: each relates a merged figure only to figures touching
/// it), or of one merged figure alone (`holes`, `extents`, `with_area`,
/// `with_width`, `rectangles`, `with_bbox`, `with_holes`: its filled holes, its box, or
/// the whole figure kept by its own measure, within its box; figures of
/// different frames have disjoint boxes), or a sizing (`sized`, whose
/// frames isolate boxes grown by the sizing: `cells.Eval.reach`), or the
/// `gaps` of one or two (frames grown by the gap likewise), of
/// polygon layers; or an edge
/// layer: a polygon layer's `edges`, an edge boolean, edges touching a
/// polygon layer or not (`interacting`), the part inside or outside one
/// (`part`), or one direction (`oriented`); over drawn layers or layers
/// computed so in turn. Or a cell selection of a drawn layer (`in_cells`,
/// `not_in_cells`): its rings, each kept by its placement path, which the
/// evaluation carries (`select`). Or the figures holding a text on a drawn
/// layer (`with_text`): each text isolates as a point its cell draws
/// (`cells.Eval.texting`). Each keeps only its operands' material or
/// boundary, merged figures whole, so the drawn layers under it bound the
/// result's halo. A polygon layer stores its figures by least vertex, so
/// the flat store's number of one is found from its least vertex
/// (tests/gpurify/hier_derived_order.zig); an edge has no number.
pub fn localDerived(table: *const LayerTable, layer: LayerId, drawn: u32) bool {
    assert(@backingInt(layer) >= drawn);
    return localUnder(table, layer, drawn, 1);
}

/// Derived layer `layer`'s chain, as a rule on it alone reads it: the
/// derived layers it is made from (itself included) and the drawn layers
/// under them, into `layers`, both ascending. False when it is not
/// computed cell by cell (`localDerived`) or the chain is longer than a
/// rule's lists hold.
pub fn chainOf(table: *const LayerTable, layer: LayerId, drawn: u32, layers: *RuleLayers) bool {
    layers.* = .{};
    if (!localDerived(table, layer, drawn) or !addChain(table, layer, drawn, layers)) return false;
    std.mem.sortUnstable(LayerId, layers.ids[0..layers.len], {}, layerLess);
    std.mem.sortUnstable(LayerId, layers.derived[0..layers.derived_len], {}, layerLess);
    // A cell selection is held as a layer, made from nothing derived.
    assert(layers.derived_len >= 1 or table.op(layer).? == .in_cells);
    return true;
}

/// How many of the deck's `layer_count` layers are drawn: the derived
/// ones follow them.
pub fn drawnLayers(rs: *const RuleSet, layer_count: u32) u32 {
    return if (rs.first_derived) |l| @min(@backingInt(l), layer_count) else layer_count;
}

// ---- private ----

/// Whether extraction's channel guard could refuse (`topology.channel`):
/// a MOS row whose source or drain terminal is a conductor, unless the
/// marker or that conductor is a drawn layer the layout leaves empty (the
/// guard skips an empty layer). A derived layer's emptiness is not known
/// without deriving it.
fn mayConduct(deck: *const CompiledDeck, hs: *const HierStore) bool {
    const d = &deck.deck;
    const r = &d.devices;
    assert(r.terminal_start.len == 0 or r.terminal_start.len == r.kind.len + 1);
    const drawn = drawnLayers(&deck.drc, hs.layer_count);
    for (r.kind, 0..) |kind, row| {
        if (kind != .mos) continue;
        const terminals = r.terminal[r.terminal_start[row]..r.terminal_start[row + 1]];
        // `mos` terminals are gate, source, drain, bulk.
        for (terminals[@min(1, terminals.len)..@min(3, terminals.len)]) |layer| {
            if (std.mem.findScalar(LayerId, d.connectivity.conductors, layer) == null) continue;
            const empty = for ([_]LayerId{ r.marker[row], layer }) |l| {
                if (@backingInt(l) < drawn and hs.firstId(l) == idEnd(hs, l)) break true;
            } else false;
            if (!empty) return true;
        }
    }
    assert(drawn <= hs.layer_count);
    return false;
}

fn idEnd(hs: *const HierStore, l: LayerId) u32 {
    return hs.layer_start.items[@backingInt(l) + 1];
}

/// `ruleNeed`'s layers of rule `at` without the layout: the drawn layers
/// it reads and those under its derived layers into `layers.ids`, the
/// derived layers and those they are made from into `layers.derived`,
/// both ascending (operands before what they make).
fn collect(table: *const LayerTable, at: u32, rs: *const RuleSet, drawn: u32, layers: *RuleLayers) ?Why {
    layers.len = 0;
    layers.derived_len = 0;
    layers.top = null;
    const read = layersOf(rs.get(at));
    for (read.main ++ read.more) |maybe| if (maybe) |l| {
        if (@backingInt(l) < drawn) {
            if (!addLayer(&layers.ids, &layers.len, l)) return .derived_layer;
            continue;
        }
        if (!localDerived(table, l, drawn)) return .derived_layer;
        if (!addChain(table, l, drawn, layers)) return .derived_layer;
        // A derived polygon layer the rule reads: its findings name its figures.
        if (!table.isEdges(l) and (layers.top == null or @backingInt(layers.top.?) < @backingInt(l))) layers.top = l;
    };
    std.mem.sortUnstable(LayerId, layers.ids[0..layers.len], {}, layerLess);
    std.mem.sortUnstable(LayerId, layers.derived[0..layers.derived_len], {}, layerLess);
    const top = layers.top orelse return null;
    return if (numberable(table, top, drawn, null)) null else .derived_ids;
}

/// Whether the flat numbers of `top`'s figures can be found without the
/// flat store: the flat store holds the derived polygon layers' rings
/// after the drawn ones, layer by layer, so every derived polygon layer up
/// to `top` must be counted, each through its chain (`chainOf`). With
/// `hs`, the drawn layers under each must also be free of slanted edges,
/// as a rule's must.
fn numberable(table: *const LayerTable, top: LayerId, drawn: u32, hs: ?*const HierStore) bool {
    assert(@backingInt(top) >= drawn and !table.isEdges(top));
    var chain: RuleLayers = .{};
    for (drawn..@as(u32, @backingInt(top)) + 1) |i| {
        const l: LayerId = @fromBackingInt(@as(u16, @intCast(i)));
        if (table.isEdges(l)) continue;
        if (!chainOf(table, l, drawn, &chain)) return false;
        if (hs) |h| for (chain.slice()) |o| if (h.isSlanted(sourceOf(table, o, drawn))) return false;
    }
    return true;
}

/// Adds derived layer `l` and, below it, every layer it is made from;
/// false when a list is full. Each layer is added once, so the recursion
/// is bounded by `max_derived` levels.
fn addChain(table: *const LayerTable, l: LayerId, drawn: u32, layers: *RuleLayers) bool {
    // A cell selection is held as a layer of its own (`select`).
    if (table.op(l).? == .in_cells) return addLayer(&layers.ids, &layers.len, l);
    if (std.mem.findScalar(LayerId, layers.derivedSlice(), l) != null) return true;
    if (!addLayer(&layers.derived, &layers.derived_len, l)) return false;
    const operands = table.operands(l);
    // `with_text` reads its second operand's texts, not its rings.
    const read = if (table.op(l).? == .with_text) operands[0..1] else operands;
    for (read) |o| {
        assert(@backingInt(o) < @backingInt(l));
        const ok = if (@backingInt(o) < drawn) addLayer(&layers.ids, &layers.len, o) else addChain(table, o, drawn, layers);
        if (!ok) return false;
    }
    return true;
}

/// `localDerived` of `layer`, `depth` derived layers down from the one a
/// rule reads: no deeper than a rule's derived layers can be.
fn localUnder(table: *const LayerTable, layer: LayerId, drawn: u32, depth: u32) bool {
    assert(depth >= 1);
    if (depth > max_derived) return false;
    const op = table.op(layer) orelse return false;
    if (table.isEdges(layer)) switch (op) {
        .edges, .@"and", .@"or", .not, .interacting, .part, .oriented => {},
        else => return false,
    } else switch (op) {
        .@"and", .@"or", .not, .interacting, .touching, .inside, .outside, .overlapping, .covering => {},
        // Of one merged figure alone, kept within its box.
        .holes, .extents, .with_area, .with_width, .rectangles, .with_bbox, .with_holes => {},
        // Past its box by at most the sizing or the gap, which frames isolate.
        .sized, .gaps => {},
        // A drawn layer's rings, each kept by its placement path (`select`).
        .in_cells => return @backingInt(table.operands(layer)[0]) < drawn,
        // Whole figures kept by the texts on a drawn layer, points of the
        // cells that draw them (`cells.Eval.texting`). A compiled
        // deck's text layer is drawn (its parser and lowering refuse a
        // derived one); a table built otherwise keeps such a rule flat.
        .with_text => if (@backingInt(table.operands(layer)[1]) >= drawn) return false,
        else => return false,
    }
    for (table.operands(layer)) |o| {
        assert(@backingInt(o) < @backingInt(layer));
        if (@backingInt(o) >= drawn and !localUnder(table, o, drawn, depth + 1)) return false;
    }
    return true;
}

/// The drawn layer whose rings `l` holds: itself, or a cell selection's
/// operand.
fn sourceOf(table: *const LayerTable, l: LayerId, drawn: u32) LayerId {
    if (@backingInt(l) < drawn) return l;
    assert(table.op(l).? == .in_cells);
    const o = table.operands(l)[0];
    assert(@backingInt(o) < drawn);
    return o;
}

/// Adds `l` to `ids[0..len.*]` unless there; false when full.
fn addLayer(ids: []LayerId, len: *u8, l: LayerId) bool {
    assert(len.* <= ids.len);
    if (std.mem.findScalar(LayerId, ids[0..len.*], l) != null) return true;
    if (len.* == ids.len) return false;
    ids[len.*] = l;
    len.* += 1;
    return true;
}

fn layerLess(_: void, a: LayerId, b: LayerId) bool {
    return @backingInt(a) < @backingInt(b);
}
