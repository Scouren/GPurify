//! The run spine: inputs → load → extract → checks → `Outputs` and a
//! `Summary`, reporting honestly which checks ran. Ported from
//! src/engine/run.rs (`Checks`, `RunOptions`, `Outputs`, `run`, `run_with`,
//! `run_checks`, `summarize`, `append_stage`, `EngineError`).
//!
//! The checks run once each, DRC, ERC, LVS, PEX. A check that cannot run is
//! a `StageStatus`, never an empty result. A layout whose net carries two
//! labels, a short between named nets, gets the `lvs.net_seed_conflict`
//! row whatever was selected, so it fails every run. Each domain computes
//! in its own scratch arena over `gpa`, freed before the next domain; what
//! it reports is copied into `Outputs`, in the caller's `run_arena`. DRC's
//! rules allocate on `gpa` itself, freeing each rule's working memory
//! before the next: in the arena it would add up over the deck.
//!
//! Contents:
//! - `pub const Checks = struct { drc, erc, lvs, pex }`, `Checks.all`
//! - `pub const RunOptions = struct`, `pub const LoopOptions = struct`, `pub const Outputs = struct`, `pub const Loops = struct`, `pub const Corner = struct`, `pub const Variation = struct`
//! - `pub const Summary`, `pub const StageStatus`, `pub const Domain`, `pub const Refusal` (export/text.zig's)
//! - `pub const Error`, `pub const RunError`, `pub const Diagnostic`, `pub const Stage`, `pub const Run = struct`
//! - `pub fn run(gpa: Allocator, run_arena: Allocator, io: std.Io, dir: std.Io.Dir, inputs: Inputs, options: RunOptions, decks: []const NamedDeck, diag: *Diagnostic) RunError!Run`
//! - `pub fn requestOf(options: RunOptions) hier_drc.need.Request`, `pub fn groupsOf(options: RunOptions) ?rule_groups.How`
//! - `pub fn runChecks(gpa: Allocator, run_arena: Allocator, loaded: *const Loaded, extracted: *const Extracted, options: RunOptions, out: *Outputs) Error!Summary`
//! - `pub fn summarize(run_arena: Allocator, out: *Outputs, stages: [4]StageStatus) Allocator.Error!Summary`
//! - `pub fn appendStage(run_arena: Allocator, out: *Outputs, violations: *const Violations, runs: []const RuleRun) Allocator.Error!void`
//! - `pub fn tagRuns(run_arena: Allocator, out: *Outputs, stage: Domain) Allocator.Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const check = @import("check");
const ingest = @import("ingest");
const report = check.report;
const Violations = report.Violations;
const RuleRun = report.RuleRun;
const lvs = check.lvs;
const extract = @import("extract");
const ParasiticNetwork = extract.network.ParasiticNetwork;
const load_ = @import("load.zig");
const tile = @import("tile/root.zig");
const Inputs = load_.Inputs;
const Loaded = load_.Loaded;
const NamedDeck = load_.NamedDeck;
const extracted_ = @import("extracted.zig");
const Extracted = extracted_.Extracted;
const text = @import("export/text.zig");
const checks_drc = @import("checks_drc.zig");
const schedule = @import("schedule.zig");
const hier_drc = @import("hier_drc/root.zig");
const checks_erc = @import("checks_erc.zig");
const simulate = @import("simulate.zig");
const checks_lvs = @import("checks_lvs.zig");
const lvs_result = @import("lvs_result/root.zig");
const hier_lvs = @import("hier_lvs/root.zig");
const hier_erc = @import("hier_erc/root.zig");
const hier_pex = @import("hier_pex/root.zig");
const checks_pex = @import("checks_pex.zig");
const PexShapes = @import("pex_corners.zig").Shapes;
const checks_after = @import("checks_after.zig");
const shorts_ = @import("shorts.zig");
const selection = @import("selection.zig");
const reads = @import("reads.zig");
const early = @import("early/root.zig");
const checkpoint = @import("checkpoint/root.zig");
const incremental = @import("incremental/root.zig");
const erc_debug = @import("erc_debug.zig");
const floorplan = @import("floorplan.zig");
const unplaced = @import("unplaced.zig");
const unwritten = @import("unwritten.zig");
const rule_groups = @import("rule_groups.zig");

/// Which checks to run; the default selects none, which passes having
/// checked nothing.
pub const Checks = struct {
    /// Every DRC row of the deck, then its custom rules.
    drc: bool = false,
    /// Every ERC row of the deck.
    erc: bool = false,
    /// The layout-only LVS checks and, given a reference, the comparison.
    lvs: bool = false,
    /// Parasitic extraction.
    pex: bool = false,

    /// All four, as `gpurify all` runs them.
    pub const all: Checks = .{ .drc = true, .erc = true, .lvs = true, .pex = true };
};

