//! The lowered deck's tables: what `lower` writes and every engine reads.
//! In: nothing (types). Out: `Deck` and its tables, every name a `StrId`,
//! every layer a `LayerId`, every length a `Dbu` on the layout grid the deck
//! was read against. Field names follow the Rust deck so later ports map
//! one to one; Rust tuples are named structs here. Every slice lives in the
//! arena the deck was lowered into. Ported from crates/ingest/src/deck/mod.rs.
//!
//! Contents:
//! - `pub const Deck`, `pub const DerivedSupply`
//! - `pub const Reports`, `P2p`, `Coupling`, `PathReport`, `KeyedWaiver`, `WaiverKey`, `Edits`, `FillSpec`, `FillKeep`, `FillCritical`, `FillMask`, `FillGround`, `tieOf`, `WidenSpec`
//! - `pub const PexModels`, `EffectRow`, `EffectRow.Effect.word(e) []const u8`, `WidthSpacing`, `ViaEffectRow`, `FillRow`, `FillTreatment`, `FillTreatment.word(t: FillTreatment) []const u8`,
//!   `TsvModel`, `TsvDepletion`, `DeviceParasitics`; re-exported from silicon.zig: `SubstrateModel` (its `JunctionModel`, `ContactModel`, `RegionModel` rows by `silicon.`)
//! - `pub const Reduction`, `Reduction.changesNetwork(r: Reduction) bool`
//! - `pub const Selection`, `Selection.any(s: Selection) bool`
//! - `pub const ScaleRow`, `ScaleRow.keys`
//! - `pub const TemperatureLaw`, `TemperatureRow`
//! - `pub const Stages`, `StageOf`, `Stages.of(s: Stages, rule: StrId) ?u16`
//! - `pub const ProcessCorner`, `CornerStated`, `CornerEdit`, `CornerValues`, `SensitivityParameter`, `Sensitivity`
//! - `pub const Extraction`, `ExtractionKind`, `ExtractionKind.keepsCoupling(k: ExtractionKind) bool`
//! - `pub const Resistance`, `ResistanceModel`
//! - `pub const RuleSpec`, `ParamValue`, `NamedValue`, `RuleTable`,
//!   `RuleTable.layersOf(t: RuleTable, rule: RuleSpec) []const LayerId`,
//!   `RuleTable.paramsOf(t: RuleTable, rule: RuleSpec) []const NamedValue`,
//!   `RuleTable.findParam(t: RuleTable, rule: RuleSpec, name: StrId) ?ParamValue`
//! - `pub const Connectivity`, `pub const Waiver`
//! - `pub const DeviceRecognition`, `DeviceRecognition.calls(d: *const DeviceRecognition, model: StrId) bool`, `DeviceValue`, `DeviceKind`, `DeviceGeometry`
//! - `pub const Matching`, `MatchingBasis`, `MatchingRow`, `matching_keys`
//! - `pub const LvsControls`, `LvsControls.boxesOn(c: *const LvsControls, row: usize, layout: bool) bool`, `ModelParam`, `IgnoredPin`, `Permute`, `SameNets`, `Swappable`, `SameCells`, `UnusedFilter`,
//!   `UnusedFilter.all`, `UnusedFilter.name(f: UnusedFilter) []const u8`,
//!   `LvsLde`, `LdeWell`, `LvsCount`, `LvsRange`, `LvsLimit`, `LvsLimit.less(a: LvsLimit, b: LvsLimit) bool`,
//!   `LvsTolerance`
//! - re-exported from compare_controls.zig: `LvsTarget`, `ReduceMode`, `LvsReduce`, `ParamFraction`, `ReductionPriority`,
//!   `MergeMode`, `MergeOp`, `MergeNode`, `LvsMerge`, `max_merge_nodes`, `max_name_pattern`, `LvsTrace`, `Subtypes`, `FilterAs`, `FilterSides`, `LvsFilter`
//! - `pub const ProcessStack`
//! - `pub const LayoutRead`, `pub const DuplicateCells`, `pub const TextDepth`, `pub const TextPolicy`,
//!   `pub const TextNumeric`, `pub const OpenNames`, `pub const SoftCheck`
//! - `pub const AbsoluteUnit`, `pub fn absoluteUnit(param: []const u8) ?AbsoluteUnit`
//! - `pub fn pinNames(kind: DeviceKind) []const []const u8`

const std = @import("std");
const assert = std.debug.assert;
const geom = @import("geom");
const Dbu = geom.Dbu;
const DbuArea = geom.DbuArea;
const LayerId = geom.LayerId;
const StrId = geom.StrId;
const Qty = geom.Qty;
const deck_layers = @import("layers.zig");
const LayerTable = deck_layers.LayerTable;
const Dim = @import("kinds.zig").Dim;
const Measures = @import("measure.zig").Measures;
const props = @import("props.zig");
const Hierarchy = @import("hierarchy.zig").Hierarchy;
const Recipes = @import("recipe.zig").Recipes;
const Patterns = @import("pattern.zig").Patterns;
const edit_rows = @import("edits.zig");
const compare_controls = @import("compare_controls.zig");
const silicon = @import("silicon.zig");
const cap_patterns = @import("cap_patterns.zig");
const duplicate_cells = @import("../gds/duplicate_cells.zig");
const text_policy = @import("../text_policy.zig");

