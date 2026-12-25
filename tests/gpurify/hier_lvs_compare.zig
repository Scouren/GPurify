//! Hierarchical LVS comparison (report ids L22, S02; catalog LVS-010,
//! LVS-017) against the flat one, over random hierarchies
//! (hier_lvs_gen.zig): the same verdict; with one error planted in one
//! leaf, a table naming that leaf and its ancestors alone; for a local
//! error, the flat discrepancies one per flat placement of each cell's.
//!
//! Contents:
//! - the verdict differential, clean and planted, and with the top's
//!   ports unlabelled; a port of the top inside a placed cell's chain;
//!   names that pair nets under `lvs equivalence_points`
//! - `lvs flatten_small`: the compared pairs by name against the threshold
//! - the report's cell pair table and its flat fallback
//! - nested arrays past the flat reader's 2^28 cap, compared in bounded memory
//! - `pub fn compareBoth(arena: Allocator, b: *const Both) !Compared`
//! - `pub const nested_levels`, `pub fn nestedArrays(arena: Allocator) !struct { gds, spice }`

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const gpurify = @import("gpurify");
const hier_lvs = gpurify.hier_lvs;
const lvs = @import("check").lvs;
const geom = @import("geom");
const ingest = @import("ingest");
const gds = @import("testgen").gds;
const gen = @import("hier_lvs_gen.zig");
const extract_test = @import("hier_lvs_extract.zig");
const Both = extract_test.Both;
const gpa = testing.allocator;

/// The levels of `nestedArrays`.
pub const nested_levels = 14;

/// `b`'s layout cell by cell against its reference's hierarchy, under
/// the options the flat comparison takes from the same deck.
pub fn compareBoth(arena: Allocator, b: *const Both) !hier_lvs.Compared {
    const deck = &b.loaded.deck.deck;
    const lib = &b.loaded.library.?;
    var out: hier_lvs.Compared = .{};
    try hier_lvs.compareInto(arena, .{
        .work = &b.ext.work,
        .circuits = b.ext.circuits,
        .order = b.ext.order,
        .layout_top = b.ext.top,
        .cell_name = lib.cells.items(.name),
        .netlist = &b.loaded.reference_cells.?,
        .reference_top = b.loaded.reference_top.?,
        .controls = &deck.lvs,
        .options = .{ .params = gpurify.paramNames(&b.loaded.strings), .param_tolerance = deck.lvs.default_tolerance.? },
        .strings = &b.loaded.strings,
        .grid = b.loaded.grid,
    }, &out);
    return out;
}

/// A bit of two transistors placed 2 x 2 in L1, L1 2 x 2 in L2, and so on
/// to L14 (2 * 4^14 = 2^29 transistors): its GDSII bytes and its
/// reference, every level a subcircuit.
pub fn nestedArrays(arena: Allocator) !struct { gds: []const u8, spice: []const u8 } {
    var bit: std.ArrayList(struct { u16, u16, [4]i32 }) = .empty;
    for ([_]i32{ 0, 1500 }) |x0| {
        for ([_]struct { u16, [4]i32 }{
            .{ 1, .{ x0, 0, x0 + 1000, 500 } },          .{ 3, .{ x0 - 100, -100, x0 + 1100, 600 } },
            .{ 2, .{ x0 + 425, -200, x0 + 575, 1100 } }, .{ 2, .{ x0 + 400, 900, x0 + 600, 1100 } },
        }) |r| try bit.append(arena, .{ r[0], 0, r[1] });
    }
    var cells: [nested_levels + 1]gds.Structure = undefined;
    var spice: std.ArrayList(u8) = .empty;
    cells[0] = .{ .name = "BIT", .rects = bit.items };
    try spice.appendSlice(arena, ".subckt BIT g1 g2\nM0 d1 g1 s1 s1 nmos w=500n l=150n\nM1 d2 g2 s2 s2 nmos w=500n l=150n\n.ends\n");
    for (1..nested_levels + 1) |k| {
        const name = try std.fmt.allocPrint(arena, "L{d}", .{k});
        const step: i32 = @as(i32, 1) << @intCast(k - 1);
        const refs = try arena.alloc(gds.Placement, 1);
        refs[0] = .{ .cell = cells[k - 1].name, .array = .{ .cols = 2, .rows = 2, .col_step = .{ 3200 * step, 0 }, .row_step = .{ 0, 1800 * step } } };
        cells[k] = .{ .name = name, .refs = refs };
        try spice.print(arena, ".subckt {s}\n", .{name});
        for (0..4) |i| {
            if (k == 1) try spice.print(arena, "X{d} a{d} b{d} BIT\n", .{ i, i, i }) else try spice.print(arena, "X{d} {s}\n", .{ i, cells[k - 1].name });
        }
        try spice.appendSlice(arena, ".ends\n");
    }
    var bytes: std.ArrayList(u8) = .empty;
    try gds.writeLibrary(arena, &cells, &bytes);
    return .{ .gds = bytes.items, .spice = spice.items };
}

