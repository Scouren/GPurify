//! The SVRF front end on whole decks: hand-written fixtures in the forms the
//! public FreePDK45 and OpenRAM Calibre decks write, translated and read
//! back by GPurify's own deck parser.
//!
//! Contents:
//! - `pub fn one(arena, dialect, text, options) !foreign.Translation`: one in-memory file translated.
//! - `pub fn noteLines(arena, notes) ![]const u8`: the notes as `line code what` lines.
//! - `pub fn roundTrip(a, text, dbu_per_um) !deck.DeckSource`: the text parsed, printed and parsed again, checked equal.
const std = @import("std");
const ingest = @import("ingest");
const geom = @import("geom");
const foreign = ingest.foreign;
const deck = ingest.deck;
const same = @import("../deep.zig").same;

/// Translates one in-memory file; asserts it includes nothing.
pub fn one(arena: std.mem.Allocator, dialect: foreign.Dialect, text: []const u8, options: foreign.Options) !foreign.Translation {
    const files = [_]foreign.File{.{ .name = "deck.svrf", .text = text }};
    return switch (try foreign.translate(arena, std.testing.allocator, dialect, &files, options)) {
        .need => error.TestUnexpectedResult,
        .done => |t| t,
    };
}

/// A translated deck parsed, printed by GPurify's own printer and parsed
/// again: the two tables, compared field by field, must be equal. Returns
/// the first.
pub fn roundTrip(a: std.mem.Allocator, text: []const u8, dbu_per_um: i64) !deck.DeckSource {
    const grid = try geom.Grid.init(dbu_per_um);
    var diag: deck.Diag = .{};
    const first = try deck.parseSource(a, std.testing.allocator, text, grid, &diag);
    var why: []const u8 = "";
    const printed = try deck.print(a, &first, grid, &why);
    const second = try deck.parseSource(a, std.testing.allocator, printed, grid, &diag);
    try std.testing.expect(same(first, second));
    return first;
}

/// The notes as `line code what` lines, the form a coverage golden takes.
pub fn noteLines(arena: std.mem.Allocator, notes: []const foreign.Note) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (notes) |n| try out.print(arena, "{d} {s} {s}\n", .{ n.line, @tagName(n.code), n.what });
    return out.items;
}

