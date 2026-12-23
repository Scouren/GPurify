//! Incremental DRC (FLOW-008): `incremental.recheck` against a full
//! `check` of the same edited layout. Ported from tests/engine/incremental.rs.

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const geom = @import("geom");
const ingest = @import("ingest");
const check = @import("check");
const testgen = @import("testgen");
const incremental = @import("gpurify").incremental;
const gpa = testing.allocator;

/// Local kinds of every family, derived layers grown and shrunk (`m2big`
/// reaching 1.1 um between two m2 shapes, past every rule's own lengths),
/// and two whole-layout kinds (density, count).
const deck_text =
    \\grid 1nm
    \\layer m1 = gds(1, 0)
    \\layer v1 = gds(2, 0)
    \\layer m2 = gds(3, 0)
    \\layer fat = m1.sized(-200nm).sized(200nm)
    \\layer halo = v1.sized(60nm)
    \\layer m2big = m2.sized(500nm)
    \\rule m1.w width(m1) >= 100nm
    \\rule m1.s space(m1) >= 120nm
    \\rule m1.wt tolerance 10nm width(m1) >= 100nm
    \\rule m1.st tolerance 10nm space(m1) >= 120nm
    \\rule m1.a area(m1) >= 0.05um2
    \\rule m1.n notch(m1) >= 120nm
    \\rule m1.c corner_space(m1) >= 150nm
    \\rule fat.s space(fat) >= 300nm
    \\rule v.e enclosure(v1, m1) >= 20nm
    \\rule v.s space(v1) >= 100nm
    \\rule h.s space(halo, m2) >= 40nm
    \\rule m12.s space(m1, m2) >= 50nm
    \\rule m2.w width(m2) >= 150nm
    \\rule big.s space(m2big) >= 100nm
    \\rule m1.d density(m1; window: 2um, step: 1um) >= 0.1
    \\rule m2.c count(m2) <= 12
    \\
;

/// A rectangle: layer index (0 m1, 1 v1, 2 m2) and its corners in nm.
const Rect = [5]i64;

const World = struct {
    arena: std.heap.ArenaAllocator,
    strings: geom.StrTable,
    deck: check.deck.CompiledDeck,

    fn init() !World {
        return initWith(deck_text);
    }

    /// A world on `text`, which declares `m1`, `v1` and `m2` as `deck_text` does.
    fn initWith(text: []const u8) !World {
        var w: World = .{ .arena = .init(gpa), .strings = .empty, .deck = undefined };
        const a = w.arena.allocator();
        var diag: check.deck.compile.Diag = .{};
        w.deck = try check.deck.compile.compile(a, a, text, try .init(1000), &w.strings, &diag);
        return w;
    }

    fn deinit(w: *World) void {
        w.arena.deinit();
    }

    /// `rects` as a store with the deck's derived layers (FLOW-005).
    fn store(w: *World, rects: []const Rect) !geom.GeometryStore {
        const a = w.arena.allocator();
        var builder: geom.GeometryStoreBuilder = .{};
        for (rects) |r| {
            const names = [_][]const u8{ "m1", "v1", "m2" };
            const name = names[@intCast(r[0])];
            _ = try builder.push(a, w.deck.deck.layers.id(&w.strings, name).?, &.{ r[1], r[3], r[3], r[1] }, &.{ r[2], r[2], r[4], r[4] });
        }
        var out: geom.GeometryStore = .empty;
        var order: std.ArrayList(u32) = .empty;
        try builder.finish(a, @intCast(w.deck.deck.layers.len()), &out, &order);
        try ingest.layout.deriveLayersInto(a, &out, &w.deck.deck.layers, &.{}, &w.strings, &.{});
        return out;
    }

    fn row(w: *const World, s: *const incremental.DrcState, rule: []const u8) check.report.RuleRun {
        for (s.runs.items) |r| if (std.mem.eql(u8, w.strings.resolve(r.rule), rule)) return r;
        unreachable;
    }
};

// ---- private ----

/// A run's findings and rule rows as sorted text, `examined` left out (an
/// incremental run counts what it looked at again).
fn report(arena: Allocator, w: *const World, s: *const incremental.DrcState) ![]const []const u8 {
    var lines: std.ArrayList([]const u8) = .empty;
    for (0..s.violations.len()) |r| {
        const v = s.violations.get(@intCast(r));
        try lines.append(arena, try std.fmt.allocPrint(arena, "{s} {d} {t} {d},{d} {f} {f} {d} {d}", .{ w.strings.resolve(v.rule), @backingInt(v.layer), v.severity, v.at.x, v.at.y, v.measured, v.limit, @backingInt(v.shape_a), @backingInt(v.shape_b) }));
    }
    for (s.runs.items) |r| try lines.append(arena, try std.fmt.allocPrint(arena, "{s} {any} {d}", .{ w.strings.resolve(r.rule), r.outcome, r.violations }));
    std.mem.sort([]const u8, lines.items, {}, lessString);
    return lines.items;
}