// ---- tests ----

test "cell by cell, a random hierarchy compares as the flat layout does" {
    // Oracle: the flat comparison of the same layout and reference (load
    // flattens both), which never sees a cell: the same verdict both ways.
    // Without overlapping implants the generator's reference describes its
    // layout, so both match; with them a neighbour's implant may turn a
    // gate, which both must see. Not flat in disguise: the leaves and
    // middles are compared on their own and their parents keep placements
    // of them whole.
    var kept: usize = 0;
    var rows: usize = 0;
    var matched: u32 = 0;
    for (0..16) |seed| for ([_]bool{ false, true }) |overlaps| {
        var arena_state: std.heap.ArenaAllocator = .init(gpa);
        defer arena_state.deinit();
        const arena = arena_state.allocator();
        const b = try extract_test.loadBoth(arena, .{ .seed = seed, .overlaps = overlaps }, "");
        const flat = try flatVerdict(arena, &b);
        const c = try compareBoth(arena, &b);
        try testing.expectEqual(flat.verdict, @as(std.meta.Tag(lvs.Verdict), c.verdict));
        if (!overlaps) try testing.expectEqual(.match, flat.verdict);
        matched += @intFromBool(flat.verdict == .match);
        rows += c.traced.len - 1;
        for (c.layout) |lg| kept += lg.cellCount();
    };
    try testing.expect(matched >= 20);
    try testing.expect(rows >= 64);
    try testing.expect(kept >= 128);
}

test "one error in one leaf: the same verdict as flat, the leaf alone fails, and the table names it and its ancestors alone" {
    // Oracle: the flat comparison's verdict, and the generator's own
    // hierarchy: it planted the error, so it knows which cells hold it.
    // Every row that failed or holds a failing cell is the planted leaf or
    // a cell placing it. Where the clean design matches (no overlapping
    // implants) and flat fails, the leaf's row, compared on its own, fails,
    // and no other row does: a parent compares a failing child by its pins
    // (step 4). A width error is local there: the drawn transistors in
    // each row's parameter mismatches, once per flat placement of that
    // row's cell, are those in the flat comparison's (drawn transistors,
    // not mismatches: the flat graph has merges no cell's own graph has).
    // With overlaps the clean design may already mismatch flat, and a
    // structural error hides a parameter one; only the verdicts are held.
    // An open gate contact changes nothing a parent does not route to.
    var opened: u32 = 0;
    for (0..12) |seed| for ([_]@FieldType(gen.Planted, "what"){ .width, .flavour, .open }) |what| for ([_]bool{ false, true }) |overlaps| {
        var arena_state: std.heap.ArenaAllocator = .init(gpa);
        defer arena_state.deinit();
        const arena = arena_state.allocator();
        const leaf: u32 = @intCast(seed % 2);
        const b = try extract_test.loadBoth(arena, .{ .seed = seed, .overlaps = overlaps, .planted = .{ .leaf = leaf, .what = what } }, "");
        const flat = try flatVerdict(arena, &b);
        const c = try compareBoth(arena, &b);
        try testing.expectEqual(flat.verdict, @as(std.meta.Tag(lvs.Verdict), c.verdict));
        if (what != .open) try testing.expectEqual(.mismatch, flat.verdict);
        if (what == .open and !overlaps and flat.verdict == .mismatch) opened += 1;
        const holds = try holdersOf(arena, &b.design, leaf);
        var flat_params: u64 = 0;
        for (c.plan.order.items, c.traced, c.holds_failing, 0..) |p, t, holding, row| {
            const at = cellIndex(&b, c.pairs.layout.items[p]);
            if (t.verdict != .match or holding) try testing.expect(holds[at]);
            if (at == leaf and flat.verdict == .mismatch and !overlaps) try testing.expect(t.verdict != .match);
            if (at != leaf and !overlaps) try testing.expectEqual(.match, @as(std.meta.Tag(lvs.Verdict), t.verdict));
            for (t.found.items) |d| if (d == .parameter_mismatch) {
                const drawn = t.layoutRowsOf(d.parameter_mismatch.layout_device).len;
                flat_params += drawn * try placementsOf(arena, &c, @intCast(row));
            };
        }
        if (what == .width and !overlaps) {
            try testing.expect(flat.params > 0);
            try testing.expectEqual(flat.params, flat_params);
        }
    };
    try testing.expect(opened >= 4);
}

