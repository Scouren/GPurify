//! The matching kinds' rule tables (catalog ERC-H2), one SoA row per deck
//! row, every row's first layer the designer's group marker: what
//! `matching`, `matching_current`, `matching_dummies`,
//! `matching_surroundings`, `matching_well`, `matching_symmetry`,
//! `matching_alignment`, `matching_cluster` and `matching_mismatch` rows
//! state. In: rows pushed by the deck builder or a test. Out: the columns
//! the checks read.
//!
//! Contents:
//! - `pub const MatchingTable`, `CurrentTable`, `DummiesTable`, `SurroundingsTable`, `WellTable`,
//!   `SymmetryTable`, `AlignmentTable`, `ClusterTable`, `MismatchTable`
//! - `pub const Axis = enum(u8) { vertical, horizontal, point }`

const std = @import("std");
const geom = @import("geom");
const Dbu = geom.Dbu;
const LayerId = geom.LayerId;
const StrId = geom.StrId;
const RuleHead = @import("../head.zig").RuleHead;

/// What a group's units mirror about (`matching_symmetry`), in the deck's
/// word order: the vertical or horizontal line through the centre of the
/// group polygon's box, or that centre as a point (a half turn).
pub const Axis = enum(u8) { vertical, horizontal, point };

/// `matching` rows: the group marker layer and the centroid tolerance.
pub const MatchingTable = struct {
    head: RuleHead = .{},
    group: std.ArrayList(LayerId) = .empty,
    tolerance: std.ArrayList(Dbu) = .empty,
};

/// `matching_current` rows (MP.7): the group layer, and whether a device
/// whose units run equally many each way along the channel is clean.
pub const CurrentTable = struct {
    head: RuleHead = .{},
    group: std.ArrayList(LayerId) = .empty,
    balanced: std.ArrayList(bool) = .empty,
};

/// `matching_dummies` rows (MP.4): the group layer, how far beyond a unit
/// its neighbour or dummy may lie, and the net names a dummy's gate may sit
/// on besides the intent's supplies (CSR).
pub const DummiesTable = struct {
    head: RuleHead = .{},
    group: std.ArrayList(LayerId) = .empty,
    within: std.ArrayList(Dbu) = .empty,
    tie_start: std.ArrayList(u32) = .empty,
    tie: std.ArrayList(StrId) = .empty,
};

/// `matching_surroundings` rows (MP.5, MP.10): the group layer, the layers
/// compared (CSR), the margin round each unit's gate, and whether a mirror
/// image of the first unit's surroundings also matches.
pub const SurroundingsTable = struct {
    head: RuleHead = .{},
    group: std.ArrayList(LayerId) = .empty,
    layer_start: std.ArrayList(u32) = .empty,
    layer: std.ArrayList(LayerId) = .empty,
    window: std.ArrayList(Dbu) = .empty,
    mirror: std.ArrayList(bool) = .empty,
};

/// `matching_well` rows: the group, active (OD) and well layers, the
/// spread the units' well distances may have, and the distance cap.
pub const WellTable = struct {
    head: RuleHead = .{},
    group: std.ArrayList(LayerId) = .empty,
    od: std.ArrayList(LayerId) = .empty,
    well: std.ArrayList(LayerId) = .empty,
    tolerance: std.ArrayList(Dbu) = .empty,
    max: std.ArrayList(Dbu) = .empty,
};

/// `matching_symmetry` rows: the group layer, the axis and how far a
/// unit's mirror image may lie from the nearest unit of its model.
pub const SymmetryTable = struct {
    head: RuleHead = .{},
    group: std.ArrayList(LayerId) = .empty,
    axis: std.ArrayList(Axis) = .empty,
    tolerance: std.ArrayList(Dbu) = .empty,
};

/// `matching_alignment` rows: the group layer and how far a unit may lie
/// off the row or column of its nearest aligned neighbour.
pub const AlignmentTable = struct {
    head: RuleHead = .{},
    group: std.ArrayList(LayerId) = .empty,
    tolerance: std.ArrayList(Dbu) = .empty,
};

/// `matching_cluster` rows: the group layer and the radius every unit's
/// gate centre must lie within, from the group's centroid.
pub const ClusterTable = struct {
    head: RuleHead = .{},
    group: std.ArrayList(LayerId) = .empty,
    radius: std.ArrayList(Dbu) = .empty,
};

/// `matching_mismatch` rows: the group layer and the limits on a pair's
/// predicted σ(ΔV_T) in mV and σ(Δβ/β) as a fraction, at least one stated.
pub const MismatchTable = struct {
    head: RuleHead = .{},
    group: std.ArrayList(LayerId) = .empty,
    max_sigma_vt_mv: std.ArrayList(?f64) = .empty,
    max_sigma_beta: std.ArrayList(?f64) = .empty,
};
