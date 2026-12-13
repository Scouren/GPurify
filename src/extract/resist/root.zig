//! resist: a conductor's resistance along the current path (catalog
//! PEX-001, report P25) and by a meshed field solve (PEX-016, P26). In:
//! a region's rectangles and its terminals' contacts. Out: the terminals'
//! conductance matrix, from which the network's resistors are read.
//! Only re-exports.
//!
//! Contents:
//! - `region`: `Model`, `Region`, `conductanceInto` (region.zig)
//! - `grid`: `Cells`, `narrowest`, `max_cells` (grid.zig)
//! - `eliminate`: `Edges`, `reduceInto` (eliminate.zig)

pub const region = @import("region.zig");
pub const grid = @import("grid.zig");
pub const eliminate = @import("eliminate.zig");

// ---- tests ----

test {
    _ = region;
    _ = grid;
    _ = eliminate;
}
