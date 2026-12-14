//! Pattern family: a deck-supplied window of shapes on one to four layers
//! found wherever the layout matches it, in any of the eight orientations.
//! In: the rectilinear layers and a pattern (window, rectangles each on
//! one of the layers with an inner and an outer box, don't-care boxes).
//! Out: one violation per distinct matching window placement, with the
//! orientation that matched first. Exact on the grid. Ported from
//! crates/check/src/drc/rules/pattern.rs and crates/check/src/drc/ruleset.rs
//! (`Pattern::is_valid`, `Pattern::anchor`); the ranged rectangles and the
//! layers past the first are GPurify's (report D49, after US 11,487,930 B2
//! and US 9,171,126 B1).
//!
//! A rectangle is ranged when its outer box is larger than its inner one:
//! each of its edges may sit anywhere between the two, so a width or an
//! edge position is an interval. A placement matches when, on every
//! layer, the layer inside the window and outside the don't-care boxes
//! covers every inner box and lies within the union of the outer boxes.
//! With every outer box equal to its inner one, that is the exact match.
//!
//! Contents:
//! - `pub const layers_max`, `pub const Pattern = struct { window, inner, outer, on, ignore, layers }`
//! - `pub const Anchor = struct { layer: u8, at: [2]i64 }`
//! - `pub fn isValid(gpa: Allocator, p: Pattern) Error!bool`
//! - `pub fn anchorOf(gpa: Allocator, p: Pattern) Error!?Anchor`
//! - `pub fn orient(o: u8, p: [2]i64) [2]i64`
//! - `pub fn patternMatch(c: *const Ctx, r: PatternMatch) Error!Verdict`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Dbu = geom.Dbu;
const DbuArea = geom.DbuArea;
const Bbox = geom.Bbox;
const LayerId = geom.LayerId;
const ValidatedLayer = geom.ValidatedLayer;
const report = @import("../report.zig");
const rects = @import("../rects.zig");
const Verdict = report.Verdict;
const rows = @import("rows.zig");
const scratch = @import("scratch.zig");
const Ctx = scratch.Ctx;
const Error = scratch.Error;
const RuleSet = @import("rule_set.zig").RuleSet;

/// The most layers one pattern reads.
pub const layers_max = 4;

/// One pattern as the set stores it: rectangle `k` is `inner[k]` inside
/// `outer[k]` on layer `on[k]` (an index into the rule's layers, below
/// `layers`). Invariant (`isValid`): `inner`, `outer` and `on` have one
/// length.
pub const Pattern = struct {
    window: [2]Dbu,
    inner: []const Bbox,
    outer: []const Bbox,
    on: []const u8,
    ignore: []const Bbox,
    layers: u8,
};

/// Where a match pins a corner of the layout: a vertex of layer `layer`'s
/// pattern that every match puts a corner of that layer on.
pub const Anchor = struct { layer: u8, at: [2]i64 };

/// A matched window and the first orientation that matched it.
const Found = struct {
    window: Bbox,
    orientation: u8,

    fn less(_: void, a: Found, b: Found) bool {
        const ka = [4]i64{ a.window.xlo, a.window.ylo, a.window.xhi, a.window.yhi };
        const kb = [4]i64{ b.window.xlo, b.window.ylo, b.window.xhi, b.window.yhi };
        return std.mem.order(i64, &ka, &kb) == .lt;
    }
};

/// One placement's boxes, refilled per placement.
const Placed = struct {
    inner: std.ArrayList(Bbox) = .empty,
    outer: std.ArrayList(Bbox) = .empty,
    on: []const u8 = &.{},
    ignore: std.ArrayList(Bbox) = .empty,

    fn deinit(pl: *Placed, gpa: Allocator) void {
        pl.inner.deinit(gpa);
        pl.outer.deinit(gpa);
        pl.ignore.deinit(gpa);
    }

    fn fill(pl: *Placed, gpa: Allocator, p: Pattern, o: u8, shift: [2]i64) Allocator.Error!void {
        for ([3]*std.ArrayList(Bbox){ &pl.inner, &pl.outer, &pl.ignore }, [3][]const Bbox{ p.inner, p.outer, p.ignore }) |out, from| {
            try out.resize(gpa, from.len);
            for (out.items, from) |*q, b| q.* = placedBox(o, b, shift);
        }
        pl.on = p.on;
    }
};