/// A parsed, validated, grid-resolved deck, built by `parseDeck` or by
/// `lower` from a `DeckSource`. Only meaningful with a layout on the grid it
/// was parsed against.
pub const Deck = struct {
    /// The `grid` statement, nm: what every deck length is a multiple of;
    /// set by `parseDeck` only, null for a deck lowered from a source.
    grid_nm: ?f64 = null,
    /// Drawn and derived layers, and the stream pairs the deck ignores.
    layers: LayerTable = .{},
    /// The `unwritten` statements, in deck order: what the deck knows it
    /// does not do with a layer it declares.
    unwritten: []const @import("unwritten.zig").Unwritten = &.{},
    /// Every `rule` statement, in deck order.
    rules: RuleTable = .{},
    /// The `connect` statements: what carries a net, and how layers join.
    connectivity: Connectivity = .{},
    /// The `device` statements.
    devices: DeviceRecognition = .{},
    /// The `matching` statements: a device model's mismatch coefficients, as
    /// stated, at most one row per model.
    matching: []const MatchingRow = &.{},
    /// The `pex` statements: the parasitic stack, per layer.
    stack: ProcessStack = .{},
    /// The `temperature` statement's operating temperature, absolute; null
    /// when the deck states none. `stack.sheet_res_ohm_sq` is already at it.
    temperature: ?Qty(.temperature, .base) = null,
    /// The `extraction` statement: which parasitics PEX writes out.
    extraction: Extraction = .{},
    /// The `resistance` statement: how PEX reads a region's resistance.
    resistance: Resistance = .{},
    /// Each process corner's whole stack, in the order the deck first names
    /// them. Empty: the nominal stack alone.
    corners: []const ProcessCorner = &.{},
    /// The `sensitivity` lines, in deck order (P23).
    sensitivities: []const Sensitivity = &.{},
    /// The order a staged run checks the rules in.
    stages: Stages = .{},
    /// Each `waive` line: a rule and the layer whose shapes waive it.
    waivers: []const Waiver = &.{},
    /// Each `waive <rule> net|device|path` line: a rule and what its
    /// waived findings are about (report E41), in deck order.
    keyed_waivers: []const KeyedWaiver = &.{},
    /// The drawn layer whose shapes' extent is the die; null: the drawn
    /// layers' extent is the die.
    boundary: ?LayerId = null,
    /// The `temperature` statement and the `pex` coefficients as written.
    temperature_law: ?TemperatureLaw = null,
    /// The `lvs` statements.
    lvs: LvsControls = .{},
    /// The parasitic models beyond the stack (`pex_fill`, …), as written.
    pex_models: PexModels = .{},
    /// The layout edits the deck configures (`fill`, `widen`), as written.
    edits: Edits = .{},
    /// What the text report adds after the findings (`report`), as written.
    reports: Reports = .{},
    /// The `measure` rules' programs, as written: each names its rule by id,
    /// whose `rules` row (kind `measure`) holds its layers and parameters.
    measures: Measures = .{},
    /// The device property programs as written (L11); each recogniser's
    /// compiled program is `devices.code`.
    programs: props.Programs = .{},
    /// The `hierarchy` statements: how rules and cells are to be processed.
    /// This build checks flat; a run refuses a deck asking for more.
    hierarchy: Hierarchy = .{},
    /// The `recipe` statements, each expanded to its rules (D56).
    recipes: Recipes = .{},
    /// The layer-map files the `layermap` lines read, by path, in reading
    /// order (a `.lyt` then the `.lyp` it names); their rows are drawn
    /// layers in `layers`.
    layermaps: []const []const u8 = &.{},
    /// The `pattern` statements, as written: the circuits the ERC pattern
    /// kinds look for.
    patterns: Patterns = .{},
    /// The files the deck's `include` lines read, by path, in the order
    /// first included; empty for a one-file deck.
    includes: []const []const u8 = &.{},
    /// The `layout` statements: how the layout file is read.
    layout: LayoutRead = .{},
    /// The `derived_supply` statements, one per net, in deck order.
    derived_supplies: []const DerivedSupply = &.{},
};

/// One `derived_supply` statement, its names interned: a net held within
/// `[min_mv, max_mv]` by a circuit the voltage propagation cannot see
/// through (a charge pump, a regulator), made from supply `from` when
/// stated. Invariant: `min_mv <= max_mv`, both finite; `from != net`.
pub const DerivedSupply = struct { net: StrId, min_mv: f64, max_mv: f64, from: ?StrId = null };

/// The `layout` statements: how a run reads the layout file the deck is
/// checked against.
pub const LayoutRead = struct {
    /// `layout duplicate_cells`: which definition of a cell name the file
    /// defines more than once is read; refused unless stated.
    duplicate_cells: DuplicateCells = .refuse,
    /// `layout text_depth`: which cells' texts are placed as labels; the
    /// top cell's alone unless stated.
    text_depth: TextDepth = .top,
    /// `layout text_cut`, `text_replace` and `text_numeric`: what becomes
    /// of each label's text before it binds (catalog LVS-001, report id
    /// L06); every text as placed unless stated.
    text: TextPolicy = .{},
};

/// The label text policy (text_policy.zig).
pub const TextPolicy = text_policy.TextPolicy;

/// `layout text_numeric`: whether an all-digit text names a net.
pub const TextNumeric = enum(u1) { keep, ignore };

/// `lvs open_names`: every piece of an open keeps its label's name, or
/// only the piece holding the lowest-numbered shape.
pub const OpenNames = enum(u1) { keep_all, keep_one };

/// `lvs soft_check`: where an `lvs.soft_conflict` row sits, on the lower
/// piece's shape or on the losing net's upper shape.
pub const SoftCheck = enum(u1) { lower, upper };

/// Which definition of a cell name defined more than once is read.
pub const DuplicateCells = duplicate_cells.Policy;

/// Which cells' texts a run places as labels (`text_depth`), or its
/// selections read (`select_text_depth`, `LayerTable.select_text_depth`).
pub const TextDepth = deck_layers.TextDepth;

/// The `report` statements: measurements printed after the findings, none
/// a check. Shared with `DeckSource`, so its lists grow in the deck's arena.
pub const Reports = struct {
    /// `report p2p "<net>" at [(x, y), ..]`, in deck order (catalog PEX-016).
    p2p: std.ArrayList(P2p) = .empty,
    /// `report coupling "<net>" "<net>"`, in deck order (catalog PEX-016).
    coupling: std.ArrayList(Coupling) = .empty,
    /// `report cluster <len>`, at most once (catalog FLOW-010).
    cluster: ?Dbu = null,
    /// `report path <rule id> [heatmap <len>]`, in deck order, each rule
    /// once (catalog ERC-E16).
    path: std.ArrayList(PathReport) = .empty,
};

/// A resistance rule whose findings a run explains: each one's least
/// resistive path, its per-layer breakdown and, when `pitch` is positive,
/// the resistance from its first end over a grid of that pitch.
pub const PathReport = struct { rule: []const u8, pitch: Dbu = 0 };

/// A net and two or more points on it; `transfer` (`report p2p .. transfer`)
/// also asks for the transfer resistances, the first point the return.
pub const P2p = struct { net: []const u8, points: []const [2]Dbu, transfer: bool = false };
/// Two nets whose total coupling capacitance a PEX run reports.
pub const Coupling = struct { a: []const u8, b: []const u8 };

/// What `gpurify fill` and `gpurify enhance` draw (edits.zig).
pub const Edits = edit_rows.Edits;
pub const FillSpec = edit_rows.FillSpec;
pub const FillKeep = edit_rows.FillKeep;
pub const FillCritical = edit_rows.FillCritical;
pub const FillMask = edit_rows.FillMask;
pub const FillGround = edit_rows.FillGround;
pub const tieOf = edit_rows.tieOf;
pub const WidenSpec = edit_rows.WidenSpec;

