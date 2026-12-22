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

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const geom = @import("geom");
const ingest = @import("ingest");
const testgen = @import("testgen");
const gpurify = @import("gpurify");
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

/// The two wires' ground capacitances and their coupling, fF.
const Pair = struct { ground: [2]f64, coupling: f64 };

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
            else => {},
        }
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
