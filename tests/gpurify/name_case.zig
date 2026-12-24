//! `--case insensitive` over every place a run states a net's name: a
//! label, a reference port, a black box's pin, the `lvs` statements and a
//! layer's `.nets(...)`. Each case is one design twice, its names in one
//! case and in two. The relation: without case, the second gives the first's
//! verdict and findings; with case, the default, it does not.

const std = @import("std");
const Allocator = std.mem.Allocator;
const testing = std.testing;
const gpurify = @import("gpurify");
const harness = @import("harness.zig");
const Layout = harness.Layout;
const circuit = @import("lvs_circuit.zig");
const Circuit = circuit.Circuit;
const Dev = circuit.Dev;
const boxes = @import("lvs_boxes.zig");
const gpa = testing.allocator;
const io = testing.io;

/// What one run is given besides the full deck.
/// `deck` in its place where a statement needs another.
const Side = struct { deck: []const u8 = circuit.full_deck, extra: []const u8 = "", layout: Layout, reference: []const u8 };

/// A design with its names in one case (`one`) and in two (`two`). `cells`:
/// read and compared cell by cell.
const Case = struct { name: []const u8, one: Side, two: Side, cells: bool = false };

// ---- private ----

/// The verdict and every finding by rule, place and measure, as sorted
/// text: no name in it, as the two sides spell theirs apart.
fn seen(arena: Allocator, side: *const Side, blind: bool, cells: bool) ![]const u8 {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const deck = try std.mem.concat(arena, u8, &.{ side.deck, side.extra });
    try tmp.dir.writeFile(io, .{ .sub_path = "t.deck", .data = deck });
    try tmp.dir.writeFile(io, .{ .sub_path = "t.gds", .data = try harness.written(arena, deck, &side.layout) });
    try tmp.dir.writeFile(io, .{ .sub_path = "t.spice", .data = side.reference });
    var inputs: gpurify.Inputs = .{ .layout = "t.gds", .deck = "t.deck", .reference = &.{"t.spice"}, .lvs_by_cell = cells };
    if (blind) inputs.netlist.case = .insensitive;
    var diag: gpurify.RunDiagnostic = .{};
    const r = try gpurify.run(gpa, arena, io, tmp.dir, inputs, .{ .checks = .{ .drc = !cells, .lvs = true } }, &.{}, &diag);
    try testing.expectEqual(cells, r.outputs.lvs_cells != null);
    var lines: std.ArrayList([]const u8) = .empty;
    const v = &r.outputs.violations;
    for (0..v.len()) |i| {
        const row = v.get(@intCast(i));
        try lines.append(arena, try std.fmt.allocPrint(arena, "{s} {f} ({d}, {d})", .{ r.loaded.strings.resolve(row.rule), row.measured, row.at.x, row.at.y }));
    }
    std.mem.sortUnstable([]const u8, lines.items, {}, struct {
        fn less(_: void, a: []const u8, b: []const u8) bool {
            return std.mem.lessThan(u8, a, b);
        }
    }.less);
    try lines.append(arena, if (r.outputs.lvs) |t| @tagName(t.verdict) else "refused");
    return std.mem.join(arena, "\n", lines.items);
}

/// `c` drawn with its nets labelled `names`.
fn named(arena: Allocator, c: *const Circuit, names: []const []const u8) !Layout {
    var out = try c.clone(arena);
    @memcpy(out.names[0..names.len], names);
    return circuit.draw(arena, &out);
}

