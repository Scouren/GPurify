//! One row type per DRC kind, and `Rule`, the tagged union that carries one
//! row in or out of a `RuleSet`. In: nothing (types). Out: the fields every
//! kind table stores, lengths in grid units, areas in square grid units.
//! Ported from crates/check/src/drc/ruleset.rs (the `Rule` variants and the
//! small types they hold); a variant's doc comment there is the kind's
//! definition (what it flags, where it reports, what it examines).
//!
//! `Rule` is the boundary value, not the storage: a `RuleSet` keeps one SoA
//! table per kind (`rule_set.zig`), and `Rule` is what a builder pushes and
//! what `RuleSet.get` gathers back. A table index (`table`, `classes`,
//! `stack`...) names a row of one of the set's CSR side tables.
//!
//! Contents:
//! - `pub const Rule = union(Kind)`, `pub fn Row(comptime k: Kind) type`
//! - one row type per kind (or shared by kinds with the same fields):
//!   `LayerLimit`, `LayerArea`, `MinArea`, `LayerOnly`, `AnyLayer`, `TwoLayers`, `Enclosure`,
//!   `PlainEnclosure`, `FullWidth`, `CutSize`, `PadShape`, `SlotPattern`, `EolSpacing`, `PrlSpacing`, `WideSpacing`,
//!   `AttachedWideSpacing`, `Cheesing`, `Density`, `GlobalDensity`, `CriticalArea`,
//!   `DensityBalance`, `MinExtension`, `GateCorner`, `MaxDistanceToTap`, `OffGrid`, `Angle`,
//!   `RedundantVia`, `MinimumCut`, `ViaStack`, `MetalWidthVia`, `StackSpacing`, `MaxCutSpacing`,
//!   `ViaArraySpacing`, `CutSpacing`, `LayerTable`, `MultiPatterning`, `AnchoredPatterning`,
//!   `Sadp`, `SadpLineEnd`, `MustContain`, `MustBeInside`, `NetSpacing`, `EdgeSpacing`,
//!   `EdgeEnclosure`, `EuclideanEnclosure`, `Count`, `AspectRatio`, `EdgeFacingSpace`, `RegionDensity`, `AllowedWidth`,
//!   `ViaRedundancy`, `DfmScore`, `CutAreaChange`, `MeanCriticalArea`, `CoverDensity`,
//!   `ProtrusionWidth`, `MinInteriorAngle`, `MinStep`, `MinStepAdjacent`, `ForbiddenSpacing`, `SpanPair`, `Along`,
//!   `EolWithinSpacing`, `EolKeepOut`, `EolExtensionSpacing`, `SideLengthTwo`, `KeepOutZone`, `Relation`,
//!   `CutClassSpacing`, `CutOrthogonalSpacing`,
//!   `ConvexCornerSpacing`, `ExactPitch`, `CutClass`, `PatternMatch`, `InfluenceSpacing`, `CornerSpacing`, `OnTrack`, `MaxWireSpacing`, `WidthTable`,
//!   `CutMask`, `LeleConflict`, `DefectArea`
//! - `pub const DfmCheck`, `WindowEdge`, `Fault`, `DefectPer`, `DefectMeasure`, `StepKind`, `StepNeighbour`, `AreaExcept`, `AreaExcept.none`,
//!   `AreaExcept.any(e: AreaExcept) bool`, `WireBand`, `WireBand.any`,
//!   `WireBand.widthsOnly(b: WireBand) bool`, `ExtraCut`, `EolParallel`, `SideLength`,
//!   `EncloseCut`, `Eol58`, `Eol58.none`, `EolExtension`, `InfluenceRow`, `CornerRow`, `ExceptSame`,
//!   `LineEnds`, `Pair`, `WidthList`, `CutMeasure`

const std = @import("std");
const geom = @import("geom");
const Dbu = geom.Dbu;
const DbuArea = geom.DbuArea;
const LayerId = geom.LayerId;
const StrId = geom.StrId;
const LimitSense = @import("../report.zig").LimitSense;
const Kind = @import("kinds.zig").Kind;

/// Two lengths, `(a, b)`: a class's sides, a range, a keep-out's extents.
pub const Pair = [2]Dbu;

