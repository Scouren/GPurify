//! One conductor region's resistance between its terminals. In: the
//! region's rectangles, its contacts (each a terminal's), the sheet
//! resistance and the model. Out: the terminals' conductance matrix (a
//! Laplacian, siemens) and which terminal each is one node with.
//!
//! Both models are a two-point-flux finite-volume network over grid.zig's
//! graded cells: a node per free cell, every contact's cells one node, and
//! across each face between two inside cells the conductance of the two
//! half cells in series, `1 / (Rs (dx_a / 2 dy + dx_b / 2 dy))` (a
//! contact's half counts zero, its edge being equipotential), times the
//! face's aperture on a slanted region (grid.zig).
//! eliminate.zig reduces it to the terminals.
//!
//! `mesh` solves once at the deck's pitch. `path` grades from a quarter of
//! the region's narrowest run or smallest contact, solves on those cells
//! and on each of them cut in two along both axes, and extrapolates (L. F. Richardson, Phil. Trans. A 210 (1911) 307) with the
//! exponent of a re-entrant right-angle corner: the potential there goes
//! as `r^(2/3)`, so the resistance error as `h^(4/3)` (G. Strang and G.
//! Fix, *An Analysis of the Finite Element Method* (1973), ch. 8). A bend's
//! corner square so counts its conformal value, `1 - 2 ln 2 / π` squares
//! (P. M. Hall, Thin Solid Films 1 (1967) 277), and a tee or a width step
//! its own, not a whole square: the current's path, not the region's box.
//!
//! Contents:
//! - `pub const Model = enum { path, mesh }`
//! - `pub const Region = struct { rects, slopes, run, contacts, contact_terminal, terminals }`
//! - `pub const Error = grid.Error`
//! - `pub fn conductanceInto(scratch: Allocator, region: Region, model: Model, pitch: Dbu, sheet_ohm_sq: f64, g: []f64, alias: []u32, cell_count: *u64) Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Bbox = geom.Bbox;
const Dbu = geom.Dbu;
const grid = @import("grid.zig");
const Cells = grid.Cells;
const eliminate = @import("eliminate.zig");
const trapezoid = @import("../trapezoid.zig");
const Axis = grid.Axis;

/// How a region's resistance is computed.
pub const Model = enum {
    /// Pitches from the region's own width, extrapolated to zero.
    path,
    /// One solve at the deck's pitch.
    mesh,
};

/// A region and its contacts: contact `k` is terminal
/// `contact_terminal[k]` of `0..terminals`; a terminal may have several.
pub const Region = struct {
    rects: []const Bbox,
    /// One per rectangle on a slanted region, its trapezoid's sides; empty
    /// on a Manhattan one.
    slopes: []const trapezoid.Slopes = &.{},
    /// A slanted region's narrowest run, the scale `path` pitches from
    /// (positive with `slopes`); a Manhattan region's is measured.
    run: Dbu = 0,
    contacts: []const Bbox,
    contact_terminal: []const u32,
    terminals: u32,
};

pub const Error = grid.Error;

/// `h^(4/3)` halved: the fine solve's error is `2^(-4/3)` of the coarse one's.
const richardson: f64 = 1.0 / (2.5198420997897464 - 1.0);

/// The coarse path solve's cells across the narrowest run or contact.
const path_cells: Dbu = 4;
/// How many of those widths from a junction the path solve keeps its pitch.
const path_zone: Dbu = 2;
/// How many pitches from an edge or contact the mesh keeps its pitch.
const mesh_zone: Dbu = 4;

