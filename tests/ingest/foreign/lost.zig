//! A value a refused statement could have changed is refused with it, in
//! every foreign dialect: small decks that set a name, set it again in a
//! statement or a branch the reader does not read, and use it. No rule may
//! take the first value; a rule that reads nothing lost keeps its line.
//! klayout/values.zig holds the KLayout reader against Ruby itself; the
//! other languages' compilers are not public, so their cases are by hand.
const std = @import("std");
const foreign = @import("ingest").foreign;

/// `rules`: every `rule` line the translation may hold, no more, no fewer;
/// `assumed`: those of the same deck when text not read is taken to set
/// nothing. A file a case includes cannot be read.
const Case = struct { dialect: foreign.Dialect, text: []const u8, rules: []const u8, assumed: ?[]const u8 = null };

const svrf_head = "PRECISION 1000\nLAYER M1 1\nLAYER M2 2\nLAYER V1 3\n";
const pxl_head = "m1 = assign({{1, 0}});\nm2 = assign({{2, 0}});\n";
const magic_types = "planes\n a\n b\nend\ntypes\n a m1,x1\n a m2\n b via\nend\n";
const magic_cif = "cifinput\nstyle s\n scalefactor 1\n layer m1 L1\n layer m2 L2\n layer via LV\n calma L1 1 0\n calma L2 2 0\n calma LV 3 0\n";
const magic_width = "end\ndrc\n width m1 3 \"w (r1)\"\n width m2 3 \"w (r2)\"\nend\n";
const wide = "rule a width(m1) >= 0.2um\n";
const both = "rule r1 width(m1) >= 0.03um\nrule r2 width(m2) >= 0.03um\n";
const second = "rule r2 width(m2) >= 0.03um\n";

// A script that hands `m1` to a function: its body goes between.
const grow = "m1 = input(1, 0)\ndef grow(layer, *dims)\n  ";
const grown = "\nend\na, b, c = grow(m1, 0.1, 0.2)\na.width(0.3).output(\"a\")\nm1.width(0.3).output(\"b\")\n";

const third = "m1 = input(1, 0)\ndef mix(p, q, r)\n  q.sized(1)\n  r.size(1)\nend\n";
const kept = "m1 = input(1, 0)\nm2 = input(2, 0)\nx = m1\nif $x.foo(3)\n  x = 1\nend\nx = m2\nif $x.foo(3)\n  x = 2\nend\n";
const held = "m1.width(0.3).output(\"a\")\nm2.width(0.3).output(\"b\")\n";