/// Every statement that reads a net's name, on an `nmos` gated by `n0`
/// between `n1` and `n2` unless the case draws more.
fn casesInto(arena: Allocator, out: *std.ArrayList(Case)) !void {
    const c = try Circuit.init(arena, 3, &.{Dev.mos(.n, 0, 1, 2)});
    const drawn = try circuit.draw(arena, &c);
    const spice = try circuit.spice(arena, &c);
    // The gate's and the source's labels traded: a mismatch once names pair.
    const crossed = try named(arena, &c, &.{ "n1", "n0" });

    const Statement = struct { []const u8, []const u8, []const u8, Layout };
    for ([_]Statement{
        .{ "power", "lvs power \"n1\"\n", "lvs power \"N1\"\n", drawn },
        .{ "ground", "lvs ground \"n1\"\n", "lvs ground \"N1\"\n", drawn },
        .{ "supply", "lvs supply \"n1\"\nlayer s = met2.supply_nets()\nrule s.on forbidden(s)\n", "lvs supply \"N1\"\nlayer s = met2.supply_nets()\nrule s.on forbidden(s)\n", drawn },
        .{ "nets", "layer s = met2.nets(\"n1\")\nrule s.on forbidden(s)\n", "layer s = met2.nets(\"N1\")\nrule s.on forbidden(s)\n", drawn },
        .{ "same_nets", "lvs same_nets \"n0\" \"n1\"\n", "lvs same_nets \"N0\" \"N1\"\n", drawn },
        .{ "non_user_name", "lvs equivalence_points\nlvs non_user_name \"n*\"\n", "lvs equivalence_points\nlvs non_user_name \"N*\"\n", crossed },
    }) |s| try out.append(arena, .{ .name = s[0], .one = .{ .extra = s[1], .layout = s[3], .reference = spice }, .two = .{ .extra = s[2], .layout = s[3], .reference = spice } });

    // A label against a reference net.
    const points = "lvs equivalence_points\n";
    try out.append(arena, .{ .name = "equivalence_points", .one = .{ .extra = points, .layout = crossed, .reference = spice }, .two = .{ .extra = points, .layout = try named(arena, &c, &.{ "N1", "N0" }), .reference = spice } });

    // The bulk of an `nmosb`, a global layer named by its own text.
    const bulk = try (try Circuit.init(arena, 4, &.{Dev.mos(.b, 0, 1, 2).bulk(3)})).internal(arena, 3);
    const global = "layer pwell_label = gds(7, 5)\nconnect label pwell_label names pwell\nconnect global pwell\nlvs ports_by_name\n";
    var well = [2]Layout{ try circuit.draw(arena, &bulk), try circuit.draw(arena, &bulk) };
    for (&well, [_][]const u8{ "sub", "SUB" }) |*l, text| try l.label(arena, "pwell_label", -5000, -5000, text);
    const net_only = try std.mem.replaceOwned(u8, arena, circuit.full_deck, "connect conductors [pwell, ", "connect conductors [");
    const with_bulk = ".subckt TOP n0 n1 n2 sub\nM0 n1 n0 n2 sub nmosb w=1u l=150n\n.ends\n";
    try out.append(arena, .{ .name = "global", .one = .{ .deck = net_only, .extra = global, .layout = well[0], .reference = with_bulk }, .two = .{ .deck = net_only, .extra = global, .layout = well[1], .reference = with_bulk } });

    // Two `nmos` whose sources `n1` and `n3` the reference draws as one net,
    // `n1`, joined by name alone.
    const pair = try Circuit.init(arena, 4, &.{ Dev.mos(.n, 0, 1, 2), Dev.mos(.p, 0, 3, 2) });
    const joined = try circuit.spice(arena, &try Circuit.init(arena, 3, &.{ Dev.mos(.n, 0, 1, 2), Dev.mos(.p, 0, 1, 2) }));
    const twice = try named(arena, &pair, &.{ "n0", "n1", "n2", "n1" });
    const twice_apart = try named(arena, &pair, &.{ "n0", "n1", "n2", "N1" });
    try out.append(arena, .{ .name = "connect_implicit labels", .one = .{ .extra = "lvs connect_implicit \"n1\"\n", .layout = twice, .reference = joined }, .two = .{ .extra = "lvs connect_implicit \"n1\"\n", .layout = twice_apart, .reference = joined } });
    try out.append(arena, .{ .name = "connect_implicit pattern", .one = .{ .extra = "lvs connect_implicit \"n?\"\n", .layout = twice, .reference = joined }, .two = .{ .extra = "lvs connect_implicit \"N?\"\n", .layout = twice, .reference = joined } });
    const four = try circuit.draw(arena, &pair);
    try out.append(arena, .{ .name = "connect_explicit", .one = .{ .extra = "lvs connect_explicit \"n1\" \"n3\"\n", .layout = four, .reference = joined }, .two = .{ .extra = "lvs connect_explicit \"N1\" \"N3\"\n", .layout = four, .reference = joined } });
    const colon = "lvs virtual_connect colon\n";
    try out.append(arena, .{ .name = "virtual_connect", .one = .{ .extra = colon, .layout = try named(arena, &pair, &.{ "n0", "n1:", "n2", "n1:" }), .reference = joined }, .two = .{ .extra = colon, .layout = try named(arena, &pair, &.{ "n0", "n1:", "n2", "N1:" }), .reference = joined } });

    // Two labels: on two nets one name is an open (`lvs.label_conflict`), on
    // one net two names are a short (`lvs.net_seed_conflict`).
    try out.append(arena, .{ .name = "two nets", .one = .{ .layout = twice, .reference = joined }, .two = .{ .layout = twice_apart, .reference = joined } });
    var short = [2]Layout{ drawn, drawn };
    for (&short, [_][]const u8{ "n1", "N1" }) |*l, text| {
        l.labels = try l.labels.clone(arena);
        try l.label(arena, "met2_label", 100, circuit.track(1) + 100, text);
    }
    try out.append(arena, .{ .name = "one net", .one = .{ .layout = short[0], .reference = spice }, .two = .{ .layout = short[1], .reference = spice } });

    // A black box's pins by name, and a class of them. A net of the top has
    // the name of a pin, so the two spellings of it are both drawn.
    var top = try Circuit.init(arena, 4, &.{ Dev.mos(.n, 3, 0, 1), Dev.mos(.p, 3, 1, 2) });
    var inner = try Circuit.init(arena, 3, &.{Dev.mos(.n, 0, 1, 2)});
    var upper = try inner.clone(arena);
    @memcpy(inner.names, &[_][]const u8{ "p", "q", "r" });
    @memcpy(upper.names, &[_][]const u8{ "P", "Q", "R" });
    top.names[0] = "p";
    const boxed = "lvs blackbox \"BLK\"\n";
    const straight = try boxes.boxedSpice(arena, &top, "BLK", &inner, &.{&.{ 0, 1, 2 }});
    const blk = [2]Layout{ try boxes.boxedLayout(arena, &top, "BLK", &inner, 1, false), try boxes.boxedLayout(arena, &top, "BLK", &upper, 1, false) };
    try out.append(arena, .{ .name = "blackbox pins", .one = .{ .extra = boxed, .layout = blk[0], .reference = straight }, .two = .{ .extra = boxed, .layout = blk[1], .reference = straight } });
    const traded = try boxes.boxedSpice(arena, &top, "BLK", &inner, &.{&.{ 1, 0, 2 }});
    try out.append(arena, .{ .name = "swappable", .one = .{ .extra = boxed ++ "lvs swappable \"BLK\" p q\n", .layout = blk[0], .reference = traded }, .two = .{ .extra = boxed ++ "lvs swappable \"BLK\" P Q\n", .layout = blk[0], .reference = traded } });

    // Cell by cell. A wire on no device, drawn first, has the name of one of
    // the transistor's nets too: a name on two nets starts no pair.
    const wired = try Circuit.init(arena, 4, &.{Dev.mos(.n, 3, 1, 2)});
    const by_cell = "lvs hierarchical\nlvs equivalence_points\n";
    const alone = try circuit.spice(arena, &try wired.internal(arena, 0));
    const one = try named(arena, &wired, &.{ "n1", "n1" });
    const two = try named(arena, &wired, &.{ "n1", "N1" });
    try out.append(arena, .{ .name = "hierarchical", .cells = true, .one = .{ .extra = by_cell, .layout = one, .reference = alone }, .two = .{ .extra = by_cell, .layout = two, .reference = alone } });
}

