//! ERC-E11 from the command line (report E22, E23): `erc --currents --vcd`
//! and `--windows` on a drawn rail, the dynamic table in the text and JSON
//! reports, `--dynamic-waves` beside them, and the refusals. The same rail
//! and hand-worked values as tests/gpurify/erc_dynamic.zig, here through
//! the parser, the loader and the report writers of the binary.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const gds = @import("testgen").gds;
const main = @import("../../main.zig");

/// met1 0.125 Ω/sq, resistor loads from met1 to poly, one plain
/// `dynamic_ir_drop` row.
const deck =
    \\grid 1nm
    \\layer met1 = gds(1, 0)
    \\layer poly = gds(4, 0)
    \\layer mk   = gds(5, 0)
    \\layer met1_text = gds(11, 0)
    \\layer poly_text = gds(14, 0)
    \\connect conductors [met1, poly]
    \\connect touch_within_layer
    \\connect label met1_text names met1
    \\connect label poly_text names poly
    \\device resistor mk model "load" terminals [met1, poly]
    \\pex met1 thickness 100nm height 100nm sheet 0.125ohm dielectric 3.9 area_cap 1aF/um2 fringe_cap 1aF/um
    \\pex poly thickness 100nm height 50nm sheet 8ohm dielectric 3.9 area_cap 1aF/um2 fringe_cap 1aF/um
    \\lvs tolerance default relative 2%
    \\rule dyn dynamic_ir_drop()
    \\
;

/// VDD at 1.8 V, a quarter of 1000 ps cycles as 100 ps pulses, no decap.
const intent =
    \\{"temperature_c":85,"domains":{"core":{"voltage_mv":1800}},"supplies":[{"net":"VDD","domain":"core","role":"power"}],
    \\ "limits":[{"net":"VDD","budget_current_ua":3000,"dynamic":{"max_drop_mv":1000,"toggle_rate":0.25,"clock_period_ps":1000,"rise_time_ps":100,"decap_pf":0}}]}
;

const reference = ".subckt top VDD n12 n14 n18\nR12 VDD n12 load\nR14 VDD n14 load\nR18 VDD n18 load\n.ends\n";

/// r12, r14 and r18 drawing 1000, 1500 and 500 µA from VDD.
const currents =
    \\{"format": "espice-emir/1", "deck": "tb.sp", "variant": {"kind": "nominal"}, "analysis": "tran", "temp": 125,
    \\ "window": [1e-06, 3e-06], "em_recovery": 1, "terminals": [
    \\  {"instance": "xdut.r12", "model": "load", "terminal": "p", "net": "vdd", "avg": 1e-3, "em_avg": 1e-3, "rms": 1e-3, "peak": 1e-3},
    \\  {"instance": "xdut.r12", "model": "load", "terminal": "n", "net": "xdut.n12", "avg": -1e-3, "em_avg": 1e-3, "rms": 1e-3, "peak": 1e-3},
    \\  {"instance": "xdut.r14", "model": "load", "terminal": "p", "net": "vdd", "avg": 1.5e-3, "em_avg": 1.5e-3, "rms": 1.5e-3, "peak": 1.5e-3},
    \\  {"instance": "xdut.r14", "model": "load", "terminal": "n", "net": "xdut.n14", "avg": -1.5e-3, "em_avg": 1.5e-3, "rms": 1.5e-3, "peak": 1.5e-3},
    \\  {"instance": "xdut.r18", "model": "load", "terminal": "p", "net": "vdd", "avg": 5e-4, "em_avg": 5e-4, "rms": 5e-4, "peak": 5e-4},
    \\  {"instance": "xdut.r18", "model": "load", "terminal": "n", "net": "xdut.n18", "avg": -5e-4, "em_avg": 5e-4, "rms": 5e-4, "peak": 5e-4}
    \\ ], "sources": []}
    \\
;

/// r12 toggles at 100 and 600 ps, r14 at 300 ps; r18 is not in the dump.
const dump =
    \\$timescale 1ps $end
    \\$scope module tb $end
    \\$scope module xdut $end
    \\$scope module r12 $end
    \\$var wire 1 ! p $end
    \\$upscope $end
    \\$scope module r14 $end
    \\$var wire 1 " p $end
    \\$upscope $end
    \\$upscope $end
    \\$upscope $end
    \\$enddefinitions $end
    \\#0
    \\$dumpvars 0! 0" $end
    \\#100
    \\1!
    \\#300
    \\1"
    \\#600
    \\0!
    \\#800
    \\