const cases = [_]Case{
    // KLayout: a refused operator, a branch, a loop, a kept block, a method.
    .{ .dialect = .@"klayout-drc", .rules = "", .text = "m1 = input(1, 0)\nd = 0.1\nd += 0.05\nm1.width(d).output(\"a\")\n" },
    .{ .dialect = .@"klayout-drc", .rules = "", .text = "m1 = input(1, 0)\ne = 0.2\nif $x.foo(3)\n  e = 0.4\nend\nm1.width(e).output(\"a\")\n" },
    .{ .dialect = .@"klayout-drc", .rules = "", .text = "m1 = input(1, 0)\nf = 0.3\n[1,2].each do |k| f = 0.5 end\nm1.width(f).output(\"a\")\n" },
    .{ .dialect = .@"klayout-drc", .rules = "rule b space(m1) >= 0.2um\nrule b.notch notch(m1) >= 0.2um\n", .text = "m1 = input(1, 0)\nm2 = m1\nm3 = input(1, 0)\nm3.space(0.2).output(\"b\")\nm2.size(0.1)\nm1.width(0.3).output(\"a\")\n" },
    .{ .dialect = .@"klayout-drc", .rules = "rule a width(m1) >= 0.3um\n", .text = "m1 = input(1, 0)\n$g = 0.2\nw = 0.3\ndef f\n  w = 0.9\n  $g = 0.5\nend\nm1.width(w).output(\"a\")\nm1.width($g).output(\"b\")\n$g = 0.1\nm1.width($g).output(\"c\")\n" },
    // A function that only reads its layer leaves it; one that changes it, keeps it, answers it or hands it on does not.
    .{ .dialect = .@"klayout-drc", .rules = "rule b width(m1) >= 0.3um\n", .text = grow ++ "dims.collect { |d| layer = layer.sized(-0.5 * (d - 1.dbu)).sized(0.5 * (d - 1.dbu)) }" ++ grown },
    .{ .dialect = .@"klayout-drc", .rules = "", .text = grow ++ "dims.collect { |d| layer = layer.size(d) }" ++ grown },
    .{ .dialect = .@"klayout-drc", .rules = "", .text = grow ++ "layer" ++ grown },
    .{ .dialect = .@"klayout-drc", .rules = "", .text = grow ++ "[layer]" ++ grown },
    .{ .dialect = .@"klayout-drc", .rules = "", .text = grow ++ "keep(layer)" ++ grown },
    .{ .dialect = .@"klayout-drc", .rules = "", .text = grow ++ "if dims\n    layer = layer.sized(1)\n  end\n  \"#{layer.size(1)}\"" ++ grown },
    // Names assigned together in a branch not read, a splat among them.
    .{ .dialect = .@"klayout-drc", .rules = "rule c width(m1) >= 0.3um\n", .text = "m1 = input(1, 0)\na = 0.1\nb = 0.2\nc = 0.3\nif $x.foo(3)\n  a, b = 0.4, 0.5\nend\nm1.width(a).output(\"a\")\nm1.width(b).output(\"b\")\nm1.width(c).output(\"c\")\n" },
    .{ .dialect = .@"klayout-drc", .rules = "rule c width(m1) >= 0.3um\n", .text = "m1 = input(1, 0)\na = 0.1\nb = 0.2\nc = 0.3\nif $x.foo(3)\n  *a, b = two\nend\nm1.width(a).output(\"a\")\nm1.width(b).output(\"b\")\nm1.width(c).output(\"c\")\n" },
    // The function changes its third argument; after a splat, which one m1 is is not known.
    .{ .dialect = .@"klayout-drc", .rules = "rule b width(m1) >= 0.3um\n", .text = third ++ "x = mix(0, m1, 1)\nm1.width(0.3).output(\"b\")\n" },
    .{ .dialect = .@"klayout-drc", .rules = "", .text = third ++ "x = mix(*two, m1)\nm1.width(0.3).output(\"b\")\n" },
    // A name already refused may still hold either layer it held: changing it in place changes both.
    .{ .dialect = .@"klayout-drc", .rules = "rule a width(m1) >= 0.3um\nrule b width(m2) >= 0.3um\n", .text = kept ++ held },
    .{ .dialect = .@"klayout-drc", .rules = "", .text = kept ++ "x.size(0.1)\n" ++ held },
    // SVRF: a variable, a layer, a map, a unit, a rule check, twice or once refused.
    .{ .dialect = .svrf, .rules = "rule b width(m1) >= 0.2um\n", .text = svrf_head ++ "VARIABLE W 0.1\nVARIABLE W FOO(3)\na { INTERNAL M1 < W }\nb { INTERNAL M1 < 0.2 }\n" },
    .{ .dialect = .svrf, .rules = "", .text = svrf_head ++ "VARIABLE S 0.2\n#IFDEF $NOPE 3\nVARIABLE S 0.5\n#ENDIF\na { EXTERNAL M1 < S }\n" },
    .{ .dialect = .svrf, .rules = "rule b width(m1) >= 0.3um\n", .text = svrf_head ++ "Y = M1 NOT M2\nY = M1 FOOBAR M2\na { INTERNAL Y < 0.3 }\nb { INTERNAL M1 < 0.3 }\n" },
    .{ .dialect = .svrf, .rules = "", .text = svrf_head ++ "Y = M1 NOT M2\na {\nY = M1 FOOBAR M2\nINTERNAL Y < 0.3\n}\n" },
    .{ .dialect = .svrf, .rules = "", .text = svrf_head ++ "VARIABLE S 0.2\n#DEFINE A\n#IFDEF (A)\nVARIABLE S 0.5\n#ENDIF\na { EXTERNAL M1 < S }\n" },
    .{ .dialect = .svrf, .rules = "rule b width(m2) >= 0.3um\n", .text = svrf_head ++ "#IFDEF $NOPE 3\nLAYER MAP 9 DATATYPE 4 1\n#ENDIF\na { INTERNAL M1 < 0.3 }\nb { INTERNAL M2 < 0.3 }\n" },
    .{ .dialect = .svrf, .rules = "", .text = svrf_head ++ "UNIT LENGTH NM\na { INTERNAL M1 < 0.3 }\n" },
    .{ .dialect = .svrf, .rules = "rule b width(m1) >= 0.3um\n", .text = svrf_head ++ "a { INTERNAL M1 < 0.3 }\n#IFDEF $NOPE 3\na { INTERNAL M1 < 0.4 }\n#ENDIF\nb { INTERNAL M1 < 0.3 }\n" },
    .{ .dialect = .svrf, .rules = "", .text = svrf_head ++ "a {\nINTERNAL M1\n#IFDEF $NOPE 3\n< 0.3\n#ELSE\n< 0.2\n#ENDIF\n}\n" },
    .{ .dialect = .svrf, .rules = "rule b width(m2) >= 0.3um\n", .text = svrf_head ++ "DMACRO GROW in out {\nout = SIZE in BY 1\n}\nY = M1 NOT M2\nCMACRO GROW M2 Y\na { INTERNAL Y < 0.3 }\nb { INTERNAL M2 < 0.3 }\n" },
    .{ .dialect = .svrf, .rules = "", .text = svrf_head ++ "#DEFINE A\n#IFDEF $NOPE 3\n#UNDEFINE A\n#ENDIF\n#IFDEF A\na { INTERNAL M1 < 0.3 }\n#ENDIF\n" },
    .{ .dialect = .svrf, .rules = "rule b width(m1) >= 0.3um\n", .text = svrf_head ++ "CONNECT M1 M2 BY V1\n#IFDEF $NOPE 3\nCONNECT M2 V1\n#ENDIF\na { NET AREA RATIO M1 M2 > 100 }\nb { INTERNAL M1 < 0.3 }\n" },
    // PXL: a name set twice, in an `if`, by a function that is called.
    .{ .dialect = .pxl, .rules = "rule b width(m1) >= 0.2um\n", .text = pxl_head ++ "s = 0.1;\ns = foo(3);\na @= { internal1(m1, < s); }\nb @= { internal1(m1, < 0.2); }\n" },
    .{ .dialect = .pxl, .rules = "", .text = pxl_head ++ "s = 0.1;\nif (x) { s = 0.3; }\na @= { internal1(m1, < s); }\n" },
    .{ .dialect = .pxl, .rules = "", .text = pxl_head ++ "s = 0.1;\ns += 0.1;\na @= { internal1(m1, < s); }\n" },
    .{ .dialect = .pxl, .rules = "", .text = pxl_head ++ "y = m1 not m2;\n#if FOO == 2\ny = m2;\n#endif\na @= { internal1(y, < 0.2); }\n" },
    .{ .dialect = .pxl, .rules = "rule b width(m2) >= 0.2um\n", .text = pxl_head ++ "grow : function (out g : polygon_layer) returning void { g = size(g, 1); }\ngrow(m1);\na @= { internal1(m1, < 0.2); }\nb @= { internal1(m2, < 0.2); }\n" },
    .{ .dialect = .pxl, .rules = "rule b width(m2) >= 0.2um\n", .text = pxl_head ++ "#define m1 m2\na @= { internal1(m1, < 0.2); }\nb @= { internal1(m2, < 0.2); }\n" },
    .{ .dialect = .pxl, .rules = "rule b width(b_x) >= 0.2um\n", .text = pxl_head ++ "a @= { x = m1 and m2; if (c) { x = m1; } internal1(x, < 0.2); }\nb @= { x = m1 and m2; if (c) { z = m1; } internal1(x, < 0.2); }\n" },
    // Text not read that may set a variable, or a layer: an include, an encrypted block.
    .{ .dialect = .svrf, .rules = "", .assumed = wide, .text = svrf_head ++ "VARIABLE W 0.2\nINCLUDE sub.rul\na { INTERNAL M1 < W }\n" },
    .{ .dialect = .svrf, .rules = "", .assumed = wide, .text = svrf_head ++ "a { INTERNAL M1 < 0.2 }\nINCLUDE $DIR/sub.rul\n" },
    .{ .dialect = .svrf, .rules = "", .assumed = "rule a width(y) >= 0.2um\n", .text = svrf_head ++ "Y = M1 NOT M2\nINCLUDE sub.rul\na { INTERNAL Y < 0.2 }\n" },
    .{ .dialect = .svrf, .rules = "", .assumed = wide, .text = svrf_head ++ "VARIABLE W 0.2\n#ENCRYPT\nx9\n#ENDCRYPT\na { INTERNAL M1 < W }\n" },
    .{ .dialect = .svrf, .rules = "", .assumed = "rule a width(y) >= 0.2um\n", .text = svrf_head ++ "Y = M1 NOT M2\n#DECRYPT\nx9\n#ENDCRYPT\na { INTERNAL Y < 0.2 }\n" },
    .{ .dialect = .pxl, .rules = "rule b width(m1) >= 0.2um\n", .assumed = "rule b width(m1) >= 0.2um\nrule a width(m1) >= 0.2um\n", .text = pxl_head ++ "b @= { internal1(m1, < 0.2); }\nw = 0.2;\n#include \"sub.rh\"\na @= { internal1(m1, < w); }\n" },
    .{ .dialect = .pxl, .rules = "", .assumed = "rule a width(y) >= 0.2um\n", .text = pxl_head ++ "y = m1 not m2;\n#include <sub.rh>\na @= { internal1(y, < 0.2); }\n" },
    .{ .dialect = .pxl, .rules = "", .assumed = "rule a width(y) >= 0.2um\n", .text = pxl_head ++ "y = m1 not m2;\na @= {\n#encrypt\nx9\n#endcrypt\ninternal1(y, < 0.2); }\n" },
    .{ .dialect = .pxl, .rules = "", .assumed = wide, .text = pxl_head ++ "w = 0.2;\n#encrypt\nx9\n#endcrypt\na @= { internal1(m1, < w); }\n" },
    // Magic: an alias, a contact, a calma line, a scalefactor, a layer block.
    .{ .dialect = .magic, .rules = both, .text = magic_types ++ magic_cif ++ magic_width },
    .{ .dialect = .magic, .rules = second, .text = magic_types ++ "aliases\n q m1\n q m2,nope\nend\n" ++ magic_cif ++ "end\ndrc\n width q 3 \"w (r1)\"\n width m2 3 \"w (r2)\"\nend\n" },
    .{ .dialect = .magic, .rules = second, .text = magic_types ++ "contact\n via m1 nope\nend\n" ++ magic_cif ++ "end\ndrc\n width *m1 3 \"w (r1)\"\n width m2 3 \"w (r2)\"\n width ~(m1)/a 3 \"w (r3)\"\nend\n" },
    .{ .dialect = .magic, .rules = second, .text = magic_types ++ magic_cif ++ " calma L1 9 x\n calma L1 9 1\n" ++ magic_width },
    .{ .dialect = .magic, .rules = "", .text = magic_types ++ magic_cif ++ " scalefactor 5 furlongs\n" ++ magic_width },
    .{ .dialect = .magic, .rules = second, .text = magic_types ++ magic_cif ++ " layer m1 L2 extra\n" ++ magic_width },
    .{ .dialect = .magic, .rules = both, .text = magic_types ++ magic_cif ++ magic_width[0 .. magic_width.len - "end\n".len] ++ " scalefactor 7\n width m1 4 \"w (r3)\"\nend\n" },
};

