//! An enclosure rule reads an inner polygon against the edges of its host
//! near it, and against the whole host only to report it. Held to the scan
//! it replaced: every inner polygon read against every edge of its merged
//! host, in each mode, on random hosts of overlapping bars with holes
//! and notches, and cuts inside them, on their sides and at their corners.

const std = @import("std");
const geom = @import("geom");
const check = @import("check");
const testgen = @import("testgen");
const common = @import("common.zig");
const gpa = common.gpa;
const prop = testgen.prop;
const Rng = testgen.Rng;
const Rule = check.drc.Rule;
const Mode = check.drc.overlay.strips.Mode;
const ValidatedLayer = geom.ValidatedLayer;
const LayoutBuilder = testgen.shapes.LayoutBuilder;
const LayerRect = prop.LayerRect;

/// The limits each layout is held to, from none to past every margin.
const limits = [_]i64{ 0, 1, 3, 7, 40 };

/// The limit `seen` is counted at, one of `limits`.
const counted = 3;

/// How many cuts of a run had no host edge within the counted limit, and
/// how many edges near one lay on a hole and touched it, or met it at a
/// corner or off one.
var seen: struct { past: u32 = 0, hole: u32 = 0, corner: u32 = 0 } = .{};

// ---- private ----

fn ruleOf(mode: Mode, limit: i64) Rule {
    return switch (mode) {
        .every_side => .{ .min_enclosure = .{ .outer = common.b, .inner = common.a, .limit = limit } },
        .opposite => .{ .asymmetric_enclosure = .{ .outer = common.b, .inner = common.a, .limit = limit } },
        .adjacent => .{ .adjacent_enclosure = .{ .outer = common.b, .inner = common.a, .limit = limit } },
        .non_coincident => .{ .noncoincident_enclosure = .{ .outer = common.b, .inner = common.a, .limit = limit } },
        .full_width => .{ .full_width = .{ .outer = common.b, .inner = common.a } },
    };
}

/// Bars on a 40 by 40 field as the host, every other field with four of
/// them round a hole, and small boxes as cuts, half of them set against a
/// side or a corner of a bar.
fn generate(arena: std.mem.Allocator, rng: *Rng) std.mem.Allocator.Error![]const LayerRect {
    var out: std.ArrayList(LayerRect) = .empty;
    if (rng.below(2) == 0) {
        const x: i64 = @intCast(rng.below(8));
        const y: i64 = @intCast(rng.below(8));
        const t: i64 = @intCast(2 + rng.below(8));
        const far: i64 = @intCast(20 + rng.below(12));
        for ([_][4]i64{ .{ x, y, x + far, y + t }, .{ x, y + far - t, x + far, y + far }, .{ x, y, x + t, y + far }, .{ x + far - t, y, x + far, y + far } }) |box| try out.append(arena, .{ .layer = 1, .box = box });
    }
    for (0..2 + rng.below(6)) |_| try out.append(arena, .{ .layer = 1, .box = boxOf(rng, 30) });
    const hosts = out.items.len;
    for (0..1 + rng.below(6)) |_| {
        var cut = boxOf(rng, 5);
        const bar = out.items[rng.below(hosts)].box;
        // On a side of `bar` along each axis picked, within it.
        for (0..2) |axis| if (rng.below(2) == 0) {
            const size = cut[axis + 2] - cut[axis];
            const lo = if (rng.below(2) == 0) bar[axis] else bar[axis + 2] - size;
            cut[axis] = lo;
            cut[axis + 2] = lo + size;
        };
        try out.append(arena, .{ .layer = 0, .box = cut });
    }
    return out.items;
}

fn boxOf(rng: *Rng, most: u64) [4]i64 {
    const x: i64 = @intCast(rng.below(36));
    const y: i64 = @intCast(rng.below(36));
    return .{ x, y, x + @as(i64, @intCast(1 + rng.below(most))), y + @as(i64, @intCast(1 + rng.below(most))) };
}

/// Counts what the nearest edge of `host` to `cut` is (`seen`).
fn classify(cut: geom.Bbox, host: geom.Polygon) void {
    var least: i64 = std.math.maxInt(i64);
    for (0..host.ringCount()) |r| {
        const ring = host.ring(@intCast(r));
        for (0..ring.xs.len) |i| {
            const e = geom.ops.ringEdge(ring.xs, ring.ys, i);
            const dx = @max(0, @min(e.a.x, e.b.x) - cut.xhi, cut.xlo - @max(e.a.x, e.b.x));
            const dy = @max(0, @min(e.a.y, e.b.y) - cut.yhi, cut.ylo - @max(e.a.y, e.b.y));
            least = @min(least, dx * dx + dy * dy);
            seen.hole += @intFromBool(r > 0 and dx + dy == 0);
            const on_corner = (e.a.x == cut.xlo or e.a.x == cut.xhi) and (e.a.y == cut.ylo or e.a.y == cut.yhi);
            seen.corner += @intFromBool(on_corner or (dx > 0 and dy > 0 and dx <= counted and dy <= counted));
        }
    }
    seen.past += @intFromBool(least > counted * counted);
}

