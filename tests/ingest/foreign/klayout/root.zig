//! The KLayout DRC script reader on whole scripts: hand-written fixtures
//! in the forms the sky130A_mr.drc, freepdk45.lydrc and asap7.lydrc decks
//! write, translated and read back by GPurify's own deck parser; every
//! construct the reader refuses, named by its code; the `-rd` values that
//! choose a branch.
const std = @import("std");
const ingest = @import("ingest");
const foreign = ingest.foreign;
const svrf = @import("../svrf.zig");

/// The fixture both the expected deck and the branch test read.
const fixture =
    \\source($input)
    \\deep
    \\FEOL = $feol == "1"
    \\poly = input(66, 20)
    \\diff = input(65, 20)
    \\licon = polygons("66/44")
    \\met1 = input(68, 20)
    \\gate = poly & diff
    \\if FEOL
    \\  poly.width(0.15, euclidian).output("poly.1a", "poly.1a : min. poly width : 0.15um")
    \\  poly.space(0.21).output("poly.2")
    \\  gate.separation(licon, 0.055).output("licon.11")
    \\  diff.enclosing(licon, 0.04, euclidian).output("licon.5a")
    \\  licon.enclosed(poly, 0.05, projection).polygons.without_area(0).output("licon.8")
    \\  diff.with_area(nil, 0.063).output("difftap.10")
    \\end
    \\met1.width(140).output("m1.1")
    \\met1.space(0.14, projection).with_angle(90).output("m1.2")
    \\(cut, rest) = poly.andnot(diff)
    \\rest.not_interacting(licon).output("poly.stray")
    \\met1.edges.with_length(nil, 1.um).output("m1.short")
    \\met1.ongrid(0.005).output("m1.grid")
    \\
;

// ---- private ----

/// Translates one in-memory KLayout DRC script.
fn script(a: std.mem.Allocator, text: []const u8, defines: []const []const u8) !foreign.Translation {
    const files = [_]foreign.File{.{ .name = "deck.drc", .text = text }};
    return switch (try foreign.translate(a, std.testing.allocator, .@"klayout-drc", &files, .{ .defines = defines })) {
        .need => error.TestUnexpectedResult,
        .done => |t| t,
    };
}

// ---- tests ----

test "a KLayout DRC script in the sky130 and FreePDK45 forms translates to the GPurify deck written by hand" {
    // Oracle: spec example. The expected deck is written by hand from
    // docs/src/reference/deck/klayout.md's tables and KLayout's own
    // semantics as measured (KLayout 0.30: `space` reports notches,
    // `with_area(min, max)` keeps min <= A < max, an integer length is
    // database units, 1 nm by default, `input(l)` is datatype 0); the
    // script lines are the sky130A_mr.drc and freepdk45.lydrc forms.
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const t = try script(a, fixture, &.{"feol=1"});
    try std.testing.expectEqualStrings(
        \\grid 0.001um
        \\layer poly = gds(66, 20)
        \\layer diff = gds(65, 20)
        \\layer licon = gds(66, 44)
        \\layer met1 = gds(68, 20)
        \\layer gate = poly and diff
        \\layer cut = poly and diff
        \\layer rest = poly not diff
        \\# poly.1a : min. poly width : 0.15um
        \\rule poly.1a width(poly) >= 0.15um
        \\rule poly.2 space(poly) >= 0.21um
        \\rule poly.2.notch notch(poly) >= 0.21um
        \\rule licon.11 space(gate.edges().outside_part(licon), licon.edges().outside_part(gate)) >= 0.055um
        \\rule licon.5a enclosure(licon, diff, euclidean_outer) >= 0.04um
        \\rule licon.8 enclosure(licon.edges().inside_part(poly), poly) >= 0.05um
        \\rule difftap.10 forbidden(diff.with_area(< 0.063um2))
        \\rule m1.1 width(met1) >= 0.14um
        \\rule m1.2 facing_space(met1.edges().vertical()) >= 0.14um
        \\rule poly.stray forbidden(rest.not_interacting(licon))
        \\rule m1.short forbidden(met1.edges().with_length(< 1um).extended(begin: 0um, end: 0um, out: 0.001um, in: 0um))
        \\rule m1.grid off_grid(met1; pitch: 0.005um)
        \\
    , t.text.?);
    try std.testing.expectEqualStrings(
        \\1 N3851 `source($input)`
        \\2 N3851 `deep`
        \\
    , try svrf.noteLines(a, t.notes));
    _ = try svrf.roundTrip(a, t.text.?, 1000);
}