fn expectSameReport(arena: Allocator, w: *const World, a: *const incremental.DrcState, b: *const incremental.DrcState) !void {
    const ra = try report(arena, w, a);
    const rb = try report(arena, w, b);
    try testing.expectEqual(rb.len, ra.len);
    for (ra, rb) |x, y| try testing.expectEqualStrings(y, x);
}

fn lessString(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.order(u8, a, b) == .lt;
}

fn randomRect(rng: *testgen.Rng, field: i64) Rect {
    const layer: i64 = @intCast(rng.below(3));
    const w = rng.range(5, 60) * 10;
    const h = rng.range(5, 60) * 10;
    const x = rng.range(0, field) * 10;
    const y = rng.range(0, field) * 10;
    return .{ layer, x, y, x + w, y + h };
}

/// A wire 20 to 40 nm wide and 100 to 600 nm long, either way, on any
/// layer: line ends for the line-end kinds.
fn randomWire(rng: *testgen.Rng, field: i64) Rect {
    const layer: i64 = @intCast(rng.below(3));
    const thin = rng.range(2, 4) * 10;
    const long = rng.range(10, 60) * 10;
    const x = rng.range(0, field) * 10;
    const y = rng.range(0, field) * 10;
    return if (rng.below(2) == 0) .{ layer, x, y, x + long, y + thin } else .{ layer, x, y, x + thin, y + long };
}

/// One seed: a random layout, then three rounds of random edits, each
/// rechecked from the last.
fn agree(seed: u64) !void {
    _ = try agreeOn(deck_text, seed, 2000, 120, randomRect);
}

/// `agree` on the deck `text` (declaring `m1`, `v1`, `m2`), up to `most`
/// rectangles `shape` draws with corners in a `field` x 10 nm square. Returns how many
/// findings the full checks made, and how many rule rows did not run.
fn agreeOn(text: []const u8, seed: u64, field: i64, most: i64, shape: fn (*testgen.Rng, i64) Rect) !struct { found: usize, unran: usize } {
    var w: World = try .initWith(text);
    defer w.deinit();
    const a = w.arena.allocator();
    var rng: testgen.Rng = .init(seed);
    var rects: std.ArrayList(Rect) = .empty;
    for (0..@intCast(rng.range(10, most))) |_| try rects.append(a, shape(&rng, field));
    var state = try incremental.check(a, &w.deck, try w.store(rects.items));
    var found: usize = 0;
    var unran: usize = 0;
    for (0..3) |_| {
        for (0..@intCast(rng.range(0, 3))) |_| if (rects.items.len != 0) {
            _ = rects.orderedRemove(@intCast(rng.below(rects.items.len)));
        };
        for (0..@intCast(rng.range(0, 3))) |_| try rects.insert(a, @intCast(rng.below(rects.items.len + 1)), shape(&rng, field));
        if (rects.items.len != 0 and rng.below(2) == 0) {
            const at: usize = @intCast(rng.below(rects.items.len));
            const dx = rng.range(-30, 30) * 10;
            const dy = rng.range(-30, 30) * 10;
            const r = &rects.items[at];
            r.* = .{ r[0], r[1] + dx, r[2] + dy, r[3] + dx, r[4] + dy };
        }
        const full = try incremental.check(a, &w.deck, try w.store(rects.items));
        const edited = try incremental.recheck(a, a, &w.deck, &w.strings, &state, try w.store(rects.items));
        expectSameReport(a, &w, &edited, &full) catch |err| {
            std.debug.print("seed {d}\n", .{seed});
            return err;
        };
        found += full.violations.len();
        for (full.runs.items) |r| unran += @intFromBool(r.outcome != .ran);
        state = edited;
    }
    return .{ .found = found, .unran = unran };
}

test "a recheck finds what a full check finds" {
    // Oracle: metamorphic relation (catalog FLOW-008). Rechecking an edited
    // layout from the previous run gives exactly the findings, each naming
    // the same rows, and the rule outcomes a full check of the edited layout
    // gives, over 60 random layouts and three rounds of random removals,
    // additions and moves each.
    for (0..60) |seed| try agree(seed);
}

