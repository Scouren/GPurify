//! Incremental runs (catalog FLOW-008): the in-memory recheck, the state
//! file, and the region cache against full runs.
//!
//! Contents: tests only.

test {
    _ = @import("memory.zig");
    _ = @import("state.zig");
    _ = @import("recheck.zig");
}
