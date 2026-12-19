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
//! - `rlc`: `Circuit`, `Walk`, `stepFor`, `startInto`, `advance`: the RLC walk; `package`: `Package`, `Posed`, `poseInto`, a grid
//!   with its feeds, package and wires as that walk's circuit; `switching`: `Activity`, `decapInto`, `pulsesInto`, the
//!   loads' pulses; `dynamic`: `Response`, `respondInto`, the walk's peaks, times and probe waves; `drops`:
//!   `DynamicOut`, `fillInto`, `probesInto`, what the report reads of a walked row
//! - `probe`: `Probe`, `ProbeScratch`, `effectiveResistanceInto`; `attribution`: `dominantLoad`
//! - `elim`: `ElimGraph`, the Kron elimination both probe and ldl run; `ldl`: `Factor`, `factorInto`, `solveInPlace`: one
//!   factorisation of a grounded network, solved for many right-hand sides
//! - `intent`: `PowerIntent`, `Role`, `no_domain`, `resolvePowerIntentInto`: domains, roles and strategies on the devices

pub const grid = @import("grid.zig");
pub const links = @import("links.zig");
pub const extract = @import("extract.zig");
pub const feeds = @import("feeds.zig");
pub const nets = @import("nets.zig");
pub const solve = @import("solve.zig");
pub const transient = @import("transient.zig");
pub const rlc = @import("rlc.zig");
pub const package = @import("package.zig");
pub const switching = @import("switching.zig");
pub const dynamic = @import("dynamic.zig");
pub const drops = @import("drops.zig");
pub const probe = @import("probe.zig");
pub const elim = @import("elim.zig");
pub const ldl = @import("ldl.zig");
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
    _ = rlc;
    _ = package;
    _ = switching;
    _ = dynamic;
    _ = drops;
    _ = probe;
    _ = elim;
    _ = ldl;
    _ = attribution;
    _ = intent;
}