/// A positive window, one to four layers, every rectangle's inner box with
/// positive sides inside its outer box inside the window, on one of the
/// layers, every don't-care box inside the window, and an anchor.
pub fn isValid(gpa: Allocator, p: Pattern) Error!bool {
    if (p.window[0] <= 0 or p.window[1] <= 0 or p.inner.len == 0) return false;
    if (p.layers == 0 or p.layers > layers_max) return false;
    if (p.outer.len != p.inner.len or p.on.len != p.inner.len) return false;
    for (p.inner, p.outer, p.on) |in, out, l| {
        if (!(in.xlo < in.xhi and in.ylo < in.yhi and l < p.layers)) return false;
        if (!(out.contains(in) and inWindow(p.window, out))) return false;
    }
    for (p.ignore) |b| if (!(b.xlo < b.xhi and b.ylo < b.yhi and inWindow(p.window, b))) return false;
    return try anchorOf(gpa, p) != null;
}

/// The anchor: on the lowest layer that has one, the least `(x, y)` vertex
/// of its merged inner boxes strictly inside the window and in no
/// don't-care box (edges included) where the inner and the outer boxes
/// fill the same quarters round it. There every match has a corner of the
/// layout, so only the layout's corners need trying.
pub fn anchorOf(gpa: Allocator, p: Pattern) Error!?Anchor {
    assert(p.layers <= layers_max);
    var merged: ValidatedLayer = .empty;
    defer merged.deinit(gpa);
    var own: std.ArrayList(Bbox) = .empty;
    defer own.deinit(gpa);
    var own_outer: std.ArrayList(Bbox) = .empty;
    defer own_outer.deinit(gpa);
    for (0..p.layers) |l| {
        own.clearRetainingCapacity();
        own_outer.clearRetainingCapacity();
        for (p.inner, p.outer, p.on) |in, out, on| if (on == l) {
            try own.append(gpa, in);
            try own_outer.append(gpa, out);
        };
        if (own.items.len == 0) continue;
        try region(gpa, own.items, &merged);
        var best: ?[2]i64 = null;
        for (0..merged.len()) |idx| {
            const poly = merged.get(@intCast(idx));
            for (0..poly.ringCount()) |k| {
                const ring = poly.ring(@intCast(k));
                for (ring.xs, ring.ys) |x, y| {
                    if (!(x > 0 and y > 0 and x < p.window[0] and y < p.window[1])) continue;
                    const ignored = for (p.ignore) |b| {
                        if (b.xlo <= x and x <= b.xhi and b.ylo <= y and y <= b.yhi) break true;
                    } else false;
                    if (ignored or quarters(own.items, x, y) != quarters(own_outer.items, x, y)) continue;
                    if (best == null or x < best.?[0] or (x == best.?[0] and y < best.?[1])) best = .{ x, y };
                }
            }
        }
        if (best) |at| return .{ .layer = @intCast(l), .at = at };
    }
    return null;
}

/// `p` under orientation `o` (0 to 7): mirrored in the y axis when `o >=
/// 4`, then turned `o % 4` quarter turns counter-clockwise. Asserts `o <
/// 8`.
pub fn orient(o: u8, p: [2]i64) [2]i64 {
    assert(o < 8);
    var x = if (o >= 4) -p[0] else p[0];
    var y = p[1];
    for (0..o % 4) |_| {
        const t = x;
        x = -y;
        y = t;
    }
    return .{ x, y };
}

