//! Rules whose chains read more drawn layers than a rule names itself,
//! up to `hier_drc.cells.max_layers`: ihp_sg13g2's Gat.a3 reads 13 under
//! 15 derived layers, its `gate_dev` 10 and gf180mcu's `nfet_06v0_g` 9.
//! Random hierarchies on 14 drawn layers, compared with the flat run's
//! rows and its report's bytes.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const gpurify = @import("gpurify");
const hier_drc = gpurify.hier_drc;
const testgen = @import("testgen");
const gds = testgen.gds;
const common = @import("hier_common.zig");
const gpa = testing.allocator;
const io = testing.io;

/// Fourteen drawn layers; `wide` ors 13 of them, `pair` is stored after
/// it (so its numbers count `wide`'s figures), and `tie` reads all 14
/// under two derived layers.
const wide_deck =
    \\grid 1nm
    \\layer d1 = gds(1, 0)
    \\layer d2 = gds(2, 0)
    \\layer d3 = gds(3, 0)
    \\layer d4 = gds(4, 0)
    \\layer d5 = gds(5, 0)
    \\layer d6 = gds(6, 0)
    \\layer d7 = gds(7, 0)
    \\layer d8 = gds(8, 0)
    \\layer d9 = gds(9, 0)
    \\layer d10 = gds(10, 0)
    \\layer d11 = gds(11, 0)
    \\layer d12 = gds(12, 0)
    \\layer d13 = gds(13, 0)
    \\layer d14 = gds(14, 0)
    \\layer wide = d1 or d2 or d3 or d4 or d5 or d6 or d7 or d8 or d9 or d10 or d11 or d12 or d13
    \\layer pair = d1 and d14
    \\layer tie = wide not d14
    \\rule wide.space space(wide) >= 30nm
    \\rule pair.width width(pair) >= 20nm
    \\rule tie.notch notch(tie) >= 25nm
    \\rule d14.wide.enc enclosure(d14, wide) >= 10nm
    \\
;

/// `wide_deck`'s drawn stream pairs.
const wide_layers = blk: {
    var pairs: [14][2]u16 = undefined;
    for (&pairs, 1..) |*p, d| p.* = .{ @intCast(d), 0 };
    break :blk pairs;
};

// ---- private ----

/// One DRC-only run of `cells` under `wide_deck` as the CLI runs it: its
/// JSON report, and whether it left out the flat store.
fn runJson(a: Allocator, cells: []const gds.Structure, mode: hier_drc.Mode) !struct { json: []const u8, flatless: bool } {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var bytes: std.ArrayList(u8) = .empty;
    try gds.writeLibrary(a, cells, &bytes);
    try tmp.dir.writeFile(io, .{ .sub_path = "t.gds", .data = bytes.items });
    try tmp.dir.writeFile(io, .{ .sub_path = "t.deck", .data = wide_deck });
    var run_arena: std.heap.ArenaAllocator = .init(gpa);
    defer run_arena.deinit();
    var diag: gpurify.RunDiagnostic = .{};
    const r = try gpurify.run(gpa, run_arena.allocator(), io, tmp.dir, .{ .layout = "t.gds", .deck = "t.deck" }, .{ .checks = .{ .drc = true }, .drc_mode = mode }, &.{}, &diag);
    const header: gpurify.@"export".Header = .{ .tool_version = "0.1.0", .deck_path = "t.deck", .layout_path = "t.gds" };
    var out: std.Io.Writer.Allocating = .init(a);
    try gpurify.@"export".json.writeReport(&out.writer, &header, &r.loaded.strings, &r.loaded.deck.deck.layers, r.loaded.grid, &r.outputs.violations, &r.outputs.waived, r.outputs.runs.items, r.outputs.run_domain.items, r.outputs.refusals.items, r.summary);
    return .{ .json = out.written(), .flatless = r.loaded.hierarchy != null };
}

// ---- tests ----

test "chains of up to 14 drawn layers run per cell and report what flat DRC reports" {
    // Oracle: differential against the flat run, row by row, on 40 random
    // hierarchies on 14 drawn layers, half with 45-degree cuts; and the
    // route: free of slanted edges, every rule runs per cell.
    var findings: u64 = 0;
    for (0..40) |seed| {
        var arena_state: std.heap.ArenaAllocator = .init(gpa);
        defer arena_state.deinit();
        const a = arena_state.allocator();
        const slanted = seed % 2 == 1;
        const cells = try testgen.hier.generate(a, .{ .seed = 9100 + seed, .cells = 7, .layers = &wide_layers, .spread = if (seed % 4 < 2) 4 else 20, .slanted = slanted });
        const loaded = try common.loadCells(a, cells, wide_deck);
        const both = try common.runBoth(a, &loaded, .cpu);
        common.expectSame(&loaded.strings, &both) catch |err| {
            std.debug.print("seed {d}\n", .{9100 + seed});
            return err;
        };
        findings += both.flat.len();
        if (!slanted) for (both.paths) |p| try testing.expectEqual(hier_drc.Path.hierarchical, p);
    }
    try testing.expect(findings >= 40);
}

test "chains of up to 14 drawn layers build no flat store and report the flat run's bytes" {
    // Oracle: differential against the flat run, as JSON report bytes, on
    // 20 random hierarchies on 14 drawn layers free of slanted edges, every
    // one of which the hierarchical run checks without the flat store.
    for (0..20) |seed| {
        var arena_state: std.heap.ArenaAllocator = .init(gpa);
        defer arena_state.deinit();
        const a = arena_state.allocator();
        const cells = try testgen.hier.generate(a, .{ .seed = 9200 + seed, .cells = 7, .layers = &wide_layers, .spread = if (seed % 2 == 0) 4 else 20 });
        const flat = try runJson(a, cells, .flat);
        const hier = try runJson(a, cells, .hierarchical);
        testing.expect(hier.flatless) catch |err| {
            std.debug.print("seed {d}\n", .{9200 + seed});
            return err;
        };
        try testing.expectEqualStrings(flat.json, hier.json);
    }
}
