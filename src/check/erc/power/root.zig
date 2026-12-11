//! The power family (only re-exports): the resistive network ERC extracts
//! from layout, its solves, and what its rules read of them; and the power
//! intent resolved onto the devices, which the cell-role rules read. In:
//! nothing. Out: the family's surface, each file one transform.
//!
//! Contents:
//! - `grid`: `PowerGrid`, `NetNetworks`, `PowerSolution`, `Solved`, `Power`, `PowerError`, `PowerDiag`, `Process`, `EdgeKind`,
//!   `TerminalCurrents`, `Loads`, `Pick`, `ua_per_mv_ohm`, `not_a_node`
//! - `links`: conductors, sheet resistances, connections, `feedShape`, `edgesInto`
//! - `extract`: `extractInto`, `Stress`, `StressGrid`, `extractStressInto`, `discardedBudget`
//! - `feeds`: `Placement`, `placeInto`, `pointOf`, `currentsInto`: declared feeds on the layout and their currents
//! - `nets`: `extractNetsInto`, `extractPointsInto`
//! - `solve`: `SolveScratch`, `solveInto` and its steps; `transient`: `Stimulus`, `transientInto`
//! - `probe`: `Probe`, `ProbeScratch`, `effectiveResistanceInto`; `attribution`: `dominantLoad`
//! - `intent`: `PowerIntent`, `Role`, `no_domain`, `resolvePowerIntentInto`: domains, roles and strategies on the devices

pub const grid = @import("grid.zig");
pub const links = @import("links.zig");
pub const extract = @import("extract.zig");
pub const feeds = @import("feeds.zig");
pub const nets = @import("nets.zig");
pub const solve = @import("solve.zig");
pub const transient = @import("transient.zig");
pub const probe = @import("probe.zig");
pub const attribution = @import("attribution.zig");
pub const intent = @import("intent.zig");

// ---- tests ----

test {
    _ = grid;
    _ = @import("chain.zig");
    _ = @import("taps.zig");
    _ = links;
    _ = extract;
    _ = feeds;
    _ = nets;
    _ = solve;
    _ = transient;
    _ = probe;
    _ = attribution;
    _ = intent;
}
