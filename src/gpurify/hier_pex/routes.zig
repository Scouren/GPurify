//! Which extraction engine's nets a hierarchical PEX run extracts once
//! per cell master, and how far around a net its values read. In: an
//! engine. Out: its route, one line per engine, an exhaustive switch, so
//! a new engine does not compile until it is routed here; and the reach
//! of a run, in database units, from the deck's stacks and tables.
//!
//! The context rule (report P35): a net is extracted once per master only
//! when nothing from outside its placement lies within the reach of any
//! of its shapes, at every placement. Its elements then read the same
//! shapes in the master as in the flat layout, so they are the flat run's
//! at every placement. Every other net is extracted in context, flat over
//! its own shapes (homes.zig decides, routes.zig says how far to look).
//!
//! | Engine | Per master | Reach |
//! |---|---|---|
//! | analytical (closed forms) | yes | the coupling reach: a sidewall reads its neighbour within `coupling_halo` thicknesses and every conductor over and under the ground up to it, a plate what overlaps it |
//! | pattern tables | yes | twice the tables' farthest spacing: a piece reads its neighbourhood, and a coupling both ends' |
//! | field solve | no | a solve reads every solved conductor at once; its nets and every net within the coupling reach of one stay in context |
//! | random walk | no | as the field solve |
//!
//! Contents:
//! - `pub const Engine = enum { analytical, pattern, field, random_walk }`
//! - `pub const Reach = enum { pair, neighbourhood }`, `pub const Route = struct { per_cell, reach }`, `pub fn route(e: Engine) Route`
//! - `pub fn couplingReach(stacks: []const *const ingest.deck.ProcessStack, conductors: []const LayerId, halo: f64, dbu_per_um: f64) Dbu`
//! - `pub fn tableReach(t: extract.pattern.Table, dbu_per_um: f64) Dbu`
//! - `pub fn reachOf(engines: []const Engine, coupling: Dbu, table: Dbu) Dbu`
//! - `pub const Reaches = struct { same, cross }`, `Reaches.of(r: Reaches, a: usize, b: usize) ?Dbu`,
//!   `pub fn reachesInto(engines: []const Engine, stacks: []const *const ingest.deck.ProcessStack, layers: []const LayerId, unread: []const LayerId, halo: f64, dbu_per_um: f64, widest: Dbu, same: []?Dbu) Reaches`

const std = @import("std");
const assert = std.debug.assert;
const geom = @import("geom");
const Dbu = geom.Dbu;
const LayerId = geom.LayerId;
const ingest = @import("ingest");
const extract = @import("extract");

/// An engine that prices a net's capacitance.
pub const Engine = enum {
    /// The closed forms of extract.analytical (PEX-001 to PEX-003).
    analytical,
    /// The deck's pattern tables (P01, P02).
    pattern,
    /// The boundary-element solve of the named nets (PEX-005).
    field,
    /// The floating random walk over the named nets (P03).
    random_walk,
};

/// What one engine's values read around a net.
pub const Reach = enum {
    /// One region, or two rectangles: the coupling reach.
    pair,
    /// A piece's neighbourhood within the tables' reach, and a coupling
    /// both of its ends': twice the tables' reach.
    neighbourhood,
};

/// One engine's route.
pub const Route = struct {
    /// Whether a net this engine prices may be extracted per master.
    per_cell: bool,
    reach: Reach,
};

/// How far around a net a run looks, by the pair of layers: shapes on one
/// read layer (`same`, one per read layer, null for a layer no element
/// reads) and on two (the farther of theirs, `cross` at least).
pub const Reaches = struct {
    same: []const ?Dbu,
    cross: Dbu,

    /// The reach on read layers `a` and `b`; null: no element reads both.
    pub fn of(r: Reaches, a: usize, b: usize) ?Dbu {
        assert(a < r.same.len and b < r.same.len);
        if (r.same[a] == null or r.same[b] == null) return null;
        if (a == b) return r.same[a];
        return @max(r.cross, r.same[a].?, r.same[b].?);
    }
};

/// The route of every engine, one line each (module doc's table).
pub fn route(e: Engine) Route {
    return switch (e) {
        // A region's R reads its own area and perimeter; its ground C and
        // a lateral coupling the strip beside each sidewall, and what is
        // drawn over and under it (fringe.zig); a plate one overlap and
        // what is drawn in it (overlap.zig); a via one cut and its two
        // landings (joins.zig).
        .analytical => .{ .per_cell = true, .reach = .pair },
        // Area pieces split by the nearest conductor below, edge pieces by
        // the nearest lateral neighbour and the conductors over and under
        // the strip outside them (pattern/pieces.zig).
        .pattern => .{ .per_cell = true, .reach = .neighbourhood },
        // The solve couples every solved conductor to every other, and
        // its values replace the closed forms' on its nets.
        .field, .random_walk => .{ .per_cell = false, .reach = .pair },
    };
}

/// The farthest lateral coupling the closed forms take on any of
/// `stacks` (the nominal and each corner's), in database units, rounded
/// up: `halo` thicknesses of the thickest conductor (lateral.zig). Asserts `halo` is finite and not negative.
pub fn couplingReach(stacks: []const *const ingest.deck.ProcessStack, conductors: []const LayerId, halo: f64, dbu_per_um: f64) Dbu {
    assert(std.math.isFinite(halo) and halo >= 0.0);
    assert(dbu_per_um > 0.0);
    var reach: f64 = 0.0;
    for (stacks) |s| for (conductors) |layer| {
        const row = @backingInt(layer);
        if (row >= s.thickness_nm.len) continue;
        const t = s.thickness_nm[row];
        if (std.math.isFinite(t) and t > 0.0) reach = @max(reach, t * dbu_per_um / 1000.0 * halo);
    };
    return toDbu(reach);
}

