//! The certificate for short isolation at any size (catalog LVS-005; gap
//! report L02): on random rectangle layouts over two metals and a via
//! layer, every route listed is a real chain of touching shapes from a
//! VDD shape to a VSS shape, the routes share no shape, removing the cut
//! leaves no path (k routes and a cut of k: both optimal), and the single
//! fixes are exactly the shapes, and the joins, whose removal alone
//! separates the names.
//! The oracle is a flood fill over the rectangles themselves: it never
//! reads the extraction, the store's polygons or the analysis graph.

const std = @import("std");
const testing = std.testing;
const geom = @import("geom");
const StrId = geom.StrId;
const StrTable = geom.StrTable;
const PolyId = geom.PolyId;
const LayerId = geom.LayerId;
const GeometryStore = geom.GeometryStore;
const ingest = @import("ingest");
const Connectivity = ingest.deck.Connectivity;
const Label = ingest.provenance.Label;
const check = @import("check");
const lvs = check.lvs;
const shorts = lvs.shorts;
const report = check.report;
const Violations = report.Violations;
const Violation = report.Violation;
const RuleRun = report.RuleRun;
const topology = check.topology;
const testgen = @import("testgen");
const LayoutBuilder = testgen.shapes.LayoutBuilder;
const Handle = testgen.shapes.Handle;
const Ids = testgen.shapes.Ids;
const gpa = testing.allocator;

const m1: u16 = 0;
const v1: u16 = 1;
const m2: u16 = 2;
const conductors = [_]LayerId{ @fromBackingInt(m1), @fromBackingInt(m2) };
const cuts = [_]LayerId{@fromBackingInt(v1)};
const connects = [_][2]LayerId{.{ @fromBackingInt(m1), @fromBackingInt(m2) }};
const connectivity: Connectivity = .{ .conductors = &conductors, .via_cut = &cuts, .via_connects = &connects, .intra_layer_touch = true };

const shapes_max = 40;
const Rect = [5]i64;
const Set = std.StaticBitSet(shapes_max);

/// Rows of `rule` in order, as rectangle pairs, with their counts and
/// place.
const Step = struct { a: usize, b: ?usize, measured: i128, limit: i128, place: report.Place };

// ---- private ----

/// Rectangles whose low edges are on multiples of 10 and high edges 5 past
/// one: two never share an edge or a corner, so they overlap with area or
/// not at all, and "shares a point" needs no boundary rule.
fn generate(rng: std.Random, out: []Rect) void {
    for (out) |*r| {
        const pick = rng.uintLessThan(u8, 10);
        const layer: u16 = if (pick < 4) m1 else if (pick < 7) m2 else v1;
        const span: i64 = if (layer == v1) 1 else rng.intRangeAtMost(i64, 1, 12);
        const along_x = rng.boolean();
        const x = rng.intRangeAtMost(i64, 0, 12);
        const y = rng.intRangeAtMost(i64, 0, 12);
        const w: i64 = if (layer == v1 or !along_x) 1 else span;
        const h: i64 = if (layer == v1 or along_x) 1 else span;
        r.* = .{ layer, 10 * x, 10 * y, 10 * (x + w - 1) + 5, 10 * (y + h - 1) + 5 };
    }
}

fn overlap(a: Rect, b: Rect) bool {
    return a[1] < b[3] and b[1] < a[3] and a[2] < b[4] and b[2] < a[4];
}

/// The oracle's joins: same conductor layer and overlapping; or a via cut
/// overlapping a conductor, when the cut overlaps a shape of both metals.
fn adjacency(rects: []const Rect, out: []Set) void {
    for (rects, 0..) |a, i| {
        out[i] = .empty;
        for (rects, 0..) |b, j| {
            if (i == j or !overlap(a, b)) continue;
            const joined = if (a[0] != v1 and b[0] != v1) a[0] == b[0] else if (a[0] == v1 and b[0] != v1) lands(rects, i) else if (b[0] == v1 and a[0] != v1) lands(rects, j) else false;
            if (joined) out[i].set(j);
        }
    }
}

