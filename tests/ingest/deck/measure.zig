//! The measure language at deck load (D50, D55): `measure` rules parse to
//! typed nodes, print back to text that parses to the same source, and
//! every refusal carries its code at the span it names.

const std = @import("std");
const testing = std.testing;
const ingest = @import("ingest");
const geom = @import("geom");
const deck = ingest.deck;
const Code = deck.Code;
const fx = @import("fixture.zig");
const same = @import("../deep.zig").same;
const gpa = testing.allocator;

/// Every operator, function, source and part once.
const every_form =
    \\rule m.area measure(figures(met1), require: area >= 0.04um2)
    \\rule m.cheese measure(figures(met1, manhattan), require: (if holes == 0 then area else 0nm2) <= 2.25um2, message: "slot a wide plate")
    \\rule m.aspect warning measure(figures(met1, manhattan), require: max(width, height) / min(width, height) <= 3)
    \\rule m.hole measure(holes(met2), require: area >= 40000nm2)
    \\rule m.space measure(pairs(met1; within: 100nm), require: space >= 100nm)
    \\rule m.cross measure(pairs(met1, met2; within: 100nm), require: space >= 100nm)
    \\rule m.prl measure(pairs(met1, manhattan; within: 200nm), where: run >= 500nm and not (space == 0nm), require: space >= 200nm)
    \\rule m.arith measure(figures(met1), where: holes != 0 or -width < -1um or width / height > 50%, require: sqrt(area) * 2 - abs(width - height) / 2 + min(width, height, 5um) > 50nm)
    \\rule m.expr measure(figures(met1 and met2), require: area >= 0.04um2)
    \\rule m.inside measure(figures(met1, met2), where: covered > 0um2, require: covered / area <= 50%)
    \\rule m.edge measure(edges(met1), require: length >= 100nm)
    \\rule m.dense measure(windows(met1; step: 50um, window: 100um), where: area > 0nm2, require: density >= 0.2)
    \\rule m.total measure(layer(met2, manhattan), where: figures <= 40, require: area + perimeter * 10nm <= 2um2)
    \\rule m.props measure(figures(met1), require: area >= 1um2, message: "small", property: w = width, ratio = width / height, n = holes + 1)
    \\
;

// ---- private ----

/// The span of the `nth` (from 0) occurrence of `needle` in `text`.
fn spanOf(text: []const u8, needle: []const u8, nth: usize) [2]u32 {
    var from: usize = 0;
    var at: usize = 0;
    for (0..nth + 1) |_| {
        at = std.mem.indexOfPos(u8, text, from, needle).?;
        from = at + 1;
    }
    return .{ @intCast(at), @intCast(at + needle.len) };
}

/// `body` (after the fixture's header) is refused with code `code` exactly
/// at the `nth` occurrence of `needle` in the whole text.
fn coded(body: []const u8, code: Code, needle: []const u8, nth: usize) !void {
    const text = try std.mem.concat(gpa, u8, &.{ fx.head, body });
    defer gpa.free(text);
    var o = try fx.runText(text);
    defer o.deinit();
    const want = spanOf(text, needle, nth);
    for (try fx.errors(&o)) |d| if (d.code == code) {
        if (d.start == want[0] and d.end == want[1]) return;
        std.debug.print("{t} at {d}..{d} `{s}`, wanted `{s}` at {d}..{d}: {s}\n", .{ code, d.start, d.end, text[d.start..d.end], needle, want[0], want[1], d.message });
        return error.TestUnexpectedResult;
    };
    std.debug.print("wanted {t} for {s}, got:\n", .{ code, body });
    for (o.diag.diagnostics) |d| std.debug.print("  {t} {s}\n", .{ d.code, d.message });
    return error.TestUnexpectedResult;
}

fn parsed(a: std.mem.Allocator, text: []const u8) !deck.DeckSource {
    var diag: deck.Diag = .{};
    return deck.parseSource(a, gpa, text, try .init(1000), &diag) catch |err| {
        for (diag.diagnostics) |d| std.debug.print("{d}:{d}: {s}\n", .{ d.line, d.col, d.message });
        return err;
    };
}

