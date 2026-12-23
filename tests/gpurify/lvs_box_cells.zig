//! Black boxes by cell, their unlabelled pins, the side each is declared
//! on, and swappable cell pins (report ids L29, L26; catalog LVS-033,
//! LVS-030), as fixtures and as a metamorphic relation: compared with every
//! box opened, a design has the verdict and the pairing it has boxed, its
//! boxes' contents compared on their own.
//!
//! Contents:
//! - `pub fn fixturesInto(arena: Allocator, out: *std.ArrayList(Fixture)) !void`
//! - tests: the fixtures, the refusals, swappable pins cell by cell, black
//!   boxes under `lvs hierarchical`, a device two boxes draw, the opened-box
//!   relation

const std = @import("std");
const Allocator = std.mem.Allocator;
const testing = std.testing;
const gpurify = @import("gpurify");
const lvs_result = gpurify.lvs_result;
const harness = @import("harness.zig");
const Fixture = harness.Fixture;
const Layout = harness.Layout;
const circuit = @import("lvs_circuit.zig");
const Dev = circuit.Dev;
const Circuit = circuit.Circuit;
const boxes = @import("lvs_boxes.zig");
const lf = @import("lvs_fixture.zig");
const gpa = testing.allocator;
const io = testing.io;

/// The circuits the fixtures draw and write.
const Design = struct {
    top: Circuit,
    /// `top` with the `pmos` the parent draws inside the box (`gapLayout`).
    top_gap: Circuit,
    drawn: Circuit,
    written: Circuit,
    q_open: Circuit,
    pq_open: Circuit,
    numbered: Circuit,

    fn init(arena: Allocator) !Design {
        const top_devs = [_]Dev{ Dev.mos(.n, 3, 0, 1), Dev.mos(.p, 3, 1, 2) };
        const nmos = [_]Dev{Dev.mos(.n, 0, 1, 2)};
        const pqr = [3][]const u8{ "P", "Q", "R" };
        return .{
            .top = try Circuit.init(arena, 4, &top_devs),
            .top_gap = try Circuit.init(arena, 4, &(top_devs ++ [_]Dev{parent_dev})),
            .drawn = try cellOf(arena, pqr, .{ true, true, true }, &nmos),
            .written = try cellOf(arena, pqr, .{ true, true, true }, &.{Dev.mos(.p, 1, 0, 1)}),
            .q_open = try cellOf(arena, pqr, .{ true, false, true }, &nmos),
            .pq_open = try cellOf(arena, pqr, .{ false, false, true }, &nmos),
            .numbered = try cellOf(arena, .{ "1", "2", "3" }, .{ true, true, true }, &nmos),
        };
    }
};

/// The parent's device inside the box's extent, on n0..n2.
const parent_dev = Dev.mos(.p, 2, 0, 1);

