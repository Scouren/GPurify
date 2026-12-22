//! The layout on a substrate grid: which port holds each top-face node and
//! how deep, each top-face cell's contact film and region column, and the
//! junction ports. In: the grid's lines, the port, junction and region
//! shapes, each contact's film conductance. Out: a `solve.Medium`'s lists
//! and each junction port's net, junction row, area and perimeter. New in
//! GPurify (report P30): the Rust original held contacts alone.
//!
//! A node is the point `(x[i], y[j])` rounded to the grid, a cell its
//! centre; either is under a shape when the shape's polygon holds the
//! point. An ideal contact holds the nodes under it, the first shape in
//! net then row order winning; a resistive one gives the cells under it
//! its film. A junction's cells, claimed by the first junction row and
//! shape over each, split into 4-connected components of one net, each a
//! port: a doped volume holding every node of its cells down to the
//! junction's depth, its area the cells' and its perimeter the cell sides
//! it shares with no cell of its own (the die's edge included), so
//! abutting and overlapping shapes are one well. A contact or film inside
//! a junction's cells touches the well, not the substrate, and is dropped
//! there. A region row marks the cells under its shapes; each distinct set
//! of rows is a column whose overrides are the insulating rows, then the
//! others, in row order. Manhattan shapes are exact; a slanted edge is
//! read on the grid.
//!
//! Contents:
//! - `pub const Shape = struct { net: u32, poly: PolyId }`, `Shape.less`
//! - `pub const Junctions = struct`, `pub const Raster = struct`
//! - `pub const max_regions: usize`
//! - `pub fn rasterInto(arena: Allocator, store: *const GeometryStore, per_um: f64, lines: *const Lines, in: Input, out: *Raster) Allocator.Error!void`
//! - `pub const Input = struct`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Bbox = geom.Bbox;
const PolyId = geom.PolyId;
const GeometryStore = geom.GeometryStore;
const solve = @import("solve.zig");
const Lines = solve.Lines;
const Override = solve.Override;
const no_port = solve.no_port;

/// One port shape: its net and row.
pub const Shape = struct {
    net: u32,
    poly: PolyId,

    /// Net, then row.
    pub fn less(_: void, a: Shape, b: Shape) bool {
        return a.net < b.net or (a.net == b.net and @backingInt(a.poly) < @backingInt(b.poly));
    }
};

/// The most region rows (`pex_doping` and `pex_trench` lines) one solve
/// reads: a cell's rows are one 64-bit set.
pub const max_regions: usize = 64;

/// What `rasterInto` reads.
pub const Input = struct {
    /// The contact shapes, net then row, each with its port and its film
    /// conductance per µm² (0 for an ideal contact).
    contacts: []const Shape,
    contact_port: []const u32,
    contact_g: []const f64,
    /// Each junction row's shapes, net then row, and its depth in µm.
    junctions: []const []const Shape,
    junction_depth: []const f64,
    /// Each region row's shapes, and its override.
    regions: []const []const PolyId,
    region: []const Override,
    /// The first junction port's number: the contact ports come before.
    first_junction: u32,
};

/// The junction ports, one row each, numbered from `Input.first_junction`.
pub const Junctions = struct {
    net: std.ArrayList(u32) = .empty,
    /// The junction row (`Input.junctions`) it belongs to.
    row: std.ArrayList(u32) = .empty,
    /// µm² and µm.
    area: std.ArrayList(f64) = .empty,
    perimeter: std.ArrayList(f64) = .empty,
};

/// A `solve.Medium`'s lists (in the arena `rasterInto` takes) and the
/// junction ports.
pub const Raster = struct {
    held: []u32 = &.{},
    held_depth: []f64 = &.{},
    film_port: []u32 = &.{},
    film_g: []f64 = &.{},
    column: []u16 = &.{},
    columns: []const []const Override = &.{},
    junctions: Junctions = .{},
};