test "a recheck examines only the edited part" {
    // Oracle: hand-derived. Two m1 squares 50 um apart, far beyond the
    // deck's reach: narrowing one to 80 nm makes one `m1.w` finding, and the
    // recheck's `m1.w` row examined one figure where the full check examines
    // two. With nothing changed, the recheck keeps every finding and
    // examines nothing.
    var w: World = try .init();
    defer w.deinit();
    const a = w.arena.allocator();
    const state = try incremental.check(a, &w.deck, try w.store(&.{ .{ 0, 0, 0, 500, 500 }, .{ 0, 50_000, 0, 50_500, 500 } }));
    const after = [_]Rect{ .{ 0, 0, 0, 80, 500 }, .{ 0, 50_000, 0, 50_500, 500 } };
    const edited = try incremental.recheck(a, a, &w.deck, &w.strings, &state, try w.store(&after));
    const full = try incremental.check(a, &w.deck, try w.store(&after));
    const ew = w.row(&edited, "m1.w");
    const fw = w.row(&full, "m1.w");
    try testing.expectEqual(1, ew.violations);
    try testing.expectEqual(1, ew.examined);
    try testing.expectEqual(1, fw.violations);
    try testing.expectEqual(2, fw.examined);
    try expectSameReport(a, &w, &edited, &full);
    const same = try incremental.recheck(a, a, &w.deck, &w.strings, &edited, try w.store(&after));
    try expectSameReport(a, &w, &same, &full);
    try testing.expectEqual(0, w.row(&same, "m1.w").examined);
}

test "a recheck reruns a rule on extent() over the whole layout when an edit far away moves the extent" {
    // Oracle: hand-derived, then the metamorphic relation above. `free` is
    // the layout's extent less m1. Two m1 squares 100 nm apart leave a
    // 100 x 500 nm gap of 0.05 um2 as the whole of `free`: one `free.a`
    // finding. A third m1 square 50 um above them, beyond every reach,
    // stretches the extent to 50.1 um tall, so `free` becomes one region of
    // about 55 um2 and the gap's finding goes. `extent()` reads every drawn
    // shape, so a rule on it depends on the whole layout: the recheck must
    // report what a full check of the edited layout reports, no finding.
    var w: World = try .initWith(
        \\grid 1nm
        \\layer m1 = gds(1, 0)
        \\layer v1 = gds(2, 0)
        \\layer m2 = gds(3, 0)
        \\layer box = extent()
        \\layer free = box not m1
        \\rule free.a area(free) >= 1um2
        \\
    );
    defer w.deinit();
    const a = w.arena.allocator();
    const before = [_]Rect{ .{ 0, 0, 0, 500, 500 }, .{ 0, 600, 0, 1100, 500 } };
    const state = try incremental.check(a, &w.deck, try w.store(&before));
    try testing.expectEqual(1, w.row(&state, "free.a").violations);
    const after = before ++ [_]Rect{.{ 0, 0, 50_000, 100, 50_100 }};
    const full = try incremental.check(a, &w.deck, try w.store(&after));
    try testing.expectEqual(0, w.row(&full, "free.a").violations);
    const edited = try incremental.recheck(a, a, &w.deck, &w.strings, &state, try w.store(&after));
    try testing.expectEqual(0, w.row(&edited, "free.a").violations);
    try expectSameReport(a, &w, &edited, &full);
}

test "a recheck follows a ring's hole to an edit at its far side" {
    // Oracle: hand-derived, then the metamorphic relation above. Four m1
    // bars make a ring 50 um across, one shape with a hole, its marker at
    // the lower left. Cutting 1 nm out of the top bar, far from the marker,
    // opens it: no finding. Putting the bar back finds it again.
    const text =
        \\grid 1nm
        \\layer m1 = gds(1, 0)
        \\layer v1 = gds(2, 0)
        \\layer m2 = gds(3, 0)
        \\rule ring forbidden(m1.with_holes(>= 1))
        \\
    ;
    var w: World = try .initWith(text);
    defer w.deinit();
    const a = w.arena.allocator();
    const bars = [_]Rect{ .{ 0, 0, 0, 50_000, 100 }, .{ 0, 0, 100, 100, 49_900 }, .{ 0, 49_900, 100, 50_000, 49_900 } };
    const closed = bars ++ [_]Rect{.{ 0, 0, 49_900, 50_000, 50_000 }};
    const cut = bars ++ [_]Rect{ .{ 0, 0, 49_900, 40_000, 50_000 }, .{ 0, 40_001, 49_900, 50_000, 50_000 } };
    var state = try incremental.check(a, &w.deck, try w.store(&closed));
    try testing.expectEqual(1, w.row(&state, "ring").violations);
    for ([_][]const Rect{ &cut, &closed }, [_]u32{ 0, 1 }) |rects, want| {
        const full = try incremental.check(a, &w.deck, try w.store(rects));
        const edited = try incremental.recheck(a, a, &w.deck, &w.strings, &state, try w.store(rects));
        try testing.expectEqual(want, w.row(&edited, "ring").violations);
        try expectSameReport(a, &w, &edited, &full);
        state = edited;
    }
    // And on random layouts dense with wires, whose rings open and close.
    var found: usize = 0;
    for (0..40) |seed| found += (try agreeOn(text, seed, 100, 200, randomWire)).found;
    try testing.expect(found > 0);
}

