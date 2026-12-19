//! Critical area for opens and for shorts between nets, averaged over a
//! defect-size distribution (catalog DRC-112, report D47). In: one
//! rectilinear layer as merged figures (rectangles, CSR by figure), each
//! figure's net, the fault, and the size range `[x0, xM]`. Out: the mean
//! critical area per net or for the design, and one violation per group
//! above its limit (as an area, or as a probability of failure through a
//! stated defect density).
//!
//! A defect is a square of side `x` (half-side `x / 2`, the size
//! `critical.zig` calls its radius doubled). It causes a short when it
//! overlaps, with positive area, figures of two different nets; it causes
//! an open when the figure it lands on, minus the square, falls into more
//! pieces than before (a wire cut across). The critical area `A(x)` is the
//! area of the defect centres that cause the fault; a design's is the union
//! over every figure (one defect counts once), a net's the union over the
//! defects that touch it (shorts) or cut one of its figures (opens). Two
//! parallel wires of length `L` a space `s` apart give `A(x) = (L + x)(x -
//! s)` for `x > s`; one wire of width `w` gives `A(x) = (L - x)(x - w)` for
//! `w < x < L`.
//!
//! The mean is Stapper's average critical area over the size density
//! `f(x) = K / x³` on `[x0, xM]`, `K = 2 / (x0⁻² - xM⁻²)`: `Ā = ∫ A(x)
//! f(x) dx`. It is exact up to floating-point rounding, not sampled:
//! every edge of the fault region is a figure coordinate plus or minus
//! `x / 2`, so its structure changes only where two such edges cross, at
//! sizes `x = u - v` for two coordinates `u > v` of the same axis; between
//! consecutive such sizes `A` is a quadratic, read exactly at its two ends
//! and its middle (in quarter grid units, where every one of those sizes is
//! whole), and integrated against `f` by 8-point Gauss-Legendre on pieces
//! no wider than a ratio of 1.25 (relative error under 1e-12). The
//! probability of failure is Poisson's, `1 - exp(-Ā / per_defect)`.
//!
//! Cites: C. H. Stapper, "Modeling of integrated circuit defect
//! sensitivities", IBM J. Res. Develop. 27(6), 1983 (the `1/x³` density,
//! the average critical area, the Poisson yield). New in GPurify: no Rust
//! original.
//!
//! Contents:
//! - `pub const Figures = struct { rects, start, net }`, `pub const Group = union(enum) { all, net }`
//! - `pub fn defectArea(c: *const Ctx, r: DefectArea) Error!Verdict`
//! - `pub fn areaAt(gpa: Allocator, figs: Figures, fault: Fault, group: Group, size: Dbu) Allocator.Error!f64`
//! - `pub fn meanArea(gpa: Allocator, figs: Figures, fault: Fault, group: Group, sizes: [2]Dbu) Allocator.Error!f64`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Dbu = geom.Dbu;
const DbuArea = geom.DbuArea;
const Bbox = geom.Bbox;
const PolyId = geom.PolyId;
const report = @import("../../report.zig");
const Verdict = report.Verdict;
const Measurement = report.Measurement;
const rects = @import("../../rects.zig");
const rows = @import("../rows.zig");
const Fault = rows.Fault;
const scratch = @import("../scratch.zig");
const Ctx = scratch.Ctx;
const Error = scratch.Error;
const spacing_net = @import("../spacing/net.zig");
const no_net = @import("../../proximity/root.zig").no_net;

/// A layer's merged figures as disjoint rectangles, CSR by figure
/// (`rects[start[f]..start[f + 1]]`), and each figure's net. Invariant:
/// `start.len == net.len + 1`, `start` rising from 0 to `rects.len`.
pub const Figures = struct { rects: []const Bbox, start: []const u32, net: []const u32 };

/// Which defects a value counts: every one, or those that touch one net.
pub const Group = union(enum) { all, net: u32 };