/// How to run.
pub const RunOptions = struct {
    checks: Checks = .{},
    /// A floorplan-stage run (report E42, floorplan.zig): each grid or ESD
    /// rule over a layer with no shape is refused, naming the layers,
    /// rather than read as clean.
    floorplan: bool = false,
    /// LVS settings; only `max_rounds` is read: the tolerance is the deck's
    /// `lvs tolerance default`, the parameter names always `w`, `l`, ....
    lvs: lvs.CompareOptions = .{},
    /// Label texts of nets to field-solve for capacitance and inductance
    /// over the closed forms. A name on no net, or on several (an open),
    /// refuses PEX; a name given twice is solved once.
    quasistatic_nets: []const []const u8 = &.{},
    /// Solve those nets' capacitance by floating random walk, to this
    /// relative standard error on every term, instead of by boundary
    /// elements; null for boundary elements.
    random_walk: ?f64 = null,
    /// Loop inductance of named signal nets through named return nets
    /// over frequency; no signal solves none.
    loops: LoopOptions = .{},
    /// The backend DRC's pair distances and PEX's field solve run on.
    device: geom.Device = .cpu,
    /// How the DRC runs the deck: flat, or its local rules per cell
    /// (`hier_drc`); both give the same report. Null leaves it to the
    /// deck's `hierarchy` control (`hier_drc.modeOf`: this wins when set).
    drc_mode: ?hier_drc.Mode = null,
    /// How the ERC runs the deck: flat, or its `.cell` kinds once per cell
    /// master and every other kind on the flat extraction (`hier_erc`);
    /// both give the same report. Null leaves it to the deck's `hierarchy`
    /// control as for DRC (`hier_drc.modeOf`); `.tiled` runs flat.
    erc_mode: ?hier_drc.Mode = null,
    /// PEX once per cell master on the nets a placement holds alone, the
    /// rest in context (`hier_pex`); the flat network is the same.
    pex_hierarchical: bool = false,
    /// Under `drc_mode = .tiled`, the tile edge in um (`tile.edgeOf`);
    /// null chooses one per rule. The report does not depend on it.
    tile_um: ?f64 = null,
    /// Each DRC finding's marker geometry (`Violations.markerOf`), for a
    /// results database; off, none is computed and the table stays empty.
    markers: bool = false,
    /// What short and open isolation looks at (shorts.zig).
    shorts: shorts_.Selection = .{},
    /// The caller reads the flat layout after the run (`designExtent`,
    /// `loaded.store`): a hierarchical run then builds it
    /// (`hier_drc.need.Why.layout_output`), and every derived layer is
    /// computed, not only those the checks read (reads.zig).
    reads_layout: bool = false,
    /// How the DRC's workers take a stage's rules (schedule.zig): the
    /// default is the production schedule; the rest is for tests. The
    /// report is the same whatever it says.
    schedule: schedule.Plan = .{},
    /// How a flat DRC of a large layout is cut into groups of rules, each
    /// with its own derived layers (rule_groups.zig): the default is the
    /// production cut; the rest is for tests. The report is the same.
    groups: rule_groups.Plan = .{},
    /// Deck rule ids not to run, ascending (selection.zig): each is
    /// recorded `skipped: not_selected`, which does not fail the run.
    deselected: []const geom.StrId = &.{},
    /// The deck recipe (D56) to run: its rules, less `deselected`; every
    /// other deck rule is recorded `skipped: not_selected`. Null: every
    /// rule. A name the deck does not state refuses the selected checks
    /// (E3404).
    recipe: ?[]const u8 = null,
    /// The early-stage subset (early/root.zig, catalog FLOW-013): of the
    /// selected rules, only those classed local run, within the budget;
    /// every other one is recorded `skipped: not_early` or `over_budget`,
    /// which does not fail the run. Null: every selected rule.
    early: ?early.Options = null,
    /// Fill `Outputs.lvs_report` (lvs_result/root.zig).
    lvs_report: bool = false,
    /// The LVS comparison's mode: `early` compares blocks by name and pins
    /// and the connections between them alone (catalog LVS-082).
    lvs_mode: lvs_result.Mode = .full,
    /// The circuit simulator the simulated ERC rows run (simulate.zig,
    /// catalog ERC-H5); null refuses the ERC stage when the deck has one.
    simulator: ?simulate.Simulator = null,
    /// The first walked RLC `dynamic_ir_drop` row also follows each dynamic
    /// net's worst node through the walk (`Outputs.dynamic.wave`), for
    /// `--dynamic-waves`: a second walk of that row.
    dynamic_waves: bool = false,
    /// The `substrate_noise` rows also write their transfer impedances,
    /// noise and face map (`Outputs.noise_map`), for `--noise-map`.
    noise_map: bool = false,
    /// Where the run writes which check it is in, for a caller told
    /// `OutOfMemory` (`Diagnostic.at`).
    stage: ?*?Stage = null,
    /// The checkpoint every DRC rule and every ERC, LVS and PEX stage is a
    /// unit of (checkpoint/root.zig): restored when the session holds it,
    /// stored the moment it finishes. Null: none. The report is the same.
    checkpoint: ?*checkpoint.Session = null,
    /// The incremental session (incremental/root.zig, catalog FLOW-008):
    /// the DRC stage answers the rules its region cache takes from the
    /// previous run's state and fills the next one; the report is the
    /// same. The cache runs on the flat route only: a per-cell or tiled
    /// DRC run leaves every rule to its route. Null: no state.
    incremental: ?*incremental.Session = null,
};

