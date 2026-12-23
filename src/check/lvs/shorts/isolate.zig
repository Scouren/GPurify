//! Short isolation, the spine: every pair of names joined on one net →
//! where every route between them runs and what breaks them all (gap report
//! L02, L03; catalog LVS-005, DRC-086). In: the extraction, every label
//! bound to its shape (the layout's and the run's temporary ones), the
//! deck's supply names and the selection. Out: the `lvs.short_*` rows and
//! their `RuleRun`s, only when some net carries two names. Cites: Calibre
//! `LVS ISOLATE SHORTS` (every route, by net, by layer, by region, power
//! and ground first); IC Validator ShortFinder; Pegasus short locator.
//!
//! Per net carrying two or more names, per pair of its names in `StrId`
//! order (at most `pairs_max` a net and `work_max` a run, the rest counted
//! on an `lvs.short_deferred` row per net and cause): the net's shape graph is built once
//! (graph.zig), the first name's shapes are the sources and the second's
//! the sinks, and two passes run over it: the single fixes (separate.zig)
//! and the routes with their cut (flow.zig). Rows per pair:
//!
//! - `lvs.short_routes`: one row, the routes sharing no cuttable shape,
//!   measured against `routes_max`; `routes_max + 1` means the search
//!   stopped at the cap with another route open, a lower bound; 0 means
//!   no route lies inside the selection. None for an uncuttable pair.
//! - `lvs.short_articulation`, `lvs.short_bridge`: each shape, each join,
//!   on every route (only when one route is all there is), measured 1
//!   against 1.
//! - `lvs.short_cut`: with two or more routes and within the cap, the
//!   fewest shapes breaking them all, vias preferred, measured each
//!   shape's place against the cut's size, placed `.cut`.
//! - `lvs.short_route`: with two or more routes, each route's steps,
//!   measured the step against the route's steps, placed `.step` with
//!   the route's number among those listed.
//! - `lvs.short_uncuttable`: a route crossing no cuttable shape (the two
//!   names' shapes touch, or every shape between is off the cut layers or
//!   on a global layer), its steps; both names on one shape is one row
//!   measured 1 against 1.
//!
//! Selection: `nets` keeps the pairs naming one of them; `scope` keeps the
//! shapes in a window and off ignored layers (graph.zig: a route leaving
//! the window is not seen); `cut_layers` makes every other shape fixed;
//! `supplies_first` analyses the pairs naming a deck supply first and,
//! when there are any, holds the rest back on `lvs.short_deferred` rows.
//! The net extraction itself is the run's, shared by every check, and is
//! not narrowed: which nets are shorted is a whole-layout question; the
//! analysis graph is built only for the selected nets, inside the window,
//! off the ignored layers.
//!
//! Contents:
//! - `pub const routes_max: u32`, `pub const pairs_max: u32`, `pub const work_max: u64`
//! - `pub const Options = struct`, `pub const Layout = struct`
//! - `pub fn isolateShorts(scratch: Allocator, gpa: Allocator, design: Design, layout: Layout, strings: *const StrTable, options: Options, out: *Violations, runs: *std.ArrayList(RuleRun)) Allocator.Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const LayerId = geom.LayerId;
const PolyId = geom.PolyId;
const StrId = geom.StrId;
const StrTable = geom.StrTable;
const ingest = @import("ingest");
const Connectivity = ingest.deck.Connectivity;
const Label = ingest.provenance.Label;
const report = @import("../../report.zig");
const Violations = report.Violations;
const Measurement = report.Measurement;
const RuleRun = report.RuleRun;
const Deferral = report.Place.Deferral;
const NetId = @import("../../topology/net.zig").NetId;
const Design = @import("../project.zig").Design;
const graph = @import("graph.zig");
const Role = graph.Role;
const ShapeGraph = graph.ShapeGraph;
const separate = @import("separate.zig");
const flow = @import("flow.zig");
const rows = @import("rows.zig");
const Kind = rows.Kind;
const Writer = rows.Writer;

/// The most routes searched per pair; one more found is reported as a
/// lower bound (a rounded working number: a designer reads each route).
pub const routes_max: u32 = 16;

/// The most pairs of names analysed per net; the rest are counted.
pub const pairs_max: u32 = 16;

/// The most nodes and links searched over a run, each counted once per pair
/// its net is searched for; past it the pairs left are counted too, so a
/// block with its supplies shorted ends in bounded time. Measured on a
/// sky130 block of 25,422 cells, one net of 796,151 nodes: 16 pairs are
/// 62 M of these and take 28 s (0.45 us each, ReleaseFast, one thread), so
/// the most is half a minute and the pair that passes it.
pub const work_max: u64 = 1 << 26;

