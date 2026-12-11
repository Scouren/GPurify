//! The pattern kinds' rule tables, one SoA row per deck row: the pad layer
//! of `esd_stage`, and each row's patterns (library rows, CSR) for
//! `esd_stage`, `rail_clamp` and `pattern_bounds`. In: rows pushed by the
//! deck builder (build_pattern.zig) or a test. Out: the columns
//! pattern/root.zig reads.
//!
//! Contents:
//! - `pub const EsdStageTable`, `RailClampTable`, `PatternBoundsTable`

const std = @import("std");
const LayerId = @import("geom").LayerId;
const RuleHead = @import("../head.zig").RuleHead;

/// `esd_stage` rows: the pad layer and the patterns a pad's stage may be.
pub const EsdStageTable = struct {
    head: RuleHead = .{},
    pad: std.ArrayList(LayerId) = .empty,
    pattern_start: std.ArrayList(u32) = .empty,
    pattern: std.ArrayList(u32) = .empty,
};

/// `rail_clamp` rows: the patterns a supply pair's clamp may be.
pub const RailClampTable = struct {
    head: RuleHead = .{},
    pattern_start: std.ArrayList(u32) = .empty,
    pattern: std.ArrayList(u32) = .empty,
};

/// `pattern_bounds` rows: the patterns whose matched parts must meet
/// their bounds.
pub const PatternBoundsTable = struct {
    head: RuleHead = .{},
    pattern_start: std.ArrayList(u32) = .empty,
    pattern: std.ArrayList(u32) = .empty,
};
