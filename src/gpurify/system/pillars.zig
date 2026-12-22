//! A bond's pillars: the metal between two bonded bumps as geometry
//! (catalog PEX-015, gap report P17), a micro-bump, a copper pillar or a
//! hybrid bond's contact. In: a bond's faces, its bonded pairs and the
//! system file's `pillar`. Out: each pair's resistance and the couplings
//! between pairs.
//!
//! A pillar stands on the area `A` its two bumps share, `h` tall: its
//! resistance is `(ρ h + ρc) / A`, the column's own and its contact's
//! (Berger, Solid-State Electronics 15(2), 1972: a specific contact
//! resistivity over the area). Two pillars whose centres are within
//! `reach` couple through the underfill as two parallel cylinders of the
//! areas' radii, `2π ε₀ k h / acosh((p² − a² − b²) / 2ab)` (Smythe, Static
//! and Dynamic Electricity, 1950, §4.13), as `extract.tsv` couples two
//! cuts. The coupling is pairwise: a third pillar between two does not
//! shield them.
//!
//! Contents:
//! - `pub const Column = struct { resistance_ohm: f64, at: [2]f64, radius_um: f64 }`, `pub const Coupling = struct { a: u32, b: u32, ff: f64 }`
//! - `pub fn columnsInto(arena: Allocator, pillar: Pillar, faces: [2][]const Bump, pairs: []const [2]u32, grid: Grid) Allocator.Error![]Column`
//! - `pub fn couplingsInto(arena: Allocator, pillar: Pillar, columns: []const Column, out: *std.ArrayList(Coupling), touching: *[2]u32) (error{Touching} || Allocator.Error)!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Grid = geom.Grid;
const Pillar = @import("ingest").system.Pillar;
const extract = @import("extract");
const bonds = @import("bonds.zig");
const Bump = bonds.Bump;

/// One bonded pair's pillar: its resistance, its centre (µm, the middle of
/// its two bumps' centres) and the radius of a circle of its area.
pub const Column = struct { resistance_ohm: f64, at: [2]f64, radius_um: f64 };

/// Pairs `a < b` of one bond, and the capacitance between their pillars.
pub const Coupling = struct { a: u32, b: u32, ff: f64 };

/// `pairs`' pillars, in order, in `arena`; the shared area is exact, to a
/// half square grid unit.
pub fn columnsInto(arena: Allocator, pillar: Pillar, faces: [2][]const Bump, pairs: []const [2]u32, grid: Grid) Allocator.Error![]Column {
    const um = 1.0 / @as(f64, @floatFromInt(grid.dbu_per_um));
    const out = try arena.alloc(Column, pairs.len);
    for (pairs, out) |pair, *c| {
        const a = faces[0][pair[0]];
        const b = faces[1][pair[1]];
        const twice = try bonds.twiceShared(arena, a, b);
        // Bonded pairs share area; under half a unit the floor reads 0.
        const area = @max(@as(f64, @floatFromInt(twice.floor)), 1.0) / 2.0 * um * um;
        const boxes = [2]geom.Bbox{ a.at, b.at };
        var at: [2]f64 = .{ 0.0, 0.0 };
        for (boxes) |box| {
            at[0] += @as(f64, @floatFromInt(box.xlo + box.xhi)) / 4.0 * um;
            at[1] += @as(f64, @floatFromInt(box.ylo + box.yhi)) / 4.0 * um;
        }
        const column = pillar.resistivity_ohm_um * pillar.height_nm / 1e3 + pillar.contact_ohm_um2;
        c.* = .{ .resistance_ohm = column / area, .at = at, .radius_um = @sqrt(area / std.math.pi) };
    }
    return out;
}

/// Every two of `columns` within the pillar's `reach_nm`, ascending, into
/// `out`; nothing without a reach. `Touching`: two of them meet, where the
/// two-cylinder form has no value; they are in `touching`.
pub fn couplingsInto(arena: Allocator, pillar: Pillar, columns: []const Column, out: *std.ArrayList(Coupling), touching: *[2]u32) (error{Touching} || Allocator.Error)!void {
    const reach = (pillar.reach_nm orelse return) / 1e3;
    assert(pillar.height_nm > 0.0);
    const order = try arena.alloc(u32, columns.len);
    for (order, 0..) |*o, i| o.* = @intCast(i);
    std.mem.sort(u32, order, columns, struct {
        fn less(c: []const Column, a: u32, b: u32) bool {
            return if (c[a].at[0] != c[b].at[0]) c[a].at[0] < c[b].at[0] else a < b;
        }
    }.less);
    // ponytail: a sweep in x alone, O(n · the pillars in a reach-wide
    // strip); file them in a grid if 10^5-pillar bonds make it slow.
    for (order, 0..) |i, rank| for (order[rank + 1 ..]) |j| {
        const dx = columns[j].at[0] - columns[i].at[0];
        if (dx > reach) break;
        const pitch = std.math.hypot(dx, columns[j].at[1] - columns[i].at[1]);
        if (pitch > reach) continue;
        const pair = [2]u32{ @min(i, j), @max(i, j) };
        if (pitch <= columns[i].radius_um + columns[j].radius_um) {
            touching.* = pair;
            return error.Touching;
        }
        try out.append(arena, .{ .a = pair[0], .b = pair[1], .ff = extract.tsv.cylindersFf(pillar.dielectric_k, pillar.height_nm / 1e3, columns[i].radius_um, columns[j].radius_um, pitch) });
    };
    std.mem.sort(Coupling, out.items, {}, struct {
        fn less(_: void, a: Coupling, b: Coupling) bool {
            return if (a.a != b.a) a.a < b.a else a.b < b.b;
        }
    }.less);
}
