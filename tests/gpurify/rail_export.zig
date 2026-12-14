//! The supply grid as a SPICE deck (P39, export/rail.zig): a random grid
//! of taps and resistors, pads, feeds behind a series resistance and
//! loads, solved by ERC's solver and written as a deck; the deck read back
//! by a parser here and solved densely.
//!
//! Contents:
//! - `pub fn gridOf(a: Allocator, rng: std.Random, n: u32, grid: *pg.PowerGrid) !void`:
//!   the random ladder grid, shared with rail_ngspice.zig

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const check = @import("check");
const pg = check.erc.power_grid;
const gpurify = @import("gpurify");
const gpa = testing.allocator;

/// A deck's circuit: `R`, `V` and `I` cards over node names, `0` ground.
const Deck = struct {
    node: std.StringArrayHashMapUnmanaged(void) = .empty,
    r: std.ArrayList(struct { u32, u32, f64 }) = .empty,
    v: std.ArrayList(struct { u32, f64 }) = .empty,
    i: std.ArrayList(struct { u32, f64 }) = .empty,
};

/// A ladder of `n` taps on net 0, each joined to the next and every third
/// to the one past it; pad at tap 0, a feed behind 2 Ω at the last, a
/// random load at every tap.
pub fn gridOf(a: Allocator, rng: std.Random, n: u32, grid: *pg.PowerGrid) !void {
    for (0..n) |k| try grid.pushNode(a, .{ .net = @fromBackingInt(0), .at = .{ .x = @intCast(k * 1000), .y = 0 }, .poly = @fromBackingInt(0), .layer = @fromBackingInt(1), .nominal = .{ .raw = 1800 }, .load = .{ .raw = 50 + 400 * rng.float(f64) } });
    for (0..n - 1) |k| try grid.pushEdge(a, .{ .from = @intCast(k), .to = @intCast(k + 1), .ohms = 0.5 + 2 * rng.float(f64), .width = 200, .length = 1000, .layer = @fromBackingInt(1), .kind = .metal });
    var k: u32 = 0;
    while (k + 2 < n) : (k += 3) try grid.pushEdge(a, .{ .from = k, .to = k + 2, .ohms = 1 + 3 * rng.float(f64), .width = 200, .length = 2000, .layer = @fromBackingInt(1), .kind = .metal });
    try grid.source_node.append(a, 0);
    try grid.source_voltage.append(a, .{ .raw = 1800 });
    try grid.tie_node.append(a, n - 1);
    try grid.tie_voltage.append(a, .{ .raw = 1790 });
    try grid.tie_resistance.append(a, .{ .raw = 2 });
}

// ---- private ----

/// The deck's cards, by a parser that knows nothing of the writer: each
/// line `<name> <node> <node> <value>`, comments and dot lines skipped.
fn parse(a: Allocator, text: []const u8) !Deck {
    var d: Deck = .{};
    try d.node.put(a, "0", {});
    var lines = std.mem.tokenizeScalar(u8, text, '\n');
    while (lines.next()) |line| {
        if (line[0] == '*' or line[0] == '.') continue;
        var f = std.mem.tokenizeScalar(u8, line, ' ');
        const name = f.next().?;
        var ends: [2]u32 = undefined;
        for (&ends) |*e| {
            const g = try d.node.getOrPut(a, f.next().?);
            e.* = @intCast(g.index);
        }
        const value = try std.fmt.parseFloat(f64, f.next().?);
        try testing.expect(f.next() == null);
        switch (std.ascii.toUpper(name[0])) {
            'R' => try d.r.append(a, .{ ends[0], ends[1], value }),
            'V' => {
                try testing.expectEqual(@as(u32, 0), ends[1]);
                try d.v.append(a, .{ ends[0], value });
            },
            'I' => {
                try testing.expectEqual(@as(u32, 0), ends[1]);
                try d.i.append(a, .{ ends[0], value });
            },
            else => return error.TestUnexpectedResult,
        }
    }
    return d;
}

/// Each node's voltage by dense modified nodal analysis with partial
/// pivoting: unknowns every node but ground, then each source's current.
fn solve(a: Allocator, d: *const Deck) ![]f64 {
    const nodes = d.node.count() - 1;
    const size = nodes + d.v.items.len;
    const m = try a.alloc(f64, size * (size + 1));
    @memset(m, 0);
    const cols = size + 1;
    for (d.r.items) |r| {
        const g = 1 / r[2];
        for ([2]u32{ r[0], r[1] }, [2]u32{ r[1], r[0] }) |p, q| if (p != 0) {
            m[(p - 1) * cols + p - 1] += g;
            if (q != 0) m[(p - 1) * cols + q - 1] -= g;
        };
    }
    // A current source from n into ground draws `I` out of n.
    for (d.i.items) |i| if (i[0] != 0) {
        m[(i[0] - 1) * cols + size] -= i[1];
    };
    for (d.v.items, 0..) |v, s| {
        const row = nodes + s;
        m[row * cols + v[0] - 1] = 1;
        m[(v[0] - 1) * cols + row] = 1;
        m[row * cols + size] = v[1];
    }
    for (0..size) |c| {
        var best = c;
        for (c + 1..size) |r| if (@abs(m[r * cols + c]) > @abs(m[best * cols + c])) {
            best = r;
        };
        for (0..cols) |k| std.mem.swap(f64, &m[c * cols + k], &m[best * cols + k]);
        for (0..size) |r| if (r != c) {
            const f = m[r * cols + c] / m[c * cols + c];
            for (c..cols) |k| m[r * cols + k] -= f * m[c * cols + k];
        };
    }
    const out = try a.alloc(f64, nodes);
    for (out, 0..) |*v, r| v.* = m[r * cols + size] / m[r * cols + r];
    return out;
}

// ---- tests ----

test "the written supply deck solves to ERC's own node voltages" {
    // Oracle: a reference implementation: the deck read back by a parser
    // that knows nothing of the writer and solved by dense MNA, against
    // ERC's sparse solve of the grid itself (power_solve), per node to
    // 1e-6 mV over 20 random grids (the solve's residual bound is far
    // tighter). Planted fault: writing a load's current in mA instead of
    // A (red: every drop 1000 times too small).
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var prng: std.Random.DefaultPrng = .init(0x5eed_9139);
    for (0..20) |round| {
        var grid: pg.PowerGrid = .{};
        try gridOf(a, prng.random(), @intCast(5 + round), &grid);
        var solution: pg.PowerSolution = .{};
        var scratch: check.erc.power_solve.SolveScratch = .{};
        var diag: pg.PowerDiag = .{};
        try check.erc.power_solve.solveInto(a, &grid, &scratch, &solution, &diag);
        var out: std.Io.Writer.Allocating = .init(a);
        try gpurify.@"export".rail.writeSpice(&out.writer, &grid, &.{"VDD"}, 1000);
        const deck = try parse(a, out.written());
        const volts = try solve(a, &deck);
        for (solution.node_voltage.items, 0..) |mv, k| {
            const name = try std.fmt.allocPrint(a, "n{d}", .{k});
            const at = deck.node.getIndex(name).?;
            try testing.expectApproxEqAbs(mv.raw, volts[at - 1] * 1000, 1e-6);
        }
        try testing.expect(solution.node_voltage.items[grid.nodeCount() - 2].raw < 1800);
    }
}
