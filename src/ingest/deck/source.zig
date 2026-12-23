//! A deck as names: what the parser reads, what a deck built in code holds,
//! and what the printer writes, before `lower` resolves it to a `Deck`.
//! Every value is already in its engine unit (lengths in grid units of the
//! layout grid the deck was read for), but layers, models and rule ids are
//! still names. Every list grows in the arena its owner was built in.
//! Ported from crates/ingest/src/deck/source.rs (types) and mod.rs (`LvsSrc`).
//!
//! Contents:
//! - `pub const DeckSource`, `DrawnLayer`, `DerivedSupplySource`, `PexRow`, `Temperature`, `StageSource`, `WaiverSource`, `KeyedWaiverSource`
//! - `pub const CornerSource`, `CornerState`, `SensitivitySource`, `DerivedSource`, `RuleSource`, `NamedSource`, `ParamSource`
//! - `pub const ConnectivitySource`, `ViaSource`, `LabelSource`, `DeviceSource`, `MatchingSource`, `StackSource`
//! - `pub const LvsSrc`, `ToleranceSrc`, `RangeSrc`, `CountSrc`, `LdeSrc`, `LdeWellSrc`, `ModelPin`, `NamePair`, `SwappableSrc`,
//!   `LvsSrc.defaultTolerance(s: *LvsSrc, fraction: f64) ?[]const u8`,
//!   `LvsSrc.addBlackbox(s: *LvsSrc, arena: Allocator, pattern: []const u8, side: FilterSides) Allocator.Error!?[]const u8`,
//!   `LvsSrc.addSwappable(s: *LvsSrc, arena: Allocator, cell: []const u8, pins: []const []const u8) Allocator.Error!?[]const u8`,
//!   `LvsSrc.addSupply(s: *LvsSrc, arena: Allocator, names: []const []const u8) Allocator.Error!?[]const u8`,
//!   `LvsSrc.addRail(s: *LvsSrc, arena: Allocator, ground: bool, names: []const []const u8) Allocator.Error!?[]const u8`,
//!   `LvsSrc.filterUnused(s: *LvsSrc, arena: Allocator, options: []const UnusedFilter, sides: FilterSides) Allocator.Error!?[]const u8`
//! - `pub const TargetSrc`, `ReduceSrc`, `GateSrc`, `MergeSrc`, `MergeNodeSrc`, `TraceSrc`, `FilterSrc`: the compare controls' rows by name

const std = @import("std");
const Allocator = std.mem.Allocator;
const geom = @import("geom");
const Dbu = geom.Dbu;
const tables = @import("tables.zig");
const DerivedOp = @import("layers.zig").DerivedOp;
const ParamValue = tables.ParamValue;
const UnusedFilter = tables.UnusedFilter;
const FilterSides = tables.FilterSides;
const Measures = @import("measure.zig").Measures;
const props = @import("props.zig");
const HierarchySource = @import("hierarchy.zig").HierarchySource;
const RecipeSource = @import("recipe.zig").RecipeSource;
const Patterns = @import("pattern.zig").Patterns;
const UnwrittenSource = @import("unwritten.zig").UnwrittenSource;