test "a child whose ports every placement joins compares as flat does; one placement apart fails both" {
    // Oracle: the flat comparison. A transistor whose source and drain a
    // met1 strap shorts, placed twice; the reference states the short in
    // the parent, joining the subcircuit's two ports at each instance.
    // Flat, both sides short them: a match. Cell by cell the subcircuit's
    // ports are joined as every placement joins them; where one instance
    // keeps them apart, flat and cell by cell both fail.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const rects = [_]struct { u16, u16, [4]i32 }{
        .{ 1, 0, .{ 0, 0, 1000, 500 } },      .{ 3, 0, .{ -100, -100, 1100, 600 } },
        .{ 2, 0, .{ 425, -200, 575, 1100 } }, .{ 2, 0, .{ 400, 900, 600, 1100 } },
        .{ 8, 0, .{ 100, 200, 200, 300 } },   .{ 8, 0, .{ 800, 200, 900, 300 } },
        .{ 8, 0, .{ 450, 950, 550, 1050 } },  .{ 10, 0, .{ 50, 150, 250, 350 } },
        .{ 10, 0, .{ 750, 150, 950, 350 } },  .{ 10, 0, .{ 400, 900, 600, 1100 } },
        .{ 10, 0, .{ 50, 200, 950, 300 } },
    };
    const cells = [_]gds.Structure{
        .{ .name = "PAIR", .rects = &rects },
        .{ .name = "TOP", .refs = &.{ .{ .cell = "PAIR" }, .{ .cell = "PAIR", .at = .{ 3000, 0 } } } },
    };
    var bytes: std.ArrayList(u8) = .empty;
    try gds.writeLibrary(arena, &cells, &bytes);
    const head = ".subckt PAIR a g b\nM0 a g b b nmos w=500n l=150n\n.ends\n";
    for ([_][]const u8{ "X0 n1 g1 n1 PAIR\nX1 n2 g2 n2 PAIR\n", "X0 n1 g1 n1 PAIR\nX1 n2 g2 n3 PAIR\n" }, [_]std.meta.Tag(lvs.Verdict){ .match, .mismatch }) |calls, want| {
        const spice = try std.mem.concat(arena, u8, &.{ head, ".subckt TOP\n", calls, ".ends\n" });
        const b = try extract_test.loadParts(arena, bytes.items, spice, "");
        const flat = try flatVerdict(arena, &b);
        const c = try compareBoth(arena, &b);
        try testing.expectEqual(want, flat.verdict);
        try testing.expectEqual(want, @as(std.meta.Tag(lvs.Verdict), c.verdict));
        try testing.expectEqual(2, c.traced.len);
    }
}

