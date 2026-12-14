//! A translated SVRF `NET AREA RATIO` run through fixture.zig: the
//! antenna row the foreign front end writes flags the net the Calibre
//! statement's own bracket flags, at the connectivity of the `CONNECT`s
//! above it (`DRC INCREMENTAL CONNECT YES`), and no net a ratio over every
//! `CONNECT` would.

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
