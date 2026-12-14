//! A region's cells: a tensor grid over one conductor whose lines hold
//! every vertex of the region and every edge of its contacts, each cell
//! inside the region free or owned by the terminal whose contact covers
//! it. In: the region's disjoint rectangles, or trapezoids (their boxes and
//! slopes), its contacts (boxes, each a terminal's), how to refine. Out:
//! `Cells`. The finite-volume network (region.zig) reads it.
//!
//! A Manhattan region's cells are wholly in or out. A slanted region's
//! (report P15) are cut by its 45-degree edges: a cell is inside when it
//! shares area with the region, and each face carries the fraction of it
//! the region holds on both sides (its aperture), so the network conducts
//! across the true outline, not a staircase of it. A uniform current along
//! a 45-degree bar is then exact: its linear potential satisfies every cut
//! cell's balance, the slanted edge carrying no flux.
//!
//! The grid is graded: lines at the pitch for a stated zone beside every
//! base line, then the spacing growing by 3/2, so contacts, corners and
//! edges are resolved at the pitch and a plate's far field, where the
//! current is nearly uniform, coarsely; an interval no longer than two
//! zones is cut evenly. `narrowest` gives the region's narrowest
//! run, from which the current-path model sets its own pitch.
//!
//! Contents:
//! - `pub const Spacing = struct { pitch, zone }`, `pub const Lines = enum { graded, halved }`
//! - `pub const outside: u32`, `pub const free: u32`, `pub const max_cells: usize`
//! - `pub const Cells = struct`, `deinit`, `nx`, `ny`, `at(c: *const Cells, i: usize, j: usize) u32`,
//!   `open(c: *const Cells, i: usize, j: usize, axis: Axis) f64`, `pub const Axis = enum { x, y }`
//! - `pub const Error = error{TooManyCells} || Allocator.Error`
//! - `pub fn narrowest(gpa: Allocator, rects: []const Bbox) Error!Dbu`
//! - `pub fn buildInto(gpa: Allocator, rects: []const Bbox, slopes: []const Slopes, contacts: []const Bbox, contact_terminal: []const u32, terminals: u32, spacing: Spacing, lines: Lines, out: *Cells, cell_count: *u64) Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Bbox = geom.Bbox;
const Dbu = geom.Dbu;
const trapezoid = @import("../trapezoid.zig");
const Slopes = trapezoid.Slopes;
const Trap = trapezoid.Trap;

/// The finest spacing, and how far from a base line it holds before the
/// spacing grows; both positive.
pub const Spacing = struct { pitch: Dbu, zone: Dbu };

/// Which lines: graded from the pitch, or those with every cell then cut
/// in two along both axes, so a solve on each is one exact halving apart.
pub const Lines = enum { graded, halved };

/// A cell outside the region.
pub const outside: u32 = std.math.maxInt(u32);
/// A cell inside the region that no contact covers.
pub const free: u32 = std.math.maxInt(u32) - 1;

/// The most cells one region may have; past it the region is refused, so
/// no solve runs away with memory (the elimination's fill grows faster).
pub const max_cells: usize = 1 << 18;

/// A cell face's direction: `x` the face toward the east, `y` toward the north.
pub const Axis = enum { x, y };

