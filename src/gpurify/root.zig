//! gpurify: the spines, the report writers, Liberty and the shipped decks.
//! Only re-exports.
//!
//! Contents:
//! - `Inputs`, `Loaded`, `DeckFn`, `NamedDeck`, `LoadError`, `LoadDiagnostic`, `load`, `loadBytes`,
//!   `isDef`, `internReportIds`, `loadHierarchy` (load.zig)
//! - `reference`: `readReferences`, `readReferenceText` (reference.zig)
//! - `Extracted`, `ExtractError`, `ExtractDiagnostic`, `extract`, `extractLayout`, `deriveByNet` (extracted.zig)
//! - `Checks`, `RunOptions`, `LoopOptions`, `Outputs`, `Loops`, `Corner`, `Variation`, `Summary`, `StageStatus`, `Refusal`, `CheckError`, `RunError`,
//!   `RunDiagnostic`, `RunStage`, `Run`, `run`, `requestOf`, `groupsOf`, `runChecks`, `summarize`, `appendStage` (run.zig);
//!   `designExtent` (checks_erc.zig), `paramNames` (checks_lvs.zig)
//! - `characterise`: `choicesInto`, `writeTables`, the pattern capacitance tables (characterise.zig)
//! - `calibrate`: `--backend auto`'s per-class thresholds, `measure`, `minWork`, `crossover` (calibrate.zig)
//! - `pdks`: the four shipped decks, `pdks.decks` by name (pdks.zig)
//! - `foreign_deck`: the SVRF, PVL and PXL front end, `foreign_deck.translate` (ingest/foreign/root.zig)
//! - `integration`: the DEF integration checks (integration.zig)
//! - `waiver_keys`: `Keys`, `writeLines`, `lineOf` (waiver_keys.zig: keyed and stale waivers, E41)
//! - `whatif`: `parseEdits`, `editedRun`, `compareInto`, `writeText` (whatif.zig); `floorplan`: `refuseMissingInto` (floorplan.zig) (E42)
//! - `unplaced`: `rule_id`, `Lost`, `whereOf`, labels on no shape (unplaced.zig);
//! - `triage`: `Clusters`, `clusterInto` (triage.zig); `p2p`: `resistanceInto`, `coupling` (p2p.zig);
//!   `xor`: `Xor`, `run` (xor.zig)
//! - `fill`: `fillInto`, `fillGds` (fill/root.zig); `enhance`: `enhanceGds` (enhance.zig);
//!   `layout_file`: an edit's bytes in its output file's format, `encode`, `isOasisPath` (layout_file.zig);
//!   `incremental`: `Session`, `State`, `keys`, `state`, `cache`; `DrcState`, `check`, `recheck`, `reach` (incremental/root.zig)
//! - `system`: `SystemRun`, `run`, `checkSystem`, `allModels`; `system.checks`: bumps, bonds,
//!   alignment, `assemble`, pins, ESD rails (system/root.zig)
//! - `subckt_build`: `buildInto`, the netlist in the reference's terms (subckt_build.zig)
//! - `esd_netlist`: `write`, the ESD sub-networks as SPICE subcircuits (esd_netlist.zig)
//! - `simulate`: `Simulator`, `Simulation`, `simulateInto`, the ERC simulator driver (simulate.zig)
//! - `rail_grid`: `gridInto`, `writeRail`, the supply grid for rail analysis (rail_grid.zig)
//! - `hier_drc`: hierarchical DRC, `Mode`, `Path`, `run`, the route table `kinds` (hier_drc/root.zig)
//! - `tile`: tiled DRC, `Options`, `run`, the tiling table `reach` (tile/root.zig)
//! - `hier_lvs`: hierarchical LVS, the layout extracted cell by cell (hier_lvs/root.zig)
//! - `hier_erc`: hierarchical ERC, its route table `kinds` (hier_erc/root.zig)
//! - `hier_pex`: hierarchical PEX, its route table `routes` (hier_pex/root.zig)
//! - `top_cell`: the checked cell's subtree, `Top`, `select` (top_cell.zig)
//! - `lvs_result`: the structured LVS report and the cross-reference pairing (lvs_result/root.zig)
//! - `xref`: the `.l2n` and `.lvsdb` writers, their reader and the `--xref` query (xref/root.zig)
//! - `asked`: whether a rule record is one the run was asked to check (selection.zig)
//! - `early`: the early-stage rule subset, `classes`, `Class`, `Options`, `Selection`, `select`, `classOf`, `workOf` (early/root.zig)
//! - `checkpoint`: checkpoint and resume, `Session`, `Mode`, `Key`, `Code`, `Refusal`, `key.keyOf`,
//!   units of DRC rules and of the ERC, LVS and PEX stages (checkpoint/root.zig)
//! - `schedule`: the rule scheduler, `Order`, `Plan`, `Jobs`, `Inputs`, `workers`, `sequential`, `run` (schedule.zig);
//!   `rule_groups`: a flat DRC's rules in groups inside the load, `Plan`, `How`, `Early`, `run` (rule_groups.zig);
//!   `regions`: one rule's region split, `Assignment`, `assign`, `subStore`, `toFlat` (regions.zig)
//! - `Die`, `loadDie`, `readDie`, `loadDeck`, `DeckSource`, `readDeck`, `compileDeck`, `Prepared`, `prepare`, `loadPrepared` (load.zig)
//! - `serve`: a resident deck and layout, edited and checked again, `Resident`, `Checked`, `Shape` (serve/root.zig)
//! - `power_table`: `Row`, `parsePower`, `placePower`, `--power`'s heat (power_table.zig)
//! - `export`: the report writers (export/*.zig)
//!   - `header`: `Header`, `Error`, `Diagnostic`; `LayerTable` (ingest), the writers' layer names
//!   - `json`: `writeReport`, `writeReportWith`, `writeString`
//!   - `thermal`: `writeText`, `writeJson`, `writeGrid`, the thermal map's wire table and grid file
//!   - `debug`: `writeText`, `writeJson`, the `report path` lines' paths, layers and heat maps
//!   - `stale`: `writeText`, `writeJson`, the waivers that covered nothing
//!   - `notes`: `writeText`, `writeJson`, what a stage says of its whole result
//!   - `dynamic`: `writeText`, `writeJson`, `writeWaves`, the dynamic IR drop report's tables and wave file
//!   - `deck`: `writeDeck`, `format` (deck/root.zig; its answers block in deck/answers.zig)
//!   - `text`: `writeRuns`, `writeViolations`, `writeMerges`, `writeVerdict`, `writeSummary`, `Summary`, `StageStatus`, `Domain`
//!   - `alike`: `Alike`, `max_listed`, the rows a text report leaves out for saying the same
//!   - `difference`: `writeText`, `writeJson`, one LVS difference as words and as JSON keys
//!   - `lvs_report`: `Header`, `writeText`, `writeJson`, the structured LVS report (L31)
//!   - `spef`: `writeSpef`, `writeSpefCorners`, `writeSpefTriplet`, `writeSpefReduced`, `writeSpefSensitivity`; `envelope`: `alignInto`, `envelopeInto`, `derivativesInto`
//!   - `hier_spef`: `writeHierSpef`, `writeMasterSpef`, `writeTopSpef`, `planInto`, the hierarchical SPEF; `hier_netlist`: `writeHierNetlist`, the hierarchical DSPF and SPICE
//!   - `rnet`: `Reduced`, `Writing`, `reducedInto`, `writeBlock` (SPEF's `*R_NET`)
//!   - `gpdb`: `magic`, `version`, `Entry`, `write` (the multi-corner parasitic database)
//!   - `rail`: `writeSpice` (the supply grid as a SPICE deck)
//!   - `variation`: `writeTable`, the sensitivity table
//!   - `dspf`: `writeDspf`, `writeDspfSubckt`
//!   - `netlist`: `writeSpice`; `subckt`: `Subckt`, `Value`, `writeCard`
//!   - `touchstone`: `write`, `Model`, `Error`: S-parameters, Touchstone v1
//!   - `network`: the checks and node naming the three share
//!   - `rdb`: `writeLyrdb`, `writeAscii`, `heatMapInto`, `writeHeatMapJson`, `dump`, `rootCells` (rdb/root.zig)
//! - `liberty`: Liberty generation (liberty/*.zig): `generate`, `Request`, `Generated`, `spec`
//!   (also `numbers`, `write`, `circuit`, `spice`, `session`, `measure` (with `measure.static`, `measure.constraint`),
//!   `assemble`, `field`, `prepare`, `static_caps`, `corner`, `generate_`, `File`, `Accuracy`)
//! - `Device`, `float` (geom); `foreign`: `Read`, `Error`, `Diagnostic`, `readSpefInto`, `readDspfInto`,
//!   `ParasiticNetwork`, `NodeId`, `Comparison`, `Errors`, `compareInto`, `errors` (extract), for `gpurify compare`
//! - `henry` (extract's): the `--loop` result's ladders and checks, for the command line's writers