/// What the scan of the whole host reads for `inner`; null where the rule
/// is met.
fn scanned(inner: geom.Polygon, mine: []const geom.Bbox, hosts: *const ValidatedLayer, host_rects: *const std.ArrayList(geom.Bbox), start: *const std.ArrayList(u32), mode: Mode, limit: i64) ?i64 {
    const area = geom.rects.coveredArea(mine);
    for (0..hosts.len()) |f| {
        var covered: geom.DbuArea = 0;
        for (mine) |box| covered += geom.rects.clippedArea(host_rects.items[start.items[f]..start.items[f + 1]], box);
        if (covered != area) continue;
        if (mode == .every_side and limit == counted) classify(inner.bbox(), hosts.get(@intCast(f)));
        const value = check.drc.overlay.strips.enclosureOf(inner, mine, .{ .whole = hosts.get(@intCast(f)) }, mode).value;
        const met = if (mode == .full_width) value == 0 else value >= limit;
        return if (met) null else @min(value, geom.max_abs_dbu);
    }
    // No host: `full_width` leaves it to another rule.
    return if (mode == .full_width or limit == 0) null else 0;
}

fn near(arena: std.mem.Allocator, shapes: []const LayerRect, why: *prop.Why) anyerror!void {
    var lb = LayoutBuilder.init(2);
    for (shapes) |s| _ = try lb.rect(gpa, s.layer, s.box[0], s.box[1], s.box[2], s.box[3]);
    var built = try common.finish(&lb);
    defer built.deinit();
    var drawn: [2]ValidatedLayer = .{ .empty, .empty };
    for (&drawn, 0..) |*d, l| {
        if (try geom.view.validateLayer(arena, &built.store, @fromBackingInt(@intCast(l)), .rectilinear, d) != null) return error.TestInvalidDrawing;
    }
    var hosts: ValidatedLayer = .empty;
    try geom.derive.mergeInto(arena, &drawn[1], &hosts);
    var host_rects: std.ArrayList(geom.Bbox) = .empty;
    var host_start: std.ArrayList(u32) = .empty;
    try geom.rects.decomposeInto(arena, &hosts, &host_rects, &host_start);
    var inner_rects: std.ArrayList(geom.Bbox) = .empty;
    var inner_start: std.ArrayList(u32) = .empty;
    try geom.rects.decomposeInto(arena, &drawn[0], &inner_rects, &inner_start);
    for (std.enums.values(Mode)) |mode| for (limits) |limit| {
        var sink: common.Sink = .{};
        defer sink.deinit();
        try common.runRules(&sink, &built.store, &common.single(ruleOf(mode, limit)));
        var at: u32 = 0;
        for (0..drawn[0].len()) |i| {
            const inner = drawn[0].get(@intCast(i));
            const mine = inner_rects.items[inner_start.items[i]..inner_start.items[i + 1]];
            const want = scanned(inner, mine, &hosts, &host_rects, &host_start, mode, limit) orelse continue;
            if (at == sink.out.len()) return why.fail("{t} {d}: cut {d} reads {d}, not reported", .{ mode, limit, i, want });
            const got = sink.out.get(at);
            if (got.shape_a != inner.provenance() or got.measured.exact() != want)
                return why.fail("{t} {d}: cut {d} reads {d}, reported row {d} at {d}", .{ mode, limit, i, want, @backingInt(got.shape_a), got.measured.exact() });
            at += 1;
        }
        if (at != sink.out.len()) return why.fail("{t} {d}: {d} reported, wanted {d}", .{ mode, limit, sink.out.len(), at });
    };
}

// ---- tests ----

test "an enclosure read from the edges near a cut is the whole host's" {
    // Oracle: reference implementation, the former scan (header).
    seen = .{};
    try prop.check(gpa, []const LayerRect, "enclosure_near", 300, &.{}, generate, prop.shrinkRects, near);
    // The three ways a reach can go wrong, each met often.
    try std.testing.expect(seen.past >= 20 and seen.hole >= 20 and seen.corner >= 20);
}