/// `state[j * nx + i]` is cell `(i, j)`, spanning `xs[i]..xs[i + 1]` by
/// `ys[j]..ys[j + 1]`: `outside`, `free`, or the terminal owning it.
/// `alias[t]` is `t` when terminal `t` owns a cell, else the terminal it
/// is one node with (its contact lies inside another's). A slanted
/// region's `open_x[j * nx + i]` and `open_y[j * nx + i]` are the
/// apertures of cell `(i, j)`'s east and north faces, in `[0, 1]`; both are
/// empty for a Manhattan region, whose every face between inside cells is
/// whole.
pub const Cells = struct {
    xs: std.ArrayList(Dbu) = .empty,
    ys: std.ArrayList(Dbu) = .empty,
    state: std.ArrayList(u32) = .empty,
    alias: std.ArrayList(u32) = .empty,
    open_x: std.ArrayList(f64) = .empty,
    open_y: std.ArrayList(f64) = .empty,

    pub fn deinit(c: *Cells, gpa: Allocator) void {
        c.xs.deinit(gpa);
        c.ys.deinit(gpa);
        c.state.deinit(gpa);
        c.alias.deinit(gpa);
        c.open_x.deinit(gpa);
        c.open_y.deinit(gpa);
    }

    pub fn nx(c: *const Cells) usize {
        return c.xs.items.len - 1;
    }

    pub fn ny(c: *const Cells) usize {
        return c.ys.items.len - 1;
    }

    /// Cell `(i, j)`'s state.
    pub fn at(c: *const Cells, i: usize, j: usize) u32 {
        return c.state.items[j * c.nx() + i];
    }

    /// The aperture of cell `(i, j)`'s face across `axis`: 1 on a
    /// Manhattan region.
    pub fn open(c: *const Cells, i: usize, j: usize, axis: Axis) f64 {
        const list = if (axis == .x) c.open_x.items else c.open_y.items;
        return if (list.len == 0) 1.0 else list[j * c.nx() + i];
    }
};

/// `TooManyCells`: the grid would pass `max_cells` (`cell_count` says how many).
pub const Error = error{TooManyCells} || Allocator.Error;

const Meet = enum { covered, touched };

/// The shortest run of the region `rects` across it along either axis:
/// the least extent of a maximal row or column of inside cells of the
/// grid of its edges. A slab a decomposition cuts thin is no run.
pub fn narrowest(gpa: Allocator, rects: []const Bbox) Error!Dbu {
    assert(rects.len > 0);
    var cells: Cells = .{};
    defer cells.deinit(gpa);
    for (rects) |r| try appendEdges(gpa, &cells, r);
    sortDedup(&cells.xs);
    sortDedup(&cells.ys);
    var count: u64 = 0;
    try mark(gpa, &cells, rects, &count);
    const nx = cells.nx();
    const ny = cells.ny();
    var least: Dbu = std.math.maxInt(Dbu);
    for (0..ny) |j| least = @min(least, shortestRun(cells.state.items[j * nx ..], 1, cells.xs.items));
    for (0..nx) |i| least = @min(least, shortestRun(cells.state.items[i..], nx, cells.ys.items));
    assert(least > 0 and least < std.math.maxInt(Dbu));
    return least;
}

/// The cells of the region `rects` (disjoint, edge-connected; with
/// `slopes`, one per rectangle, trapezoids of those boxes, else all flat)
/// with contacts `contacts`, contact `k` terminal `contact_terminal[k]` of
/// `0..terminals`, into `out` (cleared). A cell two contacts cover goes to
/// the lower terminal. A terminal whose contacts cover no cell inside the
/// region takes the cells its contacts touch, or, when every such cell is
/// already a terminal's, is aliased to the lowest of those.
pub fn buildInto(gpa: Allocator, rects: []const Bbox, slopes: []const Slopes, contacts: []const Bbox, contact_terminal: []const u32, terminals: u32, spacing: Spacing, lines: Lines, out: *Cells, cell_count: *u64) Error!void {
    assert(rects.len > 0 and contacts.len == contact_terminal.len);
    assert(slopes.len == 0 or slopes.len == rects.len);
    var extent = Bbox.empty;
    for (rects) |r| extent = extent.merge(r);
    out.xs.clearRetainingCapacity();
    out.ys.clearRetainingCapacity();
    out.open_x.clearRetainingCapacity();
    out.open_y.clearRetainingCapacity();
    for (rects) |r| try appendEdges(gpa, out, r);
    if (slopes.len > 0) for (rects, slopes) |r, sl| {
        const t: Trap = .of(r, sl);
        try out.ys.appendSlice(gpa, &.{ t.bl, t.br, t.tl, t.tr });
    };
    for (contacts) |c| if (c.intersection(extent)) |clip| try appendEdges(gpa, out, clip);
    sortDedup(&out.xs);
    sortDedup(&out.ys);
    assert(spacing.pitch > 0 and spacing.zone > 0);
    try gradeInto(gpa, &out.xs, spacing);
    try gradeInto(gpa, &out.ys, spacing);
    if (lines == .halved) {
        try halveInto(gpa, &out.xs);
        try halveInto(gpa, &out.ys);
    }
    if (slopes.len == 0) try mark(gpa, out, rects, cell_count) else try markCut(gpa, out, rects, slopes, cell_count);
    try out.alias.resize(gpa, terminals);
    for (out.alias.items, 0..) |*a, t| a.* = @intCast(t);
    for (contacts, contact_terminal) |c, t| {
        assert(t < terminals);
        const box = c.intersection(extent) orelse continue;
        if (box.width() == 0 or box.height() == 0) continue;
        const ix = span(out.xs.items, box.xlo, box.xhi);
        const iy = span(out.ys.items, box.ylo, box.yhi);
        for (iy[0]..iy[1]) |j| for (ix[0]..ix[1]) |i| {
            const s = &out.state.items[j * out.nx() + i];
            if (s.* != outside) s.* = @min(s.*, t);
        };
    }
    try claimOrphans(gpa, out, contacts, contact_terminal, terminals);
}