/// A whole deck by name, in statement order.
pub const DeckSource = struct {
    /// Drawn layers; their ids are assigned ascending by name.
    layers: std.ArrayList(DrawnLayer) = .empty,
    /// `ignore gds(L, D)` pairs: distinct, none a drawn layer's.
    ignored: std.ArrayList([2]u16) = .empty,
    /// The `unwritten` statements, in deck order.
    unwritten: std.ArrayList(UnwrittenSource) = .empty,
    /// Derived layers in declaration order, which is their id order; inner
    /// operations of a nested expression named `<layer>#k` (post-order) and
    /// a layer expression inside a rule `<rule id>@k`.
    derived: std.ArrayList(DerivedSource) = .empty,
    /// Text and cell-name patterns, indexed by `with_text`'s `text` and
    /// `in_cells`' `first..first + count`.
    texts: std.ArrayList([]const u8) = .empty,
    /// Every rule, in deck order (a `for` loop's in iteration order).
    rules: std.ArrayList(RuleSource) = .empty,
    connectivity: ConnectivitySource = .{},
    devices: std.ArrayList(DeviceSource) = .empty,
    /// The `matching` statements, one per model.
    matching: std.ArrayList(MatchingSource) = .empty,
    /// The `pex` rows, each a layer name and its values.
    pex: std.ArrayList(PexRow) = .empty,
    /// `temperature T nominal T0`, kelvin, both positive.
    temperature: ?Temperature = null,
    lvs: LvsSrc = .{},
    extraction: ?tables.Extraction = null,
    /// The `resistance` statement; the default with none.
    resistance: tables.Resistance = .{},
    corners: std.ArrayList(CornerSource) = .empty,
    /// The `corner <name> temperature|bias|shift` lines (P19, P20, P22).
    corner_states: std.ArrayList(CornerState) = .empty,
    /// Every corner name in the order a `corner` line first names it.
    corner_names: std.ArrayList([]const u8) = .empty,
    /// The `sensitivity` lines (P23).
    sensitivities: std.ArrayList(SensitivitySource) = .empty,
    /// The `stage` lines, each with the ids of the rules written after it.
    stages: std.ArrayList(StageSource) = .empty,
    waivers: std.ArrayList(WaiverSource) = .empty,
    /// The `waive <rule> net|device|path` lines, in deck order.
    keyed_waivers: std.ArrayList(KeyedWaiverSource) = .empty,
    /// `boundary <layer>`.
    boundary: ?[]const u8 = null,
    /// The `derived_supply` statements, one per net, in deck order.
    derived_supplies: std.ArrayList(DerivedSupplySource) = .empty,
    /// `netlist_scale <length>`, nm.
    netlist_scale_nm: ?f64 = null,
    /// The word `all` after it.
    netlist_scale_all: bool = false,
    /// `netlist_positional_wl`.
    netlist_positional_wl: bool = false,
    pex_models: tables.PexModels = .{},
    edits: tables.Edits = .{},
    reports: tables.Reports = .{},
    /// The `measure` rules' programs (D50, D55); each rule's row is in `rules`.
    measures: Measures = .{},
    /// The device property programs, macros and device lines' (L11).
    programs: props.Programs = .{},
    /// The `hierarchy` statements, as written.
    hierarchy: HierarchySource = .{},
    /// The `recipe` statements, as written (D56).
    recipes: std.ArrayList(RecipeSource) = .empty,
    /// The layer-map files the `layermap` lines read, in reading order;
    /// their rows are already in `layers`.
    layermaps: std.ArrayList([]const u8) = .empty,
    /// The `pattern` statements, as written.
    patterns: Patterns = .{},
    /// `layout duplicate_cells <policy>`; null when the deck states none.
    duplicate_cells: ?tables.DuplicateCells = null,
    /// `layout text_depth <top|all>`; null when the deck states none.
    text_depth: ?tables.TextDepth = null,
    /// `layout select_text_depth <top|all>`; null when the deck states none.
    select_text_depth: ?tables.TextDepth = null,
    /// `layout text_cut "<characters>"`, as written.
    text_cut: ?[]const u8 = null,
    /// `layout text_replace "<characters>" "<character>"`, as written.
    text_replace: ?[2][]const u8 = null,
    /// `layout text_numeric <keep|ignore>`.
    text_numeric: ?tables.TextNumeric = null,
};

pub const DrawnLayer = struct { name: []const u8, stream: [2]u16 };

/// One `derived_supply` statement: the net, its range in mV (min <= max),
/// and the supply it is made from, if stated.
pub const DerivedSupplySource = struct { net: []const u8, min_mv: f64, max_mv: f64, from: ?[]const u8 = null };
pub const PexRow = struct { layer: []const u8, row: StackSource };
pub const Temperature = struct { operating_k: f64, nominal_k: f64 };
pub const StageSource = struct { name: []const u8, rules: std.ArrayList([]const u8) = .empty };
pub const WaiverSource = struct { rule: []const u8, layer: []const u8 };
/// `waive <rule> net "<glob>"`, `device "<glob>"` or `path (x, y) (x, y)`.
pub const KeyedWaiverSource = struct { rule: []const u8, key: tables.WaiverKey };

/// One `corner` line: `corner <corner> <layer> <key> <value> ..`.
pub const CornerSource = struct { corner: []const u8, layer: []const u8, values: tables.CornerValues };

