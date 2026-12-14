//! The ESD transient's circuit walk (`esd_transient`, catalog ERC-C8,
//! reports E13, E14) against an ngspice transient of the same network.
//! Built only with `-Dngspice-tests=true` or `-Dcomparison-tests=true`,
//! and then it fails, never skips, when `ngspice` is not on `PATH`.
//!
//! Each case is an engine `Network` written out element by element: a
//! branch as a resistor and, with inductance, an inductor in series; a
//! capacitor with its start voltage; each clamp the same snapback model as
//! a switch that closes when the voltage across the clamp reaches its
//! trigger and opens below half its holding voltage (its control read
//! through a 1 fs filter, so ngspice's switch never sees its own jump), in
//! series with its holding voltage and on resistance, mirrored for the
//! other polarity, 1 GΩ across it, and
//! its lumped thermal node as a capacitor and resistor fed the clamp's
//! power by a behavioural source. ngspice integrates the network with its
//! own variable step; the two share the network and the model only. The
//! cases: an HBM zap through two clamps in series with bus inductance and
//! self-heating; a CDM discharge through a package inductance; and, under
//! a slow rise that ngspice can resolve, two clamps in parallel (the lower
//! trigger fires and holds the other off) and two in series (the lower
//! fires first, then the other). Held to the ledger
//! `tests/xcheck/esd_transient.tsv` (values.zig).
//!
//! Contents: tests only.

const std = @import("std");
const Allocator = std.mem.Allocator;
const testing = std.testing;
const check = @import("check");
const engine = check.erc.esd.transient.engine;
const Network = engine.Network;
const values = @import("../../foundry/values.zig");
const Problems = @import("../../foundry/ledger.zig").Problems;
const gpa = testing.allocator;
const io = testing.io;

/// One compared network: its walk and the steps after which probe 0 is
/// sampled.
const Case = struct {
    name: []const u8,
    build: *const fn (n: *Network) Allocator.Error!void,
    step: f64,
    steps: u32,
    samples: []const u32,
    /// Relative tolerance on currents and rises, from the engine's step.
    tolerance: f64,
};

const cases = [_]Case{
    .{ .name = "hbm", .build = hbm, .step = 1e-6 / 4000.0, .steps = 4000, .samples = &.{ 40, 400, 2000 }, .tolerance = 5e-3 },
    .{ .name = "cdm", .build = cdm, .step = 2.2360679775e-9 / 4000.0, .steps = 4000, .samples = &.{ 358, 894 }, .tolerance = 1e-2 },
    .{ .name = "parallel", .build = parallel, .step = 1e-9, .steps = 10_000, .samples = &.{}, .tolerance = 3e-3 },
    .{ .name = "series", .build = series, .step = 1e-9, .steps = 10_000, .samples = &.{}, .tolerance = 3e-3 },
};

/// Relative tolerance on a probe's peak or sample: one ngspice step of
/// the slowest rise, or the engine's step on the fastest.
const probe_tolerance = 5e-3;

/// A clamp counts as fired when it carries more than this, A: the 1 GΩ
/// leakage at 20 V is 20 nA.
const fired_amps = 1e-6;

/// A fired flag is 0 or 1: any tolerance under 1 demands it exactly
/// (`relative` is exact against 0, and 1 against 1 is off by 0).
const flag_tolerance = 1e-9;

const down: engine.Clamp = .{ .trigger = 5, .holding = 2, .on_ohms = 1, .thermal_resistance = 2000, .heat_capacity = 1e-10 };
const rail: engine.Clamp = .{ .trigger = 6, .holding = 1.5, .on_ohms = 1, .thermal_resistance = 2000, .heat_capacity = 1e-10 };

// ---- private ----

