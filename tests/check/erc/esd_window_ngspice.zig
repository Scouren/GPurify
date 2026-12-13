//! The ESD design window (`esd_window`, catalog ERC-C8, report E12)
//! against an ngspice transient on the same pad network. Built only with
//! `-Dngspice-tests=true` or `-Dcomparison-tests=true`, and then it fails,
//! never skips, when `ngspice` is not on `PATH`.
//!
//! The network is esd_window.zig's three 1 µm strips written by hand as
//! resistors between the points that matter (the down clamp at 2 µm, the
//! protected devices at 6 µm, the pad's and each supply's centre at
//! 10 µm, the rail clamp at 14 µm), each from its layer's sheet resistance
//! and length. Each clamp is the deck's model as a snapback switch: an
//! `sw` switch that closes when the voltage across the clamp reaches its
//! trigger and opens below half its holding voltage, in series with the
//! holding voltage and the clamp resistance, with 1 MΩ of leakage across
//! it (an open clamp holds nothing). The stress current ramps from 0 to
//! 10 µA over 1 ms (the clamps trigger on the way, the protected devices
//! seeing the trigger), then to the full current at 2 ms, held to 3 ms.
//! ngspice integrates the switches' states in time; it shares nothing
//! with the engine's static solve but the network and the model. Held to
//! the ledger `tests/xcheck/esd_window.tsv` (values.zig).
//!
//! Contents: tests only.

const std = @import("std");
const Allocator = std.mem.Allocator;
const testing = std.testing;
const values = @import("../../foundry/values.zig");
const Problems = @import("../../foundry/ledger.zig").Problems;
const fixture = @import("fixture.zig");
const esd_window = @import("esd_window.zig");
const gpa = testing.allocator;
const io = testing.io;

/// One `esd_window` row's clamp voltages, V: the down clamp's, then the
/// rail clamp's.
const Row = struct {
    name: []const u8,
    holding: [2]f64,
    trigger: [2]f64,
};

const rows = [_]Row{
    .{ .name = "win", .holding = .{ 0.7, 1.5 }, .trigger = .{ 0.7, 6.0 } },
    .{ .name = "trig", .holding = .{ 0.7, 2.0 }, .trigger = .{ 5.0, 6.0 } },
};

/// The supplies the current leaves by, each grounded at its centre.
const sinks = [_][]const u8{ "vss", "vdd" };

/// The stress current, A, and each clamp's resistance, Ω (its switch's
/// 1 Ω on-resistance included).
const current_a: f64 = 1.33;
const clamp_ohms: f64 = 2;

/// Each strip's sheet resistance (esd_process's `pex` lines), Ω/sq, and
/// the 4 µm between neighbouring points on a 1 µm strip, in squares.
const sheet = [3]f64{ 0.0625, 0.125, 0.0625 };
const squares: f64 = 4;

/// Relative tolerances. Settled: the leakage across the on clamps takes
/// under 4 µA of 1.33 A, and the solve's reltol is 1e-6. The peak: the
/// pad rises 10 mV per µs through the open clamp's 1 MΩ, and the step is
/// at most 0.1 µs, so the switch closes within 1 mV of its trigger.
const settled_tolerance = 1e-5;
const peak_tolerance = 5e-4;

// ---- private ----

/// `row` with the current leaving by `sink`, as an ngspice batch deck that
/// prints `prot_end`, `up_end` (each protected device's voltage at 3 ms)
/// and `prot_peak` (`prot`'s highest), V.
fn deck(arena: Allocator, row: Row, sink: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    try out.print(arena, "* esd window {s} into {s}\ni0 0 pad10 pwl(0 0 1m 10u 2m {e} 3m {e})\n", .{ row.name, sink, current_a, current_a });
    for ([_][]const u8{ "pad", "vss", "vdd" }, sheet) |strip, rs| {
        for ([_][2]u32{ .{ 2, 6 }, .{ 6, 10 }, .{ 10, 14 } }) |x| try out.print(arena, "r{s}{d} {s}{d} {s}{d} {e}\n", .{ strip, x[0], strip, x[0], strip, x[1], rs * squares });
        try out.print(arena, "c{s} {s}10 0 1p\n", .{ strip, strip });
    }
    try out.print(arena, "vsink {s}10 0 0\n", .{sink});
    // The down clamp from the pad to VSS at 2 µm, the rail clamp from VSS
    // to VDD at 14 µm: each the way the stress current crosses it.
    const ends = [2][2][]const u8{ .{ "pad2", "vss2" }, .{ "vss14", "vdd14" } };
    for (ends, row.holding, row.trigger, 0..) |e, hold, trig, k| {
        const vt = (trig + hold / 2) / 2;
        try out.print(arena, ".model sw{d} sw vt={e} vh={e} ron=1 roff=1e9\n", .{ k, vt, trig - vt });
        try out.print(arena, "s{d} {s} x{d} {s} {s} sw{d}\nv{d} x{d} y{d} {e}\nrc{d} y{d} {s} {e}\nrl{d} {s} {s} 1e6\n", .{ k, e[0], k, e[0], e[1], k, k, k, k, hold, k, k, e[1], clamp_ohms - 1, k, e[0], e[1] });
    }
    try out.appendSlice(arena,
        \\.options reltol=1e-6
        \\.control
        \\set numdgt=12
        \\tran 0.1u 3m
        \\let dprot = v(pad6) - v(vss6)
        \\let dup = v(pad6) - v(vdd6)
        \\meas tran prot_peak max dprot
        \\meas tran prot_end find dprot at=3m
        \\meas tran up_end find dup at=3m
        \\print prot_peak prot_end up_end
        \\.endc
        \\.end
        \\
    );
    return out.items;
}

