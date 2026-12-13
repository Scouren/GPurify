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
//! - the run is hierarchical (`root.modeOf`) and checks DRC alone: ERC, LVS
//!   and PEX read the flat store;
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
//!   every run, whatever is selected);
//! - the hierarchical reader accepts the layout;
//! - every DRC rule runs per cell (`ruleNeed`): a local kind
//!   (`kinds.route`), reading only drawn layers, free of slanted edges
//!   unless the kind measures any angle alike (`kinds.anyAngle`).
//!
//! Every `Why` is reachable from `load`, and the reasons table in
//! tests/gpurify/hier_flatless.zig holds a case for each, checked at
//! compile time. A custom rule reaches it through a deck the binary
//! carries (`NamedDeck`, built with `DeckBuilder.custom`).
//!
//! Contents:
//! - `pub const Request = struct { others, mode, layout_out, short_labels }`, `pub const Why = enum`, `pub const Need = struct`,
//!   `Need.write(n: Need, w: *Writer, rs: *const RuleSet, strings: *const StrTable) Writer.Error!void`
//! - `pub const RuleLayers = struct`, `RuleLayers.slice(l: *const RuleLayers) []const LayerId`
//! - `pub fn flatNeed(request: Request, deck: *const CompiledDeck, def: bool, hs: ?*const HierStore, root_labelled: bool) ?Need`
//! - `pub fn deckNeed(request: Request, deck: *const CompiledDeck, def: bool) ?Need`
//! - `pub fn ruleNeed(rs: *const RuleSet, at: u32, hs: *const HierStore, layers: *RuleLayers) ?Why`
//! - `pub fn deckRuleNeed(rs: *const RuleSet, at: u32, drawn: u32) ?Why`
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
const RuleSet = check.drc.RuleSet;
const layersOf = check.drc.rule_layers.layersOf;
const kinds = @import("kinds.zig");
const max_layers = @import("cells.zig").max_layers;
const root = @import("root.zig");
const Mode = root.Mode;

/// What a run will do, as far as the flat store is concerned: what a
/// caller asks load for before the deck is read.
pub const Request = struct {
    /// ERC, LVS or PEX is selected.
    others: bool,
    /// The command line's DRC mode; null leaves it to the deck (`root.modeOf`).
    mode: ?Mode,
    /// The caller reads the flat layout after the run (a heat map's die,
    /// a derived-layer dump).
    layout_out: bool = false,
    /// Temporary short labels are given (`Inputs.short_labels`); load
    /// sets it from its inputs.
    short_labels: bool = false,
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
    slanted_layer,

    /// The reason, as the run prints it after "flattening: ".
    fn text(why: Why) []const u8 {
        return switch (why) {
            .flat_mode => "the run is flat",
            .other_checks => "ERC, LVS or PEX is selected, and each reads the flat layout",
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
            .slanted_layer => "it reads a layer with a slanted edge",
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

/// The distinct layers one rule reads, ascending.
pub const RuleLayers = struct {
    ids: [max_layers]LayerId = undefined,
    len: u8 = 0,

    pub fn slice(l: *const RuleLayers) []const LayerId {
        return l.ids[0..l.len];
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
    if (mayConduct(deck, h)) return .{ .why = .conducting_channel };
    var layers: RuleLayers = .{};
    for (0..deck.drc.len()) |at| {
        if (ruleNeed(&deck.drc, @intCast(at), h, &layers)) |why| return .{ .why = why, .rule = @intCast(at) };
    }
    return null;
}

/// The part of `flatNeed` the layout does not enter: what is asked, the
/// layout's format and the deck. Null leaves the hierarchy to decide.
pub fn deckNeed(request: Request, deck: *const CompiledDeck, def: bool) ?Need {
    const d = &deck.deck;
    if (root.modeOf(request.mode, &d.hierarchy) == .flat) return .{ .why = .flat_mode };
    if (request.others) return .{ .why = .other_checks };
    if (request.layout_out) return .{ .why = .layout_output };
    if (request.short_labels) return .{ .why = .short_labels };
    if (def) return .{ .why = .def_layout };
    if (deck.custom.items.len != 0) return .{ .why = .custom_rule };
    if (deck.measures.items.len != 0) return .{ .why = .measure_rule };
    if (d.waivers.len != 0) return .{ .why = .waiver };
    if (d.lvs.blackbox.len != 0) return .{ .why = .black_box };
    return null;
}

/// Why rule `at` of `rs` runs on the flat store, or null when it runs per
/// cell of `hs`, its layers then in `layers`: a local kind, every layer
/// drawn (below the first derived layer), and free of slanted edges unless
/// the kind measures at any angle alike (`kinds.anyAngle`): the other
/// kernels choose their method by the whole layer's angles, which one
/// cell's shapes do not show.
pub fn ruleNeed(rs: *const RuleSet, at: u32, hs: *const HierStore, layers: *RuleLayers) ?Why {
    assert(at < rs.len());
    const rule = rs.get(at);
    const drawn = drawnLayers(rs, hs.layer_count);
    if (deckRuleNeed(rs, at, drawn)) |why| return why;
    const any_angle = kinds.anyAngle(std.meta.activeTag(rule));
    layers.len = 0;
    const read = layersOf(rule);
    for (read.main ++ read.more) |maybe| if (maybe) |l| {
        if (std.mem.findScalar(LayerId, layers.slice(), l) != null) continue;
        if (@backingInt(l) >= drawn) return .derived_layer;
        if (!any_angle and hs.isSlanted(l)) return .slanted_layer;
        assert(layers.len < max_layers);
        layers.ids[layers.len] = l;
        layers.len += 1;
    };
    // Every per-cell kind's row names its main layer (`layersOf`).
    assert(layers.len != 0);
    std.mem.sortUnstable(LayerId, layers.ids[0..layers.len], {}, layerLess);
    return null;
}

/// The part of `ruleNeed` the layout does not enter: `flat_kind` or
/// `derived_layer` for rule `at` of `rs` whose first `drawn` layers are
/// drawn, else null (the rule runs per cell unless a layer it reads is
/// slanted).
pub fn deckRuleNeed(rs: *const RuleSet, at: u32, drawn: u32) ?Why {
    assert(at < rs.len());
    const rule = rs.get(at);
    if (kinds.haloOf(rule) == null) return .flat_kind;
    const read = layersOf(rule);
    for (read.main ++ read.more) |maybe| if (maybe) |l| {
        if (@backingInt(l) >= drawn) return .derived_layer;
    };
    return null;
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

fn layerLess(_: void, a: LayerId, b: LayerId) bool {
    return @backingInt(a) < @backingInt(b);
}