const geom_ = @import("geom");
const extract_ = @import("extract");
const load_ = @import("load.zig");
const extracted = @import("extracted.zig");
pub const reference = @import("reference.zig");
pub const pdks = @import("pdks.zig");
/// The foreign-deck front end: SVRF, PVL and PXL to GPurify deck text (`gpurify deck --from`).
pub const foreign_deck = @import("ingest").foreign;
pub const calibrate = @import("calibrate.zig");
/// The pattern capacitance tables a deck includes (`gpurify characterise`, P02).
pub const characterise = @import("characterise.zig");
pub const integration = @import("integration.zig");
pub const triage = @import("triage.zig");
pub const unplaced = @import("unplaced.zig");
pub const p2p = @import("p2p.zig");
pub const waiver_keys = @import("waiver_keys.zig");
pub const whatif = @import("whatif.zig");
pub const floorplan = @import("floorplan.zig");
pub const xor = @import("xor.zig");
pub const fill = @import("fill/root.zig");
pub const enhance = @import("enhance.zig");
pub const layout_file = @import("layout_file.zig");
pub const incremental = @import("incremental/root.zig");
pub const system = @import("system/root.zig");
pub const subckt_build = @import("subckt_build.zig");
pub const esd_netlist = @import("esd_netlist.zig");
pub const simulate = @import("simulate.zig");
pub const rail_grid = @import("rail_grid.zig");
pub const hier_drc = @import("hier_drc/root.zig");
pub const tile = @import("tile/root.zig");
pub const hier_lvs = @import("hier_lvs/root.zig");
pub const hier_erc = @import("hier_erc/root.zig");
pub const hier_pex = @import("hier_pex/root.zig");
pub const top_cell = @import("top_cell.zig");
pub const lvs_result = @import("lvs_result/root.zig");
pub const xref = @import("xref/root.zig");
pub const schedule = @import("schedule.zig");
pub const rule_groups = @import("rule_groups.zig");
pub const checkpoint = @import("checkpoint/root.zig");
pub const serve = @import("serve/root.zig");
pub const early = @import("early/root.zig");
pub const asked = @import("selection.zig").asked;
pub const regions = @import("regions.zig");
pub const power_table = @import("power_table.zig");
const run_ = @import("run.zig");
pub const designExtent = @import("checks_erc.zig").designExtent;
pub const paramNames = @import("checks_lvs.zig").paramNames;

