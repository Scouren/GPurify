//! Closed-form extraction from the deck's process stack: the analytical
//! spine. In: every net's polygons (`NetPolys`), the deck's conductors,
//! global layers and vias, its stack. Out: a canonical `ParasiticNetwork`,
//! per conductor region a series R and a ground C, lateral and interlayer
//! coupling C, and via R. Ported from crates/extract/src/analytical.rs (the
//! spine, the regions and their R and C; coupling is lateral.zig and
//! overlap.zig, via resistance joins.zig, the formulas closed_form.zig).
//!
//! A region is one edge-connected piece of a net's merged shapes on one
//! layer (conductor.zig), so a wire reads the same however it was cut into
//! polygons. R is `Rs·L/W` of the rectangle with the region's area and
//! perimeter; C is `Ca·A + Cf·P`. Coupling is plates between shapes
//! with no metal between them, and the fringe of each side, shared between the
//! metal beside, under and over it and taken off the ground C (fringe.zig,
//! wire_fringe.zig); ends, corners and second neighbours have no term. A layer
//! with 45-degree edges is read on its true outline (report P15): area and
//! perimeter exact, plates overlapping by their trapezoids' shared area,
//! sidewalls facing along their own direction (lateral.zig). A layer with an
//! edge at another angle is refused. A deck's process effects (report P10,
//! P11, P12: etch bias, sheet and thickness tables, mask colours,
//! cross-sections, via tables) rewrite the regions, couplings and vias they
//! name (process/root.zig); with none, nothing changes.
//! With pattern tables (`Problem.patterns`, pattern/root.zig) every
//! region on a table layer takes its ground C and its couplings from
//! them instead, and the closed forms keep only what joins two layers the
//! tables leave out. On a table layer the resistance effects apply (sheet,
//! density, mask sheets); one that moves capacitance (an etch bias, a
//! sidewall profile, a mask shift) is refused, as the tables price the
//! drawn shapes (`PatternEffects`).
//!
//! Contents:
//! - `pub const CutLaw = struct { layer: LayerId, ohm_um2: f64 }`
//! - `pub const Problem = struct { store, nets, conductors, global, vias, stack, halo, grid, resistance, effects, clamps, patterns, cut_laws, fill, absent, capacitors }`
//! - `pub const Error = error{ Undescribed, UndescribedVia, InvalidGeometry, TooManyTerminals, MeshTooLarge, EffectsUnmodelled, PatternEffects } || process.Error || Allocator.Error`
//! - `pub const Refusal = struct { layer: LayerId }`
//! - `pub fn extractInto(gpa: Allocator, problem: Problem, out: *ParasiticNetwork, refusal: *Refusal) Error!void`
//! - `pub fn patternFlagsInto(gpa: Allocator, problem: Problem, t: pattern.Table, flags: *std.ArrayList(pattern.pieces.Flag), refusal: *Refusal) Error!void`
//! - `pub fn patternsInto(gpa: Allocator, rects: *const RectStore, problem: Problem, out: *ParasiticNetwork) Allocator.Error!void`
//! - `pub fn nodeRectsInto(gpa: Allocator, problem: Problem, node: *std.ArrayList(NodeId), rect: *std.ArrayList(Bbox), refusal: *Refusal) Error!void`
//! - `pub const Sites = struct { net, box, layer_start, layer }`, `pub const no_site: u32`
//! - `pub fn siteNodesInto(gpa: Allocator, store: *const GeometryStore, nets: *const NetPolys, global: []const LayerId, sites: Sites, out: []u32, refusal: *Refusal) Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Bbox = geom.Bbox;
const Grid = geom.Grid;
const LayerId = geom.LayerId;
const GeometryStore = geom.GeometryStore;
const stack_mod = @import("stack.zig");
const Stack = stack_mod.Stack;
const Vias = stack_mod.Vias;
const NetPolys = @import("net_polys.zig").NetPolys;
const Regions = @import("conductor.zig").Regions;
const network_mod = @import("network.zig");
const NodeId = network_mod.NodeId;
const ParasiticNetwork = network_mod.ParasiticNetwork;
const RectStore = @import("rects.zig").RectStore;
const Shares = @import("shares.zig").Shares;
const capacitors_mod = @import("capacitors.zig");
const joins = @import("joins.zig");
const lateral = @import("lateral.zig");
const overlap = @import("overlap.zig");
const resist = @import("resist/spine.zig");
const pattern = @import("pattern/root.zig");
const trapezoid = @import("trapezoid.zig");
const process = @import("process/root.zig");