/// The value ngspice printed as `key = value` (a `meas` line goes on
/// with `at= time`).
fn printed(stdout: []const u8, key: []const u8) !f64 {
    var lines = std.mem.splitScalar(u8, stdout, '\n');
    while (lines.next()) |line| {
        const eq = std.mem.indexOfScalar(u8, line, '=') orelse continue;
        if (!std.mem.eql(u8, std.mem.trim(u8, line[0..eq], " \t"), key)) continue;
        var words = std.mem.tokenizeAny(u8, line[eq + 1 ..], " \t\r");
        return std.fmt.parseFloat(f64, words.next() orelse return error.TestNotPrinted);
    }
    std.debug.print("{s} not printed:\n{s}\n", .{ key, stdout });
    return error.TestNotPrinted;
}

/// The engine's value, mV, of the finding at `xy` whose limit is 1 mV (the
/// failure voltage `engine` states for every protected device); null when
/// there is none.
fn found(ran: fixture.Ran, row: []const u8, xy: [2]i64) ?f64 {
    for (ran.findings) |f| {
        if (!std.mem.eql(u8, f.id, row) or f.at[0] != xy[0] or f.at[1] != xy[1]) continue;
        const limit = f.limit orelse continue;
        if (limit.float() == 1) return f.measured.float();
    }
    return null;
}

/// esd_window.zig's pad with `rows` stated, every failure voltage 1 mV so
/// each protected device reports its worst voltage across and each
/// snapback clamp its trigger.
fn engine(arena: Allocator) !fixture.Ran {
    var text: std.ArrayList(u8) = .empty;
    for (rows) |r| try text.print(arena, "rule {s} esd_window(pad; clamps: [\"down\", \"rail\"], current: {d}mA, clamp_resistance: {d}ohm, holding: [{d}mV, {d}mV], trigger: [{d}mV, {d}mV], protected: [\"prot\", \"prot_up\"], failure: [1mV, 1mV])\n", .{ r.name, current_a * 1000, clamp_ohms, r.holding[0] * 1000, r.holding[1] * 1000, r.trigger[0] * 1000, r.trigger[1] * 1000 });
    const f = try esd_window.window(arena, "erc/esd_window/ngspice", text.items, &.{});
    return fixture.run(arena, &f);
}

test "ngspice differential: the ESD window's protected-device voltages and snapback trigger" {
    // Oracle: differential against an ngspice transient of the same pad
    // network with each clamp a snapback switch (the module doc), row by
    // row of tests/xcheck/esd_window.tsv: each protected device's worst
    // settled voltage across over the two supplies, to
    // `settled_tolerance`; and for a snapback down clamp, `prot`'s peak
    // while the stress current ramps, which is the voltage the clamp
    // triggers at, to `peak_tolerance`.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var root = try std.Io.Dir.cwd().openDir(io, @import("paths").root, .{});
    defer root.close(io);
    const rel = "tests/xcheck/esd_window.tsv";
    var problems: Problems = .empty;
    const ledger = try values.read(a, rel, try root.readFileAlloc(io, rel, a, .unlimited), &problems);
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const ran = try engine(a);
    var measured: std.ArrayList(values.Measured) = .empty;
    for (rows) |row| {
        // Per quantity, the highest over the two supplies, mV.
        var theirs: [3]f64 = @splat(0);
        for (sinks) |sink| {
            const name = try std.fmt.allocPrint(a, "{s}_{s}.cir", .{ row.name, sink });
            try tmp.dir.writeFile(io, .{ .sub_path = name, .data = try deck(a, row, sink) });
            const out = try std.process.run(a, io, .{ .argv = &.{ "ngspice", "-b", name }, .cwd = .{ .dir = tmp.dir } });
            for ([_][]const u8{ "prot_end", "up_end", "prot_peak" }, &theirs) |key, *t| t.* = @max(t.*, 1000 * try printed(out.stdout, key));
        }
        const ours = [3]?f64{ found(ran, row.name, .{ 5900, -2100 }), found(ran, row.name, .{ 5900, 900 }), found(ran, row.name, .{ 1900, -2100 }) };
        const keys = [3][]const u8{ "prot", "prot_up", "trigger" };
        const snapback = row.trigger[0] > row.holding[0];
        for (keys, theirs, ours, 0..) |key, want, got, k| {
            if (k == 2 and !snapback) continue;
            try measured.append(a, .{
                .key = try std.fmt.allocPrint(a, "{s} ngspice {s}", .{ row.name, key }),
                .want = want,
                .tolerance = if (k == 2) peak_tolerance else settled_tolerance,
                .got = if (got) |g| .{ .value = g } else .{ .refused = "no finding" },
            });
        }
    }
    try values.judgeInto(a, rel, ledger, measured.items, &problems);
    for (measured.items) |m| if (problems.items.len != 0) std.debug.print("{s}: theirs {d} ours {any}\n", .{ m.key, m.want, m.got });
    for (problems.items) |p| std.debug.print("{s}\n", .{p});
    try testing.expectEqualDeep(@as([]const []const u8, &.{}), problems.items);
}
