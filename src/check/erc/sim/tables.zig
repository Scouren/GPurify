//! The simulated kinds' rule tables, one SoA row per deck row (catalog
//! ERC-H5, report E08): what `sim_dc_path`, `sim_floating_gate` and
//! `sim_operating` rows state. In: rows pushed by the deck builder or a
//! test. Out: the columns the bench planner (bench.zig) and the judge
//! (root.zig) read.
//!
//! Contents:
//! - `pub const SimDcPathTable`, `SimFloatingGateTable`, `SimOperatingTable`

const std = @import("std");
const geom = @import("geom");
const StrId = geom.StrId;
const report = @import("../../report.zig");
const Microamps = report.Microamps;
const Millivolts = report.Millivolts;
const Ohms = report.Ohms;
const RuleHead = @import("../head.zig").RuleHead;

/// `sim_dc_path` rows: the most current a supply that is on may source in
/// a DC operating point, and every node's leakage to ground.
pub const SimDcPathTable = struct {
    head: RuleHead = .{},
    max_current: std.ArrayList(Microamps) = .empty,
    shunt: std.ArrayList(Ohms) = .empty,
};

/// `sim_floating_gate` rows: the voltage a floating gate starts at, how
/// long it is left (ns), the most it may drift, and the leakage to ground.
pub const SimFloatingGateTable = struct {
    head: RuleHead = .{},
    start: std.ArrayList(Millivolts) = .empty,
    time_ns: std.ArrayList(f64) = .empty,
    max_drift: std.ArrayList(Millivolts) = .empty,
    shunt: std.ArrayList(Ohms) = .empty,
};

/// `sim_operating` rows: the transistor models held (CSR), the largest
/// gate-source and drain-source voltages (either may be absent, not both),
/// and the leakage to ground.
pub const SimOperatingTable = struct {
    head: RuleHead = .{},
    model_start: std.ArrayList(u32) = .empty,
    model: std.ArrayList(StrId) = .empty,
    max_vgs: std.ArrayList(?Millivolts) = .empty,
    max_vds: std.ArrayList(?Millivolts) = .empty,
    shunt: std.ArrayList(Ohms) = .empty,
};