/// What a group's fault region is built from, and every coordinate of the
/// rectangles it reads, sorted, without repeats.
const Elements = struct {
    /// Shorts: pairs of rectangles on different nets within reach.
    pairs: std.ArrayList([2]u32) = .empty,
    /// Opens: the figures of the group.
    figures: std.ArrayList(u32) = .empty,
    xs: std.ArrayList(Dbu) = .empty,
    ys: std.ArrayList(Dbu) = .empty,

    fn deinit(e: *Elements, gpa: Allocator) void {
        e.pairs.deinit(gpa);
        e.figures.deinit(gpa);
        e.xs.deinit(gpa);
        e.ys.deinit(gpa);
    }
};

/// The rule (module doc): per net or for the design, the mean critical
/// area or the probability of failure, one violation per group above the
/// limit, at the centre of its figures' box, naming the net's lowest drawn
/// shape (none for the design). Refused when the layer does not validate
/// as rectilinear, or when the rule needs nets (shorts, or `per: net`) and
/// the run has none or a figure is on none. `examined` counts figures.
pub fn defectArea(c: *const Ctx, r: rows.DefectArea) Error!Verdict {
    assert(r.size_min > 0);
    assert(r.size_min < r.size_max);
    const gpa = c.gpa;
    const s = c.s;
    if (!try scratch.mergedOwners(c, r.layer)) return report.refused;
    try geom.rects.decomposeInto(gpa, &s.p.layer_out, &s.rects, &s.rect_start);
    const n_figs: u32 = @intCast(s.owners.items.len);
    assert(s.rect_start.items.len == n_figs + 1);
    const net = try gpa.alloc(u32, n_figs);
    defer gpa.free(net);
    const nets_needed = r.fault == .shorts or r.per == .net;
    if (nets_needed) {
        const poly_net = c.poly_net orelse return report.refused;
        var row_nets: std.ArrayList(u32) = .empty;
        defer row_nets.deinit(gpa);
        if (!try spacing_net.rowNetsInto(c, poly_net, r.layer, &row_nets)) return report.refused;
        const first = c.store.polysOnLayer(r.layer).start;
        for (net, s.owners.items) |*n, owner| {
            n.* = row_nets.items[@backingInt(owner) - first];
            if (n.* == no_net) return report.refused;
        }
    } else for (net, 0..) |*n, f| {
        n.* = @intCast(f);
    }
    const figs: Figures = .{ .rects = s.rects.items, .start = s.rect_start.items, .net = net };
    // The groups, in fixed order: the design, or every net ascending.
    var groups: std.ArrayList(Group) = .empty;
    defer groups.deinit(gpa);
    if (r.per == .design) try groups.append(gpa, .all) else {
        const sorted = try gpa.dupe(u32, net);
        defer gpa.free(sorted);
        std.mem.sortUnstable(u32, sorted, {}, std.sort.asc(u32));
        for (sorted, 0..) |n, k| if (k == 0 or sorted[k - 1] != n) try groups.append(gpa, .{ .net = n });
    }
    for (groups.items) |group| {
        const mean = try meanArea(gpa, figs, r.fault, group, .{ r.size_min, r.size_max });
        const measured: Measurement, const limit: Measurement = switch (r.measure) {
            .area => .{ .area(@intFromFloat(@floor(mean))), .area(r.limit_area) },
            .failure => .{ .ratio(1 - @exp(-mean / toF64(r.per_defect))), .ratio(r.limit_failure) },
        };
        const over = switch (r.measure) {
            .area => mean > toF64(r.limit_area),
            .failure => measured.violates(limit, .maximum),
        };
        if (!over) continue;
        var extent = Bbox.empty;
        var shape = report.no_shape;
        for (0..n_figs) |f| {
            if (!inGroup(group, net[f])) continue;
            for (figs.rects[figs.start[f]..figs.start[f + 1]]) |b| extent = extent.merge(b);
            if (group == .net and (shape == report.no_shape or @backingInt(s.owners.items[f]) < @backingInt(shape))) shape = s.owners.items[f];
        }
        try c.findingBox(r.layer, extent, measured, limit, shape);
    }
    return scratch.ran(n_figs);
}

