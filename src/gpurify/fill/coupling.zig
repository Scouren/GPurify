//! Timing-aware fill: the critical nets a `fill` line names, the keep-out
//! from them, and the lateral coupling a fill square adds to each. In: the
//! loaded layout, its extracted nets, the line's `critical` key and its
//! `avoid` layers. Out: every critical net's merged rectangles on the
//! `avoid` conductors, and per square its coupling to each net, fF.
//!
//! A net is critical when one of its names (its labels) matches the
//! pattern (`*` any run, `?` one character). The coupling is the most the
//! analytical extraction finds between a square and a net's rectangle
//! (src/extract/lateral.zig, fringe.zig) when their projections overlap by
//! a run on one axis and a gap separates them on the other:
//!
//! - on one plane, the closed form of two wires facing each other
//!   (`wire_fringe.facingOverPlane`, `facingBetweenPlanes`), fading over
//!   the outer half of the `coupling_halo`, with the deck's own height as
//!   the plane and the net's wire as wide as the reach: a nearer plane or a
//!   narrower wire takes less. A layer without a height or a `fringe_cap`
//!   couples as parallel plates, `ε₀·k·t·L/S`, there and here.
//! - on two planes, the fringe of each one's side that lands on the other.
//!
//! Nothing is left out for a shape that stands between, so never less. The
//! square's own capacitance to ground is the conductor's `area_cap` and
//! `fringe_cap` over its area and perimeter (closed_form.zig's
//! `groundCapacitance`).
//! What a net gains is what PEX's fill treatment makes of that one-piece
//! network (src/extract/fill/, the deck's `pex_fill` line for the fill
//! layer, floating by default): the lateral coupling itself for grounded
//! fill, the Kron reduction of the charge-free piece for floating fill
//! (`c₁(c₂ + c_g)/(c₁ + c₂ + c_g)` for a piece between two nets), nothing
//! for ignored fill. Squares do not couple to each other here, so the
//! pieces reduce one at a time and their loads add.
//!
//! That load is an estimate: a piece also couples to its neighbours and to
//! the metal above and below, which raises a floating piece's load, never
//! past the lateral coupling whole (tying a piece to ground only raises
//! what a net sees of it). So `max_coupling` is held against the lateral
//! coupling whole, whatever the treatment, and under it no square is drawn
//! over or under a critical net (`Critical.kept`), where the extraction
//! would add plate coupling the sum has no term for. In the extraction's
//! model, then, no square brings a net more than its part of the bound. One
//! thing has no term: a square beside a third wire draws that wire's fringe
//! in towards it, a few percent of what the wire already gave the net.
//!
//! Contents:
//! - `pub const Critical = struct`, `Critical.count`, `Critical.reach`
//! - `pub const Plane = struct`
//! - `pub fn collect(scratch: Allocator, loaded: *const Loaded, extracted: *const Extracted, c: FillCritical, avoid: []const LayerId, fill: LayerId, density: LayerId, out: *Critical) Allocator.Error!void`
//! - `pub fn addSite(c: *const Critical, site: Bbox, near: []const u32, grid: Grid, per_net_ff: []f64) f64`
//! - `pub fn load(gpa: Allocator, lateral_ff: []const f64, ground_ff: f64, treatment: FillTreatment, fill_layer: LayerId, per_net_ff: []f64) Allocator.Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Bbox = geom.Bbox;
const Dbu = geom.Dbu;
const Grid = geom.Grid;
const LayerId = geom.LayerId;
const ingest = @import("ingest");
const nets = @import("nets.zig");
const FillCritical = ingest.deck.FillCritical;
const FillTreatment = ingest.deck.FillTreatment;
const extract = @import("extract");
const closed_form = extract.closed_form;
const wire = extract.wire_fringe;
const ParasiticNetwork = extract.network.ParasiticNetwork;
const NodeId = extract.network.NodeId;
const Loaded = @import("../load.zig").Loaded;
const Extracted = @import("../extracted.zig").Extracted;