/// The parasitic models beyond the `pex` stack, by layer name as written.
pub const PexModels = struct {
    /// `pex_fill <layer> floating|grounded|ignored [virtual]` (catalog
    /// PEX-012); `virtual`: drawn by the layer's `fill` line in the run.
    fill: std.ArrayList(FillRow) = .empty,
    /// `pex_device "<model>" gate_contact_cap <c> gate_diffusion_cap <c>` (PEX-011).
    device: std.ArrayList(DeviceParasitics) = .empty,
    /// `pex_tsv <cut layer> length <l> liner <t> liner_k <k>` (PEX-015).
    tsv: std.ArrayList(TsvModel) = .empty,
    /// `pex_substrate ...`, at most one (PEX-013).
    substrate: ?SubstrateModel = null,
    /// The `pex_junction` lines (P30): wells and diffusions as doped
    /// volumes behind a junction capacitance, in deck order.
    junctions: std.ArrayList(silicon.JunctionModel) = .empty,
    /// The `pex_contact` lines (P30): a substrate port layer's specific
    /// contact resistivity.
    contacts: std.ArrayList(silicon.ContactModel) = .empty,
    /// The `pex_doping` and `pex_trench` lines (P30), in deck order.
    regions: std.ArrayList(silicon.RegionModel) = .empty,
    /// The `pex_reduce` lines (PEX-008, P32, P33).
    reduction: Reduction = .{},
    /// The `pex_select` lines (P34).
    select: Selection = .{},
    /// `pex_exclude <marker layer>`, zero or more (P34): every other
    /// layer's shapes inside the marker are erased before extraction.
    exclude: std.ArrayList([]const u8) = .empty,
    /// The `pex_scale` lines in deck order (P38), each applied in turn.
    scale: std.ArrayList(ScaleRow) = .empty,
    /// The process-effect lines (`pex_etch`, `pex_sheet`, `pex_density`,
    /// `pex_colour`, `pex_profile`; report P10, P11, P12), in deck order.
    effects: std.ArrayList(EffectRow) = .empty,
    /// The `pex_via` lines (report P11), in deck order.
    via_effects: std.ArrayList(ViaEffectRow) = .empty,
    /// `pex_partial` (P36): a netlist of a layout LVS did not pass, or of
    /// one with black boxes, must-connect joins or a label short or open,
    /// is named in the layout's own terms instead of refused.
    partial: bool = false,
    /// The `pex_patterns` and `pex_pattern` lines (P01, P02): the pattern
    /// capacitance tables `gpurify characterise` writes.
    patterns: cap_patterns.CapPatterns = .{},
    /// The `pex_field` lines (P04): the nets the field solver takes.
    field: cap_patterns.FieldPolicy = .{},
};

/// One process-effect line on a conductor layer, as written; lengths in
/// nm, resistances in Ω.
pub const EffectRow = struct {
    layer: []const u8,
    effect: Effect,

    /// The line's effect, one per statement.
    pub const Effect = union(enum) {
        /// `pex_etch`: the total width change over drawn width and spacing.
        etch: WidthSpacing,
        /// `pex_sheet`: the sheet resistance over drawn width and spacing.
        sheet: WidthSpacing,
        /// `pex_density`: thickness (nm) over drawn density (0 to 1) in a
        /// window of side `window_nm`.
        density: struct { window_nm: f64, points: []const [2]f64 },
        /// `pex_colour`: two mask layers, each mask's sheet, the shift of
        /// mask 2 (nm).
        colour: struct { masks: [2][]const u8, sheet_ohm_sq: [2]f64, shift_nm: [2]f64 },
        /// `pex_profile`: side-wall angle (degrees), air-gap spacing and
        /// damaged film (nm), the film's permittivity.
        profile: struct { sidewall_deg: f64 = 90, air_gap_nm: f64 = 0, damage_nm: f64 = 0, damage_k: f64 = 0 },

        /// The statement's keyword.
        pub fn word(e: Effect) []const u8 {
            return switch (e) {
                .etch => "pex_etch",
                .sheet => "pex_sheet",
                .density => "pex_density",
                .colour => "pex_colour",
                .profile => "pex_profile",
            };
        }
    };
};

/// A table over drawn width and spacing (nm): `values[i · spacings.len +
/// j]` at `(widths[i], spacings[j])`, both grids strictly ascending.
pub const WidthSpacing = struct { widths_nm: []const f64, spacings_nm: []const f64, values: []const f64 };

/// One `pex_via` line: resistance per cut (Ω) over cut area (nm²), a
/// factor over enclosure coverage (0 to 1) and one over current (µA);
/// each a list of points, ascending, null when not stated.
pub const ViaEffectRow = struct {
    layer: []const u8,
    area: ?[]const [2]f64 = null,
    coverage: ?[]const [2]f64 = null,
    current: ?[]const [2]f64 = null,
};

/// One `pex_scale` line: what-if factors on the extracted values, on every
/// net or on the named nets.
pub const ScaleRow = struct {
    /// Resistance (and substrate resistance), every capacitance, the
    /// coupling capacitance on top of that, and inductance (and mutual
    /// inductance); 1 for a factor the line does not state.
    factors: [4]f64 = @splat(1.0),
    /// `nets "<net>" ..`: only elements on these nets (a coupling when
    /// either of its nets is one); empty: every net.
    nets: []const []const u8 = &.{},

    /// The keywords of `factors`, in order.
    pub const keys = [4][]const u8{ "resistance", "capacitance", "coupling", "inductance" };
};

/// Which nets the PEX outputs keep, one field per `pex_select` form; the
/// default keeps every net, and two forms keep their union.
pub const Selection = struct {
    /// `pex_select nets "<net>" ..`: the nets of these names.
    nets: std.ArrayList([]const u8) = .empty,
    /// `pex_select active`: every net a device terminal sits on or a label
    /// names.
    active: bool = false,

    /// Whether any `pex_select` line was stated.
    pub fn any(s: Selection) bool {
        return s.active or s.nets.items.len != 0;
    }
};

/// How the extracted network is thinned past its extraction type: one
/// field per `pex_reduce` line, each stated at most once. The default
/// reduces nothing.
pub const Reduction = struct {
    /// `pex_reduce coupling_ratio <f>`: a coupling below this fraction of
    /// each of its two nets' total capacitance is grounded; 0: none.
    coupling_ratio: f64 = 0,
    /// `pex_reduce r_only`: every node that carries no capacitance is
    /// eliminated, which keeps every resistance between the others exactly.
    r_only: bool = false,
    /// `pex_reduce series [max_resistance <R>]`: a node between two
    /// resistors is merged away while the merged resistor stays at or
    /// under this many ohms (infinite without `max_resistance`); null: no
    /// series merging.
    series_max_ohm: ?f64 = null,
    /// `pex_reduce ticer <time>`: a node whose time constant (its
    /// capacitance over its conductance) is at or under this many
    /// femtoseconds is eliminated; null: none.
    ticer_fs: ?f64 = null,
    /// `pex_reduce pi`: SPEF writes each net a device terminal sits on as
    /// a `*R_NET`, its pi model and each load's Elmore delay (`extraction
    /// rc` only, no corners or sensitivities).
    pi: bool = false,

    /// Whether any line eliminates nodes or grounds couplings.
    pub fn changesNetwork(r: Reduction) bool {
        return r.coupling_ratio > 0 or r.r_only or r.series_max_ohm != null or r.ticer_fs != null;
    }
};

