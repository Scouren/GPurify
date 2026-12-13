//! The SVRF front end on whole decks: hand-written fixtures in the forms the
//! public FreePDK45 and OpenRAM Calibre decks write, translated and read
//! back by GPurify's own deck parser.
const std = @import("std");
const ingest = @import("ingest");
const geom = @import("geom");
const foreign = ingest.foreign;
const deck = ingest.deck;

// ---- private ----

/// Translates one in-memory file; asserts it includes nothing.
fn one(arena: std.mem.Allocator, dialect: foreign.Dialect, text: []const u8, options: foreign.Options) !foreign.Translation {
    const files = [_]foreign.File{.{ .name = "deck.svrf", .text = text }};
    return switch (try foreign.translate(arena, std.testing.allocator, dialect, &files, options)) {
        .need => error.TestUnexpectedResult,
        .done => |t| t,
    };
}

/// The notes as `line code what` lines, the form a coverage golden takes.
fn noteLines(arena: std.mem.Allocator, notes: []const foreign.Note) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (notes) |n| try out.print(arena, "{d} {s} {s}\n", .{ n.line, @tagName(n.code), n.what });
    return out.items;
}

test "an SVRF rule deck in the FreePDK45 forms translates to the GPurify deck written by hand" {
    // Oracle: spec example. The expected deck is written by hand from
    // docs/src/reference/deck/svrf.md's table, one row per statement; the
    // source lines are the FreePDK45 Calibre deck's own forms (mflowgen
    // freepdk-45nm calibre-drc-block.rule: Well.2, Poly.1, Poly.2,
    // Metal1.3, Metal1.5's derived edges, Active.4).
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const src =
        \\PRECISION 2000
        \\LAYOUT USE DATABASE PRECISION YES
        \\layer nwell 3
        \\layer pwell 2
        \\layer active 1
        \\layer poly 9
        \\layer contact 10
        \\layer metal1 11
        \\gate = poly AND active
        \\GROUP mask_check
        \\Poly.1 Metal1.3
        \\Well.2 {
        \\@Min spacing of pwell to nwell = 0.225
        \\EXTERNAL nwell pwell < 0.225
        \\}
        \\Poly.1 {
        \\@Min width of poly = 0.05
        \\INTERNAL poly < 0.05
        \\}
        \\Poly.2 {
        \\EXTERNAL gate < 0.14
        \\}
        \\Metal1.3 {
        \\@Metal1 must extend past contact by 0.035 on two opposite sides
        \\RECTANGLE ENCLOSURE contact metal1
        \\GOOD 0.00 0.035 OPPOSITE 0.00 0.035 OPPOSITE
        \\}
        \\L111 = SIZE metal1 BY 0.045 UNDEROVER
        \\L112 = AND L111 metal1
        \\L113 = COINCIDENT EDGE metal1 L112
        \\L114 = LENGTH L113 >= 0.3
        \\Metal1.5 {
        \\EXTERNAL L114 < 0.09
        \\}
        \\Active.4 {
        \\@Active must be inside well
        \\NOT active nwell
        \\}
        \\
    ;
    const t = try one(a, .svrf, src, .{});
    const want =
        \\grid 0.0005um
        \\layer nwell = gds(3, 0)
        \\layer pwell = gds(2, 0)
        \\layer active = gds(1, 0)
        \\layer poly = gds(9, 0)
        \\layer contact = gds(10, 0)
        \\layer metal1 = gds(11, 0)
        \\layer gate = poly and active
        \\# Min spacing of pwell to nwell = 0.225
        \\rule Well.2 space(nwell, pwell) >= 0.225um
        \\# Min width of poly = 0.05
        \\rule Poly.1 width(poly) >= 0.05um
        \\rule Poly.2 space(gate) >= 0.14um
        \\rule Poly.2.notch notch(gate) >= 0.14um
        \\# Metal1 must extend past contact by 0.035 on two opposite sides
        \\rule Metal1.3 enclosure(contact, metal1, opposite) >= 0.035um
        \\layer l111 = metal1.sized(-0.045um).sized(0.045um)
        \\layer l112 = l111 and metal1
        \\layer l113 = metal1.edges() and l112.edges()
        \\layer l114 = l113.with_length(>= 0.3um)
        \\rule Metal1.5 space(l114) >= 0.09um
        \\# Active must be inside well
        \\rule Active.4 forbidden(active not nwell)
        \\recipe mask_check { Poly.1 Metal1.3 }
        \\
    ;
    try std.testing.expectEqualStrings(want, t.text.?);
    try std.testing.expectEqualStrings("2 N3853 LAYOUT USE DATABASE PRECISION\n", try noteLines(a, t.notes));
}

test "every statement the lowering cannot state is a note naming it, and the rest still parses" {
    // Oracle: spec example. Each refused line is a form docs/src/reference/
    // deck/svrf.md lists as refused, with the code it gives; the deck
    // parser accepting the text is the second oracle.
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const src =
        \\layer metal1 11
        \\layer via1 12
        \\DRC RESULTS DATABASE "out.db"
        \\M1.A {
        \\INTERNAL metal1 < 0.065 ABUT < 90
        \\}
        \\Grid.6 {
        \\OFFGRID metal1 5 5
        \\}
        \\M1.B {
        \\EXTERNAL metal1 <= 0.07
        \\}
        \\M1.C {
        \\ENCLOSURE via1 metal9 < 0.035
        \\}
        \\CONNECT metal1 metal2 BY via1
        \\
    ;
    const t = try one(a, .svrf, src, .{ .precision = .{ .m = 1000, .e = 0 } });
    try std.testing.expectEqualStrings(
        \\3 N3851 DRC RESULTS DATABASE
        \\5 E3804 INTERNAL ... ABUT
        \\8 E3803 OFFGRID
        \\11 E3804 EXTERNAL <=
        \\14 E3807 rule check M1.C: layer metal9
        \\16 E3807 CONNECT: layer metal2
        \\
    , try noteLines(a, t.notes));
    var diag: deck.Diag = .{};
    _ = try deck.parseSource(a, std.testing.allocator, t.text.?, try geom.Grid.init(1000), &diag);
}

test "a deck with no precision and none given writes no text and says why" {
    // Oracle: spec example (docs/src/reference/deck/svrf.md, The grid):
    // the grid is the precision's database unit; without one nothing is written.
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const t = try one(a, .svrf, "layer metal1 11\n", .{});
    try std.testing.expectEqual(null, t.text);
    try std.testing.expectEqual(foreign.Code.E3806, t.notes[0].code);
}