/// The `--loop` solve (checks_pex.zig): the signal and return nets' label
/// texts, the frequencies, how far a return may be from each signal end,
/// and whether to fit each signal's ladder. A name on no net or on
/// several, no return in reach, a model that is not reciprocal and
/// passive, or a ladder past its bound refuses PEX by name; nothing falls
/// back to the 1 MHz partial value.
pub const LoopOptions = struct {
    signals: []const []const u8 = &.{},
    returns: []const []const u8 = &.{},
    /// Ascending and positive; at least one when there is a signal.
    frequencies_hz: []const f64 = &.{},
    /// Metres.
    search_m: f64 = 100e-6,
    ladder: bool = false,
};

/// The `--loop` solve's result: `Z(f)` between the signals' ports, in
/// ascending net order; each port's net as the user named it; each port's
/// ladder when `LoopOptions.ladder` asked for it, else none.
pub const Loops = struct {
    ports: extract.henry.PortMatrix,
    names: []const []const u8,
    ladders: []const extract.henry.ladder.Ladder,
};

/// One process corner's network, under the corner's name: one physical
/// state, every value from the corner's stack, temperature and geometry.
pub const Corner = struct {
    name: geom.StrId,
    network: ParasiticNetwork,
    /// The temperature the corner is read at, in kelvin; null when the
    /// deck states none.
    temperature_k: ?f64 = null,
    /// What the corner's values do not follow, one line each (a layer
    /// whose permittivity its temperature does not move).
    notes: []const []const u8 = &.{},
    /// The `--loop` solve on the corner's stack and shapes; null when no
    /// loop was asked for.
    loops: ?Loops = null,
};

/// One `sensitivity` line's networks: its parameter moved by `+step`
/// (`plus`) and by `-step` (`minus`), every other value nominal.
pub const Variation = struct { sensitivity: ingest.deck.Sensitivity, plus: ParasiticNetwork, minus: ParasiticNetwork };

