//! The matching kinds (catalog ERC-H2): checks over a designer-marked group
//! of matched transistors, each polygon on the row's group layer one group
//! (group.zig). `matching` holds the units identical, parallel and on a
//! common centroid (identical.zig); `matching_current` their current
//! direction (current.zig); `matching_dummies` the dummies at the group's
//! open ends (dummies.zig); `matching_surroundings` the geometry round each
//! unit (surroundings.zig); `matching_well` their well-proximity distance
//! (well.zig); `matching_symmetry`, `matching_alignment` and
//! `matching_cluster` where they sit (placement.zig); `matching_mismatch`
//! the deck coefficients' predicted mismatch (mismatch.zig). In: the
//! design, the rows, and per kind the intent, ports, grid or deck
//! coefficients. Out: violations and one run per row.
//!
//! Contents:
//! - `pub const tables` (tables.zig): the family's kind tables, which the rule set and builders fill
//! - `pub const checkMatching` (identical.zig), `checkCurrent` (current.zig), `checkDummies` (dummies.zig),
//!   `checkSurroundings` (surroundings.zig), `checkWell` (well.zig), `checkSymmetry`, `checkAlignment`,
//!   `checkCluster` (placement.zig), `checkMismatch`, `pairCoefficients` (mismatch.zig)

pub const tables = @import("tables.zig");
const identical = @import("identical.zig");
const current = @import("current.zig");
const dummies = @import("dummies.zig");
const surroundings = @import("surroundings.zig");
const well = @import("well.zig");
const placement = @import("placement.zig");
const mismatch = @import("mismatch.zig");

pub const checkMatching = identical.checkMatching;
pub const checkCurrent = current.checkCurrent;
pub const checkDummies = dummies.checkDummies;
pub const checkSurroundings = surroundings.checkSurroundings;
pub const checkWell = well.checkWell;
pub const checkSymmetry = placement.checkSymmetry;
pub const checkAlignment = placement.checkAlignment;
pub const checkCluster = placement.checkCluster;
pub const checkMismatch = mismatch.checkMismatch;
pub const pairCoefficients = mismatch.pairCoefficients;
