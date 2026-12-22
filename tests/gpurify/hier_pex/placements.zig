//! Hierarchical PEX (catalog PEX-019) on placements of one cell that are
//! not alike, because the parent draws over one of them: what the master
//! would hold is then one placement's and wrong at the other. In: layouts
//! written here. Out: the flat run's numbers, or the refusal.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const gpurify = @import("gpurify");
const gds = @import("testgen").gds;
const hier_pex = @import("root.zig");
const gpa = testing.allocator;

/// Two met1 wires 300 apart and a third past the coupling reach of both.
const wires: gds.Structure = .{ .name = "wires", .rects = &.{
    .{ 1, 0, .{ 0, 0, 2000, 200 } },
    .{ 1, 0, .{ 0, 500, 2000, 700 } },
    .{ 1, 0, .{ 0, 5000, 2000, 5200 } },
} };

/// An NMOS on sky130's layers: gate poly over two contacted diffusions,
/// the source up to met1.
const nfet: gds.Structure = .{ .name = "nfet", .rects = &.{
    .{ 65, 20, .{ 0, 0, 1000, 420 } },
    .{ 66, 20, .{ 400, -300, 550, 920 } },
    .{ 93, 44, .{ -125, -125, 1125, 745 } },
    .{ 66, 44, .{ 100, 125, 270, 295 } },
    .{ 66, 44, .{ 700, 125, 870, 295 } },
    .{ 67, 20, .{ 50, 45, 320, 375 } },
    .{ 67, 20, .{ 650, 45, 920, 375 } },
    .{ 67, 44, .{ 100, 125, 270, 295 } },
    .{ 68, 20, .{ 40, 65, 330, 1500 } },
} };

// ---- private ----

/// `cell` at x 0 and `pitch`, with the parent's own `rects`.
fn pair(a: Allocator, cell: gds.Structure, pitch: i32, rects: anytype) ![]const u8 {
    const refs = [_]gds.Placement{.{ .cell = cell.name, .array = .{ .cols = 2, .rows = 1, .col_step = .{ pitch, 0 }, .row_step = .{ 0, 0 } } }};
    var out: std.ArrayList(u8) = .empty;
    try gds.writeLibrary(a, &.{ cell, .{ .name = "top", .rects = rects, .refs = &refs } }, &out);
    return out.items;
}

// ---- tests ----

test "a derived ring of the same box and corner count but another notch is another shape" {
    // Oracle: the flat run, per pair of nodes, and a hand count. The
    // parent's `res` marker cuts a notch into the lower wire of each
    // placement: both wires keep one box and eight corners. Notches alike:
    // all three wires are internal at both placements (6 nets). A notch
    // twice as wide (corners moved in x alone) or half as deep (in y
    // alone) at the second: the lower wire is no master's, the wire within
    // its reach goes with it, and the far one stays (2 nets).
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var text = try std.mem.replaceOwned(u8, a, hier_pex.deck, "layer met1 = gds(1, 0)", "layer met1_d = gds(1, 0)\nlayer res = gds(4, 0)\nlayer met1 = met1_d not res");
    text = try std.mem.replaceOwned(u8, a, text, "label met1 names", "label met1_d names");
    const cases = [_]struct { []const u8, [4]i32, u32 }{
        .{ "alike", .{ 5800, 100, 6000, 200 }, 6 },
        .{ "wider", .{ 5800, 100, 6200, 200 }, 2 },
        .{ "shallower", .{ 5800, 150, 6000, 200 }, 2 },
    };
    for (cases) |c| {
        errdefer std.debug.print("the second notch: {s}\n", .{c[0]});
        const bytes = try pair(a, wires, 5000, &.{ .{ 4, 0, .{ 800, 100, 1000, 200 } }, .{ 4, 0, c[1] } });
        const flat = try hier_pex.runPex(a, bytes, text, false, 1);
        const hier = try hier_pex.runPex(a, bytes, text, true, 1);
        try testing.expectEqual(null, hier.outputs.pex_flat_because);
        try hier_pex.expectFlatEqual(a, &flat, &hier);
        try testing.expectEqual(c[2], hier.outputs.pex_trace.internal_nets);
    }
}