/// Each fixture's verdict derived by hand from the definitions
/// (docs/src/reference/deck/lvs-controls.md, Black boxes and Swappable
/// pins). `TOP` is an `nmos` and a `pmos` on n0..n3; `BLK` an `nmos` on
/// its pins `P`, `Q`, `R`, placed so they land on n0, n1, n2.
pub fn fixturesInto(arena: Allocator, out: *std.ArrayList(Fixture)) !void {
    const d = try Design.init(arena);
    const one: []const []const usize = &.{&.{ 0, 1, 2 }};
    const pq: []const []const usize = &.{&.{ 1, 0, 2 }};
    const boxed = "lvs blackbox \"BLK\"\n";
    const cases = [_]struct { []const u8, []const u8, Layout, []const u8, bool }{
        // Membership by cell: a `pmos` the parent draws inside the box's
        // extent is the parent's, compared, never left out with the box.
        .{ "parent_device_in_box_extent", boxed, try gapLayout(arena, &d), try boxes.boxedSpice(arena, &d.top_gap, "BLK", &d.written, one), true },
        .{ "parent_device_unwritten", boxed, try gapLayout(arena, &d), try boxes.boxedSpice(arena, &d.top, "BLK", &d.written, one), false },
        // An unlabelled pin: `Q` crosses the box's edge with no label, and
        // `Q` is the one port no label names.
        .{ "unlabelled_pin", boxed, try boxes.boxedLayout(arena, &d.top, "BLK", &d.q_open, 1, false), try boxes.boxedSpice(arena, &d.top, "BLK", &d.written, one), true },
        .{ "unlabelled_pin_elsewhere", boxed, try boxes.boxedLayout(arena, &d.top, "BLK", &d.q_open, 1, false), try boxes.boxedSpice(arena, &d.top, "BLK", &d.written, &.{&.{ 0, 3, 2 }}), false },
        // Two unlabelled pins pair with two free ports only as a swappable
        // class, in either order.
        .{ "unlabelled_swappable_pair", boxed ++ "lvs swappable \"BLK\" P Q\n", try boxes.boxedLayout(arena, &d.top, "BLK", &d.pq_open, 1, false), try boxes.boxedSpice(arena, &d.top, "BLK", &d.written, pq), true },
        // Each side's declaration boxes its own netlist only.
        .{ "side_both", "lvs blackbox \"BLK\" both\n", try boxes.boxedLayout(arena, &d.top, "BLK", &d.drawn, 1, false), try boxes.boxedSpice(arena, &d.top, "BLK", &d.written, one), true },
        .{ "side_layout_only", "lvs blackbox \"BLK\" layout\n", try boxes.boxedLayout(arena, &d.top, "BLK", &d.drawn, 1, false), try boxes.boxedSpice(arena, &d.top, "BLK", &d.written, one), false },
        .{ "side_reference_only", "lvs blackbox \"BLK\" reference\n", try boxes.boxedLayout(arena, &d.top, "BLK", &d.drawn, 1, false), try boxes.boxedSpice(arena, &d.top, "BLK", &d.written, one), false },
        // A call of a subcircuit the reference never defines, declared a
        // black box: its pins numbered `1`.., as the layout's labels name them.
        .{ "placeholder", boxed, try boxes.boxedLayout(arena, &d.top, "BLK", &d.numbered, 1, false), try placeholderSpice(arena, &d.top, &.{ 0, 1, 2 }), true },
        .{ "placeholder_miswired", boxed, try boxes.boxedLayout(arena, &d.top, "BLK", &d.numbered, 1, false), try placeholderSpice(arena, &d.top, &.{ 1, 0, 2 }), false },
        // Swappable pins: a swapped pair of the class matches, another pair
        // does not, a class of three takes any order.
        .{ "swappable_pins_swapped", boxed ++ "lvs swappable \"BLK\" P Q\n", try boxes.boxedLayout(arena, &d.top, "BLK", &d.drawn, 1, false), try boxes.boxedSpice(arena, &d.top, "BLK", &d.written, pq), true },
        .{ "swappable_other_pair", boxed ++ "lvs swappable \"BLK\" Q R\n", try boxes.boxedLayout(arena, &d.top, "BLK", &d.drawn, 1, false), try boxes.boxedSpice(arena, &d.top, "BLK", &d.written, pq), false },
        .{ "swappable_three", boxed ++ "lvs swappable \"BLK\" R P Q\n", try boxes.boxedLayout(arena, &d.top, "BLK", &d.drawn, 1, false), try boxes.boxedSpice(arena, &d.top, "BLK", &d.written, &.{&.{ 2, 0, 1 }}), true },
    };
    for (cases) |case| try out.append(arena, try fixture(arena, case[0], case[1], case[2], case[3], case[4]));

    // More pins than a byte holds: 300, each its own net.
    const wide = try widePins(arena, 300);
    try out.append(arena, try fixture(arena, "wide_box_300_pins", boxed, wide[0], wide[1], true));
}

// ---- private ----

/// A cell's circuit: `devs` on three nets named `names`, labelled where
/// `labelled` says; every one a port of the reference.
fn cellOf(arena: Allocator, names: [3][]const u8, labelled: [3]bool, devs: []const Dev) !Circuit {
    return .{ .devs = try arena.dupe(Dev, devs), .names = try arena.dupe([]const u8, &names), .ports = try arena.dupe(bool, &labelled) };
}

/// `boxedLayout` of `d.drawn`, the parent drawing `parent_dev` in the gap
/// right of the box's device, under the box's tracks, inside its extent.
fn gapLayout(arena: Allocator, d: *const Design) !Layout {
    var layout = try boxes.boxedLayout(arena, &d.top, "BLK", &d.drawn, 1, false);
    // The box spans x -1000..3000 of its frame, its device 0..1350.
    try circuit.drawMos(arena, &layout, circuit.column(d.top.devs.len) + 2000 + 1700, &parent_dev);
    return layout;
}

