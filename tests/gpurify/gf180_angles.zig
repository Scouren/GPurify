//! gf180mcu's rules on 45 degree edges: a shape that turns on every drawn
//! layer, a gate whose Poly2 turns beside it for each implant, and a pair of
//! butted taps that meet on a slant. A rule that cannot measure a slanted
//! edge is refused for the whole layout, so one bent wire of a chip would
//! switch it off; the rules that still are stand here by name.

const std = @import("std");
const testing = std.testing;
const geom = @import("geom");
const ingest = @import("ingest");
const testgen = @import("testgen");
const gpurify = @import("gpurify");
const gpa = testing.allocator;
const io = testing.io;

const Poly = @typeInfo(@FieldType(testgen.gds.Structure, "polys")).pointer.child;

/// Refused on a slanted edge: `width` against a maximum, `tap_distance`, and
/// coverage (`density`, `global_density`).
const refused = [_][]const u8{
    "DF.2b", "DF.14_3.3V", "PL.8", "M1.4", "M2.4", "M3.4", "M4.4", "M5.4", "MT.3", "DCF.1b", "DCF.1d",
};

/// A wire that turns 45 degrees twice, nm.
const bend = [_][2]i32{ .{ 0, 0 }, .{ 0, 6000 }, .{ 3000, 9000 }, .{ 9000, 9000 }, .{ 9000, 8000 }, .{ 3400, 8000 }, .{ 1000, 5600 }, .{ 1000, 0 } };
/// Poly2 over the COMP `gate_comp`, turning 300 nm past it.
const gate = [_][2]i32{ .{ 3000, 0 }, .{ 3000, 4300 }, .{ 5000, 6300 }, .{ 9000, 6300 }, .{ 9000, 5600 }, .{ 5300, 5600 }, .{ 3700, 4000 }, .{ 3700, 0 } };
const gate_comp = [_][2]i32{ .{ 0, 1000 }, .{ 0, 4000 }, .{ 8000, 4000 }, .{ 8000, 1000 } };
const gate_implant = [_][2]i32{ .{ -300, 700 }, .{ -300, 4300 }, .{ 8300, 4300 }, .{ 8300, 700 } };
const gate_well = [_][2]i32{ .{ -1000, -1000 }, .{ -1000, 8000 }, .{ 12000, 8000 }, .{ 12000, -1000 } };
/// One COMP, its N+ and P+ halves meeting on a slant.
const butt_comp = [_][2]i32{ .{ 0, 0 }, .{ 0, 3000 }, .{ 8000, 3000 }, .{ 8000, 0 } };
const butt_n = [_][2]i32{ .{ -300, -300 }, .{ -300, 3300 }, .{ 3000, 3300 }, .{ 5000, 1300 }, .{ 5000, -300 } };
const butt_p = [_][2]i32{ .{ 5000, -300 }, .{ 5000, 1300 }, .{ 3000, 3300 }, .{ 8300, 3300 }, .{ 8300, -300 } };

// ---- private ----

/// `points`, moved by `x`, `y`, as one polygon on the stream pair.
fn put(arena: std.mem.Allocator, polys: *std.ArrayList(Poly), pair: [2]u16, points: []const [2]i32, x: i32, y: i32) !void {
    const at = try arena.dupe([2]i32, points);
    for (at) |*p| p.* = .{ p[0] + x, p[1] + y };
    try polys.append(arena, .{ pair[0], pair[1], at });
}

// ---- tests ----

test "one 45 degree shape a layer stops no gf180mcu rule but the ones named" {
    // Oracle: by hand. The bends are legal in the technology, so every rule
    // has an answer; the list holds the kinds that refuse such an edge.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var strings: geom.StrTable = .empty;
    var diag: ingest.deck.Diag = .{};
    const deck = try ingest.deck.parseDeck(arena, arena, gpurify.pdks.gf180mcu, try .init(1000), &strings, &diag);
    var polys: std.ArrayList(Poly) = .empty;
    var drawn: i32 = 0;
    for (0..deck.layers.len()) |i| {
        const l: geom.LayerId = @fromBackingInt(@as(u16, @intCast(i)));
        if (deck.layers.isDerived(l)) continue;
        try put(arena, &polys, deck.layers.streamOf(l), &bend, @rem(drawn, 12) * 20_000, @divFloor(drawn, 12) * 20_000);
        drawn += 1;
    }
    try testing.expect(drawn > 100);
    const figures = [_]struct { []const u8, []const [2]i32, i32 }{
        .{ "comp", &gate_comp, 0 },       .{ "nplus", &gate_implant, 0 },      .{ "poly2", &gate, 0 },
        .{ "comp", &gate_comp, 30_000 },  .{ "pplus", &gate_implant, 30_000 }, .{ "poly2", &gate, 30_000 },
        .{ "nwell", &gate_well, 30_000 }, .{ "comp", &butt_comp, 60_000 },     .{ "nplus", &butt_n, 60_000 },
        .{ "pplus", &butt_p, 60_000 },
    };
    for (figures) |f| try put(arena, &polys, deck.layers.streamOf(deck.layers.id(&strings, f[0]).?), f[1], f[2], -40_000);
    var bytes: std.ArrayList(u8) = .empty;
    try testgen.gds.writeLibrary(arena, &.{.{ .name = "TOP", .polys = polys.items }}, &bytes);
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "top.gds", .data = bytes.items });
    var rdiag: gpurify.RunDiagnostic = .{};
    const r = try gpurify.run(gpa, arena, io, tmp.dir, .{ .layout = "top.gds", .deck = "gf180mcu" }, .{ .checks = .{ .drc = true } }, &gpurify.pdks.decks, &rdiag);

    var found: std.ArrayList([]const u8) = .empty;
    for (r.outputs.runs.items) |rr| if (rr.outcome == .refused) {
        const id = r.loaded.strings.resolve(rr.rule);
        // A layer the deck names as unwritten: refused by design.
        if (std.mem.endsWith(u8, id, ".unwritten")) continue;
        try found.append(arena, id);
    };
    try testing.expectEqualDeep(@as([]const []const u8, &refused), found.items);
}