/// A cut layer whose every cut reads `ohm_um2 / area`, its drawn area in
/// µm²: a filled cylinder of resistivity `ρ` and length `L` has `ohm_um2 =
/// ρ·L`.
pub const CutLaw = struct { layer: LayerId, ohm_um2: f64 };

/// What the closed forms read: the store and its nets, the deck's `connect`
/// lines as plain columns, its stack, its coupling reach and the grid.
pub const Problem = struct {
    store: *const GeometryStore,
    nets: *const NetPolys,
    /// The layers that carry a net, in deck order: the coupling joins visit
    /// them in this order.
    conductors: []const LayerId,
    /// The `connect global` layers: no parasitics, no stack row needed.
    global: []const LayerId,
    vias: Vias,
    stack: Stack,
    /// Lateral coupling reach in thicknesses of the layer (the deck's
    /// `coupling_halo`); two rectangles farther apart do not couple.
    halo: f64,
    grid: Grid,
    /// How a region's resistance is read: by default the rectangle of its
    /// area and perimeter, else between its terminals (resist/spine.zig).
    resistance: resist.Options = .{},
    /// The deck's process effects (process/root.zig); none by default.
    effects: process.Effects = .{},
    /// Where the layers a process table was read past its grid on are
    /// noted, once each; null to note none.
    clamps: ?*process.Clamps = null,
    /// Pattern capacitance tables: a region on one of their layers takes
    /// its capacitance from them, validated against `stack` by the caller
    /// (`pattern.table.validate`). Null: closed forms throughout.
    patterns: ?pattern.Table = null,
    /// Cut layers whose cuts' resistance is a law of their area (a TSV's
    /// `resistivity`, tsv.zig), in place of the stack's value per cut.
    cut_laws: []const CutLaw = &.{},
    /// The deck's `pex_fill` layers: one at the height and thickness of
    /// another conductor layer couples sideways to its shapes as if the two
    /// were one layer (lateral.zig).
    fill: []const LayerId = &.{},
    /// Nets read as not drawn, ascending: fill the deck ignores. Their
    /// shapes stand in no coupling's way and couple to nothing.
    absent: []const u32 = &.{},
    /// The recognised capacitors: inside one its plates do not couple, the
    /// device's model holding that (capacitors.zig).
    capacitors: capacitors_mod.Capacitors = .{},
};

/// Why the closed forms refused a design; `Refusal.layer` names the layer
/// whose parasitics are unknown, rather than reading it as a perfect wire.
pub const Error = error{
    /// A conductor layer holds a net's shapes, but no stack row gives it a
    /// positive, finite sheet resistance.
    Undescribed,
    /// A via layer has a cut joining two conductor plates, but no stack row
    /// gives it a positive, finite resistance per cut.
    UndescribedVia,
    /// A net's shapes on the layer are not simple rings with every edge
    /// horizontal, vertical or at 45 degrees, so they cannot be merged into
    /// conductors exactly (`nodeRectsInto`: not rectilinear); or a
    /// recognised capacitor's marker is not.
    InvalidGeometry,
    /// A region on the layer has more terminals than
    /// `resist.max_terminals` for its resistance to be solved between.
    TooManyTerminals,
    /// A region on the layer needs more cells than `resist.grid.max_cells`
    /// for its resistance to be solved at the stated pitch.
    MeshTooLarge,
    /// Process effects beside `resistance path|mesh`, which reads none.
    EffectsUnmodelled,
    /// An effect that moves capacitance (an etch bias, a sidewall profile,
    /// a mask shift) on a layer the pattern tables price.
    PatternEffects,
} || process.Error || Allocator.Error;

pub const Refusal = struct { layer: LayerId = @fromBackingInt(0) };

/// Places to find on the network, one row each: a net, a box on it (a
/// device's channel, a label's shape), and the layers its region may be on,
/// CSR (`layer[layer_start[i]..layer_start[i + 1]]`).
pub const Sites = struct {
    net: []const u32,
    box: []const Bbox,
    layer_start: []const u32,
    layer: []const LayerId,
};