/// What to analyse; the default analyses every pair over every shape.
pub const Options = struct {
    /// Only pairs naming one of these; empty: every pair.
    nets: []const StrId = &.{},
    /// Only shapes inside the window and off the ignored layers.
    scope: graph.Scope = .{},
    /// Only shapes on these layers may be cut; empty: any shape off a
    /// global layer.
    cut_layers: []const LayerId = &.{},
    /// Pairs naming a deck supply first; any such pair holds the rest back.
    supplies_first: bool = false,
    /// Draw each row's marker (a results database was asked for).
    markers: bool = false,
    /// See `work_max`. One pair is analysed whatever it costs.
    work: u64 = work_max,
};

/// The layout facts beyond the extraction.
pub const Layout = struct {
    connectivity: *const Connectivity,
    /// Every label bound to its shape, the run's temporary ones included.
    labels: []const Label,
    /// The deck's `lvs supply` names.
    supplies: []const StrId,
};

/// A labelled shape and its net.
const Seed = struct {
    net: NetId,
    name: StrId,
    poly: PolyId,

    fn less(_: void, a: Seed, b: Seed) bool {
        if (a.net != b.net) return @backingInt(a.net) < @backingInt(b.net);
        if (a.name != b.name) return @backingInt(a.name) < @backingInt(b.name);
        return @backingInt(a.poly) < @backingInt(b.poly);
    }
};

/// Two names on one net, in analysis order; `held` says why when deferred.
const Pair = struct { net: NetId, names: [2]StrId, supply: bool, held: ?Deferral };

/// The per-pair tables, reused.
const Work = struct {
    role: std.ArrayList(Role) = .empty,
    sep: separate.Separators = .{},
    routes: flow.Routes = .{},

    fn deinit(wk: *Work, gpa: Allocator) void {
        wk.role.deinit(gpa);
        wk.sep.deinit(gpa);
        wk.routes.deinit(gpa);
    }
};

/// Isolates every short between two names (module doc). Appends rows and
/// one `RuleRun` per short id when some net carries two names; nothing
/// otherwise. Works in `scratch`, which it leaves empty: a graph over every
/// shape of the net and a search per route. `out` and `runs` are `gpa`'s.
/// Asserts every label's shape is on a net of `design`.
pub fn isolateShorts(scratch: Allocator, gpa: Allocator, design: Design, layout: Layout, strings: *const StrTable, options: Options, out: *Violations, runs: *std.ArrayList(RuleRun)) Allocator.Error!void {
    const seeds = try seedsOf(scratch, design, layout.labels);
    defer scratch.free(seeds);
    var pairs: std.ArrayList(Pair) = .empty;
    defer pairs.deinit(scratch);
    const nets_shorted = try pairsInto(scratch, seeds, layout.supplies, options, &pairs);
    if (nets_shorted == 0) return;
    assert(seeds.len >= 2);

    var w: Writer = .{ .store = design.store, .strings = strings, .markers = options.markers };
    defer w.deinit(scratch);
    var landings: std.ArrayList([3]u32) = .empty;
    defer landings.deinit(scratch);
    try graph.landingsInto(scratch, design.store, layout.connectivity, &landings);
    var sg: ShapeGraph = .{};
    defer sg.deinit(scratch);
    var work: Work = .{};
    defer work.deinit(scratch);
    var built: NetId = .none;
    var analysed: u64 = 0;
    var spent: u64 = 0;
    for (pairs.items) |*pair| {
        if (pair.held != null) continue;
        if (analysed > 0 and spent >= options.work) {
            pair.held = .run_work;
            continue;
        }
        const p = pair.*;
        if (built != p.net) {
            try graph.buildInto(scratch, design.store, design.nets, landings.items, p.net, options.scope, &sg);
            built = p.net;
        }
        try analysePair(scratch, design, layout, &sg, seeds, p, options, &work, &w);
        analysed += 1;
        spent += sg.nodeCount() + sg.adj.items.len;
    }
    try deferredRows(scratch, seeds, pairs.items, &w);
    const per_pair = [_]Kind{ .short_routes, .short_articulation, .short_bridge, .short_cut, .short_route, .short_uncuttable };
    try w.flush(gpa, strings, &per_pair, analysed, out, runs);
    try w.flush(gpa, strings, &.{.short_deferred}, nets_shorted, out, runs);
}

// ---- private ----