/// Everything a run produced, in the run arena.
pub const Outputs = struct {
    /// DRC, ERC and LVS findings, canonical order.
    violations: Violations = .{},
    /// One row per rule, run or not, by rule id.
    runs: std.ArrayList(RuleRun) = .empty,
    /// Why a refused rule was refused, for the rules that can say (a
    /// simulated ERC rule without its simulator; simulate.zig).
    refusals: std.ArrayList(Refusal) = .empty,
    /// The nets a `floating_gate` rule took as ports by their label alone,
    /// a row for each rule that did.
    spared: std.ArrayList(report.Spared) = .empty,
    /// The unplaced labels whose name no net carries (unplaced.zig).
    lost: []const unplaced.Lost = &.{},
    /// Each run's stage, parallel to `runs` once `summarize` has run.
    run_domain: std.ArrayList(Domain) = .empty,
    /// The comparison: non-null whenever LVS ran with a reference,
    /// an inconclusive one included.
    lvs: ?lvs.Traced = null,
    /// The reference instances a mismatch left wholly unpaired (rows of
    /// `Loaded.reference.placements`), each also an `lvs.unpaired_instance` row.
    lvs_unpaired: std.ArrayList(lvs.UnpairedInstance) = .empty,
    /// The structured LVS report (lvs_result/root.zig); non-null when
    /// `RunOptions.lvs_report` asked for it and the comparison concluded.
    lvs_report: ?lvs_result.Report = null,
    /// What the comparison did not compare for want of a device on either
    /// side (lvs_result/notes.zig). In every report.
    lvs_notes: []const []const u8 = &.{},
    /// The mode the comparison ran in.
    lvs_mode: lvs_result.Mode = .full,
    /// The comparison cell pair by cell pair, under `lvs hierarchical`;
    /// null when the run compared flat.
    lvs_cells: ?*const hier_lvs.Compared = null,
    /// Why a deck stating `lvs hierarchical` was compared flat all the
    /// same; null otherwise.
    lvs_flat_because: ?[]const u8 = null,
    /// Why a hierarchical ERC run (`RunOptions.erc_mode`) checked
    /// every rule flat all the same; null otherwise.
    erc_flat_because: ?[]const u8 = null,
    /// What a hierarchical ERC run did (hier_erc/root.zig); zeros when it
    /// ran flat.
    erc_trace: hier_erc.Trace = .{},
    /// Why a hierarchical PEX run (`RunOptions.pex_hierarchical`) ran
    /// flat all the same; null otherwise.
    pex_flat_because: ?[]const u8 = null,
    /// A hierarchical PEX run's netlist (hier_pex/root.zig); null when
    /// PEX ran flat.
    pex_hier: ?hier_pex.HierPex = null,
    /// What a hierarchical PEX run did; zeros when it ran flat.
    pex_trace: hier_pex.Trace = .{},
    /// Analytical with any field-solved nets laid over it, reduced to the
    /// deck's extraction type; non-null only when PEX ran.
    parasitics: ?ParasiticNetwork = null,
    /// What the deck's waivers cover, moved out of `violations`, canonical.
    waived: Violations = .{},
    /// The same extraction at each process corner, in deck order.
    corners: std.ArrayList(Corner) = .empty,
    /// Each `sensitivity` line's two networks, in deck order.
    variations: std.ArrayList(Variation) = .empty,
    /// The nets PEX field-solved, ascending: each is one node and its far
    /// end, not a node per region.
    field_solved: []const u32 = &.{},
    /// Which engine gave each net's capacitance and why, one line each
    /// (pex_patterns.zig): the parasitic files' header notes.
    engine_notes: []const []const u8 = &.{},
    /// The `--loop` solve, on the nominal stack; null when none was asked.
    loops: ?Loops = null,
    /// The shapes PEX extracted when the deck's `pex_exclude` erased some
    /// (pex_exclude.zig); null: the loaded store, as drawn.
    pex_shapes: ?*const PexShapes = null,
    /// Header notes on the nominal network: each layer whose process
    /// table was read outside its grid (pex_effects.zig).
    pex_notes: []const []const u8 = &.{},
    /// What every network of the run leaves out: a layer whose sheet
    /// resistance the deck does not state (pex_unstated.zig), a
    /// `pex_device` model whose devices have no width (pex_inner.zig), a
    /// capacitor marker that is no device (pex_capacitors.zig). In every
    /// parasitic file and both reports.
    left_out: []const []const u8 = &.{},
    /// The die's thermal map a converged `thermal_map` row solved, for the
    /// report's wire table and `--thermal-map`; `solved` false otherwise.
    thermal: check.erc.thermal.out.ThermalOut = .{},
    /// The first walked RLC `dynamic_ir_drop` row's report, for the
    /// report's load and feed tables and `--dynamic-waves`; `solved` false
    /// otherwise.
    dynamic: check.erc.power.drops.DynamicOut = .{},
    /// The `substrate_noise` rows' CSV (gpurify/substrate/noise.zig), for
    /// `--noise-map`; empty unless asked and a row solved.
    noise_map: []const u8 = "",
    /// Under `drc_mode = .tiled`, the asked tile edge and the edge the
    /// tiles had, in database units, when the asked one was raised
    /// (`tile.edgeUsed`); null otherwise. Not in the report, which any
    /// edge leaves the same.
    tile_raised: ?[2]geom.Dbu = null,
    /// The deck's `report path` lines answered (erc_debug.zig): each named
    /// resistance finding's path, layers and heat map; empty without them.
    debug: check.erc.debug.Debug = .{},
    /// The deck line of each waiver of a rule that ran and covered no
    /// finding, in deck order, layer waivers first (checks_after.zig).
    stale_waivers: std.ArrayList([]const u8) = .empty,
};

/// What happened at a glance; `passed` is the criterion.
pub const Summary = text.Summary;
pub const StageStatus = text.StageStatus;
pub const Domain = text.Domain;
/// Why a rule was refused, where the run can say (export/text.zig).
pub const Refusal = text.Refusal;