// ---- private ----

fn appendEdges(gpa: Allocator, out: *Cells, b: Bbox) Allocator.Error!void {
    try out.xs.appendSlice(gpa, &.{ b.xlo, b.xhi });
    try out.ys.appendSlice(gpa, &.{ b.ylo, b.yhi });
}

fn sortDedup(list: *std.ArrayList(Dbu)) void {
    std.mem.sortUnstable(Dbu, list.items, {}, std.sort.asc(Dbu));
    var kept: usize = 0;
    for (list.items) |v| if (kept == 0 or list.items[kept - 1] != v) {
        list.items[kept] = v;
        kept += 1;
    };
    list.shrinkRetainingCapacity(kept);
}

/// Adds, inside every interval of `lines`: when it is no longer than two
/// zones, the points cutting it into equal pieces of at most the pitch;
/// else points at the pitch through the zone in from each end, then
/// spaced 3/2 wider each time while they stay short of the middle.
fn gradeInto(gpa: Allocator, lines: *std.ArrayList(Dbu), spacing: Spacing) Error!void {
    const pitch = spacing.pitch;
    const base = lines.items.len;
    for (0..base - 1) |k| {
        const a = lines.items[k];
        const b = lines.items[k + 1];
        if (b - a <= 2 * spacing.zone) {
            const pieces = @divTrunc(b - a + pitch - 1, pitch);
            if (pieces > max_cells) return error.TooManyCells;
            for (1..@intCast(pieces)) |i| try lines.append(gpa, a + @divTrunc((b - a) * @as(Dbu, @intCast(i)), pieces));
            continue;
        }
        var step = pitch;
        var t = pitch;
        // Each pass grows `t` by at least `pitch`, so at most `(b - a) / pitch` passes.
        while (2 * t < b - a) {
            try lines.appendSlice(gpa, &.{ a + t, b - t });
            if (t >= spacing.zone) step += @max(@divTrunc(step, 2), 1);
            t += step;
        }
        if (lines.items.len > max_cells) return error.TooManyCells;
    }
    sortDedup(lines);
}

/// Adds the midpoint of every interval of `lines` two or more long.
fn halveInto(gpa: Allocator, lines: *std.ArrayList(Dbu)) Allocator.Error!void {
    const base = lines.items.len;
    for (0..base - 1) |k| {
        const a = lines.items[k];
        const b = lines.items[k + 1];
        if (b - a >= 2) try lines.append(gpa, a + @divTrunc(b - a, 2));
    }
    sortDedup(lines);
}