/// A site no region meets.
pub const no_site: u32 = std.math.maxInt(u32);

/// Extracts every net into `out` (cleared), left in canonical order. Net
/// `k`'s nodes follow those of nets `0..k`; a net of `n` regions has `n + 1`
/// nodes, its regions ascending by layer: region `i` puts a ground C on node
/// `i` and a resistor from node `i` to `i + 1`. A net with no region (shapes
/// on global layers only) has no node. An element that comes out zero is
/// left out.
///
/// Errors, in this order: `Undescribed` for the lowest non-global layer that
/// holds a net's shape and is not described; `InvalidGeometry` for the first
/// net, in net order, with a layer that does not validate; `UndescribedVia`
/// for the first via row, in deck order, with a cut on both plates and no
/// resistance per cut; `PatternEffects` for the first effect row that
/// moves capacitance on a pattern-table layer. `out` holds no usable
/// network then.
///
/// With `problem.resistance` other than `region`, each region's resistance
/// is solved between its terminals (resist/spine.zig): region `i` is still
/// node `i`, a net has no closing node, and `TooManyTerminals` or
/// `MeshTooLarge` may refuse a region after `UndescribedVia`.
pub fn extractInto(gpa: Allocator, problem: Problem, out: *ParasiticNetwork, refusal: *Refusal) Error!void {
    out.clear();
    try refuseUndescribed(gpa, problem, refusal);
    var regions: Regions = .empty;
    defer regions.deinit(gpa);
    try regionsInto(gpa, problem.store, problem.nets, problem.global, .octilinear, null, &regions, refusal);
    for (problem.effects.layers) |e| {
        const moves = e.bias != null or !e.profile.isPlain() or if (e.colour) |c| c.shift_nm[0] != 0.0 or c.shift_nm[1] != 0.0 else false;
        if (moves and pattern.covers(problem.patterns, e.layer)) {
            refusal.layer = e.layer;
            return error.PatternEffects;
        }
    }
    if (problem.resistance.model != .region) {
        if (!problem.effects.isEmpty()) return error.EffectsUnmodelled;
        return resist.networkInto(gpa, problem, &regions, out, refusal);
    }
    const node_of = try gpa.alloc(NodeId, regions.len());
    defer gpa.free(node_of);
    // Region `i`'s node, past one closing node for each net before its own.
    var closed: usize = 0;
    for (node_of, 0..) |*node, r| {
        closed += @intFromBool(r > 0 and regions.net.items[r] != regions.net.items[r - 1]);
        node.* = .at(r + closed);
    }
    const colour = try gpa.alloc(u8, regions.len());
    defer gpa.free(colour);
    const values = try gpa.alloc([2]f64, regions.len());
    defer gpa.free(values);
    try valuesInto(gpa, &regions, problem, values, colour, refusal);
    var rects: RectStore = .empty;
    defer rects.deinit(gpa);
    try rects.build(gpa, problem.store, problem.vias.cut, &regions, node_of);
    rects.region_colour = colour;
    rects.absent = problem.absent;
    var own: capacitors_mod.Own = .{};
    defer own.deinit(gpa);
    try own.build(gpa, problem.capacitors, &refusal.layer);
    rects.own = &own;
    var shares: Shares = try .init(gpa, regions.len());
    defer shares.deinit(gpa);
    try lateral.coupleInto(gpa, &rects, problem, &shares, refusal);
    try overlap.overlapsInto(gpa, &rects, problem, &shares);
    try nodesInto(gpa, &regions, values, &shares, node_of, out);
    try shares.couplingsInto(gpa, &rects, out);
    try patternsInto(gpa, &rects, problem, out);
    try joins.viasInto(gpa, &rects, problem, out, refusal);
    try out.sortCanonical(gpa);
}

