//! Layers selected by net (catalog DRC-121), through the whole run: a
//! hand-worked fixture per selector, a width rule on a selected layer,
//! the same under the hierarchical driver and every symmetry, and random
//! layouts whose selections must equal what a second, independent net
//! labelling picks, shape for shape.
//!
//! Contents:
//! - `pub const Rect`, `pub fn netRoots(arena: Allocator, l: *const Layout) ![]usize`,
//!   `pub fn selectedInto(arena: Allocator, ran: *const gpurify.Run, layer: []const u8) ![]Rect`,
//!   `pub fn sortRects(rects: []Rect) void`, `pub fn rectOf(s: harness.Shape) Rect`

const std = @import("std");
const Allocator = std.mem.Allocator;
const testing = std.testing;
const harness = @import("../harness.zig");
const Finding = harness.Finding;
const Fixture = harness.Fixture;
const Layout = harness.Layout;
const c = @import("../drc_common.zig");
const gpurify = @import("gpurify");
const gpa = testing.allocator;

/// An axis-aligned box `{xlo, ylo, xhi, yhi}`, nm.
pub const Rect = [4]i64;

/// Layers 1..5: two metals, the cut between them, the label layer and a
/// marker; `lbl` names met1, and two supplies.
const connect =
    \\connect conductors [met1, met2]
    \\connect touch_within_layer
    \\connect via via [met1, met2]
    \\connect label lbl names met1
    \\lvs supply "VDD" "VSS"
    \\
;
const layer_names = [_][]const u8{ "met1", "via", "met2", "lbl", "mark" };

/// A selection and the areas `forbidden` must report on it.
const Case = struct { []const u8, []const i128 };

const a_ = 100_000;
const b_ = 110_000;
const c_ = 120_000;
const d_ = 130_000;
const e_ = 150_000;

/// Each selector over the hand-worked layout, hand-worked from its
/// definition (docs/src/reference/deck/layers.md, Selection by net).
const hand_cases = [_]Case{
    .{ "met1.nets(\"VDD\")", &.{ a_, e_ } },
    .{ "met1.nets(\"V*\")", &.{ a_, b_, e_ } },
    .{ "met1.nets(\"*\")", &.{ a_, b_, c_, e_ } },
    .{ "met1.not_nets(\"V*\")", &.{ c_, d_ } },
    .{ "met1.nets(\"CLK\", \"VSS\")", &.{ b_, c_ } },
    .{ "met1.nets(\"vdd\")", &.{} },
    // C under the first mark; A and E through the strap under the second.
    .{ "met1.nets_touching(mark)", &.{ a_, c_, e_ } },
    .{ "met1.nets_not_touching(mark)", &.{ b_, d_ } },
    .{ "met1.supply_nets()", &.{ a_, b_, e_ } },
    .{ "met1.signal_nets()", &.{ c_, d_ } },
    .{ "met2.nets(\"VDD\")", &.{215_000} },
    .{ "met2.not_nets(\"VDD\")", &.{} },
    // Made from a selection: A and E grown 10 nm each side; C cut by the mark.
    .{ "met1.nets(\"VDD\").sized(10nm)", &.{ 1020 * 120, 170 * 1020 } },
    .{ "met1.nets(\"CLK\") and mark", &.{100 * 50} },
};

/// The oracle's nets: per shape of `l`, its union-find root, written here
/// and not the extractor's code. Two shapes of one metal join when they
/// share a point; a cut joins every met1 and met2 shape it shares a point
/// with, when it lands on one of each.
pub fn netRoots(arena: Allocator, l: *const Layout) ![]usize {
    const shapes = l.shapes.items;
    const parent = try arena.alloc(usize, shapes.len);
    for (parent, 0..) |*p, i| p.* = i;
    for (shapes, 0..) |a, i| for (shapes[i + 1 ..], i + 1..) |b, j| {
        if (metal(a) and std.mem.eql(u8, a.layer, b.layer) and meet(rectOf(a), rectOf(b))) join(parent, i, j);
    };
    for (shapes) |cut| if (std.mem.eql(u8, cut.layer, "via")) {
        var lower: ?usize = null;
        var upper: ?usize = null;
        for (shapes, 0..) |s, i| if (metal(s) and meet(rectOf(cut), rectOf(s))) {
            if (std.mem.eql(u8, s.layer, "met1")) lower = i else upper = i;
        };
        if (lower != null and upper != null) for (shapes, 0..) |s, i| if (metal(s) and meet(rectOf(cut), rectOf(s))) join(parent, lower.?, i);
    };
    for (parent, 0..) |*p, i| p.* = find(parent, i);
    return parent;
}

