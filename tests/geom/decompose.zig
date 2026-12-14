//! Multi-patterning decomposition (D43, D40): the LELE split and its odd
//! cycles against a brute-force 2^n colouring and a certificate check, the
//! masks against the layer they split, and the SADP parts against
//! hand-derived regions and the identity lines = (mandrel or trim) not
//! spacer.

const std = @import("std");
const testing = std.testing;
const geom = @import("geom");
const fx = @import("fixture.zig");
const gpa = fx.gpa;
const derive = geom.derive;
const Bbox = geom.Bbox;
const DbuArea = geom.DbuArea;
const ValidatedLayer = geom.ValidatedLayer;
const Rng = @import("testgen").Rng;

const Box = [4]i64;

/// The most figures a component may have for the 2^n reference.
const max_brute = 16;

// ---- private ----

fn boxRing(b: Box) [4][2]i64 {
    return .{ .{ b[0], b[1] }, .{ b[2], b[1] }, .{ b[2], b[3] }, .{ b[0], b[3] } };
}

/// A merged layer of CCW rectangles.
fn rects(boxes: []const Box) !ValidatedLayer {
    const rings = try gpa.alloc([4][2]i64, boxes.len);
    defer gpa.free(rings);
    const refs = try gpa.alloc([]const [2]i64, boxes.len);
    defer gpa.free(refs);
    for (boxes, rings, refs) |b, *r, *ref| {
        r.* = boxRing(b);
        ref.* = r;
    }
    return fx.layerOf(refs, .rectilinear, true);
}

/// The two regions are one: neither has area the other lacks.
fn same(got: *const ValidatedLayer, want: *const ValidatedLayer) !void {
    var d = try fx.run(.not, got, want);
    defer d.deinit(gpa);
    try testing.expectEqual(@as(DbuArea, 0), fx.totalArea(&d));
    var e = try fx.run(.not, want, got);
    defer e.deinit(gpa);
    try testing.expectEqual(@as(DbuArea, 0), fx.totalArea(&e));
}

/// The area two regions share.
fn shared(a: *const ValidatedLayer, b: *const ValidatedLayer) !DbuArea {
    var both = try fx.run(.@"and", a, b);
    defer both.deinit(gpa);
    return fx.totalArea(&both);
}

/// The squared distance between two disjoint boxes, by the box formula
/// (not the edge-against-edge search `nearPairsInto` runs).
fn boxGap2(p: Bbox, q: Bbox) DbuArea {
    const dx = @max(0, @max(p.xlo - q.xhi, q.xlo - p.xhi));
    const dy = @max(0, @max(p.ylo - q.yhi, q.ylo - p.yhi));
    return geom.mulWide(dx, dx) + geom.mulWide(dy, dy);
}

/// Index of the figure whose box is `b`.
fn figureOf(l: *const ValidatedLayer, b: Box) !u32 {
    for (l.bboxes(), 0..) |q, i| {
        if (q.xlo == b[0] and q.ylo == b[1] and q.xhi == b[2] and q.yhi == b[3]) return @intCast(i);
    }
    return error.TestUnexpectedResult;
}

/// Up to `n` random rectangles in `[0, span)²`, each at least `gap` apart
/// from the others in both axes' larger separation (the L∞ gap).
fn randomRects(rng: *Rng, n: usize, span: i64, gap: i64, out: *std.ArrayList(Box)) !void {
    out.clearRetainingCapacity();
    // Bounded: a fixed number of draws, each kept or dropped.
    for (0..4 * n) |_| {
        if (out.items.len == n) break;
        const w = rng.range(2, 20);
        const h = rng.range(2, 20);
        const x = rng.range(0, span - w);
        const y = rng.range(0, span - h);
        const b: Box = .{ x, y, x + w, y + h };
        const clear = for (out.items) |o| {
            if (b[0] < o[2] + gap and o[0] < b[2] + gap and b[1] < o[3] + gap and o[1] < b[3] + gap) break false;
        } else true;
        if (clear) try out.append(gpa, b);
    }
}