pub const FillRow = struct { layer: []const u8, treatment: FillTreatment, virtual: bool = false };

/// How PEX treats metal fill, as StarRC and Quantus offer it.
pub const FillTreatment = enum {
    floating,
    grounded,
    ignored,

    /// The word the deck writes.
    pub fn word(t: FillTreatment) []const u8 {
        return @tagName(t);
    }
};

/// One `pex_tsv` line; each optional part null when the line states none:
/// the fill metal's resistivity, Ω·µm (`resistivity`: each cut then reads
/// `ρ·length / area` in place of the `pex` row's value per cut), the
/// silicon's depletion around the liner (`doping`, `substrate`, `bias`,
/// all three or none), and how far apart, nm, two cuts' centres may be and
/// still couple through the silicon (`coupling_reach`).
pub const TsvModel = struct { layer: []const u8, length_nm: f64, liner_nm: f64, liner_k: f64, resistivity_ohm_um: ?f64 = null, depletion: ?TsvDepletion = null, coupling_reach_nm: ?f64 = null };

/// The MOS capacitor a TSV makes with its silicon: the substrate's
/// doping, cm⁻³, its type, and the TSV's voltage over the flat-band
/// voltage, mV (depleting a p substrate when positive, an n one when
/// negative).
pub const TsvDepletion = struct { doping_per_cm3: f64, substrate: enum { p, n }, bias_mv: f64 };

/// One `pex_device` line, each capacitance per µm of gate width per side
/// (both 0 when the line states none); `lde` writes the model's `lvs lde`
/// measures on its SPICE cards (report P14); `gate_sheet_ohm`, the gate's
/// sheet resistance in Ω per square (0 when the line states none), puts
/// a node inside each gate behind its distributed resistance, and
/// `trench_contact_ohm_um`, the source's and drain's contact resistance
/// times the gate's width in Ω·µm (0 for none), one inside each source and
/// drain behind it (report P13).
pub const DeviceParasitics = struct { model: []const u8, gate_contact_af_um: f64 = 0.0, gate_diffusion_af_um: f64 = 0.0, lde: bool = false, gate_sheet_ohm: f64 = 0.0, trench_contact_ohm_um: f64 = 0.0 };

/// `temperature T nominal T0` and, per `pex` row, its sheet resistance at
/// `T0` with its coefficients, kept so the deck can be written again.
pub const TemperatureLaw = struct {
    operating_k: f64,
    nominal_k: f64,
    rows: []const TemperatureRow,
};

/// One `pex` row's layer, sheet resistance at `T0` (Ω/sq) and `tc1`, `tc2`;
/// with a `dielectric_tc`, also its dielectric, area and fringe
/// capacitance at `T0`, which the stack holds at the operating temperature.
pub const TemperatureRow = struct {
    layer: LayerId,
    sheet_ohm_sq: f64,
    tc1: f64,
    tc2: f64,
    dielectric_tc: ?f64 = null,
    dielectric_k: f64 = 0,
    area_cap_af_um2: f64 = 0,
    fringe_cap_af_um: f64 = 0,
};

/// A staged deck's stages: a run checks them in order, and once a stage
/// finds an error the later stages are not checked.
pub const Stages = struct {
    /// Each stage's name, in deck order. Empty: the deck is not staged.
    name: []const StrId = &.{},
    /// Each staged rule's id and its stage, an index into `name`.
    of_rule: []const StageOf = &.{},

    /// The stage `rule` is checked in: its own, or the last one for a rule no
    /// stage lists; null when the deck is not staged.
    pub fn of(s: Stages, rule: StrId) ?u16 {
        if (s.name.len == 0) return null;
        for (s.of_rule) |r| if (r.rule == rule) return r.stage;
        return std.math.lossyCast(u16, s.name.len - 1);
    }
};

pub const StageOf = struct { rule: StrId, stage: u16 };

/// A process corner, one physical state: the nominal stack with the
/// corner's stated values in place of the nominal ones, read at its own
/// temperature, over the drawn geometry with its edits (P19, P20, P22).
pub const ProcessCorner = struct {
    name: StrId,
    /// Every layer's row at this corner, indexed as `Deck.stack` is.
    stack: ProcessStack,
    /// The corner's lines as written, so the deck prints exactly.
    stated: []const CornerStated,
    /// The corner's own temperature, kelvin; null reads it at the deck's.
    temperature_k: ?f64 = null,
    /// The layers whose capacitance the corner's temperature leaves as at
    /// the nominal temperature: their rows state no `dielectric_tc`. In
    /// the deck's `pex` row order.
    unmoved: []const LayerId = &.{},
    /// Geometry edits, applied to the shapes R and C are read from, never
    /// to connectivity; at most one bias and one shift per layer.
    edits: []const CornerEdit = &.{},
};

pub const CornerStated = struct { layer: LayerId, values: CornerValues };

/// One geometry edit of a corner's layer: every edge out by `bias` grid
/// units (in for a negative one), then the whole layer moved by `shift`.
pub const CornerEdit = struct { layer: LayerId, bias: Dbu = 0, shift: [2]Dbu = .{ 0, 0 } };

/// A `corner` line's values, in `pex_keys` order: thickness (nm), height
/// (nm), sheet (Ω/sq at nominal), dielectric, area_cap (aF/µm²), fringe_cap
/// (aF/µm), tc1 (1/K), tc2 (1/K²), dielectric_tc (1/K), side dielectric;
/// null where the line states none.
pub const CornerValues = [10]?f64;

/// What a `sensitivity` line differentiates by (P23).
pub const SensitivityParameter = enum { width, thickness, height, dielectric };

/// One parameter every R and C is differentiated by, by central finite
/// difference: `step` in nm (`width`: the whole width change, both edges,
/// so each moves `step / 2`) or, for `dielectric`, in relative permittivity.
pub const Sensitivity = struct { layer: LayerId, parameter: SensitivityParameter, step: f64 };

/// The `extraction` statement. Without one, every element is kept (`rcc`).
pub const Extraction = struct {
    kind: ExtractionKind = .rcc,
    /// A coupling below this many aF is grounded; zero grounds none.
    coupling_threshold_af: f64 = 0,
    /// `coupling_halo n`; null: no reach stated, so no capacitance extracted.
    coupling_halo: ?f64 = null,
};

/// The `resistance` statement (catalog PEX-001, PEX-016): how a PEX run
/// reads each conductor region's resistance. Without one, `region`.
pub const Resistance = struct {
    model: ResistanceModel = .region,
    /// `cell <len>`: the mesh's pitch, and the side of the square a pin or
    /// a point-to-point point contacts; zero with no statement.
    cell: Dbu = 0,
    /// `plate <r>`: under `path`, a region whose width over length (of the
    /// rectangle with its area and perimeter) reaches `r` is meshed.
    plate_ratio: ?f64 = null,
    /// `nets ["..", ..]`: under `path`, these nets are meshed.
    mesh_nets: []const []const u8 = &.{},
};