pub const Inputs = load_.Inputs;
pub const Loaded = load_.Loaded;
pub const DeckFn = load_.DeckFn;
pub const NamedDeck = load_.NamedDeck;
pub const LoadError = load_.Error;
pub const LoadDiagnostic = load_.Diagnostic;
pub const load = load_.load;
pub const loadBytes = load_.loadBytes;
pub const isDef = load_.isDef;
pub const Die = load_.Die;
pub const loadDie = load_.loadDie;
pub const readDie = load_.readDie;
pub const loadDeck = load_.loadDeck;
pub const DeckSource = load_.DeckSource;
pub const readDeck = load_.readDeck;
pub const compileDeck = load_.compileDeck;
pub const Prepared = load_.Prepared;
pub const prepare = load_.prepare;
pub const loadPrepared = load_.loadPrepared;
pub const internReportIds = load_.internReportIds;
pub const loadHierarchy = load_.loadHierarchy;

pub const Extracted = extracted.Extracted;
pub const ExtractError = extracted.Error;
pub const ExtractDiagnostic = extracted.Diagnostic;
pub const extract = extracted.extract;
pub const extractLayout = extracted.extractLayout;
pub const deriveByNet = extracted.deriveByNet;

pub const Checks = run_.Checks;
pub const RunOptions = run_.RunOptions;
pub const LoopOptions = run_.LoopOptions;
pub const Outputs = run_.Outputs;
pub const Loops = run_.Loops;
pub const Corner = run_.Corner;
pub const Variation = run_.Variation;
pub const Summary = run_.Summary;
pub const StageStatus = run_.StageStatus;
pub const Refusal = run_.Refusal;
pub const CheckError = run_.Error;
pub const RunError = run_.RunError;
pub const RunDiagnostic = run_.Diagnostic;
pub const RunStage = run_.Stage;
pub const Run = run_.Run;
pub const run = run_.run;
pub const requestOf = run_.requestOf;
pub const groupsOf = run_.groupsOf;
pub const runChecks = run_.runChecks;
pub const summarize = run_.summarize;
pub const appendStage = run_.appendStage;

