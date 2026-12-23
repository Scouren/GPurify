//! A `measure` rule's source → its rows: the columns the program reads,
//! per row, and what a report needs to name the row (its shapes, its
//! point). Uses the DRC family's own merges and pair finding, so a row is
//! what the engine's built-in kinds see: a merged figure (`figures`), a
//! hole of one (`holes`), a candidate pair within `within` (`pairs`), a
//! straight run of a merged figure's boundary (`edges`); the area sources
//! (`windows`, `layer`) are in `areas.zig`. In: a rule, the DRC context.
//! Out: `Rows`, refilled. The language: docs/src/reference/deck/measure.md.
//!
//! Contents:
//! - `pub const Rows = struct`, `Rows.len`, `Rows.clear`, `Rows.weightOf`, `Rows.deinit`
//! - `pub const Needed`, `pub const Gathered = enum`
//! - `pub fn gather(c: *const Ctx, m: Measure, needed: Needed, rows: *Rows) Error!Gathered`
//! - `pub fn markOf(c: *const Ctx, m: Measure, rows: *Rows, row: u32) Allocator.Error!Mark`, `pub const Mark = struct`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const DbuArea = geom.DbuArea;
const Bbox = geom.Bbox;
const Point = geom.Point;
const PolyId = geom.PolyId;
const LayerId = geom.LayerId;
const measure = @import("ingest").deck.measure;
const report = @import("../../report.zig");
const rects = @import("../../rects.zig");
const proximity = @import("../../proximity/root.zig");
const scratch = @import("../../drc/scratch.zig");
const Ctx = scratch.Ctx;
const Error = scratch.Error;
const area = @import("../../drc/area/root.zig");
const runs_ = @import("../../drc/runs.zig");
const width_edges = @import("../../drc/width/edges.zig");
const Measure = @import("root.zig").Measure;
const areas = @import("areas.zig");

/// Which columns (by index in `measure.columns`) a rule reads.
pub const Needed = [measure.columns.len]bool;

/// A source's rows, column by column; refilled per rule.
pub const Rows = struct {
    /// Per column index, its value per row; only the columns read are filled.
    cols: [measure.columns.len]std.ArrayList(f64) = @splat(.empty),
    shape_a: std.ArrayList(PolyId) = .empty,
    /// The pair's other shape; `no_shape` for a figure or a hole.
    shape_b: std.ArrayList(PolyId) = .empty,
    /// Where a finding on a figure or a hole is marked; a pair's is found
    /// only for a finding (`pointOf`).
    at: std.ArrayList(Point) = .empty,
    /// A pair's squared distance.
    d2: std.ArrayList(DbuArea) = .empty,
    /// A pair inside one merged figure: examined, never reported.
    exempt: std.ArrayList(bool) = .empty,
    /// What each row counts as examined; empty: one each.
    weight: std.ArrayList(u64) = .empty,
    /// A window's shape, found only for a finding (`markOf`).
    owners: ?areas.Owners = null,

    pub fn len(r: *const Rows) u32 {
        return @intCast(r.shape_a.items.len);
    }

    pub fn clear(r: *Rows) void {
        for (&r.cols) |*c| c.clearRetainingCapacity();
        r.shape_a.clearRetainingCapacity();
        r.shape_b.clearRetainingCapacity();
        r.at.clearRetainingCapacity();
        r.d2.clearRetainingCapacity();
        r.exempt.clearRetainingCapacity();
        r.weight.clearRetainingCapacity();
        r.dropOwners();
    }

    /// A row's examined count.
    pub fn weightOf(r: *const Rows, row: u32) u64 {
        assert(row < r.len());
        return if (r.weight.items.len == 0) 1 else r.weight.items[row];
    }

    pub fn deinit(r: *Rows, gpa: Allocator) void {
        for (&r.cols) |*c| c.deinit(gpa);
        r.shape_a.deinit(gpa);
        r.shape_b.deinit(gpa);
        r.at.deinit(gpa);
        r.d2.deinit(gpa);
        r.exempt.deinit(gpa);
        r.weight.deinit(gpa);
        r.dropOwners();
    }

    fn dropOwners(r: *Rows) void {
        if (r.owners) |*o| o.deinit(o.gpa);
        r.owners = null;
    }
};

