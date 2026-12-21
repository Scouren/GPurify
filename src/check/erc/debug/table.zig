//! The path debug's output table (report E40): for each point-to-point
//! resistance finding a deck's `report path` line asks about, the least
//! resistive path between its two endpoints as ordered segments, the
//! resistance per layer, and the heat map of resistance from the first
//! endpoint over a stated grid of points; and, for a finding the debug
//! cannot explain, why. In: entries appended by path.zig. Out: SoA columns
//! the report writers read (gpurify/export/debug.zig).
//!
//! An entry carries its own finding's identity (rule, endpoints, shapes,
//! reported value), so the table needs no row index into a findings table
//! that is sorted, waived and windowed after it is built.
//!
//! Contents:
//! - `pub const Debug = struct`, `deinit`, `len(d) u32`, `segmentsOf(d, k: u32) Rows`, `layersOf(d, k: u32) Rows`,
//!   `heatOf(d, k: u32) Rows`, `pub const Rows = struct { start: u32, end: u32 }`
//! - `pub const Entry = struct`, `Debug.begin(d, gpa: Allocator, e: Entry) Allocator.Error!void`
//! - `pub const Segment = struct`, `Debug.pushSegment(d, gpa: Allocator, s: Segment) Allocator.Error!void`
//! - `Debug.pushLayer(d, gpa: Allocator, layer: LayerId, ohms: Ohms) Allocator.Error!void`
//! - `Debug.pushHeat(d, gpa: Allocator, at: Point, ohms: Ohms) Allocator.Error!void`
//! - `Debug.refuse(d, gpa: Allocator, rule: StrId, why: []const u8) Allocator.Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Dbu = geom.Dbu;
const Point = geom.Point;
const LayerId = geom.LayerId;
const PolyId = geom.PolyId;
const StrId = geom.StrId;
const Ohms = @import("../../report.zig").Ohms;

/// A run of rows of one of the table's child columns.
pub const Rows = struct { start: u32, end: u32 };

/// One debugged finding, as `begin` takes it.
pub const Entry = struct {
    rule: StrId,
    /// The endpoints, first the one the finding is reported at.
    from: Point,
    to: Point,
    from_poly: PolyId,
    to_poly: PolyId,
    /// What the finding measured.
    reported: Ohms,
    /// The same resistance from the debug's own unit-current solve: the
    /// first endpoint's voltage per ampere into it, the second grounded.
    solved: Ohms,
    /// The heat map's pitch, 0 when no map was asked for.
    pitch: Dbu,
};

/// One step of the least resistive path, in order from the first endpoint.
pub const Segment = struct {
    from: Point,
    to: Point,
    /// The conductor's layer, or the cut's for a via.
    layer: LayerId,
    /// The shape the step leaves from.
    poly: PolyId,
    /// The resistor's own resistance.
    ohms: Ohms,
    /// Its voltage drop per ampere between the endpoints: what it adds to
    /// the endpoints' resistance. The shares of a path telescope to it.
    share: Ohms,
};

