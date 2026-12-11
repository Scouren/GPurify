//! `recipe` statements (D56): each recipe lowers to its rules in deck
//! order, a glob to the same rules as the ids it matches written out, the
//! statement prints back to text that reads to the same table, and every
//! refusal carries its code at the span it names.

const std = @import("std");
const testing = std.testing;
const ingest = @import("ingest");
const geom = @import("geom");
const deck = ingest.deck;
const Code = deck.Code;
const fx = @import("fixture.zig");
const same = @import("../deep.zig").same;
const gpa = testing.allocator;

/// Six rules; recipes before and after them, globs and plain ids.
const every_form =
    \\recipe metal { m?.* }
    \\rule m1.w width(met1) >= 140nm
    \\rule m1.s space(met1) >= 140nm
    \\rule m2.w width(met2) >= 140nm
    \\rule poly.w width(poly) >= 150nm
    \\rule m2.s space(met2) >= 140nm
    \\rule li.w width(li) >= 170nm
    \\recipe quick { poly.w m1.s }   # written out of deck order
    \\recipe widths { *.w m1.w }
    \\recipe one { li.?   }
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

/// The rules of recipe `name` in `o`, as ids.
fn rulesOf(o: *const fx.Outcome, name: []const u8) ![]const []const u8 {
    const found = o.d().recipes.find(&o.strings, name) orelse return error.TestUnexpectedResult;
    const out = try testing.allocator.alloc([]const u8, found.len);
    for (found, out) |id, *s| s.* = o.strings.resolve(id);
    return out;
}

test "each recipe lowers to its rules in deck order, globs expanded" {
    // Oracle: hand-worked lists: each pattern matched against the six ids
    // by eye, every rule once, in the order the rule statements are written.
    var o = try fx.ok(every_form);
    defer o.deinit();
    const wants = [_]struct { []const u8, []const []const u8 }{
        .{ "metal", &.{ "m1.w", "m1.s", "m2.w", "m2.s" } },
        .{ "quick", &.{ "m1.s", "poly.w" } },
        .{ "widths", &.{ "m1.w", "m2.w", "poly.w", "li.w" } },
        .{ "one", &.{"li.w"} },
    };
    try testing.expectEqual(wants.len, o.d().recipes.len());
    for (wants) |want| {
        const got = try rulesOf(&o, want[0]);
        defer gpa.free(got);
        try fx.expectStrings(want[1], got);
    }
    try testing.expect(o.d().recipes.find(&o.strings, "nightly") == null);
    // A deck without the statement states none.
    var none = try fx.ok("rule m1.w width(met1) >= 140nm\n");
    defer none.deinit();
    try testing.expectEqual(0, none.d().recipes.len());
}

test "a glob recipe equals the recipe of the ids it matches written out" {
    // Oracle: metamorphic: replacing each glob by the ids it matches,
    // listed by hand, leaves every recipe's rules unchanged.
    const rules =
        \\rule m1.w width(met1) >= 140nm
        \\rule m1.s space(met1) >= 140nm
        \\rule m2.w width(met2) >= 140nm
        \\rule poly.w width(poly) >= 150nm
        \\
    ;
    const pairs = [_][2][]const u8{
        .{ "recipe r { m1.* }\n", "recipe r { m1.w m1.s }\n" },
        .{ "recipe r { *.w }\n", "recipe r { poly.w m2.w m1.w }\n" },
        .{ "recipe r { m?.? }\n", "recipe r { m1.s m2.w m1.w }\n" },
        .{ "recipe r { * }\n", "recipe r { m1.w m1.s m2.w poly.w }\n" },
        .{ "recipe r { p*.w m1.* }\n", "recipe r { m1.w m1.s poly.w }\n" },
    };
    for (pairs) |pair| {
        const a_text = try std.mem.concat(gpa, u8, &.{ rules, pair[0] });
        defer gpa.free(a_text);
        const b_text = try std.mem.concat(gpa, u8, &.{ rules, pair[1] });
        defer gpa.free(b_text);
        var a = try fx.ok(a_text);
        defer a.deinit();
        var b = try fx.ok(b_text);
        defer b.deinit();
        const got = try rulesOf(&a, "r");
        defer gpa.free(got);
        const want = try rulesOf(&b, "r");
        defer gpa.free(want);
        try fx.expectStrings(want, got);
    }
}