// ---- private ----

/// `text` translated, every file it includes one that cannot be read.
fn read(a: std.mem.Allocator, dialect: foreign.Dialect, text: []const u8, assumed: bool) !foreign.Translation {
    var files: std.ArrayList(foreign.File) = .empty;
    try files.append(a, .{ .name = "deck", .text = text });
    while (files.items.len < 4) switch (try foreign.translate(a, std.testing.allocator, dialect, files.items, .{ .precision = .{ .m = 1000, .e = 0 }, .assume_unread_unrelated = assumed })) {
        .need => |name| try files.append(a, .{ .name = name, .text = null }),
        .done => |t| return t,
    };
    return error.TestUnexpectedResult;
}

/// The `rule` lines of a translated deck.
fn ruleLines(a: std.mem.Allocator, deck: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var lines = std.mem.tokenizeScalar(u8, deck, '\n');
    while (lines.next()) |l| if (std.mem.startsWith(u8, l, "rule ")) try out.print(a, "{s}\n", .{l});
    return out.items;
}

// ---- tests ----

test "no rule takes a value that a statement not read could have changed" {
    // Oracle: hand-derived: in each deck the refused statement or branch
    // may have set the name the first rule reads, so that rule's value is
    // not known, and a rule reading none of it is as written. Text not
    // read may set every name, in SVRF wherever it stands, in PXL after it.
    // A deck that refuses nothing is the control.
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var wrong: u32 = 0;
    for (cases) |c| for ([_]bool{ false, true }) |assumed| {
        const want = if (assumed) c.assumed orelse continue else c.rules;
        const t = try read(a, c.dialect, c.text, assumed);
        const got = try ruleLines(a, t.text orelse "");
        const control = std.mem.eql(u8, want, both);
        if (std.mem.eql(u8, got, want) and (control or foreign.refused(t.notes) > 0)) continue;
        wrong += 1;
        std.debug.print("---- {t}\n{s}-- got\n{s}-- want\n{s}-- notes\n", .{ c.dialect, c.text, got, want });
        for (t.notes) |n| std.debug.print("{d} {t} {s}\n", .{ n.line, n.code, n.what });
    };
    try std.testing.expectEqual(0, wrong);
}