/// The rows of `layer` after the run, as rectangles, sorted.
pub fn selectedInto(arena: Allocator, ran: *const gpurify.Run, layer: []const u8) ![]Rect {
    const loaded = &ran.loaded;
    const id = loaded.deck.deck.layers.id(&loaded.strings, layer).?;
    try testing.expect(!loaded.store.isUncomputed(id));
    const rows = loaded.store.polysOnLayer(id);
    var out: std.ArrayList(Rect) = .empty;
    for (rows.start..rows.end) |row| {
        const ring = loaded.store.polyVerts(@fromBackingInt(@intCast(row)));
        try testing.expectEqual(4, ring.xs.len);
        try out.append(arena, .{ std.mem.min(i64, ring.xs), std.mem.min(i64, ring.ys), std.mem.max(i64, ring.xs), std.mem.max(i64, ring.ys) });
    }
    sortRects(out.items);
    return out.items;
}

/// Sorts boxes by their four coordinates.
pub fn sortRects(rects: []Rect) void {
    std.mem.sortUnstable(Rect, rects, {}, lessRect);
}

/// A rectangle shape's box.
pub fn rectOf(s: harness.Shape) Rect {
    var out: Rect = .{ std.math.maxInt(i64), std.math.maxInt(i64), std.math.minInt(i64), std.math.minInt(i64) };
    for (s.points) |p| out = .{ @min(out[0], p[0]), @min(out[1], p[1]), @max(out[2], p[0]), @max(out[3], p[1]) };
    return out;
}

// ---- private ----

/// The hand-worked layout. On met1: A `[0,0,1000,100]` labelled VDD; B
/// `[0,300,1100,400]` VSS; C `[0,600,1200,700]` CLK; D `[0,900,1300,1000]`
/// with no label; E `[2000,0,2150,1000]`, joined to A by two cuts and the
/// met2 strap `[0,0,2150,100]`, so VDD. `mark` overlaps C, and the strap
/// (not met1) at `[1500,50,1600,150]`. Areas (nm²): A 100 000, B 110 000,
/// C 120 000, D 130 000, E 150 000, strap 215 000.
fn handLayout(arena: Allocator) !Layout {
    var l: Layout = .{};
    try c.rects(arena, &l, "met1", &.{ .{ 0, 0, 1000, 100 }, .{ 0, 300, 1100, 400 }, .{ 0, 600, 1200, 700 }, .{ 0, 900, 1300, 1000 }, .{ 2000, 0, 2150, 1000 } });
    try c.rects(arena, &l, "via", &.{ .{ 20, 20, 80, 80 }, .{ 2040, 20, 2100, 80 } });
    try l.rect(arena, "met2", 0, 0, 2150, 100);
    try c.rects(arena, &l, "mark", &.{ .{ 500, 550, 600, 650 }, .{ 1500, 50, 1600, 150 } });
    try l.label(arena, "lbl", 500, 50, "VDD");
    try l.label(arena, "lbl", 500, 350, "VSS");
    try l.label(arena, "lbl", 500, 650, "CLK");
    return l;
}

