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
//! and no shielding, as the extraction reads them. For grounded fill this
//! is the capacitance the net gains; a floating square is in series with
//! the rest of its own capacitance, so the net gains less: for floating
//! fill the sum is an upper bound of the model's.
//!
//! Contents:
//! - `pub const Critical = struct`, `Critical.count`
//! - `pub fn collect(scratch: Allocator, loaded: *const Loaded, extracted: *const Extracted, c: FillCritical, avoid: []const LayerId, out: *Critical) Allocator.Error!void`
//! - `pub fn addSite(c: *const Critical, site: Bbox, near: []const [2]u32, grid: Grid, per_net_ff: []f64) void`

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
const extract = @import("extract");
const closed_form = extract.closed_form;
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
            }
        }
    }
    out.* = .{ .names = names, .rects = rects.items, .slot = slot.items, .coefficient = coefficient.items, .reach = reach.items };
    assert(out.rects.len == out.reach.len);
}

/// Adds `site`'s coupling, fF, to each critical net into `per_net_ff` (by
/// slot), over the rectangles `near` names (`(keep, rectangle)` pairs, the
/// rectangle an index of `c.rects`); a rectangle listed twice counts once
/// only if `near` holds it once.
pub fn addSite(c: *const Critical, site: Bbox, near: []const [2]u32, grid: Grid, per_net_ff: []f64) void {
    assert(per_net_ff.len == c.count());
    for (near) |pair| {
        const i = pair[1];
        const f = facing(site, c.rects[i]) orelse continue;
        if (f.gap > c.reach[i]) continue;
        per_net_ff[c.slot[i]] += closed_form.couplingCapacitance(c.coefficient[i], f.run, f.gap, grid);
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
