//! Virtual fill (catalog PEX-012, `pex_fill <layer> floating virtual`): the
//! deck's `fill` line drawn inside the PEX run, no shape written, against
//! the layout `gpurify fill` writes, extracted with the fill drawn.
//!
//! The die is 2 µm square with two met2 plates, `a` on its left 1.4 µm and
//! `b` on its right 0.4 µm, over an empty met1: the deck's minimum met1
//! density is 30 % of the one 2 µm window, so the fill line draws every one
//! of its four 0.5 µm sites (25 %), the left two under `a`, the right two
//! under both. Both plates are field solved, so the fill under them is
//! solved in the field as floating conductors.
//!
//! And the PEX-012 page's example, executed: its deck and its output read
//! from docs/src/reference/pex/accuracy.md, its layout drawn as its text
//! describes it.

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const geom = @import("geom");
const ingest = @import("ingest");
const testgen = @import("testgen");
const gpurify = @import("gpurify");
const paths = @import("paths");
const harness = @import("harness.zig");
const gpa = testing.allocator;
const io = testing.io;

/// The deck, `{s}` the `pex_fill` line's last word.
const deck_text =
    \\grid 1nm
    \\layer met1 = gds(1, 0)
    \\layer fill1 = gds(1, 1)
    \\layer met2 = gds(2, 0)
    \\layer met2_label = gds(2, 5)
    \\layer die = gds(3, 0)
    \\layer m1all = met1 or fill1
    \\connect conductors [met1, fill1, met2]
    \\connect label met2_label names met2
    \\rule pd.min density(m1all, die; window: 2um, step: 2um) >= 0.3
    \\rule pd.max density(m1all, die; window: 2um, step: 2um) <= 0.6
    \\fill fill1 for m1all size 500nm space 500nm keep 500nm avoid [met1]
    \\pex met1 thickness 250nm height 500nm sheet 0.1ohm dielectric 4 area_cap 10aF/um2 fringe_cap 2aF/um
    \\pex fill1 thickness 250nm height 500nm sheet 0.1ohm dielectric 4 area_cap 10aF/um2 fringe_cap 2aF/um
    \\pex met2 thickness 250nm height 1000nm sheet 0.1ohm dielectric 4 area_cap 8aF/um2 fringe_cap 2aF/um
    \\pex_field nets "a" "b"
    \\extraction cc coupling_halo 10
    \\pex_fill fill1 floating{s}
    \\
;

/// A rectangle in nm on a deck layer, by name.
const Rect = struct { []const u8, i64, i64, i64, i64 };

const rects = [_]Rect{ .{ "die", 0, 0, 2_000, 2_000 }, .{ "met2", 0, 0, 1_400, 2_000 }, .{ "met2", 1_600, 0, 2_000, 2_000 } };

/// The two wires' ground capacitances and their coupling, fF, and their
/// resistances, Ω.
const Pair = struct { ground: [2]f64, coupling: f64, resistance: [2]f64 = .{ 0, 0 } };

// ---- private ----

/// `deck` written as `name`, and the die as `in.gds`, into `dir`.
fn written(arena: Allocator, dir: std.Io.Dir, name: []const u8, deck: []const u8) !void {
    var strings: geom.StrTable = .empty;
    var diag: ingest.deck.Diag = .{};
    const parsed = try ingest.deck.parseDeck(arena, arena, deck, try .init(1000), &strings, &diag);
    var builder: geom.GeometryStoreBuilder = .{};
    for (rects) |r| _ = try builder.push(arena, parsed.layers.id(&strings, r[0]).?, &.{ r[1], r[3], r[3], r[1] }, &.{ r[2], r[2], r[4], r[4] });
    var store: geom.GeometryStore = .empty;
    var order: std.ArrayList(u32) = .empty;
    try builder.finish(arena, @intCast(parsed.layers.len()), &store, &order);
    const text = parsed.layers.id(&strings, "met2_label").?;
    const labels = [_]testgen.gds.Label{ .{ .layer = text, .x = 500, .y = 1_000, .text = "a" }, .{ .layer = text, .x = 1_800, .y = 1_000, .text = "b" } };
    var bytes: std.ArrayList(u8) = .empty;
    try testgen.gds.writeStoreLabelled(arena, &store, &parsed.layers, &labels, "top", &bytes);
    try dir.writeFile(io, .{ .sub_path = "in.gds", .data = bytes.items });
    try dir.writeFile(io, .{ .sub_path = name, .data = deck });
}

