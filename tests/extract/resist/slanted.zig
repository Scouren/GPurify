//! A 45-degree region's resistance on its true outline (report P15,
//! catalog PEX-001): the cut-cell solve of grid.zig held to the reference
//! Laplace solve of its staircases, to the Rayleigh bracket of its
//! contacts, to the bar law's increment, and to a quarter turn.
//!
//! The strip here is the parallelogram `0 <= x <= X`, `x <= y <= x + 2b`
//! with its vertical ends held: one slab trapezoid, both sides rising at
//! 45 degrees, `b√2` wide.
//!
//! Contents: helpers `strip`, `turned`, `staircase`, `twoTerminal`; then
//! the tests.

const std = @import("std");
const testing = std.testing;
const geom = @import("geom");
const Bbox = geom.Bbox;
const Dbu = geom.Dbu;
const extract = @import("extract");
const region_ = extract.resist.region;
const Region = region_.Region;
const Model = region_.Model;
const Slopes = extract.trapezoid.Slopes;
const Laplace = @import("laplace.zig").Laplace;
const gpa = testing.allocator;

const rising: Slopes = .{ .bottom = 1, .top = 1 };

// ---- private ----

/// The strip `0 <= x <= big_x`, `x <= y <= x + 2b`, its ends `0..d` and
/// `big_x - d..big_x` held, as one trapezoid.
fn strip(big_x: Dbu, b: Dbu, d: Dbu, rects: *[1]Bbox, slopes: *[1]Slopes, contacts: *[2]Bbox) Region {
    rects.* = .{.{ .xlo = 0, .ylo = 0, .xhi = big_x, .yhi = big_x + 2 * b }};
    slopes.* = .{rising};
    contacts.* = .{
        .{ .xlo = 0, .ylo = 0, .xhi = d, .yhi = d + 2 * b },
        .{ .xlo = big_x - d, .ylo = big_x - d, .xhi = big_x, .yhi = big_x + 2 * b },
    };
    return .{ .rects = rects, .slopes = slopes, .run = @intFromFloat(@floor(@as(f64, @floatFromInt(b)) * std.math.sqrt2)), .contacts = contacts, .contact_terminal = &.{ 0, 1 }, .terminals = 2 };
}

/// The strip turned a quarter turn, `(x, y)` to `(-y, x)`: three slabs,
/// a triangle, a trapezoid falling on both sides, a triangle, written out
/// from the turned vertices `(0, 0)`, `(-X, X)`, `(-X - 2b, X)`, `(-2b, 0)`.
fn turned(base: Region, big_x: Dbu, b: Dbu, rects: *[3]Bbox, slopes: *[3]Slopes, contacts: *[2]Bbox) Region {
    rects.* = .{
        .{ .xlo = -big_x - 2 * b, .ylo = big_x - 2 * b, .xhi = -big_x, .yhi = big_x },
        .{ .xlo = -big_x, .ylo = 0, .xhi = -2 * b, .yhi = big_x },
        .{ .xlo = -2 * b, .ylo = 0, .xhi = 0, .yhi = 2 * b },
    };
    slopes.* = .{ .{ .bottom = -1, .top = 0 }, .{ .bottom = -1, .top = -1 }, .{ .bottom = 0, .top = -1 } };
    for (base.contacts, contacts) |q, *t| t.* = .{ .xlo = -q.yhi, .ylo = q.xlo, .xhi = -q.ylo, .yhi = q.xhi };
    return .{ .rects = rects, .slopes = slopes, .run = base.run, .contacts = contacts, .contact_terminal = base.contact_terminal, .terminals = 2 };
}

/// The staircase of the strip in blocks of `h`: column `k` the `m = 2b/h`
/// blocks from row `k`, the first and last `d/h` columns held.
fn staircase(arena: std.mem.Allocator, columns: u32, m: u32, held: u32) !Laplace {
    var blocks: std.ArrayList([2]u32) = .empty;
    var high: std.ArrayList([2]u32) = .empty;
    var low: std.ArrayList([2]u32) = .empty;
    for (0..columns) |k| for (0..m) |r| {
        const block: [2]u32 = .{ @intCast(k), @intCast(k + r) };
        try blocks.append(arena, block);
        if (k < held) try high.append(arena, block);
        if (k >= columns - held) try low.append(arena, block);
    };
    return .{ .blocks = blocks.items, .high = high.items, .low = low.items };
}

/// The resistance between the two terminals of `region`.
fn twoTerminal(region: Region, model: Model, pitch: Dbu, sheet: f64) !f64 {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var g: [4]f64 = undefined;
    var alias: [2]u32 = undefined;
    var count: u64 = 0;
    try region_.conductanceInto(arena.allocator(), region, model, pitch, sheet, &g, &alias, &count);
    return -1.0 / g[1];
}

// ---- tests ----