/// How a region's resistance is read.
pub const ResistanceModel = enum {
    /// `Rs L / W` of the rectangle with the region's area and perimeter,
    /// one resistor per region, the regions chained.
    region,
    /// The current's path between the region's terminals (pins and via
    /// landings), by a field solve at the region's own scale.
    path,
    /// The same at the deck's `cell` pitch, every region.
    mesh,
};

/// An extraction type, as Calibre names them.
pub const ExtractionKind = enum {
    r,
    c,
    cc,
    rc,
    rcc,

    /// Whether the type keeps coupling capacitance between nets.
    pub fn keepsCoupling(k: ExtractionKind) bool {
        return k == .cc or k == .rcc;
    }
};

/// One rule, layers resolved and lengths already `Dbu`. Its layers are
/// `RuleTable.layer_ref[layer_start..][0..layer_len]`, its parameters likewise.
pub const RuleSpec = struct {
    /// The rule's id with every `{name}` replaced; unique within a deck.
    id: StrId,
    /// The engine kind the deck's spelling resolved to (`min_width`).
    kind: StrId,
    layer_start: u32,
    layer_len: u32,
    param_start: u32,
    param_len: u32,
};

/// A rule parameter, already in the unit the engines store.
pub const ParamValue = union(enum) {
    /// A length in grid units, exact on the layout grid.
    length: Dbu,
    /// Any other real number in its dimension's engine unit (mV, µA, A/m,
    /// ohm, K, eV, h; a ratio bare, `%` already divided).
    ratio: f64,
    /// A whole count, or an angle in whole degrees.
    count: u32,
    /// `true`/`false`, `nets: same`, `maximum`, or `warning`.
    flag: bool,
    /// An area in square grid units.
    area: DbuArea,
    layer: LayerId,
    /// A device model name a `device` statement declares, interned.
    model: StrId,
};

pub const NamedValue = struct { name: StrId, value: ParamValue };

/// Every rule in the deck, SoA with CSR side arrays.
pub const RuleTable = struct {
    /// One row per `rule` statement, in deck order.
    spec: []const RuleSpec = &.{},
    /// Every rule's layer arguments, in the order its engine kind takes them.
    layer_ref: []const LayerId = &.{},
    /// Parameter name and value; a list is one row per element.
    param: []const NamedValue = &.{},

    pub fn layersOf(t: RuleTable, rule: RuleSpec) []const LayerId {
        return t.layer_ref[rule.layer_start..][0..rule.layer_len];
    }

    pub fn paramsOf(t: RuleTable, rule: RuleSpec) []const NamedValue {
        return t.param[rule.param_start..][0..rule.param_len];
    }

    /// One parameter by name: the first row for a list, null when absent.
    pub fn findParam(t: RuleTable, rule: RuleSpec, name: StrId) ?ParamValue {
        for (t.paramsOf(rule)) |row| if (row.name == name) return row.value;
        return null;
    }
};

/// What connects to what. `via_cut` pairs with `via_connects`, and
/// `label_layer` with `label_names`, by index.
pub const Connectivity = struct {
    /// The layers that carry a net, in the order written.
    conductors: []const LayerId = &.{},
    via_cut: []const LayerId = &.{},
    via_connects: []const [2]LayerId = &.{},
    /// Per via row, the row that heads its `connect via` stack (catalog
    /// LVS-007): itself for a plain via and a stack's first pair. A later
    /// row's cut is a hidden derived layer, the stated cut outside the
    /// stack's earlier lower layers. Empty when the deck states no stack.
    via_stack: []const u32 = &.{},
    /// `connect soft_via` rows (catalog LVS-003): the cut, and the upper
    /// and lower layer it joins one way: each piece of the lower side takes
    /// one net that reaches it (topology/soft.zig). Empty: none stated.
    soft_cut: []const LayerId = &.{},
    soft_connects: []const [2]LayerId = &.{},
    /// Whether shapes on one conductor layer connect by touching.
    intra_layer_touch: bool = false,
    /// Net-only layers, each one net (the substrate); not conductors.
    global: []const LayerId = &.{},
    /// The drawn layer a `TEXT` is on...
    label_layer: []const LayerId = &.{},
    /// ...and the conductor whose shapes it names.
    label_names: []const LayerId = &.{},
};

pub const Waiver = struct { rule: StrId, layer: LayerId };

/// A waiver keyed by what a finding is about rather than where it lies.
pub const KeyedWaiver = struct { rule: StrId, key: WaiverKey };

/// `net`: a glob over the names of a finding's net; `device`: a glob over
/// its device's name; `path`: two points, one on each of its two shapes,
/// in either order.
pub const WaiverKey = union(enum) {
    net: []const u8,
    device: []const u8,
    path: [2][2]Dbu,
};

/// How to recognise devices: one row per `device` statement. A terminal's
/// role is its position: `mos` gate, source, drain, bulk; `bjt` base,
/// emitter, collector, bulk; two-pin kinds pin 0, pin 1.
pub const DeviceRecognition = struct {
    kind: []const DeviceKind = &.{},
    /// The layer each of whose shapes is one device.
    marker: []const LayerId = &.{},
    /// Recogniser `i`'s terminals are `terminal[terminal_start[i]..terminal_start[i + 1]]`;
    /// one longer than `kind`, or empty with no device.
    terminal_start: []const u32 = &.{},
    terminal: []const LayerId = &.{},
    model: []const StrId = &.{},
    /// One row per recogniser; a table built by hand may leave it short.
    value: []const DeviceValue = &.{},
    /// A `mos` row's `fins` layer: its size is the count of that layer's
    /// shapes under the marker (`nfin`), never a width. One row per
    /// recogniser, null for none; a table built by hand may leave it short.
    fins: []const ?LayerId = &.{},
    /// How each row measures its devices (`measure`); a table built by
    /// hand may leave it short, and a missing row is `box`.
    measure: []const DeviceGeometry = &.{},
    /// Each row's `properties` call as written, null for none; a table
    /// built by hand may leave it short.
    call: []const ?props.Call = &.{},
    /// Each row's property program, compiled (L11); empty with none.
    code: props.Code = .{},
    /// The models whose rows say `subckt`: a simulator calls each as a
    /// subcircuit, its card an `X`. Ascending, each once.
    called: []const StrId = &.{},
    /// The `netlist_scale` statement, nm.
    netlist_scale_nm: ?f64 = null,
    /// The word `all` after it: every length on every card is in that
    /// unit, a suffixed one too, as SPICE's `.option scale` reads it;
    /// without it, an `X` card's bare values only.
    netlist_scale_all: bool = false,
    /// The `netlist_positional_wl` statement: a transistor card's bare
    /// numbers after its model are `l`, `w`, `ad`, `as`, `pd`, `ps`, `nrd`,
    /// `nrs` in turn, HSPICE's order (report id L17); without it they are
    /// an error.
    netlist_positional_wl: bool = false,

    /// Whether `model`'s cards are `X` calls (`called`).
    pub fn calls(d: *const DeviceRecognition, model: StrId) bool {
        return std.sort.binarySearch(StrId, d.called, model, orderId) != null;
    }

    fn orderId(want: StrId, at: StrId) std.math.Order {
        return std.math.order(@backingInt(want), @backingInt(at));
    }
};

