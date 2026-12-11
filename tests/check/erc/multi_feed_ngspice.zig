//! Multi-feed supply grids (catalog ERC-E8) against ngspice. Built only
//! with `-Dngspice-tests=true`, and then it fails, never skips, when
//! `ngspice` is not on `PATH`.
//!
//! Each random network (multi_feed_spec.zig) is written as a SPICE deck by
//! hand: a resistor per edge, a voltage source per ideal pad, a source and
//! a resistor per tie, a current source per load. ngspice's operating
//! point is a direct sparse LU solve of that netlist; it shares nothing
//! with the engine but the network.
//!
//! Contents: tests only.

const std = @import("std");
const Allocator = std.mem.Allocator;
const testing = std.testing;
const testgen = @import("testgen");
const common = @import("common.zig");
const gpa = common.gpa;
const assertClose = testgen.assertClose;
const ms = @import("multi_feed_spec.zig");
const Spec = ms.Spec;

// ---- private ----

/// `spec` as an ngspice batch deck, volts, ohms and amperes: node `n<k>`,
/// pad `vp<s>`, tie `vt<t>` behind `rt<t>`, load `i<k>` drawn to ground.
fn deck(arena: Allocator, spec: Spec) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    try out.appendSlice(arena, "* multi-feed grid\n");
    for (spec.edge_from, spec.edge_to, spec.edge_ohm, 0..) |a, b, r, k| try out.print(arena, "r{d} n{d} n{d} {e}\n", .{ k, a, b, r });
    for (spec.pad_node, spec.pad_mv, 0..) |node, v, s| try out.print(arena, "vp{d} n{d} 0 {e}\n", .{ s, node, v / 1000.0 });
    for (spec.tie_node, spec.tie_mv, spec.tie_ohm, 0..) |node, v, r, t| try out.print(arena, "vt{d} t{d} 0 {e}\nrt{d} t{d} n{d} {e}\n", .{ t, t, v / 1000.0, t, t, node, r });
    for (spec.load, 0..) |l, k| if (l != 0.0) try out.print(arena, "i{d} n{d} 0 {e}\n", .{ k, k, l * 1e-6 });
    try out.appendSlice(arena, ".options reltol=1e-12 vntol=1e-15 abstol=1e-18\n.control\nset numdgt=15\nop\nprint all\n.endc\n.end\n");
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

test "ngspice differential: multi-feed node voltages and feed currents" {
    // Oracle: differential against ngspice's DC operating point on the
    // same network, printed to 15 digits. The tolerance is the engine's
    // stated bound plus ngspice's own rounding (1e-12 of each value, the
    // printed digits and its LU solve).
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    for (0..8) |seed| {
        const spec = try ms.randomSpec(arena, 0xe21_4000 + seed, false);
        const got = try ms.solved(arena, spec, 1800.0);
        const norms = try ms.normsOf(arena, spec);
        const bound = ms.voltBound(norms, try ms.initialResidual(arena, spec, 1800.0), ms.vmax(got.volts));
        const name = try std.fmt.allocPrint(arena, "grid{d}.cir", .{seed});
        try tmp.dir.writeFile(testing.io, .{ .sub_path = name, .data = try deck(arena, spec) });
        const ran = try std.process.run(arena, testing.io, .{ .argv = &.{ "ngspice", "-b", name }, .cwd = .{ .dir = tmp.dir } });
        for (got.volts, 0..) |v, n| {
            const want = 1000.0 * try printed(ran.stdout, try std.fmt.allocPrint(arena, "n{d}", .{n}));
            try assertClose("node voltage, mV", v, want, bound + 1e-12 * @abs(want));
        }
        for (got.feed, 0..) |i, f| {
            const pad = f < spec.pad_node.len;
            const key = if (pad) try std.fmt.allocPrint(arena, "vp{d}#branch", .{f}) else try std.fmt.allocPrint(arena, "vt{d}#branch", .{f - spec.pad_node.len});
            const node = if (pad) spec.pad_node[f] else spec.tie_node[f - spec.pad_node.len];
            // A source's branch current flows into its + terminal: the
            // feed's current into the grid is its negative.
            const want = -1e6 * try printed(ran.stdout, key);
            try assertClose("feed current, µA", i, want, ms.conductanceAt(spec, node) * bound + 1e-10 * @abs(want) + 1e-9);
        }
    }
}