/// Union-find root, halving the path.
fn rootOf(parent: []u32, x0: u32) u32 {
    var x = x0;
    // Bounded: each step moves to a strictly older root.
    while (parent[x] != x) {
        parent[x] = parent[parent[x]];
        x = parent[x];
    }
    return x;
}

/// Whether any of the `2^members.len` splits of the component keeps every
/// edge's two figures on different masks.
fn twoColourable(members: []const u32, edges: []const [2]u32) bool {
    std.debug.assert(members.len <= max_brute);
    const total = @as(u32, 1) << @intCast(members.len);
    for (0..total) |bits| {
        const ok = for (edges) |e| {
            const ia = std.mem.indexOfScalar(u32, members, e[0]) orelse continue;
            const ib = std.mem.indexOfScalar(u32, members, e[1]) orelse continue;
            if ((bits >> @intCast(ia)) & 1 == (bits >> @intCast(ib)) & 1) break false;
        } else true;
        if (ok) return true;
    }
    return false;
}

// ---- tests ----

test "LELE: an odd triangle is one conflict named by its cycle, and its widest edge is the hint" {
    // Oracle: hand-derived. A, B, C pairwise under 30 apart (A-B 20, B-C 25,
    // A-C 27): a triangle no two masks split; A-C, the widest, needs the
    // least widening. D and E 15 apart split; F stands alone.
    const a: Box = .{ 0, 0, 10, 98 };
    const b: Box = .{ 30, 0, 40, 100 };
    const c: Box = .{ 0, 125, 40, 135 };
    const d: Box = .{ 200, 0, 210, 100 };
    const e: Box = .{ 225, 0, 235, 100 };
    const f: Box = .{ 400, 0, 410, 10 };
    var l = try rects(&.{ a, b, c, d, e, f });
    defer l.deinit(gpa);
    var out: derive.Conflicts = .{};
    defer out.deinit(gpa);
    try derive.leleInto(gpa, &l, 30, &out);
    try testing.expectEqual(@as(u32, 1), out.count());
    const ia = try figureOf(&l, a);
    const ib = try figureOf(&l, b);
    const ic = try figureOf(&l, c);
    const cyc = out.cycle(0);
    try testing.expectEqual(@as(usize, 3), cyc.len);
    for ([_]u32{ ia, ib, ic }) |want| try testing.expect(std.mem.indexOfScalar(u32, cyc, want) != null);
    var gaps: [3]DbuArea = undefined;
    @memcpy(&gaps, out.gaps(0));
    std.mem.sortUnstable(DbuArea, &gaps, {}, std.sort.asc(DbuArea));
    try testing.expectEqualSlices(DbuArea, &.{ 400, 625, 729 }, &gaps);
    const h = out.hint.items[0];
    const ends = [2]u32{ cyc[h], cyc[(h + 1) % 3] };
    try testing.expect(std.mem.indexOfScalar(u32, &ends, ia) != null and std.mem.indexOfScalar(u32, &ends, ic) != null);
    try testing.expectEqual(@as(DbuArea, 729), out.gaps(0)[h]);
    const m = out.mask.items;
    try testing.expectEqual(@as(u8, 0), m[ia]);
    try testing.expectEqual(@as(u8, 1), m[ib]);
    try testing.expectEqual(@as(u8, 1), m[ic]);
    try testing.expectEqual(@as(u8, 0), m[try figureOf(&l, d)]);
    try testing.expectEqual(@as(u8, 1), m[try figureOf(&l, e)]);
    try testing.expectEqual(@as(u8, 0), m[try figureOf(&l, f)]);
}