/// The grid's lines and the database units per µm.
const Grid = struct {
    x: []const f64,
    y: []const f64,
    per_um: f64,

    /// The node index ranges `[i0, i1) × [j0, j1)` whose rounded points may
    /// lie in `b`; a cell under `b` lies between two of them, since every
    /// shape's bbox edges are lines.
    fn over(g: Grid, b: Bbox) struct { i0: usize, i1: usize, j0: usize, j1: usize } {
        const xr = span(g.x, g.per_um, b.xlo, b.xhi);
        const yr = span(g.y, g.per_um, b.ylo, b.yhi);
        return .{ .i0 = xr[0], .i1 = xr[1], .j0 = yr[0], .j1 = yr[1] };
    }

    /// Whether `poly` holds the point `(x, y)` µm rounded to the grid.
    fn holds(g: Grid, store: *const GeometryStore, poly: PolyId, x: f64, y: f64) bool {
        const point: geom.Point = .{ .x = @intFromFloat(@round(x * g.per_um)), .y = @intFromFloat(@round(y * g.per_um)) };
        const b = store.polyBbox(poly);
        return b.xlo <= point.x and point.x <= b.xhi and b.ylo <= point.y and point.y <= b.yhi and store.polyContainsPoint(poly, point);
    }
};

/// The medium of `in` on `lines` into `out`, every list in `arena`
/// (module doc). Asserts `in`'s parallel lists agree.
pub fn rasterInto(arena: Allocator, store: *const GeometryStore, per_um: f64, lines: *const Lines, in: Input, out: *Raster) Allocator.Error!void {
    assert(in.contacts.len == in.contact_port.len and in.contacts.len == in.contact_g.len);
    assert(in.junctions.len == in.junction_depth.len and in.regions.len == in.region.len and in.regions.len <= max_regions);
    const g: Grid = .{ .x = lines.x.items, .y = lines.y.items, .per_um = per_um };
    const n = g.x.len * g.y.len;
    const cells = (g.x.len - 1) * (g.y.len - 1);
    out.held = try arena.alloc(u32, n);
    @memset(out.held, no_port);
    out.held_depth = try arena.alloc(f64, n);
    @memset(out.held_depth, 0.0);
    out.film_port = try arena.alloc(u32, cells);
    @memset(out.film_port, no_port);
    out.film_g = try arena.alloc(f64, cells);
    @memset(out.film_g, 0.0);
    // Contacts: an ideal one holds its nodes, a resistive one films its cells.
    for (in.contacts, in.contact_port, in.contact_g) |s, port, film| {
        const r = g.over(store.polyBbox(s.poly));
        if (film == 0.0) {
            for (r.i0..r.i1) |i| for (r.j0..r.j1) |j| {
                const at = i * g.y.len + j;
                if (out.held[at] == no_port and g.holds(store, s.poly, g.x[i], g.y[j])) out.held[at] = port;
            };
        } else for (r.i0..r.i1 -| 1) |ci| for (r.j0..r.j1 -| 1) |cj| {
            const c = ci * (g.y.len - 1) + cj;
            if (out.film_port[c] != no_port or !g.holds(store, s.poly, mid(g.x, ci), mid(g.y, cj))) continue;
            out.film_port[c] = port;
            out.film_g[c] = film;
        };
    }
    try junctionsInto(arena, store, g, in, out);
    // Regions: each distinct set of rows over a cell is a column.
    var masks: std.AutoArrayHashMapUnmanaged(u64, void) = .empty;
    const mask = try arena.alloc(u64, cells);
    @memset(mask, 0);
    for (in.regions, 0..) |polys, row| for (polys) |poly| {
        const r = g.over(store.polyBbox(poly));
        for (r.i0..r.i1 -| 1) |ci| for (r.j0..r.j1 -| 1) |cj| {
            if (g.holds(store, poly, mid(g.x, ci), mid(g.y, cj))) mask[ci * (g.y.len - 1) + cj] |= @as(u64, 1) << @intCast(row);
        };
    };
    out.column = try arena.alloc(u16, cells);
    for (mask, out.column) |m, *col| {
        if (m == 0) {
            col.* = 0;
            continue;
        }
        const got = try masks.getOrPut(arena, m);
        col.* = @intCast(got.index + 1);
    }
    const columns = try arena.alloc([]const Override, masks.count());
    for (masks.keys(), columns) |m, *col| {
        var list: std.ArrayList(Override) = .empty;
        for ([2]bool{ true, false }) |insulating| for (in.region, 0..) |o, row| {
            if (m & (@as(u64, 1) << @intCast(row)) != 0 and std.math.isInf(o.resistivity) == insulating) try list.append(arena, o);
        };
        col.* = list.items;
    }
    out.columns = columns;
    assert(out.column.len == cells and out.held.len == n);
}

