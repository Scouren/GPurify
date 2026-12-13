//! `adjacent_space(cut; ..., except_same_pg_net: L)` (DRC-062, D22): LEF
//! `SPACING ... ADJACENTCUTS n WITHIN w EXCEPTSAMEPGNET`. Two cuts over
//! shapes of `L` on one net (`L` the deck's power and ground metal,
//! `met1.supply_nets()` in a signoff deck) are no pair: neither counts the
//! other as adjacent, and the pair is not held to the space. Held to
//! hand-worked rows through a deck whose `connect` statements give the
//! nets, a refusal without nets, and a brute-force reference over random
//! cuts on random straps: every pair's boundary distance from the
//! rectangles' coordinates, each cut's neighbours counted pair by pair, a
//! cut's power net given as the strap it sits on when a power shape is
//! drawn under it. It shares no code with the kernel, which prunes
//! candidate pairs through a spatial index.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const geom = @import("geom");
const check = @import("check");
const testgen = @import("testgen");
const common = @import("common.zig");
const gpa = common.gpa;
const A = common.a;
const B = common.b;
const drc = check.drc;
const RuleSet = drc.RuleSet;
const LayoutBuilder = testgen.shapes.LayoutBuilder;
const Rng = testgen.Rng;
const no_net = std.math.maxInt(u32);

/// `pg` stands for the power metal: a conductor, each shape its own net.
const deck_head =
    \\grid 1nm
    \\layer via1 = gds(2, 0)
    \\layer pg = gds(4, 0)
    \\connect conductors [pg]
    \\
;

/// One finding: the two cuts (lower index first) and the gap.
const Found = struct { a: u32, b: u32, measured: i64 };

// ---- private ----

/// `rule` over `layout`: the gaps each named row found, sorted.
fn gapsOf(rule: []const u8, layout: *const common.Layout, id: []const u8) ![]i64 {
    const text = try std.mem.concat(gpa, u8, &.{ deck_head, rule, "\n" });
    defer gpa.free(text);
    var r = try common.run(text, layout);
    defer r.deinit();
    const row = r.row(id);
    if (row.outcome != .ran) return error.TestUnexpectedResult;
    const out = try gpa.alloc(i64, row.findings.len);
    for (out, row.findings) |*o, f| o.* = @intCast(f.measured.exact());
    std.mem.sortUnstable(i64, out, {}, std.sort.asc(i64));
    return out;
}

fn expectGaps(want: []const i64, rule: []const u8, layout: *const common.Layout, id: []const u8) !void {
    const got = try gapsOf(rule, layout, id);
    defer gpa.free(got);
    try testing.expectEqualSlices(i64, want, got);
}

/// A row of three 100 nm cuts 150 apart along x, and one `pg` strap
/// under each run `[first, last]` of cuts `straps` lists (one net each).
fn row3(straps: []const [2]u32) !common.Layout {
    var l: common.Layout = .{};
    errdefer l.deinit();
    const cuts = [3][4]i64{ .{ 0, 0, 100, 100 }, .{ 250, 0, 350, 100 }, .{ 500, 0, 600, 100 } };
    for (cuts) |c| try l.rect("via1", c[0], c[1], c[2], c[3]);
    for (straps) |k| try l.rect("pg", cuts[k[0]][0] - 20, -20, cuts[k[1]][2] + 20, 120);
    return l;
}

/// The rule over cuts `boxes` on layer A and pg shapes on layer B (`pg`,
/// each on net `pg_nets`); its findings by cut index, sorted, and the
/// cuts it held.
fn findings(boxes: []const [4]i64, pg: []const [4]i64, pg_nets: []const u32, rule: drc.rows.CutSpacing) !struct { []Found, u64 } {
    var lb = LayoutBuilder.init(2);
    var handles: std.ArrayList(testgen.shapes.Handle) = .empty;
    defer handles.deinit(gpa);
    for (boxes) |r| try handles.append(gpa, try lb.rect(gpa, 0, r[0], r[1], r[2], r[3]));
    var pg_handles: std.ArrayList(testgen.shapes.Handle) = .empty;
    defer pg_handles.deinit(gpa);
    for (pg) |r| try pg_handles.append(gpa, try lb.rect(gpa, 1, r[0], r[1], r[2], r[3]));
    var built = try common.finish(&lb);
    defer built.deinit();
    const poly_net = try gpa.alloc(u32, built.store.polyCount());
    defer gpa.free(poly_net);
    @memset(poly_net, no_net);
    for (pg_handles.items, pg_nets) |h, n| poly_net[@backingInt(built.of(h))] = n;
    var set: RuleSet = .{};
    defer set.deinit(gpa);
    try set.push(gpa, common.rule_id, .{ .cut_spacing = rule }, .@"error");
    var sink: common.Sink = .{};
    defer sink.deinit();
    try drc.run(gpa, .cpu, null, &set, &built.store, poly_net, &sink.out, &sink.runs);
    try testing.expectEqual(.ran, sink.runs.items[0].outcome);
    var out: std.ArrayList(Found) = .empty;
    errdefer out.deinit(gpa);
    for (0..sink.out.len()) |k| {
        const v = sink.out.get(@intCast(k));
        const ia = indexOf(&built, handles.items, v.shape_a);
        const ib = indexOf(&built, handles.items, v.shape_b);
        try out.append(gpa, .{ .a = @min(ia, ib), .b = @max(ia, ib), .measured = @intCast(v.measured.exact()) });
    }
    std.mem.sortUnstable(Found, out.items, {}, lessFound);
    return .{ try out.toOwnedSlice(gpa), sink.runs.items[0].examined };
}

