//! The `lvs` rows that steer how two netlists are compared and reduced,
//! beyond the per-model tolerances: per element or model reduction switches
//! and gates, the reduction priority, programmed merged properties, traced
//! property names, the subtype policy, device filters, and name seeding
//! (gap report L20, L23, L25, L27, L28). In: nothing (types). Out: the row
//! types `LvsControls` holds, every name a `StrId`.
//!
//! Six questions, per table. In: deck statements; out: rows the comparison
//! reads. How many: a deck states a handful (tens at most), so every reader
//! scans them linearly. Widths: a model is a `StrId` (u32), a kind an
//! `enum(u8)`, a fraction or SI value an `f64` (deck values are reals). Access:
//! read once per device per pass by the reduce planner, once per paired
//! device by the verdict. Lifetime: the deck's arena. Parallel: read-only.
//!
//! Contents:
//! - `pub const LvsTarget`, `LvsTarget.covers(t: LvsTarget, kind: DeviceKind, model: StrId) bool`, `LvsTarget.rank(t: LvsTarget) u8`
//! - `pub const ReduceMode`, `pub const LvsReduce`, `pub const ParamFraction`, `pub const ReductionPriority`
//! - `pub const MergeMode`, `pub const MergeOp`, `MergeOp.arity(op: MergeOp) u2`, `MergeOp.word(op: MergeOp) []const u8`,
//!   `pub const MergeNode`, `pub const LvsMerge`, `pub const max_merge_nodes`, `pub const max_name_pattern`
//! - `pub const LvsTrace`, `pub const Subtypes`
//! - `pub const FilterAs`, `pub const FilterSides`, `FilterSides.has(s: FilterSides, layout: bool) bool`, `pub const LvsFilter`

const std = @import("std");
const StrId = @import("geom").StrId;
const DeviceKind = @import("tables.zig").DeviceKind;

/// What a row applies to: one device model, or every device of one kind
/// (an element, Calibre's `M`, `R`, `C`). A model row wins over a kind row.
pub const LvsTarget = union(enum) {
    model: StrId,
    kind: DeviceKind,

    /// Whether the row applies to a device of `kind` and `model`.
    pub fn covers(t: LvsTarget, kind: DeviceKind, model: StrId) bool {
        return switch (t) {
            .model => |m| m == model,
            .kind => |k| k == kind,
        };
    }

    /// How specific the row is: a model row 1, a kind row 0.
    pub fn rank(t: LvsTarget) u8 {
        return switch (t) {
            .model => 1,
            .kind => 0,
        };
    }
};

/// The reduction laws `lvs reduce` switches: parallel, series, and
/// semi-series (series with unequal widths, report id L20).
pub const ReduceMode = enum(u8) { parallel, series, semi_series };

/// One parameter and a relative tolerance, a fraction in [0, 1].
pub const ParamFraction = struct { param: StrId, relative: f64 };

/// One `lvs reduce <target> <mode> [off] [tolerance <param> <fraction> ...]`.
/// `on` false keeps devices of the target from merging under the law;
/// `semi_series` is off unless a row turns it on. `gate`: each named
/// parameter must be stated by every member of a merge and lie within its
/// fraction of the group's anchor (report id L25; Calibre's `LVS REDUCE ...
/// TOLERANCE`).
pub const LvsReduce = struct { target: LvsTarget, mode: ReduceMode, on: bool, gate: []const ParamFraction };

/// `lvs reduction_priority`: which law a pass tries first.
pub const ReductionPriority = enum(u8) { parallel, series };

/// The merges an `lvs merge` rule programs.
pub const MergeMode = enum(u8) { parallel, series };

/// One operation of a merge rule's expression. `sum`, `smallest`,
/// `largest` and `count` aggregate their operand over the group's members;
/// `param` reads one member's value and stands only inside an aggregate.
pub const MergeOp = enum(u8) {
    number,
    param,
    neg,
    add,
    sub,
    mul,
    div,
    sqrt,
    sum,
    smallest,
    largest,
    count,

    /// How many child nodes the operation reads.
    pub fn arity(op: MergeOp) u2 {
        return switch (op) {
            .number, .param, .count => 0,
            .neg, .sqrt, .sum, .smallest, .largest => 1,
            .add, .sub, .mul, .div => 2,
        };
    }

    /// The deck spelling: an operator, or a function's name.
    pub fn word(op: MergeOp) []const u8 {
        return switch (op) {
            .number, .param => "",
            .neg, .sub => "-",
            .add => "+",
            .mul => "*",
            .div => "/",
            .sqrt => "sqrt",
            .sum => "sum",
            .smallest => "min",
            .largest => "max",
            .count => "count",
        };
    }
};

/// One node of a merge rule; children always precede their parent, so the
/// last node is the root. `lhs`, `rhs` index children; `name` is a
/// `param`'s, `value` a `number`'s, in SI.
pub const MergeNode = struct { op: MergeOp, lhs: u8 = 0, rhs: u8 = 0, name: StrId = @fromBackingInt(0), value: f64 = 0 };

/// The most nodes one merge rule holds: `MergeNode` indexes children by u8.
pub const max_merge_nodes = 64;

/// The longest `lvs non_user_name` pattern: a matcher keeps one bit per
/// pattern position, and a name pattern is short.
pub const max_name_pattern = 127;

/// One `lvs merge <target> <mode> <param> = <expression>`: the value a merge
/// of `mode` writes for `param` (report id L25; IC Validator's merge
/// functions). `program` is postfix, at most `max_merge_nodes` long.
pub const LvsMerge = struct { target: LvsTarget, mode: MergeMode, param: StrId, program: []const MergeNode };

/// One `lvs trace <target> <reference param> <layout param> [relative r]
/// [absolute a]`: the reference card's `reference` is compared with the
/// layout's `layout` (report id L28; Calibre's `TRACE PROPERTY`), within
/// `|a - b| <= absolute + relative·max(|a|, |b|)` when `bounded`, else
/// within the run's default. `absolute` in SI, `stated` as the deck wrote it.
pub const LvsTrace = struct { target: LvsTarget, reference: StrId, layout: StrId, bounded: bool, relative: f64, absolute: f64, stated: f64 };

/// `lvs subtypes strict|loose`: whether two devices of one kind and
/// different models may pair. Strict, the default: models must agree.
pub const Subtypes = enum(u8) { strict, loose };

/// What `lvs filter` replaces a device by: nothing (`open`) or a wire
/// joining its conducting pins (`short`).
pub const FilterAs = enum(u8) { open, short };

/// The sides a filter runs on.
pub const FilterSides = enum(u8) {
    layout,
    reference,
    both,

    /// Whether the filter runs on the layout (`layout` true) or the reference.
    pub fn has(s: FilterSides, layout: bool) bool {
        return switch (s) {
            .both => true,
            .layout => layout,
            .reference => !layout,
        };
    }
};

/// One `lvs filter <target> open|short [layout|reference|both]` (report id
/// L27; Calibre's `LVS FILTER ... OPEN|SHORT`).
pub const LvsFilter = struct { target: LvsTarget, as: FilterAs, sides: FilterSides };

comptime {
    std.debug.assert(max_merge_nodes <= std.math.maxInt(u8) + 1);
    std.debug.assert(@typeInfo(ReduceMode).@"enum".field_names.len == 3);
}