/// Every label with its net, ascending by net, name and shape, each
/// `(name, shape)` once; owned by the caller.
fn seedsOf(gpa: Allocator, design: Design, labels: []const Label) Allocator.Error![]Seed {
    const seeds = try gpa.alloc(Seed, labels.len);
    errdefer gpa.free(seeds);
    for (seeds, labels) |*s, l| {
        s.* = .{ .net = design.nets.netOf(l.poly), .name = l.name, .poly = l.poly };
        assert(s.net != .none);
    }
    std.mem.sortUnstable(Seed, seeds, {}, Seed.less);
    var kept: usize = 0;
    for (seeds) |s| {
        if (kept > 0 and std.meta.eql(seeds[kept - 1], s)) continue;
        seeds[kept] = s;
        kept += 1;
    }
    return gpa.realloc(seeds, kept);
}

/// The pairs of names per net, ordered and marked held (module doc), into
/// `out`; returns the nets carrying two or more names.
fn pairsInto(gpa: Allocator, seeds: []const Seed, supplies: []const StrId, options: Options, out: *std.ArrayList(Pair)) Allocator.Error!u32 {
    var names: std.ArrayList(StrId) = .empty;
    defer names.deinit(gpa);
    var nets: u32 = 0;
    var at: usize = 0;
    while (at < seeds.len) {
        const net = seeds[at].net;
        names.clearRetainingCapacity();
        while (at < seeds.len and seeds[at].net == net) : (at += 1) {
            if (names.items.len == 0 or names.items[names.items.len - 1] != seeds[at].name) try names.append(gpa, seeds[at].name);
        }
        if (names.items.len < 2) continue;
        nets += 1;
        var on_net: u32 = 0;
        for (names.items, 0..) |a, i| for (names.items[i + 1 ..]) |b| {
            if (!selected(options.nets, a, b)) continue;
            const supply = isOneOf(supplies, a) or isOneOf(supplies, b);
            try out.append(gpa, .{ .net = net, .names = .{ a, b }, .supply = supply, .held = if (on_net >= pairs_max) .net_pairs else null });
            on_net += 1;
        };
    }
    if (!options.supplies_first) return nets;
    // Supply pairs first; when any is analysed, every other pair is held.
    std.mem.sort(Pair, out.items, {}, supplyFirst);
    const any_supply = for (out.items) |p| {
        if (p.supply and p.held == null) break true;
    } else false;
    if (any_supply) for (out.items) |*p| {
        if (!p.supply and p.held == null) p.held = .supplies_first;
    };
    return nets;
}

fn selected(nets: []const StrId, a: StrId, b: StrId) bool {
    return nets.len == 0 or isOneOf(nets, a) or isOneOf(nets, b);
}

fn isOneOf(set: []const StrId, name: StrId) bool {
    return std.mem.indexOfScalar(StrId, set, name) != null;
}

/// Supply pairs before the rest; each group keeps its net and name order.
fn supplyFirst(_: void, a: Pair, b: Pair) bool {
    if (a.supply != b.supply) return a.supply;
    if (a.net != b.net) return @backingInt(a.net) < @backingInt(b.net);
    if (a.names[0] != b.names[0]) return @backingInt(a.names[0]) < @backingInt(b.names[0]);
    return @backingInt(a.names[1]) < @backingInt(b.names[1]);
}

