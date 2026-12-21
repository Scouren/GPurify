//! Timing-aware fill: the critical nets a `fill` line names, the keep-out
//! from them, and the lateral coupling a fill square adds to each. In: the
//! loaded layout, its extracted nets, the line's `critical` key and its
//! `avoid` layers. Out: every critical net's merged rectangles on the
//! `avoid` conductors, and per square its coupling to each net, fF.
//!
//! A net is critical when one of its names (its labels) matches the
//! pattern (`*` any run, `?` one character). The coupling is the
//! analytical extraction's lateral term (src/extract/joins.zig,
//! closed_form.zig): a square and a net's rectangle on a conductor face
//! each other when their projections overlap by a run `L` on one axis and
//! a gap `S` separates them on the other, and couple by `ε₀·k·t·L/S`, `t`
//! and `k` the conductor's `pex` thickness and dielectric, when `S` is at
//! most the deck's `coupling_halo` thicknesses. Parallel plates, no fringe
//! and no shielding, as the extraction reads them. The square's own
//! capacitance to ground is the conductor's `area_cap` and `fringe_cap`
//! over its area and perimeter (closed_form.zig's `groundCapacitance`).
//! What a net gains is what PEX's fill treatment makes of that one-piece
//! network (src/extract/fill/, the deck's `pex_fill` line for the fill
//! layer, floating by default): the lateral coupling itself for grounded
//! fill, the Kron reduction of the charge-free piece for floating fill
//! (`c₁(c₂ + c_g)/(c₁ + c₂ + c_g)` for a piece between two nets), nothing
//! for ignored fill. Squares do not couple to each other here, so the
//! pieces reduce one at a time and their loads add.
//!
//! Contents:
//! - `pub const Critical = struct`, `Critical.count`
//! - `pub fn collect(scratch: Allocator, loaded: *const Loaded, extracted: *const Extracted, c: FillCritical, avoid: []const LayerId, out: *Critical) Allocator.Error!void`
//! - `pub fn addSite(c: *const Critical, site: Bbox, near: []const [2]u32, grid: Grid, per_net_ff: []f64) f64`
//! - `pub fn load(gpa: Allocator, lateral_ff: []const f64, ground_ff: f64, treatment: FillTreatment, fill_layer: LayerId, per_net_ff: []f64) Allocator.Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Bbox = geom.Bbox;
const Dbu = geom.Dbu;
const Grid = geom.Grid;
const LayerId = geom.LayerId;
const ValidatedLayer = geom.ValidatedLayer;
const ingest = @import("ingest");
const FillCritical = ingest.deck.FillCritical;
const FillTreatment = ingest.deck.FillTreatment;
const extract = @import("extract");
const closed_form = extract.closed_form;
const ParasiticNetwork = extract.network.ParasiticNetwork;
const NodeId = extract.network.NodeId;
const NetId = @import("check").topology.NetId;
const Loaded = @import("../load.zig").Loaded;
const Extracted = @import("../extracted.zig").Extracted;

/// The critical nets, by slot in name order, and their rectangles. Every
/// column but `names` has one row per rectangle.
pub const Critical = struct {
    /// Each net's first name that matches; a net's slot is its index.
    names: []const []const u8 = &.{},
    rects: []const Bbox = &.{},
    slot: []const u32 = &.{},
    /// `ε₀·k·t` of the rectangle's conductor, aF per µm of run at 1 µm gap.
    coefficient: []const f64 = &.{},
    /// The rectangle's coupling reach, `coupling_halo` thicknesses.
    reach: []const Dbu = &.{},
    /// The rectangle's conductor's `area_cap` (aF/µm²) and `fringe_cap`
    /// (aF/µm): a square facing it has these to ground.
    area_af_um2: []const f64 = &.{},
    fringe_af_um: []const f64 = &.{},

    /// How many nets are critical.
    pub fn count(c: *const Critical) usize {
        return c.names.len;
    }
};

