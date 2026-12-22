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
    // docs/src/reference/deck/magic.md's rule table.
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
        \\# Diffusion width < %d (diff.1)
        \\rule diff.1 width(ndiff or ndcontact) >= 0.15um
        \\# Metal1 spacing < %d (m1.2)
        \\rule m1.2 space(ndcontact or metal1) >= 0.15um
        \\rule m1.2.notch notch(ndcontact or metal1) >= 0.15um
        \\# Diff overlap of contact < %d (ct.4)
        \\rule ct.4 enclosure(ndcontact, ndcontact or (ndiff or ndcontact)) >= 0.05um
        \\# Diffusion overhang of poly < %d (poly.7)
        \\rule poly.7 enclosure(poly.edges().inside_part((ndiff or ndcontact) or poly), (ndiff or ndcontact) or poly) >= 0.25um
        \\# Metal1 area < %a (m1.6)
        \\rule m1.6 area(ndcontact or metal1) >= 0.05um2
        \\# No bends in poly (poly.11)
        \\rule poly.11 forbidden(poly.non_rectangles())
        \\# Diffusion spacing < %d (diff.2)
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
        \\49 E3803 section extract: device and parasitic extraction: a DRC deck holds none
        \\
    , try svrf.noteLines(a, t.notes));
    _ = try svrf.roundTrip(a, t.text.?, 1000);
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
        \\
    , try svrf.noteLines(a, t.notes));
    try std.testing.expectEqual(@as(usize, 11), foreign.refused(t.notes));
    try std.testing.expect(std.mem.indexOf(u8, t.text.?, "rule m1.1 width(metal1) >= 0.14um\n") != null);
}