/// How gathering a source ended: rows to evaluate, a layer the source
/// cannot measure exactly (refused), or nothing drawn at all (skipped).
pub const Gathered = enum { ok, refused, skipped };

/// Where a finding on a row is marked and which shapes it names.
pub const Mark = struct { at: Point, shape_a: PolyId, shape_b: PolyId };

/// `m`'s source over the store into `rows` (cleared first). Refused: a
/// layer does not validate (a `manhattan` source over slanted edges) or a
/// column would pass where `f64` is exact.
pub fn gather(c: *const Ctx, m: Measure, needed: Needed, rows: *Rows) Error!Gathered {
    rows.clear();
    assert(m.layer_count >= 1 and m.layer_count <= 2);
    const got: Gathered = switch (m.source) {
        .figures => ok(try figures(c, m, needed, rows)),
        .holes => ok(try holes(c, m, rows)),
        .pairs => ok(if (m.layer_count == 1) try pairsOne(c, m, needed, rows) else try pairsTwo(c, m, rows)),
        .edges => ok(try edges(c, m, rows)),
        .windows => try areas.windows(c, m, needed, rows),
        .layer => try areas.wholeLayer(c, m, needed, rows),
        .nets, .devices => unreachable, // ERC's: compileInto never lists one
    };
    if (got == .ok) for (rows.cols, needed) |col, read| assert(!read or col.items.len == rows.len());
    if (got == .ok) assert(rows.weight.items.len == 0 or rows.weight.items.len == rows.len());
    return got;
}

/// Where a finding on row `row` is marked and what it names: a figure's,
/// hole's or edge's point, a pair's point of least distance, a window's
/// lowest outer row inside it.
pub fn markOf(c: *const Ctx, m: Measure, rows: *Rows, row: u32) Allocator.Error!Mark {
    assert(row < rows.len());
    const a = rows.shape_a.items[row];
    const b = rows.shape_b.items[row];
    return switch (m.source) {
        .pairs => .{ .at = try proximity.wholeAt(c.gpa, c.store, a, b, rows.d2.items[row]), .shape_a = a, .shape_b = b },
        .windows => .{ .at = rows.at.items[row], .shape_a = try areas.windowOwner(c, rows, row), .shape_b = b },
        .figures, .holes, .edges, .layer => .{ .at = rows.at.items[row], .shape_a = a, .shape_b = b },
        .nets, .devices => unreachable, // ERC's: compileInto never lists one
    };
}

// ---- private ----

fn ok(b: bool) Gathered {
    return if (b) .ok else .refused;
}

fn colOf(name: []const u8, source: measure.Source) u8 {
    return measure.column(source, name).?;
}