/// What can stop the checks: memory, a worker thread, or DRC geometry a
/// derived operation cannot represent.
pub const Error = check.drc.scratch.Error || Allocator.Error;

/// Why a run produced no report: an input could not be loaded or
/// extracted, or the checks failed (`Error`).
pub const RunError = load_.Error || extracted_.Error || Error;

pub const Diagnostic = struct {
    load: load_.Diagnostic = .{},
    extract: extracted_.Diagnostic = .none,
    /// The stage the run was in (`OutOfMemory`); null when the caller did
    /// not say.
    at: ?Stage = null,
};

/// The stages of a run, in the order they run. `layers`: the deck's
/// derived layers, computed inside the load; `nets`: extraction; `report`:
/// all that follows the last check.
pub const Stage = enum { load, layers, nets, drc, erc, lvs, pex, report };

/// Everything one run produced, in the run arena.
pub const Run = struct { loaded: Loaded, extracted: Extracted, outputs: Outputs, summary: Summary };

/// A run and its domain, sorted as one.
const Tagged = struct { run: RuleRun, domain: Domain };

/// Load, extract and check in one call. `inputs.deck` naming one of
/// `decks` builds it instead of reading a file.
pub fn run(gpa: Allocator, run_arena: Allocator, io: std.Io, dir: std.Io.Dir, inputs: Inputs, options: RunOptions, decks: []const NamedDeck, diag: *Diagnostic) RunError!Run {
    var out: Run = undefined;
    // Load may leave out the flat store when this run never reads it.
    var asked = inputs;
    // By cell, the run checks LVS alone (`Inputs.lvs_by_cell`).
    assert(!inputs.lvs_by_cell or std.meta.eql(options.checks, Checks{ .lvs = true }));
    var staged = options;
    staged.stage = &diag.at;
    diag.at = .load;
    asked.request = requestOf(options);
    asked.groups = groupsOf(options);
    asked.every_cell_a_box = asked.every_cell_a_box or options.lvs_mode == .early;
    out.loaded = try load_.load(gpa, run_arena, io, dir, asked, decks, &diag.load);
    // Without a flat store there is nothing to extract, and nothing reads
    // it; a netlist alone has no polygons, and its ERC reads the netlist.
    assert(!out.loaded.netlist_only or std.meta.eql(options.checks, Checks{ .erc = true }));
    if (out.loaded.hierarchy != null or out.loaded.netlist_only) {
        out.extracted = .{};
    } else {
        diag.at = .nets;
        out.extracted = try extracted_.extract(gpa, run_arena, &out.loaded, &diag.extract);
        try extracted_.deriveByNet(run_arena, &out.loaded, &out.extracted);
    }
    out.outputs = .{};
    out.summary = try runChecks(gpa, run_arena, &out.loaded, &out.extracted, staged, &out.outputs);
    return out;
}

/// What a run with `options` asks of load (`Inputs.request`): load may
/// then leave out the flat store when nothing in the run reads it, and a
/// caller that loads and checks in steps (the CLI) asks the same.
pub fn requestOf(options: RunOptions) hier_drc.need.Request {
    const c = options.checks;
    const r: hier_drc.need.Request = .{
        .others = c.lvs or c.pex,
        .mode = if (c.drc) options.drc_mode else options.erc_mode,
        .layout_out = options.reads_layout,
        .drc = c.drc,
        .erc = c.erc,
        .erc_mode = options.erc_mode,
        .select = selectOf(options),
    };
    assert(r.others == (c.lvs or c.pex));
    assert(r.erc == c.erc and r.drc == c.drc);
    return r;
}

/// How the DRC of a run with `options` may run in groups inside the load
/// (`Inputs.groups`); null when its rules wait for the checks: none is
/// selected, or a checkpoint stores each as it ends.
pub fn groupsOf(options: RunOptions) ?rule_groups.How {
    if (!options.checks.drc or options.checkpoint != null) return null;
    return .{ .mode = options.drc_mode, .device = options.device, .schedule = options.schedule, .request = .{ .markers = options.markers }, .plan = options.groups };
}