/// One layer and one length: width, spacing, edge and pitch kinds.
pub const LayerLimit = struct { layer: LayerId, limit: Dbu };
/// One layer and one area.
pub const LayerArea = struct { layer: LayerId, limit: DbuArea };
/// `area(L) >= limit` (DRC-017): a merged figure below the limit, unless
/// one of LEF58_AREA's exceptions `except` states covers it.
pub const MinArea = struct { layer: LayerId, limit: DbuArea, except: AreaExcept = .none };
/// One layer alone.
pub const LayerOnly = struct { layer: LayerId };
/// An optional layer (`none`: every drawn layer).
pub const AnyLayer = struct { layer: ?LayerId };
/// Two layers and a length, in the engine's order.
pub const TwoLayers = struct { a: LayerId, b: LayerId, limit: Dbu };
/// An enclosure: `outer` around `inner` by `limit`, on wires of `wire`.
/// An enclosure over a wire band. `any` (`asymmetric_enclosure` only) is
/// a row of `RuleSet.classes`, overhang pairs `(a, b)` with `a <= b`, of
/// which a cut meets one (LEF's several `ENCLOSURE` rows of one band);
/// `limit` is then the least `b`, what the better axis reaches at least.
pub const Enclosure = struct { outer: LayerId, inner: LayerId, limit: Dbu, wire: WireBand = .any, any: ?u32 = null };
/// An enclosure with no band.
pub const PlainEnclosure = struct { outer: LayerId, inner: LayerId, limit: Dbu };
pub const FullWidth = struct { outer: LayerId, inner: LayerId };
pub const CutSize = struct { layer: LayerId, width: Dbu, height: Dbu };
/// The pad opening classes a figure may take (D33); at least one is true.
pub const PadShape = struct { layer: LayerId, circle: bool, octagon: bool };
/// A slot pattern no public source states as geometry (D29): compile
/// refuses every row, so none reaches a run.
pub const SlotPattern = struct { slots: LayerId, metal: LayerId };
pub const EolSpacing = struct { layer: LayerId, eol_width: Dbu, limit: Dbu };
pub const PrlSpacing = struct { layer: LayerId, prl_threshold: Dbu, limit: Dbu };
pub const WideSpacing = struct { layer: LayerId, width_threshold: Dbu, limit: Dbu };
/// `stub`: LEF `INFLUENCE .. RANGE stubMinWidth stubMaxWidth`, inclusive;
/// null holds every stub.
pub const AttachedWideSpacing = struct { layer: LayerId, width_threshold: Dbu, attached: Dbu, limit: Dbu, stub: ?Pair = null };
pub const Cheesing = struct { layer: LayerId, max_unslotted: DbuArea };
pub const Density = struct { layer: LayerId, boundary: ?LayerId, window: Dbu, step: Dbu, limit: f64, sense: LimitSense, edge: WindowEdge = .over };
pub const GlobalDensity = struct { layer: LayerId, boundary: ?LayerId, limit: f64, sense: LimitSense };
pub const CriticalArea = struct { layer: LayerId, radius: Dbu, limit: DbuArea };
pub const DensityBalance = struct { a: LayerId, b: LayerId, boundary: ?LayerId, window: Dbu, step: Dbu, limit: f64 };
pub const MinExtension = struct { layer: LayerId, reference: LayerId, limit: Dbu };
pub const GateCorner = struct { layer: LayerId, reference: LayerId, of_reference: bool };
pub const MaxDistanceToTap = struct { well: LayerId, tap: LayerId, limit: Dbu };
/// `layer`: the one layer whose vertices are read, or null for every drawn layer.
pub const OffGrid = struct { layer: ?LayerId = null, pitch: Dbu };
/// `allowed`: bit `k` set when an edge at `45·k` degrees (mod 180) is legal.
pub const Angle = struct { layer: ?LayerId, allowed: u8 };
pub const RedundantVia = struct { layer: LayerId, min_count: u16, within: Dbu };
pub const MinimumCut = struct { cut: LayerId, wide: LayerId, other: LayerId, width: Dbu, thin: ?Pair, within: ?Dbu, min_count: u16 };
/// `stack` names a row of `RuleSet.stacks`.
pub const ViaStack = struct { stack: u32, single: bool, max_height: u16 };
pub const MetalWidthVia = struct { cut: LayerId, below: LayerId, above: LayerId, below_band: WireBand, above_band: WireBand, width: Dbu, height: Dbu };
pub const StackSpacing = struct { a: LayerId, b: LayerId, metal: LayerId, same_only: bool, limit: Dbu };
pub const MaxCutSpacing = struct { cut: LayerId, others: ?LayerId, limit: Dbu };
pub const ViaArraySpacing = struct { layer: LayerId, array_threshold: u16, limit: Dbu };
/// LEF cut spacing; `except_pg` is `EXCEPTSAMEPGNET`'s layer: two cuts on
/// one net that both share area with it are no pair.
pub const CutSpacing = struct { layer: LayerId, center: bool, adjacent: u16, within: Dbu, limit: Dbu, except_pg: ?LayerId = null };
/// A row naming one of the set's side tables by index.
pub const LayerTable = struct { layer: LayerId, table: u32 };
pub const MultiPatterning = struct { layer: LayerId, colors: u8, color_spacing: Dbu };
pub const AnchoredPatterning = struct { layer: LayerId, anchors: [4]?LayerId, colors: u8, color_spacing: Dbu };
pub const Sadp = struct { layer: LayerId, different: Dbu, same: Dbu, track: ?Pair };
pub const SadpLineEnd = struct { layer: LayerId, ends: LineEnds };
/// A self-aligned patterning cut-mask rule (the Siemens SAMP cut-mask
/// series' kinds): the cuts of `layer`, each a merged rectangle cutting
/// lines that run vertically (`vertical`) or horizontally, held by
/// `measure` to `limit`, a minimum or, for a length with `maximum`, a
/// maximum.
pub const CutMask = struct { layer: LayerId, vertical: bool, measure: CutMeasure, limit: Dbu, maximum: bool };
pub const MustContain = struct { outer: LayerId, inner: LayerId, min_count: u32, max_count: u32 };
pub const MustBeInside = struct { inner: LayerId, outer: LayerId };
pub const NetSpacing = struct { layer: LayerId, other: ?LayerId, same_net: bool, limit: Dbu };
pub const EdgeSpacing = struct { a: LayerId, b: ?LayerId, limit: Dbu };
pub const EdgeEnclosure = struct { edges: LayerId, outer: LayerId, limit: Dbu };
/// KLayout's Euclidean region enclosure; `by_outer` takes the outer
/// layer shape by shape (`outer.enclosing(inner)`), else the inner.
pub const EuclideanEnclosure = struct { outer: LayerId, inner: LayerId, limit: Dbu, by_outer: bool };
pub const Count = struct { layer: LayerId, limit: u32, sense: LimitSense };
pub const AspectRatio = struct { layer: LayerId, limit: f64 };
pub const EdgeFacingSpace = struct { layer: LayerId, limit: Dbu, prl: Dbu };
pub const RegionDensity = struct { layer: LayerId, region: LayerId, limit: f64, sense: LimitSense };
pub const AllowedWidth = struct { layer: LayerId, widths: u32, open_last: bool };
pub const ViaRedundancy = struct { cut: LayerId, lower: LayerId, upper: LayerId, pitch: Dbu, space: Dbu, limit: f64 };
pub const DfmScore = struct { check: DfmCheck, layer: LayerId, outer: ?LayerId, required: Dbu, recommended: Dbu, rate: f64, limit: f64 };
pub const CutAreaChange = struct { pre: LayerId, post: LayerId, lower: LayerId, upper: LayerId, bands: u32 };
pub const MeanCriticalArea = struct { layer: LayerId, sizes: u32, limit: DbuArea };
/// `critical_area(L; fault, sizes, per[, per_defect])` (DRC-112, D47):
/// the mean critical area for `fault` over `1/x³` on `[size_min,
/// size_max]`, per net or for the design, held to `limit_area`, or its
/// probability of failure, one defect per `per_defect`, held to
/// `limit_failure`; `measure` says which.
pub const DefectArea = struct { layer: LayerId, fault: Fault, per: DefectPer, measure: DefectMeasure, size_min: Dbu, size_max: Dbu, per_defect: DbuArea, limit_area: DbuArea, limit_failure: f64 };
pub const CoverDensity = struct { layer: LayerId, cover: LayerId, boundary: ?LayerId, window: Dbu, step: Dbu, bands: u32 };
pub const ProtrusionWidth = struct { layer: LayerId, wide: Dbu, limit: Dbu };
pub const MinInteriorAngle = struct { layer: ?LayerId, limit: f64 };
pub const MinStep = struct { layer: LayerId, limit: Dbu, kind: StepKind, length_sum: ?Dbu };
pub const MinStepAdjacent = struct { layer: LayerId, limit: Dbu, neighbour: StepNeighbour };
/// A forbidden gap range between facing edges running past `prl`; with
/// `span`, only between two wires whose spans it admits; with `along`,
/// only edges along that direction.
pub const ForbiddenSpacing = struct { layer: LayerId, min: Dbu, max: Dbu, prl: Dbu, span: ?SpanPair = null, along: Along = .both };
/// `MINSPANLENGTH min [EXACTSPANLENGTH] MAXSPANLENGTH max
/// [EXACTSPANLENGTH]`: one wire's span at least `min` (exactly, with
/// `min_exact`), the other's at most `max` (exactly, with `max_exact`).
pub const SpanPair = struct { min: Dbu, min_exact: bool, max: Dbu, max_exact: bool };
/// The edges a rule holds by direction: all, or those along a layer's
/// preferred direction.
pub const Along = enum(u8) { both, horizontal, vertical };
pub const EolWithinSpacing = struct { layer: LayerId, eol_width: Dbu, within: Dbu, parallel: ?EolParallel, end_to_end: ?Dbu, limit: Dbu, lef58: Eol58 = .none };
pub const EolKeepOut = struct { layer: LayerId, eol_width: Dbu, backward: Dbu, side: Dbu, forward: Dbu, except_within: ?Pair, corner_only: bool };
pub const EolExtensionSpacing = struct { layer: LayerId, rows: [3]?EolExtension, side_length: ?SideLengthTwo, limit: Dbu };
/// `MINLENGTH minLength [TWOSIDES]` of an extension spacing.
pub const SideLengthTwo = struct { length: Dbu, two_sides: bool };
/// `LEF58_KEEPOUTZONE`: round each cut of `class`, a side zone grown by
/// `side` (across, along) and, in the `ENDEXTENSION` form, an end zone
/// grown by `end` (along, across); the `EXTENSION` form has the side zone
/// only.
pub const KeepOutZone = struct { layer: LayerId, class: Pair, to: ?Pair, end: ?Pair, side: Pair };
/// Which pairs a cut-class table holds by a relation: all, those on one
/// net (or one metal figure), or those on different ones.
pub const Relation = enum(u8) { any, same, different };
/// LEF58 `SPACINGTABLE ... CUTCLASS` on `layer`, or between `layer`'s cuts
/// and `other`'s (`LAYER`): `table` names the class table; a pair whose run
/// exceeds `prl` reads each cell's second value; `nets` (`SAMENET`) and
/// `metal` (`SAMEMETAL`, the figures of `metal_layer`) select the pairs held;
/// `exact_axis` the alignments `EXACTALIGNEDSPACING` reads;
/// between layers, a stacked pair (one cut covering the other) is held only
/// with `no_stack`.
pub const CutClassSpacing = struct {
    layer: LayerId,
    other: ?LayerId = null,
    table: u32,
    prl: Dbu = 0,
    nets: Relation = .any,
    metal: Relation = .any,
    metal_layer: ?LayerId = null,
    /// With `nets`: the metal a cut takes its net from, this row's own.
    net_metal: ?LayerId = null,
    exact_axis: Along = .both,
    no_stack: bool = false,
};
/// LEF `SPACINGTABLE ORTHOGONAL {WITHIN cutWithin SPACING orthoSpacing}...`:
/// one to four rows, `within` falling.
pub const CutOrthogonalSpacing = struct { layer: LayerId, rows: [4]?Pair };
pub const ConvexCornerSpacing = struct { layer: LayerId, corner_to_corner: bool, except_eol: ?Dbu, limit: Dbu };
pub const ExactPitch = struct { layer: LayerId, vertical: bool, pitch: Dbu };
/// `SPACINGTABLE INFLUENCE`: one to four rows, their widths rising.
pub const InfluenceSpacing = struct { layer: LayerId, rows: [4]?InfluenceRow };
/// `LEF58_CORNERSPACING`: convex or concave corners, one to four rows
/// whose widths rise strictly from the first.
pub const CornerSpacing = struct {
    layer: LayerId,
    concave: bool,
    /// `CORNERTOCORNER`: Euclidean (every row's two spacings equal).
    corner_to_corner: bool,
    /// `EXCEPTEOL eolWidth` (convex only).
    except_eol: ?Dbu,
    /// `MINLENGTH minLength` (concave only).
    min_length: ?Dbu,
    except_same: ExceptSame,
    rows: [4]?CornerRow,
};
/// Routing tracks (LEF `PITCH` and `OFFSET`, `LEF58_PITCH`, DEF `TRACKS`)
/// that right-way wires centre on (`LEF58_RIGHTWAYONGRIDONLY`): lines
/// `offset + k * pitch` across the preferred direction, `k` from 0 (below
/// `count`, when stated). `vertical`: the preferred direction is y.
pub const OnTrack = struct { layer: LayerId, vertical: bool, pitch: Dbu, offset: Dbu, count: ?u32 };
/// Every shape of a routing layer with another within `limit`.
pub const MaxWireSpacing = struct { layer: LayerId, limit: Dbu };
pub const CutClass = struct { layer: LayerId, classes: u32 };
/// A pattern of the set's `pattern` tables on `layer` and up to three
/// more layers (the pattern's layer 1, 2, 3), its matches carrying their
/// orientation as the property `orientation` names when it is set.
pub const PatternMatch = struct { layer: LayerId, others: [3]?LayerId = @splat(null), pattern: u32, orientation: ?StrId = null };
/// `width(L, horizontal | vertical; allowed: [..] | excluded: [..])`
/// (LEF58 `WIDTHTABLE`, ASAP7 M4.W.3): the maximal rectangles of each
/// merged figure that run `vertical` (or horizontally), each held by its
/// side across that way to `widths`, a row of `RuleSet.widths`, as `list`
/// reads it.
pub const WidthTable = struct { layer: LayerId, widths: u32, vertical: bool, list: WidthList };

