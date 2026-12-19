//! The process-stage kinds' rule tables, one SoA row per deck row, and the
//! values they carry: what `antenna`, `antenna_electrical` and
//! `density_cmp` rows state, the etch stack the antenna rows cut their
//! stage nets from, and a placed macro pin's LEF antenna data. In: rows
//! pushed by the deck builder or a test. Out: the columns their transforms
//! read. Ported from crates/check/src/erc/rules/antenna.rs (`AntennaTable`,
//! `AntennaElectricalTable`, `DensityCmpTable`, `AntennaMeasure`, `CmpModel`,
//! `Stack`, `MacroPinAntenna`; the stack is the rule set's, passed to the
//! transforms).
//!
//! Contents:
//! - `pub const AntennaMeasure = union(enum) { area, sidewall: Dbu }`
//! - `pub const Stack = struct`, `pub const MacroPinAntenna = struct`, `pub const PinValue = struct`
//! - `pub const CmpModel = struct`, `pub const Planarise = struct`, `pub const Kernel = enum(u8) { elliptic, gaussian }`,
//!   `pub const AreaPoint = struct { area: DbuArea, value: f64 }`
//! - `pub const AntennaTable`, `AntennaElectricalTable`, `DensityCmpTable`
//! - `pub const WellMeasure = enum(u8) { imbalance, isolated, unintended_diode }`, `pub const AntennaWellTable`
//! - `pub const Technology = enum(u8) { soi, finfet, bonded }`, `pub const AntennaTechnologyTable`

const std = @import("std");
const geom = @import("geom");
const Dbu = geom.Dbu;
const DbuArea = geom.DbuArea;
const LayerId = geom.LayerId;
const PolyId = geom.PolyId;
const AntennaKind = @import("ingest").lefdef.AntennaKind;
const Oxide = @import("ingest").lefdef.Oxide;
const RuleHead = @import("../head.zig").RuleHead;

/// What a row counts as collecting area, one measure for all its
/// collectors: the merged layer's area (`sidewall: none`), or its
/// perimeter times the etched thickness (`sidewall: len`). A cut always
/// collects by area.
pub const AntennaMeasure = union(enum) {
    area,
    sidewall: Dbu,
};

/// The deck's connectivity the antenna rows cut each etch stage's nets
/// from. A view into the deck's (or a test's) slices.
pub const Stack = struct {
    /// Conductor layers bottom-up, as `connect conductors` lists them: the
    /// order decides which conductors stand at a stage.
    conductors: []const LayerId = &.{},
    /// Each `connect via` row: the cut and the two conductors it joins.
    via_cut: []const LayerId = &.{},
    via_connects: []const [2]LayerId = &.{},
    intra_layer_touch: bool = false,
    /// The gate terminal layer (the first) of every `device mos` row.
    gates: []const LayerId = &.{},
    /// Each layer's name by `LayerId`, or empty: a hint names the layer a
    /// router's diode joins on by it.
    names: []const geom.StrId = &.{},
};

/// One `ANTENNA*` statement of a pin: its kind, the layer it names (or
/// every layer), its value (square database units or a ratio), and the
/// oxide model a gate area or ratio was stated under.
pub const PinValue = struct { kind: AntennaKind, layer: ?LayerId, value: f64, oxide: Oxide = .oxide1 };

/// A placed pin's antenna data on its polygon's net (LEF/DEF 5.8 Appendix
/// C): a macro pin's LEF values (what lies inside the block), or a DEF
/// `PINS` entry's top-down values (what lies beyond the design's pin).
pub const MacroPinAntenna = struct {
    poly: PolyId,
    values: []const PinValue,
};

/// The CMP thickness model of a `density_cmp` row: all three or none.
pub const CmpModel = struct {
    target_density: f64,
    thickness_sensitivity: Dbu,
    max_abs_thickness_delta: Dbu,
};

/// A `density_cmp` row's planarisation: each window's density averaged
/// over its neighbours through a weighting kernel of planarisation length
/// `length` before the CMP model reads it (density.zig), and the limits on
/// the predicted thickness between neighbouring windows: its step, and
/// that step over the windows' centre distance. Needs the row's CMP model.
pub const Planarise = struct {
    length: Dbu,
    kernel: Kernel,
    max_step: ?Dbu,
    max_gradient: ?f64,
};

/// The weighting kernel of a planarisation (density.zig states each).
pub const Kernel = enum(u8) { elliptic, gaussian };

/// One point of a piecewise-linear table over area.
pub const AreaPoint = struct { area: DbuArea, value: f64 };