/// `TOP` calling `BLK` on `on`, `BLK` defined nowhere.
fn placeholderSpice(arena: Allocator, top: *const Circuit, on: []const usize) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    const order = try arena.alloc(usize, top.devs.len);
    for (order, 0..) |*o, i| o.* = i;
    try circuit.subcktInto(arena, &out, "TOP", top, order);
    try out.appendSlice(arena, "X0");
    for (on) |n| try out.print(arena, " {s}", .{top.names[n]});
    try out.appendSlice(arena, " BLK\n.ends\n");
    return out.items;
}

/// A box of `count` pins and no device, each pin its own net of `TOP`, as
/// a layout and its reference.
fn widePins(arena: Allocator, count: usize) !struct { Layout, []const u8 } {
    const top = try Circuit.init(arena, count, &.{ Dev.mos(.n, 3, 0, 1), Dev.mos(.p, 3, 1, 2) });
    var inner = try Circuit.init(arena, count, &.{});
    for (inner.names, 0..) |*n, k| n.* = try std.fmt.allocPrint(arena, "p{d}", .{k});
    const on = try arena.alloc(usize, count);
    for (on, 0..) |*n, k| n.* = k;
    return .{ try boxes.boxedLayout(arena, &top, "BLK", &inner, 1, false), try boxes.boxedSpice(arena, &top, "BLK", &inner, &.{on}) };
}

fn fixture(arena: Allocator, name: []const u8, controls: []const u8, layout: Layout, reference: []const u8, matches: bool) !Fixture {
    var f: Fixture = .init(try std.fmt.allocPrint(arena, "lvs/blackbox/{s}", .{name}), &.{ "LVS-033", "LVS-030" }, try std.mem.concat(arena, u8, &.{ circuit.full_deck, controls }), lf.lvs);
    f.layout = layout;
    f.reference = reference;
    try f.claim(arena, .{ .lvs = matches });
    return f;
}

// ---- tests ----

/// One run of LVS with its report, as the CLI's `--lvs-report` asks.
fn runReport(arena: Allocator, deck: []const u8, layout: *const Layout, reference: []const u8) !gpurify.Run {
    return runAsked(arena, deck, layout, reference, false);
}

/// `runReport`, the layout read by cell when `by_cell`
/// (`Inputs.lvs_by_cell`).
fn runAsked(arena: Allocator, deck: []const u8, layout: *const Layout, reference: []const u8, by_cell: bool) !gpurify.Run {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "fixture.deck", .data = deck });
    try tmp.dir.writeFile(io, .{ .sub_path = "fixture.gds", .data = try harness.written(arena, deck, layout) });
    try tmp.dir.writeFile(io, .{ .sub_path = "ref.spice", .data = reference });
    const inputs: gpurify.Inputs = .{ .layout = "fixture.gds", .deck = "fixture.deck", .reference = &.{"ref.spice"}, .lvs_by_cell = by_cell };
    var diag: gpurify.RunDiagnostic = .{};
    return gpurify.run(gpa, arena, io, tmp.dir, inputs, .{ .checks = .{ .lvs = true }, .lvs_report = true }, &.{}, &diag);
}

fn matched(run: *const gpurify.Run) bool {
    return if (run.outputs.lvs) |t| t.verdict == .match else false;
}

/// The refusal of `run`'s LVS stage, or a test failure.
fn refusalOf(run: *const gpurify.Run) ![]const u8 {
    return switch (run.summary.lvs) {
        .refused => |why| why,
        else => error.TestExpectedRefusal,
    };
}

/// Per extracted device (by `DeviceId`) the reference device its run
/// paired it with, by name, or null; per extracted net the same by net
/// name. Rows a box left out are null.
fn pairingOf(arena: Allocator, run: *const gpurify.Run) !struct { []const ?[]const u8, []const ?[]const u8 } {
    const r = &run.outputs.lvs_report.?;
    const p = &r.pairs;
    const devices = try arena.alloc(?[]const u8, p.layout_device_mate.len);
    for (devices, p.layout_device_mate, p.layout_device_status) |*d, mate, status| {
        d.* = if (status == .left_out or mate == lvs_result.pairs.none) null else r.reference_device_name[mate];
    }
    const nets = try arena.alloc(?[]const u8, p.layout_net_mate.len);
    for (nets, p.layout_net_mate, p.layout_net_status) |*n, mate, status| {
        const name = if (status == .left_out or mate == lvs_result.pairs.none) null else r.reference_graph.net_name.items[mate];
        n.* = if (name) |s| run.loaded.strings.resolve(s) else null;
    }
    return .{ devices, nets };
}