/// Every placement of the pattern: each orientation with its anchor on a
/// corner of the anchor's layer, matching as the module doc says. One
/// violation per distinct window, at its centre, measuring the pattern's
/// inner area on its first layer, naming no shape, carrying the first
/// orientation that matched there as the property `r.orientation` names
/// (none when null). `examined` counts placements tried.
// ponytail: every corner in every orientation, each verified by booleans
// over the whole layers; index the layers' rectangles by window if a large
// layout makes this slow.
pub fn patternMatch(c: *const Ctx, r: rows.PatternMatch) Error!Verdict {
    const gpa = c.gpa;
    const p = stored(c.rs, r);
    var ids: [layers_max]LayerId = undefined;
    ids[0] = r.layer;
    for (1..p.layers) |l| ids[l] = r.others[l - 1].?;
    var figures: [layers_max]ValidatedLayer = @splat(.empty);
    defer for (&figures) |*f| f.deinit(gpa);
    for (ids[0..p.layers], figures[0..p.layers]) |l, *f| {
        const drawn = try c.s.p.validated.get(gpa, c.store, l) orelse return report.refused;
        try geom.derive.mergeInto(gpa, drawn, f);
    }
    const anchor = try anchorOf(gpa, p) orelse return report.refused;
    var corners: std.ArrayList([2]i64) = .empty;
    defer corners.deinit(gpa);
    const at_layer = &figures[anchor.layer];
    for (0..at_layer.len()) |idx| {
        const poly = at_layer.get(@intCast(idx));
        for (0..poly.ringCount()) |k| {
            const ring = poly.ring(@intCast(k));
            for (ring.xs, ring.ys) |x, y| try corners.append(gpa, .{ x, y });
        }
    }
    const frame: Bbox = .{ .xlo = 0, .ylo = 0, .xhi = p.window[0], .yhi = p.window[1] };
    var first: std.ArrayList(Bbox) = .empty;
    defer first.deinit(gpa);
    for (p.inner, p.on) |b, on| if (on == 0) try first.append(gpa, b);
    var first_layer: ValidatedLayer = .empty;
    defer first_layer.deinit(gpa);
    try region(gpa, first.items, &first_layer);
    const shape_area = try areaOf(gpa, &first_layer);
    var found: std.ArrayList(Found) = .empty;
    defer found.deinit(gpa);
    var placed: Placed = .{};
    defer placed.deinit(gpa);
    var examined: u64 = 0;
    for (0..8) |oi| {
        const o: u8 = @intCast(oi);
        const a = orient(o, anchor.at);
        for (corners.items) |v| {
            examined += 1;
            const shift: [2]i64 = .{ v[0] - a[0], v[1] - a[1] };
            const window = placedBox(o, frame, shift);
            const seen = for (found.items) |f| {
                if (std.meta.eql(f.window, window)) break true;
            } else false;
            if (seen) continue;
            try placed.fill(gpa, p, o, shift);
            if (try matches(gpa, figures[0..p.layers], window, &placed)) try found.append(gpa, .{ .window = window, .orientation = o });
        }
    }
    std.mem.sortUnstable(Found, found.items, {}, Found.less);
    for (found.items) |f| {
        try c.push(.{
            .rule = c.rule,
            .layer = r.layer,
            .severity = .@"error",
            .at = rects.centre(f.window),
            .measured = .area(shape_area),
            .limit = .area(0),
            .shape_a = report.no_shape,
            .shape_b = report.no_shape,
        });
        if (r.orientation) |name| try c.out.addProperty(gpa, c.out.len() - 1, .{ .name = name, .value = .count(f.orientation) });
    }
    return scratch.ran(examined);
}

// ---- private ----

/// Row `r`'s pattern as the set stores it.
fn stored(rs: *const RuleSet, r: rows.PatternMatch) Pattern {
    var layers: u8 = 1;
    for (r.others) |o| layers += @intFromBool(o != null);
    const p: Pattern = .{
        .window = rs.pattern_window.items[r.pattern],
        .inner = rs.pattern_shapes.get(r.pattern),
        .outer = rs.pattern_outer.get(r.pattern),
        .on = rs.pattern_on.get(r.pattern),
        .ignore = rs.pattern_ignore.get(r.pattern),
        .layers = layers,
    };
    assert(p.outer.len == p.inner.len and p.on.len == p.inner.len);
    for (p.on) |l| assert(l < layers);
    return p;
}

fn inWindow(window: [2]Dbu, b: Bbox) bool {
    return b.xlo >= 0 and b.ylo >= 0 and b.xhi <= window[0] and b.yhi <= window[1];
}

/// Which of the four unit quarters round `(x, y)` the boxes fill, as bits
/// (lower-left, lower-right, upper-left, upper-right).
fn quarters(boxes: []const Bbox, x: i64, y: i64) u4 {
    var bits: u4 = 0;
    for ([4][2]i64{ .{ -1, -1 }, .{ 1, -1 }, .{ -1, 1 }, .{ 1, 1 } }, 0..) |d, k| {
        // The quarter's centre, doubled: strictly inside a box or outside all.
        const px = 2 * x + d[0];
        const py = 2 * y + d[1];
        const in = for (boxes) |b| {
            if (2 * b.xlo < px and px < 2 * b.xhi and 2 * b.ylo < py and py < 2 * b.yhi) break true;
        } else false;
        if (in) bits |= @as(u4, 1) << @intCast(k);
    }
    return bits;
}

/// `b` under orientation `o`, then moved by `shift`.
fn placedBox(o: u8, b: Bbox, shift: [2]i64) Bbox {
    const p = orient(o, .{ b.xlo, b.ylo });
    const q = orient(o, .{ b.xhi, b.yhi });
    return .{ .xlo = @min(p[0], q[0]) + shift[0], .ylo = @min(p[1], q[1]) + shift[1], .xhi = @max(p[0], q[0]) + shift[0], .yhi = @max(p[1], q[1]) + shift[1] };
}