test "a port of the top no label names compares as the flat run does" {
    // Oracle: the flat comparison of the same layout and reference, and
    // the generator, whose reference describes the layout with or without
    // its labels: each label taken off in turn, then all of them, on clean
    // designs and on a planted width. KLayout's verdicts on the same
    // designs: hier_lvs_klayout.zig.
    var matched: u32 = 0;
    var failed: u32 = 0;
    var kept: usize = 0;
    for (0..12) |seed| for ([_]?gen.Planted{ null, .{ .leaf = 0, .what = .width } }) |planted| {
        var drop: usize = 0;
        while (true) : (drop += 1) {
            var arena_state: std.heap.ArenaAllocator = .init(gpa);
            defer arena_state.deinit();
            const arena = arena_state.allocator();
            var d = try gen.generate(arena, .{ .seed = seed, .overlaps = false, .planted = planted });
            const texts = &d.cells[d.cells.len - 1].texts;
            const labels = texts.items.len;
            if (drop > labels) break;
            if (drop == labels) texts.clearRetainingCapacity() else _ = texts.orderedRemove(drop);
            var b = try extract_test.loadParts(arena, try gen.layout(arena, &d), try gen.spice(arena, &d), "");
            b.design = d;
            const flat = try flatVerdict(arena, &b);
            const c = try compareBoth(arena, &b);
            errdefer std.debug.print("seed {d}, label {d} of {d}, planted {}\n", .{ seed, drop, labels, planted != null });
            try testing.expectEqual(flat.verdict, @as(std.meta.Tag(lvs.Verdict), c.verdict));
            if (planted == null) try testing.expectEqual(.match, flat.verdict);
            matched += @intFromBool(flat.verdict == .match);
            failed += @intFromBool(flat.verdict == .mismatch);
            for (c.layout) |lg| kept += lg.cellCount();
        }
    };
    try testing.expect(matched >= 24 and failed >= 12);
    try testing.expect(kept >= 48);
}

test "a port of the top inside a placed cell's series chain stops the merge there, as flat" {
    // Oracle: the flat comparison, and by hand: three resistors in series
    // in one cell, 100, 300 and 300 ohm. Whole, the chain is 700 ohm in any
    // order. A port between the first two leaves 100 and 600, or 300 and
    // 400 with the first two swapped, so the order then shows. A layout
    // label makes the reference's net of its name a port too; a port on
    // one side alone leaves two resistors against one.
    const extra =
        \\layer rp = gds(20, 0)
        \\layer rm = gds(21, 0)
        \\layer rbody = rp and rm
        \\layer rend = rp not rm
        \\connect conductors [rend]
        \\connect via cont [rend, met1]
        \\device resistor rbody model "rr" terminals [rend, rend] sheet 100ohm
        \\lvs topology relaxed
        \\
    ;
    const chain = [_]struct { u16, u16, [4]i32 }{
        .{ 20, 0, .{ 0, 0, 11_000, 1000 } },    .{ 21, 0, .{ 1000, 0, 2000, 1000 } }, .{ 21, 0, .{ 3000, 0, 6000, 1000 } },
        .{ 21, 0, .{ 7000, 0, 10_000, 1000 } }, .{ 8, 0, .{ 2400, 400, 2600, 600 } }, .{ 10, 0, .{ 2300, 300, 2700, 700 } },
    };
    var matched: u32 = 0;
    for ([_][2]u32{ .{ 100, 300 }, .{ 300, 100 } }) |r| for ([_]?[]const u8{ "M", "Q", null }) |label| for ([_]bool{ true, false }) |port| {
        var arena_state: std.heap.ArenaAllocator = .init(gpa);
        defer arena_state.deinit();
        const arena = arena_state.allocator();
        const cells = [_]gds.Structure{
            .{ .name = "RR", .rects = &chain },
            .{
                .name = "TOP",
                .rects = &.{ .{ 11, 0, .{ 2400, 400, 2600, 600 } }, .{ 12, 0, .{ 2300, 300, 2700, 700 } } },
                .texts = if (label) |t| &.{.{ 12, 5, 2500, 500, t }} else &.{},
                .refs = &.{.{ .cell = "RR" }},
            },
        };
        var bytes: std.ArrayList(u8) = .empty;
        try gds.writeLibrary(arena, &cells, &bytes);
        const spice = try std.fmt.allocPrint(arena, ".subckt RR a m b\nR0 a m rr r={d}\nR1 m k rr r={d}\nR2 k b rr r=300\n.ends\n.subckt TOP{s}\nX0 n0 M n1 RR\n.ends\n", .{ r[0], r[1], if (port) " M" else "" });
        const b = try extract_test.loadParts(arena, bytes.items, spice, extra);
        const c = try compareBoth(arena, &b);
        errdefer std.debug.print("first {d} ohm, label {s}, port {}\n", .{ r[0], label orelse "none", port });
        const named = label != null and label.?[0] == 'M';
        const want: std.meta.Tag(lvs.Verdict) = if (named) (if (r[0] == 100) .match else .mismatch) else if (label == null and !port) .match else if (label != null and port and r[0] == 100) .match else .mismatch;
        try testing.expectEqual(want, (try flatVerdict(arena, &b)).verdict);
        try testing.expectEqual(want, @as(std.meta.Tag(lvs.Verdict), c.verdict));
        try testing.expectEqual(2, c.traced.len);
        matched += @intFromBool(want == .match);
    };
    try testing.expectEqual(5, matched);
}