/// The values a `device` statement may give; null is not computed, never zero.
pub const DeviceValue = struct {
    sheet_ohm_sq: ?f64 = null,
    area_cap_af_um2: ?f64 = null,
    fringe_cap_af_um: ?f64 = null,
    inductance_nh: ?f64 = null,
    on_gate_min_mv: ?f64 = null,
    on_gate_max_mv: ?f64 = null,
    /// `vth`, a `mos` that states `on_gate_min` (n-channel) or
    /// `on_gate_max` (p-channel): its zero-bias threshold magnitude, mV,
    /// > 0. With it the voltage propagation passes a high level through an
    /// n-channel only up to its gate less the threshold, and a low level
    /// through a p-channel only down to its gate plus it (catalog ERC-F1).
    vth_mv: ?f64 = null,
    /// `gamma`, with `vth`: the body-effect coefficient, sqrt(V), > 0
    /// (SPICE level 1's `GAMMA`): the threshold is
    /// `vth + gamma (sqrt(phi + Vsb) - sqrt(phi))`.
    body_gamma: ?f64 = null,
    /// `phi`, with `gamma`: the surface potential, mV, > 0 (`PHI`).
    body_phi_mv: ?f64 = null,
    /// `corner`, a resistor under `measure path`: the squares one
    /// right-angle bend of its body counts, 0 < c <= 1; null is Hall's
    /// 0.559 (measure/resistor.zig).
    corner_squares: ?f64 = null,
    /// `fin_width`, a finned `mos` under `measure edges`: the width of one
    /// fin, in grid units, > 0; with it the transistor gets the BSIM-CMG
    /// junction terms `asej`, `adej`, `psej`, `pdej` (measure/finfet.zig).
    fin_width: ?Dbu = null,
    /// `fin_pitch`, a finned `mos`: fin to fin, in grid units, > 0; with it
    /// the transistor's `w` is its fins times the pitch.
    fin_pitch: ?Dbu = null,
};

/// How a recogniser measures its devices, the `device` statement's
/// `measure` word (catalog LVS-060).
pub const DeviceGeometry = enum(u8) {
    /// No word: `w` and `l` from the marker's box, a terminal measured only
    /// where it is one polygon no other of its layer touches.
    box,
    /// `measure edges`, a `mos` only: `w` the mean of the edge lengths the
    /// gate shares with its source and with its drain, `l` the gate's area
    /// over `w`, and each diffusion the whole region its touching pieces
    /// make (KLayout's `DeviceExtractorMOS3Transistor`).
    edges,
    /// `measure path`, a `resistor` only: `l` the body's centre path
    /// between its two terminals' faces, each right-angle bend counted as
    /// the row's `corner` squares, `w` the mean face (catalog LVS-061).
    path,
    /// `measure plate`, a `capacitor` only: `w` and `l` the plate's sides,
    /// shorter first, where the marker is a rectangle (catalog LVS-062).
    plate,
    /// `measure emitters`, a `bjt` only: the emitter count `ne`, the
    /// emitters' total area and perimeter, and the base's and the
    /// collector's regions (catalog LVS-064).
    emitters,
    /// `measure spiral`, an `inductor` only: the spiral's turns, outer and
    /// inner diameter, trace width and spacing, and its inductance by
    /// Mohan's closed forms (catalog LVS-065).
    spiral,
};

/// The device families, in the deck as `mos`, `bjt`, `resistor`,
/// `capacitor`, `diode`, `inductor`; `cell` is a black box no statement declares.
pub const DeviceKind = enum { mos, bjt, resistor, capacitor, diode, inductor, cell };

/// A device model's mismatch coefficients in SI, each positive, null where
/// the deck states none: unknown, never zero. W, L and A_E are drawn.
pub const Matching = struct {
    /// V·m: σ(ΔV_T) = avt / √(W·L).
    avt: ?f64 = null,
    /// m (a fraction times a length): σ(Δβ/β) = abeta / √(W·L).
    abeta: ?f64 = null,
    /// m: a resistor body's σ(ΔR/R) = ar / √(W·L).
    ar: ?f64 = null,
    /// V/m: the threshold-voltage gradient, σ(ΔV_T) = svt · D for two
    /// devices D apart.
    svt: ?f64 = null,
    /// m: σ(ΔI_S/I_S) = ka / √A_E, A_E the emitter area.
    ka: ?f64 = null,
};

/// What a `matching` statement's area coefficients (all but `svt`) are of:
/// the difference between two identical devices (`pair`, Pelgrom's), or
/// one device (`single`, a SPICE mismatch model's), √2 times smaller.
pub const MatchingBasis = enum { pair, single };

/// One `matching` statement, its model interned, its values as stated.
pub const MatchingRow = struct { model: StrId, basis: MatchingBasis, stated: Matching };

/// The `matching` keys, each a `Matching` field: what it measures, the
/// device kind whose model it belongs to, and the unit it is printed in.
pub const matching_keys = [_]struct { name: []const u8, dim: Dim, kind: DeviceKind, unit: []const u8 }{
    .{ .name = "avt", .dim = .voltage_length, .kind = .mos, .unit = "mV·um" },
    .{ .name = "abeta", .dim = .fraction_length, .kind = .mos, .unit = "%·um" },
    .{ .name = "ar", .dim = .fraction_length, .kind = .resistor, .unit = "%·um" },
    .{ .name = "svt", .dim = .voltage_per_length, .kind = .mos, .unit = "uV/um" },
    .{ .name = "ka", .dim = .fraction_length, .kind = .bjt, .unit = "%·um" },
};