/// Every rectangle the tables `t` do not cover, as `pattern.pieces.collectInto`
/// flags it (a layer above the substrate with no row, a rectangle
/// narrower than its row's width, a neighbour nearer than its first
/// spacing), into `flags` (cleared), rectangles in layer order. Errors:
/// `InvalidGeometry`, as `extractInto` gives it.
pub fn patternFlagsInto(gpa: Allocator, problem: Problem, t: pattern.Table, flags: *std.ArrayList(pattern.pieces.Flag), refusal: *Refusal) Error!void {
    flags.clearRetainingCapacity();
    var regions: Regions = .empty;
    defer regions.deinit(gpa);
    try regionsInto(gpa, problem.store, problem.nets, problem.global, .octilinear, null, &regions, refusal);
    const node_of = try gpa.alloc(NodeId, regions.len());
    defer gpa.free(node_of);
    for (node_of, 0..) |*n, r| n.* = .at(r);
    var rects: RectStore = .empty;
    defer rects.deinit(gpa);
    try rects.build(gpa, problem.store, &.{}, &regions, node_of);
    var p: pattern.Pieces = .{};
    defer p.deinit(gpa);
    try pattern.pieces.collectInto(gpa, rectsOf(&rects), t, problem.stack, problem.grid, &p);
    try flags.appendSlice(gpa, p.flag.items);
}

/// The pattern capacitance of every region on a table layer into `out`,
/// on the nodes `rects` tags; nothing without tables.
pub fn patternsInto(gpa: Allocator, rects: *const RectStore, problem: Problem, out: *ParasiticNetwork) Allocator.Error!void {
    const t = problem.patterns orelse return;
    var p: pattern.Pieces = .{};
    defer p.deinit(gpa);
    try pattern.capacitanceInto(gpa, rectsOf(rects), t, problem.stack, problem.grid, &p, out);
}

/// The conductor rectangles behind the nodes `extractInto` allocates for
/// the same problem: each region's disjoint rectangles tagged with its node,
/// ascending by node, into `node` and `rect` (cleared). A net's closing node
/// has none. A caller placing elements on geometry of its own (the Liberty
/// circuit) reads each node's place here. Errors: `InvalidGeometry`, as
/// `extractInto` gives it, and for a 45-degree edge too: a trapezoid is no
/// rectangle.
pub fn nodeRectsInto(gpa: Allocator, problem: Problem, node: *std.ArrayList(NodeId), rect: *std.ArrayList(Bbox), refusal: *Refusal) Error!void {
    node.clearRetainingCapacity();
    rect.clearRetainingCapacity();
    var regions: Regions = .empty;
    defer regions.deinit(gpa);
    try regionsInto(gpa, problem.store, problem.nets, problem.global, .rectilinear, null, &regions, refusal);
    var next: usize = 0;
    for (0..regions.len()) |r| {
        const rects = regions.rectsOf(@intCast(r));
        try node.appendNTimes(gpa, .at(next), rects.len);
        try rect.appendSlice(gpa, rects);
        // A net's last region is followed by its closing node.
        const closes = r + 1 == regions.len() or regions.net.items[r + 1] != regions.net.items[r];
        next += @as(usize, 1) + @intFromBool(closes);
    }
}

