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
//! thread count.
//!
//! Contents:
//! - `pub const no_marker: u32`
//! - `pub fn order(gpa: Allocator, v: *const Violations, marker_of: []const u32, perm: []u32) Allocator.Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const PolyId = geom.PolyId;
const report = @import("report.zig");
const Violations = report.Violations;
const Kind = report.Kind;

/// `marker_of`'s entry for a row with no marker.
pub const no_marker: u32 = std.math.maxInt(u32);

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
    /// row with none, which so keeps its order among the rest.
    fn placeKey(ctx: SortCtx, row: u32) [5]i128 {
        if (ctx.label_of.len == 0 or ctx.label_of[row] == no_marker) return @splat(0);
        const k = ctx.label_of[row];
        const names = ctx.v.labels.items[k];
        const step = ctx.v.measured.items[row];
        return switch (ctx.v.label_place.items[k]) {
            .none => @splat(0),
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