test "lvs equivalence_points: a name pairs a top net one placed cell alone is on, as flat" {
    // Oracle: the flat comparison, and by hand: one cell, 100 ohm from m
    // and 300 ohm from k to one inner net. Which label is on which end the
    // circuit does not say, so labels M and N change ends and still match;
    // under the statement the names pair the nets, and M is then on a
    // different resistor on each side. The reference's nets of those names
    // count whether the top lists them as ports or not.
    const extra =
        \\layer rp = gds(20, 0)
        \\layer rm = gds(21, 0)
        \\layer rbody = rp and rm
        \\layer rend = rp not rm
        \\connect conductors [rend]
        \\connect via cont [rend, met1]
        \\device resistor rbody model "rr" terminals [rend, rend] sheet 100ohm
        \\
    ;
    const strip = [_]struct { u16, u16, [4]i32 }{
        .{ 20, 0, .{ 0, 0, 7000, 1000 } },     .{ 21, 0, .{ 1000, 0, 2000, 1000 } }, .{ 21, 0, .{ 3000, 0, 6000, 1000 } },
        .{ 8, 0, .{ 400, 400, 600, 600 } },    .{ 10, 0, .{ 300, 300, 700, 700 } },  .{ 8, 0, .{ 6400, 400, 6600, 600 } },
        .{ 10, 0, .{ 6300, 300, 6700, 700 } },
    };
    var matched: u32 = 0;
    for ([_]bool{ true, false }) |points| for ([_]bool{ true, false }) |swapped| for ([_][]const u8{ "", " M", " M N" }) |ports| {
        var arena_state: std.heap.ArenaAllocator = .init(gpa);
        defer arena_state.deinit();
        const arena = arena_state.allocator();
        const cells = [_]gds.Structure{
            .{ .name = "RR", .rects = &strip },
            .{
                .name = "TOP",
                .rects = &.{
                    .{ 11, 0, .{ 400, 400, 600, 600 } },   .{ 12, 0, .{ 300, 300, 700, 700 } },
                    .{ 11, 0, .{ 6400, 400, 6600, 600 } }, .{ 12, 0, .{ 6300, 300, 6700, 700 } },
                },
                .texts = &.{ .{ 12, 5, 500, 500, if (swapped) "N" else "M" }, .{ 12, 5, 6500, 500, if (swapped) "M" else "N" } },
                .refs = &.{.{ .cell = "RR" }},
            },
        };
        var bytes: std.ArrayList(u8) = .empty;
        try gds.writeLibrary(arena, &cells, &bytes);
        const spice = try std.fmt.allocPrint(arena, ".subckt RR m k\nR0 m a rr r=100\nR1 a k rr r=300\n.ends\n.subckt TOP{s}\nX0 M N RR\n.ends\n", .{ports});
        const b = try extract_test.loadParts(arena, bytes.items, spice, if (points) extra ++ "lvs equivalence_points\n" else extra);
        const c = try compareBoth(arena, &b);
        errdefer std.debug.print("points {}, swapped {}, ports `{s}`\n", .{ points, swapped, ports });
        const want: std.meta.Tag(lvs.Verdict) = if (points and swapped) .mismatch else .match;
        try testing.expectEqual(want, (try flatVerdict(arena, &b)).verdict);
        try testing.expectEqual(want, @as(std.meta.Tag(lvs.Verdict), c.verdict));
        try testing.expectEqual(2, c.traced.len);
        matched += @intFromBool(want == .match);
    };
    try testing.expectEqual(9, matched);
}

