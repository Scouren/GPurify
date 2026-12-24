//! The canonical order of a findings table (`report.Violations`), the
//! byte-determinism gate. In: the table, and each row's marker. Out: the
//! permutation that puts its rows in canonical order; `sortCanonical`
//! applies it to every column. Split from report.zig, which owns the table.
//!
//! The key, compared in order: rule id; a placed row's short (its labels'
//! ids), route and step (`report.Place`; unplaced rows first); layer,
//! `at.y`, `at.x`, `shape_a`, `shape_b` (no shape first, as Rust's `None`);
//! every remaining field; the marker (none first, then shape, point count
//! and points); the row index. The key is total, so the order depends only
//! on the set of rows and the string table, never on arrival order or the
//! thread count. LVS differences alike in all of it, as two of the reference
//! alone are, keep the order one comparison found them in.
//!
//! It also holds the marker and place value types its key reads, which
//! report.zig re-exports.
//!
//! Contents:
//! - `pub const no_marker: u32`
//! - `pub const MarkerShape = enum(u8) { edge_pair, edge, box, polygon }`, `MarkerShape.fits(s, points: usize) bool`,
//!   `pub const Marker = struct { shape: MarkerShape, points: []const Point }`
//! - `pub const Place = union(enum(u8)) { none, step, cut, deferred }`, `pub const Place.Deferral = enum(u8)`,
//!   `Place.write(p: Place, w: *std.Io.Writer, measured: i128, limit: i128) std.Io.Writer.Error!void`
//! - `pub fn order(gpa: Allocator, v: *const Violations, marker_of: []const u32, perm: []u32) Allocator.Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const PolyId = geom.PolyId;
const Point = geom.Point;
const report = @import("report.zig");
const Violations = report.Violations;
const Kind = report.Kind;

/// `marker_of`'s entry for a row with no marker.
pub const no_marker: u32 = std.math.maxInt(u32);

/// What a finding's marker draws, in grid units, as KLayout's report
/// database and the ASCII results format carry it (gap report F02).
pub const MarkerShape = enum(u8) {
    /// Two directed edges, points 0 to 1 and 2 to 3: the two sides a width,
    /// spacing or enclosure measured between.
    edge_pair,
    /// One directed edge, points 0 to 1.
    edge,
    /// An axis-aligned box, its low corner then its high corner.
    box,
    /// One open ring of at least three points, the closing edge implied.
    polygon,

    /// Whether `points` points make this shape.
    pub fn fits(s: MarkerShape, points: usize) bool {
        return switch (s) {
            .edge_pair => points == 4,
            .edge, .box => points == 2,
            .polygon => points >= 3,
        };
    }
};

/// One finding's marker. Read from `Violations.markerOf`, `points` borrows
/// the table's and is invalidated by the table's next write.
pub const Marker = struct { shape: MarkerShape, points: []const Point };

/// Where a short isolation row sits among its short's rows (catalog
/// LVS-005): the writers print it, and the canonical order lists a short's
/// routes route by route and step by step, and its cut shape by shape.
pub const Place = union(enum(u8)) {
    none,
    /// A step of route `route` of the `routes` listed, from 1; the row's
    /// `measured` is the step, its `limit` the route's steps.
    step: struct { route: u16, routes: u16 },
    /// A shape of the short's minimum cut; `measured` is its place in the
    /// cut, from 1, and `limit` the cut's size.
    cut,
    /// The net's pairs of names left unsearched for one cause: `measured`
    /// of them, `limit` the pairs selected on the net.
    deferred: Deferral,

    /// Why a pair of shorted names was not searched for its routes.
    pub const Deferral = enum(u8) {
        /// Past the pairs searched on one net.
        net_pairs,
        /// Behind the pairs naming a supply, as the run asked.
        supplies_first,
        /// Past the work one run spends on shorts.
        run_work,
    };

    /// The place in words, with the row's counts `measured` and `limit`:
    /// `route 2 of 3, step 4 of 5`, `shape 1 of a 2-shape cut`, `5 of 21
    /// pairs of names not searched, past the pairs of one net; shorted all
    /// the same`. Asserts a place and counts from 1.
    pub fn write(p: Place, w: *std.Io.Writer, measured: i128, limit: i128) std.Io.Writer.Error!void {
        assert(p != .none);
        assert(measured >= 1 and measured <= limit);
        switch (p) {
            .none => unreachable,
            .step => |s| try w.print("route {d} of {d}, step {d} of {d}", .{ s.route, s.routes, measured, limit }),
            .cut => try w.print("shape {d} of a {d}-shape cut", .{ measured, limit }),
            .deferred => |why| try w.print("{d} of {d} pairs of names not searched, {s}; shorted all the same", .{ measured, limit, switch (why) {
                .net_pairs => "past the pairs of one net",
                .supplies_first => "behind the supplies",
                .run_work => "past the work of one run",
            } }),
        }
    }
};

