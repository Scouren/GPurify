//! The Magic technology file reader on whole files: a hand-written
//! fixture in the forms sky130.tech and SCN3ME_SUBM.30.tech write,
//! translated and read back by GPurify's own deck parser; every form the
//! reader refuses, named by its code; the `--rd` choice of style.
const std = @import("std");
const ingest = @import("ingest");
const foreign = ingest.foreign;
const svrf = @import("svrf.zig");

/// Two planes, four types, a contact and an alias; one `cifinput` style
/// read and one not; a `drc` section with one rule of each lowered form.
const fixture =
    \\tech
    \\ format 35
    \\ tiny
    \\end
    \\planes
    \\ active,a
    \\ metal1,m1
    \\end
    \\types
    \\ active ndiff,nd
    \\ active poly,p
    \\ active ndcontact,ndc
    \\ metal1 metal1,m1
    \\end
    \\contact
    \\ ndc ndiff metal1
    \\end
    \\aliases
    \\ allm1 *m1
    \\end
    \\cifinput
    \\style lambda=0.05
    \\ scalefactor 5
    \\ layer ndiff DIFF
    \\ and-not POLY
    \\ labels DIFF
    \\ layer poly POLY
    \\ and-not NOFILL
    \\ layer ndc CONT
    \\ grow 5
    \\ layer m1 MET1
    \\ calma DIFF 65 20
    \\ calma POLY 66 20
    \\ calma CONT 66 44
    \\ calma MET1 68 20
    \\style coarse
    \\ scalefactor 10
    \\end
    \\drc
    \\ width *ndiff 3 "Diffusion width < %d (diff.1)"
    \\ spacing allm1 allm1 3 touching_ok \
    \\   "Metal1 spacing < %d (m1.2)"
    \\ surround ndc *ndiff 1 absence_illegal "Diff overlap of contact < %d (ct.4)"
    \\ overhang *ndiff poly 5 "Diffusion overhang of poly < %d (poly.7)"
    \\ area allm1 20 3 "Metal1 area < %a (m1.6)"
    \\ rect_only poly "No bends in poly (poly.11)"
    \\ spacing ndiff *ndiff 4 touching_ok "Diffusion spacing < %d (diff.2)"
    \\end
    \\extract
    \\ style default
    \\end
    \\
;

// ---- private ----

fn tech(a: std.mem.Allocator, text: []const u8, defines: []const []const u8) !foreign.Translation {
    const files = [_]foreign.File{.{ .name = "tiny.tech", .text = text }};
    return switch (try foreign.translate(a, std.testing.allocator, .magic, &files, .{ .defines = defines })) {
        .need => error.TestUnexpectedResult,
        .done => |t| t,
    };
}

// ---- tests ----