test "without case, every place a run states a net's name reads two cases as one" {
    // Oracle: metamorphic (module doc): the same design with its names in
    // one case, run with case counting, is the answer for the design whose
    // names are in two, run without. That the two differ when case counts
    // shows the case reads the name at all, and that the default is as it was.
    var cases_state: std.heap.ArenaAllocator = .init(gpa);
    defer cases_state.deinit();
    var cases: std.ArrayList(Case) = .empty;
    try casesInto(cases_state.allocator(), &cases);
    var wrong: usize = 0;
    for (cases.items) |*c| {
        var state: std.heap.ArenaAllocator = .init(gpa);
        defer state.deinit();
        const arena = state.allocator();
        const want = try seen(arena, &c.one, false, c.cells);
        const blind = try seen(arena, &c.two, true, c.cells);
        const kept = try seen(arena, &c.two, false, c.cells);
        if (std.mem.eql(u8, want, blind) and !std.mem.eql(u8, want, kept)) continue;
        wrong += 1;
        std.debug.print("{s}\none case:\n{s}\ntwo, without case:\n{s}\ntwo, with case:\n{s}\n", .{ c.name, want, blind, kept });
    }
    try testing.expectEqual(0, wrong);
}

test "without case, the report spells a net as it is drawn" {
    // Oracle: by hand. A transistor's gate and source are labelled `N1` and
    // `N0` and the reference has them the other way round, in small letters:
    // a mismatch that names both nets, each by its label. The drain is
    // labelled `n2` and then `N2`: one name, no short, spelled `n2`.
    var state: std.heap.ArenaAllocator = .init(gpa);
    defer state.deinit();
    const arena = state.allocator();
    const c = try Circuit.init(arena, 3, &.{Dev.mos(.n, 0, 1, 2)});
    var layout = try named(arena, &c, &.{ "N1", "N0" });
    layout.labels = try layout.labels.clone(arena);
    try layout.label(arena, "met2_label", 100, circuit.track(2) + 100, "N2");
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const deck = circuit.full_deck ++ "lvs equivalence_points\n";
    try tmp.dir.writeFile(io, .{ .sub_path = "t.deck", .data = deck });
    try tmp.dir.writeFile(io, .{ .sub_path = "t.gds", .data = try harness.written(arena, deck, &layout) });
    try tmp.dir.writeFile(io, .{ .sub_path = "t.spice", .data = try circuit.spice(arena, &c) });
    var inputs: gpurify.Inputs = .{ .layout = "t.gds", .deck = "t.deck", .reference = &.{"t.spice"} };
    inputs.netlist.case = .insensitive;
    var diag: gpurify.RunDiagnostic = .{};
    const r = try gpurify.run(gpa, arena, io, tmp.dir, inputs, .{ .checks = .{ .lvs = true }, .lvs_report = true, .lvs_mode = .full }, &.{}, &diag);
    var text: std.Io.Writer.Allocating = .init(arena);
    try gpurify.@"export".lvs_report.writeText(&text.writer, .{ .layout = "t.gds", .reference = "t.spice" }, &r.outputs.lvs_report.?, &r.loaded.strings);
    errdefer std.debug.print("{s}\n", .{text.written()});
    for ([_][]const u8{ "N0", "N1", "n2", "lvs.net_seed_conflict: 0 rows" }) |name| try testing.expect(std.mem.find(u8, text.written(), name) != null);
    for ([_][]const u8{ "n0", "n1", "N2" }) |name| try testing.expect(std.mem.find(u8, text.written(), name) == null);
}