/// The critical area `A(size)` of `group`, in square grid units: the
/// union of the defect centres that cause `fault` (module doc). Asserts a
/// positive size.
pub fn areaAt(gpa: Allocator, figs: Figures, fault: Fault, group: Group, size: Dbu) Allocator.Error!f64 {
    assert(size > 0);
    assert(figs.start.len == figs.net.len + 1);
    var e = try elementsOf(gpa, figs, fault, group, size);
    defer e.deinit(gpa);
    var pieces: std.ArrayList(Bbox) = .empty;
    defer pieces.deinit(gpa);
    // Quarter grid units: the half-side `size / 2` is `2 size` quarters.
    return toF64(try areaQuarter(gpa, figs, fault, &e, 2 * size, &pieces)) / 16;
}

/// Stapper's mean critical area of `group` over `f(x) = K / x³` on
/// `sizes = [x0, xM]`, in square grid units (module doc). Asserts `0 < x0
/// < xM`. Cost: three union areas per size at which two coordinates of one
/// axis lie that far apart, at most `2 (xM - x0) + 1` of them.
// ponytail: every evaluation is a union over the whole group; group the
// figures into clusters out of each other's reach at `xM` if a dense
// layout makes this slow.
pub fn meanArea(gpa: Allocator, figs: Figures, fault: Fault, group: Group, sizes: [2]Dbu) Allocator.Error!f64 {
    const x0 = sizes[0];
    const xm = sizes[1];
    assert(x0 > 0);
    assert(x0 < xm);
    var e = try elementsOf(gpa, figs, fault, group, xm);
    defer e.deinit(gpa);
    // Every size strictly inside `(x0, xM)` where the region may change.
    const span: usize = @intCast(xm - x0 - 1);
    var marks = try std.DynamicBitSetUnmanaged.initEmpty(gpa, span);
    defer marks.deinit(gpa);
    for ([2][]const Dbu{ e.xs.items, e.ys.items }) |coords| for (coords, 0..) |u, i| {
        // `coords` is sorted: walk down from `u` while the gap stays below `xM`.
        var k = i;
        while (k > 0) {
            k -= 1;
            const d = u - coords[k];
            if (d >= xm) break;
            if (d > x0) marks.set(@intCast(d - x0 - 1));
        }
    };
    var pieces: std.ArrayList(Bbox) = .empty;
    defer pieces.deinit(gpa);
    const k_norm = 2.0 / (1.0 / (toF64(x0) * toF64(x0)) - 1.0 / (toF64(xm) * toF64(xm)));
    var mean: f64 = 0;
    var lo = x0;
    var a_lo = try areaQuarter(gpa, figs, fault, &e, 2 * lo, &pieces);
    var it = marks.iterator(.{});
    var pieces_done: usize = 0;
    while (true) {
        const hi: Dbu = if (it.next()) |bit| x0 + 1 + @as(Dbu, @intCast(bit)) else xm;
        // Quarter units: `2 x` at a size, `x_lo + x_hi` at the middle.
        const a_mid = try areaQuarter(gpa, figs, fault, &e, lo + hi, &pieces);
        const a_hi = try areaQuarter(gpa, figs, fault, &e, 2 * hi, &pieces);
        mean += integrate(toF64(lo), toF64(hi), .{ toF64(a_lo), toF64(a_mid), toF64(a_hi) }) * k_norm / 16;
        pieces_done += 1;
        assert(pieces_done <= span + 1);
        if (hi == xm) break;
        lo = hi;
        a_lo = a_hi;
    }
    assert(mean >= 0);
    return mean;
}

// ---- private ----

fn toF64(v: i128) f64 {
    return @floatFromInt(v);
}

fn inGroup(group: Group, net: u32) bool {
    return switch (group) {
        .all => true,
        .net => |n| n == net,
    };
}

