//! A value a refused statement could have changed is refused with it, in
//! every foreign dialect: small decks that set a name, set it again in a
//! statement or a branch the reader does not read, and use it. No rule may
//! take the first value; a rule that reads nothing lost keeps its line.
//! klayout_values.zig holds the KLayout reader against Ruby itself; the
//! other languages' compilers are not public, so their cases are by hand.
const std = @import("std");
const foreign = @import("ingest").foreign;

/// `rules`: every `rule` line the translation may hold, no more, no fewer.
const Case = struct { dialect: foreign.Dialect, text: []const u8, rules: []const u8 };

const svrf_head = "PRECISION 1000\nLAYER M1 1\nLAYER M2 2\nLAYER V1 3\n";
const pxl_head = "m1 = assign({{1, 0}});\nm2 = assign({{2, 0}});\n";
const magic_types = "planes\n a\n b\nend\ntypes\n a m1,x1\n a m2\n b via\nend\n";
const magic_cif = "cifinput\nstyle s\n scalefactor 1\n layer m1 L1\n layer m2 L2\n layer via LV\n calma L1 1 0\n calma L2 2 0\n calma LV 3 0\n";
const magic_width = "end\ndrc\n width m1 3 \"w (r1)\"\n width m2 3 \"w (r2)\"\nend\n";
const both = "rule r1 width(m1) >= 0.03um\nrule r2 width(m2) >= 0.03um\n";
const second = "rule r2 width(m2) >= 0.03um\n";

// A script that hands `m1` to a function: its body goes between.
const grow = "m1 = input(1, 0)\ndef grow(layer, *dims)\n  ";
const grown = "\nend\na, b, c = grow(m1, 0.1, 0.2)\na.width(0.3).output(\"a\")\nm1.width(0.3).output(\"b\")\n";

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
    // SVRF: a variable, a layer, a map, a unit, a rule check, twice or once refused.
    .{ .dialect = .svrf, .rules = "rule b width(m1) >= 0.2um\n", .text = svrf_head ++ "VARIABLE W 0.1\nVARIABLE W FOO(3)\na { INTERNAL M1 < W }\nb { INTERNAL M1 < 0.2 }\n" },
    .{ .dialect = .svrf, .rules = "", .text = svrf_head ++ "VARIABLE S 0.2\n#IFDEF $NOPE 3\nVARIABLE S 0.5\n#ENDIF\na { EXTERNAL M1 < S }\n" },
    .{ .dialect = .svrf, .rules = "rule b width(m1) >= 0.3um\n", .text = svrf_head ++ "Y = M1 NOT M2\nY = M1 FOOBAR M2\na { INTERNAL Y < 0.3 }\nb { INTERNAL M1 < 0.3 }\n" },
    .{ .dialect = .svrf, .rules = "", .text = svrf_head ++ "Y = M1 NOT M2\na {\nY = M1 FOOBAR M2\nINTERNAL Y < 0.3\n}\n" },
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
    // not known, and a rule reading none of it is as written. A deck that
    // refuses nothing is the control.
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var wrong: u32 = 0;
    for (cases) |c| {
        const files = [_]foreign.File{.{ .name = "deck", .text = c.text }};
        const t = switch (try foreign.translate(a, std.testing.allocator, c.dialect, &files, .{ .precision = .{ .m = 1000, .e = 0 } })) {
            .need => return error.TestUnexpectedResult,
            .done => |t| t,
        };
        const got = try ruleLines(a, t.text orelse "");
        const control = std.mem.eql(u8, c.rules, both);
        if (std.mem.eql(u8, got, c.rules) and (control or foreign.refused(t.notes) > 0)) continue;
        wrong += 1;
        std.debug.print("---- {t}\n{s}-- got\n{s}-- want\n{s}-- notes\n", .{ c.dialect, c.text, got, c.rules });
        for (t.notes) |n| std.debug.print("{d} {t} {s}\n", .{ n.line, n.code, n.what });
    }
    try std.testing.expectEqual(0, wrong);
}