/// The `lvs` statements, models interned.
pub const LvsControls = struct {
    default_tolerance: ?f64 = null,
    tolerance: []const LvsTolerance = &.{},
    ignore_parameter: []const ModelParam = &.{},
    asymmetric: []const StrId = &.{},
    permute: []const Permute = &.{},
    ignore: []const StrId = &.{},
    ignore_shorted: []const StrId = &.{},
    ports_by_name: bool = false,
    range: []const LvsRange = &.{},
    relaxed: bool = false,
    connect_implicit: []const []const u8 = &.{},
    connect_explicit: []const []const StrId = &.{},
    max_res: ?f64 = null,
    min_caps: ?f64 = null,
    same_nets: []const SameNets = &.{},
    count: []const LvsCount = &.{},
    lde: []const LvsLde = &.{},
    recognize_gates: bool = false,
    /// `lvs split_gates`: the inner nets of transistor chains drawn as split
    /// fingers are joined before reduction (KLayout's `split_gates`).
    split_gates: bool = false,
    /// `lvs blackbox "<pattern>" [layout|reference|both]`: cell-name globs
    /// compared by their pins alone (catalog LVS-033; report id L29).
    blackbox: []const []const u8 = &.{},
    /// The side each `blackbox` pattern boxes, parallel to it; empty boxes
    /// every pattern on both sides (`boxesOn`).
    blackbox_side: []const FilterSides = &.{},
    /// `lvs swappable "<cell>" <pin> ...`: pins of a cell, by port name,
    /// that trade places wherever the cell is compared by its pins (report
    /// id L26).
    swappable: []const Swappable = &.{},
    filter_unused: []const UnusedFilter = &.{},
    supply: []const StrId = &.{},
    /// `lvs power` and `lvs ground`: the names of the power and of the
    /// ground nets. Each is a supply as `supply` is, and a layout net
    /// carrying both kinds, or a list no layout net carries, is a supply
    /// error (`lvs.supply_error`, catalog LVS-021; report id L08).
    power: []const StrId = &.{},
    ground: []const StrId = &.{},
    /// `lvs abort_on_supply_error`: a supply error refuses the comparison.
    abort_on_supply_error: bool = false,
    /// `lvs virtual_connect colon`: a label ending in `:` names the net
    /// without the colon, and that name is must-connect (catalog LVS-002;
    /// report id L01). `virtual_report`: the joins it makes are reported.
    virtual_colon: bool = false,
    virtual_report: bool = false,
    /// `lvs must_join_all_ports`: the ports of each pin of a LEF macro
    /// stating `LEF58_MUSTJOINALLPORTS` must lie on one layout net
    /// (`lvs.must_join`, catalog LVS-002; report id L01).
    must_join_all_ports: bool = false,
    /// The names a colon label gave, ascending, each once: written by the
    /// run's load from the layout's labels, empty without `virtual_colon`.
    colon_names: []const StrId = &.{},
    /// `lvs port_text`: the text layers whose labels make a layout net a
    /// port, by layer name (catalog LVS-022; report id L07). Empty: every
    /// labelled net is a port.
    port_text: []const StrId = &.{},
    /// `lvs port_polygon`: the layers, by name, whose shapes a port text
    /// must lie in to make a port (boundary inclusive; catalog LVS-022,
    /// report id L07). Empty: a port text is a port wherever it lies.
    port_polygon: []const StrId = &.{},
    /// The names a label on a `port_text` layer gave, ascending, each once:
    /// written by the run's load from the layout's labels.
    port_names: []const StrId = &.{},
    /// `lvs ignore_ports`: neither side has ports, so none stops a series
    /// merge (catalog LVS-022, report id L07).
    ignore_ports: bool = false,
    /// `lvs globals_are_ports`: each reference `.global` net of the top is
    /// a port of it (catalog LVS-022, report id L07).
    globals_are_ports: bool = false,
    /// `lvs open_names`: which pieces of an open keep the label they share
    /// for the comparison (catalog LVS-001, report id L06).
    open_names: OpenNames = .keep_all,
    /// `lvs soft_check`: where each `lvs.soft_conflict` row sits (catalog
    /// LVS-003, report id L05).
    soft_check: SoftCheck = .lower,
    /// `lvs abort_on_soft_check`: a soft conflict refuses the comparison.
    abort_on_soft_check: bool = false,
    /// `lvs multiplier_name "<param>"`: reference parameters that count a
    /// device in parallel as `m` does; a card's count is `m` times each it
    /// states (report id L17). Lowercase, never `m`.
    multiplier_name: []const StrId = &.{},
    /// `lvs reverse_wl`: every reference transistor's `w` and `l` trade
    /// places, its netlist writer having swapped them (report id L17).
    reverse_wl: bool = false,
    /// `lvs implied_mos_area <length>`, nm, positive: a reference transistor
    /// stating `w` and not `as`, `ad`, `ps` or `pd` has each of a rectangle
    /// of diffusion this long beside its channel (report id L17).
    implied_diffusion_nm: ?f64 = null,
    /// `lvs ignore_pin "<model>" <pin>`: pins neither side compares on the
    /// model's devices (report id L17).
    ignore_pin: []const IgnoredPin = &.{},
    /// `lvs filter_unused ... reference`: the unused-device options judged
    /// on the reference (report id L27); `filter_unused` is the layout's.
    filter_unused_reference: []const UnusedFilter = &.{},
    /// `lvs reduce` rows (report ids L20, L25).
    reduce: []const LvsReduce = &.{},
    /// `lvs reduction_priority` (report id L25).
    reduction_priority: ReductionPriority = .parallel,
    /// `lvs merge` rules (report id L25).
    merge: []const LvsMerge = &.{},
    /// `lvs trace` rows (report id L28).
    trace: []const LvsTrace = &.{},
    /// `lvs subtypes` (report id L28).
    subtypes: Subtypes = .strict,
    /// `lvs filter` rows (report id L27).
    filter: []const LvsFilter = &.{},
    /// `lvs non_user_name "<pattern>" ...`: net names a tool generated,
    /// which seed no pairing and break no tie (report id L23). `*` matches
    /// any run, `?` one character, `#` a run of digits, none included.
    non_user_name: []const []const u8 = &.{},
    /// `lvs equivalence_points`: every layout label naming a reference net
    /// seeds the pairing with it (report id L23).
    equivalence_points: bool = false,
    /// `lvs hierarchical`: the comparison is made cell pair by cell pair,
    /// the layout extracted per cell (report ids L22, S02; catalog
    /// LVS-010). Default flat.
    hierarchical: bool = false,
    /// `lvs same_cells "<layout cell>" "<reference subcircuit>"`: pairs the
    /// two for the hierarchical comparison, before pairing by name.
    same_cells: []const SameCells = &.{},
    /// `lvs flatten_small <n>`: a pair whose reference subcircuit holds
    /// fewer than `n` devices, flattened, is compared inside its parents.
    /// Default 0: none is.
    flatten_small: u32 = 0,
    /// `lvs expand_unbalanced off`: a pair placed a different number of
    /// times on the two sides stays a placement in its parents, which then
    /// fail. Default on: it is compared inside them.
    expand_unbalanced: bool = true,
    /// `lvs flatten_inside "<pattern>"`: a layout cell whose name matches
    /// compares everything placed in it flattened.
    flatten_inside: []const []const u8 = &.{},
    /// `lvs preserve_cells "<pattern>"`: a layout cell whose name matches (a
    /// parameterised cell's variants, say) stays a pair under
    /// `flatten_small` and `flatten_inside`.
    preserve_cells: []const []const u8 = &.{},

    /// Whether `blackbox` pattern `row` boxes the layout (`layout` true) or
    /// the reference.
    pub fn boxesOn(c: *const LvsControls, row: usize, layout: bool) bool {
        assert(row < c.blackbox.len);
        assert(c.blackbox_side.len == 0 or c.blackbox_side.len == c.blackbox.len);
        if (c.blackbox_side.len == 0) return true;
        return c.blackbox_side[row].has(layout);
    }
};