/// The debug table, SoA. Invariant: the entry columns are parallel; the
/// `*_start` columns hold one row per entry, entry `k`'s child rows running
/// to entry `k + 1`'s start or the end; the refusal columns are parallel.
pub const Debug = struct {
    rule: std.ArrayList(StrId) = .empty,
    from: std.ArrayList(Point) = .empty,
    to: std.ArrayList(Point) = .empty,
    from_poly: std.ArrayList(PolyId) = .empty,
    to_poly: std.ArrayList(PolyId) = .empty,
    reported: std.ArrayList(Ohms) = .empty,
    solved: std.ArrayList(Ohms) = .empty,
    pitch: std.ArrayList(Dbu) = .empty,
    segment_start: std.ArrayList(u32) = .empty,
    layer_start: std.ArrayList(u32) = .empty,
    heat_start: std.ArrayList(u32) = .empty,
    seg_from: std.ArrayList(Point) = .empty,
    seg_to: std.ArrayList(Point) = .empty,
    seg_layer: std.ArrayList(LayerId) = .empty,
    seg_poly: std.ArrayList(PolyId) = .empty,
    seg_ohms: std.ArrayList(Ohms) = .empty,
    seg_share: std.ArrayList(Ohms) = .empty,
    /// The breakdown: each layer's dissipation per square ampere, ascending
    /// by layer; an entry's rows sum to its `solved` value (Tellegen).
    row_layer: std.ArrayList(LayerId) = .empty,
    row_ohms: std.ArrayList(Ohms) = .empty,
    /// The heat map: resistance from the entry's first endpoint to each
    /// grid point on its net that the network reaches, in grid order.
    heat_at: std.ArrayList(Point) = .empty,
    heat_ohms: std.ArrayList(Ohms) = .empty,
    /// A finding (by rule) the debug refused, and why.
    refused_rule: std.ArrayList(StrId) = .empty,
    refused_why: std.ArrayList([]const u8) = .empty,

    pub fn deinit(d: *Debug, gpa: Allocator) void {
        inline for (@typeInfo(Debug).@"struct".field_names) |f| @field(d, f).deinit(gpa);
    }

    /// Debugged findings.
    pub fn len(d: *const Debug) u32 {
        return @intCast(d.rule.items.len);
    }

    /// Entry `k`'s path segments, in order from its first endpoint.
    pub fn segmentsOf(d: *const Debug, k: u32) Rows {
        return runOf(d.segment_start.items, k, d.seg_from.items.len);
    }

    /// Entry `k`'s layer rows, ascending by layer.
    pub fn layersOf(d: *const Debug, k: u32) Rows {
        return runOf(d.layer_start.items, k, d.row_layer.items.len);
    }

    /// Entry `k`'s heat map points.
    pub fn heatOf(d: *const Debug, k: u32) Rows {
        return runOf(d.heat_start.items, k, d.heat_at.items.len);
    }

    /// Opens entry `e`; the pushes that follow fill it. Asserts both
    /// resistances are finite and not negative.
    pub fn begin(d: *Debug, gpa: Allocator, e: Entry) Allocator.Error!void {
        assert(e.reported.isFinite() and e.reported.raw >= 0.0);
        assert(e.solved.isFinite() and e.solved.raw >= 0.0);
        assert(e.pitch >= 0);
        try d.rule.append(gpa, e.rule);
        try d.from.append(gpa, e.from);
        try d.to.append(gpa, e.to);
        try d.from_poly.append(gpa, e.from_poly);
        try d.to_poly.append(gpa, e.to_poly);
        try d.reported.append(gpa, e.reported);
        try d.solved.append(gpa, e.solved);
        try d.pitch.append(gpa, e.pitch);
        try d.segment_start.append(gpa, @intCast(d.seg_from.items.len));
        try d.layer_start.append(gpa, @intCast(d.row_layer.items.len));
        try d.heat_start.append(gpa, @intCast(d.heat_at.items.len));
    }

    /// Appends a segment to the open entry.
    pub fn pushSegment(d: *Debug, gpa: Allocator, s: Segment) Allocator.Error!void {
        assert(d.len() > 0);
        assert(s.ohms.isFinite() and s.share.isFinite());
        try d.seg_from.append(gpa, s.from);
        try d.seg_to.append(gpa, s.to);
        try d.seg_layer.append(gpa, s.layer);
        try d.seg_poly.append(gpa, s.poly);
        try d.seg_ohms.append(gpa, s.ohms);
        try d.seg_share.append(gpa, s.share);
    }

    /// Appends a layer row to the open entry.
    pub fn pushLayer(d: *Debug, gpa: Allocator, layer: LayerId, ohms: Ohms) Allocator.Error!void {
        assert(d.len() > 0);
        assert(ohms.isFinite() and ohms.raw >= 0.0);
        try d.row_layer.append(gpa, layer);
        try d.row_ohms.append(gpa, ohms);
    }

    /// Appends a heat-map point to the open entry.
    pub fn pushHeat(d: *Debug, gpa: Allocator, at: Point, ohms: Ohms) Allocator.Error!void {
        assert(d.len() > 0);
        assert(ohms.isFinite());
        try d.heat_at.append(gpa, at);
        try d.heat_ohms.append(gpa, ohms);
    }

    /// Records that a finding of `rule` could not be explained, and why.
    pub fn refuse(d: *Debug, gpa: Allocator, rule: StrId, why: []const u8) Allocator.Error!void {
        assert(why.len > 0);
        try d.refused_rule.append(gpa, rule);
        try d.refused_why.append(gpa, why);
        assert(d.refused_rule.items.len == d.refused_why.items.len);
    }
};

// ---- private ----

fn runOf(start: []const u32, k: u32, end: usize) Rows {
    assert(k < start.len);
    const last: u32 = if (k + 1 < start.len) start[k + 1] else @intCast(end);
    assert(start[k] <= last);
    return .{ .start = start[k], .end = last };
}