/// The PEX of `layout` with `deck`: the wires' values.
fn pexOf(arena: Allocator, dir: std.Io.Dir, layout: []const u8, deck: []const u8) !Pair {
    var diag: gpurify.RunDiagnostic = .{};
    const r = try gpurify.run(gpa, arena, io, dir, .{ .layout = layout, .deck = deck }, .{ .checks = .{ .pex = true } }, &.{}, &diag);
    const n = r.outputs.parasitics orelse {
        std.debug.print("pex gave no network: {any}\n", .{r.summary});
        return error.TestUnexpectedResult;
    };
    var nets: [2]u32 = undefined;
    for (&nets, [_][]const u8{ "a", "b" }) |*id, name| id.* = @backingInt(r.extracted.ports.netOf(r.loaded.strings.get(name).?).?);
    var out: Pair = .{ .ground = .{ 0, 0 }, .coupling = 0 };
    for (n.from.items, n.to.items, n.kind.items, n.value.items) |from, to, kind, value| {
        const x = n.node_net.items[@backingInt(from)];
        switch (kind) {
            .ground_cap => for (nets, &out.ground) |id, *g| {
                if (x == id) g.* += value;
            },
            .coupling_cap => {
                const y = n.node_net.items[@backingInt(to)];
                if ((x == nets[0] and y == nets[1]) or (x == nets[1] and y == nets[0])) out.coupling += value;
            },
            .resistance => for (nets, &out.resistance) |id, *ohm| {
                if (x == id) ohm.* += value;
            },
            else => {},
        }
    }
    return out;
}

/// The fenced blocks of accuracy.md's PEX-012 section, in order, each
/// `{ language, body }`.
fn exampleBlocks(arena: Allocator) ![]const [2][]const u8 {
    const path = try std.fmt.allocPrint(arena, "{s}/docs/src/reference/pex/accuracy.md", .{paths.root});
    const page = try std.Io.Dir.cwd().readFileAlloc(io, path, arena, .unlimited);
    const from = std.mem.indexOf(u8, page, "### PEX-012").?;
    const to = std.mem.indexOfPos(u8, page, from + 1, "\n### ") orelse page.len;
    var blocks: std.ArrayList([2][]const u8) = .empty;
    var lines = std.mem.splitScalar(u8, page[from..to], '\n');
    var open: ?[]const u8 = null;
    var body: std.ArrayList(u8) = .empty;
    while (lines.next()) |line| {
        if (!std.mem.startsWith(u8, line, "```")) {
            if (open != null) try body.print(arena, "{s}\n", .{line});
            continue;
        }
        if (open) |language| {
            try blocks.append(arena, .{ language, try body.toOwnedSlice(arena) });
            open = null;
        } else open = line[3..];
    }
    return blocks.items;
}

/// The wires' values a SPICE subcircuit states: each card's nodes read as
/// their nets (the name before `#`), capacitances in fF.
fn statedPair(text: []const u8) !Pair {
    var out: Pair = .{ .ground = .{ 0, 0 }, .coupling = 0 };
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        var f = std.mem.tokenizeScalar(u8, line, ' ');
        const card = f.next() orelse continue;
        if (card[0] != 'C' and card[0] != 'R') continue;
        var net: [2]?u1 = undefined;
        for (&net) |*n| {
            const node = f.next().?;
            const name = node[0 .. std.mem.indexOfScalar(u8, node, '#') orelse node.len];
            n.* = if (std.mem.eql(u8, name, "a")) 0 else if (std.mem.eql(u8, name, "b")) 1 else null;
        }
        const value = try std.fmt.parseFloat(f64, std.mem.trimEnd(u8, f.next().?, "f"));
        if (card[0] == 'R') {
            out.resistance[net[0].?] += value;
        } else if (net[1]) |other| {
            if (other == net[0].?) return error.TestUnexpectedResult;
            out.coupling += value;
        } else out.ground[net[0].?] += value;
    }
    return out;
}

fn relative(a: f64, b: f64) f64 {
    return @abs(a - b) / @max(@abs(a), @abs(b));
}

// ---- tests ----