/// The group's elements for sizes up to `reach`: for shorts, every pair of
/// rectangles on different nets, one of them the group's, less than
/// `reach` apart on both axes; for opens, the group's figures.
// ponytail: pairs by a sort on `xlo` and a scan; a grid index if a large
// layer makes this slow.
fn elementsOf(gpa: Allocator, figs: Figures, fault: Fault, group: Group, reach: Dbu) Allocator.Error!Elements {
    var e: Elements = .{};
    errdefer e.deinit(gpa);
    switch (fault) {
        .opens => for (figs.net, 0..) |n, f| if (inGroup(group, n)) {
            try e.figures.append(gpa, @intCast(f));
            for (figs.rects[figs.start[f]..figs.start[f + 1]]) |b| try addCoords(gpa, &e, b);
        },
        .shorts => {
            const owner = try gpa.alloc(u32, figs.rects.len);
            defer gpa.free(owner);
            for (0..figs.net.len) |f| @memset(owner[figs.start[f]..figs.start[f + 1]], figs.net[f]);
            const order = try gpa.alloc(u32, figs.rects.len);
            defer gpa.free(order);
            for (order, 0..) |*o, i| o.* = @intCast(i);
            std.mem.sortUnstable(u32, order, figs.rects, lessXlo);
            for (order, 0..) |i, at| for (order[at + 1 ..]) |j| {
                const a = figs.rects[i];
                const b = figs.rects[j];
                if (b.xlo - a.xhi >= reach) break;
                if (owner[i] == owner[j]) continue;
                if (!inGroup(group, owner[i]) and !inGroup(group, owner[j])) continue;
                if (@max(a.ylo, b.ylo) - @min(a.yhi, b.yhi) >= reach) continue;
                try e.pairs.append(gpa, .{ @min(i, j), @max(i, j) });
                try addCoords(gpa, &e, a);
                try addCoords(gpa, &e, b);
            };
            // Fixed order, whatever the sort did with ties.
            std.mem.sortUnstable([2]u32, e.pairs.items, {}, lessPair);
        },
    }
    for ([2]*std.ArrayList(Dbu){ &e.xs, &e.ys }) |list| {
        std.mem.sortUnstable(Dbu, list.items, {}, std.sort.asc(Dbu));
        var w: usize = 0;
        for (list.items) |v| if (w == 0 or list.items[w - 1] != v) {
            list.items[w] = v;
            w += 1;
        };
        list.shrinkRetainingCapacity(w);
    }
    return e;
}

fn addCoords(gpa: Allocator, e: *Elements, b: Bbox) Allocator.Error!void {
    try e.xs.appendSlice(gpa, &.{ b.xlo, b.xhi });
    try e.ys.appendSlice(gpa, &.{ b.ylo, b.yhi });
}

fn lessXlo(r: []const Bbox, a: u32, b: u32) bool {
    return r[a].xlo < r[b].xlo or (r[a].xlo == r[b].xlo and a < b);
}

fn lessPair(_: void, a: [2]u32, b: [2]u32) bool {
    return a[0] < b[0] or (a[0] == b[0] and a[1] < b[1]);
}

/// The fault region's area for a half-side of `q` quarter grid units, in
/// sixteenths of a square grid unit (coordinates scaled by 4).
fn areaQuarter(gpa: Allocator, figs: Figures, fault: Fault, e: *const Elements, q: Dbu, pieces: *std.ArrayList(Bbox)) Allocator.Error!DbuArea {
    assert(q > 0);
    pieces.clearRetainingCapacity();
    switch (fault) {
        .shorts => for (e.pairs.items) |p| {
            const a = grown(scaled(figs.rects[p[0]], 4), q);
            const b = grown(scaled(figs.rects[p[1]], 4), q);
            if (positive(a.intersection(b))) |both| try pieces.append(gpa, both);
        },
        .opens => for (e.figures.items) |f| try openCellsInto(gpa, figs.rects[figs.start[f]..figs.start[f + 1]], q, pieces),
    }
    return unionArea(gpa, pieces.items);
}

