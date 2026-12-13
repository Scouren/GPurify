//! Where current enters and leaves each conductor region: its terminals.
//! In: the regions' rectangles and the via cuts in one store, each region
//! row tagged with its region (`joins.RectStore` built with region
//! indices for nodes), and points (pins, or a point-to-point report's).
//! Out: `Terminals`, each region's terminals, each with its contacts.
//!
//! A via array is the cuts of one via row landing on the same two regions,
//! as `joins.viasInto` groups them; it is one terminal on each region, its
//! contact the cuts' boxes, so the node sits where the array lands. A
//! point is a terminal of the lowest region holding it (boundary
//! included), its contact the square of the stated side about it. A
//! region's terminals are its points in point order, then its arrays'
//! ends in array order.
//!
//! Contents:
//! - `pub const no_terminal: u32`
//! - `pub const Points = struct { at, layer, side }`
//! - `pub const Terminals = struct`, `deinit`, `count`, `ofRegion`, `contactsOf`
//! - `pub fn buildInto(gpa: Allocator, rects: *const RectStore, region_count: u32, problem: Problem, points: Points, out: *Terminals, refusal: *Refusal) Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Bbox = geom.Bbox;
const Dbu = geom.Dbu;
const LayerId = geom.LayerId;
const index = geom.index;
const stack_mod = @import("../stack.zig");
const RectStore = @import("../joins.zig").RectStore;
const analytical = @import("../analytical.zig");
const Problem = analytical.Problem;
const Error = analytical.Error;
const Refusal = analytical.Refusal;
const closed_form = @import("../closed_form.zig");

/// A point no region holds; a cut on no region.
pub const no_terminal: u32 = std.math.maxInt(u32);

/// Points to make terminals of: `at[k]` on layer `layer[k]`, or, with
/// `layer` empty, on whichever region holds it lowest. Each contacts the
/// square of side `side > 0` about it.
pub const Points = struct {
    at: []const [2]Dbu,
    layer: []const LayerId,
    side: Dbu,
};

/// Terminal `t`'s contacts are `contact[contact_start[t]..][..]`; region
/// `r`'s terminals `region_start[r]..region_start[r + 1]`. Via array `a`
/// joins terminals `array_low[a]` and `array_high[a]` through
/// `array_ohm[a]`; point `k` is terminal `point[k]` or `no_terminal`.
pub const Terminals = struct {
    region_start: std.ArrayList(u32) = .empty,
    contact_start: std.ArrayList(u32) = .empty,
    contact: std.ArrayList(Bbox) = .empty,
    array_low: std.ArrayList(u32) = .empty,
    array_high: std.ArrayList(u32) = .empty,
    array_ohm: std.ArrayList(f64) = .empty,
    point: std.ArrayList(u32) = .empty,

    pub fn deinit(t: *Terminals, gpa: Allocator) void {
        inline for (@typeInfo(Terminals).@"struct".field_names) |f| @field(t, f).deinit(gpa);
    }

    pub fn count(t: *const Terminals) u32 {
        return @intCast(t.contact_start.items.len - 1);
    }

    /// Region `r`'s terminals, as the range of their indices.
    pub fn ofRegion(t: *const Terminals, r: u32) [2]u32 {
        return .{ t.region_start.items[r], t.region_start.items[r + 1] };
    }

    pub fn contactsOf(t: *const Terminals, terminal: u32) []const Bbox {
        return t.contact.items[t.contact_start.items[terminal]..t.contact_start.items[terminal + 1]];
    }
};