/// The critical nets, by slot in name order, and their rectangles. `slot`
/// and `plane` have one row per rectangle.
pub const Critical = struct {
    /// Each net's first name that matches; a net's slot is its index.
    names: []const []const u8 = &.{},
    /// Those on the `avoid` conductors, then, from `kept`, those on every
    /// other conductor, under a `max_coupling` alone.
    rects: []const Bbox = &.{},
    kept: usize = 0,
    slot: []const u32 = &.{},
    /// The rectangle's conductor, an index of `planes`.
    plane: []const u8 = &.{},
    planes: []const Plane = &.{},

    /// How many nets are critical.
    pub fn count(c: *const Critical) usize {
        return c.names.len;
    }

    /// The farthest rectangle `i` and a square couple across.
    pub fn reach(c: *const Critical, i: usize) Dbu {
        const p = &c.planes[c.plane[i]];
        return @max(p.net.reach, p.fill.reach);
    }
};

/// One conductor of the critical nets against the fill's: the sections of
/// both, µm and aF/µm, and how the two planes lie.
pub const Plane = struct {
    net: Section,
    fill: Section,
    lies: enum { beside, under, over, across },
    /// Between the two planes, when one is over the other.
    apart: f64,
    /// The farthest plane a side on `net` stands from when there is metal
    /// over it, 0 when there never is.
    roof: f64,

    /// Asserts nothing of the stack: heights the deck leaves out are 0 or
    /// NaN, and planes that share a height without being one couple nothing.
    fn between(loaded: *const Loaded, net: Section, fill: Section) Plane {
        var p: Plane = .{ .net = net, .fill = fill, .lies = .across, .apart = 0, .roof = 0 };
        const under = net.h - fill.h - fill.t;
        const over = fill.h - net.h - net.t;
        if (net.h == fill.h and net.t == fill.t) p.lies = .beside else if (under > 0) {
            p.lies = .under;
            p.apart = under;
        } else if (over > 0) {
            p.lies = .over;
            p.apart = over;
        }
        const deck = &loaded.deck.deck;
        for (deck.connectivity.conductors) |l| {
            const d = deck.stack.height_nm[@backingInt(l)] / closed_form.nm_per_um - net.h - net.t;
            if (d > 0) p.roof = @max(p.roof, net.h, d);
        }
        return p;
    }

    /// The most a square and a net's rectangle couple per µm of run, aF.
    fn perRun(p: *const Plane, gap: Dbu, site_deep: Dbu, net_deep: Dbu, grid: Grid) f64 {
        assert(gap >= 0 and site_deep > 0 and net_deep > 0);
        const n = p.net;
        switch (p.lies) {
            .across => return 0,
            // The fill is `lies` the net's wire: its own side looks the other way.
            .under, .over => return n.lands(p.apart, p.lies == .over, gap, site_deep, grid) +
                p.fill.lands(p.apart, p.lies == .under, gap, net_deep, grid),
            .beside => {
                if (gap == 0 or gap > n.reach) return 0;
                const s = closed_form.micrometres(gap, grid);
                if (n.ratio == 0) return n.k * n.t / s;
                const far = closed_form.micrometres(n.reach, grid);
                var sum: f64 = 0;
                for ([_]f64{ far, @min(far, closed_form.micrometres(site_deep, grid)) }) |w| {
                    const between_planes = if (p.roof > 0) wire.facingBetweenPlanes(s, p.roof, n.t, w) else 0;
                    sum += @max(wire.facingOverPlane(s, n.h, n.t, w), between_planes) / 2.0;
                }
                return n.k * wire.nearness(s, far) * sum;
            },
        }
    }
};

