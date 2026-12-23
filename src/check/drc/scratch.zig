//! What every DRC kind reads besides its row: the run's context (`Ctx`: the
//! store, the rule's id, the output, the scratch) and the buffers kinds
//! refill (`Scratch`, proximity's plus DRC's own), with the merges several
//! families share. In: a store and a layer. Out: merged figures, their
//! owners, and wide parts. Ported from crates/check/src/drc/mod.rs
//! (`Scratch`) and crates/check/src/drc/rules/{facing,width}.rs
//! (`merged_owners`, `wide_rects_into`, `rects_layer`).
//!
//! Contents:
//! - `pub const Scratch = struct`, `Scratch.deinit`, `Scratch.release(s: *Scratch, gpa: Allocator) void`
//! - `pub const Ctx = struct`, `Ctx.push(c: *const Ctx, row: Violation) Allocator.Error!void`,
//!   `Ctx.finding(c, layer: LayerId, at: Point, measured: Measurement, limit: Measurement, shape: PolyId) Allocator.Error!void`,
//!   `Ctx.findingBox(c, layer: LayerId, box: Bbox, measured: Measurement, limit: Measurement, shape: PolyId) Allocator.Error!void`,
//!   `Ctx.markBox(c, box: Bbox) Allocator.Error!void`, `Ctx.markRing(c, ring: Ring) Allocator.Error!void`, `Ctx.markPair(c, poly: Polygon, want: marker.Want, d2: DbuArea) Allocator.Error!void`
//! - `pub const Error`, `pub const ran`
//! - `pub fn mergedOwners(c: *const Ctx, layer: LayerId) Error!bool`
//! - `pub fn wideRectsInto(gpa: Allocator, drawn: *const ValidatedLayer, w: Dbu, out: *std.ArrayList(Bbox)) Error!void`
//! - `pub fn fitRectsInto(gpa: Allocator, drawn: *const ValidatedLayer, w: Dbu, h: Dbu, out: *std.ArrayList(Bbox)) Error!void`
//! - `pub fn boxesLayer(gpa: Allocator, boxes: []const Bbox, out: *ValidatedLayer) Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Dbu = geom.Dbu;
const Bbox = geom.Bbox;
const Point = geom.Point;
const LayerId = geom.LayerId;
const PolyId = geom.PolyId;
const StrId = geom.StrId;
const GeometryStore = geom.GeometryStore;
const ValidatedLayer = geom.ValidatedLayer;
const DbuArea = geom.DbuArea;
const Ring = geom.ops.Ring;
const Polygon = geom.Polygon;
const report = @import("../report.zig");
const Violation = report.Violation;
const Violations = report.Violations;
const Measurement = report.Measurement;
const marker = @import("../marker.zig");
const rects = @import("../rects.zig");
const LayerRects = rects.LayerRects;
const proximity = @import("../proximity/root.zig");
const RuleSet = @import("rule_set.zig").RuleSet;

/// What a DRC kind can fail on: allocation, a worker thread of the
/// pair-distance kernel, and a derived box leaving the coordinate domain.
pub const Error = proximity.Error || geom.derive.Error;

/// The buffers every kind refills; one `*Scratch` means rules run
/// sequentially, so a scheduler running rules at once gives each worker its
/// own. Between rules the spine calls `release`, so what a worker holds
/// past a rule is its validated layers (`p.validated`) and nothing of the
/// rule's working memory: a worker's peak is its largest rule's
/// (tests/gpurify/drc_memory.zig holds it).
pub const Scratch = struct {
    p: proximity.Scratch = .{},
    /// A rectilinear decomposition, CSR by figure.
    rects: std.ArrayList(Bbox) = .empty,
    rect_start: std.ArrayList(u32) = .empty,
    /// Per figure, the lowest drawn row under it.
    owners: std.ArrayList(PolyId) = .empty,
    facing: geom.width.FacingScratch = .{},
    rects_b: LayerRects = .{},
    /// A marker's points, refilled per finding.
    points: std.ArrayList(Point) = .empty,
    /// One polygon's rings, refilled per finding.
    rings: std.ArrayList(Ring) = .empty,
    /// The edge-pair search's tables, refilled per finding.
    search: marker.Search = .{},

    pub fn deinit(s: *Scratch, gpa: Allocator) void {
        s.p.deinit(gpa);
        s.rects.deinit(gpa);
        s.rect_start.deinit(gpa);
        s.owners.deinit(gpa);
        s.facing.deinit(gpa);
        s.rects_b.deinit(gpa);
        s.points.deinit(gpa);
        s.rings.deinit(gpa);
        s.search.deinit(gpa);
    }

    /// Frees every buffer but the validated layers, which later rules
    /// read: the spine's call after each rule.
    pub fn release(s: *Scratch, gpa: Allocator) void {
        const kept: proximity.Scratch = .{ .device = s.p.device, .resident = s.p.resident, .validated = s.p.validated };
        s.p.validated = .{};
        s.deinit(gpa);
        s.* = .{ .p = kept };
        assert(s.p.pairs.capacity == 0);
        assert(s.owners.capacity == 0);
    }
};