/// Every region's terminals into `out` (cleared): `rects` holds the
/// regions `0..region_count` (a row's node is its region) and the cuts of
/// `problem.vias`. `UndescribedVia` for the first via row, in deck order,
/// with a landed cut and no resistance per cut (`refusal.layer`).
pub fn buildInto(gpa: Allocator, rects: *const RectStore, region_count: u32, problem: Problem, points: Points, out: *Terminals, refusal: *Refusal) Error!void {
    assert(points.layer.len == 0 or points.layer.len == points.at.len);
    inline for (@typeInfo(Terminals).@"struct".field_names) |f| @field(out, f).clearRetainingCapacity();
    // Each request is a terminal-to-be: a point (`< points`) or an
    // array's lower (even) or upper (odd) end, past the points.
    var cut_rows: std.ArrayList(u32) = .empty;
    defer cut_rows.deinit(gpa);
    var cut_start: std.ArrayList(u32) = .empty;
    defer cut_start.deinit(gpa);
    var array_region: std.ArrayList([2]u32) = .empty;
    defer array_region.deinit(gpa);
    try arraysInto(gpa, rects, problem, &cut_rows, &cut_start, &array_region, &out.array_ohm, refusal);
    const point_region = try gpa.alloc(u32, points.at.len);
    defer gpa.free(point_region);
    pointRegionsInto(rects, points, point_region);

    const requests = points.at.len + 2 * array_region.items.len;
    const region_of = try gpa.alloc(u32, requests);
    defer gpa.free(region_of);
    @memcpy(region_of[0..points.at.len], point_region);
    for (array_region.items, 0..) |pair, a| {
        region_of[points.at.len + 2 * a] = pair[0];
        region_of[points.at.len + 2 * a + 1] = pair[1];
    }
    // A counting sort by region, stable, so points stay first.
    try out.region_start.resize(gpa, @as(usize, region_count) + 1);
    @memset(out.region_start.items, 0);
    for (region_of) |r| if (r != no_terminal) {
        out.region_start.items[r + 1] += 1;
    };
    for (1..out.region_start.items.len) |r| out.region_start.items[r] += out.region_start.items[r - 1];
    const terminal_of = try gpa.alloc(u32, requests);
    defer gpa.free(terminal_of);
    const next = try gpa.dupe(u32, out.region_start.items[0..region_count]);
    defer gpa.free(next);
    for (region_of, terminal_of) |r, *t| {
        t.* = no_terminal;
        if (r == no_terminal) continue;
        t.* = next[r];
        next[r] += 1;
    }
    const terminals = out.region_start.items[region_count];
    // Each terminal's request, then its contacts in terminal order.
    const request_of = try gpa.alloc(u32, terminals);
    defer gpa.free(request_of);
    for (terminal_of, 0..) |t, q| if (t != no_terminal) {
        request_of[t] = @intCast(q);
    };
    try out.contact_start.append(gpa, 0);
    const half = @divTrunc(points.side, 2);
    for (request_of) |q| {
        if (q < points.at.len) {
            const p = points.at[q];
            try out.contact.append(gpa, .{ .xlo = p[0] - half, .ylo = p[1] - half, .xhi = p[0] - half + points.side, .yhi = p[1] - half + points.side });
        } else {
            const a = (q - points.at.len) / 2;
            for (cut_rows.items[cut_start.items[a]..cut_start.items[a + 1]]) |row| try out.contact.append(gpa, rects.store.polyBbox(@fromBackingInt(row)));
        }
        try out.contact_start.append(gpa, @intCast(out.contact.items.len));
    }
    try out.point.appendSlice(gpa, terminal_of[0..points.at.len]);
    for (0..array_region.items.len) |a| {
        try out.array_low.append(gpa, terminal_of[points.at.len + 2 * a]);
        try out.array_high.append(gpa, terminal_of[points.at.len + 2 * a + 1]);
    }
    assert(out.contact_start.items.len == @as(usize, terminals) + 1);
}

// ---- private ----