/// Runs the selected checks into `out` (empty on entry). `loaded` comes
/// from `load` and `extracted` from `extract` over it.
pub fn runChecks(gpa: Allocator, run_arena: Allocator, loaded: *const Loaded, extracted: *const Extracted, options: RunOptions, out: *Outputs) Error!Summary {
    // A state kept for another run names shapes by their ids in the store,
    // which are not those of a run in groups.
    assert(loaded.early == null or (options.checkpoint == null and options.incremental == null));
    // A `hierarchy` control this build cannot honour, or a layout loaded for
    // a run that reads less, refuses every selected check, with the reason,
    // rather than be ignored (fail closed).
    const cannot = try ingest.deck.hierarchy.refusal(run_arena, &loaded.deck.deck.hierarchy, &loaded.strings) orelse
        try reads.refusal(run_arena, &loaded.deck, &loaded.strings, try leftOf(run_arena, loaded, selectOf(options)));
    if (cannot) |why| {
        const c = options.checks;
        const refused: StageStatus = .{ .refused = why };
        return summarize(run_arena, out, .{ if (c.drc) refused else .not_selected, if (c.erc) refused else .not_selected, if (c.lvs) refused else .not_selected, if (c.pex) refused else .not_selected });
    }
    // A recipe is a named selection: the deck rules it does not hold join
    // the deselected ones. One the deck lacks refuses rather than run
    // every rule or none (fail closed).
    const deselected = if (options.recipe) |name| try selection.outsideRecipe(run_arena, loaded, loaded.deck.deck.recipes.find(&loaded.strings, name) orelse {
        const why = try std.fmt.allocPrint(run_arena, "E3404: the deck states no recipe `{s}`", .{name});
        const c = options.checks;
        const refused: StageStatus = .{ .refused = why };
        return summarize(run_arena, out, .{ if (c.drc) refused else .not_selected, if (c.erc) refused else .not_selected, if (c.lvs) refused else .not_selected, if (c.pex) refused else .not_selected });
    }, options.deselected) else options.deselected;
    // The early subset leaves out more, each with its own reason; a deck
    // whose class recipes contradict refuses (fail closed).
    const sel: early.Selection = if (options.early) |e| try early.select(run_arena, loaded, deselected, e) else .{};
    if (sel.refusal) |why| {
        const c = options.checks;
        const refused: StageStatus = .{ .refused = why };
        return summarize(run_arena, out, .{ if (c.drc) refused else .not_selected, if (c.erc) refused else .not_selected, if (c.lvs) refused else .not_selected, if (c.pex) refused else .not_selected });
    }
    const unrun = [_]struct { []const geom.StrId, report.SkipReason }{ .{ deselected, .not_selected }, .{ sel.not_early, .not_early }, .{ sel.unreached, .over_budget } };
    const off = if (options.early != null) try sel.joined(run_arena, deselected) else deselected;
    const staged = loaded.deck.deck.stages.name.len != 0;
    // The store's device copy for every DRC kernel call; uploaded by the
    // first call that goes to the GPU, so an all-CPU run uploads nothing.
    // Load derived every layer already, so the copy covers what DRC reads.
    var resident: geom.ResidentStore = .empty;
    defer resident.deinit();
    // Deselected rules: DRC never runs them, ERC's are withdrawn after it;
    // a staged deck runs every rule, so its hold-back sees what a whole run
    // sees, and withdraws them after it.
    const prefilter = off.len != 0 and !staged;
    const kept = if (prefilter) try selection.without(run_arena, loaded, off) else loaded;
    const drc_mode = hier_drc.modeOf(options.drc_mode, &loaded.deck.deck.hierarchy);
    if (options.stage) |s| s.* = .drc;
    const drc: StageStatus = if (options.checks.drc) try domain(gpa, checks_drc.runDrc, .{ gpa, run_arena, options.device, options.schedule, checks_drc.How{ .mode = drc_mode, .tile = .{ .size = tile.edgeOf(options.tile_um, loaded.grid) }, .checkpoint = options.checkpoint, .incremental = options.incremental }, check.drc.Request{ .markers = options.markers }, &resident, kept, extracted, out }) else .not_selected;
    if (options.checks.drc and prefilter) for (unrun) |u| try selection.recordUnrunAs(run_arena, loaded, u[0], u[1], out);
    try tagRuns(run_arena, out, .drc);
    const ck = options.checkpoint;
    if (options.stage) |s| s.* = .erc;
    const erc: StageStatus = if (options.checks.erc) try unit(gpa, run_arena, ck, .erc, out, checks_erc.runErc, .{ gpa, run_arena, loaded, extracted, options.lvs, options.simulator, deselected, checks_erc.How{ .dynamic_waves = options.dynamic_waves, .hierarchical = hier_drc.modeOf(options.erc_mode, &loaded.deck.deck.hierarchy) == .hierarchical, .noise_map = options.noise_map }, out }) else .not_selected;
    if (!staged) for (unrun) |u| try selection.withholdAs(run_arena, u[0], u[1], out);
    try tagRuns(run_arena, out, .erc);
    if (options.floorplan and options.checks.erc) try floorplan.refuseMissingInto(run_arena, loaded, out);
    if (staged) try checks_after.holdBackLaterStages(run_arena, loaded, out);
    if (staged) for (unrun) |u| try selection.withholdAs(run_arena, u[0], u[1], out);
    if (options.stage) |s| s.* = .lvs;
    const lvs_status: StageStatus = if (options.checks.lvs) try unit(gpa, run_arena, ck, .lvs, out, checks_lvs.runLvs, .{ gpa, run_arena, loaded, extracted, options.lvs, options.shorts, options.markers, lvs_result.How{ .mode = options.lvs_mode, .report = options.lvs_report }, out }) else .not_selected;
    try tagRuns(run_arena, out, .lvs);
    const pex_args = .{ run_arena, options.device, loaded, extracted, options.quasistatic_nets, options.random_walk, options.loops, out };
    if (options.stage) |s| s.* = .pex;
    const pex: StageStatus = if (!options.checks.pex) .not_selected else if (options.pex_hierarchical) try unit(gpa, run_arena, ck, .pex, out, hier_pex.runPex, pex_args) else try unit(gpa, run_arena, ck, .pex, out, checks_pex.runPex, pex_args);
    try tagRuns(run_arena, out, .pex);
    if (options.stage) |s| s.* = .report;
    // A short between labelled nets fails every run, with its row: LVS's
    // layout checks record it when they run, and this does when they do not.
    // A run's temporary labels may make a short of their own.
    const layout_checked = options.checks.lvs and loaded.reference != null;
    const shorted = extracted.ports.shortedNet() != null or loaded.short_labels.len > 0;
    if (!layout_checked and shorted) try domain(gpa, checks_after.netSeedShorts, .{ gpa, run_arena, loaded, extracted, options.shorts, options.markers, out });
    // A label on no shape names no net: a warning whatever was selected
    // (`compareAlone` records it from the cells it read alone).
    if (loaded.hierarchy == null) try unplaced.recordInto(run_arena, loaded, &loaded.provenance, &extracted.ports, out);
    if (out.lvs_report) |*r| r.lost = out.lost;
    try tagRuns(run_arena, out, .lvs);
    // What the deck knows it leaves unwritten on a layer this layout draws:
    // rules in the DRC stage, devices in the first stage that reads them.
    const c = options.checks;
    const all_off: ?report.SkipReason = if (options.recipe != null) .not_selected else if (options.early != null) .not_early else null;
    if (c.drc) try unwritten.refuseInto(run_arena, loaded, .{ .what = .rules, .deselected = deselected, .all_off = all_off }, out);
    try tagRuns(run_arena, out, .drc);
    const reader: ?Domain = if (c.erc) .erc else if (c.lvs) .lvs else if (c.pex) .pex else null;
    if (reader) |d| {
        try unwritten.refuseInto(run_arena, loaded, .{ .what = .devices, .deselected = deselected, .all_off = all_off }, out);
        try tagRuns(run_arena, out, d);
    }
    try checks_after.applyWaivers(run_arena, loaded, extracted, out);
    if (options.checks.erc) try erc_debug.explainInto(run_arena, loaded, extracted, out);
    try nameShapes(run_arena, loaded, out);
    return summarize(run_arena, out, .{ drc, erc, lvs_status, pex });
}