/// Which check a DFM score reads.
pub const DfmCheck = enum(u8) { space, width, enclosure, notch, corner };

/// A window sweep's end window at the die's far edge: over it, the part
/// outside empty, or moved back to end at it, none on a die too short for one.
pub const WindowEdge = enum(u8) { over, inside };

/// What a defect does: joins two nets, or cuts a figure in two.
pub const Fault = enum(u8) { shorts, opens };

/// Whether a defect value is held per net or for the whole design.
pub const DefectPer = enum(u8) { design, net };

/// What a `defect_area` row holds to its limit: the mean critical area, or
/// the probability of failure.
pub const DefectMeasure = enum(u8) { area, failure };

/// How a `width_table` row reads its widths: a width must be one of them
/// (`exact`), one of them or at least the last (`open_last`, LEF58
/// `WIDTHTABLE`), or none of them (`excluded`, ASAP7 M4.W.3).
pub const WidthList = enum(u8) { exact, open_last, excluded };

/// Which runs of short edges a `min_step` rejects (LEF `MINSTEP`).
pub const StepKind = union(enum) {
    /// `MAXEDGES n`: more than `n` short edges in a row.
    max_edges: u16,
    /// `OUTSIDECORNER`: two or more at a convex corner.
    outside_corner,
    /// `INSIDECORNER`: two or more at a concave corner.
    inside_corner,
    /// `STEP`: one or more between two long edges running the same way.
    step,
};