/// One fixture of every hand case as `forbidden` rule `f<i>`, plus a width
/// rule on the VDD selection (A is 100 nm wide, E 150 nm), under `extra`.
fn handFixture(arena: Allocator, name: []const u8, extra: []const u8) !Fixture {
    var body: std.ArrayList(u8) = .empty;
    try body.appendSlice(arena, extra);
    try body.appendSlice(arena, connect);
    var rows: std.ArrayList(c.Row) = .empty;
    for (hand_cases, 0..) |case, i| {
        try body.print(arena, "layer d{d} = {s}\nrule f{d} forbidden(d{d})\n", .{ i, case[0], i, i });
        try rows.append(arena, .{ try std.fmt.allocPrint(arena, "f{d}", .{i}), try c.areas(arena, case[1]) });
    }
    try body.appendSlice(arena, "rule w.vdd width(d0) >= 120nm\n");
    try rows.append(arena, .{ "w.vdd", try c.below(arena, 100, 120) });
    return c.fixture(arena, name, &.{"DRC-121"}, try c.newDeck(arena, &layer_names, body.items), try handLayout(arena), rows.items);
}

/// A random layout: met1, met2, cut and mark rectangles on a 100 nm grid
/// in a 4 µm square, and labels at the centres of some met1 rectangles.
fn randomLayout(arena: Allocator, r: std.Random, out: *Layout) !void {
    const names = [_][]const u8{ "A0", "A1", "B0", "VDD", "B1" };
    for ([_][]const u8{ "met1", "met2", "via", "mark" }, [_]u32{ 14, 8, 6, 3 }) |layer, count| {
        for (0..count) |_| {
            const x = r.intRangeLessThan(i64, 0, 40) * 100;
            const y = r.intRangeLessThan(i64, 0, 40) * 100;
            const w = r.intRangeAtMost(i64, 1, 6) * 100;
            const h = r.intRangeAtMost(i64, 1, 6) * 100;
            try out.rect(arena, layer, x, y, x + w, y + h);
            if (std.mem.eql(u8, layer, "met1") and r.uintLessThan(u32, 3) == 0) {
                try out.label(arena, "lbl", x + @divExact(w, 2), y + @divExact(h, 2), names[r.uintLessThan(usize, names.len)]);
            }
        }
    }
}

fn metal(s: harness.Shape) bool {
    return std.mem.eql(u8, s.layer, "met1") or std.mem.eql(u8, s.layer, "met2");
}

/// Closed rectangles share a point.
fn meet(a: Rect, b: Rect) bool {
    return a[0] <= b[2] and b[0] <= a[2] and a[1] <= b[3] and b[1] <= a[3];
}

fn find(parent: []usize, i: usize) usize {
    var at = i;
    while (parent[at] != at) at = parent[at];
    return at;
}

fn join(parent: []usize, a: usize, b: usize) void {
    parent[find(parent, a)] = find(parent, b);
}

fn lessRect(_: void, a: Rect, b: Rect) bool {
    for (a, b) |x, y| if (x != y) return x < y;
    return false;
}

/// The oracle (`netRoots`): a net's names are the labels on its met1
/// shapes, and it touches the marker when one of its metal shapes does.
/// Then the shapes of `layer` whose net `keep` keeps, sorted.
fn oracleInto(arena: Allocator, l: *const Layout, layer: []const u8, keep: *const fn (names: []const []const u8, touches_mark: bool) bool) ![]Rect {
    const shapes = l.shapes.items;
    const parent = try netRoots(arena, l);
    const names = try arena.alloc(std.ArrayList([]const u8), shapes.len);
    for (names) |*n| n.* = .empty;
    const touched = try arena.alloc(bool, shapes.len);
    @memset(touched, false);
    for (l.labels.items) |t| for (shapes, 0..) |s, i| {
        const r = rectOf(s);
        if (std.mem.eql(u8, s.layer, "met1") and r[0] <= t.x and t.x <= r[2] and r[1] <= t.y and t.y <= r[3]) {
            try names[find(parent, i)].append(arena, t.text);
            break;
        }
    };
    for (shapes) |m| if (std.mem.eql(u8, m.layer, "mark")) for (shapes, 0..) |s, i| {
        if (metal(s) and meet(rectOf(m), rectOf(s))) touched[find(parent, i)] = true;
    };
    var out: std.ArrayList(Rect) = .empty;
    for (shapes, 0..) |s, i| if (std.mem.eql(u8, s.layer, layer)) {
        const root = find(parent, i);
        if (keep(names[root].items, touched[root])) try out.append(arena, rectOf(s));
    };
    sortRects(out.items);
    return out.items;
}