/// The nets matching `c.net` with a shape on a conductor of `avoid`, and
/// each one's merged rectangles per conductor, into `out` (in `scratch`).
/// The deck was refused unless every such conductor has a thickness and a
/// dielectric and the extraction states a `coupling_halo` (E3006).
pub fn collect(scratch: Allocator, loaded: *const Loaded, extracted: *const Extracted, c: FillCritical, avoid: []const LayerId, out: *Critical) Allocator.Error!void {
    const deck = &loaded.deck.deck;
    const halo = deck.extraction.coupling_halo.?;
    assert(halo >= 0);
    // The matching nets, in name order so the slots do not depend on net ids.
    var nets: std.ArrayList(struct { net: NetId, name: []const u8 }) = .empty;
    for (0..extracted.nets.netCount()) |n| {
        const net: NetId = @fromBackingInt(@intCast(n));
        for (extracted.ports.namesOf(net)) |id| {
            const name = loaded.strings.resolve(id);
            if (!ingest.globMatches(c.net, name)) continue;
            try nets.append(scratch, .{ .net = net, .name = name });
            break;
        }
    }
    std.mem.sort(@TypeOf(nets.items[0]), nets.items, {}, struct {
        fn less(_: void, a: @TypeOf(nets.items[0]), b: @TypeOf(nets.items[0])) bool {
            return std.mem.order(u8, a.name, b.name) == .lt;
        }
    }.less);
    const names = try scratch.alloc([]const u8, nets.items.len);
    for (nets.items, names) |n, *name| name.* = n.name;
    var rects: std.ArrayList(Bbox) = .empty;
    var slot: std.ArrayList(u32) = .empty;
    var coefficient: std.ArrayList(f64) = .empty;
    var reach: std.ArrayList(Dbu) = .empty;
    var area: std.ArrayList(f64) = .empty;
    var fringe: std.ArrayList(f64) = .empty;
    const stack = &deck.stack;
    for (avoid) |layer| {
        if (std.mem.indexOfScalar(LayerId, deck.connectivity.conductors, layer) == null) continue;
        const row = @backingInt(layer);
        const thickness_nm = stack.thickness_nm[row];
        const k = closed_form.epsilon0_af_per_um * stack.dielectric_k[row] * thickness_nm / closed_form.nm_per_um;
        const r: Dbu = @intFromFloat(@min(thickness_nm * @as(f64, @floatFromInt(loaded.grid.dbu_per_um)) / closed_form.nm_per_um * halo, @as(f64, @floatFromInt(geom.max_abs_dbu))));
        var drawn: ValidatedLayer = .empty;
        // A layer fill reads was refused unless rectilinear (fill/root.zig).
        if (try geom.view.validateLayer(scratch, &loaded.store, layer, .rectilinear, &drawn) != null) continue;
        const keep = try scratch.alloc(bool, drawn.len());
        for (nets.items, 0..) |n, s| {
            for (keep, 0..) |*kp, p| kp.* = extracted.nets.netOf(drawn.get(@intCast(p)).provenance()) == n.net;
            var mine: ValidatedLayer = .empty;
            try drawn.selectInto(scratch, keep, &mine);
            var merged: ValidatedLayer = .empty;
            try geom.boolean.unionInto(scratch, &mine, &ValidatedLayer.empty, &merged);
            var cut: std.ArrayList(Bbox) = .empty;
            var start: std.ArrayList(u32) = .empty;
            try geom.rects.decomposeInto(scratch, &merged, &cut, &start);
            for (cut.items) |b| {
                try rects.append(scratch, b);
                try slot.append(scratch, @intCast(s));
                try coefficient.append(scratch, k);
                try reach.append(scratch, r);
                try area.append(scratch, stack.area_cap_af_um2[row]);
                try fringe.append(scratch, stack.fringe_cap_af_um[row]);
            }
        }
    }
    out.* = .{ .names = names, .rects = rects.items, .slot = slot.items, .coefficient = coefficient.items, .reach = reach.items, .area_af_um2 = area.items, .fringe_af_um = fringe.items };
    assert(out.rects.len == out.reach.len);
}

/// Adds `site`'s lateral coupling, fF, to each critical net into
/// `per_net_ff` (by slot), over the rectangles `near` names (`(keep,
/// rectangle)` pairs, the rectangle an index of `c.rects`); returns the
/// square's capacitance to ground, fF, by the first rectangle it faces
/// (0 when it faces none).
pub fn addSite(c: *const Critical, site: Bbox, near: []const [2]u32, grid: Grid, per_net_ff: []f64) f64 {
    assert(per_net_ff.len == c.count());
    var ground: ?f64 = null;
    for (near) |pair| {
        const i = pair[1];
        const f = facing(site, c.rects[i]) orelse continue;
        if (f.gap > c.reach[i]) continue;
        per_net_ff[c.slot[i]] += closed_form.couplingCapacitance(c.coefficient[i], f.run, f.gap, grid);
        if (ground == null) {
            const w = site.xhi - site.xlo;
            const h = site.yhi - site.ylo;
            ground = closed_form.groundCapacitance(c.area_af_um2[i], c.fringe_af_um[i], @as(geom.DbuArea, w) * h, 2 * (w + h), grid);
        }
    }
    return ground orelse 0;
}

/// The capacitance each net gains, fF, by slot into `per_net_ff`, from one
/// fill piece coupled to the nets by `lateral_ff` and to ground by
/// `ground_ff`, as `extract.fill.treat` folds the piece into the nets
/// under `treatment`. `gpa` holds only the piece's small network.
pub fn load(gpa: Allocator, lateral_ff: []const f64, ground_ff: f64, treatment: FillTreatment, fill_layer: LayerId, per_net_ff: []f64) Allocator.Error!void {
    assert(lateral_ff.len == per_net_ff.len);
    assert(ground_ff >= 0);
    @memset(per_net_ff, 0);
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

/// The run and gap of two boxes facing across one axis (extract/joins.zig's
/// `facing`): projections overlapping with positive length on one axis,
/// apart on the other; null for boxes meeting at a corner or overlapping.
fn facing(a: Bbox, b: Bbox) ?struct { run: Dbu, gap: Dbu } {
    const along_x = @min(a.xhi, b.xhi) - @max(a.xlo, b.xlo);
    const along_y = @min(a.yhi, b.yhi) - @max(a.ylo, b.ylo);
    if (along_x > 0 and along_y < 0) return .{ .run = along_x, .gap = -along_y };
    if (along_y > 0 and along_x < 0) return .{ .run = along_y, .gap = -along_x };
    return null;
}