/// Each merged figure: its area (holes excluded; at any angle floored), its
/// hole count, its box and, over two layers, the second layer's area inside
/// it, at its first rectangle's centre or, with slanted edges, a point of
/// its material (as `min_area` marks it).
fn figures(c: *const Ctx, m: Measure, needed: Needed, rows: *Rows) Error!bool {
    const gpa = c.gpa;
    const layer = m.layers[0];
    if (!try area.mergeLayer(c, layer, !m.manhattan)) return false;
    try area.figureOwners(c, layer);
    const s = c.s;
    const at_covered = colOf("covered", .figures);
    if (needed[at_covered]) if (!try areas.coveredInto(c, m.layers[1], !m.manhattan, &rows.cols[at_covered])) return false;
    const at_area = colOf("area", .figures);
    const at_holes = colOf("holes", .figures);
    const at_width = colOf("width", .figures);
    const at_height = colOf("height", .figures);
    for (s.owners.items, 0..) |owner, figure| {
        const poly = s.p.layer_out.get(@intCast(figure));
        var a: DbuArea = undefined;
        var at: Point = undefined;
        if (s.rect_start.items.len == 0) {
            var twice: i128 = 0;
            for (0..poly.ringCount()) |k| {
                const ring = poly.ring(@intCast(k));
                twice += geom.ops.area2(ring.xs, ring.ys);
            }
            a = @divFloor(twice, 2);
            at = rects.figurePoint(poly);
        } else {
            const mine = s.rects.items[s.rect_start.items[figure]..s.rect_start.items[figure + 1]];
            a = geom.rects.coveredArea(mine);
            at = rects.centre(mine[0]);
        }
        const box = poly.bbox();
        if (needed[at_area]) try rows.cols[at_area].append(gpa, @floatFromInt(a));
        if (needed[at_holes]) try rows.cols[at_holes].append(gpa, @floatFromInt(poly.ringCount() - 1));
        if (needed[at_width]) try rows.cols[at_width].append(gpa, @floatFromInt(box.width()));
        if (needed[at_height]) try rows.cols[at_height].append(gpa, @floatFromInt(box.height()));
        try rows.shape_a.append(gpa, owner);
        try rows.shape_b.append(gpa, report.no_shape);
        try rows.at.append(gpa, at);
    }
    return true;
}

/// Each straight run of each merged figure's rings (`min_edge_length`'s
/// runs), at its midpoint, on the lowest drawn row under the figure. A
/// slanted run's length is the root of its squared length, refused past
/// 2^50 squared grid units, below which its floor is the integer root.
fn edges(c: *const Ctx, m: Measure, rows: *Rows) Error!bool {
    const gpa = c.gpa;
    const s = c.s;
    const layer = m.layers[0];
    const drawn = (if (m.manhattan) try s.p.validated.get(gpa, c.store, layer) else try s.p.validated.getAny(gpa, c.store, layer)) orelse return false;
    const merged = &s.p.layer_out;
    try geom.derive.mergeInto(gpa, drawn, merged);
    if (drawn.isRectilinear()) {
        try s.p.rects_a.build(gpa, c.store, layer, drawn);
        try rects.ownersOfInto(gpa, merged, &s.p.rects_a, &s.owners);
    } else try rects.ownersByPointInto(gpa, merged, drawn, &s.owners);
    const at_length = colOf("length", .edges);
    var runs: std.ArrayList([2]Point) = .empty;
    defer runs.deinit(gpa);
    for (s.owners.items, 0..) |owner, idx| {
        try width_edges.straightRunsInto(gpa, merged.get(@intCast(idx)), &runs);
        for (runs.items) |run| {
            const dx: i128 = @abs(run[1].x - run[0].x);
            const dy: i128 = @abs(run[1].y - run[0].y);
            const length: f64 = if (dx == 0 or dy == 0) @floatFromInt(dx + dy) else blk: {
                const length2 = dx * dx + dy * dy;
                if (length2 >= 1 << 50) return false;
                break :blk @sqrt(@as(f64, @floatFromInt(length2)));
            };
            try rows.cols[at_length].append(gpa, length);
            try rows.shape_a.append(gpa, owner);
            try rows.shape_b.append(gpa, report.no_shape);
            try rows.at.append(gpa, .{ .x = rects.mid(run[0].x, run[1].x), .y = rects.mid(run[0].y, run[1].y) });
        }
    }
    return true;
}