fn startsA(names: []const []const u8, _: bool) bool {
    for (names) |n| if (n[0] == 'A') return true;
    return false;
}
fn notStartsA(names: []const []const u8, t: bool) bool {
    return !startsA(names, t);
}
fn supply(names: []const []const u8, _: bool) bool {
    for (names) |n| if (std.mem.eql(u8, n, "VDD") or std.mem.eql(u8, n, "B1")) return true;
    return false;
}
fn touching(_: []const []const u8, t: bool) bool {
    return t;
}
fn notTouching(_: []const []const u8, t: bool) bool {
    return !t;
}

// ---- tests ----

test "each selector picks the hand-worked nets, flat, hierarchical and under every symmetry" {
    // Oracle: hand-worked (handLayout's comment): which nets each name,
    // touch or supply list keeps, and their shapes' areas; a selection is
    // the receiver's shapes as drawn, so each is reported once. The
    // hierarchical driver keeps these rules flat and must agree.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var cases: std.ArrayList(Fixture) = .empty;
    try cases.append(a, try handFixture(a, "net_select/flat", ""));
    try cases.append(a, try handFixture(a, "net_select/hierarchical", "hierarchy hierarchical\n"));
    var all: std.ArrayList(Fixture) = .empty;
    try c.everyPlacementInto(a, cases.items, &all);
    try harness.checkAll(all.items);
}

test "random layouts: each selection is the shapes an independent net labelling keeps" {
    // Oracle: a second net labelling, union-find over the rectangles in
    // this file (`oracleInto`), never the extractor's code: the selected
    // layer equals, shape for shape, the receiver's rectangles whose
    // independently labelled net is kept. Corner and edge touches join, as
    // the deck's `touch_within_layer` and a cut sharing a point state.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const body = connect ++
        \\lvs supply "B1"
        \\layer sel_a = met1.nets("A*")
        \\layer not_a = met1.not_nets("A*")
        \\layer sup = met1.supply_nets()
        \\layer touch = met2.nets_touching(mark)
        \\layer untouched = met1.nets_not_touching(mark)
        \\
    ;
    const deck = try c.newDeck(a, &layer_names, body);
    var prng: std.Random.DefaultPrng = .init(0x5e1ec7);
    // Per selection, shapes kept and shapes of its receiver, over every
    // seed: neither none nor all, or the comparison proves little.
    var kept: [5]usize = @splat(0);
    var of: [5]usize = @splat(0);
    for (0..40) |seed| {
        var l: Layout = .{};
        try randomLayout(a, prng.random(), &l);
        var f: Fixture = .init("net_select/random", &.{"DRC-121"}, deck, harness.drc);
        f.layout = l;
        f.reads_layout = true;
        const ran = try harness.run(a, &f);
        const checks = [_]struct { []const u8, []const u8, *const fn ([]const []const u8, bool) bool }{
            .{ "sel_a", "met1", startsA },
            .{ "not_a", "met1", notStartsA },
            .{ "sup", "met1", supply },
            .{ "touch", "met2", touching },
            .{ "untouched", "met1", notTouching },
        };
        for (checks, &kept, &of) |ch, *k, *n| {
            const want = try oracleInto(a, &l, ch[1], ch[2]);
            k.* += want.len;
            for (l.shapes.items) |shape| n.* += @intFromBool(std.mem.eql(u8, shape.layer, ch[1]));
            const got = try selectedInto(a, &ran, ch[0]);
            if (!std.mem.eql(u8, std.mem.sliceAsBytes(want), std.mem.sliceAsBytes(got))) {
                std.debug.print("seed {d}, {s}: want {any}\n got {any}\n", .{ seed, ch[0], want, got });
                return error.TestUnexpectedResult;
            }
        }
    }
    for (kept, of) |k, n| try testing.expect(0 < k and k < n);
}