test "the report lists every pair parents first, the planted leaf failing, and says why a run compared flat" {
    // Oracle: the generator, which planted a width error in LEAF0 alone
    // and places it under every middle, and the deck: a statement the
    // cell-by-cell comparison cannot honour sends the run flat, and the
    // header names it.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const spec: gen.Spec = .{ .seed = 0, .overlaps = false, .planted = .{ .leaf = 0, .what = .width } };
    const header: gpurify.@"export".lvs_report.Header = .{ .layout = "chip.gds", .reference = "chip.spice" };
    const b = try extract_test.loadBoth(arena, spec, "lvs hierarchical\n");
    var out: gpurify.Outputs = .{};
    _ = try gpurify.runChecks(gpa, arena, &b.loaded, &b.flat, .{ .checks = .{ .lvs = true }, .lvs_report = true }, &out);
    var text: std.Io.Writer.Allocating = .init(arena);
    try gpurify.@"export".lvs_report.writeText(&text.writer, header, &out.lvs_report.?, &b.loaded.strings);
    const t = text.written();
    try testing.expect(std.mem.indexOf(u8, t, "layout: chip.gds (compared cell by cell)\n") != null);
    const at_top = std.mem.indexOf(u8, t, "  TOP = TOP: match, holds a failing cell").?;
    const at_leaf = std.mem.indexOf(u8, t, "  LEAF0 = LEAF0: mismatch;").?;
    try testing.expect(at_top < at_leaf);
    try testing.expect(std.mem.indexOf(u8, t[at_leaf..], "    lvs.parameter_mismatch: reference M0, w:") != null);
    try testing.expect(std.mem.indexOf(u8, t, "LEAF1 = LEAF1: match;") != null);
    var json: std.Io.Writer.Allocating = .init(arena);
    try gpurify.@"export".lvs_report.writeJson(&json.writer, header, &out.lvs_report.?, &b.loaded.strings);
    try testing.expect(std.mem.indexOf(u8, json.written(), "\"cell_pairs\":[{\"layout\":\"TOP\"") != null);

    const f = try extract_test.loadBoth(arena, spec, "lvs hierarchical\nlvs ports_by_name\n");
    var flat_out: gpurify.Outputs = .{};
    _ = try gpurify.runChecks(gpa, arena, &f.loaded, &f.flat, .{ .checks = .{ .lvs = true }, .lvs_report = true }, &flat_out);
    try testing.expect(flat_out.lvs_cells == null);
    var flat_text: std.Io.Writer.Allocating = .init(arena);
    try gpurify.@"export".lvs_report.writeText(&flat_text.writer, header, &flat_out.lvs_report.?, &f.loaded.strings);
    try testing.expect(std.mem.indexOf(u8, flat_text.written(), "layout: chip.gds (compared flat: `lvs ports_by_name`") != null);
    try testing.expect(std.mem.indexOf(u8, flat_text.written(), "cell pairs") == null);
}