test "a PVL deck with text not read declares no layer from it, or says what it assumes" {
    // Oracle: hand-derived: the text not read may map M1's number, name
    // the layer again or join it, so nothing of the deck is known; assumed
    // unrelated, each line is as docs/src/reference/deck/svrf.md's PVL
    // table reads it, under the assumption and the line it is about.
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for ([_][2][]const u8{ .{ "include sub.pvl;\n", "include sub.pvl" }, .{ "#encrypt\nx9\n#endcrypt\n", "#encrypt" } }) |unread| {
        const text = try std.fmt.allocPrint(a, "input_scale 1000;\nlayer_def M1 19;\nlayer_def M2 20;\n{s}and M1 M2 M12;\n", .{unread[0]});
        const strict = try read(a, .pvl, text, false);
        try std.testing.expectEqualStrings("grid 0.001um\n", strict.text.?);
        try std.testing.expectEqual(4, foreign.refused(strict.notes));
        for (strict.notes) |n| {
            if (n.code != .E3807) continue;
            try std.testing.expect(std.mem.indexOf(u8, n.what, try std.fmt.allocPrint(a, "`{s} at deck:4`, not read", .{unread[1]})) != null);
        }
        const assumed = try read(a, .pvl, text, true);
        try std.testing.expectEqualStrings(try std.fmt.allocPrint(a,
            \\# Assumed (--assume-unread-unrelated): this text, not read, sets nothing the deck reads:
            \\#   {s} at deck:4
            \\grid 0.001um
            \\layer m1 = gds(19, 0)
            \\layer m2 = gds(20, 0)
            \\layer m12 = m1 and m2
            \\
        , .{unread[1]}), assumed.text.?);
        try std.testing.expectEqual(1, foreign.refused(assumed.notes));
        try std.testing.expectEqual(foreign.Code.N3857, assumed.notes[1].code);
    }
}