test "LELE: the two masks are the layer, disjoint, and mask 0 holds each component's lowest figure" {
    // Oracle: a round trip by boolean area: mask 0 or mask 1 is the layer,
    // mask 0 and mask 1 is empty; mask 0 is A, D and F by hand.
    const boxes = [_]Box{ .{ 0, 0, 10, 98 }, .{ 30, 0, 40, 100 }, .{ 0, 125, 40, 135 }, .{ 200, 0, 210, 100 }, .{ 225, 0, 235, 100 }, .{ 400, 0, 410, 10 } };
    var l = try rects(&boxes);
    defer l.deinit(gpa);
    var m0: ValidatedLayer = .empty;
    defer m0.deinit(gpa);
    var m1: ValidatedLayer = .empty;
    defer m1.deinit(gpa);
    try derive.leleMaskInto(gpa, &l, 30, 0, &m0);
    try derive.leleMaskInto(gpa, &l, 30, 1, &m1);
    var both = try fx.run(.@"or", &m0, &m1);
    defer both.deinit(gpa);
    try same(&both, &l);
    try testing.expectEqual(@as(DbuArea, 0), try shared(&m0, &m1));
    var want0 = try rects(&.{ boxes[0], boxes[3], boxes[5] });
    defer want0.deinit(gpa);
    try same(&m0, &want0);
}

test "LELE: the conflicts are the components no two-colouring splits, each cycle a certificate" {
    // Oracle: a brute-force reference: the conflict graph from the box gap
    // formula, components by union-find, and all 2^n splits of each
    // (n <= 16) tried; the conflict set must match. Each reported cycle is
    // checked on its own: odd, at least 3 distinct figures, every edge a
    // reference edge whose squared gap it states, its hint the widest edge.
    // Every component reported clean holds a split with no joined pair on
    // one mask.
    var rng = Rng.init(0x2043);
    var boxes: std.ArrayList(Box) = .empty;
    defer boxes.deinit(gpa);
    var edges: std.ArrayList([2]u32) = .empty;
    defer edges.deinit(gpa);
    var near: std.ArrayList(derive.Near) = .empty;
    defer near.deinit(gpa);
    var conflicted: usize = 0;
    var clean: usize = 0;
    for (0..150) |_| {
        try randomRects(&rng, @intCast(rng.range(2, 13)), 80, 1, &boxes);
        var l = try rects(boxes.items);
        defer l.deinit(gpa);
        const n = l.len();
        const space = rng.range(1, 30);
        const space2 = geom.mulWide(space, space);
        const bb = l.bboxes();
        edges.clearRetainingCapacity();
        for (0..n) |i| for (i + 1..n) |j| {
            if (boxGap2(bb[i], bb[j]) < space2) try edges.append(gpa, .{ @intCast(i), @intCast(j) });
        };
        // The near pairs are the reference edges with their gaps.
        try derive.nearPairsInto(gpa, &l, space, &near);
        try testing.expectEqual(edges.items.len, near.items.len);
        for (edges.items, near.items) |e, got| {
            try testing.expectEqual(e[0], got.a);
            try testing.expectEqual(e[1], got.b);
            try testing.expectEqual(boxGap2(bb[e[0]], bb[e[1]]), got.gap2);
        }
        var parent: [16]u32 = undefined;
        for (parent[0..n], 0..) |*p, i| p.* = @intCast(i);
        for (edges.items) |e| {
            const ra = rootOf(parent[0..n], e[0]);
            const rb = rootOf(parent[0..n], e[1]);
            parent[@max(ra, rb)] = @min(ra, rb);
        }
        var out: derive.Conflicts = .{};
        defer out.deinit(gpa);
        try derive.leleInto(gpa, &l, space, &out);
        var reported: [16]bool = @splat(false);
        for (0..out.count()) |k| {
            const cyc = out.cycle(@intCast(k));
            const gaps = out.gaps(@intCast(k));
            try testing.expect(cyc.len >= 3 and cyc.len % 2 == 1);
            var widest: DbuArea = 0;
            for (cyc, gaps, 0..) |x, g, i| {
                const y = cyc[(i + 1) % cyc.len];
                try testing.expectEqual(@as(usize, 1), std.mem.count(u32, cyc, &.{x}));
                try testing.expectEqual(boxGap2(bb[x], bb[y]), g);
                try testing.expect(g < space2);
                widest = @max(widest, g);
            }
            try testing.expectEqual(widest, gaps[out.hint.items[k]]);
            const root = rootOf(parent[0..n], cyc[0]);
            try testing.expect(!reported[root]);
            reported[root] = true;
        }
        var members: std.ArrayList(u32) = .empty;
        defer members.deinit(gpa);
        for (0..n) |r| if (rootOf(parent[0..n], @intCast(r)) == r) {
            members.clearRetainingCapacity();
            for (0..n) |x| if (rootOf(parent[0..n], @intCast(x)) == r) try members.append(gpa, @intCast(x));
            const splits = twoColourable(members.items, edges.items);
            try testing.expectEqual(!splits, reported[r]);
            if (splits) {
                clean += 1;
                for (edges.items) |e| if (rootOf(parent[0..n], e[0]) == r) try testing.expect(out.mask.items[e[0]] != out.mask.items[e[1]]);
            } else conflicted += 1;
        };
    }
    try testing.expect(conflicted > 20 and clean > 100);
}