fn scaled(b: Bbox, k: i64) Bbox {
    return .{ .xlo = b.xlo * k, .ylo = b.ylo * k, .xhi = b.xhi * k, .yhi = b.yhi * k };
}

fn grown(b: Bbox, by: i64) Bbox {
    return .{ .xlo = b.xlo - by, .ylo = b.ylo - by, .xhi = b.xhi + by, .yhi = b.yhi + by };
}

fn positive(b: ?Bbox) ?Bbox {
    const box = b orelse return null;
    return if (box.xlo < box.xhi and box.ylo < box.yhi) box else null;
}

/// The centres (quarter units) where a square of half-side `q` quarters
/// cuts the figure `own` (grid units) into more pieces: the cells between
/// consecutive values of `coordinate ± q` on each axis, each judged at its
/// middle, where the square's sides sit strictly between the figure's
/// coordinates so the cut is the same over the whole cell.
fn openCellsInto(gpa: Allocator, own: []const Bbox, q: Dbu, out: *std.ArrayList(Bbox)) Allocator.Error!void {
    var ex: std.ArrayList(Dbu) = .empty;
    defer ex.deinit(gpa);
    var ey: std.ArrayList(Dbu) = .empty;
    defer ey.deinit(gpa);
    for (own) |b| for ([2]Dbu{ -q, q }) |d| {
        try ex.appendSlice(gpa, &.{ 4 * b.xlo + d, 4 * b.xhi + d });
        try ey.appendSlice(gpa, &.{ 4 * b.ylo + d, 4 * b.yhi + d });
    };
    for ([2]*std.ArrayList(Dbu){ &ex, &ey }) |list| std.mem.sortUnstable(Dbu, list.items, {}, std.sort.asc(Dbu));
    // Eighth units from here: the figure doubled again, the square at a
    // cell's middle.
    const body = try gpa.alloc(Bbox, own.len);
    defer gpa.free(body);
    for (body, own) |*b, o| b.* = scaled(o, 8);
    var parts: std.ArrayList(Bbox) = .empty;
    defer parts.deinit(gpa);
    const whole = try components(gpa, body);
    for (0..ex.items.len -| 1) |i| for (0..ey.items.len -| 1) |j| {
        if (ex.items[i] == ex.items[i + 1] or ey.items[j] == ey.items[j + 1]) continue;
        const cx = ex.items[i] + ex.items[i + 1];
        const cy = ey.items[j] + ey.items[j + 1];
        const square: Bbox = .{ .xlo = cx - 2 * q, .ylo = cy - 2 * q, .xhi = cx + 2 * q, .yhi = cy + 2 * q };
        parts.clearRetainingCapacity();
        var hit = false;
        for (body) |b| {
            if (positive(b.intersection(square)) == null) {
                try parts.append(gpa, b);
                continue;
            }
            hit = true;
            try remainderInto(gpa, b, square, &parts);
        }
        if (!hit or try components(gpa, parts.items) <= whole) continue;
        try out.append(gpa, .{ .xlo = ex.items[i], .ylo = ey.items[j], .xhi = ex.items[i + 1], .yhi = ey.items[j + 1] });
    };
}

/// `b` minus `square`, which overlaps it, as up to four boxes: the full
/// strips left and right of the square, the strips below and above it.
fn remainderInto(gpa: Allocator, b: Bbox, square: Bbox, out: *std.ArrayList(Bbox)) Allocator.Error!void {
    const xlo = @max(b.xlo, square.xlo);
    const xhi = @min(b.xhi, square.xhi);
    if (square.xlo > b.xlo) try out.append(gpa, .{ .xlo = b.xlo, .ylo = b.ylo, .xhi = square.xlo, .yhi = b.yhi });
    if (square.xhi < b.xhi) try out.append(gpa, .{ .xlo = square.xhi, .ylo = b.ylo, .xhi = b.xhi, .yhi = b.yhi });
    if (square.ylo > b.ylo) try out.append(gpa, .{ .xlo = xlo, .ylo = b.ylo, .xhi = xhi, .yhi = square.ylo });
    if (square.yhi < b.yhi) try out.append(gpa, .{ .xlo = xlo, .ylo = square.yhi, .xhi = xhi, .yhi = b.yhi });
}