test "a measure rule is its kind's row and its typed program" {
    // Oracle: hand-worked. On a 1 nm layout grid 0.04 um2 is 40000 square
    // grid units; `area >= 0.04um2` is the area column (a square length),
    // the number, then the comparison over them, children first.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const src = try parsed(arena.allocator(), fx.head ++ "rule m.area measure(figures(met1), require: area >= 0.04um2, message: \"too small\")\n");
    try testing.expectEqual(1, src.rules.items.len);
    try testing.expectEqualStrings("measure", src.rules.items[0].kind);
    try fx.expectStrings(&.{"met1"}, src.rules.items[0].layers);
    const m = src.measures;
    try testing.expectEqual(1, m.rules.items.len);
    const row = m.rules.items[0];
    try testing.expectEqualStrings("m.area", row.rule);
    try testing.expectEqualStrings("too small", row.message);
    try testing.expectEqual(deck.measure.Source.figures, row.source);
    const e = m.exprs.slice();
    try testing.expectEqualSlices(deck.expr.Tag, &.{ .column, .number, .ge }, e.tag);
    try testing.expectEqual(@as(i8, 2), e.ty[0].length);
    try testing.expectEqual(@as(f64, 40000), e.numbers[e.lhs[1]]);
    try testing.expect(e.ty[2].condition);
    try testing.expectEqual(@as(u32, 2), row.require);
    try testing.expectEqual(deck.measure.no_node, row.where);
}

test "precedence: products before sums before comparisons before not, and, or" {
    // Oracle: the documented binding powers (docs/src/reference/deck/
    // measure.md), worked by hand: `a + b * c` multiplies first, `-x * y`
    // negates first, and `not a and b` negates only `a`.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const src = try parsed(arena.allocator(), fx.head ++ "rule r measure(figures(met1), where: not holes == 0 and width > 1um, require: width + height * 2 >= -width * 3)\n");
    const e = src.measures.exprs.slice();
    try testing.expectEqualSlices(deck.expr.Tag, &.{
        .column, .number, .eq, .not, .column, .number, .gt, .@"and", // where
        .column, .column, .number, .mul, .add, .column, .neg, .number, .mul, .ge, // require
    }, e.tag);
}

test "every form prints and reads back to the same source and the same deck" {
    // Oracle: law (round trip): `print` is the parser's inverse, so the
    // printed text parses to an equal source (nodes, types and numbers
    // included), and both lower to equal decks.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const src = try parsed(a, fx.head ++ every_form);
    try testing.expectEqual(14, src.measures.rules.items.len);
    try testing.expectEqual(3, src.measures.properties.items.len);
    var why: []const u8 = "";
    const printed = deck.print(a, &src, try .init(1000), &why) catch |err| {
        std.debug.print("{s}\n", .{why});
        return err;
    };
    const again = try parsed(a, printed);
    errdefer std.debug.print("printed:\n{s}\n", .{printed});
    try testing.expectEqual(src.measures.exprs.len(), again.measures.exprs.len());
    try testing.expectEqualSlices(deck.expr.Tag, src.measures.exprs.tag.items, again.measures.exprs.tag.items);
    try testing.expectEqualSlices(f64, src.measures.exprs.numbers.items, again.measures.exprs.numbers.items);
    try testing.expect(same(src.measures, again.measures));
    try testing.expect(same(src.rules.items, again.rules.items));
    // The printed text is a fixed point.
    var why2: []const u8 = "";
    try testing.expectEqualStrings(printed, try deck.print(a, &again, try .init(1000), &why2));
    var diag: deck.Diag = .{};
    var s1: geom.StrTable = .empty;
    defer s1.deinit(gpa);
    var s2: geom.StrTable = .empty;
    defer s2.deinit(gpa);
    const d1 = try deck.lower(a, gpa, &src, &s1, &diag);
    const d2 = try deck.lower(a, gpa, &again, &s2, &diag);
    try testing.expect(same(d1.rules, d2.rules));
    try testing.expect(same(d1.measures, d2.measures));
}

