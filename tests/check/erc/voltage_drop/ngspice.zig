//! The threshold drop and body effect of the voltage propagation (catalog
//! ERC-F1, report E04) against ngspice's operating point. Built only with
//! `-Dngspice-tests=true` or `-Dcomparison-tests=true`, and then it fails,
//! never skips, when `ngspice` is not on `PATH`.
//!
//! Each case is one pass transistor (or two in series, the second gated
//! by the first's output) written by hand as a SPICE deck: a level-1 MOS
//! with the deck's threshold, gamma and phi, its output held only by a
//! 1 TΩ load to the opposite rail, so it settles where the channel stops
//! conducting. ngspice solves the level-1 equations by Newton iteration;
//! it shares nothing with the engine's closed form but the model.
//! Held to the ledger `tests/xcheck/voltage_drop.tsv` (values.zig).
//!
//! Contents: tests only.

const std = @import("std");
const Allocator = std.mem.Allocator;
const testing = std.testing;
const check = @import("check");
const values = @import("../../../foundry/values.zig");
const Problems = @import("../../../foundry/ledger.zig").Problems;
const circuit = @import("../circuit.zig");
const gpa = testing.allocator;
const io = testing.io;

/// One pass circuit: VDD and VSS a supply pair, VG the gate's own supply.
/// An n-channel passes VDD to OUT, gated by VG, bulk VSS; a p-channel
/// passes VSS to OUT, gated by VG, bulk VDD. `chain` adds a second
/// n-channel from VDD to OUT2 gated by OUT.
const Case = struct {
    name: []const u8,
    p: bool = false,
    chain: bool = false,
    vdd_mv: f64,
    vg_mv: f64,
    vth_mv: f64,
    /// 0: no body effect.
    gamma: f64 = 0,
    phi_mv: f64 = 700,
};

const cases = [_]Case{
    .{ .name = "n_plain", .vdd_mv = 3300, .vg_mv = 1800, .vth_mv = 500 },
    .{ .name = "n_body", .vdd_mv = 3300, .vg_mv = 3300, .vth_mv = 500, .gamma = 0.4 },
    .{ .name = "n_body_strong", .vdd_mv = 5000, .vg_mv = 5000, .vth_mv = 700, .gamma = 1.0, .phi_mv = 900 },
    .{ .name = "p_body", .p = true, .vdd_mv = 3300, .vg_mv = 500, .vth_mv = 600, .gamma = 0.5 },
    .{ .name = "n_chain", .chain = true, .vdd_mv = 3300, .vg_mv = 3300, .vth_mv = 500, .gamma = 0.4 },
};

/// The relative tolerance: the 1 TΩ load leaves the channel an overdrive
/// of sqrt(2 V / (R kp W/L)), under 3e-5 V with kp 1e-4 A/V2 and W/L 100,
/// and gmin's leakage is of the same order: under 1e-4 of any output.
const tolerance = 1e-4;

// ---- private ----

/// `c` as an ngspice batch deck: nodes vdd, vg, out (and out2).
fn deck(arena: Allocator, c: Case) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    try out.print(arena, "* pass {s}\nvdd vdd 0 {e}\nvg vg 0 {e}\n", .{ c.name, c.vdd_mv / 1000.0, c.vg_mv / 1000.0 });
    const kind = if (c.p) "pmos" else "nmos";
    const vto = if (c.p) -c.vth_mv / 1000.0 else c.vth_mv / 1000.0;
    try out.print(arena, ".model m{s} {s} level=1 vto={e} gamma={e} phi={e} kp=1e-4 lambda=0\n", .{ kind, kind, vto, c.gamma, c.phi_mv / 1000.0 });
    if (c.p) {
        try out.appendSlice(arena, "m0 0 vg out vdd mpmos w=100u l=1u\nrl out vdd 1e12\n");
    } else {
        try out.appendSlice(arena, "m0 vdd vg out 0 mnmos w=100u l=1u\nrl out 0 1e12\n");
    }
    if (c.chain) try out.appendSlice(arena, "m1 vdd out out2 0 mnmos w=100u l=1u\nrl2 out2 0 1e12\n");
    try out.appendSlice(arena, ".options reltol=1e-9 vntol=1e-12 abstol=1e-18\n.control\nset numdgt=15\nop\nprint all\n.endc\n.end\n");
    return out.items;
}