/// How many pieces disjoint boxes make, two joined when they share a side
/// of positive length.
// ponytail: every pair, O(boxes²); fine for a figure's own rectangles.
fn components(gpa: Allocator, boxes: []const Bbox) Allocator.Error!u32 {
    const parent = try gpa.alloc(u32, boxes.len);
    defer gpa.free(parent);
    for (parent, 0..) |*p, i| p.* = @intCast(i);
    var count: u32 = @intCast(boxes.len);
    for (boxes, 0..) |a, i| for (boxes[i + 1 ..], i + 1..) |b, j| {
        const side_x = (a.xhi == b.xlo or b.xhi == a.xlo) and @min(a.yhi, b.yhi) > @max(a.ylo, b.ylo);
        const side_y = (a.yhi == b.ylo or b.yhi == a.ylo) and @min(a.xhi, b.xhi) > @max(a.xlo, b.xlo);
        if (!side_x and !side_y) continue;
        const ri = root(parent, @intCast(i));
        const rj = root(parent, @intCast(j));
        if (ri == rj) continue;
        parent[@max(ri, rj)] = @min(ri, rj);
        count -= 1;
    };
    assert(count <= boxes.len);
    return count;
}

fn root(parent: []u32, i: u32) u32 {
    var at = i;
    var steps: usize = 0;
    while (parent[at] != at) : (steps += 1) {
        assert(steps < parent.len);
        parent[at] = parent[parent[at]];
        at = parent[at];
    }
    return at;
}

/// The area the union of `boxes` covers, by vertical slabs between
/// consecutive x coordinates.
// ponytail: O(xs · boxes · log boxes); a segment tree over y if many
// pieces make this slow.
fn unionArea(gpa: Allocator, boxes: []const Bbox) Allocator.Error!DbuArea {
    if (boxes.len == 0) return 0;
    const xs = try gpa.alloc(Dbu, 2 * boxes.len);
    defer gpa.free(xs);
    for (boxes, 0..) |b, i| {
        xs[2 * i] = b.xlo;
        xs[2 * i + 1] = b.xhi;
    }
    std.mem.sortUnstable(Dbu, xs, {}, std.sort.asc(Dbu));
    var spans: std.ArrayList([2]Dbu) = .empty;
    defer spans.deinit(gpa);
    var total: DbuArea = 0;
    for (xs[0 .. xs.len - 1], xs[1..]) |x0, x1| {
        if (x0 == x1) continue;
        spans.clearRetainingCapacity();
        for (boxes) |b| if (b.xlo <= x0 and b.xhi >= x1) try spans.append(gpa, .{ b.ylo, b.yhi });
        std.mem.sortUnstable([2]Dbu, spans.items, {}, lessSpan);
        var covered: Dbu = 0;
        var end: Dbu = std.math.minInt(Dbu);
        for (spans.items) |sp| {
            const from = @max(sp[0], end);
            if (sp[1] > from) covered += sp[1] - from;
            end = @max(end, sp[1]);
        }
        total += geom.mulWide(x1 - x0, covered);
    }
    assert(total >= 0);
    return total;
}

fn lessSpan(_: void, a: [2]Dbu, b: [2]Dbu) bool {
    return a[0] < b[0];
}

