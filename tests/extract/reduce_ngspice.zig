//! P33 against ngspice: a TICER-reduced network simulates as the full one.
//! Random RC trees (a victim net of 30 to 60 nodes, driven through 100 Ω
//! by a 1 V step, beside a quiet aggressor chain held through 100 Ω,
//! coupled at random) are written as R and C cards before and after
//! `pex_reduce ticer`, with the threshold at 1 % of the fastest load's
//! Elmore delay; ngspice's transient analysis measures each load's 50 %
//! delay and 10-90 % slew in both. Comparison-gated: a missing ngspice
//! fails.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const extract = @import("extract");
const net_mod = extract.network;
const ParasiticNetwork = net_mod.ParasiticNetwork;
const oracle = @import("testgen").oracle;
const gpa = testing.allocator;
const io = testing.io;

/// The driver's and the aggressor's holding resistance, Ω.
const drive_ohm = 100.0;

/// The loads a trial measures.
const loads_per_trial = 4;

/// One random trial: the network, the nodes kept, the victim's loads and
/// each node's Elmore delay (fs) through the driver, couplings counted as
/// capacitance to ground.
const Trial = struct {
    network: ParasiticNetwork,
    keep: []bool,
    loads: [loads_per_trial]u32,
    victim: u32,
    elmore_fs: []f64,
};

// ---- private ----

fn trialOf(a: std.mem.Allocator, rand: std.Random) !Trial {
    const victim: u32 = 30 + rand.uintLessThan(u32, 31);
    const aggressor: u32 = 15;
    var n: ParasiticNetwork = .empty;
    try n.node_net.appendNTimes(a, 0, victim);
    try n.node_net.appendNTimes(a, 1, aggressor);
    try n.node_layer.appendNTimes(a, @fromBackingInt(0), victim + aggressor);
    const parent = try a.alloc(u32, victim);
    const res = try a.alloc(f64, victim);
    const cap = try a.alloc(f64, victim);
    for (1..victim) |i| {
        parent[i] = if (rand.uintLessThan(u8, 5) != 0) @intCast(i - 1) else rand.uintLessThan(u32, @intCast(i));
        res[i] = 2.0 + 18.0 * rand.float(f64);
        try n.push(a, .at(parent[i]), .at(i), .resistance, res[i]);
    }
    for (0..victim) |i| {
        cap[i] = 0.2 + 1.8 * rand.float(f64);
        try n.push(a, .at(i), .ground, .ground_cap, cap[i]);
    }
    for (1..aggressor) |j| {
        try n.push(a, .at(victim + j - 1), .at(victim + j), .resistance, 2.0 + 18.0 * rand.float(f64));
        try n.push(a, .at(victim + j), .ground, .ground_cap, 0.2 + 1.8 * rand.float(f64));
    }
    for (0..10) |_| {
        const v = rand.uintLessThan(u32, victim);
        const c = 0.1 + 0.9 * rand.float(f64);
        cap[v] += c;
        try n.push(a, .at(v), .at(victim + rand.uintLessThan(u32, aggressor)), .coupling_cap, c);
    }
    try n.sortCanonical(a);
    // Elmore through the driver: each edge's R times the capacitance below
    // it, summed down the path (parents come before children).
    const below = try a.dupe(f64, cap);
    var i = victim - 1;
    while (i > 0) : (i -= 1) below[parent[i]] += below[i];
    const elmore = try a.alloc(f64, victim);
    elmore[0] = drive_ohm * below[0];
    for (1..victim) |k| elmore[k] = elmore[parent[k]] + res[k] * below[k];
    const keep = try a.alloc(bool, victim + aggressor);
    @memset(keep, false);
    keep[0] = true;
    keep[victim] = true;
    var loads: [loads_per_trial]u32 = undefined;
    for (&loads) |*l| {
        l.* = 1 + rand.uintLessThan(u32, victim - 1);
        keep[l.*] = true;
    }
    return .{ .network = n, .keep = keep, .loads = loads, .victim = victim, .elmore_fs = elmore };
}

/// `n` as an ngspice deck: node `i` is `n<i>`, the victim's port driven,
/// the aggressor's held, each load's delay `d<k>` and slew `s<k>` measured.
fn deckOf(a: std.mem.Allocator, n: *const ParasiticNetwork, t: *const Trial, tstop_s: f64) ![]const u8 {
    var w: std.Io.Writer.Allocating = .init(a);
    try w.writer.print("* reduce\nVin in 0 PWL(0 0 1e-15 1)\nRd in n0 {e}\nRa n{d} 0 {e}\n", .{ drive_ohm, t.victim, drive_ohm });
    for (n.from.items, n.to.items, n.kind.items, n.value.items, 0..) |from, to, kind, v, e| {
        const b: []const u8 = if (to == .ground) "0" else try std.fmt.allocPrint(a, "n{d}", .{@backingInt(to)});
        switch (kind) {
            .resistance => try w.writer.print("R{d} n{d} {s} {e}\n", .{ e, @backingInt(from), b, v }),
            .ground_cap, .coupling_cap => try w.writer.print("C{d} n{d} {s} {e}\n", .{ e, @backingInt(from), b, v * 1e-15 }),
            else => unreachable, // the trial writes none
        }
    }
    const step = tstop_s / 20000.0;
    try w.writer.print(".options reltol=1e-6\n.tran {e} {e} 0 {e}\n", .{ step, tstop_s, step });
    for (t.loads, 0..) |l, k| {
        try w.writer.print(".meas tran d{d} TRIG v(in) VAL=0.5 RISE=1 TARG v(n{d}) VAL=0.5 RISE=1\n", .{ k, l });
        try w.writer.print(".meas tran s{d} TRIG v(n{d}) VAL=0.1 RISE=1 TARG v(n{d}) VAL=0.9 RISE=1\n", .{ k, l, l });
    }
    try w.writer.writeAll(".end\n");
    return w.written();
}

