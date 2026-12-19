//! The analog matching constraint tests (catalog ERC-H2): current
//! direction and dummies, surroundings and well proximity, symmetry,
//! alignment and clustering, Pelgrom mismatch, and the GF180MCU MP rule
//! map.

test {
    _ = @import("current.zig");
    _ = @import("context.zig");
    _ = @import("placement.zig");
    _ = @import("mismatch.zig");
    _ = @import("gf180.zig");
}