/// `∫ q(x) / x³ dx` over `[lo, hi]` for the quadratic `q` through
/// `(lo, v[0])`, `((lo + hi) / 2, v[1])`, `(hi, v[2])`: 8-point
/// Gauss-Legendre on geometric pieces at most 1.25 wide in ratio.
fn integrate(lo: f64, hi: f64, v: [3]f64) f64 {
    assert(lo > 0);
    assert(hi > lo);
    const mid = (lo + hi) / 2;
    const nodes = [4]f64{ 0.1834346424956498, 0.5255324099163290, 0.7966664774136267, 0.9602898564975363 };
    const weights = [4]f64{ 0.3626837833783620, 0.3137066458778873, 0.2223810344533745, 0.1012285362903763 };
    const n: usize = @intFromFloat(@max(1, @ceil(@log(hi / lo) / @log(1.25))));
    var sum: f64 = 0;
    for (0..n) |k| {
        const a = lo * std.math.pow(f64, hi / lo, @as(f64, @floatFromInt(k)) / @as(f64, @floatFromInt(n)));
        const b = if (k + 1 == n) hi else lo * std.math.pow(f64, hi / lo, @as(f64, @floatFromInt(k + 1)) / @as(f64, @floatFromInt(n)));
        const c = (a + b) / 2;
        const h = (b - a) / 2;
        for (nodes, weights) |t, w| for ([2]f64{ c - h * t, c + h * t }) |x| {
            const q = v[0] * (x - mid) * (x - hi) / ((lo - mid) * (lo - hi)) +
                v[1] * (x - lo) * (x - hi) / ((mid - lo) * (mid - hi)) +
                v[2] * (x - lo) * (x - mid) / ((hi - lo) * (hi - mid));
            sum += w * h * q / (x * x * x);
        };
    }
    return sum;
}

// ---- tests ----

/// One figure per box, each on its own net unless `nets` says otherwise.
fn testFigures(boxes: []const Bbox, nets: []const u32, starts: []u32) Figures {
    for (starts, 0..) |*s, i| s.* = @intCast(i);
    return .{ .rects = boxes, .start = starts, .net = nets };
}

fn bx(xlo: i64, ylo: i64, xhi: i64, yhi: i64) Bbox {
    return .{ .xlo = xlo, .ylo = ylo, .xhi = xhi, .yhi = yhi };
}

test "two parallel wires short over (L + x)(x - s)" {
    // Oracle: closed form. Wires of length L = 1000 and width 100, a space
    // s = 200 apart: a square of side x > s touching both has its centre in
    // a strip (L + x) long and (x - s) high; none at or below s.
    const gpa = std.testing.allocator;
    var starts: [3]u32 = undefined;
    const figs = testFigures(&.{ bx(0, 0, 1000, 100), bx(0, 300, 1000, 400) }, &.{ 1, 2 }, &starts);
    for ([_]i64{ 50, 200, 201, 250, 333, 600, 2000 }) |x| {
        const want: f64 = if (x > 200) @floatFromInt((1000 + x) * (x - 200)) else 0;
        try std.testing.expectEqual(want, try areaAt(gpa, figs, .shorts, .all, x));
    }
}

test "one wire opens over (L - x)(x - w)" {
    // Oracle: closed form by duality. A wire L = 1000 long and w = 100 wide
    // is cut when the square spans its width (centre in x - w) and leaves
    // wire on both ends (centre in L - x); none at or below w, none at L.
    const gpa = std.testing.allocator;
    var starts: [2]u32 = undefined;
    const figs = testFigures(&.{bx(0, 0, 1000, 100)}, &.{7}, &starts);
    for ([_]i64{ 60, 100, 101, 150, 333, 999, 1000, 1500 }) |x| {
        const want: f64 = if (x > 100 and x < 1000) @floatFromInt((1000 - x) * (x - 100)) else 0;
        try std.testing.expectEqual(want, try areaAt(gpa, figs, .opens, .all, x));
    }
}

