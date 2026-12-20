//! The diagonal limits of LEF 5.8 (`DIAGWIDTH`, `DIAGSPACING`,
//! `DIAGMINEDGELENGTH`, D03): width, spacing and edge length measured on
//! diagonal edges only (neither horizontal nor vertical), at any angle. In:
//! one layer, validated at any angle and merged. Out: one finding per
//! offending figure (width), drawn pair (spacing) or straight run (edge
//! length), each value exact (`geom.diagonal`) and reported floored. A
//! rectilinear layer has no diagonal edge: it runs, finds nothing, and pays
//! one validation (dispatch per layer, never per edge). New: no Rust
//! original.
//!
//! Contents:
//! - `pub fn diagWidth(c: *const Ctx, r: LayerLimit) Error!Verdict`
//! - `pub fn diagSpacing(c: *const Ctx, r: LayerLimit) Error!Verdict`
//! - `pub fn diagMinEdgeLength(c: *const Ctx, r: LayerLimit) Error!Verdict`

const std = @import("std");
const assert = std.debug.assert;
const geom = @import("geom");
const Point = geom.Point;
const Seg = geom.Seg;
const Twice = geom.ops.Twice;
const isqrt = geom.ops.isqrt;
const report = @import("../../report.zig");
const Verdict = report.Verdict;
const rects = @import("../../rects.zig");
const rows = @import("../rows.zig");
const scratch = @import("../scratch.zig");
const Ctx = scratch.Ctx;
const Error = scratch.Error;
const edges_mod = @import("edges.zig");

/// A diagonal edge, the drawn polygon it bounds and that polygon's merged
/// figure.
const Owned = struct { seg: Seg, figure: u32, poly: u32 };

/// The least reading of one drawn pair and where it is.
const Least = struct { d2: Twice, at: Point };

/// A drawn pair, by drawn index, and its least reading.
const Pair = struct { key: [2]u32, least: Least };

/// Per merged figure, the least width between two of its diagonal edges
/// (`geom.diagonal.narrowestWidth`) under the limit; `examined` counts drawn
/// polygons.
pub fn diagWidth(c: *const Ctx, r: rows.LayerLimit) Error!Verdict {
    const s = c.s;
    const drawn = try s.p.validated.getAny(c.gpa, c.store, r.layer) orelse return report.refused;
    if (drawn.isRectilinear()) return scratch.ran(drawn.len());
    const figures = &s.p.layer_out;
    try geom.derive.mergeInto(c.gpa, drawn, figures);
    try rects.ownersByPointInto(c.gpa, figures, drawn, &s.owners);
    assert(s.owners.items.len == figures.len());
    for (s.owners.items, 0..) |owner, idx| {
        const f = try geom.diagonal.narrowestWidth(c.gpa, figures.get(@intCast(idx)), r.limit) orelse continue;
        try c.finding(r.layer, f.at, .length(isqrt(@divTrunc(f.d2.floor, 2))), .length(r.limit), owner);
    }
    return scratch.ran(drawn.len());
}