/// One pair's rows over its net's graph.
fn analysePair(gpa: Allocator, design: Design, layout: Layout, sg: *const ShapeGraph, seeds: []const Seed, p: Pair, options: Options, work: *Work, w: *Writer) Allocator.Error!void {
    const store = design.store;
    const n = sg.nodeCount();
    try work.role.resize(gpa, n);
    const role = work.role.items;
    for (role, sg.poly.items) |*r, poly| {
        const layer = store.polyLayer(poly);
        const global = std.mem.indexOfScalar(LayerId, layout.connectivity.global, layer) != null;
        const off = options.cut_layers.len > 0 and std.mem.indexOfScalar(LayerId, options.cut_layers, layer) == null;
        r.* = if (global or off) .fixed else .cuttable;
    }
    // The pair's labelled shapes inside the graph; one shape with both names
    // is a short no cut can break.
    var first: [2]PolyId = .{ report.no_shape, report.no_shape };
    for (seeds) |s| {
        if (s.net != p.net) continue;
        const side: usize = if (s.name == p.names[0]) 0 else if (s.name == p.names[1]) 1 else continue;
        const v = sg.node_of.items[@backingInt(s.poly)];
        if (v == graph.none) continue;
        if (first[side] == report.no_shape) first[side] = s.poly;
        const want: Role = if (side == 0) .source else .sink;
        if (role[v] == .source or role[v] == .sink) {
            if (role[v] != want) {
                try w.push(gpa, .{ .kind = .short_uncuttable, .a = s.poly, .measured = .count(1), .limit = .count(1), .names = p.names, .mark = .{ .shape = s.poly } });
                return;
            }
            continue;
        }
        role[v] = want;
    }
    // A name with no shape inside the selection: the pair is not in it.
    if (first[0] == report.no_shape or first[1] == report.no_shape) return;
    const g = sg.view();
    const routes_row: rows.Row = .{ .kind = .short_routes, .a = first[0], .b = first[1], .measured = .count(0), .limit = .count(routes_max), .names = p.names };
    if (!try separate.separatorsInto(gpa, g, role, &work.sep)) {
        try w.push(gpa, routes_row);
        return;
    }
    for (work.sep.shapes.items) |v| {
        const poly = sg.poly.items[v];
        try w.push(gpa, .{ .kind = .short_articulation, .a = poly, .measured = .count(1), .limit = .count(1), .names = p.names, .mark = .{ .shape = poly } });
    }
    for (work.sep.joins.items) |j| {
        const pair = [2]PolyId{ sg.poly.items[j[0]], sg.poly.items[j[1]] };
        try w.push(gpa, .{ .kind = .short_bridge, .a = pair[0], .b = pair[1], .measured = .count(1), .limit = .count(1), .names = p.names, .mark = .{ .join = pair } });
    }
    const found = try flow.routesInto(gpa, g, role, sg.vias_from, routes_max, &work.routes);
    const k: u32 = switch (found) {
        .exact => |k| k,
        .capped => routes_max + 1,
        .uncuttable => {
            try stepRows(gpa, w, .short_uncuttable, sg, work.routes.route(0), .{ .route = 1, .routes = 1 }, p.names);
            return;
        },
    };
    // Menger: a single shape fixes it exactly when one route is all there
    // is; a single join only then too.
    if (found == .exact) assert((work.sep.shapes.items.len > 0) == (k == 1));
    if (k >= 2) assert(work.sep.joins.items.len == 0);
    var row = routes_row;
    row.measured = .count(k);
    try w.push(gpa, row);
    if (k < 2) return;
    for (work.routes.cut.items, 1..) |v, i| {
        const poly = sg.poly.items[v];
        try w.push(gpa, .{ .kind = .short_cut, .a = poly, .measured = .count(@intCast(i)), .limit = .count(k), .names = p.names, .place = .cut, .mark = .{ .shape = poly } });
    }
    const listed: u16 = @intCast(work.routes.count());
    for (0..listed) |r| try stepRows(gpa, w, .short_route, sg, work.routes.route(@intCast(r)), .{ .route = @intCast(r + 1), .routes = listed }, p.names);
}

/// One row per step of `route`, measured the step against the steps,
/// placed as step `place`'s route.
fn stepRows(gpa: Allocator, w: *Writer, kind: Kind, sg: *const ShapeGraph, route: []const u32, place: @FieldType(report.Place, "step"), names: [2]StrId) Allocator.Error!void {
    assert(route.len >= 2);
    assert(place.route >= 1 and place.route <= place.routes);
    const steps: u32 = @intCast(route.len - 1);
    for (route[0..steps], route[1..], 1..) |a, b, step| {
        const pair = [2]PolyId{ sg.poly.items[a], sg.poly.items[b] };
        try w.push(gpa, .{ .kind = kind, .a = pair[0], .b = pair[1], .measured = .count(@intCast(step)), .limit = .count(steps), .names = names, .place = .{ .step = place }, .mark = .{ .step = pair } });
    }
}

/// One `lvs.short_deferred` row per net and cause with held pairs: on its
/// lowest labelled shape, measured the pairs held for that cause against
/// the pairs selected, naming the first of them.
fn deferredRows(gpa: Allocator, seeds: []const Seed, pairs: []const Pair, w: *Writer) Allocator.Error!void {
    var nets: std.ArrayList(NetId) = .empty;
    defer nets.deinit(gpa);
    for (pairs) |p| if (p.held != null and std.mem.indexOfScalar(NetId, nets.items, p.net) == null) try nets.append(gpa, p.net);
    for (nets.items) |net| {
        var held: std.enums.EnumArray(Deferral, u32) = .initFill(0);
        var names: std.enums.EnumArray(Deferral, [2]StrId) = .initUndefined();
        var total: u32 = 0;
        for (pairs) |p| if (p.net == net) {
            total += 1;
            const why = p.held orelse continue;
            if (held.get(why) == 0) names.set(why, p.names);
            held.getPtr(why).* += 1;
        };
        const lowest = for (seeds) |s| (if (s.net == net) break s.poly) else unreachable;
        for (std.enums.values(Deferral)) |why| {
            if (held.get(why) == 0) continue;
            try w.push(gpa, .{ .kind = .short_deferred, .a = lowest, .measured = .count(held.get(why)), .limit = .count(total), .names = names.get(why), .place = .{ .deferred = why } });
        }
    }
}