/// The farthest spacing any row of `t` states, in database units, rounded
/// up (`extract.pattern.table.reachNm`).
pub fn tableReach(t: extract.pattern.Table, dbu_per_um: f64) Dbu {
    assert(dbu_per_um > 0.0);
    var reach_nm: f64 = 0.0;
    for (0..t.layer.len) |row| reach_nm = @max(reach_nm, extract.pattern.table.reachNm(t, @intCast(row)));
    return toDbu(reach_nm * dbu_per_um / 1000.0);
}

/// How far around a net a run must look: the farthest reach the routes
/// of `engines` read, `coupling` for a pair and twice `table` for a
/// neighbourhood. Asserts both are not negative.
pub fn reachOf(engines: []const Engine, coupling: Dbu, table: Dbu) Dbu {
    assert(coupling >= 0 and table >= 0);
    var reach: Dbu = 0;
    for (engines) |e| reach = @max(reach, switch (route(e).reach) {
        .pair => coupling,
        .neighbourhood => @max(coupling, 2 * table),
    });
    assert(reach >= 0);
    return reach;
}

/// The reach on each pair of read `layers`, into `same` and the result.
/// The closed forms alone couple laterally on one layer within its own
/// thicknesses, so a thin layer does not look as far there as a thick one;
/// across layers a sidewall's fringe lands on what is over and under it up
/// to the reach of its own layer, so two layers look as far as the thicker.
/// A third layer's strip joins no other two: the shapes it lands on are
/// priced cell by cell, apart, unless one hides the other, and then they
/// overlap. With any other engine every pair looks `widest` (`reachOf`). No
/// element reads an `unread` layer (`connect global` alone: it joins nets
/// and is not a conductor the engines price).
pub fn reachesInto(engines: []const Engine, stacks: []const *const ingest.deck.ProcessStack, layers: []const LayerId, unread: []const LayerId, halo: f64, dbu_per_um: f64, widest: Dbu, same: []?Dbu) Reaches {
    assert(same.len == layers.len);
    const closed = for (engines) |e| {
        if (e != .analytical) break false;
    } else true;
    for (same, layers) |*r, layer| {
        r.* = if (std.mem.findScalar(LayerId, unread, layer) != null) null else if (closed) couplingReach(stacks, &.{layer}, halo, dbu_per_um) else widest;
    }
    return .{ .same = same, .cross = if (closed) toDbu(0.0) else widest };
}

// ---- private ----

/// `v` rounded up, plus one unit: the spatial index measures box gaps,
/// and a truncated reach must not lose a pair at the boundary.
fn toDbu(v: f64) Dbu {
    assert(std.math.isFinite(v) and v >= 0.0);
    const capped = @min(@ceil(v), @as(f64, @floatFromInt(geom.max_abs_dbu)));
    return @as(Dbu, @intFromFloat(capped)) + 1;
}

// ---- tests ----

test "the per-master route holds exactly the engines whose values read a bounded neighbourhood" {
    // Oracle: the module doc's table applied by hand: the closed forms
    // and the tables read shapes within a reach; a field solve or a walk
    // reads every solved conductor at once.
    try std.testing.expect(route(.analytical).per_cell);
    try std.testing.expect(route(.pattern).per_cell);
    try std.testing.expect(!route(.field).per_cell);
    try std.testing.expect(!route(.random_walk).per_cell);
    try std.testing.expectEqual(Reach.neighbourhood, route(.pattern).reach);
}

test "the reach is the thickest conductor's halo, and twice the tables' for patterns" {
    // Oracle: hand arithmetic. 1000 dbu/um, halo 4: a 300 nm conductor
    // reaches 1200 dbu, so 1201 after the boundary unit; tables at 500 nm
    // reach 501, doubled 1002, under the coupling reach.
    var thick = [_]f64{ 100.0, 300.0 };
    const s: ingest.deck.ProcessStack = .{ .thickness_nm = &thick };
    const layers = [_]LayerId{ @fromBackingInt(0), @fromBackingInt(1) };
    const c = couplingReach(&.{&s}, &layers, 4.0, 1000.0);
    try std.testing.expectEqual(@as(Dbu, 1201), c);
    try std.testing.expectEqual(@as(Dbu, 401), couplingReach(&.{&s}, layers[0..1], 4.0, 1000.0));
    try std.testing.expectEqual(@as(Dbu, 1201), reachOf(&.{ .analytical, .pattern }, c, 501));
    try std.testing.expectEqual(@as(Dbu, 2002), reachOf(&.{.pattern}, c, 1001));
    try std.testing.expectEqual(@as(Dbu, 0), reachOf(&.{}, c, 1001));
    // The closed forms alone: each layer its own halo, across layers the
    // thickest one's. With the tables, the widest reach, but none on a layer no
    // element reads.
    var same: [2]?Dbu = undefined;
    const own = reachesInto(&.{.analytical}, &.{&s}, &layers, &.{}, 4.0, 1000.0, c, &same);
    try std.testing.expectEqualSlices(?Dbu, &.{ 401, 1201 }, own.same);
    try std.testing.expectEqual(@as(?Dbu, 1201), own.of(0, 1));
    const wide = reachesInto(&.{ .analytical, .pattern }, &.{&s}, &layers, layers[1..], 4.0, 1000.0, 2002, &same);
    try std.testing.expectEqual(@as(?Dbu, 2002), wide.of(0, 0));
    try std.testing.expectEqual(@as(?Dbu, null), wide.of(0, 1));
}