/// 2 kV on 100 pF (1) through 1500 Ω to the pad (2), 0.5 Ω and 0.8 nH of
/// pad bus to the down clamp (3 to 4), 1.5 Ω and 1.2 nH of VSS bus to the
/// rail clamp (5 to ground); protected devices pad–VSS and pad–ground.
fn hbm(n: *Network) Allocator.Error!void {
    try n.reset(gpa, 6, 0, 0);
    n.start.items[1] = 2000;
    try n.capacitor(gpa, 1, 100e-12);
    try n.branch(gpa, 1, 2, 1500, 0);
    try n.branch(gpa, 2, 3, 0.5, 0.8e-9);
    try n.clamp(gpa, 3, 4, down);
    try n.branch(gpa, 4, 5, 1.5, 1.2e-9);
    try n.clamp(gpa, 5, 0, rail);
    for ([_][2]u32{ .{ 2, 0 }, .{ 2, 4 } }) |p| {
        try n.branch(gpa, p[0], p[1], engine.off_ohms, 0);
        try n.probe(gpa, p[0], p[1]);
    }
}

/// The die at 500 V: 10 pF of body (1) on VSS, 1 Ω and 0.8 nH of VSS bus
/// to the down clamp (2 to 3), 0.5 Ω and 0.8 nH of pad bus to the pin (4),
/// and 10 Ω and 5 nH from the pin to ground; a protected device across
/// the clamp.
fn cdm(n: *Network) Allocator.Error!void {
    try n.reset(gpa, 5, 0, 500);
    try n.capacitor(gpa, 1, 10e-12);
    try n.branch(gpa, 1, 2, 1, 0.8e-9);
    try n.clamp(gpa, 2, 3, down);
    try n.branch(gpa, 3, 4, 0.5, 0.8e-9);
    try n.branch(gpa, 4, 0, 10, 5e-9);
    try n.branch(gpa, 2, 3, engine.off_ohms, 0);
    try n.probe(gpa, 2, 3);
}

/// 20 V on 1 µF (1) through 10 kΩ to 1 nF (2), then 1 kΩ to the clamp
/// node (3): a rise of 1.5 V/µs at the triggers.
fn slow(n: *Network, vertices: u32) Allocator.Error!void {
    try n.reset(gpa, vertices, 0, 0);
    n.start.items[1] = 20;
    try n.capacitor(gpa, 1, 1e-6);
    try n.branch(gpa, 1, 2, 10_000, 0);
    try n.capacitor(gpa, 2, 1e-9);
    try n.branch(gpa, 2, 3, 1000, 0);
    try n.probe(gpa, 3, 0);
}

/// An 8 V clamp listed before a 5 V one, both from node 3 to ground.
fn parallel(n: *Network) Allocator.Error!void {
    try slow(n, 4);
    try n.clamp(gpa, 3, 0, .{ .trigger = 8, .holding = 2, .on_ohms = 1 });
    try n.clamp(gpa, 3, 0, .{ .trigger = 5, .holding = 2, .on_ohms = 1 });
}

/// A 6 V clamp from node 3 to 4, then a 5 V clamp from 4 to ground.
fn series(n: *Network) Allocator.Error!void {
    try slow(n, 5);
    try n.clamp(gpa, 3, 4, .{ .trigger = 6, .holding = 2, .on_ohms = 1 });
    try n.clamp(gpa, 4, 0, .{ .trigger = 5, .holding = 2, .on_ohms = 1 });
}

fn node(arena: Allocator, n: *const Network, v: u32) ![]const u8 {
    return if (v == n.ground) "0" else std.fmt.allocPrint(arena, "n{d}", .{v});
}

