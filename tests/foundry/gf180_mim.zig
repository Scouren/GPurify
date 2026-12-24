//! gf180mcu's MIM capacitor beside the foundry's own decks, run by KLayout
//! (-Dcomparison-tests=true): LVS on the PDK's MIM layouts and netlists, one
//! per dielectric option, and on two wrong netlists; and ANT.14 on a
//! structure each side of its limit.
//!
//! Contents:
//! - `Option`, `options`, `ours`, `theirs`
//! - LVS; ANT.14

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const gpurify = @import("gpurify");
const oracle = @import("testgen").oracle;
const klayout = @import("klayout.zig");
const pins = @import("pins.zig");
const harness = @import("../gpurify/harness.zig");
const mim = @import("../gpurify/gf180_mim.zig");
const gpa = testing.allocator;
const io = testing.io;

/// A dielectric: the PDK's test pair, its top cell, the foundry deck's
/// `mim_cap`, and the shipped deck's `mim_option` line for it.
const Option = struct { files: []const u8, top: []const u8, mim_cap: []const u8, line: []const u8 };

const shipped_line = "let mim_option = [(\"cap_mim_2f0fF\", 1.99fF/um2, 0.2383fF/um)]";
const options = [_]Option{
    .{ .files = "cap_mim_2f0fF_B_6LM_2p0", .top = "cap_mim_2f0_m5m6_noshield", .mim_cap = "2", .line = shipped_line },
    .{ .files = "cap_mim_1f5fF_B_6LM_1p5", .top = "cap_mim_1f5_m5m6_noshield", .mim_cap = "1.5", .line = "let mim_option = [(\"cap_mim_1f5fF\", 1.47fF/um2, 0.379fF/um)]" },
    .{ .files = "cap_mim_1f0fF_B_6LM_1p0", .top = "cap_mim_1f0_m5m6_noshield", .mim_cap = "1", .line = "let mim_option = [(\"cap_mim_1f0fF\", 0.987fF/um2, 0.33fF/um)]" },
};

// ---- private ----

/// Whether GPurify matches `layout` to `netlist` on the shipped deck with
/// `o`'s option.
fn ours(a: Allocator, dir: std.Io.Dir, o: Option, layout: []const u8, netlist: []const u8) !bool {
    try testing.expectEqual(1, std.mem.count(u8, gpurify.pdks.gf180mcu, shipped_line));
    try dir.writeFile(io, .{ .sub_path = "f.deck", .data = try std.mem.replaceOwned(u8, a, gpurify.pdks.gf180mcu, shipped_line, o.line) });
    try dir.writeFile(io, .{ .sub_path = "f.gds", .data = layout });
    try dir.writeFile(io, .{ .sub_path = "f.cdl", .data = netlist });
    var diag: gpurify.RunDiagnostic = .{};
    const r = try gpurify.run(gpa, a, io, dir, .{ .layout = "f.gds", .deck = "f.deck", .reference = &.{"f.cdl"} }, .{ .checks = .{ .lvs = true } }, &.{}, &diag);
    return r.outputs.lvs.?.verdict == .match;
}

/// Whether the foundry's LVS deck does, on the files `ours` wrote.
fn theirs(a: Allocator, dir: std.Io.Dir, root: []const u8, o: Option, script: []const u8) !bool {
    var diag: oracle.Diagnostic = .{};
    const rd = struct {
        fn f(arena: Allocator, key: []const u8, value: []const u8) ![]const u8 {
            return std.fmt.allocPrint(arena, "{s}={s}", .{ key, value });
        }
    }.f;
    const said = try oracle.run(a, io, dir, &.{
        "klayout", "-b",
        "-r",      script,
        "-rd",     try rd(a, "input", try std.fmt.allocPrint(a, "{s}/f.gds", .{root})),
        "-rd",     try rd(a, "schematic", try std.fmt.allocPrint(a, "{s}/f.cdl", .{root})),
        "-rd",     try rd(a, "report", try std.fmt.allocPrint(a, "{s}/f.lvsdb", .{root})),
        "-rd",     "metal_level=6LM",
        "-rd",     "metal_top=9K",
        "-rd",     "mim_option=B",
        "-rd",     try rd(a, "mim_cap", o.mim_cap),
    }, 600, &diag);
    const match = std.mem.find(u8, said, "Netlists match") != null;
    try testing.expect(match != (std.mem.find(u8, said, "Netlists don't match") != null));
    return match;
}

