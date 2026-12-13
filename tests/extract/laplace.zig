//! The reference Laplace solve the resistance suites hold the package to
//! (resist.zig, resist_network.zig, resist_ngspice.zig): written here, not
//! the package's, so it shares none of its grading, elimination or
//! extrapolation.
//!
//! Contents: `pub const Laplace = struct`, `squares`, `region`, `box`

const std = @import("std");
const testing = std.testing;
const geom = @import("geom");
const Bbox = geom.Bbox;
const Dbu = geom.Dbu;
const Region = @import("extract").resist.region.Region;
const gpa = testing.allocator;

/// A Laplace solve on a uniform grid of `n` square cells per unit: the
/// region a union of unit blocks, each contact a set of blocks held at a
/// potential, between them the two-point flux of unit-square cells, by
/// red-black successive over-relaxation.
pub const Laplace = struct {
    /// Blocks `[x, y]` of the region, and of the two contacts.
    blocks: []const [2]u32,
    high: []const [2]u32,
    low: []const [2]u32,

    /// The resistance between the contacts, in squares.
    pub fn squares(l: Laplace, n: u32) !f64 {
        var w: u32 = 0;
        var h: u32 = 0;
        for (l.blocks) |b| {
            w = @max(w, b[0] + 1);
            h = @max(h, b[1] + 1);
        }
        const nx = w * n;
        const ny = h * n;
        // 0 outside, 1 free, 2 held high, 3 held low.
        const kind = try gpa.alloc(u8, nx * ny);
        defer gpa.free(kind);
        @memset(kind, 0);
        inline for (.{ .{ l.blocks, 1 }, .{ l.high, 2 }, .{ l.low, 3 } }) |set| {
            for (set[0]) |b| for (0..n) |dy| for (0..n) |dx| {
                kind[(b[1] * n + dy) * nx + b[0] * n + dx] = set[1];
            };
        }
        const v = try gpa.alloc(f64, nx * ny);
        defer gpa.free(v);
        for (kind, v) |k, *p| p.* = if (k == 2) 1.0 else 0.0;
        const omega = 2.0 / (1.0 + std.math.sin(std.math.pi / @as(f64, @floatFromInt(@max(nx, ny)))));
        var sweep: u32 = 0;
        while (sweep < 200_000) : (sweep += 1) {
            var change: f64 = 0.0;
            for (0..2) |colour| for (0..ny) |y| for (0..nx) |x| {
                if ((x + y) % 2 != colour or kind[y * nx + x] != 1) continue;
                var sum: f64 = 0.0;
                var weight: f64 = 0.0;
                for ([_][2]i64{ .{ -1, 0 }, .{ 1, 0 }, .{ 0, -1 }, .{ 0, 1 } }) |d| {
                    const xx = @as(i64, @intCast(x)) + d[0];
                    const yy = @as(i64, @intCast(y)) + d[1];
                    if (xx < 0 or yy < 0 or xx >= nx or yy >= ny) continue;
                    const at: usize = @intCast(yy * nx + xx);
                    // A held cell's edge is the equipotential: half a cell away.
                    const g: f64 = switch (kind[at]) {
                        0 => continue,
                        1 => 1.0,
                        else => 2.0,
                    };
                    sum += g * v[at];
                    weight += g;
                }
                const next = v[y * nx + x] + omega * (sum / weight - v[y * nx + x]);
                change = @max(change, @abs(next - v[y * nx + x]));
                v[y * nx + x] = next;
            };
            if (change < 1e-13) break;
        }
        try testing.expect(sweep < 200_000);
        // The current out of the high contact into free cells.
        var current: f64 = 0.0;
        for (0..ny) |y| for (0..nx) |x| {
            if (kind[y * nx + x] != 2) continue;
            for ([_][2]i64{ .{ -1, 0 }, .{ 1, 0 }, .{ 0, -1 }, .{ 0, 1 } }) |d| {
                const xx = @as(i64, @intCast(x)) + d[0];
                const yy = @as(i64, @intCast(y)) + d[1];
                if (xx < 0 or yy < 0 or xx >= nx or yy >= ny) continue;
                const at: usize = @intCast(yy * nx + xx);
                if (kind[at] == 1) current += 2.0 * (1.0 - v[at]);
                if (kind[at] == 3) current += 1.0;
            }
        };
        return 1.0 / current;
    }

    /// The same region for the package: each block `unit` dbu square.
    pub fn region(l: Laplace, arena: std.mem.Allocator, unit: Dbu) !Region {
        const rects = try arena.alloc(Bbox, l.blocks.len);
        for (l.blocks, rects) |b, *r| r.* = box(b, unit);
        const contacts = try arena.alloc(Bbox, l.high.len + l.low.len);
        const terminal = try arena.alloc(u32, contacts.len);
        for (l.high, 0..) |b, i| {
            contacts[i] = box(b, unit);
            terminal[i] = 0;
        }
        for (l.low, l.high.len..) |b, i| {
            contacts[i] = box(b, unit);
            terminal[i] = 1;
        }
        return .{ .rects = rects, .contacts = contacts, .contact_terminal = terminal, .terminals = 2 };
    }

    /// Block `b`'s square, `unit` dbu a side.
    pub fn box(b: [2]u32, unit: Dbu) Bbox {
        const x: Dbu = @intCast(b[0]);
        const y: Dbu = @intCast(b[1]);
        return .{ .xlo = x * unit, .ylo = y * unit, .xhi = (x + 1) * unit, .yhi = (y + 1) * unit };
    }
};