/// Sets each cell `outside` or `free` from the rectangles over the current
/// lines (every rectangle edge is a line, so a cell is wholly in or out).
fn mark(gpa: Allocator, out: *Cells, rects: []const Bbox, cell_count: *u64) Error!void {
    const total = @as(u64, out.xs.items.len - 1) * (out.ys.items.len - 1);
    cell_count.* = total;
    if (total > max_cells) return error.TooManyCells;
    try out.state.resize(gpa, @intCast(total));
    @memset(out.state.items, outside);
    for (rects) |r| {
        const ix = span(out.xs.items, r.xlo, r.xhi);
        const iy = span(out.ys.items, r.ylo, r.yhi);
        assert(ix[1] > ix[0] and iy[1] > iy[0]);
        for (iy[0]..iy[1]) |j| @memset(out.state.items[j * out.nx() + ix[0] ..][0 .. ix[1] - ix[0]], free);
    }
}

/// Sets each cell of a slanted region `outside` or `free` (free when it
/// shares area with a trapezoid) and every face's aperture: across an
/// east face, the part of it with the region on both sides; across a
/// north face, the part with the region strictly above and below.
fn markCut(gpa: Allocator, out: *Cells, rects: []const Bbox, slopes: []const Slopes, cell_count: *u64) Error!void {
    try mark(gpa, out, rects, cell_count);
    const nx = out.nx();
    const ny = out.ny();
    const xs = out.xs.items;
    const ys = out.ys.items;
    @memset(out.state.items, outside);
    for (rects, slopes) |r, sl| {
        const t: Trap = .of(r, sl);
        const ix = span(xs, r.xlo, r.xhi);
        const iy = span(ys, r.ylo, r.yhi);
        for (iy[0]..iy[1]) |j| for (ix[0]..ix[1]) |i| {
            const cell: Trap = .of(.{ .xlo = xs[i], .ylo = ys[j], .xhi = xs[i + 1], .yhi = ys[j + 1] }, .flat);
            if (trapezoid.overlapArea(t, cell) > 0.0) out.state.items[j * nx + i] = free;
        };
    }
    try out.open_x.resize(gpa, nx * ny);
    try out.open_y.resize(gpa, nx * ny);
    @memset(out.open_x.items, 0.0);
    @memset(out.open_y.items, 0.0);
    var below: std.ArrayList([2]Dbu) = .empty;
    defer below.deinit(gpa);
    var above: std.ArrayList([2]Dbu) = .empty;
    defer above.deinit(gpa);
    var both: std.ArrayList([2]Dbu) = .empty;
    defer both.deinit(gpa);
    // East faces: the cross-sections just left and just right of each line.
    for (1..nx) |i| {
        try crossInto(gpa, rects, slopes, xs[i], .left, &below);
        try crossInto(gpa, rects, slopes, xs[i], .right, &above);
        try intersectInto(gpa, below.items, above.items, &both);
        for (0..ny) |j| out.open_x.items[j * nx + i - 1] = covered(both.items, ys[j], ys[j + 1]) / @as(f64, @floatFromInt(ys[j + 1] - ys[j]));
    }
    // North faces: where each line runs strictly inside a trapezoid.
    for (1..ny) |j| {
        both.clearRetainingCapacity();
        for (rects, slopes) |r, sl| if (insideAlong(.of(r, sl), ys[j])) |run| try both.append(gpa, run);
        std.mem.sortUnstable([2]Dbu, both.items, {}, startLess);
        for (0..nx) |i| out.open_y.items[(j - 1) * nx + i] = covered(both.items, xs[i], xs[i + 1]) / @as(f64, @floatFromInt(xs[i + 1] - xs[i]));
    }
}

/// The region's cross-section at `x` from the trapezoids just to one side
/// of it, ascending, into `out` (cleared).
fn crossInto(gpa: Allocator, rects: []const Bbox, slopes: []const Slopes, x: Dbu, side: enum { left, right }, out: *std.ArrayList([2]Dbu)) Allocator.Error!void {
    out.clearRetainingCapacity();
    for (rects, slopes) |r, sl| {
        const hit = if (side == .left) r.xlo < x and x <= r.xhi else r.xlo <= x and x < r.xhi;
        if (!hit) continue;
        const t: Trap = .of(r, sl);
        const bottom = t.bl + @as(Dbu, sl.bottom) * (x - t.xlo);
        const top = t.tl + @as(Dbu, sl.top) * (x - t.xlo);
        if (top > bottom) try out.append(gpa, .{ bottom, top });
    }
    std.mem.sortUnstable([2]Dbu, out.items, {}, startLess);
}