test "SADP: three lines split into mandrel, gap, spacer and trim as derived by hand" {
    // Oracle: hand-derived (Xiao, ISPD 2012, the SID flow). L0 y 0-10, L1
    // y 30-40 (20 from L0: under `different` 25, the other side), L2 y
    // 70-80 (30 from L1: under `same` 40, L1's side). Mandrel L0; spacer
    // [-20, 120] x [-20, 30] less L0 (6000); trim L1, L2 and L1 grown by 5
    // on the spacer, [-5, 105] x [25, 30] (2550); (mandrel or trim) not
    // spacer is the layer.
    const l0: Box = .{ 0, 0, 100, 10 };
    const l1: Box = .{ 0, 30, 100, 40 };
    const l2: Box = .{ 0, 70, 100, 80 };
    var l = try rects(&.{ l0, l1, l2 });
    defer l.deinit(gpa);
    var parts: [4]ValidatedLayer = .{ .empty, .empty, .empty, .empty };
    defer for (&parts) |*p| p.deinit(gpa);
    for (&parts, [_]derive.SadpPart{ .mandrel, .gap, .spacer, .trim }) |*p, part| try derive.sadpInto(gpa, &l, part, 25, 40, 20, 5, p);
    var want_mandrel = try rects(&.{l0});
    defer want_mandrel.deinit(gpa);
    try same(&parts[0], &want_mandrel);
    var want_gap = try rects(&.{ l1, l2 });
    defer want_gap.deinit(gpa);
    try same(&parts[1], &want_gap);
    var hull = try rects(&.{.{ -20, -20, 120, 30 }});
    defer hull.deinit(gpa);
    var want_spacer = try fx.run(.not, &hull, &want_mandrel);
    defer want_spacer.deinit(gpa);
    try same(&parts[2], &want_spacer);
    try testing.expectEqual(@as(DbuArea, 6000), fx.totalArea(&parts[2]));
    var want_trim = try rects(&.{ l1, l2, .{ -5, 25, 105, 30 } });
    defer want_trim.deinit(gpa);
    try same(&parts[3], &want_trim);
    try testing.expectEqual(@as(DbuArea, 2550), fx.totalArea(&parts[3]));
    var printed = try fx.run(.@"or", &parts[0], &parts[3]);
    defer printed.deinit(gpa);
    var lines = try fx.run(.not, &printed, &parts[2]);
    defer lines.deinit(gpa);
    try same(&lines, &l);
}