/// What a short edge may not have beside it (`LEF58_MINSTEP`).
pub const StepNeighbour = union(enum) {
    adjacent: struct { length: Dbu, eol: ?Dbu, except_rectangle: bool },
    between_eol: Dbu,
};

/// LEF58_AREA's exceptions to a minimum area (DRC-017), each null or false
/// when the row does not state it. A figure is held unless one stated
/// exception covers it.
pub const AreaExcept = struct {
    /// `EXCEPTMINWIDTH minWidth`: a figure no part of which is this wide
    /// (no square of this side fits inside it) is not held.
    min_width: ?Dbu = null,
    /// `EXCEPTEDGELENGTH`: a figure with an edge at least this long and,
    /// when `edge_length_max` is stated, at most that long is not held.
    edge_length: ?Dbu = null,
    /// The second value of `EXCEPTEDGELENGTH minEdgeLength maxEdgeLength`;
    /// stated only with `edge_length`, and not below it.
    edge_length_max: ?Dbu = null,
    /// `EXCEPTMINSIZE {minWidth minLength}...`: a row of `RuleSet.classes`,
    /// `(short, long)` sides; a figure a box of one of them fits inside,
    /// either way round, is not held.
    min_size: ?u32 = null,
    /// `RECTWIDTH rectWidth`: a rectangle wider than this is not held;
    /// any other figure is.
    rect_width: ?Dbu = null,
    /// `EXCEPTRECTANGLE`: no rectangle is held.
    rectangle: bool = false,

    pub const none: AreaExcept = .{};

    /// Whether any exception is stated.
    pub fn any(e: AreaExcept) bool {
        return e.min_width != null or e.edge_length != null or e.min_size != null or e.rect_width != null or e.rectangle;
    }
};