test "each measure diagnostic carries its code at its span" {
    // Oracle: the code catalogue (diagnostic.zig `Code`) and the spans the
    // reference names: the offending name, literal, operand pair or part.
    try coded("rule a measure(figures(met1), require: aera >= 1um2)\n", .E3101, "aera", 0);
    try coded("rule a measure(figures(met1), require: area >= 100nm)\n", .E3102, "area >= 100nm", 0);
    try coded("rule a measure(figures(met1), where: holes + 1, require: area >= 1um2)\n", .E3103, "holes + 1", 0);
    try coded("rule a measure(figures(met1), require: (area >= 1um2) + 1 >= 2)\n", .E3104, "(area >= 1um2) + 1", 0);
    try coded("rule a measure(figures(met1), require: area >= 5mV)\n", .E3105, "5mV", 0);
    try coded("rule a measure(figures(met1), require: foo(area) >= 1um2)\n", .E3106, "foo", 0);
    try coded("rule a measure(figures(met1), require: abs(area, area) >= 1um2)\n", .E3106, "abs(area, area)", 0);
    try coded("rule a measure(figures(met1), require: area + 1um2)\n", .E3107, "area + 1um2", 0);
    try coded("rule a measure(blobs(met1), require: area >= 1um2)\n", .E3108, "blobs", 0);
    try coded("rule a measure(holes(met1, met2), require: area >= 1um2)\n", .E3108, "holes(met1, met2)", 0);
    try coded("rule a measure(figures(met1), require: covered <= 1um2)\n", .E3109, "covered", 0);
    try coded("rule a measure(pairs(met1, met2; within: 100nm), require: run >= 1um)\n", .E3109, "run", 0);
    try coded("rule a measure(pairs(met1; within: 100nm), require: run >= 1um)\n", .E3109, "run", 0);
    try coded("rule a measure(layer(met1), require: area >= 1um2)\n", .E3109, "area", 0);
    try coded("rule a measure(edges(met1; within: 1um), require: length >= 1um)\n", .E3108, "within", 0);
    try coded("rule a measure(figures(met1))\n", .E3110, "figures(met1))", 0);
    try coded("rule a measure(windows(met1; window: 1um), require: density >= 0.3)\n", .E3110, "windows(met1; window: 1um)", 0);
    try coded("rule a measure(windows(met1; window: 1um, step: 1um, window: 2um), require: density >= 0.3)\n", .E3110, "window", 2);
    try coded("rule a measure(pairs(met1), require: space >= 1um)\n", .E3110, "pairs(met1)", 0);
    try coded("rule a measure(figures(met1), require: area >= 1um2, require: area >= 1um2)\n", .E3110, "require", 1);
    try coded("rule a measure(figures(met1), require: area * area * area >= 1um2)\n", .E3111, "area * area * area", 0);
    try coded("rule a measure(figures(met1), require: area >= 1um2, property: big = area > 1um2)\n", .E3104, "area > 1um2", 0);
    try coded("rule a measure(figures(met1), require: area >= 1um2, property: wq = width, wq = height)\n", .E3110, "wq", 1);
    try coded("rule a measure(figures(met1), require: area >= 1um2, property: v = area * width)\n", .E3111, "area * width", 0);
    try coded("rule a measure(figures(met1), require: area >= 1um2, property: w = width, property: h = height)\n", .E3110, "property", 1);
    try coded("rule a measure(figures(met1), require: sqrt(width) >= 1um)\n", .E3111, "sqrt(width)", 0);
    // Each parenthesis is two levels (its operand and its prefix): the
    // prefix after the 32nd of 40 is at level 65, past the 64 allowed, and
    // the error names the token there, the 33rd. Before them in the text:
    // the header's 8 `gds(` and this rule's `measure(` and `figures(`.
    const open: [40]u8 = @splat('(');
    const close: [40]u8 = @splat(')');
    try coded("rule a measure(figures(met1), require: " ++ &open ++ "area" ++ &close ++ " >= 1um2)\n", .E3112, "(", 8 + 2 + 32);
}

test "a measure keeps the existing statements' meaning" {
    // Oracle: the kind table before this change: `measure` named no kind,
    // so no deck that parsed before reads it; and a rule kind it does not
    // know is still refused.
    try fx.oneError("rule a measures(met1) >= 1um\n", "unknown check kind `measures`");
    var o = try fx.ok("rule a width(met1) >= 100nm\n");
    defer o.deinit();
    try testing.expectEqual(0, o.d().measures.rules.items.len);
}
