//! ERC-E11 through the real readers and engine, as `erc --currents --vcd
//! --windows --dynamic-waves` runs it: erc_currents.zig's drawn VDD rail
//! with three resistor loads and their simulated currents, a `dynamic`
//! intent, and a VCD dump or a timing-window table placing the loads'
//! pulses (gpurify/checks_erc.zig); the report's load and feed tables in
//! text and JSON (gpurify/export/dynamic.zig), the wave table, and the
//! refusals, each naming its code. The walk's own laws are
//! tests/check/erc/rlc_laws.zig's and dynamic_rlc.zig's.

const std = @import("std");
const Allocator = std.mem.Allocator;
const testing = std.testing;
const gpurify = @import("gpurify");
const harness = @import("harness.zig");
const Fixture = harness.Fixture;
const Layout = harness.Layout;
const exported = gpurify.@"export";

/// erc_currents.zig's process (met1 0.125 Ω/sq) and one plain
/// `dynamic_ir_drop` row: with activity every row walks the RLC circuit.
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

/// VDD at 1.8 V switching a quarter of 1000 ps cycles as 100 ps pulses,
/// no decap, a 1 V limit no node reaches.
const intent =
    \\{"temperature_c":85,"domains":{"core":{"voltage_mv":1800}},"supplies":[{"net":"VDD","domain":"core","role":"power"}],
    \\ "limits":[{"net":"VDD","budget_current_ua":3000,"dynamic":{"max_drop_mv":1000,"toggle_rate":0.25,"clock_period_ps":1000,"rise_time_ps":100,"decap_pf":0}}]}
;

/// The schematic: three loads from VDD to their own far ends.
const reference = ".subckt top VDD n12 n14 n18\nR12 VDD n12 load\nR14 VDD n14 load\nR18 VDD n18 load\n.ends\n";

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

/// One load's report: its instance, worst drop (mV) and when (ps).
const Load = struct { instance: []const u8, mv: f64, ps: f64 };

// ---- private ----

/// The loads at 12, 14 and 18 µm on a 20 µm × 1 µm rail fed at its
/// centre, each far end a poly stub `n<µm>`.
fn rail(arena: Allocator) !Layout {
    var l: Layout = .{};
    try l.rect(arena, "met1", 0, 0, 20_000, 1000);
    try l.label(arena, "met1_text", 5000, 500, "VDD");
    for ([_]i64{ 12_000, 14_000, 18_000 }) |x| {
        try l.rect(arena, "mk", x - 100, -100, x + 100, 100);
        try l.rect(arena, "poly", x - 100, -400, x + 100, -50);
        try l.label(arena, "poly_text", x, -225, try std.fmt.allocPrint(arena, "n{d}", .{@divTrunc(x, 1000)}));
    }
    return l;
}