/// The sort's context: the table, each row's marker (`no_marker` for
/// none; empty when no row has one), and each row's label pair
/// (`no_marker` for none; empty when no row has a place).
const SortCtx = struct {
    v: *const Violations,
    marker_of: []const u32,
    label_of: []const u32,

    /// Strict weak order on rows by the rule, the place, the rest of the
    /// canonical key, then the marker, then the row index, so equal rows
    /// keep arrival order and the unstable sort is stable.
    fn less(ctx: SortCtx, a: u32, b: u32) bool {
        const ka = rowKey(ctx.v, a);
        const kb = rowKey(ctx.v, b);
        if (ka[0] != kb[0]) return ka[0] < kb[0];
        const pa = ctx.placeKey(a);
        const pb = ctx.placeKey(b);
        inline for (pa, pb) |x, y| if (x != y) return x < y;
        inline for (ka[1..], kb[1..]) |x, y| if (x != y) return x < y;
        if (ctx.marker_of.len > 0) switch (ctx.markerOrder(ctx.marker_of[a], ctx.marker_of[b])) {
            .lt => return true,
            .gt => return false,
            .eq => {},
        };
        return a < b;
    }

    /// A placed row's short, route and step (or cut place); zeros for a
    /// row of no route, which so keeps its order among the rest.
    fn placeKey(ctx: SortCtx, row: u32) [5]i128 {
        if (ctx.label_of.len == 0 or ctx.label_of[row] == no_marker) return @splat(0);
        const k = ctx.label_of[row];
        const names = ctx.v.labels.items[k];
        const step = ctx.v.measured.items[row];
        return switch (ctx.v.label_place.items[k]) {
            .none, .deferred => @splat(0),
            .step => |s| .{ 1, @backingInt(names[0]), @backingInt(names[1]), s.route, step },
            .cut => .{ 1, @backingInt(names[0]), @backingInt(names[1]), 0, step },
        };
    }

    fn markerOrder(ctx: SortCtx, ma: u32, mb: u32) std.math.Order {
        if (ma == mb) return .eq;
        if (ma == no_marker) return .lt;
        if (mb == no_marker) return .gt;
        const a = ctx.v.markerAt(ma);
        const b = ctx.v.markerAt(mb);
        if (a.shape != b.shape) return std.math.order(@backingInt(a.shape), @backingInt(b.shape));
        if (a.points.len != b.points.len) return std.math.order(a.points.len, b.points.len);
        for (a.points, b.points) |p, q| {
            if (p.x != q.x) return std.math.order(p.x, q.x);
            if (p.y != q.y) return std.math.order(p.y, q.y);
        }
        return .eq;
    }
};

/// Fills `perm` (one slot per row) so that new row `i` is old row
/// `perm[i]` in canonical order (module doc). `marker_of` maps each row to
/// its marker's index in the side table, `no_marker` for none; it is empty
/// when no row has one. `O(n log n)`; `gpa` holds one scratch column.
pub fn order(gpa: Allocator, v: *const Violations, marker_of: []const u32, perm: []u32) Allocator.Error!void {
    const n = v.len();
    assert(perm.len == n);
    assert(marker_of.len == 0 or marker_of.len == n);
    for (perm, 0..) |*p, i| p.* = @intCast(i);
    // Row to its label pair, dense, only when some row has a place.
    const placed = for (v.label_place.items) |p| {
        if (p != .none) break true;
    } else false;
    const label_of = try gpa.alloc(u32, if (placed) n else 0);
    defer gpa.free(label_of);
    @memset(label_of, no_marker);
    if (placed) for (v.label_row.items, 0..) |r, k| {
        label_of[r] = @intCast(k);
    };
    std.mem.sortUnstable(u32, perm, SortCtx{ .v = v, .marker_of = marker_of, .label_of = label_of }, SortCtx.less);
}

// ---- private ----

fn rowKey(v: *const Violations, row: u32) [11]i128 {
    const kind = v.kind.items[row];
    return .{
        @backingInt(v.rule.items[row]),
        @backingInt(v.layer.items[row]),
        v.at.items[row].y,
        v.at.items[row].x,
        @backingInt(v.shape_a.items[row]),
        shapeKey(v.shape_b.items[row]),
        @backingInt(v.severity.items[row]),
        @backingInt(kind),
        valueKey(kind, v.measured.items[row]),
        @backingInt(kind),
        valueKey(kind, v.limit.items[row]),
    };
}

/// No shape before every shape, as Rust's `Option::None < Some`.
fn shapeKey(p: PolyId) i128 {
    return if (p == report.no_shape) -1 else @backingInt(p);
}

/// A total order over a payload: the exact value, or an `f64`'s bits mapped
/// to IEEE-754 total order.
fn valueKey(kind: Kind, raw: i128) i128 {
    if (!kind.isFloat()) return raw;
    const bits: u64 = @intCast(raw);
    const smear = 0 -% (bits >> 63);
    return bits ^ (smear | (1 << 63));
}