test "virtual fill equals the fill gpurify fill draws, extracted" {
    // Oracle: a reference composition. `gpurify fill` writes the layout
    // with the squares drawn (its own tests check them by hand); extracted
    // with `pex_fill fill1 floating`, its wires' ground capacitances and
    // coupling equal the unfilled layout's extracted with `pex_fill fill1
    // floating virtual`: the same squares, the same field solve in another
    // conductor order, to 1e-6 (GMRES stops at a 1e-10 residual). The
    // fill changes the coupling, so an extraction that drew nothing
    // differs (the layout alone, no fill line read).
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const drawn_deck = try std.fmt.allocPrint(a, deck_text, .{""});
    try written(a, tmp.dir, "drawn.deck", drawn_deck);
    try tmp.dir.writeFile(io, .{ .sub_path = "virtual.deck", .data = try std.fmt.allocPrint(a, deck_text, .{" virtual"}) });
    var filled: std.ArrayList(gpurify.fill.Filled) = .empty;
    var diag: gpurify.fill.Diagnostic = .{};
    const bytes = try gpurify.fill.fillGds(gpa, a, io, tmp.dir, .{ .layout = "in.gds", .deck = "drawn.deck" }, &.{}, .{}, &filled, &diag);
    try testing.expectEqual(1, filled.items.len);
    try testing.expectEqual(4, filled.items[0].squares.len);
    try tmp.dir.writeFile(io, .{ .sub_path = "out.gds", .data = bytes });
    const want = try pexOf(a, tmp.dir, "out.gds", "drawn.deck");
    const got = try pexOf(a, tmp.dir, "in.gds", "virtual.deck");
    const bare = try pexOf(a, tmp.dir, "in.gds", "drawn.deck");
    for ([3]f64{ want.ground[0], want.ground[1], want.coupling }, [3]f64{ got.ground[0], got.ground[1], got.coupling }) |x, y| {
        if (relative(x, y) > 1e-6) std.debug.print("drawn {any} virtual {any} bare {any}\n", .{ want, got, bare });
        try testing.expect(relative(x, y) <= 1e-6);
    }
    try testing.expect(relative(bare.coupling, want.coupling) > 1e-3);
}

test "the PEX-012 page's fill example extracts as the page prints it" {
    // Oracle: spec example (docs/src/reference/pex/accuracy.md, PEX-012),
    // hand-worked there: bars `a` and `b` on met1, 10 µm by 0.5 µm and 2 µm
    // apart, with three 1 µm met1_fill squares between them, each 0.5 µm
    // from both bars, at x = 1.5, 4.5 and 7.5 µm. The page's deck and its
    // printed netlist are read from the page; every value is held to half
    // a unit of its last printed digit. Its `grounded` figures (1.066933 fF
    // to ground, the coupling 0.050203 fF) are checked the same way.
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const blocks = try exampleBlocks(a);
    var deck: ?[]const u8 = null;
    var printed: ?[]const u8 = null;
    for (blocks, 0..) |b, i| {
        if (std.mem.eql(u8, b[0], "text") and std.mem.startsWith(u8, b[1], "grid ")) deck = b[1];
        if (std.mem.eql(u8, b[0], "sh") and i + 1 < blocks.len) printed = blocks[i + 1][1];
    }
    var l: harness.Layout = .{};
    try l.rect(a, "met1", 0, 0, 10_000, 500);
    try l.rect(a, "met1", 0, 2_500, 10_000, 3_000);
    try l.label(a, "met1", 100, 250, "a");
    try l.label(a, "met1", 100, 2_750, "b");
    for ([_]i64{ 1_500, 4_500, 7_500 }) |x| try l.rect(a, "met1_fill", x, 1_000, x + 1_000, 2_000);
    try tmp.dir.writeFile(io, .{ .sub_path = "fillpex.gds", .data = try harness.written(a, deck.?, &l) });
    try tmp.dir.writeFile(io, .{ .sub_path = "fillpex.deck", .data = deck.? });
    const grounded_deck = try std.mem.replaceOwned(u8, a, deck.?, "pex_fill met1_fill floating", "pex_fill met1_fill grounded");
    try tmp.dir.writeFile(io, .{ .sub_path = "grounded.deck", .data = grounded_deck });
    const want = try statedPair(printed.?);
    const got = try pexOf(a, tmp.dir, "fillpex.gds", "fillpex.deck");
    const grounded = try pexOf(a, tmp.dir, "fillpex.gds", "grounded.deck");
    const pairs = [_][2]f64{
        .{ want.ground[0], got.ground[0] },         .{ want.ground[1], got.ground[1] },
        .{ want.coupling, got.coupling },           .{ want.resistance[0], got.resistance[0] },
        .{ want.resistance[1], got.resistance[1] }, .{ 1.066933, grounded.ground[0] },
        .{ 1.066933, grounded.ground[1] },          .{ 0.050203, grounded.coupling },
    };
    for (pairs) |p| {
        if (!(@abs(p[0] - p[1]) <= 5e-7)) std.debug.print("page {any}\nfloating {any}\ngrounded {any}\n", .{ want, got, grounded });
        try testing.expect(@abs(p[0] - p[1]) <= 5e-7);
    }
}