/// Each site's node in the network `extractInto` builds over the same
/// store, nets and global layers, as its index in its net's run of nodes
/// (region `i` of a net is its node `i`): the region of the site's net, on
/// one of its layers, whose rectangles touch or cover its box most (the
/// lower on a tie), into `out`, one per site; `no_site` where none meets it
/// (a net drawn only on global layers, a box no region of those layers
/// touches). A corner is no touch. Errors: `InvalidGeometry`, as
/// `extractInto` gives it.
///
/// A net's sites and regions are swept together along x, so a site is
/// measured against the regions its x span may meet, not all of its net's;
/// nets with no site are not read.
pub fn siteNodesInto(gpa: Allocator, store: *const GeometryStore, nets: *const NetPolys, global: []const LayerId, sites: Sites, out: []u32, refusal: *Refusal) Error!void {
    assert(out.len == sites.net.len and sites.box.len == sites.net.len and sites.layer_start.len == sites.net.len + 1);
    @memset(out, no_site);
    const net_count = nets.start.items.len -| 1;
    const order = try gpa.alloc(u32, sites.net.len);
    defer gpa.free(order);
    for (order, 0..) |*o, i| o.* = @intCast(i);
    std.mem.sortUnstable(u32, order, sites, siteLess);
    const wanted = try gpa.alloc(bool, net_count);
    defer gpa.free(wanted);
    @memset(wanted, false);
    for (sites.net) |n| if (n < net_count) {
        wanted[n] = true;
    };
    var regions: Regions = .empty;
    defer regions.deinit(gpa);
    try regionsInto(gpa, store, nets, global, .octilinear, wanted, &regions, refusal);
    const box = try gpa.alloc(Bbox, regions.len());
    defer gpa.free(box);
    const by_x = try gpa.alloc(u32, regions.len());
    defer gpa.free(by_x);
    for (box, by_x, 0..) |*b, *x, r| {
        const rects = regions.rectsOf(@intCast(r));
        b.* = rects[0];
        for (rects[1..]) |rect| b.* = b.merge(rect);
        x.* = @intCast(r);
    }
    var active: std.ArrayList(u32) = .empty;
    defer active.deinit(gpa);
    var at: usize = 0;
    var first: usize = 0;
    while (at < order.len and sites.net[order[at]] < net_count) {
        const net = sites.net[order[at]];
        while (first < regions.len() and regions.net.items[first] < net) first += 1;
        var end = first;
        while (end < regions.len() and regions.net.items[end] == net) end += 1;
        std.mem.sortUnstable(u32, by_x[first..end], box, boxLess);
        active.clearRetainingCapacity();
        var next = first;
        while (at < order.len and sites.net[order[at]] == net) : (at += 1) {
            const i = order[at];
            const site = sites.box[i];
            while (next < end and box[by_x[next]].xlo <= site.xhi) : (next += 1) try active.append(gpa, by_x[next]);
            const layers = sites.layer[sites.layer_start[i]..sites.layer_start[i + 1]];
            var best: i128 = 0;
            var kept: usize = 0;
            for (active.items) |r| {
                // Sites ascend in x: a region behind this one is behind all.
                if (box[r].xhi < site.xlo) continue;
                active.items[kept] = r;
                kept += 1;
                if (!box[r].overlaps(site) or std.mem.findScalar(LayerId, layers, regions.layer.items[r]) == null) continue;
                const touch = contactOf(&regions, r, site);
                const node: u32 = @intCast(r - first);
                if (touch > best or (touch == best and touch > 0 and node < out[i])) {
                    best = touch;
                    out[i] = node;
                }
            }
            active.shrinkRetainingCapacity(kept);
        }
        first = end;
    }
}

// ---- private ----

/// How much of `box` region `r` touches or covers.
fn contactOf(regions: *const Regions, r: u32, box: Bbox) i128 {
    var touch: i128 = 0;
    for (regions.rectsOf(r), regions.slopesOf(r)) |rect, slopes| {
        touch += if (slopes.isFlat()) rect.contact(box) else trapezoid.contact(.of(rect, slopes), box);
    }
    return touch;
}

fn siteLess(sites: Sites, a: u32, b: u32) bool {
    if (sites.net[a] != sites.net[b]) return sites.net[a] < sites.net[b];
    if (sites.box[a].xlo != sites.box[b].xlo) return sites.box[a].xlo < sites.box[b].xlo;
    return a < b;
}

fn boxLess(box: []const Bbox, a: u32, b: u32) bool {
    return if (box[a].xlo != box[b].xlo) box[a].xlo < box[b].xlo else a < b;
}

/// `rects` as the pattern lookup reads them.
fn rectsOf(rects: *const RectStore) pattern.Rects {
    return .{ .store = &rects.store, .net = rects.net.items, .node = rects.node.items, .own = rects.own };
}

/// The lowest non-global layer that holds a net's shape and is not
/// described.
fn refuseUndescribed(gpa: Allocator, problem: Problem, refusal: *Refusal) Error!void {
    const on_net = try gpa.alloc(bool, problem.store.layerCount());
    defer gpa.free(on_net);
    @memset(on_net, false);
    for (problem.nets.polys.items) |poly| on_net[@backingInt(problem.store.polyLayer(poly))] = true;
    for (on_net, 0..) |held, l| {
        const layer: LayerId = @fromBackingInt(@intCast(l));
        if (!held or stack_mod.isGlobal(problem.global, layer) or stack_mod.described(problem.stack, layer)) continue;
        refusal.layer = layer;
        return error.Undescribed;
    }
}