test "a Magic technology file translates to the GPurify deck written by hand" {
    // Oracle: spec example. The expected deck is written by hand from
    // Magic's technology file manual (maint2): a Magic unit is the cifinput
    // `scalefactor` in centimicrons (5 → 0.05 µm), `grow` is in
    // centimicrons, `*ndiff` is ndiff and every contact with ndiff as a
    // residue, an area is in square Magic units; and from
    // docs/src/reference/deck/magic.md's rule table and its list of why a
    // rule reports fewer places than Magic.
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const t = try tech(a, fixture, &.{});
    try std.testing.expectEqualStrings(
        \\grid 0.001um
        \\layer gds_65_20 = gds(65, 20)
        \\layer gds_66_20 = gds(66, 20)
        \\layer gds_66_44 = gds(66, 44)
        \\layer gds_68_20 = gds(68, 20)
        \\layer ndiff = gds_65_20 not gds_66_20
        \\layer ndcontact = gds_66_44.sized(0.05um)
        \\layer metal1 = gds_68_20.sized(0um)
        \\layer poly = gds_66_20.sized(0um)
        \\layer plane_0 = (ndiff or poly) or ndcontact
        \\# Diffusion width < %d (diff.1); reports fewer places than Magic: Magic also marks a corner within the distance along x and y but not straight across; Magic cuts these types where poly covers them, and checks the pieces
        \\rule diff.1 width(ndiff or ndcontact) >= 0.15um
        \\# Metal1 spacing < %d (m1.2); reports fewer places than Magic: Magic also marks a corner within the distance along x and y but not straight across
        \\rule m1.2 space(ndcontact or metal1) >= 0.15um
        \\rule m1.2.notch notch(ndcontact or metal1) >= 0.15um
        \\# Diff overlap of contact < %d (ct.4); reports fewer places than Magic: Magic also marks a corner within the distance along x and y but not straight across; Magic cuts these types where poly covers them, and checks the pieces
        \\rule ct.4 enclosure(ndcontact, ndcontact or (ndiff or ndcontact)) >= 0.05um
        \\# Diffusion overhang of poly < %d (poly.7); reports fewer places than Magic: Magic also marks a corner within the distance along x and y but not straight across
        \\rule poly.7 enclosure(poly.edges().inside_part((ndiff or ndcontact) or poly) or (poly.edges() and plane_0.edges()), (ndiff or ndcontact) or poly) >= 0.25um
        \\# Metal1 area < %a (m1.6)
        \\rule m1.6 area(ndcontact or metal1) >= 0.05um2
        \\# No bends in poly (poly.11); reports fewer places than Magic: Magic cuts these types where ndcontact covers them, and checks the pieces
        \\rule poly.11 forbidden(poly.non_rectangles())
        \\# Diffusion spacing < %d (diff.2); reports fewer places than Magic: Magic also marks a corner within the distance along x and y but not straight across; Magic cuts these types where poly covers them, and checks the pieces
        \\rule diff.2 space(ndiff) >= 0.2um
        \\rule diff.2.notch notch(ndiff) >= 0.2um
        \\rule diff.2.2 space(ndiff.edges().outside_part(ndcontact), ndcontact.edges().outside_part(ndiff)) >= 0.2um
        \\
    , t.text.?);
    try std.testing.expectEqualStrings(
        \\1 N3851 section tech: the technology's name
        \\26 N3851 labels DIFF: texts, no check
        \\28 N3854 the CIF layer NOFILL, which no calma line maps: empty, as Magic reads it
        \\36 N3851 cifinput style coarse: another reading of the GDS layers
        \\40 E3824 rule diff.1 reports fewer places than Magic: Magic also marks a corner within the distance along x and y but not straight across; Magic cuts these types where poly covers them, and checks the pieces
        \\41 E3824 rule m1.2 reports fewer places than Magic: Magic also marks a corner within the distance along x and y but not straight across
        \\43 E3824 rule ct.4 reports fewer places than Magic: Magic also marks a corner within the distance along x and y but not straight across; Magic cuts these types where poly covers them, and checks the pieces
        \\44 E3824 rule poly.7 reports fewer places than Magic: Magic also marks a corner within the distance along x and y but not straight across
        \\46 E3824 rule poly.11 reports fewer places than Magic: Magic cuts these types where ndcontact covers them, and checks the pieces
        \\47 E3824 rule diff.2 reports fewer places than Magic: Magic also marks a corner within the distance along x and y but not straight across; Magic cuts these types where poly covers them, and checks the pieces
        \\49 E3803 section extract: device and parasitic extraction: a DRC deck holds none
        \\
    , try svrf.noteLines(a, t.notes));
    _ = try svrf.roundTrip(a, t.text.?, 1000);
}

test "a type Magic composes from two others is a cause of its own" {
    // Oracle: spec example: Magic 8.3 made a pmos, and marked it under
    // poly.8, where poly met pdiff outside the pmos layer's own GDS
    // expression. A line naming a type not declared makes none, and nor
    // does `decompose`, which only takes a type apart.
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const head = "planes\n active\nend\ntypes\n active poly\n active ndiff\n active nfet\nend\ncompose\n {s}\nend\ncifinput\nstyle s\n scalefactor 10\n layer nfet P\n and D\n and N\n layer poly P\n and-not D\n layer ndiff D\n and-not P\n calma P 1 0\n calma D 2 0\n calma N 3 0\nend\ndrc\n rect_only nfet \"Bent (g.1)\"\nend\n";
    const cause = "Magic makes nfet wherever it paints the types of a `compose` line over each other";
    for ([_]struct { []const u8, bool }{ .{ "compose nfet poly ndiff", true }, .{ "decompose nfet poly ndiff", false }, .{ "compose nfet poly nsd", false } }) |c| {
        const t = try tech(a, try std.mem.replaceOwned(u8, a, head, "{s}", c[0]), &.{});
        const told = for (t.notes) |n| {
            if (n.code == .E3824 and std.mem.eql(u8, n.what, "rule g.1 reports fewer places than Magic: " ++ cause)) break true;
        } else false;
        try std.testing.expectEqual(c[1], told);
        try std.testing.expectEqual(c[1], std.mem.indexOf(u8, t.text.?, cause ++ "\nrule g.1 ") != null);
    }
    // Read from no GDS layer, it is still painted: the rule is refused.
    const bare = try std.mem.replaceOwned(u8, a, try std.mem.replaceOwned(u8, a, head, "{s}", "compose nfet poly ndiff"), " layer nfet P\n and D\n and N\n", "");
    const t = try tech(a, bare, &.{});
    try std.testing.expectEqualStrings("9 N3851 section compose: paint rules for editing\n24 E3804 rect_only: types nfet: Magic makes them only by painting others over each other\n", try svrf.noteLines(a, t.notes));
}