/// One rule's run: what every kind reads besides its row.
pub const Ctx = struct {
    gpa: Allocator,
    store: *const GeometryStore,
    /// The rule's deck id.
    rule: StrId,
    s: *Scratch,
    out: *Violations,
    /// Layers below this are drawn; the rest the deck's derived ones.
    drawn: u32,
    /// The set, for the side tables a row names.
    rs: *const RuleSet,
    /// One net per store row (`proximity.no_net` for none); null without
    /// extraction, which a net rule refuses.
    poly_net: ?[]const u32,
    /// The run's request (`run.Request.markers`): off, every `mark*` is a
    /// no-op and `findingBox` is `finding`.
    markers: bool,

    pub fn push(c: *const Ctx, row: Violation) Allocator.Error!void {
        return c.out.push(c.gpa, row);
    }

    /// One error finding of this rule naming one shape.
    pub fn finding(c: *const Ctx, layer: LayerId, at: Point, measured: Measurement, limit: Measurement, shape: PolyId) Allocator.Error!void {
        return c.push(.{ .rule = c.rule, .layer = layer, .severity = .@"error", .at = at, .measured = measured, .limit = limit, .shape_a = shape, .shape_b = report.no_shape });
    }

    /// `finding` at `box`'s centre, marked by the box (gap report F02): a
    /// density window, a die, a cut's extent.
    pub fn findingBox(c: *const Ctx, layer: LayerId, box: Bbox, measured: Measurement, limit: Measurement, shape: PolyId) Allocator.Error!void {
        assert(!box.isEmpty());
        try c.finding(layer, rects.centre(box), measured, limit, shape);
        try c.markBox(box);
    }

    /// Marks the row just pushed by `box`. Asserts a row was pushed and
    /// the box is not empty.
    pub fn markBox(c: *const Ctx, box: Bbox) Allocator.Error!void {
        if (!c.markers) return;
        assert(c.out.len() > 0);
        assert(!box.isEmpty());
        try c.out.setMarker(c.gpa, c.out.len() - 1, .{ .shape = .box, .points = &.{ .{ .x = box.xlo, .y = box.ylo }, .{ .x = box.xhi, .y = box.yhi } } });
    }

    /// Marks the row just pushed by `ring` (a figure's outer boundary, a
    /// hole), as a polygon. Asserts a row was pushed and the ring has three
    /// or more vertices.
    pub fn markRing(c: *const Ctx, ring: Ring) Allocator.Error!void {
        if (!c.markers) return;
        assert(c.out.len() > 0);
        assert(ring.xs.len >= 3);
        c.s.points.clearRetainingCapacity();
        try marker.ringInto(c.gpa, ring, &c.s.points);
        try c.out.setMarker(c.gpa, c.out.len() - 1, .{ .shape = .polygon, .points = c.s.points.items });
    }

    /// Marks the row just pushed by the edge pair of `poly`'s rings that
    /// `want` (`width` or `notch`) finds, when it lies exactly `d2` apart:
    /// the edges the kind measured across. Otherwise the row keeps its
    /// point alone.
    pub fn markPair(c: *const Ctx, poly: Polygon, want: marker.Want, d2: DbuArea) Allocator.Error!void {
        if (!c.markers) return;
        assert(c.out.len() > 0);
        assert(want == .width or want == .notch);
        const rings = &c.s.rings;
        rings.clearRetainingCapacity();
        for (0..poly.ringCount()) |k| try rings.append(c.gpa, poly.ring(@intCast(k)));
        // `isqrt(d2) + 1` is beyond `d2`'s distance: the pair is in reach.
        const found = try marker.edgePairNear(&c.s.search, c.gpa, rings.items, rings.items, want, geom.ops.isqrt(d2) + 1) orelse return;
        if (found.d2 != d2) return;
        try c.out.setMarker(c.gpa, c.out.len() - 1, .{ .shape = .edge_pair, .points = &found.points });
    }
};

