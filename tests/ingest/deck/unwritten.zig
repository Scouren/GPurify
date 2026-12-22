//! `unwritten` lines (gap F30): each lowers to its layers and names, prints
//! back to text that reads to the same line, and refuses a layer, an id or
//! a list that would say nothing.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const ingest = @import("ingest");
const geom = @import("geom");
const deck = ingest.deck;
const fx = @import("fixture.zig");
const gpa = testing.allocator;

const two =
    \\unwritten fuse.rules met3 rules ["EF.01", "EF.02"]
    \\for name in [cell] {
    \\    unwritten {name}.devices [diff, poly] devices ["efuse"]
    \\}
    \\
;

test "an unwritten line lowers to its drawn layers and its names" {
    // Oracle: the language spec (docs/src/reference/deck/layers.md): an id,
    // one drawn layer or a list of them, `rules` or `devices`, and names.
    var o = try fx.ok(two);
    defer o.deinit();
    const lines = o.d().unwritten;
    try testing.expectEqual(2, lines.len);
    try testing.expectEqual(o.id("fuse.rules"), lines[0].id);
    try testing.expectEqual(.rules, lines[0].what);
    try testing.expectEqualSlices(geom.LayerId, &.{o.layer("met3")}, lines[0].layers);
    try fx.expectStrings(&.{ "EF.01", "EF.02" }, lines[0].names);
    try testing.expectEqual(o.id("cell.devices"), lines[1].id);
    try testing.expectEqual(.devices, lines[1].what);
    try testing.expectEqualSlices(geom.LayerId, &.{ o.layer("diff"), o.layer("poly") }, lines[1].layers);
    try fx.expectStrings(&.{"efuse"}, lines[1].names);
    var none = try fx.ok("rule m.w width(met1) >= 140nm\n");
    defer none.deinit();
    try testing.expectEqual(0, none.d().unwritten.len);
}

test "an unwritten line prints and reads back to the same line" {
    // Oracle: law (round trip): the printed text parses to an equal source.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var diag: deck.Diag = .{};
    const src = try deck.parseSource(a, gpa, fx.head ++ two, try .init(1000), &diag);
    var why: []const u8 = "";
    const printed = try deck.print(a, &src, try .init(1000), &why);
    const again = try deck.parseSource(a, gpa, printed, try .init(1000), &diag);
    try testing.expectEqual(2, again.unwritten.items.len);
    try testing.expectEqualDeep(src.unwritten.items, again.unwritten.items);
}

test "a devices line's part of a drawn layer leads back to that layer" {
    // Oracle: by hand: `part` is poly with area taken away twice, `wide`
    // adds diff's to it. A run that keeps the hierarchy reads poly for it.
    var o = try fx.ok("layer part = (poly not met1).not_interacting(diff)\nlayer wide = part or diff\nunwritten f part devices [\"a\"]\n");
    defer o.deinit();
    const layers = &o.d().layers;
    try testing.expectEqualSlices(geom.LayerId, &.{o.layer("part")}, o.d().unwritten[0].layers);
    try testing.expectEqual(o.layer("poly"), deck.unwritten.drawnBase(layers, o.layer("part")).?);
    try testing.expectEqual(o.layer("poly"), deck.unwritten.drawnBase(layers, o.layer("poly")).?);
    try testing.expectEqual(null, deck.unwritten.drawnBase(layers, o.layer("wide")));
}

test "an unwritten line that would say nothing is refused" {
    // Oracle: the spec's refusals: an id of its own, drawn layers, one of
    // two words, at least one name and each once.
    try fx.oneError("unwritten f met9 rules [\"a\"]\n", "unknown layer `met9`");
    try fx.oneError("layer gate = poly and diff\nunwritten f gate rules [\"a\"]\n", "`gate` is derived; an `unwritten` line of rules reads drawn layers");
    try fx.malformed("layer wide = poly or diff\nunwritten f wide devices [\"a\"]\n", "wide is no part of one drawn layer");
    try fx.malformed("layer wide = poly.sized(10nm)\nunwritten f wide devices [\"a\"]\n", "wide is no part of one drawn layer");
    try fx.oneError("unwritten f met1 checks [\"a\"]\n", "expected rules or devices, found `checks`");
    try fx.oneError("unwritten f met1 rules []\n", "expected a list of the rules' names in quotes");
    try fx.oneError("unwritten f met1 rules [\"a\", \"a\"]\n", "\"a\" is listed twice");
    try fx.oneError("unwritten f met1 rules [\"a\"]\nunwritten f met2 rules [\"b\"]\n", "`f` is already stated");
    try fx.malformed("rule f width(met1) >= 140nm\nunwritten f met1 rules [\"a\"]\n", "a rule of the deck has that id");
}
