//! The substrate noise deck form (reports E30, P31): its constructor states
//! what its deck spelling does, it survives the printer, and the values a
//! row cannot hold are refused. New in GPurify: no Rust original.
//!
//! Contents:
//! - tests: the constructor equal to the text, the printer round trip, the
//!   refusals

const std = @import("std");
const testing = std.testing;
const check = @import("check");
const common = @import("common.zig");
const DeckBuilder = check.deck.DeckBuilder;
const row = check.deck.rules.row;

const text =
    \\grid 1nm
    \\layer tap = gds(1, 0)
    \\connect conductors [tap]
    \\rule noise.dc substrate_noise(; aggressors: ["clk", "io"], currents: [100uA, 2.5mA], victims: ["vref"], max: 5mV)
    \\rule noise.rf substrate_noise(; aggressors: ["clk"], currents: [1mA], victims: ["vref", "lna_in"], quiet: ["vss"], frequencies: [0MHz, 100MHz, 2.4GHz], max: 1mV)
    \\
;

// ---- private ----

/// `text` built in code, statement by statement.
fn build(b: *DeckBuilder) anyerror!void {
    try b.layer("tap", .{ 1, 0 });
    try b.doc.connectivity.conductors.append(b.arena, "tap");
    try b.rule("noise.dc", row(.substrate_noise, .{}, .{ .aggressor = &.{ "clk", "io" }, .current = &.{ 100, 2500 }, .victim = &.{"vref"}, .max = 5 }));
    try b.rule("noise.rf", row(.substrate_noise, .{}, .{ .aggressor = &.{"clk"}, .current = &.{1000}, .victim = &.{ "vref", "lna_in" }, .quiet = &.{"vss"}, .frequency = &.{ 0, 100, 2400 }, .max = 1 }));
}

// ---- tests ----

test "the substrate noise form has a constructor equal to its text" {
    // Oracle: differential against the parser, the same deck written as
    // text: currents in µA (2.5 mA is 2500), frequencies in MHz (2.4 GHz is
    // 2400), the limit in mV.
    try common.assertBuildEqualsText("substrate noise", text, build);
}

test "the substrate noise form survives printing" {
    // Oracle: round trip: the deck prints, compiles back typed the same and
    // prints again to the same text; the omitted `quiet` and `frequencies`
    // stay omitted.
    var c = try common.compileText(text, 1000);
    defer c.deinit();
    try common.assertRoundTrip("substrate noise", &c);
}

test "a substrate noise row a solve cannot read is refused" {
    // Oracle: the refusals docs/src/reference/erc/electromigration.md (ERC-E16)
    // states: a current per aggressor, a positive limit, no negative
    // frequency, an aggressor and a victim named.
    const swaps = [_][2][]const u8{
        .{ "currents: [100uA, 2.5mA]", "currents: [100uA]" },
        .{ "max: 5mV", "max: 0mV" },
        .{ "frequencies: [0MHz, 100MHz, 2.4GHz]", "frequencies: [-1MHz]" },
        .{ "victims: [\"vref\"], ", "" },
        .{ "aggressors: [\"clk\", \"io\"], currents: [100uA, 2.5mA], ", "" },
    };
    for (swaps) |s| {
        const swapped = try std.mem.replaceOwned(u8, testing.allocator, text, s[0], s[1]);
        defer testing.allocator.free(swapped);
        if (!common.refused(swapped)) {
            std.debug.print("accepted: {s} -> {s}\n", .{ s[0], s[1] });
            return error.TestExpectedRefusal;
        }
    }
}