// ---- tests ----

test "gf180mcu's MIM layouts match their netlists on the shipped deck as on the foundry's, and wrong ones on neither" {
    // Oracle: a reference implementation, the foundry's own LVS deck run by
    // KLayout on the same files: ten plates of 5 to 100 um a layout. Wrong:
    // the first card's top plate on another's net, and one size changed. (The
    // foundry's capacitor class holds its two terminals to be the same, so
    // swapped plates are no difference there; gf180_mim.zig holds ours.)
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const pv = try pins.checkout(a, "gf180mcu_fd_pv");
    const script = try pins.need(a, pv, "klayout/lvs/gf180mcu.lvs");
    const dir = try pins.need(a, pv, "klayout/lvs/testing/unit/mimcap_devices");
    for (options, 0..) |o, i| {
        errdefer std.debug.print("{s}\n", .{o.files});
        const cwd = std.Io.Dir.cwd();
        const layout = try cwd.readFileAlloc(io, try std.fmt.allocPrint(a, "{s}/layout/{s}.gds.gz", .{ dir, o.files }), a, .unlimited);
        const netlist = try cwd.readFileAlloc(io, try std.fmt.allocPrint(a, "{s}/netlist/{s}.cdl", .{ dir, o.files }), a, .unlimited);
        var cases: std.ArrayList(struct { []const u8, bool }) = .empty;
        try cases.append(a, .{ netlist, true });
        if (i == 0) {
            const plates = "I1_2_2_R0_TOP I1_2_2_R0_BOT cap";
            try testing.expectEqual(1, std.mem.count(u8, netlist, plates));
            try cases.append(a, .{ try std.mem.replaceOwned(u8, a, netlist, plates, "I1_2_1_R0_TOP I1_2_2_R0_BOT cap"), false });
            const size = "l=5u w=5u\n+ c=0.054516p";
            try testing.expectEqual(1, std.mem.count(u8, netlist, size));
            try cases.append(a, .{ try std.mem.replaceOwned(u8, a, netlist, size, "l=5u w=6u\n+ c=0.0649388p"), false });
        }
        for (cases.items) |case| {
            var tmp = testing.tmpDir(.{});
            defer tmp.cleanup();
            const root = try tmp.dir.realPathFileAlloc(io, ".", a);
            try testing.expectEqual(case[1], try ours(a, tmp.dir, o, layout, case[0]));
            try testing.expectEqual(case[1], try theirs(a, tmp.dir, root, o, script));
        }
    }
}

test "ANT.14 flags the MIM plate the foundry's antenna deck flags, 0.0001 % past the limit and not under it" {
    // Oracle: a reference implementation, the foundry's DRC deck's
    // antenna table run by KLayout on the same layout. That our deck
    // gives the same two verdicts is tests/gpurify/gf180_mim.zig.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const pv = try pins.checkout(a, "gf180mcu_fd_pv");
    const script = try pins.need(a, pv, "klayout/drc/gf180mcu.drc");
    for ([_]i64{ 5_045_500, 5_045_510 }, [_]usize{ 0, 1 }) |metal, markers| {
        var tmp = testing.tmpDir(.{});
        defer tmp.cleanup();
        const root = try tmp.dir.realPathFileAlloc(io, ".", a);
        const layout = try mim.antenna(a, metal);
        try tmp.dir.writeFile(io, .{ .sub_path = "f.gds", .data = try harness.written(a, gpurify.pdks.gf180mcu, &layout) });
        const switches = [_][2][]const u8{ .{ "variant", "E" }, .{ "run_mode", "flat" }, .{ "decks", "antenna" } };
        const found = try klayout.foundry(a, &.{ .name = "ANT.14", .gds = try std.fmt.allocPrint(a, "{s}/f.gds", .{root}), .style = .whole, .runs = &.{.{ .script = script, .switches = &switches }} }, root);
        try testing.expectEqual(markers, found.markers.get("ANT.16_iii_ANT.14_MT_MIMB").?.items.len);
    }
}