/// `antenna` rows: the gate layer, the collector layers (CSR) and each
/// one's measure, the ratio limit, and the optional diode.
pub const AntennaTable = struct {
    head: RuleHead = .{},
    gate: std.ArrayList(LayerId) = .empty,
    collector_start: std.ArrayList(u32) = .empty,
    collector: std.ArrayList(LayerId) = .empty,
    collector_measure: std.ArrayList(AntennaMeasure) = .empty,
    max_ratio: std.ArrayList(f64) = .empty,
    diode: std.ArrayList(?LayerId) = .empty,
    diode_area: std.ArrayList(?DbuArea) = .empty,
    diode_min: std.ArrayList(?DbuArea) = .empty,
    /// The oxide model whose pin gate areas and ratios the row counts.
    oxide: std.ArrayList(Oxide) = .empty,
    /// The conductor at whose etch every collector of the row is measured,
    /// summed over one stage; null for each collector at its own stage.
    stage: std.ArrayList(?LayerId) = .empty,
};

/// What an `antenna_well` row measures over the well/diode graph, each
/// against the gate area of a gate group with no junction in its own well
/// (well.zig).
pub const WellMeasure = enum(u8) {
    /// The area of another well a junction on the gate's net sits in.
    imbalance,
    /// The area of the gate's own well, its net driven only from outside it.
    isolated,
    /// The area of the junctions on the gate's net that sit in other wells.
    unintended_diode,
};

/// `antenna_well` rows: the gate, well and junction layers (the last two
/// conductors), what the row measures and its limit.
pub const AntennaWellTable = struct {
    head: RuleHead = .{},
    gate: std.ArrayList(LayerId) = .empty,
    well: std.ArrayList(LayerId) = .empty,
    junction: std.ArrayList(LayerId) = .empty,
    measure: std.ArrayList(WellMeasure) = .empty,
    max_ratio: std.ArrayList(f64) = .empty,
};

/// The process an `antenna_technology` row is for: no public rule set gives
/// its antenna limits, so the deck states them.
pub const Technology = enum(u8) {
    /// Silicon on insulator: junctions sit on buried oxide, no diode drains.
    soi,
    /// FinFET: the gate's effective area is the drawn one times `gate_factor`.
    finfet,
    /// Wafers bonded face to face: no diode is credited across the bond.
    bonded,
};

/// `antenna_technology` rows: the gate and collector layers (CSR), the
/// technology and the deck's values, null where it wrote `none`.
pub const AntennaTechnologyTable = struct {
    head: RuleHead = .{},
    gate: std.ArrayList(LayerId) = .empty,
    collector_start: std.ArrayList(u32) = .empty,
    collector: std.ArrayList(LayerId) = .empty,
    collector_measure: std.ArrayList(AntennaMeasure) = .empty,
    technology: std.ArrayList(Technology) = .empty,
    max_ratio: std.ArrayList(?f64) = .empty,
    gate_factor: std.ArrayList(?f64) = .empty,
};

/// `antenna_electrical` rows: as `antenna`, with the diode credit terms
/// and the two area tables (CSR by their starts).
pub const AntennaElectricalTable = struct {
    head: RuleHead = .{},
    gate: std.ArrayList(LayerId) = .empty,
    collector_start: std.ArrayList(u32) = .empty,
    collector: std.ArrayList(LayerId) = .empty,
    collector_measure: std.ArrayList(AntennaMeasure) = .empty,
    cut_factor: std.ArrayList(f64) = .empty,
    diode: std.ArrayList(?LayerId) = .empty,
    diode_credit: std.ArrayList(f64) = .empty,
    diode_bonus: std.ArrayList(f64) = .empty,
    area_minus_diode: std.ArrayList(f64) = .empty,
    gate_plus_diode: std.ArrayList(f64) = .empty,
    diode_reduce_start: std.ArrayList(u32) = .empty,
    diode_reduce: std.ArrayList(AreaPoint) = .empty,
    diode_max_ratio_start: std.ArrayList(u32) = .empty,
    diode_max_ratio: std.ArrayList(AreaPoint) = .empty,
    exempt: std.ArrayList(?LayerId) = .empty,
    max_ratio: std.ArrayList(f64) = .empty,
    oxide: std.ArrayList(Oxide) = .empty,
};

/// `density_cmp` rows: the layer, window and step, the bounds, and the
/// optional CMP model and planarisation.
pub const DensityCmpTable = struct {
    head: RuleHead = .{},
    layer: std.ArrayList(LayerId) = .empty,
    window: std.ArrayList([2]Dbu) = .empty,
    step: std.ArrayList([2]Dbu) = .empty,
    min_density: std.ArrayList(?f64) = .empty,
    max_density: std.ArrayList(?f64) = .empty,
    max_neighbour_delta: std.ArrayList(?f64) = .empty,
    cmp: std.ArrayList(?CmpModel) = .empty,
    planarise: std.ArrayList(?Planarise) = .empty,
    include_partial_windows: std.ArrayList(bool) = .empty,
};
