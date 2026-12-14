//! P39 against ngspice: the supply deck export/rail.zig writes is read by
//! ngspice, whose operating point is ERC's own solve of the grid. The
//! random ladder grids of rail_export.zig. Comparison-gated: a missing
//! ngspice fails.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const check = @import("check");
const pg = check.erc.power_grid;
const gpurify = @import("gpurify");
const oracle = @import("testgen").oracle;
const rail_export = @import("rail_export.zig");
const gpa = testing.allocator;
const io = testing.io;

// ---- private ----

/// `n<k> = <volts>` from ngspice's `print all`; null when absent.
fn voltageOf(stdout: []const u8, node: []const u8) ?f64 {
    var lines = std.mem.splitScalar(u8, stdout, '\n');
    while (lines.next()) |line| {
        var words = std.mem.tokenizeAny(u8, line, " \t=");
        const k = words.next() orelse continue;
        if (!std.ascii.eqlIgnoreCase(k, node)) continue;
        return std.fmt.parseFloat(f64, words.next() orelse return null) catch null;
    }
    return null;
}

// ---- tests ----

test "ngspice: the written supply deck's operating point is ERC's solve" {
    // Oracle: ngspice 45's `.op` of the deck as written (a control block
    // appended to print every node at 12 digits), against ERC's sparse
    // solve of the grid (power_solve), per node to 1e-7 V: a linear
    // circuit solves in one step, so the bound is ngspice's gmin (1e-12 S)
    // and its printed digits, far below. Planted fault: a pad written in
    // mV instead of V (red: every node near 1800 V).
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var prng: std.Random.DefaultPrng = .init(0x5eed_4239);
    for (0..5) |round| {
        var grid: pg.PowerGrid = .{};
        try rail_export.gridOf(a, prng.random(), @intCast(8 + 4 * round), &grid);
        var solution: pg.PowerSolution = .{};
        var scratch: check.erc.power_solve.SolveScratch = .{};
        var diag: pg.PowerDiag = .{};
        try check.erc.power_solve.solveInto(a, &grid, &scratch, &solution, &diag);
        var out: std.Io.Writer.Allocating = .init(a);
        try gpurify.@"export".rail.writeSpice(&out.writer, &grid, &.{"VDD"}, 1000);
        const written = out.written();
        try testing.expect(std.mem.endsWith(u8, written, ".end\n"));
        const deck = try std.mem.concat(a, u8, &.{ written[0 .. written.len - ".end\n".len], ".control\nset numdgt=12\nop\nprint all\n.endc\n.end\n" });
        try tmp.dir.writeFile(io, .{ .sub_path = "grid.cir", .data = deck });
        var run_diag: oracle.Diagnostic = .{};
        const stdout = oracle.run(a, io, tmp.dir, &.{ "ngspice", "-b", "grid.cir" }, 120, &run_diag) catch |err| {
            std.debug.print("ngspice: {t}\n{s}\n", .{ err, run_diag.stderr });
            return err;
        };
        for (solution.node_voltage.items, 0..) |mv, k| {
            const name = try std.fmt.allocPrint(a, "n{d}", .{k});
            const volts = voltageOf(stdout, name) orelse {
                std.debug.print("ngspice printed no {s}:\n{s}\n", .{ name, stdout });
                return error.TestNgspiceOutput;
            };
            try testing.expectApproxEqAbs(mv.raw / 1000.0, volts, 1e-7);
        }
    }
}