fn expectSameNames(boxed: []const ?[]const u8, opened: []const ?[]const u8) !void {
    try testing.expectEqual(boxed.len, opened.len);
    for (boxed, opened) |b, o| if (b) |name| try testing.expectEqualStrings(name, o orelse return error.TestUnpairedWhenOpened);
}

test "every black box by cell and swappable pin fixture holds" {
    // Oracle: hand-derived verdicts (the comments in `fixturesInto`) from
    // `lvs blackbox` and `lvs swappable` in
    // docs/src/reference/deck/lvs-controls.md and Netgen's black-box rule
    // (pins by name, contents ignored; an undefined cell a placeholder of
    // numbered pins, as Netgen 1.5 logs it).
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var fixtures: std.ArrayList(Fixture) = .empty;
    try fixturesInto(arena.allocator(), &fixtures);
    try harness.checkAll(fixtures.items);
}

test "ambiguous unlabelled pins, a swappable pin no port has and an undeclared undefined cell are refused by name" {
    // Oracle: construct-from-answer: each input is built to hold exactly
    // the defect named, and the refusal must name the cell (and pin).
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const d = try Design.init(arena);
    const one: []const []const usize = &.{&.{ 0, 1, 2 }};
    const deck = circuit.full_deck ++ "lvs blackbox \"BLK\"\n";
    const two_open = try runReport(arena, deck, &try boxes.boxedLayout(arena, &d.top, "BLK", &d.pq_open, 1, false), try boxes.boxedSpice(arena, &d.top, "BLK", &d.written, one));
    const ambiguous = try refusalOf(&two_open);
    try testing.expect(std.mem.indexOf(u8, ambiguous, "black box BLK has unlabelled pins") != null);
    const unknown = try runReport(arena, deck ++ "lvs swappable \"BLK\" P Z\n", &try boxes.boxedLayout(arena, &d.top, "BLK", &d.drawn, 1, false), try boxes.boxedSpice(arena, &d.top, "BLK", &d.written, one));
    try testing.expectEqualStrings("lvs swappable names pin Z, which is no port of BLK", try refusalOf(&unknown));
    const layout_only = circuit.full_deck ++ "lvs blackbox \"BLK\" layout\n";
    try testing.expectError(error.UndefinedSubckt, runReport(arena, layout_only, &try boxes.boxedLayout(arena, &d.top, "BLK", &d.numbered, 1, false), try placeholderSpice(arena, &d.top, &.{ 0, 1, 2 })));
}

test "swappable pins of a cell compared cell by cell" {
    // Oracle: hand-derived: `BLK`'s `Q` and `R` are its `nmos`'s source and
    // drain, so the cell compared alone matches either way round; its
    // parent wires them crossed, which matches only when `lvs swappable`
    // makes `Q R` one class, and crossing `P Q` instead never does.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const d = try Design.init(arena);
    const layout = try boxes.boxedLayout(arena, &d.top, "BLK", &d.drawn, 1, false);
    const hier = circuit.full_deck ++ "lvs hierarchical\n";
    const cases = [_]struct { []const u8, []const usize, bool }{
        .{ "", &.{ 0, 1, 2 }, true },
        .{ "", &.{ 0, 2, 1 }, false },
        .{ "lvs swappable \"BLK\" Q R\n", &.{ 0, 2, 1 }, true },
        .{ "lvs swappable \"BLK\" Q R\n", &.{ 1, 0, 2 }, false },
    };
    for (cases) |case| {
        const run = try runReport(arena, try std.mem.concat(arena, u8, &.{ hier, case[0] }), &layout, try boxes.boxedSpice(arena, &d.top, "BLK", &d.drawn, &.{case[1]}));
        try testing.expect(run.outputs.lvs_flat_because == null and run.outputs.lvs_cells != null);
        try testing.expectEqual(case[2], matched(&run));
    }
}