/// `fitRectsInto`'s buffers, for one merged figure at a time.
const Fit = struct {
    figure: ValidatedLayer = .empty,
    frame: ValidatedLayer = .empty,
    layer: ValidatedLayer = .empty,
    scratch: ValidatedLayer = .empty,
    boxes: std.ArrayList(Bbox) = .empty,
    start: std.ArrayList(u32) = .empty,

    fn deinit(f: *Fit, gpa: Allocator) void {
        inline for (.{ &f.figure, &f.frame, &f.layer, &f.scratch, &f.boxes, &f.start }) |x| x.deinit(gpa);
    }

    /// The boxes inside `figure`, whose bounding box is `extent`, into
    /// `boxes`.
    fn figureInto(f: *Fit, gpa: Allocator, extent: Bbox, w: Dbu, h: Dbu) Error!void {
        const kx = w - 1;
        const ky = h - 1;
        if (kx == 0 and ky == 0) return geom.rects.decomposeInto(gpa, &f.figure, &f.boxes, &f.start);
        // ponytail: a frame clamped at the coordinate domain's edge erodes shapes
        // touching it; layouts never reach 2^40.
        try boxesLayer(gpa, &.{.{ .xlo = clamped(extent.xlo - kx), .ylo = clamped(extent.ylo - ky), .xhi = clamped(extent.xhi + kx), .yhi = clamped(extent.yhi + ky) }}, &f.frame);
        // Anchors p where p + [0, kx] x [0, ky] leaves the figure: the
        // complement dragged left by kx and down by ky.
        try geom.boolean.subtractionInto(gpa, &f.frame, &f.figure, &f.scratch);
        try geom.rects.decomposeInto(gpa, &f.scratch, &f.boxes, &f.start);
        for (f.boxes.items) |*r| {
            r.xlo = clamped(r.xlo - kx);
            r.ylo = clamped(r.ylo - ky);
        }
        try boxesLayer(gpa, f.boxes.items, &f.layer);
        try geom.boolean.subtractionInto(gpa, &f.frame, &f.layer, &f.scratch);
        try geom.rects.decomposeInto(gpa, &f.scratch, &f.boxes, &f.start);
        for (f.boxes.items) |*r| {
            r.xhi = clamped(r.xhi + kx);
            r.yhi = clamped(r.yhi + ky);
        }
        try boxesLayer(gpa, f.boxes.items, &f.layer);
        try geom.derive.mergeInto(gpa, &f.layer, &f.scratch);
        try geom.rects.decomposeInto(gpa, &f.scratch, &f.boxes, &f.start);
    }
};

/// A run that examined `examined` items.
pub fn ran(examined: u64) report.Verdict {
    return .{ .outcome = .ran, .examined = examined };
}

/// `layer` validated (rectilinear) and merged into `s.p.layer_out`, with the
/// lowest drawn row under each figure in `s.owners`; false (refused) when
/// it does not validate.
pub fn mergedOwners(c: *const Ctx, layer: LayerId) Error!bool {
    const s = c.s;
    const drawn = try s.p.validated.get(c.gpa, c.store, layer) orelse return false;
    try geom.derive.mergeInto(c.gpa, drawn, &s.p.layer_out);
    try s.p.rects_a.build(c.gpa, c.store, layer, drawn);
    try rects.ownersOfInto(c.gpa, &s.p.layer_out, &s.p.rects_a, &s.owners);
    return true;
}

/// The parts of a rectilinear layer at least `w` wide, as disjoint
/// rectangles: the union of every axis-aligned `w` square inside the merged
/// layer (KLayout `sized(-w/2).sized(w/2)`). Eroding by a `w - 1` square
/// leaves a positive-area anchor exactly where a `w` square fits on the
/// grid, so a shape exactly `w` wide counts as wide.
pub fn wideRectsInto(gpa: Allocator, drawn: *const ValidatedLayer, w: Dbu, out: *std.ArrayList(Bbox)) Error!void {
    return fitRectsInto(gpa, drawn, w, w, out);
}

