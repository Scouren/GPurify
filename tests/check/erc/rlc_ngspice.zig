//! The RLC walk (power/rlc.zig, catalog ERC-E11) against ngspice. Built
//! only with `-Dngspice-tests=true`, and then it fails, never skips, when
//! `ngspice` is not on `PATH`.
//!
//! One supply with a package (R, L and its decap to the ideal supply), a
//! feed behind R and L, a grid resistor and decap at each node, and two
//! trapezoid loads, written as a SPICE deck by hand in drop space: the
//! ideal supply is ground, a load is a current source into its node.
//! ngspice integrates it with the trapezoidal rule at a step two hundred
//! times finer than the walk's; it shares nothing with the walk but the
//! circuit.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const check = @import("check");
const common = @import("common.zig");
const gpa = common.gpa;
const rlc = check.erc.power.rlc;

// ---- private ----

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

// ---- tests ----

test "ngspice differential: an RLC supply's worst drops and feed current" {
    // Oracle: differential against ngspice's transient on the same
    // circuit, printed to 15 digits. The tolerance is the walk's stated
    // error: a ramp's response up to 0.61% low and a resonance's first
    // extreme up to 0.5% low, so 1.2% of the quantity's largest value.
    const deck =
        \\* drop space: ground is the ideal supply
        \\rp n1 ap 0.02
        \\lp ap 0 1n
        \\cp n1 0 50p
        \\rf n2 af 0.05
        \\lf af n1 0.5n
        \\rg n2 n3 2
        \\c2 n2 0 0.5p
        \\c3 n3 0 2p
        \\i3 0 n3 pwl(0 0 10p 0 50p 20m 70p 20m 130p 0)
        \\i2 0 n2 pwl(0 0 100p 0 130p 5m 160p 0)
        \\.options reltol=1e-9 abstol=1e-15 vntol=1e-12
        \\.tran 0.002p 600p 0 0.002p
        \\.control
        \\set numdgt=15
        \\run
        \\let d1 = vecmax(abs(v(n1)))
        \\let d2 = vecmax(abs(v(n2)))
        \\let d3 = vecmax(abs(v(n3)))
        \\let feed = vecmax(abs(lf#branch))
        \\print d1 d2 d3 feed
        \\.endc
        \\.end
        \\
    ;
    var c: rlc.Circuit = .{};
    defer c.deinit(gpa);
    const n1 = c.vertex();
    const n2 = c.vertex();
    const n3 = c.vertex();
    _ = try c.branch(gpa, n1, 0, 0.02, 1.0);
    _ = try c.capacitor(gpa, n1, 50.0);
    const feed = try c.branch(gpa, n2, n1, 0.05, 0.5);
    _ = try c.branch(gpa, n2, n3, 2.0, 0.0);
    _ = try c.capacitor(gpa, n2, 0.5);
    _ = try c.capacitor(gpa, n3, 2.0);
    try c.pulse(gpa, n3, 10.0, 40.0, 20.0, 60.0, 20_000.0);
    try c.pulse(gpa, n2, 100.0, 30.0, 0.0, 30.0, 5_000.0);
    const step = (try rlc.stepFor(gpa, &c)).?;
    var w: rlc.Walk = .{};
    defer w.deinit(gpa);
    try testing.expect(try rlc.startInto(gpa, &c, step, &w));
    var worst = [_]f64{ 0, 0, 0, 0 };
    var feed_peak: f64 = 0.0;
    var steps: u32 = 0;
    while (w.time() < 600.0) : (steps += 1) {
        try testing.expect(steps < rlc.max_steps);
        rlc.advance(&w, &c);
        for (w.drop.items, &worst) |d, *m| m.* = @max(m.*, @abs(d));
        feed_peak = @max(feed_peak, @abs(w.current.items[feed]));
    }
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "rlc.cir", .data = deck });
    const ran = try std.process.run(arena, testing.io, .{ .argv = &.{ "ngspice", "-b", "rlc.cir" }, .cwd = .{ .dir = tmp.dir } });
    for ([_][]const u8{ "d1", "d2", "d3" }, worst[1..]) |key, got| {
        const want = 1000.0 * try printed(ran.stdout, key);
        try testing.expectApproxEqAbs(want, got, 0.012 * want);
    }
    const want_feed = 1e6 * try printed(ran.stdout, "feed");
    try testing.expectApproxEqAbs(want_feed, feed_peak, 0.012 * want_feed);
}