test "a recheck follows a gap to an edit of the shape across it" {
    // Oracle: hand-derived, then the metamorphic relation above. Two m1
    // shapes 50 nm apart have no gap under 50. Moving the second 1 nm
    // nearer makes one, though the edit touches neither the first shape nor
    // the space beside it; moving it back takes the gap away.
    const text =
        \\grid 1nm
        \\layer m1 = gds(1, 0)
        \\layer v1 = gds(2, 0)
        \\layer m2 = gds(3, 0)
        \\rule gap forbidden(m1.gaps(< 50nm))
        \\rule cross forbidden(m1.gaps(m2, < 300nm))
        \\
    ;
    var w: World = try .initWith(text);
    defer w.deinit();
    const a = w.arena.allocator();
    const first: Rect = .{ 0, 0, 0, 100, 400 };
    const at = [_][2]Rect{ .{ first, .{ 0, 150, 0, 300, 400 } }, .{ first, .{ 0, 149, 0, 300, 400 } } };
    var state = try incremental.check(a, &w.deck, try w.store(&at[0]));
    try testing.expectEqual(0, w.row(&state, "gap").violations);
    for ([_]usize{ 1, 0 }) |k| {
        const full = try incremental.check(a, &w.deck, try w.store(&at[k]));
        const edited = try incremental.recheck(a, a, &w.deck, &w.strings, &state, try w.store(&at[k]));
        try testing.expectEqual(@as(u32, @intCast(k)), w.row(&edited, "gap").violations);
        try expectSameReport(a, &w, &edited, &full);
        state = edited;
    }
    // And on random layouts, whose gaps reach past every rule's own lengths.
    var found: usize = 0;
    for (0..40) |seed| found += (try agreeOn(text, seed, 200, 40, randomRect)).found;
    try testing.expect(found > 0);
}

test "a recheck of the far-reaching kinds whole_kinds leaves out finds what a full check finds" {
    // Oracle: the metamorphic relation of "a recheck finds what a full
    // check finds", on one deck per kind the early class table holds
    // non-local and whole_kinds does not list (stack_spacing,
    // max_distance_to_tap, lele_conflict, region_density, sadp,
    // sadp_line_end), so the deck's reach is that rule's own: shapes dense
    // enough to chain far past it, over 40 random layouts of three edits
    // each. It holds: these kinds reach only through chains of shapes
    // within the rule's own lengths, which the recheck's clusters follow,
    // and stack_space needs nets, which a recheck has none of. Each kind
    // must find something (stack_space: run in neither), so the relation
    // is never vacuous; with the reach forced to 0 it fails.
    const head =
        \\grid 1nm
        \\layer m1 = gds(1, 0)
        \\layer v1 = gds(2, 0)
        \\layer m2 = gds(3, 0)
        \\connect conductors [m1, m2]
        \\connect via v1 [m1, m2]
        \\
    ;
    // Each rule, whether it reads the nets, and whether it wants wires.
    const rules = .{
        .{ "rule k stack_space(v1, v1, m2) >= 200nm\n", true, false },
        .{ "rule k tap_distance(m1, v1) <= 1um\n", false, false },
        .{ "rule k lele_conflict(m1) >= 80nm\n", false, false },
        .{ "rule k region_density(v1, m2) <= 20%\n", false, false },
        .{ "rule k sadp(m2; different: 72nm, same: 120nm, track_width: none, track_space: none)\n", false, false },
        .{ "rule k sadp_line_end(m2; adjacent: 24nm, tip: 32nm, overlap: 58nm, corner: 22nm, offset: 44nm)\n", false, true },
    };
    inline for (rules) |r| {
        var found: usize = 0;
        var unran: usize = 0;
        for (0..40) |seed| {
            const got = agreeOn(head ++ r[0], seed, 300, 200, if (r[2]) randomWire else randomRect) catch |err| {
                std.debug.print("{s}", .{r[0]});
                return err;
            };
            found += got.found;
            unran += got.unran;
        }
        // stack_space reads the nets, which a recheck never traces: it
        // runs in neither run. Every other kind finds something.
        testing.expect(if (r[1]) found == 0 and unran == 40 * 3 else found > 0 and unran == 0) catch |err| {
            std.debug.print("{s}found {d}, rows not run {d}\n", .{ r[0], found, unran });
            return err;
        };
    }
}