/// Per pair of drawn polygons in different merged figures, the least
/// distance at which KLayout's Euclidean `space` pairs a diagonal edge of
/// one with a diagonal edge of the other (`geom.diagonal.spaceTwice2`),
/// under the limit: one finding naming both rows, as `space` reports drawn
/// pairs, in drawn order. `examined` counts the diagonal edge pairs whose
/// boxes come within the limit.
pub fn diagSpacing(c: *const Ctx, r: rows.LayerLimit) Error!Verdict {
    const gpa = c.gpa;
    const s = c.s;
    const drawn = try s.p.validated.getAny(gpa, c.store, r.layer) orelse return report.refused;
    if (drawn.isRectilinear()) return scratch.ran(0);
    const figures = &s.p.layer_out;
    try geom.derive.mergeInto(gpa, drawn, figures);
    const home = try gpa.alloc(?u32, drawn.len());
    defer gpa.free(home);
    try rects.figuresHolding(gpa, figures, drawn, home);
    var list: std.ArrayList(Owned) = .empty;
    defer list.deinit(gpa);
    var one: std.ArrayList(Seg) = .empty;
    defer one.deinit(gpa);
    for (home, 0..) |figure, d| {
        try geom.diagonal.edgesInto(gpa, drawn.get(@intCast(d)), &one);
        for (one.items) |e| try list.append(gpa, .{ .seg = e, .figure = figure.?, .poly = @intCast(d) });
    }
    std.mem.sort(Owned, list.items, {}, lessXlo);
    var least: std.AutoArrayHashMapUnmanaged([2]u32, Least) = .empty;
    defer least.deinit(gpa);
    const bound = 2 * geom.mulWide(r.limit, r.limit);
    var examined: u64 = 0;
    for (list.items, 0..) |e, i| {
        const reach = @max(e.seg.a.x, e.seg.b.x) + r.limit;
        const ylo = @min(e.seg.a.y, e.seg.b.y) - r.limit;
        const yhi = @max(e.seg.a.y, e.seg.b.y) + r.limit;
        for (list.items[i + 1 ..]) |f| {
            if (@min(f.seg.a.x, f.seg.b.x) > reach) break;
            if (f.figure == e.figure or @min(f.seg.a.y, f.seg.b.y) > yhi or @max(f.seg.a.y, f.seg.b.y) < ylo) continue;
            examined += 1;
            const d2 = geom.diagonal.spaceTwice2(e.seg, f.seg) orelse continue;
            if (d2.floor >= bound) continue;
            const key: [2]u32 = .{ @min(e.poly, f.poly), @max(e.poly, f.poly) };
            const n = geom.ops.segSegNear2(e.seg, f.seg);
            const at: Point = .{ .x = @divFloor(n.on_p2.x + n.on_q2.x, 4), .y = @divFloor(n.on_p2.y + n.on_q2.y, 4) };
            const slot = try least.getOrPut(gpa, key);
            if (!slot.found_existing or d2.lessThan(slot.value_ptr.d2)) slot.value_ptr.* = .{ .d2 = d2, .at = at };
        }
    }
    const found = try gpa.alloc(Pair, least.count());
    defer gpa.free(found);
    for (found, least.keys(), least.values()) |*f, key, v| f.* = .{ .key = key, .least = v };
    std.mem.sort(Pair, found, {}, lessKey);
    for (found) |f| {
        assert(f.key[0] < f.key[1]);
        try c.push(.{ .rule = c.rule, .layer = r.layer, .severity = .@"error", .at = f.least.at, .measured = .length(isqrt(@divTrunc(f.least.d2.floor, 2))), .limit = .length(r.limit), .shape_a = drawn.get(f.key[0]).provenance(), .shape_b = drawn.get(f.key[1]).provenance() });
    }
    return scratch.ran(examined);
}

/// Each straight run of a merged figure's boundary that is diagonal and
/// shorter than the limit, Euclidean, at its midpoint (as `minEdgeLength`
/// reads runs). `examined` counts diagonal runs.
pub fn diagMinEdgeLength(c: *const Ctx, r: rows.LayerLimit) Error!Verdict {
    const s = c.s;
    const drawn = try s.p.validated.getAny(c.gpa, c.store, r.layer) orelse return report.refused;
    if (drawn.isRectilinear()) return scratch.ran(0);
    const figures = &s.p.layer_out;
    try geom.derive.mergeInto(c.gpa, drawn, figures);
    try rects.ownersByPointInto(c.gpa, figures, drawn, &s.owners);
    const limit2 = geom.mulWide(r.limit, r.limit);
    var examined: u64 = 0;
    var runs: std.ArrayList([2]Point) = .empty;
    defer runs.deinit(c.gpa);
    for (s.owners.items, 0..) |owner, idx| {
        try edges_mod.straightRunsInto(c.gpa, figures.get(@intCast(idx)), &runs);
        for (runs.items) |run| {
            if (!geom.diagonal.isDiagonal(.{ .a = run[0], .b = run[1] })) continue;
            examined += 1;
            const dx: i128 = run[1].x - run[0].x;
            const dy: i128 = run[1].y - run[0].y;
            const length2 = dx * dx + dy * dy;
            assert(length2 > 0);
            if (length2 >= limit2) continue;
            const at: Point = .{ .x = rects.mid(run[0].x, run[1].x), .y = rects.mid(run[0].y, run[1].y) };
            try c.finding(r.layer, at, .length(isqrt(length2)), .length(r.limit), owner);
        }
    }
    return scratch.ran(examined);
}

// ---- private ----

fn lessKey(_: void, a: Pair, b: Pair) bool {
    return std.mem.order(u32, &a.key, &b.key) == .lt;
}

fn lessXlo(_: void, a: Owned, b: Owned) bool {
    const ka = [5]i64{ @min(a.seg.a.x, a.seg.b.x), a.poly, a.seg.a.x, a.seg.a.y, a.seg.b.x };
    const kb = [5]i64{ @min(b.seg.a.x, b.seg.b.x), b.poly, b.seg.a.x, b.seg.a.y, b.seg.b.x };
    return std.mem.order(i64, &ka, &kb) == .lt;
}
