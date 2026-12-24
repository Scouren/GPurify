//! What antenna rows share (antenna/held.zig) and what they must not: a row
//! reads the figures, stage nets and overlaps a row before it left behind,
//! so each must read the same as if it ran alone. Rows of all four kinds
//! over one etch stack, on random layouts: gates, cuts and diodes lie over
//! several shapes and several conductors, and a layer hangs on another net
//! at another stage. And, by hand, which net a gate over two shapes of one
//! conductor takes.

const std = @import("std");
const Allocator = std.mem.Allocator;
const testing = std.testing;
const fixture = @import("fixture.zig");

/// Three metals over poly and diffusion, which stops at a gate. A cut names its two conductors;
/// `diode` and `mark` are on none, so they attach by overlap, and `gate` to
/// its device's poly.
const process =
    \\grid 1nm
    \\layer poly = gds(1, 0)
    \\layer diff = gds(2, 0)
    \\layer well = gds(3, 0)
    \\layer gate = gds(4, 0)
    \\layer diode = gds(5, 0)
    \\layer mark = gds(6, 0)
    \\layer cont = gds(7, 0)
    \\layer m1 = gds(8, 0)
    \\layer v1 = gds(9, 0)
    \\layer m2 = gds(10, 0)
    \\layer v2 = gds(11, 0)
    \\layer m3 = gds(12, 0)
    \\layer sd = diff not gate
    \\connect conductors [sd, well, poly, m1, m2, m3]
    \\connect touch_within_layer
    \\connect via cont [sd, m1]
    \\connect via cont [poly, m1]
    \\connect via v1 [m1, m2]
    \\connect via v2 [m2, m3]
    \\device mos gate model "nfet" terminals [poly, sd, sd]
    \\
;

const layers = [_][]const u8{ "poly", "diff", "well", "gate", "diode", "mark", "cont", "m1", "v1", "m2", "v2", "m3" };

const plain = "sidewall: none, diode: none, diode_area: none, diode_min: none";
const credit = "sidewall: 100nm, cut_factor: 1, diode: diode, diode_credit: 1, diode_bonus: 0, area_minus_diode: 0, gate_plus_diode: 0, diode_reduce: none, diode_max_ratio: none, exempt: mark";

/// The top metal first, so the rows below read stages a longer one traced;
/// limits low enough that rows report.
const rows = [_][]const u8{
    "rule all antenna(gate, m1, m2, m3; max_ratio: 0.01, " ++ plain ++ ")\n",
    "rule m1 antenna(gate, m1; max_ratio: 0.01, " ++ plain ++ ")\n",
    "rule cuts antenna(gate, cont, v1, v2; max_ratio: 0.01, " ++ plain ++ ")\n",
    "rule late antenna(gate, m1; max_ratio: 0.01, " ++ plain ++ ", stage: m3)\n",
    "rule e2 antenna_electrical(gate, m1, m2; max_ratio: 0.01, " ++ credit ++ ")\n",
    "rule e1 antenna_electrical(gate, cont, m1; max_ratio: 0.01, " ++ credit ++ ")\n",
    "rule wells antenna_well(gate, well, sd; measure: imbalance, max_ratio: 0.01)\n",
    "rule tech antenna_technology(gate, m1, m2; technology: soi, max_ratio: 0.01, gate_factor: none)\n",
};

// ---- private ----

/// Eight to sixteen rectangles a layer, 1 to 7 squares of 100 nm on a side,
/// on a field of 40 squares: a shape overlaps some and misses most.
fn layout(arena: Allocator, random: std.Random) !fixture.Layout {
    var l: fixture.Layout = .{};
    for (layers) |layer| for (0..random.intRangeAtMost(usize, 8, 16)) |_| {
        const x = random.intRangeLessThan(i64, 0, 34);
        const y = random.intRangeLessThan(i64, 0, 34);
        try l.rect(arena, layer, 100 * x, 100 * y, 100 * (x + random.intRangeAtMost(i64, 1, 7)), 100 * (y + random.intRangeAtMost(i64, 1, 7)));
    };
    return l;
}