/// erc_currents.zig's testbench file: r12, r14 and r18 drawing 1000, 1500
/// and 500 µA from VDD.
fn currents(arena: Allocator) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    try out.appendSlice(arena,
        \\{"format": "espice-emir/1", "deck": "tb.sp", "variant": {"kind": "nominal"}, "analysis": "tran", "temp": 125,
        \\ "window": [1e-06, 3e-06], "em_recovery": 1, "terminals": [
        \\  {"instance": "rbias", "model": "r", "terminal": "p", "net": "vb", "avg": 1e-3, "em_avg": 1e-3, "rms": 1e-3, "peak": 1e-3}
    );
    for ([_][]const u8{ "r12", "r14", "r18" }, [_][]const u8{ "n12", "n14", "n18" }, [_]f64{ 1000.0, 1500.0, 500.0 }) |name, far, u| {
        const a = u * 1e-6;
        try out.print(arena, ",\n  {{\"instance\": \"xdut.{s}\", \"model\": \"load\", \"terminal\": \"p\", \"net\": \"vdd\", \"avg\": {e}, \"em_avg\": {e}, \"rms\": {e}, \"peak\": {e}}}", .{ name, a, a, a, a });
        try out.print(arena, ",\n  {{\"instance\": \"xdut.{s}\", \"model\": \"load\", \"terminal\": \"n\", \"net\": \"xdut.{s}\", \"avg\": {e}, \"em_avg\": {e}, \"rms\": {e}, \"peak\": {e}}}", .{ name, far, -a, a, a, a });
    }
    try out.appendSlice(arena, "\n ], \"sources\": []}\n");
    return out.items;
}

/// One ERC run of the rail with its currents, `vcd` and `windows`.
fn ercRun(arena: Allocator, vcd: ?[]const u8, windows: ?[]const u8, waves: bool) !gpurify.Run {
    var f: Fixture = .init("erc/dynamic", &.{"ERC-E11"}, deck, .{ .erc = true });
    f.layout = try rail(arena);
    f.intent = intent;
    f.reference = reference;
    f.currents = try currents(arena);
    f.vcd = vcd;
    f.windows = windows;
    f.dynamic_waves = waves;
    return harness.run(arena, &f);
}

/// A run whose ERC stage ran and walked the RLC row.
fn expectWalked(ran: *const gpurify.Run) !void {
    if (ran.summary.erc != .ran or !ran.outputs.dynamic.solved) {
        std.debug.print("erc: {any}, walked: {}\n", .{ ran.summary.erc, ran.outputs.dynamic.solved });
        return error.TestUnexpectedResult;
    }
}

/// The ERC stage's refusal; fails unless it refused saying `cause`.
fn expectRefused(ran: *const gpurify.Run, cause: []const u8) !void {
    switch (ran.summary.erc) {
        .refused => |why| if (std.mem.indexOf(u8, why, cause) == null) {
            std.debug.print("refused: {s}\nwanted: {s}\n", .{ why, cause });
            return error.TestUnexpectedResult;
        },
        else => {
            std.debug.print("erc: {any}, wanted refused: {s}\n", .{ ran.summary.erc, cause });
            return error.TestUnexpectedResult;
        },
    }
}

/// Fails unless the run's load table is `want`, in instance order, each
/// drop within 1e-9 relative (the static solve's) and each time exact.
fn expectLoads(ran: *const gpurify.Run, want: []const Load) !void {
    const d = &ran.outputs.dynamic;
    try testing.expectEqual(want.len, d.load_mv.items.len);
    for (want) |w| {
        const k = for (d.load_instance.items, 0..) |id, k| {
            if (std.mem.eql(u8, ran.loaded.strings.resolve(id.?), w.instance)) break k;
        } else return error.TestNoLoad;
        try testing.expectApproxEqRel(w.mv, d.load_mv.items[k], 1e-9);
        try testing.expectEqual(w.ps, d.load_ps.items[k]);
    }
}

/// The text between the first `open` in `line` and the `close` after it.
fn between(line: []const u8, open: []const u8, close: []const u8) ?[]const u8 {
    const a = (std.mem.indexOf(u8, line, open) orelse return null) + open.len;
    const b = std.mem.indexOfPos(u8, line, a, close) orelse return null;
    return line[a..b];
}

/// A JSON number as f64, integer or float.
fn number(v: std.json.Value) f64 {
    return switch (v) {
        .integer => |i| @floatFromInt(i),
        .float => |f| f,
        else => std.math.nan(f64),
    };
}

// ---- tests ----

test "a VCD dump times each instance's pulses: worst drops, feed peak and di/dt by hand" {
    // Oracle: hand-worked on the tapped wire (erc_currents.zig): from the
    // feed at 10 µm the taps at 12, 14 and 18 µm sit 0.25, 0.5 and 1 Ω
    // away, sharing the path, with static drops 0.75, 1.25 and 1.5 mV.
    // Each event moves Q = I · 1000 ps / 0.25 as a 100 ps triangle peaking
    // at 80 I: r12 80 mA at 150 and 650 ps, r14 120 mA at 350 ps (its
    // dump toggles), r18 40 mA at 50 ps (not in the dump: in phase at 0).
    // No capacitance: the drop follows the currents, and the pulses never
    // overlap. At 350 ps r14's 120 mA drops the taps 30, 60 and 60 mV, the
    // worst of each: 30.75, 61.25 and 61.5 mV. The feed delivers 3000 +
    // 120 000 µA then, and its current climbs 120 000 µA in 50 ps, 2400
    // µA/ps, first on the step after 300 ps. The loads' far ends, held as
    // the currents' sinks on nets with no `dynamic` limit, are no feeds.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const ran = try ercRun(arena, dump, null, false);
    try expectWalked(&ran);
    try expectLoads(&ran, &.{
        .{ .instance = "xdut.r12", .mv = 30.75, .ps = 350 },
        .{ .instance = "xdut.r14", .mv = 61.25, .ps = 350 },
        .{ .instance = "xdut.r18", .mv = 61.5, .ps = 350 },
    });
    const d = &ran.outputs.dynamic;
    try testing.expectEqual(@as(usize, 1), d.feed_ua.items.len);
    try testing.expectApproxEqRel(123_000.0, d.feed_ua.items[0], 1e-9);
    try testing.expectEqual(@as(f64, 350), d.feed_ps.items[0]);
    try testing.expectApproxEqRel(2400.0, d.feed_slew.items[0], 1e-9);
    try testing.expectEqual(@as(f64, 300 + 50.0 / 64.0), d.feed_slew_ps.items[0]);
}

test "a window table spreads its instance's charge over the window; the rest switch in phase" {
    // Oracle: hand-worked as above: r14's 6 000 000 µA·ps over a 200 ps
    // window from 500 ps peaks at 60 mA at 600 ps; r12 (80 mA) and r18 (40
    // mA) peak together at 50 ps, dropping the taps 30, 40 and 60 mV, more
    // than r14 alone at 600 ps (15, 30, 30): worst 30.75, 41.25 and 61.5 mV,
    // all at 50 ps.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const ran = try ercRun(arena, null, "# instance start width\nxdut.r14 500ps 200ps\n", false);
    try expectWalked(&ran);
    try expectLoads(&ran, &.{
        .{ .instance = "xdut.r12", .mv = 30.75, .ps = 50 },
        .{ .instance = "xdut.r14", .mv = 41.25, .ps = 50 },
        .{ .instance = "xdut.r18", .mv = 61.5, .ps = 50 },
    });
}

test "the text and JSON reports print the load and feed tables the run holds" {
    // Oracle: the run's own `DynamicOut`, read back from each report: every
    // load line's instance, drop and time parse to its row's exact f64s,
    // the JSON `dynamic` key's loads and feed likewise; a run without an
    // RLC row writes neither (no `dynamic` key, no table line).
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const ran = try ercRun(arena, dump, null, false);
    try expectWalked(&ran);
    const d = &ran.outputs.dynamic;
    const strings = &ran.loaded.strings;
    var text: std.Io.Writer.Allocating = .init(arena);
    try exported.dynamic.writeText(&text.writer, strings, d);
    var lines = std.mem.splitScalar(u8, text.written(), '\n');
    try testing.expectEqualStrings("dynamic ir drop dyn: 3 loads, 1 feeds", lines.next().?);
    for (d.load_instance.items, d.load_mv.items, d.load_ps.items) |id, mv, ps| {
        const line = lines.next().?;
        try testing.expectEqualStrings(strings.resolve(id.?), between(line, "load ", " at").?);
        try testing.expectEqual(mv, try std.fmt.parseFloat(f64, between(line, " nm) ", " mV").?));
        try testing.expectEqual(ps, try std.fmt.parseFloat(f64, between(line, " mV at ", " ps").?));
    }
    const feed = lines.next().?;
    try testing.expectEqual(d.feed_ua.items[0], try std.fmt.parseFloat(f64, between(feed, " nm) ", " uA").?));
    try testing.expectEqual(d.feed_slew.items[0], try std.fmt.parseFloat(f64, between(feed, " ps, ", " uA/ps").?));

    const header: exported.Header = .{ .tool_version = "t", .deck_path = "d", .layout_path = "l" };
    const o = &ran.outputs;
    const layers = &ran.loaded.deck.deck.layers;
    var json: std.Io.Writer.Allocating = .init(arena);
    try exported.json.writeReportExtra(&json.writer, &header, strings, layers, ran.loaded.grid, &o.violations, &o.waived, o.runs.items, o.run_domain.items, o.refusals.items, ran.summary, .{ .dynamic = d });
    const doc = try std.json.parseFromSliceLeaky(std.json.Value, arena, json.written(), .{});
    const dynamic = doc.object.get("dynamic").?.object;
    try testing.expectEqualStrings("dyn", dynamic.get("rule").?.string);
    const loads = dynamic.get("loads").?.array.items;
    try testing.expectEqual(d.load_mv.items.len, loads.len);
    for (loads, d.load_instance.items, d.load_mv.items, d.load_ps.items) |l, id, mv, ps| {
        try testing.expectEqualStrings(strings.resolve(id.?), l.object.get("instance").?.string);
        try testing.expectApproxEqAbs(mv, number(l.object.get("drop").?.object.get("value").?), 1e-6);
        try testing.expectApproxEqAbs(ps, number(l.object.get("time").?.object.get("value").?), 1e-6);
    }
    const feeds = dynamic.get("feeds").?.array.items;
    try testing.expectApproxEqAbs(d.feed_ua.items[0], number(feeds[0].object.get("current").?.object.get("value").?), 1e-6);
    try testing.expectApproxEqAbs(d.feed_slew.items[0], number(feeds[0].object.get("slew").?.object.get("value").?), 1e-6);

    // No RLC walk: the report as before.
    var plain = d.*;
    plain.solved = false;
    var none: std.Io.Writer.Allocating = .init(arena);
    try exported.dynamic.writeText(&none.writer, strings, &plain);
    try testing.expectEqual(@as(usize, 0), none.written().len);
    var before: std.Io.Writer.Allocating = .init(arena);
    try exported.json.writeReport(&before.writer, &header, strings, layers, ran.loaded.grid, &o.violations, &o.waived, o.runs.items, o.run_domain.items, o.refusals.items, ran.summary);
    var after: std.Io.Writer.Allocating = .init(arena);
    try exported.json.writeReportExtra(&after.writer, &header, strings, layers, ran.loaded.grid, &o.violations, &o.waived, o.runs.items, o.run_domain.items, o.refusals.items, ran.summary, .{ .dynamic = &plain });
    try testing.expectEqualStrings(before.written(), after.written());
}

test "the wave table follows the worst node step by step and reads back as the walk" {
    // Oracle: hand-worked and the run's own load table: VDD's worst node
    // is r18's tap's side of the rail, 61.5 mV at 350 ps; the table has a
    // row per step from 0 to the 1000 ps window (1280 steps of 50/64 ps),
    // each row's time the step's, and its largest drop is the load table's
    // worst, at 350 ps; at 0 ps the drop is the static 1.5 mV.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const ran = try ercRun(arena, dump, null, true);
    try expectWalked(&ran);
    const d = &ran.outputs.dynamic;
    try testing.expectEqual(@as(u32, 1), d.probeCount());
    var text: std.Io.Writer.Allocating = .init(arena);
    try exported.dynamic.writeWaves(&text.writer, &ran.loaded.strings, d);
    var lines = std.mem.splitScalar(u8, text.written(), '\n');
    try testing.expectEqualStrings("gpurify-dynamic-waves 1", lines.next().?);
    try testing.expectEqualStrings("rule dyn", lines.next().?);
    try testing.expect(std.mem.startsWith(u8, lines.next().?, "probe 0 "));
    try testing.expect(std.mem.startsWith(u8, lines.next().?, "#"));
    var rows: u32 = 0;
    var worst: f64 = 0.0;
    var worst_ps: f64 = 0.0;
    while (lines.next()) |line| {
        if (line.len == 0) continue;
        var words = std.mem.splitScalar(u8, line, ' ');
        const t = try std.fmt.parseFloat(f64, words.next().?);
        const mv = try std.fmt.parseFloat(f64, words.next().?);
        try testing.expectEqual(@as(f64, @floatFromInt(rows)) * (50.0 / 64.0), t);
        if (rows == 0) try testing.expectApproxEqRel(1.5, mv, 1e-9);
        if (mv > worst) {
            worst = mv;
            worst_ps = t;
        }
        rows += 1;
    }
    try testing.expectEqual(@as(u32, 1281), rows);
    try testing.expectApproxEqRel(61.5, worst, 1e-9);
    try testing.expectEqual(@as(f64, 350), worst_ps);
}

test "a name the currents lack, a malformed dump and an FSDB refuse the stage by code" {
    // Oracle: the coded contract (switching.zig `placeInto`, ingest/vcd.zig,
    // gpurify/checks_erc.zig): a dump scope no simulated instance carries
    // E4007, a window row E4008, a dump that is not VCD its reader's code,
    // and a dump named .fsdb E4001 before it is read.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const stray = try std.mem.replaceOwned(u8, arena, dump, "module r14", "module r99");
    try expectRefused(&try ercRun(arena, stray, null, false), "E4007: the --vcd scope xdut.r99 names no instance of --currents");
    try expectRefused(&try ercRun(arena, null, "xdut.r99 0ps 10ps\n", false), "E4008: the --windows row xdut.r99 names no instance of --currents");
    try expectRefused(&try ercRun(arena, "#10\n1!\n", null, false), "E4002: `#10` before $enddefinitions");
    var f: Fixture = .init("erc/dynamic/fsdb", &.{"ERC-E11"}, deck, .{ .erc = true });
    f.layout = try rail(arena);
    f.intent = intent;
    f.reference = reference;
    f.currents = try currents(arena);
    f.vcd = dump;
    f.vcd_path = "dump.fsdb";
    try expectRefused(&try harness.run(arena, &f), "E4001: --vcd dump.fsdb");
}