fn lands(rects: []const Rect, cut: usize) bool {
    var on: [2]bool = .{ false, false };
    for (rects) |r| if (r[0] != v1 and overlap(r, rects[cut])) {
        on[@intFromBool(r[0] == m2)] = true;
    };
    return on[0] and on[1];
}

/// Whether some shape of `from` reaches some shape of `to` avoiding `removed`.
fn reaches(adj: []const Set, from: Set, to: Set, removed: Set) bool {
    var seen = from.differenceWith(removed);
    var frontier = seen;
    for (0..adj.len) |_| {
        var next: Set = .empty;
        var it = frontier.iterator(.{});
        while (it.next()) |v| next.setUnion(adj[v]);
        next = next.differenceWith(seen).differenceWith(removed);
        if (next.count() == 0) break;
        seen.setUnion(next);
        frontier = next;
    }
    return seen.intersectWith(to).count() > 0;
}

/// The rectangle each store row came from.
fn rectOf(polys: []const PolyId, p: PolyId) usize {
    return std.mem.indexOfScalar(PolyId, polys, p).?;
}

fn stepsOf(out: *const Violations, rule: StrId, polys: []const PolyId, buf: *std.ArrayList(Step)) !void {
    buf.clearRetainingCapacity();
    for (0..out.len()) |row| {
        const v = out.get(@intCast(row));
        if (v.rule != rule) continue;
        const b: ?usize = if (v.shape_b == report.no_shape) null else rectOf(polys, v.shape_b);
        try buf.append(gpa, .{ .a = rectOf(polys, v.shape_a), .b = b, .measured = v.measured.exact(), .limit = v.limit.exact(), .place = out.placeOf(@intCast(row)) });
    }
}

/// Splits route rows into routes, checking each is a chain of joined
/// shapes from `from` to `to`, listed in canonical order route by route
/// and step by step, each row placed as its route's number and step;
/// returns the routes' inner shapes, each asserted on no other route.
fn checkRoutes(steps: []const Step, adj: []const Set, from: Set, to: Set) !struct { routes: u32, inner: Set } {
    var inner: Set = .empty;
    var routes: u32 = 0;
    var at: usize = 0;
    while (at < steps.len) : (routes += 1) {
        const len: usize = @intCast(steps[at].limit);
        try testing.expect(len >= 1 and at + len <= steps.len);
        const route = steps[at .. at + len];
        for (route) |s| {
            const place = s.place.step;
            try testing.expectEqual(routes + 1, place.route);
            try testing.expectEqual(steps[0].place.step.routes, place.routes);
        }
        try testing.expect(from.isSet(route[0].a));
        try testing.expect(to.isSet(route[len - 1].b.?));
        for (route, 1..) |s, i| {
            try testing.expectEqual(@as(i128, @intCast(i)), s.measured);
            try testing.expect(adj[s.a].isSet(s.b.?));
            if (i < len) {
                try testing.expectEqual(s.b.?, route[i].a);
                try testing.expect(!inner.isSet(s.b.?));
                inner.set(s.b.?);
            }
        }
        at += len;
    }
    if (steps.len > 0) try testing.expectEqual(routes, steps[0].place.step.routes);
    return .{ .routes = routes, .inner = inner };
}

/// The last of `candidates` not touching `vdd` that no single shape's
/// removal separates from it, of the last eight; null when none.
fn multiRoute(adj: []const Set, vdd: Set, candidates: []const usize) ?usize {
    var at = candidates.len;
    while (at > 0 and candidates.len - at < 8) {
        at -= 1;
        var to: Set = .empty;
        to.set(candidates[at]);
        var it = vdd.iterator(.{});
        const touching = while (it.next()) |v| {
            if (adj[v].isSet(candidates[at])) break true;
        } else false;
        if (touching) continue;
        const separable = for (0..adj.len) |s| {
            if (vdd.isSet(s) or s == candidates[at]) continue;
            var removed: Set = .empty;
            removed.set(s);
            if (!reaches(adj, vdd, to, removed)) break true;
        } else false;
        if (!separable) return at;
    }
    return null;
}