/// A conductor as the extraction prices its sidewalls.
const Section = struct {
    /// `ε₀·k`, thickness, height.
    k: f64 = 0,
    t: f64 = 0,
    h: f64 = 0,
    /// The deck's fringe over `wire_fringe.alone`; 0 when the layer couples
    /// as plates.
    ratio: f64 = 0,
    reach: Dbu = 0,
    area_af_um2: f64 = 0,
    fringe_af_um: f64 = 0,

    fn of(loaded: *const Loaded, layer: LayerId) Section {
        const deck = &loaded.deck.deck;
        const stack = &deck.stack;
        const row = @backingInt(layer);
        const nm = stack.thickness_nm[row];
        const halo = nm * @as(f64, @floatFromInt(loaded.grid.dbu_per_um)) / closed_form.nm_per_um * deck.extraction.coupling_halo.?;
        var s: Section = .{
            .k = closed_form.epsilon0_af_per_um * stack.dielectric_k[row],
            .t = nm / closed_form.nm_per_um,
            .h = stack.height_nm[row] / closed_form.nm_per_um,
            .area_af_um2 = stack.area_cap_af_um2[row],
            .fringe_af_um = stack.fringe_cap_af_um[row],
        };
        // A layer the deck gives no thickness or dielectric couples to nothing.
        if (!(s.k * s.t > 0) or !(halo >= 1)) return .{};
        s.reach = @intFromFloat(@min(halo, @as(f64, @floatFromInt(geom.max_abs_dbu))));
        if (s.h > 0 and s.fringe_af_um > 0) s.ratio = s.fringe_af_um / (s.k * wire.alone(s.t, s.h));
        return s;
    }

    /// The most of one side's fringe to metal `apart` away, `over` it or
    /// under, that lands from `gap` to `gap + deep` of the wall, aF/µm. A
    /// neighbour within `gap + deep` draws in the fringe, never past the
    /// share a wall there would leave: `1 - landed(gap)/landed(end)`.
    fn lands(s: Section, apart: f64, over: bool, gap: Dbu, deep: Dbu, grid: Grid) f64 {
        if (s.ratio == 0 or gap >= s.reach) return 0;
        const from = wire.landed(closed_form.micrometres(gap, grid), apart);
        const to = wire.landed(closed_form.micrometres(@min(gap + deep, s.reach), grid), apart);
        const own = s.ratio * wire.alone(s.t, apart);
        const open = if (over) @min(own, wire.betweenPlanes(std.math.inf(f64), apart, s.t)) else own;
        return s.k * open * (1 - from / to);
    }
};

/// The nets matching `c.net`, and each one's merged rectangles on each
/// conductor of `avoid`, into `out` (in `scratch`), against fill that is
/// `fill`, the density layer's `density` when `fill` is no conductor. The
/// deck was refused unless every such conductor has a thickness and a
/// dielectric and the extraction states a `coupling_halo` (E3006). With
/// `max_coupling`, also their rectangles on every other conductor.
pub fn collect(scratch: Allocator, loaded: *const Loaded, extracted: *const Extracted, c: FillCritical, avoid: []const LayerId, fill: LayerId, density: LayerId, out: *Critical) Allocator.Error!void {
    const deck = &loaded.deck.deck;
    assert(deck.extraction.coupling_halo.? >= 0);
    const conductors = deck.connectivity.conductors;
    const found = try nets.matching(scratch, loaded, extracted, c.net);
    const names = try scratch.alloc([]const u8, found.len);
    for (found, names) |n, *name| name.* = n.name;
    const square: ?Section = for ([_]LayerId{ fill, density }) |l| {
        if (contains(conductors, l)) break Section.of(loaded, l);
    } else null;
    var rects: std.ArrayList(Bbox) = .empty;
    var slot: std.ArrayList(u32) = .empty;
    var plane: std.ArrayList(u8) = .empty;
    var planes: std.ArrayList(Plane) = .empty;
    var kept: usize = 0;
    for ([_]bool{ true, false }) |avoided| {
        if (!avoided and c.max_coupling_af == null) break;
        for (conductors, 0..) |layer, i| {
            if (contains(avoid, layer) != avoided or contains(conductors[0..i], layer)) continue;
            const on = try nets.rectsOn(scratch, loaded, extracted, found, layer);
            if (on.rects.len == 0) continue;
            try rects.appendSlice(scratch, on.rects);
            try slot.appendSlice(scratch, on.slot);
            try plane.appendNTimes(scratch, @intCast(planes.items.len), on.rects.len);
            // Fill on no conductor of its own is on the net's.
            const net = Section.of(loaded, layer);
            try planes.append(scratch, .between(loaded, net, square orelse net));
        }
        if (avoided) kept = rects.items.len;
    }
    out.* = .{ .names = names, .rects = rects.items, .kept = kept, .slot = slot.items, .plane = plane.items, .planes = planes.items };
    assert(out.rects.len == out.plane.len and out.kept <= out.rects.len);
}

