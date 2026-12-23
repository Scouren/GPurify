//! Sideways coupling of 3, 5 and 10 parallel wires against FastCap 2.0
//! (PEX-003): sky130's met1 cross-section, the middle wire's couplings and
//! ground. FastCap's wires are 4 and 8 um long and their difference is the
//! value per um, so the ends cancel. The statistics are printed and stand
//! in docs/src/reference/pex/capacitance.md. Built only with
//! `-Dcomparison-tests=true`; a missing `fastcap` fails.
//!
//! Contents: `row`; helper `perUm`; the test.

const std = @import("std");
const testing = std.testing;
const extract = @import("extract");
const fixture = @import("../fixture.zig");
const run = @import("../run_fastcap.zig");
const gpa = testing.allocator;

/// The shipped sky130 deck's met1 `pex` line.
const row: fixture.Row = .{ .thickness = 360, .height = 1376.1, .sheet = 0.125, .k = 4.5, .area = 25.78, .fringe = 40.57 };
const width = 140;

// ---- private ----

/// FastCap's grounded-plane matrix of `wires` parallel wires `gap` apart,
/// aF per um of length: panels 70 nm wide, half of the narrowest side.
fn perUm(a: std.mem.Allocator, dir: std.Io.Dir, wires: u32, gap: i64) ![]f64 {
    var of: [2][]f64 = undefined;
    for (&of, [2]f64{ 4, 8 }) |*m, length| {
        var in: run.Input = try .init(a, wires, true);
        for (0..wires) |w| {
            const x: f64 = @as(f64, @floatFromInt(@as(i64, @intCast(w)) * (width + gap))) / 1e3;
            const lo = [3]f64{ x, 0, row.height / 1e3 };
            const hi = [3]f64{ x + @as(f64, width) / 1e3, length, (row.height + row.thickness) / 1e3 };
            for (0..3) |axis| {
                const u = (axis + 1) % 3;
                const v = (axis + 2) % 3;
                const n = [2]usize{ @round((hi[u] - lo[u]) / 0.07), @round((hi[v] - lo[v]) / 0.07) };
                for (0..n[0]) |i| for (0..n[1]) |j| for ([2]f64{ lo[axis], hi[axis] }) |at| {
                    var corners: [4][3]f64 = undefined;
                    for (&corners, [4][2]usize{ .{ i, j }, .{ i + 1, j }, .{ i + 1, j + 1 }, .{ i, j + 1 } }) |*c, step| {
                        c[axis] = at;
                        c[u] = lo[u] + (hi[u] - lo[u]) * @as(f64, @floatFromInt(step[0])) / @as(f64, @floatFromInt(n[0]));
                        c[v] = lo[v] + (hi[v] - lo[v]) * @as(f64, @floatFromInt(step[1])) / @as(f64, @floatFromInt(n[1]));
                    }
                    try in.quad(@intCast(w), corners);
                };
            }
        }
        m.* = try run.solve(a, dir, "wires.qui", &in, row.k, 3);
    }
    for (of[0], of[1]) |*short, long| short.* = (long - short.*) / 4 * 1e3;
    return of[0];
}

test "fastcap: a wire among 3, 5 and 10 couples to its neighbours as the closed form says" {
    // Oracle: FastCap 2.0 on the same boxes. The largest errors found are
    // 1.5 % of a total and 5.0 % of a nearest coupling. What the closed form
    // couples past the nearest neighbour is ground, so a second one reads
    // 0; FastCap holds it under 16 % of the nearest.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    for ([_]i64{ 140, 280, 560 }) |gap| for ([_]u32{ 3, 5, 10 }) |wires| {
        const theirs = try perUm(a, tmp.dir, wires, gap);
        const boxes = try a.alloc(fixture.Box, wires);
        for (boxes, 0..) |*b, w| {
            const x = @as(i64, @intCast(w)) * (width + gap);
            b.* = .{ .layer = 0, .net = @intCast(w), .r = .{ x, 0, x + width, 100_000 } };
        }
        var c = try fixture.Case.init(boxes, &.{}, 3);
        defer c.deinit();
        var n: extract.network.ParasiticNetwork = .empty;
        defer n.deinit(gpa);
        const rows: fixture.Rows = .of(row, row, row);
        var refusal: extract.analytical.Refusal = .{};
        try extract.analytical.extractInto(gpa, .{ .store = &c.store, .nets = &c.nets, .conductors = &.{@fromBackingInt(0)}, .global = &.{}, .vias = .{ .cut = &.{}, .connects = &.{} }, .stack = rows.stack(), .halo = 10.0, .grid = fixture.grid }, &n, &refusal);
        const mid = wires / 2;
        const ours = try a.alloc(f64, wires);
        @memset(ours, 0.0);
        for (n.from.items, n.to.items, n.kind.items, n.value.items) |from, to, kind, v| {
            const ends = [2]u32{ n.node_net.items[@backingInt(from)], n.node_net.items[@backingInt(if (kind == .coupling_cap) to else from)] };
            if (kind == .resistance or (ends[0] != mid and ends[1] != mid)) continue;
            ours[if (kind == .ground_cap) mid else ends[0] ^ ends[1] ^ mid] += v / 100 * 1e3;
        }
        var total: f64 = 0.0;
        for (ours) |v| total += v;
        const line = theirs[mid * wires ..][0..wires];
        const second = if (mid + 2 < wires) -line[mid + 2] else 0.0;
        const nearest = [2]f64{ ours[mid + 1], -line[mid + 1] };
        std.debug.print("{d} nm, {d:>2} wires: total {d:.1} FastCap {d:.1} ({d:.1} %), nearest {d:.1} FastCap {d:.1} ({d:.1} %), second {d:.1} FastCap {d:.1}\n", .{ gap, wires, total, line[mid], (total / line[mid] - 1) * 100, nearest[0], nearest[1], (nearest[0] / nearest[1] - 1) * 100, if (mid + 2 < wires) ours[mid + 2] else 0.0, second });
        try testing.expect(@abs(total / line[mid] - 1) < 0.018);
        try testing.expect(@abs(nearest[0] / nearest[1] - 1) < 0.055);
        try testing.expect(mid + 2 >= wires or ours[mid + 2] == 0);
        try testing.expect(second < 0.16 * nearest[1]);
    };
}
