//! `pex --format spice|dspf|spef` end to end: what the run says on stderr of
//! the netlist it wrote (parasitics.zig), and the files a hierarchical
//! run writes.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const testgen = @import("testgen");
const gds = testgen.gds;
const gpurify = @import("gpurify");
const paths = @import("paths");
const main = @import("../../main.zig");

test "a netlist run warns how many transistors' bulk it ties to the source" {
    // Oracle: by hand: the NAND2 has two transistors of each type. The
    // shipped deck's `device` lines name every bulk, so nothing is said;
    // with it off the n-type lines, two of the four devices. SPEF has no
    // device card, so it assumes nothing.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const layout = paths.root ++ "/tests/fixtures/pdk_cells/sky130/sky130_fd_sc_hd__nand2_1.gds";
    const psub = try std.mem.replaceOwned(u8, arena, gpurify.pdks.sky130, "nsd, nsd, psub]", "nsd, nsd]");
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "bare.deck", .data = try std.mem.replaceOwned(u8, arena, psub, "nsd, nsd, pwell_iso]", "nsd, nsd]") });
    const said = "warning: bulk not in the deck's device line: tied to the source on 2 of 4 devices\n";
    for ([_][]const u8{ "sky130", "bare.deck" }) |deck| for ([_][]const u8{ "spice", "dspf", "spef" }) |format| {
        const ran = try main.runIn(arena, tmp.dir, &.{ "pex", layout, "--deck", deck, "--format", format });
        errdefer std.debug.print("{s} {s}\n{s}\n", .{ deck, format, ran[2] });
        try testing.expectEqual(0, ran[0]);
        const tied = deck.len == 9 and !std.mem.eql(u8, format, "spef");
        try testing.expectEqual(tied, std.mem.find(u8, ran[2], said) != null);
        try testing.expectEqual(tied, std.mem.find(u8, ran[2], "bulk not") != null);
    };
}

test "a hierarchical SPEF run writes a file a cell and the top's alone on stdout" {
    // Oracle: IEEE 1481: a file is one `*SPEF` header and its body, so
    // each file here opens one document; without `-o` the documents share
    // stdout, and stderr says so. `*DEFINE` names each instance's cell, and
    // its file is that cell's. Two leaves of one cell, one turned: two
    // masters.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "t.deck", .data =
        \\grid 1nm
        \\extraction rcc coupling_halo 10
        \\layer met1 = gds(1, 0)
        \\connect conductors [met1]
        \\pex met1 thickness 100nm height 1000nm sheet 0.1ohm dielectric 3.9 area_cap 30aF/um2 fringe_cap 40aF/um
        \\
    });
    const cells = [_]gds.Structure{
        .{ .name = "C", .rects = &.{.{ 1, 0, .{ 0, 0, 1000, 200 } }} },
        .{ .name = "TOP", .refs = &.{ .{ .cell = "C", .at = .{ 0, 0 } }, .{ .cell = "C", .at = .{ 0, 100000 }, .quarter_turns = 1 } } },
    };
    var bytes: std.ArrayList(u8) = .empty;
    try gds.writeLibrary(arena, &cells, &bytes);
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "t.gds", .data = bytes.items });
    const line = [_][]const u8{ "pex", "t.gds", "--deck", "t.deck", "--hierarchy", "hierarchical", "--format", "spef", "-o", "o.spef" };
    const stream = try main.runIn(arena, tmp.dir, line[0..8]);
    try testing.expectEqual(0, stream[0]);
    try testing.expect(std.mem.find(u8, stream[2], "note: hierarchy: 3 SPEF documents in one stream, which a SPEF reader refuses; -o FILE writes each cell's apart\n") != null);
    const ran = try main.runIn(arena, tmp.dir, &line);
    errdefer std.debug.print("{s}\n{s}\n", .{ ran[1], ran[2] });
    try testing.expectEqual(0, ran[0]);
    try testing.expectEqual(null, std.mem.find(u8, ran[2], "note:"));
    var whole: std.ArrayList(u8) = .empty;
    var placed = std.mem.splitSequence(u8, ran[1], "*DEFINE X");
    _ = placed.next();
    while (placed.next()) |rest| {
        var words = std.mem.tokenizeAny(u8, rest, " \"\n");
        _ = words.next();
        const name = words.next().?;
        const path = try std.fmt.allocPrint(arena, "o.spef.cell.{s}", .{name});
        const file = try tmp.dir.readFileAlloc(testing.io, path, arena, .unlimited);
        try testing.expectEqual(1, std.mem.count(u8, file, "*SPEF "));
        try testing.expect(std.mem.find(u8, file, try std.fmt.allocPrint(arena, "*DESIGN \"{s}\"\n", .{name})) != null);
        try testing.expect(std.mem.find(u8, ran[2], try std.fmt.allocPrint(arena, "wrote {s}: cell {s}\n", .{ path, name })) != null);
        try whole.appendSlice(arena, file);
    }
    try testing.expectEqual(1, std.mem.count(u8, ran[1], "*SPEF "));
    try whole.appendSlice(arena, ran[1]);
    try testing.expectEqualStrings(stream[1], whole.items);
}

test "a hierarchical run whose devices fit no cell writes the flat netlist and says why" {
    // Oracle: the flat run's own file, byte for byte. The parent widens
    // the second of two placed transistors under its gate, so one card in
    // the cell would be wrong at a placement; every format is the flat
    // one, with exit code 0 and the reason on stderr.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const cells = [_]gds.Structure{
        .{ .name = "nfet", .rects = &.{
            .{ 65, 20, .{ 0, 0, 1000, 420 } },
            .{ 66, 20, .{ 400, -300, 550, 920 } },
            .{ 93, 44, .{ -125, -125, 1125, 745 } },
        } },
        .{ .name = "top", .rects = &.{.{ 65, 20, .{ 20400, 420, 20550, 600 } }}, .refs = &.{ .{ .cell = "nfet", .at = .{ 0, 0 } }, .{ .cell = "nfet", .at = .{ 20000, 0 } } } },
    };
    var bytes: std.ArrayList(u8) = .empty;
    try gds.writeLibrary(arena, &cells, &bytes);
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "t.gds", .data = bytes.items });
    const why = "note: hierarchy: the netlist is flat: the devices of nfet differ between its placements X0 and X1, so no one subcircuit holds them\n";
    for ([_][]const u8{ "spice", "dspf", "spef" }) |format| {
        errdefer std.debug.print("{s}\n", .{format});
        const flat = try main.runIn(arena, tmp.dir, &.{ "pex", "t.gds", "--deck", "sky130", "--format", format });
        const placed = try main.runIn(arena, tmp.dir, &.{ "pex", "t.gds", "--deck", "sky130", "--hierarchy", "hierarchical", "--format", format });
        errdefer std.debug.print("{s}\n", .{placed[2]});
        try testing.expectEqual(0, placed[0]);
        try testing.expectEqualStrings(flat[1], placed[1]);
        try testing.expect(std.mem.find(u8, placed[2], why) != null);
        try testing.expectEqual(null, std.mem.find(u8, flat[2], "note:"));
    }
}