test "every recipe prints and reads back to the same table" {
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
    try testing.expect(std.mem.indexOf(u8, printed, "recipe quick { poly.w m1.s }\n") != null);
    const again = try deck.parseSource(a, gpa, printed, try .init(1000), &diag);
    try testing.expect(same(src.recipes.items, again.recipes.items));
    var s1: geom.StrTable = .empty;
    defer s1.deinit(gpa);
    var s2: geom.StrTable = .empty;
    defer s2.deinit(gpa);
    const d1 = try deck.lower(a, gpa, &src, &s1, &diag);
    const d2 = try deck.lower(a, gpa, &again, &s2, &diag);
    try testing.expectEqual(d1.recipes.len(), d2.recipes.len());
    for (d1.recipes.name, d2.recipes.name, d1.recipes.start[1..], d2.recipes.start[1..]) |n1, n2, e1, e2| {
        try testing.expectEqualStrings(s1.resolve(n1), s2.resolve(n2));
        try testing.expectEqual(e1, e2);
    }
    for (d1.recipes.rules, d2.recipes.rules) |r1, r2| try testing.expectEqualStrings(s1.resolve(r1), s2.resolve(r2));
    try testing.expectEqualStrings(printed, try deck.print(a, &again, try .init(1000), &why));
}

test "each recipe diagnostic carries its code at its span" {
    // Oracle: the code catalogue (diagnostic.zig `Code`) and the spans
    // docs/src/reference/deck/recipes.md names: the entry, the repeated
    // name or entry, or the statement up to where it goes wrong.
    const r = "rule m1.w width(met1) >= 140nm\n";
    try coded(r ++ "recipe a { m9.* }\n", .E3401, "m9.*", 0);
    try coded("recipe a { m1.x }\n" ++ r, .E3401, "m1.x", 0);
    try coded(r ++ "recipe zz { m1.w }\nrecipe zz { m1.* }\n", .E3402, "zz", 1);
    try coded(r ++ "recipe a { m1.w m1.* m1.w }\n", .E3402, "m1.w", 2);
    try coded(r ++ "recipe { m1.w }\n", .E3403, "recipe {", 0);
    try coded(r ++ "recipe qq m1.w\n", .E3403, "qq", 0);
    try coded(r ++ "recipe a { m1.w\n", .E3403, "recipe a { m1.w", 0);
    try coded(r ++ "recipe a { }\n", .E3403, "recipe a { }", 0);
}

test "the word recipe off a line's start is a name like any other" {
    // Oracle: spec example (docs/src/reference/deck/recipes.md): only a
    // line starting with `recipe` is a recipe statement. A switch named
    // `recipe` in a one-line `if`, and a layer named `recipe`, read as they
    // would under any other name, and a recipe statement after them still
    // lowers.
    var switched = try fx.ok(
        \\let recipe = true
        \\if recipe { rule r.w width(met1) >= 140nm }
        \\if not recipe { rule r.s space(met1) >= 140nm }
        \\recipe quick { r.* }
        \\
    );
    defer switched.deinit();
    try testing.expectEqual(1, switched.d().rules.spec.len);
    const got = try rulesOf(&switched, "quick");
    defer gpa.free(got);
    try fx.expectStrings(&.{"r.w"}, got);
    var layered = try fx.ok(
        \\layer recipe = gds(1, 0)
        \\rule r.w width(recipe) >= 140nm
        \\recipe quick { r.w }
        \\
    );
    defer layered.deinit();
    try testing.expectEqual(1, layered.d().rules.spec.len);
    try testing.expectEqual(1, layered.d().recipes.len());
}
