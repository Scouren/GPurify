//! lvs: layout versus schematic, graph matching between an extracted and a
//! reference netlist (crates/check/src/lvs). Only re-exports. Every path
//! that could not complete is `Verdict.inconclusive`; no path leads from
//! "gave up" to "matched".
//!
//! The engine's LVS spine calls these transforms in this order (Rust
//! engine/run.rs `run_lvs`):
//!
//! 1. `fromLayoutInto` (project.zig): the extraction as a `Graph`;
//! 2. `addLdeParams` (lde.zig, measuring with topology/lde/): BSIM4 `sa`, `sb`, `sd`, `sca`..`scc` per `lvs lde` row;
//! 3. `checkLayout` (checks.zig), `checkParamRanges`, `checkDeviceCounts`
//!    (records.zig): the reference-free rows, after `internRuleIds`;
//! 4. `addBlackBoxes` (blackbox/root.zig): each `lvs blackbox` placement one
//!    `cell` device on its pins, labelled or found by connectivity, the
//!    devices drawn under it left out (blackbox/member.zig);
//! 5. `joinMustConnect` (retain.zig): must-connect nets one net;
//! 6. `fromReferenceInto` (project.zig): the reference's top subcircuit;
//! 7. `compareTraced` (compare.zig), itself a spine: on the reference
//!    `applyConventions` (conventions.zig), `dropUnextractedBulk`,
//!    `filterUnusedBy`, `dropIgnoredDevices`, `filterDevices` (filter.zig),
//!    `sortStressPair`, `sortPlateSides`, `protectLabelled`; on the layout `filterUnused`,
//!    `dropIgnoredDevices`, `filterDevices`, `renameTraced` (trace.zig),
//!    `keepDeclaredParams`, then `stateFolds` on the reference; both sides `dropIgnoredParams`,
//!    `dropIgnoredPins`, `assignRoles`, `joinSplitGates` under `lvs
//!    split_gates`, `reduceWith` (with gates.zig and stacks.zig under `lvs
//!    recognize_gates`), `stateCount`, `portSeedsInto`, `userNamesInto`
//!    `equivalenceSeedsInto` and `idleSeedsInto` (names.zig), `refineInto`,
//!    `interpretInto`, models aside, `matesInto` (locate/root.zig) and the
//!    findings from its pairs, or a match when they leave none and `holds`
//!    (certificate.zig), `reportRoles`;
//! 8. on a mismatch, `unpairedInstancesInto` and `recordUnpairedInstances`,
//!    then `recordDiscrepancies` (records.zig).
//!
//! Contents:
//! - graph.zig: `Graph`, `Param`, `no_net`, `transposeInto`, `roleCode`, `kindCode`, union-find
//! - project.zig: `Design`, `fromLayoutInto`, `fromReferenceInto`, `spiceParamName`
//! - verdict.zig: `Verdict`, `Inconclusive`, `Side`, `Discrepancy`
//! - split.zig: `joinSplitGates`
//! - reduce/root.zig: `reduceWith`, `ParamNames`, `MergeKind`, `Merges`; its passes law.zig, plan.zig, emit.zig
//! - refine/root.zig: `refineInto`, `Partition`; its partition.zig, sizes.zig, parts.zig and trial.zig; `interpret` (`interpretInto`)
//! - locate/root.zig: `matesInto`, the pairs of a mismatch; its anchors.zig
//! - certificate.zig: `holds`, whether a pairing covers both graphs one to one
//! - compare.zig: `compareTraced`, `CompareOptions`, `Traced`
//! - checks.zig `checkNetSeedConflicts`, `checkSupplies`, `checkMustJoin`, `checkSoftConflicts`; records.zig `rule_ids`, `UnpairedInstance`, `Located`; prepare.zig `Bodiless`
//! - retain.zig `keepPorts`: the ports `lvs port_text` names; `dropPorts`,
//!   `addGlobalPorts`: `lvs ignore_ports`, `lvs globals_are_ports`;
//!   `keepOneName`: `lvs open_names keep_one`
//! - shorts/root.zig: short and open isolation (`isolateShorts`, `isolateOpens`)
//! - conventions.zig: `readsConventions`, `applyConventions`, `dropIgnoredPins`
//! - controls.zig, retain.zig, prepare.zig, lde.zig, blackbox/root.zig, blackbox/member.zig, blackbox/pins.zig, checks.zig, records.zig, gates.zig
//! - swappable.zig `swapCellPins`, `rootsInto`: `lvs swappable` pins of a cell
//! - filter.zig `filterDevices`; trace.zig `renameTraced`; stacks.zig `orderStacks`; names.zig `userNamesInto`, `equivalenceSeedsInto`, `idleSeedsInto`
pub const graph = @import("graph.zig");
pub const project = @import("project.zig");
pub const verdict = @import("verdict.zig");
pub const split = @import("split.zig");
pub const reduce = @import("reduce/root.zig");
pub const gates = @import("gates.zig");
pub const stacks = @import("stacks.zig");
pub const filter = @import("filter.zig");
pub const trace = @import("trace.zig");
pub const names = @import("names.zig");
pub const controls = @import("controls.zig");
pub const retain = @import("retain.zig");
pub const prepare = @import("prepare.zig");
pub const conventions = @import("conventions.zig");
pub const refine = @import("refine/root.zig");
pub const interpret = @import("interpret.zig");
pub const locate = @import("locate/root.zig");
pub const certificate = @import("certificate.zig");
pub const compare = @import("compare.zig");
pub const lde = @import("lde.zig");
pub const blackbox = @import("blackbox/root.zig");
pub const swappable = @import("swappable.zig");
pub const checks = @import("checks.zig");
pub const records = @import("records.zig");
pub const shorts = @import("shorts/root.zig");