/// One `corner <corner> temperature <T>`, `corner <corner> bias <layer>
/// <width change>` or `corner <corner> shift <layer> <dx> <dy>` line;
/// lengths in grid units of the layout grid.
pub const CornerState = struct {
    corner: []const u8,
    state: union(enum) {
        /// Kelvin.
        temperature_k: f64,
        /// Each edge of the layer moves out by `per_side` (in by a negative one).
        bias: struct { layer: []const u8, per_side: Dbu },
        /// The layer moves by `(dx, dy)`.
        shift: struct { layer: []const u8, dx: Dbu, dy: Dbu },
    },
};

/// One `sensitivity <layer> <parameter> step <step>` line: `step` in nm
/// for a length (`width`: the whole width change, both edges), a ratio for
/// `dielectric`.
pub const SensitivitySource = struct { layer: []const u8, parameter: tables.SensitivityParameter, step: f64 };

/// One derived layer: `name = layers[0] op layers[1] ..`.
pub const DerivedSource = struct {
    name: []const u8,
    op: DerivedOp,
    /// The operands, each a layer declared before this one.
    layers: []const []const u8,
};

/// One rule: an engine kind with its layers and named parameters.
pub const RuleSource = struct {
    /// Unique in the deck.
    id: []const u8,
    /// The engine kind name (`min_width`).
    kind: []const u8,
    /// The layer arguments in the order the engine kind takes them.
    layers: []const []const u8,
    /// The parameters by engine name; a list is one row per element, `none` no row.
    params: []const NamedSource,
};

pub const NamedSource = struct { name: []const u8, value: ParamSource };

/// A parameter value: converted, or a name still to resolve.
pub const ParamSource = union(enum) {
    /// A value in its engine unit; never `.layer` or `.model`.
    value: ParamValue,
    /// A layer, by name.
    layer: []const u8,
    /// A quoted name: a device model, or for a `names` param a name that is not one.
    model: []const u8,
};

/// The `connect` statements.
pub const ConnectivitySource = struct {
    conductors: std.ArrayList([]const u8) = .empty,
    intra_layer_touch: bool = false,
    global: std.ArrayList([]const u8) = .empty,
    vias: std.ArrayList(ViaSource) = .empty,
    /// `connect soft_via <cut> [<upper>, <lower>]`, `below` empty.
    soft_vias: std.ArrayList(ViaSource) = .empty,
    labels: std.ArrayList(LabelSource) = .empty,
    /// The `pex <layer> sheet unstated` lines (lower/unstated.zig).
    unstated: std.ArrayList([]const u8) = .empty,
};

/// `connect via <layer> [<a>, <b>, <below>...]`: the cut joins `a` to `b`,
/// and to each layer of `below` where it lies outside `b` and every layer
/// of `below` before it (catalog LVS-007).
pub const ViaSource = struct {
    layer: []const u8,
    connects: [2][]const u8,
    /// Lower layers past `connects[1]`, in order; empty for a plain via.
    below: []const []const u8 = &.{},
};
/// `connect label <layer> names <conductor>`.
pub const LabelSource = struct { layer: []const u8, names: []const u8 };

/// One `device` statement.
pub const DeviceSource = struct {
    kind: tables.DeviceKind,
    marker: []const u8,
    model: []const u8,
    /// In role order (`DeviceRecognition`).
    terminals: []const []const u8,
    value: tables.DeviceValue = .{},
    /// `fins <layer>`: a `mos` sized by the fins under its channel.
    fins: ?[]const u8 = null,
    /// `measure edges`.
    measure: tables.DeviceGeometry = .box,
    /// `subckt`: the model is a subcircuit, called by an `X` card.
    subckt: bool = false,
    /// `properties ..`: the program computing its named properties (L11).
    properties: ?props.Call = null,
};

/// One `matching` statement: `matching "<model>" pair|single <key> <value> ..`.
pub const MatchingSource = struct { model: []const u8, basis: tables.MatchingBasis, stated: tables.Matching };

/// One `pex` row in `ProcessStack`'s units; 0.0 is "not stated", the sheet
/// resistance at the deck's nominal temperature.
pub const StackSource = struct {
    thickness_nm: f64 = 0,
    height_nm: f64 = 0,
    sheet_res_ohm_sq: f64 = 0,
    area_cap_af_um2: f64 = 0,
    fringe_cap_af_um: f64 = 0,
    dielectric_k: f64 = 0,
    side_k: f64 = 0,
    /// `(tc1 per K, tc2 per K²)`, together or not at all.
    tc: ?[2]f64 = null,
    /// `dielectric_tc`, per K: the permittivity's first-order temperature
    /// coefficient, which moves the row's `dielectric`, `area_cap` and
    /// `fringe_cap` together (P19); null for one that does not move.
    dielectric_tc: ?f64 = null,
};