/// Puts `out` in canonical order and counts it, stages in DRC, ERC, LVS,
/// PEX order. Asserts that `tagRuns` gave every run its domain.
pub fn summarize(run_arena: Allocator, out: *Outputs, stages: [4]StageStatus) Allocator.Error!Summary {
    try out.violations.sortCanonical(run_arena);
    try out.waived.sortCanonical(run_arena);
    const runs = out.runs.items;
    assert(out.run_domain.items.len == runs.len);
    // The domains ride along with their runs through the sort.
    const tagged = try run_arena.alloc(Tagged, runs.len);
    for (tagged, runs, out.run_domain.items) |*t, r, d| t.* = .{ .run = r, .domain = d };
    std.mem.sort(Tagged, tagged, {}, byRule);
    for (tagged, runs, out.run_domain.items) |t, *r, *d| {
        r.* = t.run;
        d.* = t.domain;
    }
    const violations = out.violations.len();
    var errors: u32 = 0;
    for (out.violations.severity.items) |s| errors += @intFromBool(s == .@"error");
    var clean: u32 = 0;
    var skipped: u32 = 0;
    var unselected: u32 = 0;
    for (out.runs.items) |r| {
        const ran = r.outcome == .ran;
        const asked = selection.asked(r.outcome);
        clean += @intFromBool(ran and r.violations == 0);
        skipped += @intFromBool(!ran and asked);
        unselected += @intFromBool(!asked);
    }
    return .{ .drc = stages[0], .erc = stages[1], .lvs = stages[2], .pex = stages[3], .violations = violations, .errors = errors, .warnings = violations - errors, .rules_clean = clean, .rules_skipped = skipped, .rules_not_selected = unselected };
}

