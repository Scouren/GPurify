//! The maximal rectangles of a rectilinear figure: every rectangle inside
//! it that no larger rectangle inside it contains (LEF's "maximal
//! rectangle", what OpenROAD's TritonRoute reads a figure as). In: the
//! figure as boxes whose union it is (overlap allowed). Out: the maximal
//! rectangles, each once, by bottom slab, then top, then left side.
//!
//! The figure is cut into horizontal slabs at every box's bottom and top;
//! a slab's cross-section is its merged x-intervals. A maximal rectangle
//! spans slabs `a..b` with an x-interval `J` that is a whole component of
//! the cross-sections' intersection over those slabs, that no interval of
//! slab `a - 1` contains (it cannot grow down) and none of slab `b` (it
//! cannot grow up).
//!
//! Contents:
//! - `pub fn maximalInto(gpa: Allocator, boxes: []const Bbox, out: *std.ArrayList(Bbox)) Allocator.Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Dbu = geom.Dbu;
const Bbox = geom.Bbox;

/// One x-interval of a cross-section, `lo < hi`.
const Span = struct { lo: Dbu, hi: Dbu };

/// Appends the maximal rectangles of the union of `boxes` to `out`; boxes
/// of zero area add nothing. Caller owns `out`.
pub fn maximalInto(gpa: Allocator, boxes: []const Bbox, out: *std.ArrayList(Bbox)) Allocator.Error!void {
    var ys: std.ArrayList(Dbu) = .empty;
    defer ys.deinit(gpa);
    for (boxes) |b| if (b.xlo < b.xhi and b.ylo < b.yhi) try ys.appendSlice(gpa, &.{ b.ylo, b.yhi });
    if (ys.items.len == 0) return;
    std.mem.sortUnstable(Dbu, ys.items, {}, std.sort.asc(Dbu));
    var n: usize = 1;
    for (ys.items[1..]) |y| if (y != ys.items[n - 1]) {
        ys.items[n] = y;
        n += 1;
    };
    ys.shrinkRetainingCapacity(n);
    assert(n >= 2);
    var spans: std.ArrayList(Span) = .empty;
    defer spans.deinit(gpa);
    var start: std.ArrayList(u32) = .empty;
    defer start.deinit(gpa);
    try slabsInto(gpa, boxes, ys.items, &spans, &start);
    assert(start.items.len == ys.items.len);
    const slabs = ys.items.len - 1;
    var cur: std.ArrayList(Span) = .empty;
    defer cur.deinit(gpa);
    var next: std.ArrayList(Span) = .empty;
    defer next.deinit(gpa);
    for (0..slabs) |a| {
        const below: []const Span = if (a == 0) &.{} else slab(spans.items, start.items, a - 1);
        cur.clearRetainingCapacity();
        for (slab(spans.items, start.items, a)) |j| if (!holds(below, j)) try cur.append(gpa, j);
        var b = a + 1;
        while (cur.items.len > 0) : (b += 1) {
            assert(b <= slabs);
            const above: []const Span = if (b == slabs) &.{} else slab(spans.items, start.items, b);
            for (cur.items) |j| if (!holds(above, j)) try out.append(gpa, .{ .xlo = j.lo, .ylo = ys.items[a], .xhi = j.hi, .yhi = ys.items[b] });
            // What reaches slab b: each piece of a span inside an interval
            // of it, kept while slab a - 1 cannot hold it (else no piece of
            // it can be maximal downward).
            next.clearRetainingCapacity();
            try meetInto(gpa, cur.items, above, &next);
            cur.clearRetainingCapacity();
            for (next.items) |j| if (!holds(below, j)) try cur.append(gpa, j);
        }
    }
}

// ---- private ----

/// Each slab's merged x-intervals, CSR: slab `k` (between `ys[k]` and
/// `ys[k + 1]`) is `spans[start[k]..start[k + 1]]`, sorted and apart.
fn slabsInto(gpa: Allocator, boxes: []const Bbox, ys: []const Dbu, spans: *std.ArrayList(Span), start: *std.ArrayList(u32)) Allocator.Error!void {
    assert(ys.len >= 2);
    var order: std.ArrayList(Bbox) = .empty;
    defer order.deinit(gpa);
    for (boxes) |b| if (b.xlo < b.xhi and b.ylo < b.yhi) try order.append(gpa, b);
    std.mem.sortUnstable(Bbox, order.items, {}, lessBottom);
    var active: std.ArrayList(Bbox) = .empty;
    defer active.deinit(gpa);
    var cut: std.ArrayList(Span) = .empty;
    defer cut.deinit(gpa);
    var at: usize = 0;
    try start.append(gpa, 0);
    for (ys[0 .. ys.len - 1]) |y| {
        var keep: usize = 0;
        for (active.items) |b| if (b.yhi > y) {
            active.items[keep] = b;
            keep += 1;
        };
        active.shrinkRetainingCapacity(keep);
        while (at < order.items.len and order.items[at].ylo == y) : (at += 1) try active.append(gpa, order.items[at]);
        cut.clearRetainingCapacity();
        for (active.items) |b| try cut.append(gpa, .{ .lo = b.xlo, .hi = b.xhi });
        std.mem.sortUnstable(Span, cut.items, {}, lessSpan);
        // Touching intervals are one: the union is closed.
        for (cut.items) |s| {
            const first = spans.items.len == start.items[start.items.len - 1];
            if (!first and s.lo <= spans.items[spans.items.len - 1].hi) {
                const last = &spans.items[spans.items.len - 1];
                last.hi = @max(last.hi, s.hi);
            } else try spans.append(gpa, s);
        }
        try start.append(gpa, @intCast(spans.items.len));
    }
    assert(at == order.items.len);
}

fn slab(spans: []const Span, start: []const u32, k: usize) []const Span {
    return spans[start[k]..start[k + 1]];
}

/// Whether one interval of the sorted, apart `slab` contains `j`.
fn holds(row: []const Span, j: Span) bool {
    assert(j.lo < j.hi);
    var lo: usize = 0;
    var hi: usize = row.len;
    // The last interval starting at or before j.lo.
    while (lo < hi) {
        const mid = lo + (hi - lo) / 2;
        if (row[mid].lo <= j.lo) lo = mid + 1 else hi = mid;
    }
    return lo > 0 and row[lo - 1].hi >= j.hi;
}

/// The positive-length pieces of each of `cur` inside an interval of `row`,
/// in order, into `out`.
fn meetInto(gpa: Allocator, cur: []const Span, row: []const Span, out: *std.ArrayList(Span)) Allocator.Error!void {
    var k: usize = 0;
    for (cur) |j| {
        while (k > 0 and row[k - 1].hi > j.lo) k -= 1;
        while (k < row.len and row[k].hi <= j.lo) k += 1;
        var i = k;
        while (i < row.len and row[i].lo < j.hi) : (i += 1) {
            const lo = @max(j.lo, row[i].lo);
            const hi = @min(j.hi, row[i].hi);
            if (lo < hi) try out.append(gpa, .{ .lo = lo, .hi = hi });
        }
    }
}

fn lessBottom(_: void, x: Bbox, y: Bbox) bool {
    return x.ylo < y.ylo;
}

fn lessSpan(_: void, x: Span, y: Span) bool {
    return x.lo < y.lo;
}
