//! The cut-class kinds: LEF58 `SPACINGTABLE ... CUTCLASS` tables, LEF
//! `SPACINGTABLE ORTHOGONAL` and LEF58 `KEEPOUTZONE` (DRC-063, DRC-126).
//! In: one row each. Out: its findings. The spine (run.zig) is the only
//! caller.
//!
//! Contents:
//! - `pub const spacing` (spacing.zig), `pub const orthogonal` (orthogonal.zig),
//!   `pub const keepOutZone` (keep_out.zig)

pub const spacing = @import("spacing.zig").spacing;
pub const orthogonal = @import("orthogonal.zig").orthogonal;
pub const keepOutZone = @import("keep_out.zig").keepOutZone;
