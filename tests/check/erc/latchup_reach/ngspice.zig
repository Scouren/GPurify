//! The substrate-current model (`latchup_margin`, catalog ERC-D5) against
//! ngspice. Built only with `-Dngspice-tests=true` (or
//! `-Dcomparison-tests=true`), and then it fails, never skips, when
//! `ngspice` is not on `PATH`.
//!
//! The one-dimensional strip is written as a SPICE ladder by hand: a
//! resistor per cell (sheet times cell length, unit width), a current
//! source per node carrying the injection collected over its cell, the
//! near end grounded as the tap. ngspice's operating point solves that
//! network; it shares nothing with the engine's closed form.
//!
//! Contents: tests only.

const std = @import("std");
const Allocator = std.mem.Allocator;
const testing = std.testing;
const reach = @import("root.zig");
const margin = @import("margin.zig");
const gpa = testing.allocator;

// ---- private ----

/// The ladder `margin.ladder` sums, as an ngspice batch deck in volts,
/// ohms and amperes: node `n<k>` at `k` cells from the grounded tap.
fn deck(arena: Allocator, sheet: f64, injection: f64, decay: f64, d: f64, g: f64, n: u32) ![]const u8 {
    std.debug.assert(n > 0 and d > 0);
    var out: std.ArrayList(u8) = .empty;
    try out.appendSlice(arena, "* latch-up strip ladder\n");
    const h = d / @as(f64, @floatFromInt(n));
    for (1..n + 1) |k| {
        const from = if (k == 1) try arena.dupe(u8, "0") else try std.fmt.allocPrint(arena, "n{d}", .{k - 1});
        try out.print(arena, "r{d} {s} n{d} {e}\n", .{ k, from, k, sheet * h });
        const x = @as(f64, @floatFromInt(k)) * h;
        const weight: f64 = if (k == n) 0.5 else 1.0;
        // A source's current flows from its first node to its second:
        // from ground into the node.
        try out.print(arena, "i{d} 0 n{d} {e}\n", .{ k, k, weight * injection * h / decay * @exp(-(g + d - x) / decay) });
    }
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

// ---- tests ----

test "ngspice differential: a strip's raised voltage against its resistor ladder" {
    // Oracle: differential against ngspice's DC operating point of the
    // ladder at N and 2N cells. The tolerance is the ladder's own
    // discretisation error: it converges as h², so the move from N to 2N
    // cells bounds what remains at 2N. ngspice's answer at N cells is also
    // held to the Kirchhoff sum of the same ladder (margin.zig) at 1e-9:
    // the two solve one network.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const Geometry = struct { d: f64, g: f64, l: f64, decay: []const u8, nm: [2]i64 };
    for ([_]Geometry{
        .{ .d = 20e-6, .g = 5e-6, .l = 10e-6, .decay = "10um", .nm = .{ 20_000, 5000 } },
        .{ .d = 3e-6, .g = 1e-6, .l = 30e-6, .decay = "30um", .nm = .{ 3000, 1000 } },
        .{ .d = 40e-6, .g = 12e-6, .l = 4e-6, .decay = "4um", .nm = .{ 40_000, 12_000 } },
    }, 0..) |geo, k| {
        var spiced: [2]f64 = undefined;
        for ([2]u32{ 200, 400 }, &spiced) |n, *out| {
            const name = try std.fmt.allocPrint(arena, "strip{d}_{d}.cir", .{ k, n });
            try tmp.dir.writeFile(testing.io, .{ .sub_path = name, .data = try deck(arena, 1000, 1, geo.l, geo.d, geo.g, n) });
            const ran = try std.process.run(arena, testing.io, .{ .argv = &.{ "ngspice", "-b", name }, .cwd = .{ .dir = tmp.dir } });
            out.* = 1000.0 * try printed(ran.stdout, try std.fmt.allocPrint(arena, "n{d}", .{n}));
            try testing.expectApproxEqRel(margin.ladder(1000, 1, geo.l, geo.d, geo.g, n), out.*, 1e-9);
        }
        const got = try reach.runMarked(arena, &try margin.strip(arena, geo.nm[0], 700, geo.nm[1], geo.decay, "0.000001mV"));
        try testing.expectEqual(@as(usize, 1), got.len);
        try testing.expect(@abs(got[0].measured.float() - spiced[1]) <= @abs(spiced[0] - spiced[1]));
    }
}
