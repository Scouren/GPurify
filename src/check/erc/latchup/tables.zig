//! The latchup and matching kinds' rule tables, one SoA row per deck row:
//! what `guard_ring_bias`, `tie_area`, `guard_ring`, `forward_diode`,
//! `conditional_tie`, `latchup_victim`, `latchup_margin`, `pocket_spacing`
//! and `matching` rows state. In: rows pushed by the deck builder or a
//! test. Out: the columns their transforms read. Ported from
//! crates/check/src/erc/rules/{latchup,matching}.rs (the `*Table`
//! structs); `Shoot`, `LatchupMarginTable` and `PocketSpacingTable` are new.
//!
//! Contents:
//! - `pub const GuardRingBiasTable`, `TieAreaTable`, `GuardRingTable`, `ForwardDiodeTable`, `ConditionalTieTable`,
//!   `LatchupVictimTable`, `LatchupMarginTable`, `PocketSpacingTable`, `MatchingTable`
//! - `pub const Near = struct { layer: LayerId, within: Dbu }`, `pub const Bias = struct { layer: LayerId, above: bool }`,
//!   `pub const Shoot = struct { over: Millivolts, under: Millivolts }`, `pub const Rings = struct { inner: LayerId, outer: LayerId }`
//! - `pub const AmpsPerMetre`

const std = @import("std");
const geom = @import("geom");
const Dbu = geom.Dbu;
const LayerId = geom.LayerId;
const StrId = geom.StrId;
const report = @import("../../report.zig");
const Millivolts = report.Millivolts;
const Ohms = report.Ohms;
const RuleHead = @import("../head.zig").RuleHead;

/// A current per width of junction, A/m (= µA/µm): what an injector
/// drives into the substrate.
pub const AmpsPerMetre = geom.Qty(.current_density, .base);

/// A guard-ring condition: only near `layer`, within `within`.
pub const Near = struct { layer: LayerId, within: Dbu };

/// A latchup-victim bias condition: the layer an aggressor's junction sits
/// in (its well or tie), and whether the junction injects when its net
/// rises above that polygon's (true, a P+ in an N-well; `forward: 0` in the
/// deck) or falls below it (an N+ in the substrate).
pub const Bias = struct { layer: LayerId, above: bool };

/// Off-chip over- and undershoot at a pad: how far above its highest rail
/// and below its lowest a pad's net can be driven from outside, each at
/// least 0 (JESD78's overvoltage injection).
pub const Shoot = struct { over: Millivolts, under: Millivolts };

/// A double guard ring: the inner ring's layer, held in a hole of the
/// outer's.
pub const Rings = struct { inner: LayerId, outer: LayerId };

/// `guard_ring_bias` rows: the ring layer, power (else ground) bias.
pub const GuardRingBiasTable = struct {
    head: RuleHead = .{},
    ring: std.ArrayList(LayerId) = .empty,
    power: std.ArrayList(bool) = .empty,
};

/// `tie_area` rows: the region, contact and channel layers, the least ratio.
pub const TieAreaTable = struct {
    head: RuleHead = .{},
    region: std.ArrayList(LayerId) = .empty,
    contact: std.ArrayList(LayerId) = .empty,
    channel: std.ArrayList(LayerId) = .empty,
    min_ratio: std.ArrayList(f64) = .empty,
};

/// `guard_ring` rows: the target and ring layers and the optional limits.
pub const GuardRingTable = struct {
    head: RuleHead = .{},
    target: std.ArrayList(LayerId) = .empty,
    ring: std.ArrayList(LayerId) = .empty,
    max_space: std.ArrayList(?Dbu) = .empty,
    min_width: std.ArrayList(?Dbu) = .empty,
    pad: std.ArrayList(?LayerId) = .empty,
    near: std.ArrayList(?Near) = .empty,
    clear: std.ArrayList(?LayerId) = .empty,
};

/// `forward_diode` rows: the marker layer and the models, CSR.
pub const ForwardDiodeTable = struct {
    head: RuleHead = .{},
    marker: std.ArrayList(LayerId) = .empty,
    model_start: std.ArrayList(u32) = .empty,
    model: std.ArrayList(StrId) = .empty,
};

/// `conditional_tie` rows: the four layers, the reach, and the spacing
/// thresholds with one more distance limit than thresholds (each CSR).
pub const ConditionalTieTable = struct {
    head: RuleHead = .{},
    region: std.ArrayList(LayerId) = .empty,
    tap: std.ArrayList(LayerId) = .empty,
    well: std.ArrayList(LayerId) = .empty,
    other: std.ArrayList(LayerId) = .empty,
    within: std.ArrayList(Dbu) = .empty,
    spacing_start: std.ArrayList(u32) = .empty,
    spacing: std.ArrayList(Dbu) = .empty,
    max_distance_start: std.ArrayList(u32) = .empty,
    max_distance: std.ArrayList(Dbu) = .empty,
};

/// `latchup_victim` rows: the aggressor, region and tap layers, the
/// reaches, and the optional pad, bias and shoot conditions (a shoot only
/// with a pad and a bias).
pub const LatchupVictimTable = struct {
    head: RuleHead = .{},
    aggressor: std.ArrayList(LayerId) = .empty,
    region: std.ArrayList(LayerId) = .empty,
    tap: std.ArrayList(LayerId) = .empty,
    within: std.ArrayList(Dbu) = .empty,
    max_distance: std.ArrayList(Dbu) = .empty,
    pad: std.ArrayList(?LayerId) = .empty,
    bias: std.ArrayList(?Bias) = .empty,
    shoot: std.ArrayList(?Shoot) = .empty,
};

/// `latchup_margin` rows: the aggressors and victims as `latchup_victim`
/// selects them, and the lateral injection model's values: the current
/// per width an aggressor injects, the length it decays over, the victim
/// well's sheet resistance and the voltage that turns its junction on.
pub const LatchupMarginTable = struct {
    head: RuleHead = .{},
    aggressor: std.ArrayList(LayerId) = .empty,
    region: std.ArrayList(LayerId) = .empty,
    tap: std.ArrayList(LayerId) = .empty,
    within: std.ArrayList(Dbu) = .empty,
    pad: std.ArrayList(?LayerId) = .empty,
    bias: std.ArrayList(?Bias) = .empty,
    shoot: std.ArrayList(?Shoot) = .empty,
    injection: std.ArrayList(AmpsPerMetre) = .empty,
    decay: std.ArrayList(Dbu) = .empty,
    sheet: std.ArrayList(Ohms) = .empty,
    trigger: std.ArrayList(Millivolts) = .empty,
};

/// `pocket_spacing` rows: the pocket layer, the least space between two
/// pockets at different voltages, the double ring that may stand in for
/// it, and the voltage difference above which a pair is checked.
pub const PocketSpacingTable = struct {
    head: RuleHead = .{},
    pocket: std.ArrayList(LayerId) = .empty,
    space: std.ArrayList(Dbu) = .empty,
    rings: std.ArrayList(?Rings) = .empty,
    min_delta: std.ArrayList(Millivolts) = .empty,
};

/// `matching` rows: the group marker layer and the tolerance.
pub const MatchingTable = struct {
    head: RuleHead = .{},
    group: std.ArrayList(LayerId) = .empty,
    tolerance: std.ArrayList(Dbu) = .empty,
};
