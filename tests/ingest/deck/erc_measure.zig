//! ERC rules in the measure language (E01): `measure(nets, ...)` and
//! `measure(devices("m", ...), ...)` parse to typed programs, print back
//! to text that parses to the same source, read voltages only where a
//! rule's items have them, and refuse by name what they cannot say.

const std = @import("std");
const testing = std.testing;
const ingest = @import("ingest");
const geom = @import("geom");
const deck = ingest.deck;
const Code = deck.Code;
const fx = @import("fixture.zig");
const same = @import("../deep.zig").same;
const gpa = testing.allocator;

/// Two declared models after the fixture's header.
const devices =
    \\device mos poly model "nfet" terminals [poly, diff, diff]
    \\device resistor met1 model "rpoly" terminals [met1, met1]
    \\
;

/// Every ERC source, part and column kind once.
const every_form =
    \\rule e.fg measure(nets, where: gates > 0 and not port, require: terminals > gates)
    \\rule e.tie warning measure(nets, where: supply or ground, require: gates == 0, message: "tie through a cell")
    \\rule e.path measure(nets, where: not supply and not ground and terminals > 0, require: power_path or ground_path)
    \\rule e.v measure(nets, where: supply, require: vmax - vmin <= 1.8V, property: hi = vmax, lo = vmin)
    \\rule e.mv measure(nets, require: vmax <= 1950mV)
    \\rule e.well measure(devices("nfet"), require: bulk_supply or bulk_ground)
    \\rule e.short measure(devices("rpoly", "nfet"), require: not (power_terminals > 0 and ground_terminals > 0))
    \\rule e.ox measure(devices("nfet"), where: gate_supply or gate_ground or source_supply or source_ground or drain_supply or drain_ground, require: gate_vmax - channel_vmin <= 2V and bulk_vmax <= bulk_vmin + 0.1V, property: g = gate_vmin, c = channel_vmax / 1V)
    \\rule e.n measure(nets, require: sources + drains + bulks + bases + emitters + collectors + pins + devices >= 0)
    \\
;

// ---- private ----

fn parsed(a: std.mem.Allocator, text: []const u8) !deck.DeckSource {
    var diag: deck.Diag = .{};
    return deck.parseSource(a, gpa, text, try .init(1000), &diag) catch |err| {
        for (diag.diagnostics) |d| std.debug.print("{d}:{d}: {s}\n", .{ d.line, d.col, d.message });
        return err;
    };
}

/// The span of the last occurrence of `needle` in `text`.
fn spanOf(text: []const u8, needle: []const u8) [2]u32 {
    const at = std.mem.lastIndexOf(u8, text, needle).?;
    return .{ @intCast(at), @intCast(at + needle.len) };
}

/// `body` (after the header and the models) is refused with `code` exactly
/// at the last occurrence of `needle`.
fn coded(body: []const u8, code: Code, needle: []const u8) !void {
    const text = try std.mem.concat(gpa, u8, &.{ fx.head, devices, body });
    defer gpa.free(text);
    var o = try fx.runText(text);
    defer o.deinit();
    const want = spanOf(text, needle);
    for (try fx.errors(&o)) |d| if (d.code == code) {
        if (d.start == want[0] and d.end == want[1]) return;
        std.debug.print("{t} at `{s}`, wanted `{s}`: {s}\n", .{ code, text[d.start..d.end], needle, d.message });
        return error.TestUnexpectedResult;
    };
    std.debug.print("wanted {t} for {s}, got:\n", .{ code, body });
    for (o.diag.diagnostics) |d| std.debug.print("  {t} {s}\n", .{ d.code, d.message });
    return error.TestUnexpectedResult;
}

test "every ERC form prints and reads back to the same source and the same deck" {
    // Oracle: law (round trip): `print` is the parser's inverse, so the
    // printed text parses to an equal source, is a fixed point, and both
    // lower to equal decks.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const src = try parsed(a, fx.head ++ devices ++ every_form);
    try testing.expectEqual(9, src.measures.rules.items.len);
    var why: []const u8 = "";
    const printed = deck.print(a, &src, try .init(1000), &why) catch |err| {
        std.debug.print("{s}\n", .{why});
        return err;
    };
    errdefer std.debug.print("printed:\n{s}\n", .{printed});
    const again = try parsed(a, printed);
    try testing.expectEqualSlices(deck.expr.Tag, src.measures.exprs.tag.items, again.measures.exprs.tag.items);
    try testing.expectEqualSlices(f64, src.measures.exprs.numbers.items, again.measures.exprs.numbers.items);
    try testing.expect(same(src.measures, again.measures));
    try testing.expect(same(src.rules.items, again.rules.items));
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

test "a voltage literal is millivolts, and a voltage keeps its dimension" {
    // Oracle: hand-worked. 1.8V is 1800 mV and 1950mV is 1950; `vmax` is
    // a voltage column, a comparison of two voltages is a condition, and a
    // voltage divided by a voltage is a bare number.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const src = try parsed(arena.allocator(), fx.head ++ devices ++
        \\rule a measure(nets, require: vmax <= 1.8V)
        \\rule b measure(nets, require: vmax / 1950mV <= 1)
        \\
    );
    const e = src.measures.exprs.slice();
    try testing.expectEqualSlices(deck.expr.Tag, &.{ .column, .number, .le, .column, .number, .div, .number, .le }, e.tag);
    try testing.expectEqual(@as(f64, 1800), e.numbers[e.lhs[1]]);
    try testing.expectEqual(@as(f64, 1950), e.numbers[e.lhs[4]]);
    try testing.expect(e.ty[0].volt and e.ty[1].volt and !e.ty[2].volt and e.ty[2].condition);
    try testing.expect(!e.ty[5].volt and e.ty[5].length == 0 and !e.ty[5].condition);
}

test "each ERC refusal carries its code at its span, and an unknown model is refused by name" {
    // Oracle: the code catalogue (diagnostic.zig `Code`) and the spans the
    // reference names; the lowering's refusal names the rule and the model.
    try coded("rule a measure(figures(met1), require: area >= 1um2 or width >= 5mV)\n", .E3105, "5mV");
    try coded("rule a measure(nets, require: vmax >= 5um)\n", .E3102, "vmax >= 5um");
    try coded("rule a measure(nets, require: vmax * vmax >= 1V)\n", .E3111, "vmax * vmax");
    try fx.oneError(devices ++ "rule a measure(nets(met1), require: gates >= 0)\n", "expected `,`");
    try fx.oneError(devices ++ "rule a measure(devices, require: gates >= 0)\n", "expected `(`");
    try coded("rule a measure(devices(), require: bulk_supply)\n", .E3108, "devices()");
    try coded("rule a measure(devices(nfet), require: bulk_supply)\n", .E3108, "nfet");
    try coded("rule a measure(devices(\"nfet\", \"nfet\"), require: bulk_supply)\n", .E3110, "\"nfet\"");
    try coded("rule a measure(devices(\"nfet\"; within: 1um), require: bulk_supply)\n", .E3108, "within");
    try coded("rule a measure(nets, require: bulk_supply)\n", .E3101, "bulk_supply");
    try coded("rule a measure(devices(\"nfet\"), require: gates >= 1)\n", .E3101, "gates");
    try coded("rule a measure(figures(met1), require: holes == 0 and area >= 1um2)\n", .E3107, "holes == 0 and area >= 1um2");
    try coded("rule a measure(nets, require: gates + 1)\n", .E3107, "gates + 1");
    try fx.malformed(devices ++ "rule a measure(devices(\"pfet\"), require: bulk_supply)\n", "rule a: model \"pfet\" is not declared by any device statement");
}