// ---- private ----

/// The lines' index range `[first, end)` within a database unit of
/// `[lo, hi]` (database units): every line whose rounded point is in it.
fn span(axis: []const f64, per_um: f64, lo: i64, hi: i64) [2]usize {
    const low = @as(f64, @floatFromInt(lo - 1)) / per_um;
    const high = @as(f64, @floatFromInt(hi + 1)) / per_um;
    const first = std.sort.partitionPoint(f64, axis, low, below);
    const end = std.sort.partitionPoint(f64, axis, high, atOrBelow);
    assert(first <= end and end <= axis.len);
    return .{ first, end };
}

fn below(bound: f64, line: f64) bool {
    return line < bound;
}

fn atOrBelow(bound: f64, line: f64) bool {
    return line <= bound;
}

fn mid(axis: []const f64, c: usize) f64 {
    return 0.5 * (axis[c] + axis[c + 1]);
}

/// The junction rows' components into `out.junctions`, each holding its
/// cells' nodes down to its depth and dropping the films under it.
fn junctionsInto(arena: Allocator, store: *const GeometryStore, g: Grid, in: Input, out: *Raster) Allocator.Error!void {
    const cy = g.y.len - 1;
    const cells = (g.x.len - 1) * cy;
    // Each cell's junction net, and which component it is in.
    const net = try arena.alloc(u32, cells);
    @memset(net, no_port);
    const claimed = try arena.alloc(bool, cells);
    @memset(claimed, false);
    const component = try arena.alloc(u32, cells);
    var stack: std.ArrayList(u32) = .empty;
    var port = in.first_junction;
    for (in.junctions, in.junction_depth, 0..) |shapes, depth, row| {
        @memset(net, no_port);
        for (shapes) |s| {
            const r = g.over(store.polyBbox(s.poly));
            for (r.i0..r.i1 -| 1) |ci| for (r.j0..r.j1 -| 1) |cj| {
                const c = ci * cy + cj;
                if (claimed[c] or net[c] != no_port or !g.holds(store, s.poly, mid(g.x, ci), mid(g.y, cj))) continue;
                net[c] = s.net;
            };
        }
        @memset(component, no_port);
        for (0..cells) |seed| {
            if (net[seed] == no_port or component[seed] != no_port) continue;
            var area: f64 = 0.0;
            var perimeter: f64 = 0.0;
            component[seed] = port;
            try stack.append(arena, @intCast(seed));
            // Each cell is pushed once: it is marked before it is pushed.
            while (stack.pop()) |c32| {
                const c: usize = c32;
                const ci = c / cy;
                const cj = c % cy;
                const hx = g.x[ci + 1] - g.x[ci];
                const hy = g.y[cj + 1] - g.y[cj];
                area += hx * hy;
                claimed[c] = true;
                out.film_port[c] = no_port;
                for ([4]usize{ ci * g.y.len + cj, ci * g.y.len + cj + 1, (ci + 1) * g.y.len + cj, (ci + 1) * g.y.len + cj + 1 }) |node| {
                    out.held[node] = port;
                    out.held_depth[node] = depth;
                }
                const sides = [4]struct { ok: bool, at: usize, len: f64 }{
                    .{ .ok = ci > 0, .at = c -% cy, .len = hy },
                    .{ .ok = ci + 2 < g.x.len, .at = c + cy, .len = hy },
                    .{ .ok = cj > 0, .at = c -% 1, .len = hx },
                    .{ .ok = cj + 1 < cy, .at = c + 1, .len = hx },
                };
                for (sides) |side| {
                    if (!side.ok or net[side.at] != net[seed]) {
                        perimeter += side.len;
                        continue;
                    }
                    if (component[side.at] != no_port) continue;
                    component[side.at] = port;
                    try stack.append(arena, @intCast(side.at));
                }
            }
            try out.junctions.net.append(arena, net[seed]);
            try out.junctions.row.append(arena, @intCast(row));
            try out.junctions.area.append(arena, area);
            try out.junctions.perimeter.append(arena, perimeter);
            port += 1;
        }
    }
    assert(port - in.first_junction == out.junctions.net.items.len);
}