test "resist: a 45-degree strip is what its staircases converge on" {
    // Oracle: the reference Laplace solve (laplace.zig: no cut cells, no
    // grading, no extrapolation) of the strip's staircases, blocks of h =
    // 2b/m for m = 2, 4, 8 at 16 cells per block. A staircase's excess
    // over the strip is first order in h: each halving of h takes it to
    // between 0.3 and 0.6 of itself (measured 0.43, 0.46). Richardson's
    // rule on the three, first order then second, gives the strip's
    // squares; the tolerance is that extrapolation's last step plus the
    // reference's own step from 8 to 16 cells per block at m = 8 (0.069
    // and 0.020 squares when written; the two solves agree to 0.002).
    const big_x: Dbu = 4_000;
    const b: Dbu = 500;
    const d: Dbu = 500;
    var rects: [1]Bbox = undefined;
    var slopes: [1]Slopes = undefined;
    var contacts: [2]Bbox = undefined;
    const region = strip(big_x, b, d, &rects, &slopes, &contacts);
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var stair: [3]f64 = undefined;
    var step: f64 = 0.0;
    for ([_]u32{ 2, 4, 8 }, &stair) |m, *r| {
        const h = @divExact(2 * b, m);
        const l = try staircase(arena.allocator(), @intCast(@divExact(big_x, h)), m, @intCast(@divExact(d, h)));
        r.* = try l.squares(16);
        if (m == 8) step = @abs(r.* - try l.squares(8));
    }
    const first = [2]f64{ 2.0 * stair[1] - stair[0], 2.0 * stair[2] - stair[1] };
    const second = (4.0 * first[1] - first[0]) / 3.0;
    const tolerance = @abs(second - first[1]) + step;
    for ([_]Model{ .path, .mesh }) |model| {
        const r = try twoTerminal(region, model, 50, 1.0);
        try testing.expectApproxEqAbs(second, r, tolerance);
        for (0..2) |i| {
            const ratio = (stair[i + 1] - r) / (stair[i] - r);
            try testing.expect(ratio > 0.3 and ratio < 0.6);
        }
    }
}

test "resist: a 45-degree strip lies in its contacts' bracket and grows as the bar law" {
    // Oracle: Rayleigh monotonicity and the bar law. In the rotated frame
    // `u = x + y`, `v = y - x` the held end `x <= d` lies between
    // `u <= 2d` and `u <= 2d + 2b`, so the squares lie between
    // `(X - 2d - b) / b` and `(X - 2d + b) / b`; lengthening the strip by
    // ΔX = 4 µm adds ΔX/b = 8 squares, its ends' fields unchanged (to
    // e^(-π·8): nothing). Tolerance 1e-5 squares: the path model's
    // extrapolation, which a long uniform run leaves exact on cut cells
    // (measured 7e-7); the mesh's is 1e-10.
    const b: Dbu = 500;
    const d: Dbu = 100;
    var rects: [1]Bbox = undefined;
    var slopes: [1]Slopes = undefined;
    var contacts: [2]Bbox = undefined;
    for ([_]Model{ .path, .mesh }) |model| {
        var r: [2]f64 = undefined;
        for ([_]Dbu{ 5_000, 9_000 }, &r) |big_x, *out| {
            out.* = try twoTerminal(strip(big_x, b, d, &rects, &slopes, &contacts), model, 50, 1.0);
            const x: f64 = @floatFromInt(big_x);
            try testing.expect(out.* >= (x - 2 * 100 - 500) / 500);
            try testing.expect(out.* <= (x - 2 * 100 + 500) / 500);
        }
        try testing.expectApproxEqAbs(8.0, r[1] - r[0], 1e-5);
    }
}

test "resist: a quarter turn of a 45-degree strip changes nothing" {
    // Oracle: metamorphic. Turned a quarter turn the strip falls instead
    // of rising and its one trapezoid becomes three, a different grid of
    // cut cells over the same field, so the two agree to the models' own
    // discretization, not to rounding: 1e-5 relative for the extrapolated
    // path model (measured 6e-6), 2e-4 for the mesh at a 50 nm pitch
    // (measured 8.5e-5; the mesh and the path model differ by 2e-3 here).
    const big_x: Dbu = 4_000;
    const b: Dbu = 500;
    var rects: [1]Bbox = undefined;
    var slopes: [1]Slopes = undefined;
    var contacts: [2]Bbox = undefined;
    const base = strip(big_x, b, 100, &rects, &slopes, &contacts);
    var t_rects: [3]Bbox = undefined;
    var t_slopes: [3]Slopes = undefined;
    var t_contacts: [2]Bbox = undefined;
    const turn = turned(base, big_x, b, &t_rects, &t_slopes, &t_contacts);
    for ([_]Model{ .path, .mesh }, [_]f64{ 1e-5, 2e-4 }) |model, tolerance| {
        const r = try twoTerminal(base, model, 50, 1.0);
        try testing.expectApproxEqRel(r, try twoTerminal(turn, model, 50, 1.0), tolerance);
    }
}