/// Every net's regions, nets ascending, so the nodes `nodesInto` allocates
/// are grouped by net; with `wanted`, the nets it flags alone. A global
/// layer makes none.
fn regionsInto(gpa: Allocator, store: *const GeometryStore, nets: *const NetPolys, global: []const LayerId, angles: geom.view.Angles, wanted: ?[]const bool, regions: *Regions, refusal: *Refusal) Error!void {
    const keep = try gpa.alloc(bool, store.layerCount());
    defer gpa.free(keep);
    for (keep, 0..) |*k, l| k.* = !stack_mod.isGlobal(global, @fromBackingInt(@intCast(l)));
    const net_count: u32 = @intCast(nets.start.items.len -| 1);
    for (0..net_count) |net| {
        if (wanted) |w| if (!w[net]) continue;
        if (try regions.pushNet(gpa, store, nets.polysOf(@intCast(net)), @intCast(net), keep, angles)) |layer| {
            refusal.layer = layer;
            return error.InvalidGeometry;
        }
    }
}

/// Every region's R, ohms, and ground C with nothing near it, fF, into
/// `values`, and its mask into `colour`. Length and width are the sides of
/// the rectangle with the region's area and perimeter (`Regions.sides`).
fn valuesInto(gpa: Allocator, regions: *const Regions, problem: Problem, values: [][2]f64, colour: []u8, refusal: *Refusal) Error!void {
    const stack = problem.stack;
    const n = regions.len();
    assert(values.len == n and colour.len == n);
    const ohm = try gpa.alloc(f64, n);
    defer gpa.free(ohm);
    const ff = try gpa.alloc(f64, n);
    defer gpa.free(ff);
    // Per-region closed forms: a plain map, every region independent. A
    // region's layer is described: `refuseUndescribed` ran first.
    for (regions.layer.items, ohm, ff, 0..) |layer, *r, *c, region| {
        const row = @backingInt(layer);
        const sides = regions.sides(@intCast(region));
        r.* = if (sides[1] > 0.0) stack.sheet_res_ohm_sq[row] * (sides[0] / sides[1]) else 0.0;
        c.* = if (pattern.covers(problem.patterns, layer)) 0.0 else regions.groundFf(@intCast(region), stack_mod.value(stack.area_cap_af_um2, row), stack_mod.value(stack.fringe_cap_af_um, row), problem.grid);
    }
    @memset(colour, process.no_colour);
    if (!problem.effects.isEmpty()) {
        var why: process.Refusal = .{};
        const ctx: process.Regional = .{ .regions = regions, .store = problem.store, .stack = stack, .effects = &problem.effects, .grid = problem.grid };
        process.regionsInto(gpa, ctx, ohm, ff, colour, problem.clamps, &why) catch |err| {
            refusal.layer = why.layer;
            return err;
        };
    }
    for (values, ohm, ff) |*v, r, c| v.* = .{ r, c };
}

/// Every region's node, ground C and R, net by net, into `out`. Region `i`
/// of a net is a resistor from node `i` to `i + 1`, chained in region order
/// (a comb's fingers come out in series; the net's total is unchanged), and
/// a net closes on one more node. The ground C is `values`' less what the
/// metal around the region takes of it (`shares`).
fn nodesInto(gpa: Allocator, regions: *const Regions, values: []const [2]f64, shares: *const Shares, node_of: []const NodeId, out: *ParasiticNetwork) Allocator.Error!void {
    const n = regions.len();
    assert(values.len == n and node_of.len == n);
    var first: usize = 0;
    while (first < n) {
        const net = regions.net.items[first];
        var end = first;
        while (end < n and regions.net.items[end] == net) end += 1;
        for (first..end) |region| {
            const node: NodeId = .at(out.node_net.items.len);
            assert(node == node_of[region] and @backingInt(node) + 1 < std.math.maxInt(u32));
            try out.node_net.append(gpa, net);
            try out.node_layer.append(gpa, regions.layer.items[region]);
            // Zero values are dropped: a zero-ohm resistor is a short.
            const ohm = values[region][0];
            const ff = shares.groundOf(region, values[region][1]);
            if (ff > 0.0 and std.math.isFinite(ff)) try out.push(gpa, node, .ground, .ground_cap, ff);
            if (ohm > 0.0 and std.math.isFinite(ohm)) try out.push(gpa, node, .at(@backingInt(node) + 1), .resistance, ohm);
        }
        try out.node_net.append(gpa, net);
        try out.node_layer.append(gpa, regions.layer.items[end - 1]);
        first = end;
    }
}
