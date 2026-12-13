//! `pattern` statements: a written pattern is its rows of the stored
//! table, prints back to text that reads to the same table, and every
//! refusal carries its code at the statement or name it names.

const std = @import("std");
const testing = std.testing;
const ingest = @import("ingest");
const geom = @import("geom");
const deck = ingest.deck;
const pat = deck.pattern;
const Code = deck.Code;
const fx = @import("fixture.zig");
const same = @import("../deep.zig").same;
const gpa = testing.allocator;

/// An RC-triggered clamp whose gate net is open, and a grounded-gate NMOS
/// with a width bound.
const two =
    \\pattern rc_clamp(power, ground) open (gate) [
    \\    resistor "*" (power, trig),
    \\    capacitor "*" (trig, ground),
    \\    chain 1 to 3 (trig, gate) [
    \\        mos "*pfet*" (in, power, out),
    \\        mos "*nfet*" (in, ground, out),
    \\    ],
    \\    mos "*nfet*" (gate, ground, power) w >= 20um l <= 1um,
    \\]
    \\pattern ggnmos(pad, ground) [mos "*nfet*" (ground, ground, pad) nf >= 2 area >= 1um2]
    \\
;

// ---- private ----

/// `body` (after the fixture's header) is refused with `code` at the
/// first occurrence of `needle`.
fn coded(body: []const u8, code: Code, needle: []const u8) !void {
    const text = try std.mem.concat(gpa, u8, &.{ fx.head, body });
    defer gpa.free(text);
    var o = try fx.runText(text);
    defer o.deinit();
    const at = std.mem.indexOf(u8, text, needle).?;
    for (try fx.errors(&o)) |d| if (d.code == code) {
        if (d.start == at) return;
        std.debug.print("{t} at {d} `{s}`, wanted at {d} `{s}`: {s}\n", .{ code, d.start, text[d.start..d.end], at, needle, d.message });
        return error.TestUnexpectedResult;
    };
    std.debug.print("wanted {t} for {s}, got:\n", .{ code, body });
    for (o.diag.diagnostics) |d| std.debug.print("  {t} {s}\n", .{ d.code, d.message });
    return error.TestUnexpectedResult;
}

// ---- tests ----

test "a written pattern is its rows of the stored table" {
    // Oracle: hand-worked from the text: nets numbered in order of first
    // mention, outer first, open next; parts in order written, the chain's body
    // marked; bounds in layout units (1 nm: 20 um is 20000, 1 um2 is
    // 1000000 square units).
    var o = try fx.ok(two);
    defer o.deinit();
    const t = &o.d().patterns;
    try testing.expectEqual(2, t.count());
    try fx.expectStrings(&.{ "rc_clamp", "ggnmos" }, t.name.items);
    try testing.expectEqualSlices(u8, &.{ 2, 2 }, t.outer.items);
    try testing.expectEqualSlices(u8, &.{ 1, 0 }, t.open.items);
    try fx.expectStrings(&.{ "power", "ground", "gate", "trig", "in", "out" }, t.netsOf(0));
    try fx.expectStrings(&.{ "pad", "ground" }, t.netsOf(1));
    try testing.expectEqual(pat.Chain{ .lo = 1, .hi = 3, .from = 3, .to = 2 }, t.chain.items[0]);
    try testing.expectEqual(pat.Chain.none, t.chain.items[1]);
    try testing.expectEqualSlices(deck.DeviceKind, &.{ .resistor, .capacitor, .mos, .mos, .mos, .mos }, t.part_kind.items);
    try testing.expectEqualSlices(bool, &.{ false, false, true, true, false, false }, t.part_in_chain.items);
    try testing.expectEqualSlices(u8, &.{ 4, 0, 5 }, t.termsOf(2));
    try testing.expectEqualSlices(u8, &.{ 2, 1, 0 }, t.termsOf(4));
    try testing.expectEqualSlices(u8, &.{ 1, 1, 0 }, t.termsOf(5));
    try testing.expectEqualSlices(pat.BoundParam, &.{ .w, .l, .nf, .area }, t.bound_param.items);
    try testing.expectEqualSlices(pat.Sense, &.{ .at_least, .at_most, .at_least, .at_least }, t.bound_sense.items);
    try testing.expectEqualSlices(i64, &.{ 20000, 1000, 2, 1000000 }, t.bound_value.items);
    var none = try fx.ok("rule m1.w width(met1) >= 140nm\n");
    defer none.deinit();
    try testing.expectEqual(0, none.d().patterns.count());
}

test "every pattern prints and reads back to the same table" {
    // Oracle: law (round trip): the printed text parses to an equal table,
    // and printing that again gives the same bytes.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var diag: deck.Diag = .{};
    const src = try deck.parseSource(a, gpa, fx.head ++ two, try .init(1000), &diag);
    var why: []const u8 = "";
    const printed = try deck.print(a, &src, try .init(1000), &why);
    try testing.expect(std.mem.indexOf(u8, printed, "    chain 1 to 3 (trig, gate) [\n") != null);
    try testing.expect(std.mem.indexOf(u8, printed, "pattern rc_clamp(power, ground) open (gate) [\n") != null);
    const again = try deck.parseSource(a, gpa, printed, try .init(1000), &diag);
    try testing.expect(same(src.patterns, again.patterns));
    try testing.expectEqualStrings(printed, try deck.print(a, &again, try .init(1000), &why));
}

test "each pattern diagnostic carries its code" {
    // Oracle: the code catalogue (diagnostic.zig `Code`): a name stated
    // twice is E3702 at the second name; a malformed pattern E3701 at the
    // statement or the word that is wrong.
    try coded("pattern a(x, y) [resistor \"*\" (x, y)]\npattern a(x, y) [diode \"*\" (x, y)]\n", .E3702, "a(x, y) [diode");
    try coded("pattern a(x, y) [fuse \"*\" (x, y)]\n", .E3701, "fuse");
    try coded("pattern a(x, y) [diode \"*\" (x, y, x)]\n", .E3701, "pattern a");
    try coded("pattern a(x, y) [resistor \"*\" (x, y), resistor \"*\" (p, q)]\n", .E3701, "pattern a");
    try coded("pattern a(x, y) [resistor \"*\" (x, in)]\n", .E3701, "pattern a");
    try coded("pattern a(x, y) [resistor \"*\" (x, y), chain 0 to 2 (x, y) [resistor \"*\" (in, out)]]\n", .E3701, "2 (x");
    try coded("pattern a(x, y) [diode \"*\" (x, y) w >= 1um]\n", .E3701, "pattern a");
    try coded("pattern a(x, x) [resistor \"*\" (x, x)]\n", .E3701, "x) [");
    // An open net named again, and one that is a chain's own.
    try coded("pattern a(x, y) open (x) [resistor \"*\" (x, y)]\n", .E3701, "x) [res");
    try coded("pattern a(x, y) open (m) [chain 1 to 2 (x, y) [resistor \"*\" (in, m), resistor \"*\" (m, out)]]\n", .E3701, "pattern a");
}