test "lvs flatten_small compares inside its parents exactly the cells under the threshold, with the flat verdict" {
    // Oracle: the generator's own hierarchy, counted independently of the
    // reference reader: a cell's flat transistors are its own plus its
    // children's, element by element. Under `lvs flatten_small n` the
    // compared pairs are, by name, the top and every cell of at least n
    // flat transistors (no overlapping implants, so nothing else is
    // inlined); the verdict is the flat comparison's with and without
    // the switch, clean and with a flavour error planted in LEAF0.
    var thresholds: u32 = 0;
    for (0..4) |seed| for ([_]bool{ false, true }) |planted| {
        var arena_state: std.heap.ArenaAllocator = .init(gpa);
        defer arena_state.deinit();
        const arena = arena_state.allocator();
        const spec: gen.Spec = .{ .seed = seed, .overlaps = false, .planted = if (planted) .{ .leaf = 0, .what = .flavour } else null };
        const d = try gen.generate(arena, spec);
        const flat_count = try arena.alloc(u64, d.cells.len);
        for (d.cells, flat_count) |*c, *n| {
            n.* = c.devs.items.len;
            for (c.elem_child.items) |child| n.* += flat_count[child];
        }
        var cuts: std.ArrayList(u64) = .empty;
        try cuts.append(arena, 0);
        for (flat_count) |n| for ([_]u64{ n, n + 1 }) |cut| {
            if (std.mem.indexOfScalar(u64, cuts.items, cut) == null) try cuts.append(arena, cut);
        };
        const base = try extract_test.loadBoth(arena, spec, "");
        const flat = try flatVerdict(arena, &base);
        for (cuts.items) |cut| {
            const extra = if (cut == 0) "" else try std.fmt.allocPrint(arena, "lvs flatten_small {d}\n", .{cut});
            const b = try extract_test.loadBoth(arena, spec, extra);
            const c = try compareBoth(arena, &b);
            try testing.expectEqual(flat.verdict, @as(std.meta.Tag(lvs.Verdict), c.verdict));
            var want: std.ArrayList([]const u8) = .empty;
            for (d.cells, flat_count, 0..) |*cell, n, i| {
                if (i == d.cells.len - 1 or n >= cut) try want.append(arena, cell.name);
            }
            const got = try comparedNames(arena, &b, &c);
            std.mem.sort([]const u8, want.items, {}, lessName);
            try testing.expectEqualDeep(@as([]const []const u8, want.items), got);
            thresholds += 1;
        }
    };
    try testing.expect(thresholds >= 32);
}

test "nested arrays whose flat expansion passes 2^28 transistors compare cell by cell in bounded memory" {
    // Oracle: arithmetic on the drawing, and the flat reader. A bit of two
    // transistors placed 2 x 2 in L1, L1 2 x 2 in L2, and so on to L14:
    // 2 * 4^14 = 2^29 transistors, which flattening the reference refuses.
    // Cell by cell, each of the 15 pairs is compared once, the bit's 2
    // transistors against its subcircuit's, every other pair 4 placements
    // kept whole, and the run stays under 64 MiB.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const levels = nested_levels;
    const nested = try nestedArrays(arena);
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "t.gds", .data = nested.gds });

    var strings: geom.StrTable = .empty;
    var ddiag: ingest.deck.Diag = .{};
    const deck = try ingest.deck.parseDeck(arena, arena, gen.deck, try .init(1000), &strings, &ddiag);
    var ndiag: ingest.netlist.Diagnostic = .{};
    const netlist = try ingest.netlist.readSpice(arena, nested.spice, &strings, &deck.devices, &ndiag);
    const top: ingest.netlist.SubcktId = for (netlist.subckt_name.items, 0..) |n, i| {
        if (std.mem.eql(u8, strings.resolve(n), "L14")) break @fromBackingInt(@as(u32, @intCast(i)));
    } else unreachable;
    try testing.expectError(error.TooLarge, ingest.netlist.flattenTopWith(arena, &netlist, top, &.{}, &strings, &ndiag));

    var gdiag: ingest.gds.Diagnostic = .{};
    const lib = try ingest.gds.readFile(arena, arena, testing.io, tmp.dir, "t.gds", .refuse, &strings, &gdiag);
    var hs: geom.hier.HierStore = .empty;
    try ingest.layout.hierarchyInto(arena, &lib, &deck.layers, .reject, &hs, &gdiag);
    var ext: hier_lvs.Extraction = undefined;
    var hdiag: hier_lvs.Diagnostic = .{};
    try hier_lvs.extractInto(arena, &hs, &lib, hs.roots.items[0], &deck, &strings, &.{}, &ext, &hdiag);
    var c: hier_lvs.Compared = .{};
    try hier_lvs.compareInto(arena, .{
        .work = &ext.work,
        .circuits = ext.circuits,
        .order = ext.order,
        .layout_top = ext.top,
        .cell_name = lib.cells.items(.name),
        .netlist = &netlist,
        .reference_top = top,
        .controls = &deck.lvs,
        .options = .{ .params = gpurify.paramNames(&strings), .param_tolerance = deck.lvs.default_tolerance.? },
        .strings = &strings,
        .grid = try lib.grid(&gdiag),
    }, &c);

    try testing.expectEqual(.match, @as(std.meta.Tag(lvs.Verdict), c.verdict));
    try testing.expectEqual(levels + 1, c.traced.len);
    var transistors: u64 = 0;
    for (c.layout, c.reference, 0..) |lg, rg, row| {
        try testing.expectEqual(.match, @as(std.meta.Tag(lvs.Verdict), c.traced[row].verdict));
        const leaf = row == levels;
        try testing.expectEqual(@as(u32, if (leaf) 0 else 4), lg.cellCount());
        try testing.expectEqual(@as(u32, if (leaf) 2 else 0), lg.own);
        try testing.expectEqual(lg.own, rg.own);
        transistors += lg.own * try placementsOf(arena, &c, @intCast(row));
    }
    try testing.expectEqual(@as(u64, 1) << 29, transistors);
    try testing.expect(arena_state.queryCapacity() < 64 << 20);
}