/// The wire widths (and LEF selections) at which an enclosure holds an inner
/// polygon: from `from` up to but not at `below`.
pub const WireBand = struct {
    from: Dbu = 0,
    below: ?Dbu = null,
    extra_cut: ?ExtraCut = null,
    /// Overhang length held, from `[0]` up to but not at `[1]`.
    length: [2]?Dbu = .{ null, null },

    pub const any: WireBand = .{};

    /// Whether only wire widths are stated, as a `metal_width_via` band must.
    pub fn widthsOnly(b: WireBand) bool {
        return b.extra_cut == null and b.length[0] == null and b.length[1] == null;
    }
};

/// LEF `EXCEPTEXTRACUT cutWithin`.
pub const ExtraCut = struct { within: Dbu, other: LayerId, only: bool };

/// LEF `PARALLELEDGE parSpace WITHIN parWithin [TWOEDGES]`.
pub const EolParallel = struct { space: Dbu, within: Dbu, two_edges: bool };

/// `MINLENGTH`/`MAXLENGTH` of an end of line's sides.
pub const SideLength = struct { length: Dbu, maximum: bool, two_sides: bool };

/// `ENCLOSECUT [BELOW|ABOVE] encloseDist CUTSPACING cutToMetalSpace [ALLCUTS]`.
pub const EncloseCut = struct { cut: LayerId, within: Dbu, space: Dbu, all: bool };