test "the mean over 1/x³ is Stapper's integral of the closed forms" {
    // Oracle: closed form. With f(x) = K/x³ on [x0, xM], K = 2/(x0⁻² -
    // xM⁻²), the antiderivative of (x² + bx + c)/x³ is ln x - b/x - c/(2x²):
    // shorts (L + x)(x - s) has b = L - s, c = -L s, from max(x0, s); opens
    // (L - x)(x - w) is minus b = -(L + w), c = L w, between max(x0, w) and
    // min(xM, L).
    const gpa = std.testing.allocator;
    var two: [3]u32 = undefined;
    const pair = testFigures(&.{ bx(0, 0, 1000, 100), bx(0, 300, 1000, 400) }, &.{ 1, 2 }, &two);
    var one: [2]u32 = undefined;
    const wire = testFigures(&.{bx(0, 0, 1000, 100)}, &.{1}, &one);
    const Prim = struct {
        fn at(x: f64, b: f64, c: f64) f64 {
            return @log(x) - b / x - c / (2 * x * x);
        }
        fn mean(x0: f64, xm: f64, lo: f64, hi: f64, b: f64, c: f64) f64 {
            const k = 2 / (1 / (x0 * x0) - 1 / (xm * xm));
            return if (hi > lo) k * (at(hi, b, c) - at(lo, b, c)) else 0;
        }
    };
    for ([_][2]i64{ .{ 100, 400 }, .{ 250, 2000 }, .{ 50, 150 }, .{ 120, 900 } }) |sz| {
        const x0: f64 = @floatFromInt(sz[0]);
        const xm: f64 = @floatFromInt(sz[1]);
        const shorts = Prim.mean(x0, xm, @max(x0, 200), xm, 1000 - 200, -1000 * 200);
        const opens = -Prim.mean(x0, xm, @max(x0, 100), @min(xm, 1000), -(1000 + 100), 1000 * 100);
        try std.testing.expectApproxEqRel(shorts, try meanArea(gpa, pair, .shorts, .all, sz), 1e-10);
        try std.testing.expectApproxEqRel(opens, try meanArea(gpa, wire, .opens, .all, sz), 1e-10);
    }
}

test "shorts count only pairs on different nets, per net the defects touching it" {
    // Oracle: hand-worked. Three wires 1000 long, 100 wide, 200 apart, nets
    // 1, 1, 2: the 1-1 pair is no short, the 1-2 pair (the upper two) is
    // (L + x)(x - s); both nets see that one strip, the design too.
    const gpa = std.testing.allocator;
    var starts: [4]u32 = undefined;
    const figs = testFigures(&.{ bx(0, 0, 1000, 100), bx(0, 300, 1000, 400), bx(0, 600, 1000, 700) }, &.{ 1, 1, 2 }, &starts);
    const x = 300;
    const strip: f64 = (1000 + x) * (x - 200);
    try std.testing.expectEqual(strip, try areaAt(gpa, figs, .shorts, .all, x));
    try std.testing.expectEqual(strip, try areaAt(gpa, figs, .shorts, .{ .net = 1 }, x));
    try std.testing.expectEqual(strip, try areaAt(gpa, figs, .shorts, .{ .net = 2 }, x));
    try std.testing.expectEqual(@as(f64, 0), try areaAt(gpa, figs, .shorts, .{ .net = 9 }, x));
}

test "an L cut near its corner: opens are the union over its arms" {
    // Oracle: hand-worked. An L of a bar [0, 1000] x [0, 100] and an arm
    // [0, 100] x [100, 1000], a square of side 150 (half 75). The bar is cut
    // when the square spans its height (centre y in (25, 75)) and wire is
    // left on both sides: right of it while cx < 925; on the left either
    // bar (cx > 75) or, once the square passes the bar's end, the arm, cut
    // off from the bar when the square also spans the arm's foot (cx > 25,
    // cy + 75 > 100). So cx in (25, 925): 900 x 50. The arm likewise, 900 x
    // 50, the two overlapping in (25, 75)²: 45000 + 45000 - 2500.
    const gpa = std.testing.allocator;
    const rects_ = [_]Bbox{ bx(0, 0, 1000, 100), bx(0, 100, 100, 1000) };
    const figs: Figures = .{ .rects = &rects_, .start = &.{ 0, 2 }, .net = &.{1} };
    try std.testing.expectEqual(@as(f64, 87500), try areaAt(gpa, figs, .opens, .all, 150));
}