/// Appends one rule set's fresh findings and runs to `out`.
pub fn appendStage(run_arena: Allocator, out: *Outputs, violations: *const Violations, runs: []const RuleRun) Allocator.Error!void {
    try out.violations.extend(run_arena, violations);
    try out.runs.appendSlice(run_arena, runs);
}

/// Gives `stage` to every run of `out` appended since the last call: a
/// stage's spine calls it after each stage, before `summarize` sorts.
/// Asserts that no run was removed since the last call.
pub fn tagRuns(run_arena: Allocator, out: *Outputs, stage: Domain) Allocator.Error!void {
    const tagged = out.run_domain.items.len;
    assert(tagged <= out.runs.items.len);
    try out.run_domain.appendNTimes(run_arena, stage, out.runs.items.len - tagged);
    assert(out.run_domain.items.len == out.runs.items.len);
}

// ---- private ----

/// The part of `options` that decides which layers the run reads; null when
/// it may read any: a run that writes the layout out, keeps every layer's
/// result for the next run, or weighs each rule by its layers' rows.
fn selectOf(options: RunOptions) ?reads.Select {
    if (options.reads_layout or options.incremental != null or options.early != null) return null;
    return .{ .drc = options.checks.drc, .erc = options.checks.erc, .deselected = options.deselected, .recipe = options.recipe };
}

/// `sel` less the rules that ran inside the load.
fn leftOf(run_arena: Allocator, loaded: *const Loaded, sel: ?reads.Select) Allocator.Error!?reads.Select {
    const e = if (loaded.early) |*e| e else return sel;
    return try e.rest(run_arena, sel orelse return null);
}

/// Runs one domain with a scratch arena over `gpa`, freed on return.
fn domain(gpa: Allocator, comptime f: anytype, args: anytype) @typeInfo(@TypeOf(f)).@"fn".return_type.? {
    var scratch: std.heap.ArenaAllocator = .init(gpa);
    defer scratch.deinit();
    return @call(.auto, f, .{scratch.allocator()} ++ args);
}

/// `domain(gpa, f, args)` as checkpoint unit `stage` (checkpoint/stage.zig):
/// restored into `out` when the session holds it, else run and stored.
fn unit(gpa: Allocator, run_arena: Allocator, session: ?*checkpoint.Session, comptime stage: checkpoint.stage.Stage, out: *Outputs, comptime f: anytype, args: anytype) Error!StageStatus {
    const s = session orelse return domain(gpa, f, args);
    if (try checkpoint.stage.restore(s, run_arena, stage, out)) |status| return status;
    const before = checkpoint.stage.lengths(out);
    const status = domain(gpa, f, args) catch |e| {
        try s.failUnit(stage.name());
        return e;
    };
    try checkpoint.stage.store(s, gpa, stage, out, before, status);
    return status;
}

/// Tells the report's tables which rows each layer's shapes take, from the
/// flat store or, without one, the hierarchy's counts of the drawn layers
/// (a rule that ran per cell named the derived layers it found on).
fn nameShapes(run_arena: Allocator, loaded: *const Loaded, out: *Outputs) Allocator.Error!void {
    const layers = &loaded.deck.deck.layers;
    const start = if (loaded.hierarchy) |*h| h.layer_start.items else loaded.store.layer_start.items;
    // None without a layout. A layer the deck has no name for (a store made
    // by hand) stays unnamed, and the writer stops at a shape on it.
    const named = @min(start.len -| 1, layers.len());
    for ([_]*Violations{ &out.violations, &out.waived }) |v| if (v.len() != 0) {
        for (start[0..named], 0..) |first, l| {
            const end = start[l + 1];
            if (first != end) try v.layers.name(run_arena, layers.name(@fromBackingInt(@as(u16, @intCast(l)))), @fromBackingInt(first));
        }
        if (loaded.early) |*e| try e.nameInto(run_arena, layers, v);
    };
}

/// Rust sorts by the rule's `StrId` (a stable sort, so equal ids keep order).
fn byRule(_: void, a: Tagged, b: Tagged) bool {
    return @backingInt(a.run.rule) < @backingInt(b.run.rule);
}
