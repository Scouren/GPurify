//! Device property programs (L11) at the edge: a macro and a device line's
//! program lower to the compiled table the hand-worked layout names, and
//! every malformed program is refused with its code where it is written.

const std = @import("std");
const testing = std.testing;
const ingest = @import("ingest");
const deck = ingest.deck;
const props = deck.props;
const Code = deck.Code;
const fx = @import("fixture.zig");
const gpa = testing.allocator;

const devices =
    \\layer gate = poly and diff
    \\layer sd = diff not poly
    \\
;

// ---- private ----

/// `body` (after the fixture's header and `devices`) is refused with `code`
/// at the first occurrence of `needle`, on its line.
fn coded(body: []const u8, code: Code, needle: []const u8) !void {
    const text = try std.mem.concat(gpa, u8, &.{ fx.head, devices, body });
    defer gpa.free(text);
    var o = try fx.runText(text);
    defer o.deinit();
    const at = std.mem.indexOf(u8, text, needle).?;
    const line: u32 = @intCast(std.mem.count(u8, text[0..at], "\n") + 1);
    for (try fx.errors(&o)) |d| if (d.code == code) {
        if (d.start == at and d.line == line) return;
        std.debug.print("{t} at {d} line {d} `{s}`, wanted at {d} line {d} `{s}`: {s}\n", .{ code, d.start, d.line, text[d.start..d.end], at, line, needle, d.message });
        return error.TestUnexpectedResult;
    };
    std.debug.print("wanted {t} for {s}, got:\n", .{ code, body });
    for (o.diag.diagnostics) |d| std.debug.print("  {t} {s}\n", .{ d.code, d.message });
    return error.TestUnexpectedResult;
}

// ---- tests ----

test "a macro called by two recognisers compiles once per recogniser, bound to each one's layers" {
    // Oracle: hand-worked from the text. `junction(s)` reads 2 geometry
    // functions (area of the source, perimeter of `s`), `x` references `j`:
    // instructions are, per row, load 0, load 1, `+`, literal, `*`; `x`
    // aliases `j`'s `*`. Row 0 binds `s` to sd, row 1 to diff; both read
    // terminal position 1 as `source`.
    var o = try fx.ok(devices ++
        \\properties junction(s) (x = j, j = (area(source) / 5nm + perimeter(s)) * 2)
        \\device mos gate model "n" terminals [poly, sd, sd] properties junction(sd)
        \\device mos gate model "p" terminals [poly, diff, sd] properties junction(diff)
        \\device mos gate model "q" terminals [poly, sd, sd]
        \\
    );
    defer o.deinit();
    const code = o.d().devices.code;
    try testing.expectEqual(@as(usize, 3), code.programs.len);
    try testing.expectEqual(@as(u8, 0), code.programs[2].outs_len);
    for (code.programs[0..2], [_][]const u8{ "sd", "diff" }, 0..) |g, s, k| {
        try testing.expectEqual(@as(u8, 2), g.outs_len);
        try testing.expectEqual(@as(u8, 2), g.loads_len);
        const loads = code.loads[g.loads..][0..g.loads_len];
        try testing.expectEqual(props.Func.area, loads[0].func);
        try testing.expectEqual(props.Place{ .kind = .terminal, .at = 1 }, loads[0].a);
        try testing.expectEqual(props.Func.perimeter, loads[1].func);
        try testing.expectEqual(props.Place{ .kind = .layer, .at = @backingInt(o.layer(s)) }, loads[1].a);
        const t = code.instructions(@intCast(k));
        const want = [_]deck.expr.Tag{ .column, .number, .div, .column, .add, .number, .mul };
        try testing.expectEqualSlices(deck.expr.Tag, &want, t.tag);
        const outs = code.outs[g.outs..][0..g.outs_len];
        try testing.expectEqualStrings("x", outs[0].name);
        try testing.expectEqualStrings("j", outs[1].name);
        try testing.expectEqual(@as(u32, 6), outs[0].node);
        try testing.expectEqual(@as(u32, 6), outs[1].node);
        try testing.expectEqual(@as(u64, 0b11), outs[0].reads);
        try testing.expectEqual(@as(i8, 1), outs[0].ty.length);
    }
}

test "every malformed program is refused with its code on its line" {
    // Oracle: the spec's list (L-PROP brief): unknown function, wrong
    // arity, a layer the recogniser does not read, a cycle, a division by
    // a constant zero; and the language's own refusals, each placed by
    // hand at the token the reference page names.
    const mos = "device mos gate model \"n\" terminals [poly, sd, sd] properties ";
    try coded(mos ++ "(x = volume(seed))\n", .E3106, "volume");
    try coded(mos ++ "(x = area(seed, sd))\n", .E3106, "area(seed, sd)");
    try coded(mos ++ "(x = area(met1))\n", .E3901, "area(met1)");
    try coded("properties m(l) (x = area(l))\n" ++ mos ++ "m(met2)\n", .E3901, "m(met2)");
    try coded(mos ++ "(a = perimeter(seed) + b, b = a * 2)\n", .E3902, "a * 2");
    try coded(mos ++ "(a = a)\n", .E3902, "a)");
    try coded(mos ++ "(x = area(seed) / (2 - 2))\n", .E3903, "(2 - 2)");
    try coded(mos ++ "(x = perimeter(seed) / 0nm)\n", .E3903, "0nm)");
    try coded(mos ++ "nothing(sd)\n", .E3904, "nothing");
    try coded("properties m(l) (x = area(l))\n" ++ mos ++ "m(sd, diff)\n", .E3904, "m(sd, diff)");
    try coded(mos ++ "(x = area(seed), x = area(seed))\n", .E3905, "x = area(seed))");
    try coded("properties m() (x = area(seed))\nproperties m() (y = area(seed))\n", .E3905, "m() (y");
    try coded("properties m(seed) (x = area(seed))\n", .E3905, "seed) (x");
    try coded(mos ++ "(x = count(seed))\n", .E3906, "count(seed)");
    try coded(mos ++ "(x = width(sd))\n", .E3906, "width(sd)");
    try coded(mos ++ "(x = shared(gate))\n", .E3906, "shared(gate)");
    try coded(mos ++ "(w = area(seed))\n", .E3907, "w =");
    try coded(mos ++ "(x = area(seed) > 25nm2)\n", .E3907, "x =");
    try coded(mos ++ "(x = area(seed) / area(seed))\n", .E3907, "x =");
    try coded(mos ++ "(nturns = count(sd))\n", .E3907, "nturns");
    try coded(mos ++ "(x = area(emitter))\n", .E3901, "area(emitter)");
    try coded(mos ++ "(x = area(pin4))\n", .E3901, "area(pin4)");
    try coded(mos ++ "(x = area(nowhere))\n", .E3101, "nowhere");
    try coded(mos ++ "(x = count(sd)) properties (z = count(sd))\n", .E3905, "properties (z");
}
