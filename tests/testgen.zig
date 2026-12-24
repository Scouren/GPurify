//! testgen: seeded generators and oracles for the suites; never shipped.
//! Ported from crates/testgen/src/{rng,prop,shapes,graph}.rs (wave 1) and
//! {assertions,violation,netlist,scale,gds}.rs (wave 2). oracle.rs (external
//! tool lookup and runs) waits for the first differential test that needs
//! it. Only re-exports.
//!
//! Contents:
//! - `Rng` (testgen/rng.zig)
//! - `prop`: `check`, `seeds`, `parseSeeds`, `shrinkRects`, `Why`, `LayerRect` (testgen/prop.zig)
//! - `graph`: `graphWithPartition`, `GraphCase` (testgen/graph.zig)
//! - `gds`: `writeStore`, `writeStoreLabelled`, `writeLibrary`, `Structure`, `Placement`, `Array`, `Label`, `Error` (testgen/gds.zig)
//! - `shapes`: `LayoutBuilder`, `Ids`, `rect`, `hole`, `lShape`, `plusShape`, `uShape`, `randomRectilinearLayer`, `polygonArea` (testgen/shapes.zig)
//! - `assertions` and its functions re-exported: `assertClose`, `assertCloseRelative`, `assertRuleRan`, `assertClean`,
//!   `assertOnlyViolation`, `assertHasViolation`, `assertViolationsEq`, `assertBytesIdentical` (testgen/assertions.zig)
//! - `netlist`: `layoutFromNetlist`, `NetlistSpec`, `DeviceSpec`, `TerminalSpec`, `Floorplan`, `NetlistCase` (testgen/netlist.zig)
//! - `scale`: `scaleCorpus`, `ScaleSpec`, `ScaleCorpus` (testgen/scale.zig)
//! - `violation`: `layoutWithViolation`, `Amount`, `ShapeKind`, `ViolationShape`, `ViolationCase` (testgen/violation.zig)
//! - `oracle`: `run`, `Error`, `Diagnostic`: the comparison tools (testgen/oracle.zig)
//! - `synth`: `generate`, `transformed`, `writeGds`, `Spec`, `Synth`, `Transform`, `scripts`, `answer`:
//!   synthetic layouts with a known DRC report, for `bench-e2e` (testgen/synth/root.zig)
//! - `hier`: `generate`, `Spec`: random cell hierarchies for the hierarchical DRC (testgen/hier.zig)
//! - `tiles`: `cellsOf`, `counted`, `Tile`, `deck_text`, `klayout_script`: interacting arrays counted by construction (testgen/tiles.zig)
//! - `unused_layers`: `padded`, `counts`, `countsFor`: a deck with layers nothing reads (testgen/unused_layers.zig)
//! - `Counting`: an allocator that counts live, peak and requested bytes (testgen/counting.zig)

pub const Rng = @import("testgen/rng.zig").Rng;
pub const prop = @import("testgen/prop.zig");
pub const graph = @import("testgen/graph.zig");
pub const shapes = @import("testgen/shapes.zig");
pub const gds = @import("testgen/gds.zig");
pub const assertions = @import("testgen/assertions.zig");
pub const netlist = @import("testgen/netlist.zig");
pub const scale = @import("testgen/scale.zig");
pub const violation = @import("testgen/violation.zig");
pub const oracle = @import("testgen/oracle.zig");
pub const synth = @import("testgen/synth/root.zig");
pub const hier = @import("testgen/hier.zig");
pub const tiles = @import("testgen/tiles.zig");
pub const unused_layers = @import("testgen/unused_layers.zig");
pub const Counting = @import("testgen/counting.zig").Counting;
pub const assertClose = assertions.assertClose;
pub const assertCloseRelative = assertions.assertCloseRelative;
pub const assertRuleRan = assertions.assertRuleRan;
pub const assertClean = assertions.assertClean;
pub const assertOnlyViolation = assertions.assertOnlyViolation;
pub const assertHasViolation = assertions.assertHasViolation;
pub const assertViolationsEq = assertions.assertViolationsEq;
pub const assertBytesIdentical = assertions.assertBytesIdentical;

test {
    _ = @import("testgen/rng.zig");
    _ = prop;
    _ = graph;
    _ = shapes;
    _ = assertions;
    _ = netlist;
    _ = scale;
    _ = violation;
    _ = oracle;
    _ = synth;
    _ = hier;
}