test "--rd cifinput chooses the style whose Magic unit the rules are read in" {
    // Oracle: metamorphic relation. The `coarse` style's Magic unit is
    // 0.10 µm, twice the first style's, and it reads no type, so every
    // rule's types read nothing and each rule is noted N3856, none written.
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const t = try tech(a, fixture, &.{"cifinput=coarse"});
    var never: u32 = 0;
    for (t.notes) |n| never += @intFromBool(n.code == .N3856);
    try std.testing.expectEqual(@as(u32, 7), never);
    try std.testing.expect(std.mem.indexOf(u8, t.text.?, "rule ") == null);
}

test "every Magic form outside the reader's subset is refused by name with its code" {
    // Oracle: spec example. Each refused line and its code from
    // docs/src/reference/deck/magic.md; the width rule after them still
    // translates.
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const src =
        \\planes
        \\ metal1,m1
        \\ active
        \\end
        \\types
        \\ metal1 metal1,m1
        \\ metal1 rm1
        \\ metal1 mfill
        \\ active poly
        \\end
        \\cifinput
        \\style a
        \\ scalefactor 10 nanometers
        \\ layer m1 MET1
        \\ layer rm1 RES
        \\ layer mfill FILL
        \\ bloat-or MET1 * 10
        \\ layer poly POLY
        \\ calma POLY 66 20
        \\ calma MET1 68 20
        \\ calma RES 68 *
        \\ calma FILL 68 28
        \\end
        \\drc
        \\ edge4way m1 space 2 m1 0 0 "Edge (m1.9)"
        \\ spacing m1 m1 3 surround_ok "Space (m1.3)"
        \\ width rm1 3 "Width (rm.1)"
        \\ width mfill 3 "Width (fill.1)"
        \\ widespacing m1 300 m1 280 touching_ok "Wide (m1.4)"
        \\ frobnicate m1 "Unknown"
        \\ width m1,nosuch 3 "Width (m1.0)"
        \\ overhang poly m1 5 "Overhang (poly.8)"
        \\ width metal1 14 "Width (m1.1)"
        \\end
        \\
    ;
    const t = try tech(a, src, &.{});
    try std.testing.expectEqualStrings(
        \\15 E3807 layer rm1: CIF layer RES, read from every datatype of GDS layer 68
        \\17 E3804 layer mfill: bloat-or
        \\21 E3804 calma: RES 68: every datatype, which a GPurify layer cannot name
        \\25 E3804 edge4way: a rule GPurify's deck has no exact counterpart for
        \\26 E3804 spacing: spacing surround_ok
        \\27 E3807 width: rm1, whose cifinput layer was refused
        \\28 E3807 width: mfill, whose cifinput layer was refused
        \\29 E3804 widespacing: a rule GPurify's deck has no exact counterpart for
        \\30 E3821 frobnicate: a rule the reader does not know
        \\31 E3807 width: the type nosuch
        \\32 E3804 overhang: overhang between types of two planes
        \\33 E3824 rule m1.1 reports fewer places than Magic: Magic also marks a corner within the distance along x and y but not straight across; Magic cuts these types where rm1, mfill covers them, and checks the pieces
        \\
    , try svrf.noteLines(a, t.notes));
    try std.testing.expectEqual(@as(usize, 12), foreign.refused(t.notes));
    try std.testing.expect(std.mem.indexOf(u8, t.text.?, "rule m1.1 width(metal1) >= 0.14um\n") != null);
}