/// The `LEF58_SPACING ENDOFLINE` qualifiers.
pub const Eol58 = struct {
    side_length: ?SideLength = null,
    opposite_width: ?Dbu = null,
    subtract_eol_width: bool = false,
    parallel_min_length: ?Dbu = null,
    end_prl: ?Pair = null,
    /// `(space, horizontal)`.
    wrong_dir: ?struct { space: Dbu, horizontal: bool } = null,
    extension: ?Dbu = null,
    enclose_cut: ?EncloseCut = null,

    pub const none: Eol58 = .{};
};

/// One `ENDOFLINE eolWidth EXTENSION ext [ENDTOEND e2e]` row.
pub const EolExtension = struct { eol_width: Dbu, extension: Dbu, end_to_end: ?Dbu };

/// One `WIDTH width WITHIN distance SPACING spacing` row: two shapes
/// within `within` of a part at least `width` wide need `space`.
pub const InfluenceRow = struct { width: Dbu, within: Dbu, space: Dbu };

/// One `WIDTH width SPACING horizontal [vertical]` row: a corner where its
/// shape is wider than `width` needs `x` across x and `y` across y.
pub const CornerRow = struct { width: Dbu, x: Dbu, y: Dbu };

/// `EXCEPTSAMENET` or `EXCEPTSAMEMETAL`: which pairs a corner rule skips.
pub const ExceptSame = enum(u8) { none, net, metal };

/// What a cut-mask rule measures. A cut's width runs along the lines it
/// cuts, its length across them; between two cuts, `tip` is the gap across
/// the lines where their spans along the lines overlap (end to end),
/// `side` the gap along them where their spans across overlap (side by
/// side), and `corner` the corner-to-corner distance where neither does.
pub const CutMeasure = enum(u8) { width, length, tip, side, corner };

/// LELE decomposition conflicts (D43): the odd cycles of `layer`'s
/// two-mask split at same-mask space `limit`.
pub const LeleConflict = struct { layer: LayerId, limit: Dbu };

/// An SADP line-end rule's five lengths.
pub const LineEnds = struct { adjacent: Dbu, tip: Dbu, overlap: Dbu, corner: Dbu, offset: Dbu };