/// The `lvs` statements as written, models unresolved.
pub const LvsSrc = struct {
    default_tolerance: ?f64 = null,
    tolerance: std.ArrayList(ToleranceSrc) = .empty,
    /// `(model, parameter)`, the parameter lowercase.
    ignore_parameter: std.ArrayList(NamePair) = .empty,
    asymmetric: std.ArrayList([]const u8) = .empty,
    /// `(model, pin, pin)`, the pins as written.
    permute: std.ArrayList(ModelPin) = .empty,
    ignore: std.ArrayList([]const u8) = .empty,
    ignore_shorted: std.ArrayList([]const u8) = .empty,
    ports_by_name: bool = false,
    range: std.ArrayList(RangeSrc) = .empty,
    /// `lvs topology`, once: true relaxed, false strict.
    topology: ?bool = null,
    connect_implicit: std.ArrayList([]const u8) = .empty,
    connect_explicit: std.ArrayList([]const []const u8) = .empty,
    /// Ohms.
    max_res: ?f64 = null,
    /// aF as the deck states it.
    min_caps: ?f64 = null,
    /// `(layout label, reference net)`.
    same_nets: std.ArrayList(NamePair) = .empty,
    count: std.ArrayList(CountSrc) = .empty,
    recognize_gates: bool = false,
    split_gates: bool = false,
    blackbox: std.ArrayList([]const u8) = .empty,
    /// The side each `blackbox` pattern boxes, parallel to it.
    blackbox_side: std.ArrayList(FilterSides) = .empty,
    /// `lvs swappable` rows, a pin in one row of its cell at most.
    swappable: std.ArrayList(SwappableSrc) = .empty,
    filter_unused: std.ArrayList(UnusedFilter) = .empty,
    supply: std.ArrayList([]const u8) = .empty,
    /// `lvs power` and `lvs ground` names, each once, in neither list twice.
    power: std.ArrayList([]const u8) = .empty,
    ground: std.ArrayList([]const u8) = .empty,
    abort_on_supply_error: bool = false,
    /// `lvs virtual_connect colon` and `lvs virtual_connect report`.
    virtual_colon: bool = false,
    virtual_report: bool = false,
    /// `lvs must_join_all_ports`.
    must_join_all_ports: bool = false,
    /// `lvs port_text <layer> ...`: text layers whose labels are ports,
    /// each once.
    port_text: std.ArrayList([]const u8) = .empty,
    /// `lvs port_polygon <layer> ...`: layers whose shapes a port text
    /// must lie in, each once.
    port_polygon: std.ArrayList([]const u8) = .empty,
    /// `lvs ignore_ports`.
    ignore_ports: bool = false,
    /// `lvs open_names <keep_all|keep_one>`.
    open_names: ?tables.OpenNames = null,
    /// `lvs soft_check <lower|upper>` and `lvs abort_on_soft_check`.
    soft_check: ?tables.SoftCheck = null,
    abort_on_soft_check: bool = false,
    /// `lvs globals_are_ports`.
    globals_are_ports: bool = false,
    lde: std.ArrayList(LdeSrc) = .empty,
    /// `lvs multiplier_name "<param>"`, each lowercase and once.
    multiplier_name: std.ArrayList([]const u8) = .empty,
    reverse_wl: bool = false,
    /// `lvs implied_mos_area <length>`, nm.
    implied_diffusion_nm: ?f64 = null,
    /// `(model, pin)`, the pin as written.
    ignore_pin: std.ArrayList(NamePair) = .empty,
    /// `lvs filter_unused ... reference` (report id L27).
    filter_unused_reference: std.ArrayList(UnusedFilter) = .empty,
    /// The compare controls (report ids L20, L23, L25, L27, L28).
    reduce: std.ArrayList(ReduceSrc) = .empty,
    reduction_priority: ?tables.ReductionPriority = null,
    merge: std.ArrayList(MergeSrc) = .empty,
    trace: std.ArrayList(TraceSrc) = .empty,
    subtypes: ?tables.Subtypes = null,
    filter: std.ArrayList(FilterSrc) = .empty,
    non_user_name: std.ArrayList([]const u8) = .empty,
    equivalence_points: bool = false,
    /// `lvs hierarchical`.
    hierarchical: bool = false,
    /// `(layout cell, reference subcircuit)`, each name in one row at most.
    same_cells: std.ArrayList(NamePair) = .empty,
    /// `lvs flatten_small <n>`, `lvs expand_unbalanced on|off`,
    /// `lvs flatten_inside "<pattern>"`, `lvs preserve_cells "<pattern>"`.
    flatten_small: ?u32 = null,
    expand_unbalanced: ?bool = null,
    flatten_inside: std.ArrayList([]const u8) = .empty,
    preserve_cells: std.ArrayList([]const u8) = .empty,

    /// Sets `lvs tolerance default relative r`; the reason when refused: a
    /// fraction outside 0 to 1, or a default already stated.
    pub fn defaultTolerance(s: *LvsSrc, fraction: f64) ?[]const u8 {
        if (!(fraction >= 0.0 and fraction <= 1.0)) return "a relative tolerance is a fraction: 0 to 1, or 0% to 100%";
        if (s.default_tolerance != null) {
            s.default_tolerance = fraction;
            return "the default tolerance is already stated";
        }
        s.default_tolerance = fraction;
        return null;
    }

    /// Adds `lvs blackbox "pattern" [layout|reference|both]`; the reason
    /// when refused: empty, holding `[`, `]`, `{`, `}` or `\` (which
    /// KLayout reads as classes, alternatives and escapes), or already
    /// stated on either side.
    pub fn addBlackbox(s: *LvsSrc, arena: Allocator, pattern: []const u8, side: FilterSides) Allocator.Error!?[]const u8 {
        if (pattern.len == 0) return "an empty pattern matches no cell";
        if (std.mem.indexOfAny(u8, pattern, "[]{}\\") != null) return "a cell-name pattern takes `*` and `?` only; `[`, `]`, `{`, `}` and `\\` are refused";
        for (s.blackbox.items) |stated| if (std.mem.eql(u8, stated, pattern)) return try std.fmt.allocPrint(arena, "\"{s}\" is already a black box", .{pattern});
        try s.blackbox.append(arena, pattern);
        try s.blackbox_side.append(arena, side);
        return null;
    }

    /// Adds `lvs swappable "<cell>" <pin> <pin> ...`; the reason when
    /// refused: fewer than two pins, a pin twice, or a pin another row of
    /// the cell already makes swappable.
    pub fn addSwappable(s: *LvsSrc, arena: Allocator, cell: []const u8, pins: []const []const u8) Allocator.Error!?[]const u8 {
        if (pins.len < 2) return "swappable names two pins or more";
        for (pins, 0..) |pin, at| {
            for (pins[0..at]) |other| if (std.mem.eql(u8, pin, other)) return try std.fmt.allocPrint(arena, "pin `{s}` is named twice", .{pin});
            for (s.swappable.items) |row| {
                if (!std.mem.eql(u8, row.cell, cell)) continue;
                for (row.pins) |other| if (std.mem.eql(u8, pin, other)) return try std.fmt.allocPrint(arena, "pin `{s}` of \"{s}\" is already swappable", .{ pin, cell });
            }
        }
        try s.swappable.append(arena, .{ .cell = cell, .pins = try arena.dupe([]const u8, pins) });
        return null;
    }

    /// Adds `lvs supply` names; the reason when refused: none, or a name
    /// already stated.
    pub fn addSupply(s: *LvsSrc, arena: Allocator, names: []const []const u8) Allocator.Error!?[]const u8 {
        if (names.len == 0) return "supply names one net or more, each in quotes";
        for (names, 0..) |n, at| {
            const twice = for (names[0..at]) |m| {
                if (std.mem.eql(u8, m, n)) break true;
            } else for (s.supply.items) |m| {
                if (std.mem.eql(u8, m, n)) break true;
            } else false;
            if (twice) return try std.fmt.allocPrint(arena, "\"{s}\" is already a supply", .{n});
        }
        try s.supply.appendSlice(arena, names);
        return null;
    }

    /// Adds `lvs power` (`ground` false) or `lvs ground` names; the reason
    /// when refused: none, or a name already a power or ground name.
    pub fn addRail(s: *LvsSrc, arena: Allocator, ground: bool, names: []const []const u8) Allocator.Error!?[]const u8 {
        if (names.len == 0) return if (ground) "ground names one net or more, each in quotes" else "power names one net or more, each in quotes";
        for (names, 0..) |n, at| {
            const twice = for (names[0..at]) |m| {
                if (std.mem.eql(u8, m, n)) break true;
            } else for (s.power.items) |m| {
                if (std.mem.eql(u8, m, n)) break true;
            } else for (s.ground.items) |m| {
                if (std.mem.eql(u8, m, n)) break true;
            } else false;
            if (twice) return try std.fmt.allocPrint(arena, "\"{s}\" is already a power or ground name", .{n});
        }
        try (if (ground) &s.ground else &s.power).appendSlice(arena, names);
        return null;
    }

    /// Sets `lvs filter_unused` on `sides` to `options`; the reason when
    /// refused: none, one given twice, `q` alone, or a side already stated.
    pub fn filterUnused(s: *LvsSrc, arena: Allocator, options: []const UnusedFilter, sides: FilterSides) Allocator.Error!?[]const u8 {
        if ((sides.has(true) and s.filter_unused.items.len > 0) or (sides.has(false) and s.filter_unused_reference.items.len > 0)) {
            return "the unused filters of this side are already stated";
        }
        if (options.len == 0) return "filter_unused takes ae, af, ag, c, u, k, p or q, one or more";
        for (options, 0..) |o, at| {
            if (std.mem.indexOfScalar(UnusedFilter, options[0..at], o) != null) return try std.fmt.allocPrint(arena, "`{s}` is given twice", .{o.name()});
        }
        if (options.len == 1 and options[0] == .q) return "q repeats the other options, and none is given";
        if (sides.has(true)) try s.filter_unused.appendSlice(arena, options);
        if (sides.has(false)) try s.filter_unused_reference.appendSlice(arena, options);
        return null;
    }
};