/// Adds `site`'s coupling, fF, to each critical net into `per_net_ff` (by
/// slot), over the rectangles `near` names (indices of `c.rects`, every one
/// within its reach among them); returns the square's capacitance to
/// ground, fF, by the first rectangle it couples to (0 when to none).
pub fn addSite(c: *const Critical, site: Bbox, near: []const u32, grid: Grid, per_net_ff: []f64) f64 {
    assert(per_net_ff.len == c.count());
    var ground: ?f64 = null;
    for (near) |i| {
        const f = facing(site, c.rects[i]) orelse continue;
        if (f.gap > c.reach(i)) continue;
        const p = &c.planes[c.plane[i]];
        const af = closed_form.micrometres(f.run, grid) * p.perRun(f.gap, f.site_deep, f.net_deep, grid);
        if (af <= 0) continue;
        per_net_ff[c.slot[i]] += af / 1000.0;
        if (ground == null) {
            const w = site.xhi - site.xlo;
            const h = site.yhi - site.ylo;
            ground = closed_form.groundCapacitance(p.fill.area_af_um2, p.fill.fringe_af_um, @as(geom.DbuArea, w) * h, 2 * (w + h), grid);
        }
    }
    return ground orelse 0;
}

/// Adds the capacitance each net gains, fF, by slot to `per_net_ff`, from one
/// fill piece coupled to the nets by `lateral_ff` and to ground by
/// `ground_ff`, as `extract.fill.treat` folds the piece into the nets
/// under `treatment`. `gpa` holds only the piece's small network.
pub fn load(gpa: Allocator, lateral_ff: []const f64, ground_ff: f64, treatment: FillTreatment, fill_layer: LayerId, per_net_ff: []f64) Allocator.Error!void {
    assert(lateral_ff.len == per_net_ff.len);
    assert(ground_ff >= 0);
    var n: ParasiticNetwork = .empty;
    defer n.deinit(gpa);
    // One node per net the piece couples to, in slot order, then the piece.
    for (lateral_ff, 0..) |ff, slot| if (ff > 0) {
        try n.node_net.append(gpa, @intCast(slot));
        try n.node_layer.append(gpa, fill_layer);
    };
    const piece: NodeId = .at(n.nodeCount());
    if (n.nodeCount() == 0) return;
    try n.node_net.append(gpa, @intCast(lateral_ff.len));
    try n.node_layer.append(gpa, fill_layer);
    var node: usize = 0;
    for (lateral_ff) |ff| if (ff > 0) {
        try n.push(gpa, .at(node), piece, .coupling_cap, ff);
        node += 1;
    };
    if (ground_ff > 0) try n.push(gpa, piece, .ground, .ground_cap, ground_ff);
    try n.sortCanonical(gpa);
    var refusal: extract.fill.Refusal = .{};
    // One piece is a cluster far below `max_dense`: no `Cluster` refusal.
    extract.fill.treat(gpa, &n, &.{.{ .net = @intCast(lateral_ff.len), .treatment = treatment }}, &refusal) catch |e| switch (e) {
        error.Cluster => unreachable,
        error.OutOfMemory => return error.OutOfMemory,
    };
    for (n.from.items, n.to.items, n.kind.items, n.value.items) |from, to, kind, v| {
        assert(kind == .ground_cap or kind == .coupling_cap);
        per_net_ff[n.node_net.items[@backingInt(from)]] += v;
        if (to != .ground) per_net_ff[n.node_net.items[@backingInt(to)]] += v;
    }
}

// ---- private ----

fn contains(layers: []const LayerId, layer: LayerId) bool {
    return std.mem.indexOfScalar(LayerId, layers, layer) != null;
}

/// The run and gap of a square and a net's box facing across one axis
/// (extract/lateral.zig's `facing`), and how deep each is away from the
/// other: projections overlapping with positive length on one axis, apart
/// or edge to edge on the other; null for boxes meeting at a corner or
/// overlapping.
fn facing(site: Bbox, net: Bbox) ?struct { run: Dbu, gap: Dbu, site_deep: Dbu, net_deep: Dbu } {
    const along_x = @min(site.xhi, net.xhi) - @max(site.xlo, net.xlo);
    const along_y = @min(site.yhi, net.yhi) - @max(site.ylo, net.ylo);
    if (along_x > 0 and along_y <= 0) return .{ .run = along_x, .gap = -along_y, .site_deep = site.yhi - site.ylo, .net_deep = net.yhi - net.ylo };
    if (along_y > 0 and along_x <= 0) return .{ .run = along_y, .gap = -along_x, .site_deep = site.xhi - site.xlo, .net_deep = net.xhi - net.xlo };
    return null;
}