pub const Graph = graph.Graph;
pub const Param = graph.Param;
pub const Design = project.Design;
pub const Verdict = verdict.Verdict;
pub const Inconclusive = verdict.Inconclusive;
pub const Side = verdict.Side;
pub const Discrepancy = verdict.Discrepancy;
pub const ParamNames = reduce.ParamNames;
pub const MergeKind = reduce.MergeKind;
pub const Merges = reduce.Merges;
pub const CompareOptions = compare.CompareOptions;
pub const Traced = compare.Traced;
pub const Bodiless = prepare.Bodiless;
pub const fromLayoutInto = project.fromLayoutInto;
pub const fromReferenceInto = project.fromReferenceInto;
pub const addLdeParams = lde.addLdeParams;
pub const checkLayout = checks.checkLayout;
pub const checkNetSeedConflicts = checks.checkNetSeedConflicts;
pub const checkSupplies = checks.checkSupplies;
pub const checkMustJoin = checks.checkMustJoin;
pub const checkSoftConflicts = checks.checkSoftConflicts;
pub const isolateShorts = shorts.isolateShorts;
pub const isolateOpens = shorts.isolateOpens;
pub const checkParamRanges = records.checkParamRanges;
pub const checkDeviceCounts = records.checkDeviceCounts;
pub const internRuleIds = records.internRuleIds;
pub const rule_ids = records.rule_ids;
pub const addBlackBoxes = blackbox.addBlackBoxes;
pub const joinMustConnect = retain.joinMustConnect;
pub const keepPorts = retain.keepPorts;
pub const dropPorts = retain.dropPorts;
pub const addGlobalPorts = retain.addGlobalPorts;
pub const keepOneName = retain.keepOneName;
pub const compareTraced = compare.compareTraced;
pub const reduceWith = reduce.reduceWith;
pub const recordDiscrepancies = records.recordDiscrepancies;
pub const unpairedInstancesInto = records.unpairedInstancesInto;
pub const recordUnpairedInstances = records.recordUnpairedInstances;
pub const UnpairedInstance = records.UnpairedInstance;
pub const Located = records.Located;