test "a deck that never extracts leaves a selection by net refused, not empty" {
    // Oracle: definition (fail closed): without the second pass the layer
    // is marked uncomputed, so a rule reading it refuses; here the run
    // derives it, and the same layer read before extraction (pass one
    // alone, `ingest.layout.deriveLayersInto`) is marked.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const ingest = @import("ingest");
    const geom = @import("geom");
    var strings: geom.StrTable = .empty;
    defer strings.deinit(gpa);
    var diag: ingest.deck.Diag = .{};
    const deck = try ingest.deck.parseDeck(a, gpa, try c.newDeck(a, &layer_names, connect ++ "layer v = met1.nets(\"VDD\")\nlayer w = v.sized(5nm)\n"), try .init(1000), &strings, &diag);
    var store: geom.GeometryStore = .empty;
    defer store.deinit(gpa);
    var b: geom.GeometryStoreBuilder = .empty;
    defer b.deinit(gpa);
    _ = try b.push(gpa, deck.layers.id(&strings, "met1").?, &.{ 0, 100, 100, 0 }, &.{ 0, 0, 100, 100 });
    var permutation: std.ArrayList(u32) = .empty;
    defer permutation.deinit(gpa);
    try b.finish(gpa, @intCast(deck.layers.len()), &store, &permutation);
    const provenance: ingest.Provenance = .{};
    try ingest.layout.deriveLayersInto(gpa, &store, &deck.layers, &provenance, &strings, &.{});
    try testing.expect(store.isUncomputed(deck.layers.id(&strings, "v").?));
    try testing.expect(store.isUncomputed(deck.layers.id(&strings, "w").?));
    try testing.expectEqual(0, store.polysOnLayer(deck.layers.id(&strings, "v").?).len());
}

test "a rule on a layer picked by a name whose label lies on no shape is refused, saying so" {
    // Oracle: by hand: VDD's one text is over nothing, so which met1 is
    // VDD's, or is not, is unknown: the rules on both selections, on a layer
    // made from one, and on the supply and signal nets, VDD being a
    // supply, are refused by the label's rule id; the selection
    // of CLK, which is placed, is asked and finds its one 1000 x 120 shape.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var layout: Layout = .{};
    try layout.rect(arena, "met1", 0, 0, 1000, 120);
    try layout.rect(arena, "met1", 0, 1000, 1000, 1120);
    try layout.label(arena, "lbl", 500, 60, "CLK");
    try layout.label(arena, "lbl", 5000, 5000, "VDD");
    const rules =
        \\layer on = met1.nets("VDD")
        \\layer off = met1.not_nets("V*")
        \\layer grown = on.sized(10nm)
        \\layer clk = met1.nets("CLK")
        \\layer sup = met1.supply_nets()
        \\layer sig = met1.signal_nets()
        \\rule r.on forbidden(on)
        \\rule r.off forbidden(off)
        \\rule r.grown forbidden(grown)
        \\rule r.sup forbidden(sup)
        \\rule r.sig forbidden(sig)
        \\rule r.clk forbidden(clk)
        \\
    ;
    var f: Fixture = .init("net_select/unplaced", &.{"DRC-121"}, try c.newDeck(arena, &layer_names, connect ++ rules), harness.drc);
    f.layout = layout;
    const ran = try harness.run(arena, &f);
    const strings = &ran.loaded.strings;
    for (ran.outputs.runs.items) |run| {
        const id = strings.resolve(run.rule);
        if (!std.mem.startsWith(u8, id, "r.")) continue;
        const asked = std.mem.eql(u8, id, "r.clk");
        try testing.expectEqual(@as(@TypeOf(run.outcome), if (asked) .ran else .refused), run.outcome);
        try testing.expectEqual(@as(u32, @intFromBool(asked)), run.violations);
        const why = for (ran.outputs.refusals.items) |r| (if (r.rule == run.rule) break r.why) else "";
        try testing.expectEqual(!asked, std.mem.indexOf(u8, why, "lvs.unplaced_label") != null);
    }
}