/// Each load's delay and slew (s) from ngspice, `[0]` delays, `[1]` slews.
fn simulate(a: std.mem.Allocator, dir: std.Io.Dir, deck: []const u8) ![2][loads_per_trial]f64 {
    try dir.writeFile(io, .{ .sub_path = "rc.cir", .data = deck });
    var diag: oracle.Diagnostic = .{};
    const stdout = oracle.run(a, io, dir, &.{ "ngspice", "-b", "rc.cir" }, 120, &diag) catch |err| {
        std.debug.print("ngspice: {t}\n{s}\n", .{ err, diag.stderr });
        return err;
    };
    var out: [2][loads_per_trial]f64 = undefined;
    for (0..loads_per_trial) |k| {
        out[0][k] = measure(stdout, try std.fmt.allocPrint(a, "d{d}", .{k})) orelse return error.TestNgspiceOutput;
        out[1][k] = measure(stdout, try std.fmt.allocPrint(a, "s{d}", .{k})) orelse return error.TestNgspiceOutput;
    }
    return out;
}

/// `key = value` from ngspice's `.meas` lines.
fn measure(stdout: []const u8, key: []const u8) ?f64 {
    var lines = std.mem.splitScalar(u8, stdout, '\n');
    while (lines.next()) |line| {
        var words = std.mem.tokenizeAny(u8, line, " \t=");
        const k = words.next() orelse continue;
        if (!std.mem.eql(u8, k, key)) continue;
        return std.fmt.parseFloat(f64, words.next() orelse return null) catch null;
    }
    return null;
}

// ---- tests ----

test "ngspice: a ticer-reduced network has the full network's delays and slews" {
    // Oracle: ngspice 45's transient analysis of the full network, at a
    // step of 1/20000 of the run (1e-6 relative tolerance). TICER keeps
    // every load's Elmore delay exactly and moves its second moment by at
    // most max m1 · Σ τ (tests/extract/elimination.zig); with every τ under
    // 1 % of the fastest load's Elmore delay, each load's 50 % delay and
    // 10-90 % slew agree within 2 % (measured worst over these 32 loads:
    // 0.75 % delay, 0.37 % slew; printed on failure).
    // At least half the nodes go, so the comparison is not of a network
    // with itself. Planted fault: writing a fill edge's capacitance as 0
    // loses the eliminated nodes' charge.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var prng: std.Random.DefaultPrng = .init(0x5b1ce);
    const rand = prng.random();
    var worst: [2]f64 = @splat(0);
    var problems: std.ArrayList([]const u8) = .empty;
    for (0..8) |trial| {
        const t = try trialOf(a, rand);
        var fastest: f64 = std.math.inf(f64);
        for (t.loads) |l| fastest = @min(fastest, t.elmore_fs[l]);
        const slowest = std.mem.max(f64, t.elmore_fs);
        var reduced: ParasiticNetwork = .empty;
        inline for (@typeInfo(ParasiticNetwork).@"struct".field_names) |f| try @field(reduced, f).appendSlice(a, @field(t.network, f).items);
        var order: std.ArrayList(u32) = .empty;
        try extract.elimination.reduce(a, &reduced, t.keep, .{ .ticer_fs = 0.01 * fastest }, &order);
        try testing.expect(2 * order.items.len >= t.keep.len);
        const tstop = 8.0 * slowest * 1e-15;
        const full = try simulate(a, tmp.dir, try deckOf(a, &t.network, &t, tstop));
        const less = try simulate(a, tmp.dir, try deckOf(a, &reduced, &t, tstop));
        for (0..2) |q| for (full[q], less[q], t.loads) |want, got, l| {
            const rel = @abs(got - want) / want;
            worst[q] = @max(worst[q], rel);
            if (rel > 0.02) try problems.append(a, try std.fmt.allocPrint(a, "trial {d} load n{d} {s}: full {e} s, reduced {e} s ({e})", .{ trial, l, if (q == 0) "delay" else "slew", want, got, rel }));
        };
    }
    if (problems.items.len != 0) {
        std.debug.print("worst delay {e}, worst slew {e}\n", .{ worst[0], worst[1] });
        for (problems.items) |p| std.debug.print("{s}\n", .{p});
    }
    try testing.expectEqual(0, problems.items.len);
}