test "each kind of statement after text not read is refused by name" {
    // Oracle: hand-derived: one line per kind of statement a deck may hold,
    // under an include that cannot be read; the include may set what the
    // line reads, so the deck keeps its grid and nothing else, and each
    // line is refused as itself. `assumed`: without the include's reach
    // the line is translated, so the refusal is the include's.
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const kinds = [_]struct { foreign.Dialect, []const u8, []const u8, []const u8 }{
        .{ .svrf, "LAYER M3 4", "LAYER m3", "layer m3 = gds(4, 0)" },
        .{ .pxl, "m3 = assign({{4, 0}});", "LAYER m3", "layer m3 = gds(4, 0)" },
        .{ .svrf, "Y = M1 AND M2", "y = ...", "layer y = m1 and m2" },
        .{ .svrf, "a { INTERNAL M1 < 0.2 }", "rule check a", "rule a width(m1) >= 0.2um" },
        .{ .svrf, "a { M1 NOT M2 }", "rule check a", "rule a forbidden(m1 not m2)" },
        .{ .svrf, "CONNECT M1 M2 BY V1", "CONNECT", "connect via v1 [m1, m2]" },
        .{ .svrf, "TEXT LAYER M1", "TEXT LAYER or ATTACH", "connect label m1 names m1" },
        .{ .svrf, "DEVICE MN(n) M1 M2 (G) V1 (S) V1 (D) M2 (B)", "DEVICE m1", "device mos m1 model \"n\" terminals [m2, v1, v1, m2]" },
        .{ .svrf, "LVS POWER NAME VDD", "LVS option power", "lvs power \"VDD\"" },
    };
    var wrong: u32 = 0;
    for (kinds) |k| {
        const text = try std.fmt.allocPrint(a, "{s}{s}\n{s}\n", .{ if (k[0] == .svrf) svrf_head else pxl_head, if (k[0] == .svrf) "INCLUDE sub.rul" else "#include \"sub.rh\"", k[1] });
        const line = std.mem.count(u8, text, "\n");
        const strict = try read(a, k[0], text, false);
        const assumed = try read(a, k[0], text, true);
        const named = for (strict.notes) |n| {
            if (n.line == line and n.code == .E3807 and std.mem.startsWith(u8, n.what, try std.fmt.allocPrint(a, "{s}: `", .{k[2]}))) break true;
        } else false;
        const written = std.mem.indexOf(u8, assumed.text.?, k[3]) != null;
        if (named and written and std.mem.indexOf(u8, strict.text.?, k[3]) == null) continue;
        wrong += 1;
        std.debug.print("---- {s}\nnamed {}, written {}\n-- strict\n{s}-- assumed\n{s}", .{ k[1], named, written, strict.text.?, assumed.text.? });
        for (strict.notes) |n| std.debug.print("{d} {t} {s}\n", .{ n.line, n.code, n.what });
    }
    try std.testing.expectEqual(0, wrong);
}

