//! erc: electrical rule checking (the spine: check.zig). Only re-exports.
//!
//! Data decision. Rust's ERC already keeps one table per kind; here each
//! is a struct of `ArrayList` columns (`RuleHead` first, CSR `*_start`
//! columns for list parameters) in its family's file, `RuleSet` holds one
//! per kind plus `order` (`{ kind, row }`) in deck order, and the spine runs
//! the tables in Rust's family order, one `RuleRun` per row. The run's
//! shared tables (net facts, intent, voltages, the supply grid and its
//! solve, the per-net networks) are computed once by `check`.
//!
//! Contents:
//! - `kinds`: `Kind`, `names`, `isKind`, `byName`, `count`
//! - `head`: `Design`, `RuleHead`, `Record`
//! - `facts`: `RoleMask`, `NetFacts`, `IntentMap`, `StateMap`, `NetTypes`, `classifyNetsInto`, `resolveIntentInto`, `resolveStatesInto`, `resolveNetTypesInto`
//! - `voltage`: `NetVoltage`, `DerivedSupplies`, `isChannel`, `propagateInto`, `propagateDerivedInto`, `resolveDerivedInto`, `passHigh`
//! - `power` (power/): the supply grid, its extraction and its solves, and the power intent over the devices;
//!   `power_grid`, `power_extract`, `power_nets`, `power_solve`, `power_transient`, `power_probe`, `power_intent`:
//!   aliases of its parts, as the suites name them
//! - the kind tables, each its family's `tables`: `topology.tables`, `supply.tables`, `antenna.tables`, `electrical.tables`, `esd.tables`, `latchup.tables`, `domain.tables`, `pattern.tables`
//! - `rule_set`: `RuleSet`, `Tables`, `TableOf`, `Slot`, `deinitTable`; `scratch`: `Scratch`
//! - the helpers families share: `clamp_reach` (`clampRails`, `clampReachInto`, `reverseBiased`), `rings`
//!   (`narrowRingsInto`, `encloses`, `regionDist2`, `padNetsInto`), `em_allowed` (`allowedCurrent`)
//! - `compile`: `fromDeck`; `build_row`, `build_stage`, `build_esd`, `build_layout`, `build_domain`, `build_pattern`, `build_window`, `build_sim`, `build_matching`: the kind builders; `validate` (validate/)
//! - the families: `topology` (topology/), `matching` (matching/), `domain` (domain/, with `domain.devices`), `supply` (supply/), `antenna` (antenna/),
//!   `electrical` (electrical/), `thermal` (thermal/: the die's thermal map, the electro-thermal co-solve, EM in FIT), `reliability`, `stress` (static hot-carrier and safe-operating-area stress), `esd` (esd/), `latchup` (latchup/), `pattern` (pattern/: the circuit-pattern
//!   kinds, their library, device graph and matcher), `sim` (sim/: the kinds a circuit simulator answers, their benches); each folder holds its family's parts;
//!   `lde` (`lde_limit`: LVS's layout-dependent distances held to deck limits);
//!   `substrate_noise` (`substrate_noise`: PEX's substrate noise at victim nets held to deck limits);
//!   `deck_rules` (deck_rules/: the deck's `measure` rules over nets and devices, report E01)
//!   `netlist` (netlist.zig: ERC on a netlist alone, its topological rules, report E02);
//!   `debug` (debug/: why a resistance finding is what it is, report E40)
//! - `run_` (run.zig): `RunInputs`, `run`; `check_` (check.zig): `Inputs`, `Unresolved`, `check`
//! - aliases: `Kind`, `RuleSet`, `Design`, `Inputs`, `Unresolved`, `check`, `fromDeck`, `TerminalCurrents`

pub const kinds = @import("kinds.zig");
pub const head = @import("head.zig");
pub const facts = @import("facts.zig");
pub const voltage = @import("voltage.zig");
pub const power = @import("power/root.zig");
pub const rule_set = @import("rule_set.zig");
pub const scratch = @import("scratch.zig");
pub const clamp_reach = @import("clamp_reach.zig");
pub const rings = @import("rings.zig");
pub const em_allowed = @import("em_allowed.zig");
pub const build_row = @import("build_row.zig");
pub const build_stage = @import("build_stage.zig");
pub const build_esd = @import("build_esd.zig");
pub const build_layout = @import("build_layout.zig");
pub const build_domain = @import("build_domain.zig");
pub const build_pattern = @import("build_pattern.zig");
pub const build_window = @import("build_window.zig");
pub const build_sim = @import("build_sim.zig");
pub const build_matching = @import("build_matching.zig");
pub const validate = @import("validate/root.zig");
pub const compile = @import("compile.zig");
pub const topology = @import("topology/root.zig");
pub const matching = @import("matching/root.zig");
pub const domain = @import("domain/root.zig");
pub const supply = @import("supply/root.zig");
pub const antenna = @import("antenna/root.zig");
pub const electrical = @import("electrical/root.zig");
pub const thermal = @import("thermal/root.zig");
pub const reliability = @import("reliability.zig");
pub const stress = @import("stress.zig");
pub const esd = @import("esd/root.zig");
pub const latchup = @import("latchup/root.zig");
pub const pattern = @import("pattern/root.zig");
pub const sim = @import("sim/root.zig");
pub const lde = @import("lde.zig");
pub const substrate_noise = @import("substrate_noise.zig");
pub const deck_rules = @import("deck_rules/root.zig");
pub const netlist = @import("netlist.zig");
pub const debug = @import("debug/root.zig");
pub const run_ = @import("run.zig");
pub const check_ = @import("check.zig");

pub const power_grid = power.grid;
pub const power_extract = power.extract;
pub const power_nets = power.nets;
pub const power_solve = power.solve;
pub const power_transient = power.transient;
pub const power_probe = power.probe;
pub const power_intent = power.intent;
pub const Kind = kinds.Kind;
pub const TerminalCurrents = power_grid.TerminalCurrents;
pub const RuleSet = rule_set.RuleSet;
pub const Design = head.Design;
pub const Inputs = check_.Inputs;
pub const check = check_.check;
pub const Unresolved = check_.Unresolved;
pub const fromDeck = compile.fromDeck;

// ---- tests ----

test {
    _ = kinds;
    _ = head;
    _ = facts;
    _ = voltage;
    _ = power;
    _ = rule_set;
    _ = build_domain;
    _ = compile;
    _ = run_;
    _ = check_;
    _ = topology;
    _ = latchup;
    _ = electrical;
    _ = thermal;
    _ = antenna;
    _ = reliability;
    _ = stress;
    _ = build_window;
    _ = build_sim;
    _ = sim;
    _ = build_matching;
    _ = matching;
    _ = domain;
    _ = esd;
    _ = pattern;
    _ = lde;
    _ = deck_rules;
    _ = netlist;
    _ = debug;
}