/// Each hole of each merged figure: its area (a half unit dropped), at its
/// box's centre (as `min_enclosed_area` marks it).
fn holes(c: *const Ctx, m: Measure, rows: *Rows) Error!bool {
    const gpa = c.gpa;
    const layer = m.layers[0];
    if (!try area.mergeLayer(c, layer, !m.manhattan)) return false;
    try area.figureOwners(c, layer);
    const at_area = colOf("area", .holes);
    for (c.s.owners.items, 0..) |owner, idx| {
        const poly = c.s.p.layer_out.get(@intCast(idx));
        for (1..poly.ringCount()) |k| {
            const hole = poly.ring(@intCast(k));
            // A hole winds clockwise.
            const a = @divTrunc(-geom.ops.area2(hole.xs, hole.ys), 2);
            try rows.cols[at_area].append(gpa, @floatFromInt(a));
            try rows.shape_a.append(gpa, owner);
            try rows.shape_b.append(gpa, report.no_shape);
            try rows.at.append(gpa, rects.centre(Bbox.ofPoints(hole.xs, hole.ys)));
        }
    }
    return true;
}

/// Every candidate pair of one layer within `within`; a pair inside one
/// merged figure is exempt. `run` (manhattan) is the two figures' longest
/// facing run at most `within` apart.
fn pairsOne(c: *const Ctx, m: Measure, needed: Needed, rows: *Rows) Error!bool {
    const gpa = c.gpa;
    const layer = m.layers[0];
    const s = &c.s.p;
    const at_run = colOf("run", .pairs);
    var runs: std.ArrayList(runs_.Facing) = .empty;
    defer runs.deinit(gpa);
    if (m.manhattan) {
        if (!try proximity.prepareMerged(gpa, c.store, layer, m.within, s)) return false;
        if (needed[at_run]) {
            const drawn = (try s.validated.get(gpa, c.store, layer)).?;
            try s.rects_a.build(gpa, c.store, layer, drawn);
            try rects.ownersOfInto(gpa, &s.layer_out, &s.rects_a, &c.s.owners);
            try runs_.facingRunsInto(gpa, c.store, layer, m.within, &s.layer_out, c.s.owners.items, s.labels.items, &runs);
        }
    } else if (!try proximity.prepareAny(gpa, c.store, layer, m.within, s)) return false;
    const first_row = c.store.polysOnLayer(layer).start;
    for (s.pairs.items, s.dists.items) |p, d2| {
        const la = s.labels.items[@backingInt(p.a) - first_row];
        const lb = s.labels.items[@backingInt(p.b) - first_row];
        if (needed[at_run]) try rows.cols[at_run].append(gpa, @floatFromInt(runs_.runWithin(runs.items, la, lb, m.within)));
        try pushPair(gpa, rows, p.a, p.b, d2, la == lb);
    }
    return true;
}

/// Every pair of an `a` and a `b` shape within `within`, overlap included.
fn pairsTwo(c: *const Ctx, m: Measure, rows: *Rows) Error!bool {
    const gpa = c.gpa;
    const s = &c.s.p;
    for (m.layers) |l| {
        const v = if (m.manhattan) try s.validated.get(gpa, c.store, l) else try s.validated.getAny(gpa, c.store, l);
        if (v == null) return false;
    }
    try proximity.crossPairs(gpa, c.store, m.layers[0], m.layers[1], m.within, s);
    for (s.pairs.items, s.dists.items) |p, d2| try pushPair(gpa, rows, p.a, p.b, d2, false);
    return true;
}

/// A pair's row: `space` is the distance, exact below 2^26 grid units
/// (`within` is capped there), so its floor is `isqrt(d2)`.
fn pushPair(gpa: Allocator, rows: *Rows, a: PolyId, b: PolyId, d2: DbuArea, exempt: bool) Allocator.Error!void {
    assert(d2 >= 0 and d2 < (1 << 52));
    try rows.cols[colOf("space", .pairs)].append(gpa, @sqrt(@as(f64, @floatFromInt(d2))));
    try rows.shape_a.append(gpa, a);
    try rows.shape_b.append(gpa, b);
    try rows.d2.append(gpa, d2);
    try rows.exempt.append(gpa, exempt);
}