test "a -rd value that turns a branch off leaves out exactly its rules" {
    // Oracle: metamorphic relation. With `feol=0` the `if FEOL` branch is
    // not read, so the deck is the `feol=1` deck less the six rules (seven
    // lines) of that branch and the comment of the first, the rest equal.
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const on = (try script(a, fixture, &.{"feol=1"})).text.?;
    const off = (try script(a, fixture, &.{"feol=0"})).text.?;
    var kept: std.ArrayList(u8) = .empty;
    var lines = std.mem.splitScalar(u8, on, '\n');
    var dropped: u32 = 0;
    while (lines.next()) |line| {
        const branch = [_][]const u8{ "# poly.1a", "rule poly.", "rule licon.", "rule difftap." };
        const in_branch = for (branch) |b| {
            if (std.mem.startsWith(u8, line, b) and !std.mem.startsWith(u8, line, "rule poly.stray")) break true;
        } else false;
        if (in_branch) {
            dropped += 1;
            continue;
        }
        try kept.appendSlice(a, line);
        if (lines.peek() != null) try kept.append(a, '\n');
    }
    try std.testing.expectEqual(@as(u32, 8), dropped);
    try std.testing.expectEqualStrings(kept.items, off);
}

test "unless reads its branch when the condition is false, as a block and as a modifier" {
    // Oracle: hand-derived from Ruby's `unless`: with $on "1", the first
    // block's `else` and the second block's body are read, and of the
    // modifiers the one whose condition is false; with $on "0", the others.
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const text =
        \\m1 = input(1, 0)
        \\unless $on == "1"
        \\  m1.output("a")
        \\else
        \\  m1.output("b")
        \\end
        \\unless $on == "0"
        \\  m1.output("c")
        \\end
        \\m1.output("d") unless $on == "1"
        \\m1.output("e") unless $on == "0"
        \\
    ;
    for ([_][]const u8{ "on=1", "on=0" }, [_][]const u8{ "bce", "ad" }) |on, want| {
        const t = try script(a, text, &.{on});
        var got: std.ArrayList(u8) = .empty;
        var lines = std.mem.tokenizeScalar(u8, t.text.?, '\n');
        while (lines.next()) |l| if (std.mem.startsWith(u8, l, "rule ")) try got.append(a, l["rule ".len]);
        try std.testing.expectEqualStrings(want, got.items);
        try std.testing.expectEqual(0, t.notes.len);
    }
}

test "every construct outside the reader's subset is refused by name with its code" {
    // Oracle: spec example. Each line is one construct the reader does not
    // lower and its code from docs/src/reference/deck/klayout.md's
    // refusal table; the rule after them still translates.
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const src =
        \\met1 = input(68, 20)
        \\def helper(l)
        \\  l.width(1)
        \\end
        \\[1, 2].each do |k|
        \\  met1.width(k).output("w#{k}")
        \\end
        \\met1.width(0.1).output("m1.#{$n}")
        \\met1.corners(0..90).output("m1.corner")
        \\met1.width(0.1).edges.output("m1.edges")
        \\if $mode.size > 2
        \\  met1.width(0.2).output("m1.big")
        \\end
        \\via = some_layer.sized(0.1)
        \\via.width(0.1).output("via.1")
        \\met1.width(0.1, whole_edges).output("m1.whole")
        \\met1.drc(width < 0.14).output("m1.u")
        \\met1.width(0.14).output("m1.1")
        \\
    ;
    const t = try script(a, src, &.{});
    try std.testing.expectEqualStrings(
        \\2 E3820 `def helper(l)` and its lines up to `end`
        \\5 E3820 `[1,2].each do|k|` and its lines up to `end`
        \\8 E3801 `met1.width(0.1).output("m1.#{$n}")`: .output with an interpolated or computed name
        \\9 E3821 `met1.corners(0..90).output("m1.corner")`: the method .corners
        \\10 E3823 `met1.width(0.1).edges.output("m1.edges")`: .edges on a check's edge pairs
        \\11 E3822 the condition `$mode.size>2`: the method .size on nil
        \\14 E3807 `via=some_layer.sized(0.1)`: some_layer, which no earlier statement assigns
        \\15 E3807 `via.width(0.1).output("via.1")`: via, whose assignment is refused
        \\16 E3804 `met1.width(0.1,whole_edges).output("m1.whole" ...`: .width with the option whole_edges
        \\17 E3821 `met1.drc(width<0.14).output("m1.u")`: the universal DRC, .drc(...)
        \\
    , try svrf.noteLines(a, t.notes));
    try std.testing.expectEqualStrings(
        \\grid 0.001um
        \\layer met1 = gds(68, 20)
        \\rule m1.1 width(met1) >= 0.14um
        \\
    , t.text.?);
}