/// The conductance matrix of `region` at its terminals into `g`
/// (`terminals²`, row-major, siemens; every row sums to zero) and each
/// terminal's node into `alias` (itself, or the terminal whose contact
/// holds its own: its row is zero then). `pitch` is the mesh's (unused by
/// `path`). `scratch` must be an arena: every list of the call lives there.
/// `TooManyCells`, `cell_count` saying how many, past `grid.max_cells`.
pub fn conductanceInto(scratch: Allocator, region: Region, model: Model, pitch: Dbu, sheet_ohm_sq: f64, g: []f64, alias: []u32, cell_count: *u64) Error!void {
    const k = region.terminals;
    assert(g.len == @as(usize, k) * k and alias.len == k);
    assert(sheet_ohm_sq > 0.0 and std.math.isFinite(sheet_ohm_sq));
    switch (model) {
        .mesh => {
            assert(pitch > 0);
            try solveInto(scratch, region, .{ .pitch = pitch, .zone = mesh_zone * pitch }, .graded, sheet_ohm_sq, g, alias, cell_count);
        },
        .path => {
            assert(region.slopes.len == 0 or region.run > 0);
            const run = if (region.slopes.len == 0) try grid.narrowest(scratch, region.rects) else region.run;
            const scale = @min(run, smallestContact(region));
            const spacing: grid.Spacing = .{ .pitch = @max(@divTrunc(scale, path_cells), 1), .zone = path_zone * scale };
            const fine_g = try scratch.alloc(f64, g.len);
            try solveInto(scratch, region, spacing, .graded, sheet_ohm_sq, g, alias, cell_count);
            const fine_alias = try scratch.alloc(u32, k);
            try solveInto(scratch, region, spacing, .halved, sheet_ohm_sq, fine_g, fine_alias, cell_count);
            assert(std.mem.eql(u32, alias, fine_alias));
            extrapolate(g, fine_g, k);
        },
    }
}

// ---- private ----

/// The shortest side of a contact's overlap with the region's extent;
/// max when no contact overlaps it with area.
fn smallestContact(region: Region) Dbu {
    var extent = Bbox.empty;
    for (region.rects) |r| extent = extent.merge(r);
    var least: Dbu = std.math.maxInt(Dbu);
    for (region.contacts) |c| if (c.intersection(extent)) |clip| {
        const side = @min(clip.width(), clip.height());
        if (side > 0) least = @min(least, side);
    };
    return least;
}

/// One finite-volume solve on the lines graded by `spacing` into `g` and `alias`.
fn solveInto(scratch: Allocator, region: Region, spacing: grid.Spacing, lines: grid.Lines, sheet_ohm_sq: f64, g: []f64, alias: []u32, cell_count: *u64) Error!void {
    const k = region.terminals;
    var cells: Cells = .{};
    try grid.buildInto(scratch, region.rects, region.slopes, region.contacts, region.contact_terminal, k, spacing, lines, &cells, cell_count);
    @memcpy(alias, cells.alias.items);
    const nx = cells.nx();
    const ny = cells.ny();
    // A node per free cell after the terminals'.
    const node = try scratch.alloc(u32, cells.state.items.len);
    var nodes: u32 = k;
    for (cells.state.items, node) |s, *n| {
        n.* = switch (s) {
            grid.outside => grid.outside,
            grid.free => blk: {
                nodes += 1;
                break :blk nodes - 1;
            },
            else => s,
        };
    }
    var a: std.ArrayList(u32) = .empty;
    var b: std.ArrayList(u32) = .empty;
    var c: std.ArrayList(f64) = .empty;
    for (0..ny) |j| for (0..nx) |i| {
        const here = node[j * nx + i];
        if (here == grid.outside) continue;
        // Each face once, toward the east and the north.
        for ([_][2]usize{ .{ i + 1, j }, .{ i, j + 1 } }, [_]Axis{ .x, .y }) |there, axis| {
            if (there[0] >= nx or there[1] >= ny) continue;
            const far = node[there[1] * nx + there[0]];
            if (far == grid.outside or far == here) continue;
            const open = cells.open(i, j, axis);
            if (open == 0.0) continue;
            const squares = half(&cells, i, j, axis, far < k) + half(&cells, there[0], there[1], axis, here < k);
            assert(squares > 0.0);
            try a.append(scratch, here);
            try b.append(scratch, far);
            try c.append(scratch, open / (sheet_ohm_sq * squares));
        }
    };
    try eliminate.reduceInto(scratch, nodes, k, .{ .a = a.items, .b = b.items, .g = c.items }, g);
}