const Flat = struct { verdict: std.meta.Tag(lvs.Verdict), params: u64 };

/// The flat run's verdict and parameter mismatches.
fn flatVerdict(arena: Allocator, b: *const Both) !Flat {
    var out: gpurify.Outputs = .{};
    _ = try gpurify.runChecks(gpa, arena, &b.loaded, &b.flat, .{ .checks = .{ .lvs = true } }, &out);
    const t = out.lvs.?;
    var params: u64 = 0;
    for (t.found.items) |d| if (d == .parameter_mismatch) {
        params += t.layoutRowsOf(d.parameter_mismatch.layout_device).len;
    };
    return .{ .verdict = t.verdict, .params = params };
}

/// Per generator cell, whether it is `leaf` or places it at any depth.
fn holdersOf(arena: Allocator, d: *const gen.Design, leaf: u32) ![]bool {
    const holds = try arena.alloc(bool, d.cells.len);
    @memset(holds, false);
    holds[leaf] = true;
    // Children come first, so one pass sees every child before its parent.
    for (d.cells, holds) |c, *h| for (c.elem_child.items) |child| {
        h.* = h.* or holds[child];
    };
    return holds;
}

/// The generator's index of layout cell `cell`, by name.
fn cellIndex(b: *const Both, cell: @import("geom").hier.CellId) usize {
    const name = b.loaded.strings.resolve(b.loaded.library.?.cells.items(.name)[@backingInt(cell)]);
    for (b.design.cells, 0..) |c, k| if (std.mem.eql(u8, c.name, name)) return k;
    unreachable;
}

/// How many times row `row`'s graph is placed in the flat layout: once
/// for the top, else each kept placement of its pair, by its parent row's.
fn placementsOf(arena: Allocator, c: *const hier_lvs.Compared, row: u32) !u64 {
    const times = try arena.alloc(u64, c.traced.len);
    @memset(times, 0);
    times[0] = 1;
    for (c.layout, 0..) |lg, r| for (lg.cell_pair.items) |q| {
        times[c.rowOf(q)] += times[r];
    };
    return times[row];
}

/// The layout cell names of `c`'s compared pairs, sorted.
fn comparedNames(arena: Allocator, b: *const Both, c: *const hier_lvs.Compared) ![]const []const u8 {
    const names = b.loaded.library.?.cells.items(.name);
    var out: std.ArrayList([]const u8) = .empty;
    for (c.pairs.layout.items, 0..) |id, p| {
        if (c.rowOf(@intCast(p)) != std.math.maxInt(u32)) try out.append(arena, b.loaded.strings.resolve(names[@backingInt(id)]));
    }
    std.mem.sort([]const u8, out.items, {}, lessName);
    return out.items;
}

fn lessName(_: void, x: []const u8, y: []const u8) bool {
    return std.mem.order(u8, x, y) == .lt;
}