/// A row's target as written: a model in quotes, or a device kind.
pub const TargetSrc = union(enum) { model: []const u8, kind: tables.DeviceKind };
/// `lvs reduce`: a target, a law, on or off, the gated parameters.
pub const ReduceSrc = struct { target: TargetSrc, mode: tables.ReduceMode, on: bool, gate: []const GateSrc };
/// One gated parameter, lowercase, and its fraction.
pub const GateSrc = struct { param: []const u8, relative: f64 };
/// `lvs merge`: a target, a law, the parameter written and its program.
pub const MergeSrc = struct { target: TargetSrc, mode: tables.MergeMode, param: []const u8, program: []const MergeNodeSrc };
/// `MergeNode` with its parameter by name.
pub const MergeNodeSrc = struct { op: tables.MergeOp, lhs: u8 = 0, rhs: u8 = 0, name: []const u8 = "", value: f64 = 0 };
/// `lvs trace`, the absolute part in the deck's unit (`absoluteUnit`).
pub const TraceSrc = struct { target: TargetSrc, reference: []const u8, layout: []const u8, bounded: bool, relative: f64, absolute: f64 };
/// `lvs filter`.
pub const FilterSrc = struct { target: TargetSrc, as: tables.FilterAs, sides: FilterSides };

/// `lvs tolerance "model" param relative r absolute a`, the absolute part in
/// the deck's unit (`absoluteUnit`).
pub const ToleranceSrc = struct { model: []const u8, param: []const u8, relative: f64, absolute: f64 };
/// `(model, parameter, min, max)`, the parameter lowercase.
pub const RangeSrc = struct { model: []const u8, param: []const u8, min: ?tables.LvsLimit, max: ?tables.LvsLimit };
/// `lvs count`: `(model, min, max)`.
pub const CountSrc = struct { model: []const u8, min: ?u32, max: ?u32 };
/// `lvs lde`: `(model, od layer, max, (well layer, scref))` on the layout's grid.
pub const LdeSrc = struct { model: []const u8, od: []const u8, max: Dbu, well: ?LdeWellSrc };
pub const LdeWellSrc = struct { layer: []const u8, scref: Dbu };
pub const ModelPin = struct { model: []const u8, a: []const u8, b: []const u8 };
pub const NamePair = struct { a: []const u8, b: []const u8 };
/// `lvs swappable "<cell>" <pin> <pin> ...`: the cell's name and the pins,
/// by port name, that trade places.
pub const SwappableSrc = struct { cell: []const u8, pins: []const []const u8 };