/// `coarse` becomes the extrapolation of it and `fine` to a zero pitch; an
/// off-diagonal the extrapolation would make positive (a coupling too weak
/// for the two solves to agree on its sign) is dropped, the diagonal kept
/// the row's sum.
fn extrapolate(coarse: []f64, fine: []const f64, k: u32) void {
    for (coarse, fine) |*c, f| c.* = f + (f - c.*) * richardson;
    for (0..k) |r| {
        const row = coarse[r * k ..][0..k];
        var sum: f64 = 0.0;
        for (row, 0..) |*v, col| if (col != r) {
            v.* = @min(v.*, 0.0);
            sum -= v.*;
        };
        row[r] = sum;
    }
}

/// The squares from cell `(i, j)`'s centre to its face across `axis`: half
/// its length over its width; zero for a contact's cell facing a free one
/// (its edge is the equipotential).
fn half(cells: *const Cells, i: usize, j: usize, axis: Axis, other_is_terminal: bool) f64 {
    if (cells.at(i, j) != grid.free and !other_is_terminal) return 0.0;
    const dx: f64 = @floatFromInt(cells.xs.items[i + 1] - cells.xs.items[i]);
    const dy: f64 = @floatFromInt(cells.ys.items[j + 1] - cells.ys.items[j]);
    return switch (axis) {
        .x => dx / 2.0 / dy,
        .y => dy / 2.0 / dx,
    };
}

// ---- tests ----

/// The resistance between terminals 0 and 1 of `region`, ohms.
fn twoTerminal(region: Region, model: Model, pitch: Dbu, sheet: f64) !f64 {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var g: [4]f64 = undefined;
    var alias: [2]u32 = undefined;
    var count: u64 = 0;
    try conductanceInto(arena.allocator(), region, model, pitch, sheet, &g, &alias, &count);
    return -1.0 / g[1];
}

test "a straight bar is sheet times length over width in both models" {
    // Oracle: closed form, `Rs L / W` (Weste & Harris ch. 6): a 0.1 Ω/□
    // bar 10 µm by 0.5 µm, contacts covering its two ends' last 0.5 µm, is
    // 9 µm / 0.5 µm = 18 squares between the contacts' inner edges: 1.8 Ω.
    const bar: Bbox = .{ .xlo = 0, .ylo = 0, .xhi = 10_000, .yhi = 500 };
    const region: Region = .{
        .rects = &.{bar},
        .contacts = &.{ .{ .xlo = 0, .ylo = 0, .xhi = 500, .yhi = 500 }, .{ .xlo = 9_500, .ylo = 0, .xhi = 10_000, .yhi = 500 } },
        .contact_terminal = &.{ 0, 1 },
        .terminals = 2,
    };
    try std.testing.expectApproxEqRel(1.8, try twoTerminal(region, .path, 0, 0.1), 1e-12);
    try std.testing.expectApproxEqRel(1.8, try twoTerminal(region, .mesh, 50, 0.1), 1e-12);
}

test "an equal-width bend's corner square counts its conformal value" {
    // Oracle: the conformal map of a right-angle bend, `1 - 2 ln 2 / π` =
    // 0.5587 squares for the corner (Hall 1967). Arms 1 µm wide run 6
    // squares to the contacts' edges, so 12.5587 squares; read as a whole
    // corner square it would be 13. Tolerance 0.005 squares: the
    // extrapolation's residual on a fine Laplace solve of the same bend.
    const region: Region = .{
        .rects = &.{ .{ .xlo = 0, .ylo = 0, .xhi = 8000, .yhi = 1000 }, .{ .xlo = 7000, .ylo = 1000, .xhi = 8000, .yhi = 8000 } },
        .contacts = &.{ .{ .xlo = 0, .ylo = 0, .xhi = 1000, .yhi = 1000 }, .{ .xlo = 7000, .ylo = 7000, .xhi = 8000, .yhi = 8000 } },
        .contact_terminal = &.{ 0, 1 },
        .terminals = 2,
    };
    const conformal = 1.0 - 2.0 * @log(2.0) / std.math.pi;
    try std.testing.expectApproxEqAbs(12.0 + conformal, try twoTerminal(region, .path, 0, 1.0), 0.005);
}