/// The union of every axis-aligned `w` by `h` box (`w` along x) inside the
/// merged rectilinear layer, as disjoint rectangles; empty where none fits.
/// `wideRectsInto` is the square case (LEF58_AREA `EXCEPTMINSIZE` reads the
/// rest). A box lies inside one merged figure, so each figure is read alone:
/// one too small to hold a box costs nothing, a rectangle is its own answer,
/// and the working memory is the largest figure's, not the layer's.
pub fn fitRectsInto(gpa: Allocator, drawn: *const ValidatedLayer, w: Dbu, h: Dbu, out: *std.ArrayList(Bbox)) Error!void {
    assert(w > 0);
    assert(h > 0);
    out.clearRetainingCapacity();
    var figures: ValidatedLayer = .empty;
    defer figures.deinit(gpa);
    try geom.derive.mergeInto(gpa, drawn, &figures);
    var fit: Fit = .{};
    defer fit.deinit(gpa);
    for (figures.bboxes(), 0..) |b, k| {
        if (b.xhi - b.xlo < w or b.yhi - b.ylo < h) continue;
        const figure = figures.get(@intCast(k));
        if (figure.ringCount() == 1 and figure.outer().xs.len == 4) {
            try out.append(gpa, b);
            continue;
        }
        try figures.copyPolygonInto(gpa, @intCast(k), &fit.figure);
        try fit.figureInto(gpa, b, w, h);
        try out.appendSlice(gpa, fit.boxes.items);
    }
}

/// Boxes, possibly overlapping, as one validated layer; no boxes, an empty
/// layer.
pub fn boxesLayer(gpa: Allocator, boxes: []const Bbox, out: *ValidatedLayer) Error!void {
    if (boxes.len == 0) {
        out.clear();
        return;
    }
    return geom.derive.boxesInto(gpa, boxes, out);
}

// ---- private ----

fn clamped(v: i64) Dbu {
    return std.math.clamp(v, -geom.max_abs_dbu, geom.max_abs_dbu);
}

// ---- tests ----

test "the boxes a layer holds are found cell by cell" {
    // Oracle: brute force on a grid of unit cells: a cell is wanted exactly
    // when some `w` by `h` box of drawn cells covers it. Random layers of 14
    // boxes, abutting, overlapping, meeting at corners and holding holes;
    // and first a ring 4 wide round a hole of 12 with an 8 square in it: of
    // these the square alone holds the 5 box.
    const gpa = std.testing.allocator;
    const n = 20;
    var random: std.Random.DefaultPrng = .init(11);
    const r = random.random();
    var drawn: ValidatedLayer = .empty;
    defer drawn.deinit(gpa);
    var got: std.ArrayList(Bbox) = .empty;
    defer got.deinit(gpa);
    var held: u32 = 0;
    const ring = [_]Bbox{ cells(0, 0, 20, 4), cells(0, 16, 20, 20), cells(0, 4, 4, 16), cells(16, 4, 20, 16), cells(6, 6, 14, 14) };
    for (0..61) |round| {
        var on: [n][n]bool = @splat(@splat(false));
        var boxes: [14]Bbox = undefined;
        for (&boxes, 0..) |*b, i| {
            const x = r.intRangeLessThan(i64, 0, n - 7);
            const y = r.intRangeLessThan(i64, 0, n - 7);
            b.* = if (round == 0) ring[i % ring.len] else cells(x, y, x + r.intRangeAtMost(i64, 1, 7), y + r.intRangeAtMost(i64, 1, 7));
            for (@intCast(b.ylo)..@intCast(b.yhi)) |cy| for (@intCast(b.xlo)..@intCast(b.xhi)) |cx| {
                on[cy][cx] = true;
            };
        }
        try boxesLayer(gpa, &boxes, &drawn);
        for ([_][2]usize{ .{ 1, 1 }, .{ 2, 2 }, .{ 3, 3 }, .{ 5, 5 }, .{ 4, 2 }, .{ 1, 6 } }) |size| {
            var want: [n][n]u8 = @splat(@splat(0));
            for (0..n + 1 - size[1]) |y| for (0..n + 1 - size[0]) |x| {
                const full = for (y..y + size[1]) |cy| {
                    if (std.mem.findScalar(bool, on[cy][x..][0..size[0]], false) != null) break false;
                } else true;
                if (full) for (y..y + size[1]) |cy| @memset(want[cy][x..][0..size[0]], 1);
            };
            var count: [n][n]u8 = @splat(@splat(0));
            try fitRectsInto(gpa, &drawn, @intCast(size[0]), @intCast(size[1]), &got);
            for (got.items) |b| for (@intCast(b.ylo)..@intCast(b.yhi)) |cy| for (@intCast(b.xlo)..@intCast(b.xhi)) |cx| {
                count[cy][cx] += 1;
            };
            // Equal counts: the same cells, and no two rectangles overlap.
            try std.testing.expectEqualDeep(want, count);
            held += @intCast(got.items.len);
        }
    }
    try std.testing.expect(held > 0);
}

fn cells(xlo: i64, ylo: i64, xhi: i64, yhi: i64) Bbox {
    return .{ .xlo = xlo, .ylo = ylo, .xhi = xhi, .yhi = yhi };
}