test "a device the parent changes at one placement refuses the hierarchical cards" {
    // Oracle: the flat run's own cards, which hold two different devices,
    // so one card in the cell would be wrong at a placement. Untouched,
    // the two are one device and one card. The parent then changes the
    // second transistor: more diffusion under the gate alone (more channel
    // on the same source and drain edges, so a longer one as the deck's
    // `measure edges` reads it: the 0.15 um by 0.42 um channel and the
    // 0.15 um by 0.18 um added, over 0.42 um, is 0.214 um), or sky130's
    // low-Vt marker over it (another model); no
    // conductor's shape moves, so the cell still extracts the nets and only
    // the cards tell the placements apart. Diffusion widened source to
    // drain is a conductor's shape: the nets leave the cell, and both
    // devices are the top's, each with its own width.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const Rects = @FieldType(gds.Structure, "rects");
    const Case = struct { change: enum { nothing, length, model, conductor }, rects: Rects };
    const cases = [_]Case{
        .{ .change = .nothing, .rects = &.{} },
        .{ .change = .length, .rects = &.{.{ 65, 20, .{ 20400, 420, 20550, 600 } }} },
        .{ .change = .model, .rects = &.{.{ 125, 44, .{ 19800, -200, 21200, 800 } }} },
        .{ .change = .conductor, .rects = &.{.{ 65, 20, .{ 20000, 420, 21000, 600 } }} },
    };
    for (cases) |c| {
        errdefer std.debug.print("the parent changes: {t}\n", .{c.change});
        const hier = try hier_pex.runPex(a, try pair(a, nfet, 20000, c.rects), "sky130", true, 1);
        try testing.expectEqual(null, hier.outputs.pex_flat_because);
        var why: []const u8 = "";
        var cards: gpurify.hier_pex.cards.Cards = .{};
        const placed = gpurify.hier_pex.cards.cardsInto(a, &hier.loaded, &hier.extracted, &hier.outputs, &cards, &why);
        try testing.expectEqual(@as(usize, 2), cards.flat.deviceCount());
        const models = cards.flat.device_model.items;
        const width = [2]f64{ try sizeOf(&cards.flat, 0, .width), try sizeOf(&cards.flat, 1, .width) };
        const length = [2]f64{ try sizeOf(&cards.flat, 0, .length), try sizeOf(&cards.flat, 1, .length) };
        try testing.expectEqual(c.change != .model, std.mem.eql(u8, models[0], models[1]));
        try testing.expectEqual(c.change != .conductor, width[0] == width[1]);
        try testing.expectEqual(c.change != .length, length[0] == length[1]);
        // Whole grid units: 214 over 150.
        if (c.change == .length) try testing.expectApproxEqAbs(600.0 / 420.0, @max(length[0], length[1]) / @min(length[0], length[1]), 0.5 / 150.0);
        switch (c.change) {
            .nothing => {
                try placed;
                try testing.expectEqual(@as(usize, 1), cards.inst[0].items.len);
            },
            .conductor => {
                try placed;
                try testing.expectEqualSlices(u32, &.{ 0, 1 }, cards.top);
            },
            .length, .model => {
                try testing.expectError(error.Refused, placed);
                try testing.expectEqualStrings("the devices of nfet differ between its placements X0 and X1, so no one subcircuit holds them", why);
                try testing.expectError(error.Refused, hier_pex.spiceOf(a, &hier));
            },
        }
    }
}

/// Device `d`'s width or length.
fn sizeOf(s: *const gpurify.@"export".subckt.Subckt, d: usize, size: enum { width, length }) !f64 {
    const params = s.paramsOf(d);
    const want = if (size == .width) "w" else "l";
    for (params.names, params.values) |name, value| if (std.ascii.eqlIgnoreCase(name, want)) return value.length;
    return error.TestUnexpectedResult;
}