/// `n` as an ngspice batch deck walked over `c`'s window, printing per
/// clamp `ipk<k>` and `ipr<k>` (its two directions' peak currents, A) and
/// `rise<k>` (K), per probe `pk<k>` (V), and probe 0 at each sample time
/// as `s<k>`.
fn deck(arena: Allocator, n: *const Network, c: Case) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    try out.print(arena, "* esd transient {s}\n", .{c.name});
    for (n.cap_vertex.items, n.cap_farads.items, 0..) |v, f, k| try out.print(arena, "c{d} {s} 0 {e} ic={e}\n", .{ k, try node(arena, n, v), f, n.start.items[v] });
    for (n.branch_from.items, n.branch_to.items, n.branch_ohms.items, n.branch_henries.items, 0..) |a, b, r, l, k| {
        if (l == 0) {
            try out.print(arena, "r{d} {s} {s} {e}\n", .{ k, try node(arena, n, a), try node(arena, n, b), r });
        } else {
            try out.print(arena, "r{d} {s} m{d} {e}\nl{d} m{d} {s} {e} ic=0\n", .{ k, try node(arena, n, a), k, r, k, k, try node(arena, n, b), l });
        }
    }
    for (n.clamp_from.items, n.clamp_to.items, n.clamp_model.items, 0..) |a, b, m, k| {
        const na = try node(arena, n, a);
        const nb = try node(arena, n, b);
        const vt = (m.trigger + m.holding / 2) / 2;
        try out.print(arena, "vs{d} {s} x{d} 0\ne{d} k{d} 0 {s} {s} 1\nrk{d} k{d} f{d} 1\nck{d} f{d} 0 1f ic=0\n", .{ k, na, k, k, k, na, nb, k, k, k, k, k });
        try out.print(arena, ".model sw{d} sw vt={e} vh={e} ron=1e-3 roff=1e12\ns{d} x{d} y{d} f{d} 0 sw{d}\n", .{ k, vt, m.trigger - vt, k, k, k, k, k });
        try out.print(arena, "vh{d} y{d} z{d} {e}\nron{d} z{d} {s} {e}\nrl{d} {s} {s} {e}\n", .{ k, k, k, m.holding, k, k, nb, m.on_ohms - 1e-3, k, na, nb, engine.off_ohms });
        // The mirror branch from b to a: the clamp is symmetric.
        try out.print(arena, "vr{d} {s} xr{d} 0\ner{d} kr{d} 0 {s} {s} 1\nrkr{d} kr{d} fr{d} 1\nckr{d} fr{d} 0 1f ic=0\n", .{ k, nb, k, k, k, nb, na, k, k, k, k, k });
        try out.print(arena, "sr{d} xr{d} yr{d} fr{d} 0 sw{d}\nvhr{d} yr{d} zr{d} {e}\nronr{d} zr{d} {s} {e}\n", .{ k, k, k, k, k, k, k, k, m.holding, k, k, na, m.on_ohms - 1e-3 });
        if (m.heat_capacity > 0) {
            try out.print(arena, "bh{d} 0 th{d} i=abs((v({s})-v({s}))*(i(vs{d})-i(vr{d})+(v({s})-v({s}))/{e}))\ncth{d} th{d} 0 {e} ic=0\nrth{d} th{d} 0 {e}\n", .{ k, k, na, nb, k, k, na, nb, engine.off_ohms, k, k, m.heat_capacity, k, k, m.thermal_resistance });
        }
    }
    try out.print(arena, ".options reltol=1e-6\n.control\nset numdgt=12\ntran {e} {e} 0 {e} uic\n", .{ c.step, c.step * @as(f64, @floatFromInt(c.steps)), c.step / 4 });
    for (n.probe_from.items, n.probe_to.items, 0..) |a, b, k| {
        // ngspice has no vector for the ground.
        const minus = if (b == n.ground) "" else try std.fmt.allocPrint(arena, " - v({s})", .{try node(arena, n, b)});
        try out.print(arena, "let d{d} = v({s}){s}\nmeas tran pk{d} max d{d}\n", .{ k, try node(arena, n, a), minus, k, k });
    }
    for (c.samples, 0..) |at, k| try out.print(arena, "meas tran s{d} find d0 at={e}\n", .{ k, c.step * @as(f64, @floatFromInt(at)) });
    for (n.clamp_model.items, 0..) |m, k| {
        try out.print(arena, "meas tran ipk{d} max i(vs{d})\nmeas tran ipr{d} max i(vr{d})\n", .{ k, k, k, k });
        if (m.heat_capacity > 0) try out.print(arena, "meas tran rise{d} max v(th{d})\n", .{ k, k });
    }
    try out.appendSlice(arena, ".endc\n.end\n");
    return out.items;
}

/// The value ngspice printed as `key = value`.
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