test "a script's includes are read in place, their statements named by their own file and line" {
    // Oracle: hand-derived from KLayout's `# %include` (the file is spliced
    // where the line stands, its path relative to the includer): the rule
    // in sub/rules.drc uses the layer the script assigned before it, the
    // script's own later line keeps its number, and an include that cannot
    // be read is refused, never dropped.
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const top: foreign.File = .{ .name = "d/top.drc", .text = "m1 = input(68, 20)\n# %include sub/rules.drc\nm1.space(0.14).output(\"m1.2\")\nnosuch(1)\n" };
    const asked = try foreign.translate(a, std.testing.allocator, .@"klayout-drc", &.{top}, .{});
    try std.testing.expectEqualStrings("d/sub/rules.drc", asked.need);
    const sub: foreign.File = .{ .name = "d/sub/rules.drc", .text = "v = 0.14\nl = m1.width(v.um)\nl.output(\"m1.1\", \"m1.1 : min #{v} um\")\nl.forget\nother(2)\n" };
    const t = (try foreign.translate(a, std.testing.allocator, .@"klayout-drc", &.{ top, sub }, .{})).done;
    try std.testing.expectEqualStrings(
        \\grid 0.001um
        \\layer m1 = gds(68, 20)
        \\# m1.1 : min #{v} um
        \\rule m1.1 width(m1) >= 0.14um
        \\rule m1.2 space(m1) >= 0.14um
        \\rule m1.2.notch notch(m1) >= 0.14um
        \\
    , t.text.?);
    try std.testing.expectEqual(2, t.notes.len);
    try std.testing.expectEqualStrings("d/top.drc", t.notes[0].file);
    try std.testing.expectEqual(4, t.notes[0].line);
    try std.testing.expectEqualStrings("d/sub/rules.drc", t.notes[1].file);
    try std.testing.expectEqual(5, t.notes[1].line);
    const lost = (try foreign.translate(a, std.testing.allocator, .@"klayout-drc", &.{ top, .{ .name = sub.name, .text = null } }, .{})).done;
    try std.testing.expectEqual(.E3808, lost.notes[0].code);
    try std.testing.expectEqual(2, lost.notes[0].line);
}

test "a KLayout LVS script's connections and MOS devices translate to connect and device lines" {
    // Oracle: spec example. The expected deck is written by hand from
    // docs/src/reference/deck/klayout.md's LVS table: KLayout's `connect`
    // joins two layers where their shapes touch (GPurify's `connect via`
    // through their overlap), a `labels` layer connected to a conductor
    // names its nets, and `mos4`'s G, P, SD and W layers are the seed, the
    // gate, the source and drain, and the bulk.
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const src =
        \\deep
        \\poly = input(66, 20)
        \\diff = input(65, 20)
        \\nwell = input(64, 20)
        \\licon = input(66, 44)
        \\li = input(67, 20)
        \\li_lbl = labels(67, 5)
        \\gate = poly & diff
        \\psd = (diff - poly) & nwell
        \\extract_devices(mos4("pfet"), { "SD" => psd, "G" => gate, "P" => poly, "W" => nwell })
        \\connect(poly, licon)
        \\connect(licon, li)
        \\connect(li, li_lbl)
        \\connect_global(nwell, "VPW")
        \\schematic("inv.cir")
        \\compare
        \\
    ;
    const files = [_]foreign.File{.{ .name = "deck.lvs", .text = src }};
    const t = switch (try foreign.translate(a, std.testing.allocator, .@"klayout-lvs", &files, .{})) {
        .need => return error.TestUnexpectedResult,
        .done => |t| t,
    };
    try std.testing.expectEqualStrings(
        \\grid 0.001um
        \\layer poly = gds(66, 20)
        \\layer diff = gds(65, 20)
        \\layer nwell = gds(64, 20)
        \\layer licon = gds(66, 44)
        \\layer li = gds(67, 20)
        \\layer li_lbl = gds(67, 5)
        \\layer gate = poly and diff
        \\layer psd = (diff not poly) and nwell
        \\device mos gate model "pfet" terminals [poly, psd, psd, nwell]
        \\connect conductors [poly, licon]
        \\connect conductors [li]
        \\connect touch_within_layer
        \\layer poly_licon_overlap = poly and licon
        \\connect via poly_licon_overlap [poly, licon]
        \\layer licon_li_overlap = licon and li
        \\connect via licon_li_overlap [licon, li]
        \\connect label li_lbl names li
        \\
    , t.text.?);
    try std.testing.expectEqualStrings(
        \\1 N3851 `deep`
        \\14 E3804 `connect_global(nwell,"VPW")`: connect_global, which GPurify's LVS has no control for
        \\15 N3851 `schematic`: the run's own reference netlist and reports
        \\16 N3851 `compare`: the run's own reference netlist and reports
        \\
    , try svrf.noteLines(a, t.notes));
    _ = try svrf.roundTrip(a, t.text.?, 1000);
}
