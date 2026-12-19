//! A translated SVRF `NET AREA RATIO` run through fixture.zig: the
//! antenna row the foreign front end writes flags the net the Calibre
//! statement's own bracket flags, at the connectivity of the `CONNECT`s
//! above it (`DRC INCREMENTAL CONNECT YES`), and no net a ratio over every
//! `CONNECT` would; a bracket summing several layers is one ratio at one
//! stage (`stage:`), not a sum of per-stage ratios; and a `stage:` below a
//! collector refuses the row.

const std = @import("std");
const testing = std.testing;
const ingest = @import("ingest");
const fixture = @import("fixture.zig");
const Measurement = @import("check").report.Measurement;

const src =
    \\PRECISION 1000
    \\LAYER gate 1
    \\LAYER poly 2
    \\LAYER metal1 3
    \\LAYER contact 4
    \\DRC INCREMENTAL CONNECT YES
    \\CONNECT gate poly
    \\Ant.poly {
    \\NET AREA RATIO poly gate > 100
    \\  [AREA(poly) / AREA(gate)]
    \\}
    \\CONNECT metal1 poly BY contact
    \\
;

const summed =
    \\PRECISION 1000
    \\LAYER gate 1
    \\LAYER poly 2
    \\LAYER metal1 3
    \\LAYER contact 4
    \\LAYER metal2 5
    \\LAYER via1 6
    \\DRC INCREMENTAL CONNECT YES
    \\CONNECT gate poly
    \\CONNECT metal1 poly BY contact
    \\CONNECT metal2 metal1 BY via1
    \\Ant.m2 {
    \\NET AREA RATIO metal2 metal1 poly gate > 300
    \\  [(AREA(metal1) + AREA(poly)) / AREA(gate)]
    \\}
    \\
;

// ---- private ----

/// Two 1 um^2 gates, each under a 50 um^2 poly plate and a metal1 plate
/// (260 and 290 um^2), the two metal1 plates joined by a metal2 strip.
fn joined(a: std.mem.Allocator) !fixture.Layout {
    var l: fixture.Layout = .{};
    for ([_][2]i64{ .{ 0, 260 }, .{ 100_000, 290 } }) |g| {
        const x = g[0];
        try l.rect(a, "gate", x, 0, x + 1000, 1000);
        try l.rect(a, "poly", x, 0, x + 5000, 10_000);
        try l.rect(a, "contact", x + 2000, 8000, x + 2200, 8200);
        try l.rect(a, "metal1", x, 8000, x + g[1] * 100, 18_000);
        try l.rect(a, "via1", x + 20_000, 15_000, x + 20_200, 15_200);
    }
    try l.rect(a, "metal2", 20_000, 15_000, 120_200, 15_200);
    return l;
}

// ---- tests ----

test "a translated NET AREA RATIO flags the nets its bracket flags at the CONNECTs above it" {
    // Oracle: hand arithmetic from the statement's bracket, AREA(poly) /
    // AREA(gate) per net, `> 100` flagged, the nets those of `CONNECT gate
    // poly` alone. Net A: a 1 um^2 gate under a 10 x 10.1 um poly plate,
    // 101 / 1 = 101, flagged. Net B: a 1 um^2 gate under a 10 x 10 um
    // plate, 100 / 1 = 100, not above the limit. A metal1 strip joins the
    // plates through two contacts, so over every CONNECT the one net reads
    // 201 / 2 = 100.5: a run on those nets would report 100.5, not 101.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const files = [_]ingest.foreign.File{.{ .name = "deck.svrf", .text = src }};
    const t = switch (try ingest.foreign.translate(a, testing.allocator, .svrf, &files, .{})) {
        .need => return error.TestUnexpectedResult,
        .done => |t| t,
    };
    try testing.expect(std.mem.indexOf(u8, t.text.?, "rule Ant.poly antenna(gate, poly; max_ratio: 100,") != null);
    var l: fixture.Layout = .{};
    try l.rect(a, "gate", 0, 0, 1000, 1000);
    try l.rect(a, "poly", 0, 0, 10_000, 10_100);
    try l.rect(a, "gate", 20_000, 0, 21_000, 1000);
    try l.rect(a, "poly", 20_000, 0, 30_000, 10_000);
    try l.rect(a, "contact", 5000, 9000, 5200, 9200);
    try l.rect(a, "contact", 25_000, 9000, 25_200, 9200);
    try l.rect(a, "metal1", 0, 8900, 30_000, 9300);
    const findings = [_]fixture.Finding{.{ .measured = Measurement.ratio(101), .at = .{ 500, 500 } }};
    const expect = [_]fixture.Expect{.{ .id = "Ant.poly", .findings = &findings }};
    try fixture.checkAll(&.{.{ .name = "erc/antenna/svrf_net_area_ratio", .deck = t.text.?, .layout = l, .expect = &expect }});
}

test "a translated NET AREA RATIO summing two layers is one ratio over the net at its stage" {
    // Oracle: hand arithmetic from the statement's bracket, (AREA(metal1)
    // + AREA(poly)) / AREA(gate) on the nets of all three CONNECTs, `> 300`
    // flagged. The metal2 strip joins both gates into one net: (50 + 260 +
    // 50 + 290) / (1 + 1) = 325, one finding. GPurify's per-stage sum
    // without `stage:` would read 50 + 260 = 310 and 50 + 290 = 340, two
    // findings, so the expected findings tell the two apart.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const files = [_]ingest.foreign.File{.{ .name = "deck.svrf", .text = summed }};
    const t = switch (try ingest.foreign.translate(a, testing.allocator, .svrf, &files, .{})) {
        .need => return error.TestUnexpectedResult,
        .done => |t| t,
    };
    try testing.expect(std.mem.indexOf(u8, t.text.?, "rule Ant.m2 antenna(gate, metal1, poly; max_ratio: 300,") != null);
    try testing.expect(std.mem.indexOf(u8, t.text.?, ", stage: metal2)") != null);
    const findings = [_]fixture.Finding{.{ .measured = Measurement.ratio(325) }};
    const expect = [_]fixture.Expect{.{ .id = "Ant.m2", .findings = &findings }};
    try fixture.checkAll(&.{.{ .name = "erc/antenna/svrf_summed_ratio", .deck = t.text.?, .layout = try joined(a), .expect = &expect }});
}

test "an antenna row whose stage is below one of its collectors is refused" {
    // Oracle: spec example, docs/src/reference/erc/antenna.md (ERC-A3,
    // `stage`): metal2 is etched after poly, so poly's etch holds no
    // metal2 to measure; the row is refused, not run on a guess.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const deck =
        \\grid 0.001um
        \\layer gate = gds(1, 0)
        \\layer poly = gds(2, 0)
        \\layer metal1 = gds(3, 0)
        \\layer contact = gds(4, 0)
        \\layer metal2 = gds(5, 0)
        \\layer via1 = gds(6, 0)
        \\connect conductors [gate, poly, metal1, metal2]
        \\connect touch_within_layer
        \\layer gate_poly_overlap = gate and poly
        \\connect via gate_poly_overlap [gate, poly]
        \\connect via contact [metal1, poly]
        \\connect via via1 [metal2, metal1]
        \\rule Ant.low antenna(gate, metal2; max_ratio: 300, sidewall: none, diode: none, diode_area: none, diode_min: none, stage: poly)
        \\
    ;
    const expect = [_]fixture.Expect{.{ .id = "Ant.low", .outcome = .refused }};
    try fixture.checkAll(&.{.{ .name = "erc/antenna/stage_below_collector", .deck = deck, .layout = try joined(a), .expect = &expect }});
}