;

/// The command line before the activity flags.
const line = [_][]const u8{ "erc", "t.gds", "--deck", "t.deck", "--intent", "i.json", "--reference", "r.sp", "--currents", "c.json" };

// ---- private ----

/// Writes the rail (20 µm × 1 µm met1, VDD at 5 µm, loads at 12, 14 and
/// 18 µm to poly stubs `n<µm>`) and its files into `dir`.
fn written(arena: Allocator, dir: std.Io.Dir) !void {
    const cells = [_]gds.Structure{.{
        .name = "TOP",
        .rects = &.{
            .{ 1, 0, .{ 0, 0, 20_000, 1000 } },
            .{ 5, 0, .{ 11_900, -100, 12_100, 100 } },
            .{ 4, 0, .{ 11_900, -400, 12_100, -50 } },
            .{ 5, 0, .{ 13_900, -100, 14_100, 100 } },
            .{ 4, 0, .{ 13_900, -400, 14_100, -50 } },
            .{ 5, 0, .{ 17_900, -100, 18_100, 100 } },
            .{ 4, 0, .{ 17_900, -400, 18_100, -50 } },
        },
        .texts = &.{ .{ 11, 0, 5000, 500, "VDD" }, .{ 14, 0, 12_000, -225, "n12" }, .{ 14, 0, 14_000, -225, "n14" }, .{ 14, 0, 18_000, -225, "n18" } },
    }};
    var bytes: std.ArrayList(u8) = .empty;
    try gds.writeLibrary(arena, &cells, &bytes);
    const files = [_][2][]const u8{ .{ "t.gds", bytes.items }, .{ "t.deck", deck }, .{ "i.json", intent }, .{ "r.sp", reference }, .{ "c.json", currents }, .{ "d.vcd", dump } };
    for (files) |f| try dir.writeFile(testing.io, .{ .sub_path = f[0], .data = f[1] });
}

/// Runs `line` and `extra` in `dir`.
fn ran(arena: Allocator, dir: std.Io.Dir, extra: []const []const u8) !struct { u8, []const u8, []const u8 } {
    return main.runIn(arena, dir, try std.mem.concat(arena, []const u8, &.{ &line, extra }));
}

/// Fails, printing the run, unless `text` holds `want`.
fn expectHas(r: struct { u8, []const u8, []const u8 }, text: []const u8, want: []const u8) !void {
    if (std.mem.indexOf(u8, text, want) != null) return;
    std.debug.print("exit {d}\nstdout:\n{s}\nstderr:\n{s}\nwanted: {s}\n", .{ r[0], r[1], r[2], want });
    return error.TestUnexpectedResult;
}

/// A JSON number as f64, integer or float; NaN for anything else.
fn number(v: std.json.Value) f64 {
    return switch (v) {
        .integer => |i| @floatFromInt(i),
        .float => |f| f,
        else => std.math.nan(f64),
    };
}

// ---- tests ----

test "erc --vcd prints each instance's worst drop and the feed's peak and di/dt, by hand" {
    // Oracle: hand-worked on the tapped wire (tests/gpurify/erc_dynamic.zig):
    // the taps 0.25, 0.5 and 1 Ω from the feed at 10 µm, static drops
    // 0.75, 1.25 and 1.5 mV; r14's toggle at 300 ps peaks at 120 mA at 350
    // ps, dropping the taps 30, 60 and 60 mV, each tap's worst: 30.75,
    // 61.25, 61.5 mV. The feed delivers 3000 + 120 000 µA then, climbing
    // 2400 µA/ps from the step after 300 ps (steps of 50/64 ps).
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try written(arena, tmp.dir);
    const r = try ran(arena, tmp.dir, &.{ "--vcd", "d.vcd" });
    try expectHas(r, r[1],
        \\dynamic ir drop dyn: 3 loads, 1 feeds
        \\  load xdut.r12 at (12000 nm, 500 nm) 30.75 mV at 350 ps
        \\  load xdut.r14 at (14000 nm, 500 nm) 61.25 mV at 350 ps
        \\  load xdut.r18 at (18000 nm, 500 nm) 61.5 mV at 350 ps
        \\  feed at (10000 nm, 500 nm) 123000 uA at 350 ps, 2400 uA/ps at 300.78125 ps
        \\
    );
    try testing.expectEqual(0, r[0]);
}