test "an SVRF rule deck in the FreePDK45 forms translates to the GPurify deck written by hand" {
    // Oracle: spec example. The expected deck is written by hand from
    // docs/src/reference/deck/svrf.md's table, one row per statement; the
    // source lines are the FreePDK45 Calibre deck's own forms; top-level
    // layers are written first, as SVRF reads them in any order (mflowgen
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
        \\layer l111 = metal1.sized(-0.045um).sized(0.045um)
        \\layer l112 = l111 and metal1
        \\layer l113 = metal1.edges() and l112.edges()
        \\layer l114 = l113.with_length(>= 0.3um)
        \\# Min spacing of pwell to nwell = 0.225
        \\rule Well.2 space(nwell.edges().outside_part(pwell), pwell.edges().outside_part(nwell)) >= 0.225um
        \\# Min width of poly = 0.05
        \\rule Poly.1 width(poly) >= 0.05um
        \\rule Poly.2 space(gate) >= 0.14um
        \\rule Poly.2.notch notch(gate) >= 0.14um
        \\# Metal1 must extend past contact by 0.035 on two opposite sides
        \\rule Metal1.3 enclosure(contact, metal1, opposite) >= 0.035um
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
        \\OFFGRID metal1 5 10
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
        \\8 E3804 OFFGRID (unequal x and y grids)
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

test "an encrypted block is refused by name and none of its lines is read" {
    // Oracle: spec example (docs/src/reference/deck/svrf.md, Preprocessor
    // and includes): an encrypted block is refused on its opening line and
    // never read, so the readable statement planted inside it is not
    // translated; the statement after its end is.
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const src =
        \\PRECISION 1000
        \\LAYER m1 11
        \\#DECRYPT
        \\m1.w { INTERNAL m1 < 0.1 }
        \\#ENDCRYPT
        \\m1.s { EXTERNAL m1 < 0.1 }
        \\
    ;
    const t = try one(a, .svrf, src, .{ .assume_unread_unrelated = true });
    try std.testing.expectEqualStrings(
        \\3 E3810 #DECRYPT
        \\3 N3857 #DECRYPT: not read, assumed to set nothing the rest of the deck reads
        \\
    , try noteLines(a, t.notes));
    try std.testing.expectEqualStrings(
        \\# Assumed (--assume-unread-unrelated): this text, not read, sets nothing the deck reads:
        \\#   #DECRYPT at deck.svrf:3
        \\grid 0.001um
        \\layer m1 = gds(11, 0)
        \\rule m1.s space(m1) >= 0.1um
        \\rule m1.s.notch notch(m1) >= 0.1um
        \\
    , t.text.?);
}

test "an SVRF layer may be named before the statement that declares it" {
    // Oracle: spec example. The FreePDK45 Calibre LVS deck (mflowgen
    // freepdk-45nm calibre-lvs.rule) states `TEXT LAYER metal1 ...` on line
    // 25 and `layer metal1 11` on line 29; the expected deck is written by
    // hand, layers first.
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const src =
        \\PRECISION 1000
        \\TEXT LAYER m1
        \\both = m1 AND m2
        \\LAYER m1 11
        \\LAYER m2 12
        \\CONNECT m1 m2 BY v1
        \\LAYER v1 13
        \\
    ;
    const t = try one(a, .svrf, src, .{});
    try std.testing.expectEqualStrings(
        \\grid 0.001um
        \\layer m1 = gds(11, 0)
        \\layer m2 = gds(12, 0)
        \\layer v1 = gds(13, 0)
        \\layer both = m1 and m2
        \\connect conductors [m1, m2]
        \\connect touch_within_layer
        \\connect via v1 [m1, m2]
        \\connect label m1 names m1
        \\
    , t.text.?);
    try std.testing.expectEqual(0, t.notes.len);
}

test "a PVL deck in the PROBE3.0 forms translates to the GPurify deck written by hand" {
    // Oracle: spec example. The source lines are the PROBE3.0 Pegasus LVS
    // deck's own forms (ABKGroup PROBE3.0 DesignEnablement/Cadence/inputs/
    // lvs.pvl); the expected deck is written by hand from
    // docs/src/reference/deck/svrf.md's PVL table.
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const src =
        \\input_scale 1000;
        \\unit -length u;
        \\layer_def M1 19;
        \\layer_def V1 21;
        \\layer_def M2 20;
        \\layer_def M1_PIN 19251;
        \\layer_map 19 -texttype 251 19251;
        \\text_layer M1_PIN;
        \\attach M1_PIN M1;
        \\and M1 M2 M12;
        \\select -interact -not M1 V1 M1_FREE;
        \\connect M1 M2 -by V1;
        \\lvs_power_name "VDD"
        \\mask_svdb_dir "svdb";
        \\
    ;
    const t = try one(a, .pvl, src, .{});
    try std.testing.expectEqualStrings(
        \\grid 0.001um
        \\layer m1 = gds(19, 0)
        \\layer v1 = gds(21, 0)
        \\layer m2 = gds(20, 0)
        \\layer m1_pin = gds(19, 251)
        \\layer m12 = m1 and m2
        \\layer m1_free = m1.not_interacting(v1)
        \\connect conductors [m1, m2]
        \\connect touch_within_layer
        \\connect via v1 [m1, m2]
        \\connect label m1_pin names m1
        \\lvs power "VDD"
        \\
    , t.text.?);
    try std.testing.expectEqualStrings(
        \\2 N3854 unit -length u
        \\14 N3851 mask_svdb_dir
        \\
    , try noteLines(a, t.notes));
}

test "a PXL runset in the FreePDK3 forms translates to the GPurify deck written by hand" {
    // Oracle: spec example. The source lines are the FreePDK3 IC Validator
    // runset's own forms (ncsu-eda FreePDK3 icv/FreePDK3_main.drc.rs and
    // Include/FreePDK3.m1.drc.rs); the expected deck is written by hand
    // from docs/src/reference/deck/svrf.md's PXL table.
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const src =
        \\aM1 = assign({ {14, 0} });
        \\aV1 = assign({ {15, 0} });
        \\aM2 = assign({ {16} });
        \\WIDTH = 0.014;
        \\CONNECT_DB : connect_database = NULL_CONNECT_DATABASE;
        \\CONNECT_DB = incremental_connect( CONNECT_DB, {{{ aM1, aM2 }, aV1 }} );
        \\gM12 = aM1 and aM2;
        \\rM1_1 @= { @ "M1.1 : METAL1 width minimum >= 14nm";
        \\    internal1( aM1, < WIDTH );
        \\}
        \\rM1_2 @= { @ "M1.2 : METAL1 spacing minimum >= 14nm";
        \\    external1(aM1, < 0.014, extension = RADIAL);
        \\}
        \\rM1_3 @= { @ "M1.3";
        \\    not_interacting(aM1, aV1);
        \\}
        \\
    ;
    const t = try one(a, .pxl, src, .{ .precision = .{ .m = 1000, .e = 0 } });
    try std.testing.expectEqualStrings(
        \\grid 0.001um
        \\layer aM1 = gds(14, 0)
        \\layer aV1 = gds(15, 0)
        \\layer aM2 = gds(16, 0)
        \\layer gM12 = aM1 and aM2
        \\# M1.1 : METAL1 width minimum >= 14nm
        \\rule rM1_1 width(aM1) >= 0.014um
        \\# M1.3
        \\rule rM1_3 forbidden(aM1.not_interacting(aV1))
        \\connect conductors [aM1, aM2]
        \\connect touch_within_layer
        \\connect via aV1 [aM1, aM2]
        \\
    , t.text.?);
    try std.testing.expectEqualStrings("12 E3804 external1 ... extension\n", try noteLines(a, t.notes));
}

test "a PXL density with a window_function is refused as a form no density row states" {
    // Oracle: spec example, docs/src/reference/deck/svrf.md (Limits). The
    // statement is FreePDK3 Include/FreePDK3.m1.drc.rs lines 76-81: its
    // window function is a program (FreePDK3_main.drc.rs lines 34-46, a
    // ratio of two colours' areas) that decides what is flagged, so the
    // statement is refused by that form's name, E3804, and its rule check
    // writes nothing.
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const src =
        \\aM1_color1 = assign({ {14, 1} });
        \\aM1_color2 = assign({ {14, 2} });
        \\rM1_8 @= { @ "M1.8 : Density Balancing Rule";
        \\    density(window_layer = chip_extent(),
        \\            layer_hash         = {"out_color1" => aM1_color1,
        \\                                  "out_color2" => aM1_color2,},
        \\            window_function    = color_balance_func_M,
        \\            merge_errors = true );
        \\}
        \\
    ;
    const t = try one(a, .pxl, src, .{ .precision = .{ .m = 1000, .e = 0 } });
    try std.testing.expect(std.mem.indexOf(u8, t.text.?, "rule ") == null);
    try std.testing.expectEqualStrings("4 E3804 density (a window_function)\n", try noteLines(a, t.notes));
}

test "a translated deck printed and read again gives the same tables" {
    // Oracle: round trip. The translation parsed, printed by GPurify's own
    // printer and parsed again gives equal tables (field by field), so the
    // text says nothing the deck tables lose; three rules: Poly.3,
    // Metal1.5 (an edge layer, so no notch rule) and Gate.1.
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const src =
        \\PRECISION 2000
        \\layer poly 9
        \\layer active 1
        \\layer metal1 11
        \\gate = poly AND active
        \\wide = SIZE metal1 BY 0.045 UNDEROVER
        \\edges = COINCIDENT EDGE metal1 wide
        \\Poly.3 {
        \\ENCLOSURE active poly < 0.05
        \\}
        \\Metal1.5 {
        \\EXTERNAL edges < 0.09
        \\}
        \\Gate.1 {
        \\gate NOT INTERACT metal1
        \\}
        \\CONNECT metal1 poly
        \\
    ;
    const t = try one(a, .svrf, src, .{});
    const grid = try geom.Grid.init(2000);
    var diag: deck.Diag = .{};
    const first = try deck.parseSource(a, std.testing.allocator, t.text.?, grid, &diag);
    var why: []const u8 = "";
    const printed = try deck.print(a, &first, grid, &why);
    const second = try deck.parseSource(a, std.testing.allocator, printed, grid, &diag);
    try std.testing.expect(same(first, second));
    try std.testing.expectEqual(3, first.rules.items.len);
}

test "OFFGRID translates to a one-layer off_grid rule at the grid its units make" {
    // Oracle: spec example. The FreePDK45 deck's own comment gives the
    // reading: `OFFGRID active 5 5` at PRECISION 2000 is "All shapes must
    // be on a 2.5 nm grid", 5 units of 0.5 nm; the implant check reads the
    // derived layer. Unequal grids, one value and a fraction of a unit are
    // forms docs/src/reference/deck/svrf.md lists as refused. Second
    // oracle, a round trip: the text parsed, printed and parsed again
    // gives equal tables.
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const src =
        \\PRECISION 2000
        \\layer active 1
        \\layer nimplant 4
        \\layer pimplant 5
        \\implant = nimplant OR pimplant
        \\Grid.1 {
        \\@All shapes must be on a 2.5 nm grid
        \\OFFGRID active 5 5
        \\}
        \\Grid.2 {
        \\OFFGRID implant 5 5
        \\}
        \\Grid.3 {
        \\OFFGRID active 5 10
        \\}
        \\Grid.4 {
        \\OFFGRID active 5
        \\}
        \\Grid.5 {
        \\OFFGRID active 2.5 2.5
        \\}
        \\
    ;
    const t = try one(a, .svrf, src, .{});
    try std.testing.expectEqualStrings(
        \\grid 0.0005um
        \\layer active = gds(1, 0)
        \\layer nimplant = gds(4, 0)
        \\layer pimplant = gds(5, 0)
        \\layer implant = nimplant or pimplant
        \\# All shapes must be on a 2.5 nm grid
        \\rule Grid.1 off_grid(active; pitch: 0.0025um)
        \\rule Grid.2 off_grid(implant; pitch: 0.0025um)
        \\
    , t.text.?);
    try std.testing.expectEqualStrings(
        \\14 E3804 OFFGRID (unequal x and y grids)
        \\17 E3804 OFFGRID (one grid value)
        \\20 E3804 OFFGRID (a grid of no whole number of units)
        \\
    , try noteLines(a, t.notes));
    const first = try roundTrip(a, t.text.?, 2000);
    try std.testing.expectEqual(2, first.rules.items.len);
}