/// Checks one layout's certificate; returns its outcome: 0 the names'
/// shapes touch, 1 one route, 2 two or more.
fn certify(rects: []const Rect, adj: []const Set, vdd: Set, vss: Set, steps: *std.ArrayList(Step)) !usize {
    var store: GeometryStore = .empty;
    defer store.deinit(gpa);
    var ids: Ids = .{};
    defer ids.deinit(gpa);
    var nets: topology.NetTable = .{};
    defer nets.deinit(gpa);
    const devices: topology.DeviceTable = .{};
    var strings: StrTable = .empty;
    defer strings.deinit(gpa);
    var lb = LayoutBuilder.init(3);
    defer lb.deinit(gpa);
    var handles: [shapes_max]Handle = undefined;
    for (rects, 0..) |r, i| handles[i] = try lb.rect(gpa, @intCast(r[0]), r[1], r[2], r[3], r[4]);
    try lb.finish(gpa, &store, &ids);
    var polys: [shapes_max]PolyId = undefined;
    for (rects, 0..) |_, i| polys[i] = ids.of(handles[i]);
    try topology.extractNetsInto(gpa, gpa, &store, &connectivity, &nets);
    try lvs.internRuleIds(gpa, &strings);
    const names = [2]StrId{ try strings.intern(gpa, "VDD"), try strings.intern(gpa, "VSS") };
    var labels: std.ArrayList(Label) = .empty;
    defer labels.deinit(gpa);
    for ([2]Set{ vdd, vss }, names) |set, name| {
        var it = set.iterator(.{});
        while (it.next()) |i| try labels.append(gpa, .{ .poly = polys[i], .name = name });
    }
    var out: Violations = .{};
    defer out.deinit(gpa);
    var runs: std.ArrayList(RuleRun) = .empty;
    defer runs.deinit(gpa);
    const design: lvs.Design = .{ .store = &store, .nets = &nets, .devices = &devices };
    try lvs.isolateShorts(gpa, gpa, design, .{ .connectivity = &connectivity, .labels = labels.items, .supplies = &.{} }, &strings, .{}, &out, &runs);
    // Read in the order the report lists them.
    try out.sortCanonical(gpa);
    const p = polys[0..rects.len];

    var direct = false;
    var it = vdd.iterator(.{});
    while (it.next()) |v| direct = direct or adj[v].intersectWith(vss).count() > 0;
    try stepsOf(&out, strings.get("lvs.short_uncuttable").?, p, steps);
    if (direct) {
        // No cut breaks a VDD shape touching a VSS shape: one route of
        // one step, and no count.
        try testing.expectEqual(@as(usize, 1), steps.items.len);
        _ = try checkRoutes(steps.items, adj, vdd, vss);
        try stepsOf(&out, strings.get("lvs.short_routes").?, p, steps);
        try testing.expectEqual(@as(usize, 0), steps.items.len);
        return 0;
    }
    try testing.expectEqual(@as(usize, 0), steps.items.len);
    try stepsOf(&out, strings.get("lvs.short_routes").?, p, steps);
    try testing.expectEqual(@as(usize, 1), steps.items.len);
    const k: u32 = @intCast(steps.items[0].measured);
    try testing.expect(k >= 1);

    // Single fixes: exactly the shapes whose removal alone separates.
    try stepsOf(&out, strings.get("lvs.short_articulation").?, p, steps);
    var fixes: Set = .empty;
    for (steps.items) |s| fixes.set(s.a);
    for (0..rects.len) |s| {
        if (vdd.isSet(s) or vss.isSet(s)) continue;
        var removed: Set = .empty;
        removed.set(s);
        try testing.expectEqual(!reaches(adj, vdd, vss, removed), fixes.isSet(s));
    }
    try testing.expectEqual(k == 1, fixes.count() > 0);

    // Single joins: exactly the joins with a shape off the names whose
    // removal alone separates.
    try stepsOf(&out, strings.get("lvs.short_bridge").?, p, steps);
    var bridges: [shapes_max]Set = @splat(.empty);
    for (steps.items) |s| {
        bridges[s.a].set(s.b.?);
        bridges[s.b.?].set(s.a);
    }
    const named = vdd.unionWith(vss);
    var without: [shapes_max]Set = undefined;
    for (0..rects.len) |i| {
        for (i + 1..rects.len) |j| {
            if (!adj[i].isSet(j)) continue;
            @memcpy(without[0..rects.len], adj);
            without[i].unset(j);
            without[j].unset(i);
            const separates = !(named.isSet(i) and named.isSet(j)) and !reaches(without[0..rects.len], vdd, vss, .empty);
            try testing.expectEqual(separates, bridges[i].isSet(j));
        }
    }
    if (k < 2) return 1;

    try stepsOf(&out, strings.get("lvs.short_route").?, p, steps);
    const found = try checkRoutes(steps.items, adj, vdd, vss);
    if (k > shorts.routes_max) {
        try testing.expectEqual(shorts.routes_max, found.routes);
        return 2;
    }
    try testing.expectEqual(k, found.routes);
    try stepsOf(&out, strings.get("lvs.short_cut").?, p, steps);
    try testing.expectEqual(@as(usize, k), steps.items.len);
    var cut: Set = .empty;
    for (steps.items) |s| {
        try testing.expect(!vdd.isSet(s.a) and !vss.isSet(s.a));
        cut.set(s.a);
    }
    try testing.expectEqual(@as(usize, k), cut.count());
    try testing.expect(!reaches(adj, vdd, vss, cut));
    return 2;
}