/// The value ngspice printed as `key = value`.
fn printed(stdout: []const u8, key: []const u8) !f64 {
    var lines = std.mem.splitScalar(u8, stdout, '\n');
    while (lines.next()) |line| {
        const eq = std.mem.indexOfScalar(u8, line, '=') orelse continue;
        if (!std.mem.eql(u8, std.mem.trim(u8, line[0..eq], " \t"), key)) continue;
        return std.fmt.parseFloat(f64, std.mem.trim(u8, line[eq + 1 ..], " \t\r"));
    }
    std.debug.print("{s} not printed:\n{s}\n", .{ key, stdout });
    return error.TestNotPrinted;
}

/// The engine's propagated OUT (and OUT2) for `c`, mV: the high end an
/// n-channel passes, the low end a p-channel does.
fn propagated(arena: Allocator, c: Case) ![2]?f64 {
    var specs: std.ArrayList(circuit.DeviceSpec) = .empty;
    if (c.p) {
        try specs.append(arena, try circuit.mos(arena, "p", 2, 1, 3, 0));
    } else try specs.append(arena, try circuit.mos(arena, "n", 2, 0, 3, 1));
    if (c.chain) try specs.append(arena, try circuit.mos(arena, "n", 3, 0, 4, 1));
    var built = try circuit.build(5, specs.items);
    defer built.deinit();
    while (built.devices.value.items.len < built.devices.len()) try built.devices.value.append(gpa, .{});
    const gamma: ?f64 = if (c.gamma == 0) null else c.gamma;
    const phi: ?f64 = if (c.gamma == 0) null else c.phi_mv;
    for (built.devices.value.items, 0..) |*v, d| v.* = if (c.p and d == 0)
        .{ .on_gate_max_mv = c.vdd_mv, .vth_mv = c.vth_mv, .body_gamma = gamma, .body_phi_mv = phi }
    else
        .{ .on_gate_min_mv = 0, .vth_mv = c.vth_mv, .body_gamma = gamma, .body_phi_mv = phi };
    var m = try built.intent(&.{ .{ .net = 0, .role = .power, .domain = 0, .mv = c.vdd_mv }, .{ .net = 1, .role = .ground, .domain = 0, .mv = c.vdd_mv }, .{ .net = 2, .role = .power, .domain = 1, .mv = c.vg_mv } });
    defer m.deinit(gpa);
    var v = try built.voltage(&m);
    defer v.deinit(gpa);
    var out: [2]?f64 = .{ null, null };
    for ([_]usize{ 3, 4 }, 0..) |n, k| {
        const net = built.net(n);
        if (!v.known(net)) continue;
        out[k] = if (c.p) v.lo.items[@backingInt(net)] else v.hi.items[@backingInt(net)];
    }
    return out;
}

test "ngspice differential: a pass transistor's threshold drop and body effect" {
    // Oracle: differential against ngspice's level-1 operating point on
    // the same pass circuit (the module doc), case by case of
    // tests/xcheck/voltage_drop.tsv, to `tolerance`.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var root = try std.Io.Dir.cwd().openDir(io, @import("paths").root, .{});
    defer root.close(io);
    const rel = "tests/xcheck/voltage_drop.tsv";
    var problems: Problems = .empty;
    const rows = try values.read(a, rel, try root.readFileAlloc(io, rel, a, .unlimited), &problems);
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var measured: std.ArrayList(values.Measured) = .empty;
    for (cases) |c| {
        const name = try std.fmt.allocPrint(a, "{s}.cir", .{c.name});
        try tmp.dir.writeFile(io, .{ .sub_path = name, .data = try deck(a, c) });
        const ran = try std.process.run(a, io, .{ .argv = &.{ "ngspice", "-b", name }, .cwd = .{ .dir = tmp.dir } });
        const ours = try propagated(a, c);
        const nodes: []const []const u8 = if (c.chain) &.{"out2"} else &.{"out"};
        for (nodes) |node| {
            const k: usize = if (std.mem.eql(u8, node, "out2")) 1 else 0;
            const want = 1000.0 * try printed(ran.stdout, node);
            try measured.append(a, .{ .key = try std.fmt.allocPrint(a, "{s} ngspice {s}", .{ c.name, node }), .want = want, .tolerance = tolerance, .got = if (ours[k]) |g| .{ .value = g } else .{ .refused = "no supply reaches it" } });
        }
    }
    try values.judgeInto(a, rel, rows, measured.items, &problems);
    for (measured.items) |m| if (problems.items.len != 0) std.debug.print("{s}: theirs {d} ours {any}\n", .{ m.key, m.want, m.got });
    for (problems.items) |p| std.debug.print("{s}\n", .{p});
    try testing.expectEqualDeep(@as([]const []const u8, &.{}), problems.items);
}