/// The via arrays: per array its two regions (lower plate's first), its
/// cuts' rows in `rects` (CSR) and `Rcut / n`, arrays in via-row order,
/// each row's ascending by region pair, as `joins.viasInto` writes them.
fn arraysInto(gpa: Allocator, rects: *const RectStore, problem: Problem, cut_rows: *std.ArrayList(u32), cut_start: *std.ArrayList(u32), array_region: *std.ArrayList([2]u32), array_ohm: *std.ArrayList(f64), refusal: *Refusal) Error!void {
    const store = &rects.store;
    var plate_index: index.SpatialIndex = .empty;
    defer plate_index.deinit(gpa);
    var pairs: std.ArrayList(index.Pair) = .empty;
    defer pairs.deinit(gpa);
    const landing = try gpa.alloc([2]u32, store.polyCount());
    defer gpa.free(landing);
    @memset(landing, .{ no_terminal, no_terminal });
    // (lower region, upper region, cut row), sorted to group arrays.
    var landed: std.ArrayList([3]u32) = .empty;
    defer landed.deinit(gpa);
    try cut_start.append(gpa, 0);
    for (problem.vias.cut, problem.vias.connects) |cut_layer, plates| {
        if (stack_mod.isGlobal(problem.global, plates[0]) or stack_mod.isGlobal(problem.global, plates[1])) continue;
        for (plates, 0..) |plate_layer, side| {
            try plate_index.build(gpa, store, plate_layer);
            try index.crossLayerPairsInto(gpa, store, cut_layer, &plate_index, 0, &pairs);
            for (pairs.items) |p| {
                if (!store.polyBbox(p.a).overlaps(store.polyBbox(p.b))) continue;
                const slot = &landing[@backingInt(p.a)][side];
                slot.* = @min(slot.*, @backingInt(rects.node.items[@backingInt(p.b)]));
            }
        }
        landed.clearRetainingCapacity();
        const cuts = store.polysOnLayer(cut_layer);
        for (landing[cuts.start..cuts.end], cuts.start..) |*l, row| {
            if (l[0] != no_terminal and l[1] != no_terminal) try landed.append(gpa, .{ l[0], l[1], @intCast(row) });
            l.* = .{ no_terminal, no_terminal };
        }
        if (landed.items.len == 0) continue;
        if (!stack_mod.described(problem.stack, cut_layer)) {
            refusal.layer = cut_layer;
            return error.UndescribedVia;
        }
        std.mem.sortUnstable([3]u32, landed.items, {}, tripleLess);
        const per_cut = problem.stack.sheet_res_ohm_sq[@backingInt(cut_layer)];
        var at: usize = 0;
        while (at < landed.items.len) {
            var end = at + 1;
            while (end < landed.items.len and landed.items[end][0] == landed.items[at][0] and landed.items[end][1] == landed.items[at][1]) end += 1;
            for (landed.items[at..end]) |l| try cut_rows.append(gpa, l[2]);
            try cut_start.append(gpa, @intCast(cut_rows.items.len));
            try array_region.append(gpa, .{ landed.items[at][0], landed.items[at][1] });
            try array_ohm.append(gpa, closed_form.viaResistance(per_cut, @intCast(end - at)));
            at = end;
        }
    }
}

/// Each point's region: the lowest whose rectangle, on the point's layer
/// (any layer with `points.layer` empty), holds it, boundary included;
/// `no_terminal` for none.
///
/// ponytail: each point scans every rectangle; a spatial index when a
/// design carries thousands of pins.
fn pointRegionsInto(rects: *const RectStore, points: Points, out: []u32) void {
    assert(out.len == points.at.len);
    const store = &rects.store;
    for (points.at, out, 0..) |p, *region, k| {
        region.* = no_terminal;
        for (0..store.polyCount()) |row| {
            if (rects.net.items[row] == stack_mod.none) continue;
            const poly: geom.PolyId = @fromBackingInt(@intCast(row));
            if (points.layer.len != 0 and store.polyLayer(poly) != points.layer[k]) continue;
            const box = store.polyBbox(poly);
            if (p[0] < box.xlo or p[0] > box.xhi or p[1] < box.ylo or p[1] > box.yhi) continue;
            region.* = @min(region.*, @backingInt(rects.node.items[row]));
        }
    }
}

fn tripleLess(_: void, a: [3]u32, b: [3]u32) bool {
    return std.mem.order(u32, &a, &b) == .lt;
}
