//! A shipped deck with layers nothing reads reports what it reports alone:
//! DRC and ERC of each PDK's committed cells (tests/fixtures/pdk_cells),
//! every run row and every finding as the text report prints them, layers by
//! name. One padding per cell in the fast tier, every one under
//! `-Dslow-tests`. Each rule kind's own fixtures are held to the same in
//! tests/check/drc/common.zig and tests/check/erc/fixture.zig.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const gpurify = @import("gpurify");
const unused_layers = @import("testgen").unused_layers;
const paths = @import("paths");
const gpa = testing.allocator;
const io = testing.io;

/// A cell per device family and per way a gate is tied down.
const cells = [_]struct { []const u8, []const u8, []const u8 }{
    .{ "sky130", gpurify.pdks.sky130, "sky130_fd_sc_hd__dfxtp_1" },
    .{ "sky130", gpurify.pdks.sky130, "sky130_fd_sc_hd__diode_2" },
    .{ "sky130", gpurify.pdks.sky130, "sky130_fd_sc_hd__tapvpwrvgnd_1" },
    .{ "gf180mcu", gpurify.pdks.gf180mcu, "gf180mcu_fd_sc_mcu7t5v0__nand2_1" },
    .{ "gf180mcu", gpurify.pdks.gf180mcu, "gf180mcu_fd_sc_mcu7t5v0__antenna" },
    .{ "ihp_sg13g2", gpurify.pdks.ihp_sg13g2, "sg13g2_nand2_1" },
    .{ "ihp_sg13g2", gpurify.pdks.ihp_sg13g2, "sg13g2_antennanp" },
};

// ---- private ----

/// The run rows and the findings of `deck` on `layout`, as text.
fn reported(a: Allocator, dir: std.Io.Dir, layout: []const u8, deck: []const u8) ![]const u8 {
    try dir.writeFile(io, .{ .sub_path = "t.deck", .data = deck });
    var diag: gpurify.RunDiagnostic = .{};
    const r = try gpurify.run(gpa, a, io, dir, .{ .layout = layout, .deck = "t.deck" }, .{ .checks = .{ .drc = true, .erc = true } }, &.{}, &diag);
    const o = &r.outputs;
    var text: std.Io.Writer.Allocating = .init(a);
    try gpurify.@"export".text.writeRuns(&text.writer, &r.loaded.strings, o.runs.items, o.refusals.items, o.spared.items);
    try gpurify.@"export".text.writeViolations(&text.writer, &r.loaded.strings, &r.loaded.deck.deck.layers, r.loaded.grid, &o.violations, &o.waived);
    return text.written();
}

test "layers nothing reads change no report of a shipped deck" {
    // Oracle: metamorphic (testgen's unused_layers.zig).
    for (cells) |c| {
        const pdk, const deck, const name = c;
        var state: std.heap.ArenaAllocator = .init(gpa);
        defer state.deinit();
        const a = state.allocator();
        var tmp = testing.tmpDir(.{});
        defer tmp.cleanup();
        const layout = try std.fmt.allocPrint(a, "{s}/tests/fixtures/pdk_cells/{s}/{s}.gds", .{ paths.root, pdk, name });
        const alone = try reported(a, tmp.dir, layout, deck);
        try testing.expect(alone.len != 0);
        for (unused_layers.countsFor(name, paths.slow_tests)) |count| {
            errdefer std.debug.print("{s}, {d} layers\n", .{ name, count });
            try testing.expectEqualStrings(alone, try reported(a, tmp.dir, layout, try unused_layers.padded(a, deck, count)));
        }
    }
}