test "a rule check's parts and a group after text not read are refused with it" {
    // Oracle: hand-derived: as above, for the antenna ratio, which needs
    // nets of its own, and for the group, which needs a rule to name; the
    // strict deck is its grid alone.
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const text = svrf_head ++ "INCLUDE sub.rul\nCONNECT M1 M2 BY V1\na {\nNET AREA RATIO M1 M2 > 100 [AREA(M1) / AREA(M2)]\n}\nb { INTERNAL M1 < 0.2 }\nGROUP g b\n";
    const strict = try read(a, .svrf, text, false);
    try std.testing.expectEqualStrings("grid 0.001um\n", strict.text.?);
    const names = [_]struct { u32, []const u8 }{ .{ 7, "rule check a: `" }, .{ 10, "rule check b: `" }, .{ 11, "GROUP g: `" } };
    for (names) |want| {
        const named = for (strict.notes) |n| {
            if (n.line == want[0] and n.code == .E3807 and std.mem.startsWith(u8, n.what, want[1])) break true;
        } else false;
        errdefer std.debug.print("line {d}, {s}\n", want);
        try std.testing.expect(named);
    }
    const assumed = try read(a, .svrf, text, true);
    for ([_][]const u8{ "rule b width(m1) >= 0.2um\n", "recipe g { b }\n" }) |l| try std.testing.expect(std.mem.indexOf(u8, assumed.text.?, l) != null);
}