/// The report writers: text, JSON, SPEF, DSPF, SPICE, Touchstone, results databases.
pub const @"export" = struct {
    pub const header = @import("export/header.zig");
    pub const json = @import("export/json.zig");
    pub const text = @import("export/text.zig");
    pub const difference = @import("export/difference.zig");
    pub const alike = @import("export/alike.zig");
    pub const lvs_report = @import("export/lvs_report.zig");
    pub const network = @import("export/network.zig");
    pub const envelope = @import("export/envelope.zig");
    pub const spef = @import("export/spef.zig");
    pub const hier_spef = @import("export/hier_spef.zig");
    pub const hier_netlist = @import("export/hier_netlist.zig");
    pub const rnet = @import("export/rnet.zig");
    pub const dspf = @import("export/dspf.zig");
    pub const gpdb = @import("export/gpdb.zig");
    pub const rail = @import("export/rail.zig");
    pub const netlist = @import("export/netlist.zig");
    pub const subckt = @import("export/subckt.zig");
    pub const touchstone = @import("export/touchstone.zig");
    pub const variation = @import("export/variation.zig");
    pub const thermal = @import("export/thermal.zig");
    pub const dynamic = @import("export/dynamic.zig");
    pub const debug = @import("export/debug.zig");
    pub const stale = @import("export/stale.zig");
    pub const notes = @import("export/notes.zig");
    pub const deck = @import("export/deck/root.zig");
    /// Results databases (`.lyrdb`, ASCII), the heat map, the layer dump.
    pub const rdb = @import("export/rdb/root.zig");
    pub const Header = header.Header;
    pub const Error = header.Error;
    pub const Diagnostic = header.Diagnostic;
    /// The layer names `text.writeViolations` and `json.writeReport` print.
    pub const LayerTable = @import("ingest").deck.LayerTable;
};

/// Liberty generation: a `.lib` per corner and a Verilog blackbox.
pub const liberty = struct {
    pub const spec = @import("liberty/spec.zig");
    pub const numbers = @import("liberty/numbers.zig");
    pub const write = @import("liberty/write.zig");
    pub const circuit = @import("liberty/circuit/root.zig");
    pub const spice = @import("liberty/spice.zig");
    pub const session = @import("liberty/session.zig");
    pub const measure = @import("liberty/measure/root.zig");
    pub const assemble = @import("liberty/assemble.zig");
    pub const field = @import("liberty/field.zig");
    pub const prepare = @import("liberty/prepare.zig");
    pub const static_caps = @import("liberty/static_caps.zig");
    pub const corner = @import("liberty/corner.zig");
    pub const generate_ = @import("liberty/generate.zig");
    pub const generate = generate_.generate;
    pub const Request = generate_.Request;
    pub const Generated = generate_.Generated;
    pub const File = generate_.File;
    pub const Error = generate_.Error;
    pub const Accuracy = spec.Accuracy;
    pub const Diagnostic = spec.Diagnostic;
};

/// The backend a run's kernels go to (geom's).
pub const Device = geom_.Device;
/// Rust-exact float text (geom's), for report lines the CLI prints.
pub const float = geom_.float;

/// Extract's inductance solve (`Loops` holds its port matrix and ladders),
/// for the command line's `--ladder` and `--touchstone` writers.
pub const henry = extract_.henry;

/// Another tool's parasitic netlists, read and compared net by net
/// (extract's), as `gpurify compare` does.
pub const foreign = struct {
    pub const Read = extract_.foreign.Read;
    pub const Error = extract_.foreign.Error;
    pub const Diagnostic = extract_.foreign.Diagnostic;
    pub const readSpefInto = extract_.spef.readInto;
    pub const readDspfInto = extract_.dspf.readInto;
    pub const ParasiticNetwork = extract_.network.ParasiticNetwork;
    pub const NodeId = extract_.network.NodeId;
    pub const Comparison = extract_.compare.Comparison;
    pub const Errors = extract_.compare.Errors;
    pub const compareInto = extract_.compare.compareInto;
    pub const errors = extract_.compare.errors;
};

// ---- private ----

/// `std.testing.refAllDecls`, recursing into the namespaces this module
/// declares, so a pub function no test calls yet is still compiled.
fn refAll(comptime T: type) void {
    const std = @import("std");
    inline for (comptime std.meta.declarations(T)) |name| {
        const decl = @field(T, name);
        if (@TypeOf(decl) == type) switch (@typeInfo(decl)) {
            .@"struct", .@"union", .@"enum" => refAll(decl),
            else => {},
        } else _ = &@field(T, name);
    }
}

// ---- tests ----

test {
    refAll(@This());
    inline for (.{ @import("checks_drc.zig"), @import("checks_erc.zig"), @import("checks_lvs.zig"), @import("checks_pex.zig"), @import("pex_corners.zig"), @import("pex_patterns.zig"), @import("checks_after.zig"), @import("currents.zig"), @import("shorts.zig"), @import("short_labels.zig"), @import("erc_lost.zig"), @import("must_join.zig"), @import("drc_lef.zig"), @import("early/classes.zig") }) |file| refAll(file);
}
