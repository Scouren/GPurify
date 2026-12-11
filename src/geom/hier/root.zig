//! hier: a layout kept as cells and placements, for checks that work per
//! cell. Only re-exports.
//!
//! Contents:
//! - `HierStore`, `CellId`, `Place`, `Rows`, `Scratch` (store.zig)
//! - `finish`, `FinishError`, `max_flat_rings` (finish.zig)

const store = @import("store.zig");
const finish_ = @import("finish.zig");

pub const HierStore = store.HierStore;
pub const CellId = store.CellId;
pub const Place = store.Place;
pub const Rows = store.Rows;
pub const Scratch = store.Scratch;
pub const finish = finish_.finish;
pub const FinishError = finish_.Error;
pub const max_flat_rings = finish_.max_flat_rings;

// ---- tests ----

test {
    _ = store;
    _ = finish_;
}