fn indexOf(built: *const common.Built, handles: []const testgen.shapes.Handle, id: geom.PolyId) u32 {
    for (handles, 0..) |h, k| if (built.of(h) == id) return @intCast(k);
    unreachable;
}

fn lessFound(_: void, x: Found, y: Found) bool {
    return x.a < y.a or (x.a == y.a and x.b < y.b);
}

/// The brute-force reference of the module doc; the cuts it held.
fn reference(boxes: []const [4]i64, nets: []const u32, marked: []const bool, rule: drc.rows.CutSpacing, out: *std.ArrayList(Found)) !u64 {
    const n = boxes.len;
    const counts = try gpa.alloc(u32, n);
    defer gpa.free(counts);
    @memset(counts, 0);
    const within2 = rule.within * rule.within;
    for (0..n) |i| for (i + 1..n) |j| {
        if (exempt(nets, marked, i, j)) continue;
        if (gap2(boxes[i], boxes[j]) < within2) {
            counts[i] += 1;
            counts[j] += 1;
        }
    };
    for (0..n) |i| for (i + 1..n) |j| {
        if (exempt(nets, marked, i, j)) continue;
        const d2 = gap2(boxes[i], boxes[j]);
        if (d2 >= rule.limit * rule.limit) continue;
        if (counts[i] < rule.adjacent and counts[j] < rule.adjacent) continue;
        try out.append(gpa, .{ .a = @intCast(i), .b = @intCast(j), .measured = @intCast(std.math.sqrt(@as(u64, @intCast(d2)))) });
    };
    var held: u64 = 0;
    for (counts) |c| held += @intFromBool(c >= rule.adjacent);
    return held;
}

fn exempt(nets: []const u32, marked: []const bool, i: usize, j: usize) bool {
    return marked[i] and marked[j] and nets[i] == nets[j];
}

/// The squared boundary distance of two rectangles.
fn gap2(p: [4]i64, q: [4]i64) i64 {
    const dx = @max(0, @max(p[0], q[0]) - @min(p[2], q[2]));
    const dy = @max(0, @max(p[1], q[1]) - @min(p[3], q[3]));
    return dx * dx + dy * dy;
}

// ---- tests ----

test "two cuts over one pg net are no pair" {
    // Oracle: hand-worked, LEF ADJACENTCUTS EXCEPTSAMEPGNET as DRC-062
    // reads it. Three 100 nm cuts 150 apart: with `cuts: 1` every cut has
    // a neighbour 150 away (the ends are 400 apart, past `within`), so both
    // 150 gaps break 200. One pg strap under all three: no pair is left.
    // A strap under the first two only: their pair goes, the second and
    // third still pair. A strap per cut, three nets: both pairs are held,
    // as with no pg shape at all. The first cut on its own strap and the
    // other two on one: only the second pair goes.
    const plain = "rule adj adjacent_space(via1; cuts: 1, within: 250nm) >= 200nm";
    const pg = "rule adj adjacent_space(via1; cuts: 1, within: 250nm, except_same_pg_net: pg) >= 200nm";
    for ([_]struct { []const [2]u32, []const i64 }{
        .{ &.{.{ 0, 2 }}, &.{} },
        .{ &.{.{ 0, 1 }}, &.{150} },
        .{ &.{ .{ 0, 0 }, .{ 1, 1 }, .{ 2, 2 } }, &.{ 150, 150 } },
        .{ &.{}, &.{ 150, 150 } },
        .{ &.{ .{ 0, 0 }, .{ 1, 2 } }, &.{150} },
    }) |case| {
        var l = try row3(case[0]);
        defer l.deinit();
        try expectGaps(&.{ 150, 150 }, plain, &l, "adj");
        try expectGaps(case[1], pg, &l, "adj");
    }
}