fn push(a: Allocator, out: *std.ArrayList(values.Measured), case: []const u8, quantity: []const u8, want: f64, got: f64, tolerance: f64) !void {
    try out.append(a, .{ .key = try std.fmt.allocPrint(a, "{s} ngspice {s}", .{ case, quantity }), .want = want, .tolerance = tolerance, .got = .{ .value = got } });
}

test "ngspice differential: the ESD transient's peaks, heating and competitive triggering" {
    // Oracle: differential against an ngspice transient of the same
    // network with the same snapback clamps and thermal nodes (the module
    // doc), row by row of tests/xcheck/esd_transient.tsv: per clamp its
    // peak current and peak temperature rise and whether it fired, per
    // probe its peak (after the slow rises, where the instant of each
    // trigger is resolved) and probe 0 at the sample times.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var root = try std.Io.Dir.cwd().openDir(io, @import("paths").root, .{});
    defer root.close(io);
    const rel = "tests/xcheck/esd_transient.tsv";
    var problems: Problems = .empty;
    const ledger = try values.read(a, rel, try root.readFileAlloc(io, rel, a, .unlimited), &problems);
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var measured: std.ArrayList(values.Measured) = .empty;
    for (cases) |c| {
        var n: Network = .{};
        defer n.deinit(gpa);
        try c.build(&n);
        var w: engine.Work = .{ .trace = c.samples.len != 0 };
        defer w.deinit(gpa);
        var r: engine.Result = .{};
        defer r.deinit(gpa);
        try testing.expect(try engine.simulateInto(gpa, &n, c.step, c.steps, &w, &r));
        const name = try std.fmt.allocPrint(a, "{s}.cir", .{c.name});
        try tmp.dir.writeFile(io, .{ .sub_path = name, .data = try deck(a, &n, c) });
        const ran = try std.process.run(a, io, .{ .argv = &.{ "ngspice", "-b", name }, .cwd = .{ .dir = tmp.dir } });
        const out = ran.stdout;
        for (n.clamp_model.items, r.clamp_peak.items, r.clamp_rise.items, r.clamp_fired.items, 0..) |m, peak, rise, fired, k| {
            const ipk = @max(try printed(out, try std.fmt.allocPrint(a, "ipk{d}", .{k})), try printed(out, try std.fmt.allocPrint(a, "ipr{d}", .{k})));
            const fires = @as(f64, @floatFromInt(@intFromBool(ipk > fired_amps)));
            try push(a, &measured, c.name, try std.fmt.allocPrint(a, "fired{d}", .{k}), fires, @floatFromInt(@intFromBool(fired != null)), flag_tolerance);
            if (ipk > fired_amps) try push(a, &measured, c.name, try std.fmt.allocPrint(a, "current{d}", .{k}), ipk, peak, c.tolerance);
            if (m.heat_capacity > 0) try push(a, &measured, c.name, try std.fmt.allocPrint(a, "rise{d}", .{k}), try printed(out, try std.fmt.allocPrint(a, "rise{d}", .{k})), rise, c.tolerance);
        }
        // An instant HBM or CDM edge leaves each trigger's instant to the
        // step: the probes' peaks are compared under the slow rises only.
        if (c.samples.len == 0) for (r.probe_peak.items, 0..) |peak, k| {
            try push(a, &measured, c.name, try std.fmt.allocPrint(a, "peak{d}", .{k}), try printed(out, try std.fmt.allocPrint(a, "pk{d}", .{k})), peak, probe_tolerance);
        };
        for (c.samples, 0..) |at, k| {
            try push(a, &measured, c.name, try std.fmt.allocPrint(a, "sample{d}", .{k}), try printed(out, try std.fmt.allocPrint(a, "s{d}", .{k})), r.trace.items[at - 1], probe_tolerance);
        }
    }
    try values.judgeInto(a, rel, ledger, measured.items, &problems);
    for (measured.items) |m| if (problems.items.len != 0) std.debug.print("{s}: theirs {d} ours {any}\n", .{ m.key, m.want, m.got });
    for (problems.items) |p| std.debug.print("{s}\n", .{p});
    try testing.expectEqualDeep(@as([]const []const u8, &.{}), problems.items);
}
