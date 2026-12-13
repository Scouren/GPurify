//! `hierarchy` statements (D57): each form is its row of the stored table,
//! prints back to text that reads to the same table, and every refusal
//! carries its code at the span it names.

const std = @import("std");
const testing = std.testing;
const ingest = @import("ingest");
const geom = @import("geom");
const deck = ingest.deck;
const Code = deck.Code;
const fx = @import("fixture.zig");
const same = @import("../deep.zig").same;
const gpa = testing.allocator;

/// Every form once; the rule control precedes its rule.
const every_form =
    \\hierarchy rule m1.s hierarchical
    \\rule m1.w width(met1) >= 140nm
    \\rule m1.s space(met1) >= 140nm
    \\hierarchy flat
    \\hierarchy rule m1.w flat
    \\hierarchy cell "sram_*" black_box
    \\hierarchy cell "pad?" gray_box
    \\hierarchy cell "std_*" flat
    \\
;

// ---- private ----

/// `body` (after the fixture's header) is refused with `code` exactly at
/// the `nth` (from 0) occurrence of `needle` in the whole text.
fn coded(body: []const u8, code: Code, needle: []const u8, nth: usize) !void {
    const text = try std.mem.concat(gpa, u8, &.{ fx.head, body });
    defer gpa.free(text);
    var o = try fx.runText(text);
    defer o.deinit();
    var from: usize = 0;
    var at: usize = 0;
    for (0..nth + 1) |_| {
        at = std.mem.indexOfPos(u8, text, from, needle).?;
        from = at + 1;
    }
    for (try fx.errors(&o)) |d| if (d.code == code) {
        if (d.start == at and d.end == at + needle.len) return;
        std.debug.print("{t} at {d}..{d} `{s}`, wanted `{s}` at {d}: {s}\n", .{ code, d.start, d.end, text[d.start..d.end], needle, at, d.message });
        return error.TestUnexpectedResult;
    };
    std.debug.print("wanted {t} for {s}, got:\n", .{ code, body });
    for (o.diag.diagnostics) |d| std.debug.print("  {t} {s}\n", .{ d.code, d.message });
    return error.TestUnexpectedResult;
}

test "each hierarchy form is its row of the stored table" {
    // Oracle: hand-worked from the statements: one mode, two rule rows in
    // the order written, three cell rows in the order written.
    var o = try fx.ok(every_form);
    defer o.deinit();
    const t = o.d().hierarchy;
    try testing.expectEqual(deck.hierarchy.Mode.flat, t.mode.?);
    try testing.expectEqualSlices(geom.StrId, &.{ o.id("m1.s"), o.id("m1.w") }, t.rule);
    try testing.expectEqualSlices(deck.hierarchy.Mode, &.{ .hierarchical, .flat }, t.rule_mode);
    try fx.expectStrings(&.{ "sram_*", "pad?", "std_*" }, t.cell);
    try testing.expectEqualSlices(deck.hierarchy.Treatment, &.{ .black_box, .gray_box, .flat }, t.cell_treatment);
    try testing.expectEqual(6, t.count());
    // A deck without the statement stores none.
    var none = try fx.ok("rule m1.w width(met1) >= 140nm\n");
    defer none.deinit();
    try testing.expectEqual(0, none.d().hierarchy.count());
}

test "every hierarchy form prints and reads back to the same table" {
    // Oracle: law (round trip): `print` is the parser's inverse, so the
    // printed text parses to an equal source, and both lower to equal
    // tables in fresh string tables.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var diag: deck.Diag = .{};
    const src = try deck.parseSource(a, gpa, fx.head ++ every_form, try .init(1000), &diag);
    var why: []const u8 = "";
    const printed = try deck.print(a, &src, try .init(1000), &why);
    try testing.expect(std.mem.indexOf(u8, printed, "hierarchy cell \"pad?\" gray_box\n") != null);
    const again = try deck.parseSource(a, gpa, printed, try .init(1000), &diag);
    try testing.expect(same(src.hierarchy, again.hierarchy));
    var s1: geom.StrTable = .empty;
    defer s1.deinit(gpa);
    var s2: geom.StrTable = .empty;
    defer s2.deinit(gpa);
    const d1 = try deck.lower(a, gpa, &src, &s1, &diag);
    const d2 = try deck.lower(a, gpa, &again, &s2, &diag);
    try testing.expect(same(d1.hierarchy, d2.hierarchy));
    try testing.expectEqualStrings(printed, try deck.print(a, &again, try .init(1000), &why));
}

test "each hierarchy diagnostic carries its code at its span" {
    // Oracle: the code catalogue (diagnostic.zig `Code`) and the spans
    // docs/src/reference/deck/hierarchy.md names: the rule id, the pattern,
    // the repeated statement, or the word that is wrong.
    try coded("hierarchy rule m9.x flat\nrule m1.w width(met1) >= 140nm\n", .E3301, "m9.x", 0);
    try coded("hierarchy flat\nhierarchy hierarchical\n", .E3302, "hierarchy hierarchical", 0);
    try coded("rule m1.w width(met1) >= 140nm\nhierarchy rule m1.w flat\nhierarchy rule m1.w hierarchical\n", .E3302, "m1.w", 2);
    try coded("hierarchy cell \"a*\" flat\nhierarchy cell \"a*\" black_box\n", .E3302, "\"a*\"", 1);
    try coded("hierarchy everything\n", .E3303, "everything", 0);
    try coded("rule m1.w width(met1) >= 140nm\nhierarchy rule m1.w deep\n", .E3303, "deep", 0);
    try coded("hierarchy cell \"a*\" white_box\n", .E3303, "white_box", 0);
    try coded("hierarchy cell sram flat\n", .E3303, "sram", 0);
    try coded("hierarchy cell \"\" flat\n", .E3303, "\"\"", 0);
    try coded("hierarchy cell \"a[0]\" flat\n", .E3303, "\"a[0]\"", 0);
    try coded("hierarchy rule\n", .E3303, "\n", 9);
}