/// One rule row of any kind; the tag is its kind.
pub const Rule = union(Kind) {
    min_width: LayerLimit,
    max_width: LayerLimit,
    cut_size: CutSize,
    min_edge_length: LayerLimit,
    notch: LayerLimit,
    min_spacing: LayerLimit,
    min_spacing_diff: TwoLayers,
    projection_spacing: TwoLayers,
    eol_spacing: EolSpacing,
    prl_spacing: PrlSpacing,
    corner_to_corner: LayerLimit,
    wide_dependent_spacing: WideSpacing,
    min_area: MinArea,
    min_enclosed_area: LayerArea,
    cheesing: Cheesing,
    density: Density,
    global_density: GlobalDensity,
    critical_area: CriticalArea,
    mean_critical_area: MeanCriticalArea,
    density_balance: DensityBalance,
    via_redundancy: ViaRedundancy,
    dfm_score: DfmScore,
    pattern_match: PatternMatch,
    cut_area_change: CutAreaChange,
    cover_density: CoverDensity,
    min_enclosure: Enclosure,
    noncoincident_enclosure: PlainEnclosure,
    full_width: FullWidth,
    asymmetric_enclosure: Enclosure,
    max_enclosure: PlainEnclosure,
    adjacent_enclosure: PlainEnclosure,
    min_extension: MinExtension,
    gate_corner: GateCorner,
    overlap: TwoLayers,
    max_distance_to_tap: MaxDistanceToTap,
    off_grid: OffGrid,
    angle: Angle,
    redundant_via: RedundantVia,
    minimum_cut: MinimumCut,
    via_stack: ViaStack,
    metal_width_via: MetalWidthVia,
    stack_spacing: StackSpacing,
    max_cut_spacing: MaxCutSpacing,
    via_array_spacing: ViaArraySpacing,
    cut_spacing: CutSpacing,
    cut_class_spacing: CutClassSpacing,
    multi_patterning: MultiPatterning,
    anchored_patterning: AnchoredPatterning,
    sadp: Sadp,
    sadp_line_end: SadpLineEnd,
    forbidden: LayerOnly,
    must_contain: MustContain,
    must_be_inside: MustBeInside,
    net_spacing: NetSpacing,
    spacing_table: LayerTable,
    attached_wide_spacing: AttachedWideSpacing,
    edge_min_length: LayerLimit,
    edge_spacing: EdgeSpacing,
    edge_enclosure: EdgeEnclosure,
    count: Count,
    aspect_ratio: AspectRatio,
    total_area: LayerArea,
    cut_class: CutClass,
    edge_width: LayerLimit,
    edge_facing_space: EdgeFacingSpace,
    region_density: RegionDensity,
    allowed_width: AllowedWidth,
    min_interior_angle: MinInteriorAngle,
    polygon_validity: AnyLayer,
    min_step: MinStep,
    min_step_adjacent: MinStepAdjacent,
    tip_spacing_table: LayerTable,
    forbidden_spacing: ForbiddenSpacing,
    eol_within_spacing: EolWithinSpacing,
    eol_keep_out: EolKeepOut,
    eol_extension_spacing: EolExtensionSpacing,
    origin: LayerOnly,
    protrusion_width: ProtrusionWidth,
    keep_out_zone: KeepOutZone,
    two_width_spacing_table: LayerTable,
    span_length: LayerTable,
    convex_corner_spacing: ConvexCornerSpacing,
    exact_pitch: ExactPitch,
    edge_enclosure_euclidean: EdgeEnclosure,
    enclosure_euclidean: EuclideanEnclosure,
    influence_spacing: InfluenceSpacing,
    corner_spacing: CornerSpacing,
    on_track: OnTrack,
    max_wire_spacing: MaxWireSpacing,
    width_table: WidthTable,
    cut_orthogonal_spacing: CutOrthogonalSpacing,
    cut_mask: CutMask,
    lele_conflict: LeleConflict,
    defect_area: DefectArea,
    diag_width: LayerLimit,
    diag_spacing: LayerLimit,
    diag_min_edge_length: LayerLimit,
    edge_enclosure_round: EdgeEnclosure,
    pad_shape: PadShape,
    slot_pattern: SlotPattern,
    separation_euclidean: TwoLayers,
};

/// The row type of kind `k`.
pub fn Row(comptime k: Kind) type {
    return @FieldType(Rule, @tagName(k));
}

// ---- tests ----

test "every kind has a row" {
    // Oracle: law. `Rule` is tagged by `Kind`, so each kind names one field.
    try std.testing.expectEqual(LayerLimit, Row(.min_width));
    try std.testing.expectEqual(ExactPitch, Row(.exact_pitch));
}