/// The common part of two ascending lists of disjoint intervals, into `out`.
fn intersectInto(gpa: Allocator, a: []const [2]Dbu, b: []const [2]Dbu, out: *std.ArrayList([2]Dbu)) Allocator.Error!void {
    out.clearRetainingCapacity();
    var i: usize = 0;
    var j: usize = 0;
    while (i < a.len and j < b.len) {
        const lo = @max(a[i][0], b[j][0]);
        const hi = @min(a[i][1], b[j][1]);
        if (hi > lo) try out.append(gpa, .{ lo, hi });
        if (a[i][1] <= b[j][1]) i += 1 else j += 1;
    }
}

/// The length of `lo..hi` an ascending list of disjoint intervals covers.
fn covered(list: []const [2]Dbu, lo: Dbu, hi: Dbu) f64 {
    var sum: Dbu = 0;
    for (list) |iv| sum += @max(@min(iv[1], hi) - @max(iv[0], lo), 0);
    assert(sum <= hi - lo);
    return @floatFromInt(sum);
}

/// The abscissae where the line at `y` runs strictly inside `t`: below
/// its top and above its bottom, each side linear with slope -1, 0 or +1.
fn insideAlong(t: Trap, y: Dbu) ?[2]Dbu {
    var lo = t.xlo;
    var hi = t.xhi;
    for ([2]struct { y0: Dbu, s: Dbu, above: bool }{
        .{ .y0 = t.bl, .s = std.math.sign(t.br - t.bl), .above = true },
        .{ .y0 = t.tl, .s = std.math.sign(t.tr - t.tl), .above = false },
    }) |f| {
        // `y` above the bottom (below the top) where `f.y0 + f.s (x - xlo)` is below (above) it.
        const gap = if (f.above) y - f.y0 else f.y0 - y;
        const s = if (f.above) f.s else -f.s;
        switch (std.math.sign(s)) {
            0 => if (gap <= 0) return null,
            1 => hi = @min(hi, t.xlo + gap),
            else => lo = @max(lo, t.xlo - gap),
        }
    }
    return if (hi > lo) .{ lo, hi } else null;
}

fn startLess(_: void, a: [2]Dbu, b: [2]Dbu) bool {
    return a[0] < b[0];
}

/// The cell range `[lo index, hi index)` between two lines.
fn span(lines: []const Dbu, lo: Dbu, hi: Dbu) [2]usize {
    const a = std.sort.lowerBound(Dbu, lines, lo, orderDbu);
    const b = std.sort.lowerBound(Dbu, lines, hi, orderDbu);
    assert(a < lines.len and lines[a] == lo and b < lines.len and lines[b] == hi);
    return .{ a, b };
}

fn orderDbu(a: Dbu, b: Dbu) std.math.Order {
    return std.math.order(a, b);
}

/// The shortest maximal run of inside cells along a row (`stride` 1) or a
/// column (`stride` nx) of `state`, measured on `lines`; max for none.
fn shortestRun(state: []const u32, stride: usize, lines: []const Dbu) Dbu {
    var least: Dbu = std.math.maxInt(Dbu);
    var start: ?usize = null;
    for (0..lines.len) |k| {
        const inside = k + 1 < lines.len and state[k * stride] != outside;
        if (inside and start == null) start = k;
        if (!inside) if (start) |first| {
            least = @min(least, lines[k] - lines[first]);
            start = null;
        };
    }
    return least;
}