/// The merged region of `boxes`.
fn region(gpa: Allocator, boxes: []const Bbox, out: *ValidatedLayer) Error!void {
    var raw: ValidatedLayer = .empty;
    defer raw.deinit(gpa);
    try scratch.boxesLayer(gpa, boxes, &raw);
    try geom.derive.mergeInto(gpa, &raw, out);
}

fn areaOf(gpa: Allocator, layer: *const ValidatedLayer) Allocator.Error!DbuArea {
    var boxes: std.ArrayList(Bbox) = .empty;
    defer boxes.deinit(gpa);
    var start: std.ArrayList(u32) = .empty;
    defer start.deinit(gpa);
    try geom.rects.decomposeInto(gpa, layer, &boxes, &start);
    return geom.rects.coveredArea(boxes.items);
}

/// Whether, on every layer, the figures clipped to `window` and outside
/// the don't-care boxes cover every inner box and lie within the outer
/// boxes: `(inner - ignored) - have` and `have - outer` have no area.
fn matches(gpa: Allocator, figures: []const ValidatedLayer, window: Bbox, placed: *const Placed) Error!bool {
    var frame: ValidatedLayer = .empty;
    defer frame.deinit(gpa);
    try scratch.boxesLayer(gpa, &.{window}, &frame);
    var ignored: ValidatedLayer = .empty;
    defer ignored.deinit(gpa);
    try region(gpa, placed.ignore.items, &ignored);
    var own: std.ArrayList(Bbox) = .empty;
    defer own.deinit(gpa);
    var layers: [6]ValidatedLayer = @splat(.empty);
    defer for (&layers) |*l| l.deinit(gpa);
    const clipped, const have, const inner, const want, const outer, const left = .{ &layers[0], &layers[1], &layers[2], &layers[3], &layers[4], &layers[5] };
    for (figures, 0..) |*f, l| {
        try geom.boolean.intersectionInto(gpa, f, &frame, clipped);
        try geom.boolean.subtractionInto(gpa, clipped, &ignored, have);
        own.clearRetainingCapacity();
        for (placed.inner.items, placed.on) |b, on| if (on == l) try own.append(gpa, b);
        try region(gpa, own.items, inner);
        try geom.boolean.subtractionInto(gpa, inner, &ignored, want);
        try geom.boolean.subtractionInto(gpa, want, have, left);
        if (try areaOf(gpa, left) != 0) return false;
        own.clearRetainingCapacity();
        for (placed.outer.items, placed.on) |b, on| if (on == l) try own.append(gpa, b);
        try region(gpa, own.items, outer);
        try geom.boolean.subtractionInto(gpa, have, outer, left);
        if (try areaOf(gpa, left) != 0) return false;
    }
    return true;
}

// ---- tests ----

test "orientations are the eight symmetries of the square" {
    // Oracle: law. The eight images of (2, 1) are the eight points (±2, ±1)
    // and (±1, ±2), each once; o and o + 4 differ by the mirror.
    var seen: [8][2]i64 = undefined;
    for (0..8) |o| {
        seen[o] = orient(@intCast(o), .{ 2, 1 });
        for (seen[0..o]) |q| try std.testing.expect(!std.meta.eql(q, seen[o]));
        try std.testing.expectEqual(@as(i64, 5), seen[o][0] * seen[o][0] + seen[o][1] * seen[o][1]);
    }
}

test "a ranged rectangle has no anchor at its ranged corners" {
    // Oracle: hand-worked. A 100 x 100 inner box at (100, 100) inside a
    // window 300 x 300: exact, its least inside corner (100, 100) anchors;
    // its right edge ranged to 150, the left corners still anchor; every
    // edge ranged, none does and the pattern is invalid.
    const gpa = std.testing.allocator;
    const in = Bbox{ .xlo = 100, .ylo = 100, .xhi = 200, .yhi = 200 };
    const exact: Pattern = .{ .window = .{ 300, 300 }, .inner = &.{in}, .outer = &.{in}, .on = &.{0}, .ignore = &.{}, .layers = 1 };
    try std.testing.expectEqual([2]i64{ 100, 100 }, (try anchorOf(gpa, exact)).?.at);
    var right = exact;
    right.outer = &.{.{ .xlo = 100, .ylo = 100, .xhi = 250, .yhi = 200 }};
    try std.testing.expectEqual([2]i64{ 100, 100 }, (try anchorOf(gpa, right)).?.at);
    var loose = exact;
    loose.outer = &.{.{ .xlo = 50, .ylo = 50, .xhi = 250, .yhi = 250 }};
    try std.testing.expectEqual(@as(?Anchor, null), try anchorOf(gpa, loose));
    try std.testing.expect(!try isValid(gpa, loose));
    try std.testing.expect(try isValid(gpa, right));
}