test "erc --windows and --format json: the dynamic key carries the window's drops" {
    // Oracle: hand-worked: r14's 6 000 000 µA·ps over 500 to 700 ps peaks
    // at 60 mA at 600 ps; r12 and r18 switch in phase at 50 ps (80 and 40
    // mA), dropping the taps 30, 40 and 60 mV: worst 30.75, 41.25 and 61.5
    // mV, all at 50 ps; the JSON's fixed6 values those numbers.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try written(arena, tmp.dir);
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "w.txt", .data = "xdut.r14 500ps 200ps\n" });
    const r = try ran(arena, tmp.dir, &.{ "--windows", "w.txt", "--format", "json" });
    try expectHas(r, r[1],
        \\"dynamic":{"rule":"dyn","loads":[{"instance":"xdut.r12","at":
    );
    const doc = try std.json.parseFromSliceLeaky(std.json.Value, arena, r[1], .{});
    const loads = doc.object.get("dynamic").?.object.get("loads").?.array.items;
    const want = [_]struct { []const u8, f64 }{ .{ "xdut.r12", 30.75 }, .{ "xdut.r14", 41.25 }, .{ "xdut.r18", 61.5 } };
    try testing.expectEqual(want.len, loads.len);
    for (loads, want) |l, w| {
        try testing.expectEqualStrings(w[0], l.object.get("instance").?.string);
        try testing.expectApproxEqAbs(w[1], number(l.object.get("drop").?.object.get("value").?), 1e-6);
        try testing.expectApproxEqAbs(@as(f64, 50), number(l.object.get("time").?.object.get("value").?), 1e-6);
    }
    try testing.expectEqual(0, r[0]);
}

test "--dynamic-waves writes the worst node's drop per step beside the report" {
    // Oracle: hand-worked: one probe (VDD's worst node, 61.5 mV at 350 ps);
    // a row per 50/64 ps step to the 1000 ps window, 1281 rows; the row at
    // 350 ps reads 61.5 mV.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try written(arena, tmp.dir);
    const r = try ran(arena, tmp.dir, &.{ "--vcd", "d.vcd", "--dynamic-waves", "waves.txt" });
    try testing.expectEqual(0, r[0]);
    const text = try tmp.dir.readFileAlloc(testing.io, "waves.txt", arena, .unlimited);
    try testing.expect(std.mem.startsWith(u8, text, "gpurify-dynamic-waves 1\nrule dyn\nprobe 0 "));
    var rows: u32 = 0;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |l| {
        if (l.len == 0 or l[0] < '0' or l[0] > '9') continue;
        rows += 1;
        if (std.mem.startsWith(u8, l, "350 ")) try testing.expectApproxEqRel(61.5, try std.fmt.parseFloat(f64, l[4..]), 1e-9);
    }
    try testing.expectEqual(1281, rows);
}

test "activity naming no instance of --currents, an FSDB, and activity without currents are refused" {
    // Oracle: the coded contract (catalog ERC-E11, docs/src/reference/cli.md):
    // a window row of no simulated instance E4008 and a dump named .fsdb
    // E4001, each the ERC stage's refusal in the summary, exit 1, as every
    // --currents refusal; --vcd without --currents a usage error before
    // anything is read.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try written(arena, tmp.dir);
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "w.txt", .data = "xdut.r99 0ps 10ps\n" });
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "d.fsdb", .data = dump });
    const stray = try ran(arena, tmp.dir, &.{ "--windows", "w.txt" });
    try expectHas(stray, stray[1], "erc: refused, E4008: the --windows row xdut.r99 names no instance of --currents\n");
    try testing.expectEqual(1, stray[0]);
    const fsdb = try ran(arena, tmp.dir, &.{ "--vcd", "d.fsdb" });
    try expectHas(fsdb, fsdb[1], "erc: refused, E4001: --vcd d.fsdb");
    try testing.expectEqual(1, fsdb[0]);
    const bare = try main.runIn(arena, tmp.dir, &.{ "erc", "t.gds", "--deck", "t.deck", "--intent", "i.json", "--vcd", "d.vcd" });
    try expectHas(bare, bare[2], "--vcd and --windows need --currents");
    try testing.expect(bare[0] != 0);
}