/// Gives each terminal that owns no cell another's node when a contact of
/// it covers that terminal's cells (the lowest such), else the free cells
/// its contacts touch.
fn claimOrphans(gpa: Allocator, out: *Cells, contacts: []const Bbox, contact_terminal: []const u32, terminals: u32) Allocator.Error!void {
    const owns = try gpa.alloc(bool, terminals);
    defer gpa.free(owns);
    @memset(owns, false);
    for (out.state.items) |s| if (s < terminals) {
        owns[s] = true;
    };
    for (0..terminals) |t| {
        if (owns[t]) continue;
        var owner: u32 = outside;
        for (contacts, contact_terminal) |c, ct| if (ct == t) {
            owner = @min(owner, meet(out, c, .covered, @intCast(t)));
        };
        if (owner == outside) for (contacts, contact_terminal) |c, ct| if (ct == t) {
            owner = @min(owner, meet(out, c, .touched, @intCast(t)));
        };
        // A contact the landing rule found touches the region, so it
        // reaches at least one cell inside it.
        assert(owner != outside);
        out.alias.items[t] = owner;
    }
}

/// Over the cells inside the region that `c` covers (a shared area) or
/// touches (a shared point): the lowest terminal owning one, or, touched,
/// `t` once every free one is claimed for `t`; `outside` for none.
fn meet(out: *Cells, c: Bbox, how: Meet, t: u32) u32 {
    var owner: u32 = outside;
    var claimed = false;
    for (0..out.ny()) |j| {
        const ys = out.ys.items[j .. j + 2];
        if (!crosses(ys[0], ys[1], c.ylo, c.yhi, how)) continue;
        for (0..out.nx()) |i| {
            const xs = out.xs.items[i .. i + 2];
            if (!crosses(xs[0], xs[1], c.xlo, c.xhi, how)) continue;
            const s = &out.state.items[j * out.nx() + i];
            if (s.* == free and how == .touched) {
                s.* = t;
                claimed = true;
            } else if (s.* != outside and s.* != free and s.* != t) owner = @min(owner, s.*);
        }
    }
    return if (claimed) t else owner;
}

/// Whether the interval `a..b` meets `lo..hi` as `how` asks.
fn crosses(a: Dbu, b: Dbu, lo: Dbu, hi: Dbu, how: Meet) bool {
    return switch (how) {
        .covered => a < hi and b > lo,
        .touched => a <= hi and b >= lo,
    };
}

// ---- tests ----

test "an L's narrowest run is its arm width, not a thin slab" {
    // Oracle: definition. An L of a 2-wide horizontal arm and a 3-wide
    // vertical one, drawn with a 1-wide sliver slab at x 9..10: its
    // narrowest run across is 2, the horizontal arm's height.
    const gpa = std.testing.allocator;
    const rects = [_]Bbox{ .{ .xlo = 0, .ylo = 0, .xhi = 9, .yhi = 2 }, .{ .xlo = 9, .ylo = 0, .xhi = 10, .yhi = 2 }, .{ .xlo = 10, .ylo = 0, .xhi = 13, .yhi = 12 } };
    try std.testing.expectEqual(2, try narrowest(gpa, &rects));
}

test "a contact inside another's is one node with it" {
    // Oracle: definition. On a 10 x 2 bar, terminal 0's contact covers
    // x 0..4 and terminal 1's x 1..2 inside it: every cell terminal 1
    // covers is terminal 0's, so 1 is aliased to 0; terminal 2, a
    // zero-width contact on the bar's right edge, takes the cells there.
    const gpa = std.testing.allocator;
    var cells: Cells = .{};
    defer cells.deinit(gpa);
    var count: u64 = 0;
    const bar: Bbox = .{ .xlo = 0, .ylo = 0, .xhi = 10, .yhi = 2 };
    const contacts = [_]Bbox{ .{ .xlo = 0, .ylo = 0, .xhi = 4, .yhi = 2 }, .{ .xlo = 1, .ylo = 0, .xhi = 2, .yhi = 2 }, .{ .xlo = 10, .ylo = 0, .xhi = 10, .yhi = 2 } };
    try buildInto(gpa, &.{bar}, &.{}, &contacts, &.{ 0, 1, 2 }, 3, .{ .pitch = 1, .zone = 1 }, .graded, &cells, &count);
    try std.testing.expectEqualSlices(u32, &.{ 0, 0, 2 }, cells.alias.items);
    try std.testing.expectEqual(2, cells.at(cells.nx() - 1, 0));
    try std.testing.expectEqual(0, cells.at(0, 0));
}