test "an exempt pair does not count toward a cut's adjacent cuts" {
    // Oracle: hand-worked. With `cuts: 2` the middle cut has two
    // neighbours and holds both pairs; once the first two are one pg net,
    // the middle cut has one counted neighbour, the third cut one, so no
    // cut is held and nothing is found.
    const pg = "rule adj adjacent_space(via1; cuts: 2, within: 250nm, except_same_pg_net: pg) >= 200nm";
    var none = try row3(&.{});
    defer none.deinit();
    try expectGaps(&.{ 150, 150 }, pg, &none, "adj");
    var two = try row3(&.{.{ 0, 1 }});
    defer two.deinit();
    try expectGaps(&.{}, pg, &two, "adj");
}

test "except_same_pg_net without nets is refused" {
    // Oracle: the kind's contract (DRC-062): with no extraction there is
    // no net to compare, so the row must not run as if no pair were exempt.
    var lb = LayoutBuilder.init(2);
    _ = try lb.rect(gpa, 0, 0, 0, 100, 100);
    _ = try lb.rect(gpa, 0, 250, 0, 350, 100);
    var built = try common.finish(&lb);
    defer built.deinit();
    var sink: common.Sink = .{};
    defer sink.deinit();
    try common.runRules(&sink, &built.store, &common.single(.{ .cut_spacing = .{ .layer = A, .center = false, .adjacent = 1, .within = 250, .limit = 200, .except_pg = B } }));
    try testing.expectEqual(.refused, sink.runs.items[0].outcome);
    try testing.expectEqual(0, sink.out.len());
}

test "random cuts on random straps: the rule's findings are the brute-force reference's" {
    // Oracle: brute-force reference (header), pair by pair, with the cuts
    // the rule held.
    var rng: Rng = .init(0xd062_0e6e);
    var exempted: u32 = 0;
    var found: u32 = 0;
    for (0..300) |trial| {
        const n = 3 + rng.below(10);
        var boxes: [12][4]i64 = undefined;
        var nets: [12]u32 = undefined;
        var marked: [12]bool = undefined;
        var pg: std.ArrayList([4]i64) = .empty;
        defer pg.deinit(gpa);
        var pg_nets: std.ArrayList(u32) = .empty;
        defer pg_nets.deinit(gpa);
        for (0..n) |k| {
            // Four straps 200 tall, 260 apart; a 60 to 100 cut somewhere on
            // one, sharing no area with an earlier cut (a pg mark over one
            // cut would cover the other).
            const strap = rng.below(4);
            const w: i64 = @intCast(60 + rng.below(41));
            var tries: u32 = 0;
            while (true) : (tries += 1) {
                if (tries >= 100) return error.TestCrowded;
                const x: i64 = @intCast(rng.below(1500));
                const y: i64 = @as(i64, @intCast(strap)) * 260 + @as(i64, @intCast(rng.below(100)));
                boxes[k] = .{ x, y, x + w, y + w };
                var clear = true;
                for (boxes[0..k]) |q| clear = clear and !(@max(q[0], x) < @min(q[2], x + w) and @max(q[1], y) < @min(q[3], y + w));
                if (clear) break;
            }
            nets[k] = @intCast(strap);
            marked[k] = rng.below(2) == 0;
            if (marked[k]) {
                try pg.append(gpa, boxes[k]);
                try pg_nets.append(gpa, nets[k]);
            }
        }
        const rule: drc.rows.CutSpacing = .{ .layer = A, .center = false, .adjacent = @intCast(rng.below(4)), .within = @intCast(150 + rng.below(200)), .limit = @intCast(100 + rng.below(200)), .except_pg = B };
        var want: std.ArrayList(Found) = .empty;
        defer want.deinit(gpa);
        const held = try reference(boxes[0..n], nets[0..n], marked[0..n], rule, &want);
        const got = try findings(boxes[0..n], pg.items, pg_nets.items, rule);
        defer gpa.free(got[0]);
        testing.expectEqualSlices(Found, want.items, got[0]) catch |err| {
            std.debug.print("trial {d}\n", .{trial});
            return err;
        };
        try testing.expectEqual(held, got[1]);
        found += @intCast(want.items.len);
        for (0..n) |i| for (i + 1..n) |j| {
            exempted += @intFromBool(exempt(nets[0..n], marked[0..n], i, j) and gap2(boxes[i], boxes[j]) < rule.limit * rule.limit);
        };
    }
    // Both outcomes are common, not luck.
    try testing.expect(found > 100);
    try testing.expect(exempted > 100);
}