pub const SubstrateModel = silicon.SubstrateModel;
pub const LvsTarget = compare_controls.LvsTarget;
pub const ReduceMode = compare_controls.ReduceMode;
pub const LvsReduce = compare_controls.LvsReduce;
pub const ParamFraction = compare_controls.ParamFraction;
pub const ReductionPriority = compare_controls.ReductionPriority;
pub const MergeMode = compare_controls.MergeMode;
pub const MergeOp = compare_controls.MergeOp;
pub const MergeNode = compare_controls.MergeNode;
pub const LvsMerge = compare_controls.LvsMerge;
pub const max_merge_nodes = compare_controls.max_merge_nodes;
pub const max_name_pattern = compare_controls.max_name_pattern;
pub const LvsTrace = compare_controls.LvsTrace;
pub const Subtypes = compare_controls.Subtypes;
pub const FilterAs = compare_controls.FilterAs;
pub const FilterSides = compare_controls.FilterSides;
pub const LvsFilter = compare_controls.LvsFilter;

pub const ModelParam = struct { model: StrId, param: StrId };
/// A pin `lvs ignore_pin` leaves out: its position in the model's terminal
/// order, never a MOS source or drain or a resistor's or inductor's end.
pub const IgnoredPin = struct { model: StrId, position: u8 };
/// Two interchangeable pins of a model, positions in its terminal order.
pub const Permute = struct { model: StrId, a: u8, b: u8 };
pub const SameNets = struct { layout: StrId, reference: StrId };
/// One `lvs swappable` statement: a cell and the pins, by port name, that
/// trade places on it.
pub const Swappable = struct { cell: StrId, pins: []const StrId };
/// One `lvs same_cells` statement: a layout cell and a reference
/// subcircuit, by name.
pub const SameCells = struct { layout: []const u8, reference: []const u8 };

/// One `lvs filter_unused` pattern (US 8,751,985 B1 col. 7). `k`, `p`
/// and `q` are GPurify's own definitions of Calibre's path-to-pad options,
/// which no public source defines (report id L27): `k` a device with no
/// conducting path to a pad, `p` a transistor whose gate has none, `q` the
/// stated options again until nothing more leaves.
pub const UnusedFilter = enum {
    ae,
    af,
    ag,
    c,
    u,
    k,
    p,
    q,

    /// Every option, in the order the deck spells them.
    pub const all = [_]UnusedFilter{ .ae, .af, .ag, .c, .u, .k, .p, .q };

    pub fn name(f: UnusedFilter) []const u8 {
        return @tagName(f);
    }
};

/// One `lvs lde` statement (catalog LVS-074).
pub const LvsLde = struct { model: StrId, od: StrId, max: Dbu, well: ?LdeWell };
pub const LdeWell = struct { layer: StrId, scref: Dbu };

/// One `lvs count` statement: bounds on a model's layout device count.
pub const LvsCount = struct { model: StrId, min: ?u32, max: ?u32 };

/// One `lvs range` statement.
pub const LvsRange = struct { model: StrId, param: StrId, min: ?LvsLimit, max: ?LvsLimit };

/// A bound of an `lvs range` row, of its parameter's kind.
pub const LvsLimit = union(enum) {
    length: Dbu,
    area: DbuArea,
    count: u32,

    /// Rust's derived order: by kind, then by value.
    pub fn less(a: LvsLimit, b: LvsLimit) bool {
        if (std.meta.activeTag(a) != std.meta.activeTag(b)) return @backingInt(a) < @backingInt(b);
        return switch (a) {
            .length => |v| v < b.length,
            .area => |v| v < b.area,
            .count => |v| v < b.count,
        };
    }
};

/// One `lvs tolerance` statement: `|a - b| <= absolute + relative·max(|a|, |b|)`.
pub const LvsTolerance = struct {
    model: StrId,
    param: StrId,
    relative: f64,
    /// In the parameter's SI unit.
    absolute: f64,
    /// As the deck states it, in `absoluteUnit(param)`.
    stated: f64,
};

/// Per-layer process parameters indexed by `LayerId`: empty without a `pex`
/// statement, `LayerTable.len` long otherwise; 0.0 is "not stated".
pub const ProcessStack = struct {
    thickness_nm: []f64 = &.{},
    height_nm: []f64 = &.{},
    /// Ohms per square at the deck's operating temperature (ngspice
    /// resistor law, catalog PEX-007).
    sheet_res_ohm_sq: []f64 = &.{},
    area_cap_af_um2: []f64 = &.{},
    fringe_cap_af_um: []f64 = &.{},
    dielectric_k: []f64 = &.{},
    /// The dielectric beside the layer's shapes (`side_dielectric`).
    side_k: []f64 = &.{},
};

/// The unit an absolute tolerance is written in, and its factor to SI.
pub const AbsoluteUnit = struct { unit: []const u8, to_si: f64 };

/// The unit an absolute tolerance on `param` is written in: a length in nm,
/// an area in nm², ohms, aF, nH, or a count; null for an unknown parameter.
pub fn absoluteUnit(param: []const u8) ?AbsoluteUnit {
    const table = [_]struct { []const []const u8, AbsoluteUnit }{
        .{ &.{ "w", "l", "ps", "pd", "pe", "perim" }, .{ .unit = "nm", .to_si = 1e-9 } },
        .{ &.{ "area", "as", "ad", "ae" }, .{ .unit = "nm2", .to_si = 1e-18 } },
        .{ &.{"r"}, .{ .unit = "ohm", .to_si = 1.0 } },
        .{ &.{"c"}, .{ .unit = "aF", .to_si = 1e-18 } },
        .{ &.{"ind"}, .{ .unit = "nH", .to_si = 1e-9 } },
        .{ &.{ "m", "nf", "nfin" }, .{ .unit = "", .to_si = 1.0 } },
    };
    for (table) |row| for (row[0]) |p| if (std.mem.eql(u8, p, param)) return row[1];
    return null;
}

/// The names `lvs permute` gives the pins of a device of `kind`, in its
/// terminal order (Netgen's pin names for the SPICE primitives).
pub fn pinNames(kind: DeviceKind) []const []const u8 {
    return switch (kind) {
        .mos => &.{ "gate", "source", "drain", "bulk" },
        .bjt => &.{ "base", "emitter", "collector", "substrate" },
        .resistor => &.{ "end_a", "end_b", "body" },
        .inductor => &.{ "end_a", "end_b" },
        .capacitor => &.{ "top", "bottom", "body" },
        .diode => &.{ "anode", "cathode" },
        .cell => &.{},
    };
}