/// The findings of `ran`'s rule `id`, and its row, spelled out.
fn printed(arena: Allocator, ran: *const fixture.Ran, id: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (ran.rows) |r| if (std.mem.eql(u8, r.id, id)) try out.print(arena, "{any} {d}\n", .{ r.outcome, r.examined });
    for (ran.findings) |f| if (std.mem.eql(u8, f.id, id)) try out.print(arena, "{any}\n", .{f});
    return out.items;
}

test "an antenna row reads the same after other rows as alone" {
    // Oracle: metamorphic. A row alone shares nothing: its run is the
    // reference for the same row among all, forwards and backwards, down to
    // the last bit of every value. Each row reports somewhere, so none
    // agrees by being silent.
    var reported: [rows.len]usize = @splat(0);
    for (0..24) |seed| {
        var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
        defer arena_state.deinit();
        const arena = arena_state.allocator();
        var prng: std.Random.DefaultPrng = .init(seed);
        const drawn = try layout(arena, prng.random());
        var backwards: [rows.len][]const u8 = rows;
        std.mem.reverse([]const u8, &backwards);
        const together = [_]fixture.Ran{
            try fixture.run(arena, &.{ .name = "all", .deck = try std.mem.concat(arena, u8, &.{ process, try std.mem.concat(arena, u8, &rows) }), .layout = drawn }),
            try fixture.run(arena, &.{ .name = "backwards", .deck = try std.mem.concat(arena, u8, &.{ process, try std.mem.concat(arena, u8, &backwards) }), .layout = drawn }),
        };
        for (rows, &reported) |row, *n| {
            var words = std.mem.tokenizeScalar(u8, row, ' ');
            _ = words.next();
            const id = words.next().?;
            const alone = try fixture.run(arena, &.{ .name = id, .deck = try std.mem.concat(arena, u8, &.{ process, row }), .layout = drawn });
            const want = try printed(arena, &alone, id);
            for (&together) |*t| try testing.expectEqualStrings(want, try printed(arena, t, id));
            n.* += alone.findings.len;
        }
    }
    for (reported) |n| try testing.expect(n > 0);
}

test "a gate over two poly shapes on two nets takes the lower net" {
    // Oracle: worked by hand. A net's number is the rank of its first shape
    // in the store, whose layers stand by name: cuts first, then metal, then
    // poly. So a net with a cut is below one without, and of two with one,
    // the net of the cut drawn first. One gate of 0.06 um2 lies over poly A
    // and B; the wire on A has 0.06 um2 and the one on B 0.24 um2, so the
    // ratio names the net the gate took.
    const Wire = struct { cont: i64, m1: [2]i64 };
    const on_a: Wire = .{ .cont = 50, .m1 = .{ 0, 300 } };
    const on_b: Wire = .{ .cont = 450, .m1 = .{ 400, 1600 } };
    const Case = struct { wires: []const Wire, ratio: f64 };
    for ([_]Case{
        .{ .wires = &.{on_a}, .ratio = 1.0 },
        .{ .wires = &.{on_b}, .ratio = 4.0 },
        .{ .wires = &.{ on_a, on_b }, .ratio = 1.0 },
        .{ .wires = &.{ on_b, on_a }, .ratio = 4.0 },
    }) |case| {
        var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
        defer arena_state.deinit();
        const arena = arena_state.allocator();
        var l: fixture.Layout = .{};
        for ([_]i64{ 0, 400 }) |x| try l.rect(arena, "poly", x, 0, x + 200, 400);
        try l.rect(arena, "gate", 0, 0, 600, 100);
        for (case.wires) |w| {
            try l.rect(arena, "cont", w.cont, 250, w.cont + 100, 350);
            try l.rect(arena, "m1", w.m1[0], 200, w.m1[1], 400);
        }
        const ran = try fixture.run(arena, &.{ .name = "two", .deck = process ++ "rule m1 antenna(gate, m1; max_ratio: 0.5, " ++ plain ++ ")\n", .layout = l });
        errdefer std.debug.print("{any}\n", .{ran});
        try testing.expectEqual(1, ran.findings.len);
        try testing.expect(fixture.same(.ratio(case.ratio), ran.findings[0].measured));
    }
}