test "random layouts: routes are real and disjoint, the cut separates, single fixes are exact" {
    // Oracle: a certificate checked by an independent flood fill over the
    // rectangles (module doc). k shape-disjoint routes and a cut of k
    // shapes prove both optimal (weak duality), so nothing here recomputes
    // the flow. The single fixes are checked against removing each shape
    // and each join.
    var prng = std.Random.DefaultPrng.init(0x15_0_1a7e);
    const rng = prng.random();
    var steps: std.ArrayList(Step) = .empty;
    defer steps.deinit(gpa);
    // Trials by outcome: touching, one route, two or more.
    var seen: [3]u32 = @splat(0);
    var trial: u32 = 0;
    while (trial < 600) : (trial += 1) {
        var rects: [shapes_max]Rect = undefined;
        const n = rng.intRangeAtMost(usize, 8, shapes_max);
        generate(rng, rects[0..n]);
        var adj: [shapes_max]Set = undefined;
        adjacency(rects[0..n], adj[0..n]);
        // VDD on the first conductor, VSS on the last one it reaches, and
        // a second VDD on another conductor it reaches, every third trial.
        const first = for (rects[0..n], 0..) |r, i| (if (r[0] != v1) break i) else continue;
        var vdd: Set = .empty;
        vdd.set(first);
        var vss: Set = .empty;
        var others: [shapes_max]usize = undefined;
        var reached: usize = 0;
        for (rects[0..n], 0..) |r, i| {
            if (i == first or r[0] == v1) continue;
            var one: Set = .empty;
            one.set(i);
            if (!reaches(adj[0..n], vdd, one, .empty)) continue;
            others[reached] = i;
            reached += 1;
        }
        if (reached == 0) continue;
        // Every other trial, VSS where no single shape separates it from
        // VDD (two or more routes, by the flood alone), when there is one.
        const pick = if (trial % 2 == 0) multiRoute(adj[0..n], vdd, others[0..reached]) orelse reached - 1 else reached - 1;
        vss.set(others[pick]);
        if (trial % 3 == 0 and reached >= 2 and pick != 0) vdd.set(others[0]);
        seen[try certify(rects[0..n], adj[0..n], vdd, vss, &steps)] += 1;
    }
    for (seen) |count| if (count < 20) {
        std.debug.print("outcomes drawn: {any}\n", .{seen});
        return error.TestOutcomeNotDrawn;
    };
}
