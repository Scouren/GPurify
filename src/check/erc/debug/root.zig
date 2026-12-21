//! Result debug for ERC's resistance findings (report E40; only
//! re-exports): the path debug's table and the engine that fills it.
//!
//! Contents:
//! - `table`: `Debug`, `Entry`, `Segment`, `Rows`
//! - `path`: `Network`, `Head`, `Work`, `Error`, `pairInto`, `heatInto`

pub const table = @import("table.zig");
pub const path = @import("path.zig");

pub const Debug = table.Debug;
pub const Network = path.Network;

// ---- tests ----

test {
    _ = table;
    _ = path;
}