test "under lvs hierarchical a black box compares flat, says why, and keeps the flat verdict" {
    // Oracle: the deck language's spec (docs/src/reference/deck/
    // lvs-controls.md, `lvs hierarchical`): `lvs blackbox` reads across
    // cells, so the comparison is flat and names the statement; its
    // verdict is then the flat deck's, held here against the run without
    // `lvs hierarchical` on a matching and a miswired reference. Asked by
    // cell, load reads flat for the same named reason.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const d = try Design.init(arena);
    const layout = try boxes.boxedLayout(arena, &d.top, "BLK", &d.drawn, 1, false);
    const boxed = circuit.full_deck ++ "lvs blackbox \"BLK\"\n";
    const ons = [_][]const usize{ &.{ 0, 1, 2 }, &.{ 1, 0, 2 } };
    for (ons) |on| {
        const reference = try boxes.boxedSpice(arena, &d.top, "BLK", &d.written, &.{on});
        const flat = try runReport(arena, boxed, &layout, reference);
        for ([_]bool{ false, true }) |by_cell| {
            const hier = try runAsked(arena, boxed ++ "lvs hierarchical\n", &layout, reference, by_cell);
            try testing.expectEqual(matched(&flat), matched(&hier));
            try testing.expect(hier.outputs.lvs_cells == null);
            try testing.expect(std.mem.indexOf(u8, hier.outputs.lvs_flat_because.?, "`lvs blackbox`") != null);
            if (by_cell) try testing.expect(std.mem.indexOf(u8, hier.loaded.by_cell_because.?, "`lvs blackbox`") != null);
        }
    }
}

test "a device two black boxes draw together is neither's, flat and asked by cell" {
    // Oracle: hand-worked from the membership rule
    // (docs/src/reference/deck/lvs-controls.md, Black boxes: a device is a
    // placement's when every drawn shape on a layer its marker derives
    // from that shares area with the marker was drawn under that one
    // placement). An `nmos` whose `diff`, `nsdm` and left half of `poly`
    // `BLKA` draws and whose right half of `poly` `BLKB` draws has shapes
    // under two placements, so it is neither's: the parent's, compared as
    // an ordinary device against the reference's `M` card, which matches.
    // Each box's one pin is the gate net crossing its edge unlabelled,
    // paired with its one port. Read by cell, `lvs blackbox` loads flat for
    // the same comparison.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const top = try Circuit.init(arena, 3, &.{Dev.mos(.n, 0, 1, 2)});
    const drawn = try circuit.draw(arena, &top);
    var layout: Layout = .{ .labels = drawn.labels };
    var a: Layout = .{};
    var b: Layout = .{};
    for (drawn.shapes.items) |sh| {
        const box = std.mem.eql(u8, sh.layer, "diff") or std.mem.eql(u8, sh.layer, "nsdm");
        if (std.mem.eql(u8, sh.layer, "poly")) {
            // The gate's poly, split across its channel at x = mid.
            const lo = sh.points[0];
            const hi = sh.points[2];
            const mid = @divTrunc(lo[0] + hi[0], 2);
            try a.rect(arena, "poly", lo[0], lo[1], mid, hi[1]);
            try b.rect(arena, "poly", mid, lo[1], hi[0], hi[1]);
        } else try (if (box) &a else &layout).shapes.append(arena, sh);
    }
    try testing.expectEqual(3, a.shapes.items.len);
    try layout.cell(arena, "BLKA", a);
    try layout.cell(arena, "BLKB", b);
    try layout.place(arena, "BLKA", .identity, 0, 0);
    try layout.place(arena, "BLKB", .identity, 0, 0);
    const calls = "XA n0 BLKA\nXB n0 BLKB\n.ends\n.subckt BLKA G\n.ends\n.subckt BLKB G\n.ends\n";
    const reference = try circuit.edited(arena, try circuit.spice(arena, &top), ".ends\n", calls);
    const deck = circuit.full_deck ++ "lvs blackbox \"BLK*\"\n";
    for ([_]bool{ false, true }) |by_cell| {
        const run = try runAsked(arena, if (by_cell) deck ++ "lvs hierarchical\n" else deck, &layout, reference, by_cell);
        try testing.expect(matched(&run));
        try testing.expectEqual(2, run.loaded.provenance.blackBoxCount());
        if (by_cell) try testing.expect(std.mem.indexOf(u8, run.loaded.by_cell_because.?, "`lvs blackbox`") != null);
    }
}

