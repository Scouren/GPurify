//! `pex --format spice|dspf` end to end: what the run says on stderr of
//! the netlist it wrote (parasitics.zig).
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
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