test "SADP: a bent mandrel's spacer follows the bend, and a line in its corner is trimmed into it" {
    // Oracle: hand-derived. The L of arms 100 by 10 grown by 20 is
    // 140 x 50 plus 50 x 90 (11500), less the L (1900): spacer 9600. The
    // line G at [30, 100] x [30, 40] is 20 from both arms (the other side);
    // G grown by 5 meets the spacer in [25, 105] x [25, 30] and
    // [25, 30] x [30, 45]: trim 700 + 400 + 75.
    const ell: []const [2]i64 = &.{ .{ 0, 0 }, .{ 100, 0 }, .{ 100, 10 }, .{ 10, 10 }, .{ 10, 100 }, .{ 0, 100 } };
    const g = boxRing(.{ 30, 30, 100, 40 });
    var l = try fx.layerOf(&.{ ell, &g }, .rectilinear, true);
    defer l.deinit(gpa);
    var parts: [4]ValidatedLayer = .{ .empty, .empty, .empty, .empty };
    defer for (&parts) |*p| p.deinit(gpa);
    for (&parts, [_]derive.SadpPart{ .mandrel, .gap, .spacer, .trim }) |*p, part| try derive.sadpInto(gpa, &l, part, 25, 40, 20, 5, p);
    try testing.expectEqual(@as(DbuArea, 1900), fx.totalArea(&parts[0]));
    try testing.expectEqual(@as(DbuArea, 700), fx.totalArea(&parts[1]));
    try testing.expectEqual(@as(DbuArea, 9600), fx.totalArea(&parts[2]));
    try testing.expectEqual(@as(DbuArea, 1175), fx.totalArea(&parts[3]));
    var printed = try fx.run(.@"or", &parts[0], &parts[3]);
    defer printed.deinit(gpa);
    var lines = try fx.run(.not, &printed, &parts[2]);
    defer lines.deinit(gpa);
    try same(&lines, &l);
}

test "SADP: on random lines the sides split the layer and (mandrel or trim) not spacer prints it" {
    // Oracle: a metamorphic identity by boolean area, on layouts whose
    // figures stand at least the spacer width apart (L∞): mandrel or gap is
    // the layer, mandrel and gap share nothing, trim holds the gap figures
    // and adds only spacer, and (mandrel or trim) not spacer is the layer.
    var rng = Rng.init(0x2040);
    var boxes: std.ArrayList(Box) = .empty;
    defer boxes.deinit(gpa);
    var split_any: usize = 0;
    for (0..60) |_| {
        const spacer = rng.range(2, 12);
        try randomRects(&rng, @intCast(rng.range(1, 10)), 120, spacer, &boxes);
        var l = try rects(boxes.items);
        defer l.deinit(gpa);
        const different = spacer + rng.range(1, 10);
        const same_space = different + rng.range(0, 20);
        const overlay = rng.range(0, spacer + 1);
        var parts: [4]ValidatedLayer = .{ .empty, .empty, .empty, .empty };
        defer for (&parts) |*p| p.deinit(gpa);
        for (&parts, [_]derive.SadpPart{ .mandrel, .gap, .spacer, .trim }) |*p, part| try derive.sadpInto(gpa, &l, part, different, same_space, spacer, overlay, p);
        var sides = try fx.run(.@"or", &parts[0], &parts[1]);
        defer sides.deinit(gpa);
        try same(&sides, &l);
        try testing.expectEqual(@as(DbuArea, 0), try shared(&parts[0], &parts[1]));
        try testing.expectEqual(fx.totalArea(&parts[1]), try shared(&parts[3], &parts[1]));
        var extra = try fx.run(.not, &parts[3], &parts[1]);
        defer extra.deinit(gpa);
        try testing.expectEqual(fx.totalArea(&extra), try shared(&extra, &parts[2]));
        var printed = try fx.run(.@"or", &parts[0], &parts[3]);
        defer printed.deinit(gpa);
        var lines = try fx.run(.not, &printed, &parts[2]);
        defer lines.deinit(gpa);
        try same(&lines, &l);
        split_any += @intFromBool(parts[1].len() > 0);
    }
    try testing.expect(split_any > 10);
}