test "opening every box keeps the verdict and the pairing" {
    // Oracle: metamorphic. A black box stands for its contents: the design
    // compared with every box opened matches exactly when it matches boxed
    // and each box's contents match on their own, and a match pairs every
    // device and net the boxed comparison kept with the same reference
    // device and net as the opened one.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const d = try Design.init(arena);
    const one: []const []const usize = &.{&.{ 0, 1, 2 }};
    const designs = [_]struct { Layout, *const Circuit, *const Circuit, []const []const usize }{
        .{ try boxes.boxedLayout(arena, &d.top, "BLK", &d.drawn, 1, false), &d.top, &d.drawn, one },
        .{ try gapLayout(arena, &d), &d.top_gap, &d.drawn, one },
        .{ try boxes.boxedLayout(arena, &d.top, "BLK", &d.q_open, 1, false), &d.top, &d.drawn, one },
        .{ try boxes.boxedLayout(arena, &d.top, "BLK", &d.drawn, 1, false), &d.top, &d.written, one },
        .{ try boxes.boxedLayout(arena, &d.top, "BLK", &d.drawn, 1, false), &d.top, &d.drawn, &.{&.{ 1, 0, 2 }} },
        .{ try boxes.boxedLayout(arena, &d.top, "BLK", &d.drawn, 2, false), &d.top, &d.drawn, &.{ &.{ 0, 1, 2 }, &.{ 0, 1, 2 } } },
    };
    // Every box draws `d.drawn`'s device, labelled or not.
    const box_alone = try circuit.draw(arena, &d.drawn);
    for (designs) |design| {
        const contents = try runReport(arena, circuit.full_deck, &box_alone, try circuit.spice(arena, design[2]));
        const reference = try boxes.boxedSpice(arena, design[1], "BLK", design[2], design[3]);
        const boxed = try runReport(arena, circuit.full_deck ++ "lvs blackbox \"BLK\"\n", &design[0], reference);
        const opened = try runReport(arena, circuit.full_deck, &design[0], reference);
        try testing.expectEqual(matched(&boxed) and matched(&contents), matched(&opened));
        if (!matched(&opened)) continue;
        const ours = try pairingOf(arena, &boxed);
        const theirs = try pairingOf(arena, &opened);
        try expectSameNames(ours[0], theirs[0]);
        try expectSameNames(ours[1], theirs[1]);
    }
}

test "a black box pin whose label lies on no shape is named with its box" {
    // Oracle: by hand, and the box drawn with no `Q` text at all (the
    // `unlabelled_pin` fixture, a match): the stray `Q` of BLK leaves that
    // verdict alone, and its row names the pin, the box and the place, the
    // text's own point in BLK moved to the placement.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const d = try Design.init(arena);
    const boxed = circuit.full_deck ++ "lvs blackbox \"BLK\"\n";
    const reference = try boxes.boxedSpice(arena, &d.top, "BLK", &d.written, &.{&.{ 0, 1, 2 }});
    var layout = try boxes.boxedLayout(arena, &d.top, "BLK", &d.q_open, 1, false);
    const without = try runReport(arena, boxed, &layout, reference);
    try layout.cells.items[0].layout.label(arena, "met2_label", 100, 90_000, "Q");
    const run = try runReport(arena, boxed, &layout, reference);
    try testing.expect(matched(&without) and matched(&run));
    try testing.expectEqual(1, run.outputs.lost.len);
    try testing.expectEqualStrings("Q", run.loaded.strings.resolve(run.outputs.lost[0].name));
    try testing.expect(std.mem.startsWith(u8, run.outputs.lost[0].why, "a pin of black box BLK: its label at ("));
    const v = &run.outputs.violations;
    var rows: u32 = 0;
    for (0..v.len()) |row| {
        const got = v.get(@intCast(row));
        if (!std.mem.eql(u8, run.loaded.strings.resolve(got.rule), "lvs.unplaced_label")) continue;
        rows += 1;
        try testing.expect(got.measured.eql(.count(0)));
        try testing.expectEqual(layout.instances.items[0].dx + 100, got.at.x);
        try testing.expectEqual(90_000, got.at.y);
        try testing.expectEqualStrings("BLK", run.loaded.strings.resolve(v.subjectOf(@intCast(row)).?.cell.?));
    }
    try testing.expectEqual(1, rows);
}
