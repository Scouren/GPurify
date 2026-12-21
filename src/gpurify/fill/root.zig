//! Density fill (catalog FLOW-007): `gpurify fill` draws square fill shapes
//! on the deck's fill layer until the density targets hold, as the deck's
//! `fill` lines state them. In: a loaded layout and its deck. Out: per
//! `fill` line, the fill layer, its new squares and the coupling they add
//! to the line's critical nets (`fillInto`), which `fillGds` writes into
//! the layout's GDSII or OASIS, whichever it is. Ported from
//! src/engine/fill.rs; targets, sizes, stagger, per-layer keep, timing and
//! tiles are new.
//!
//! Per line, the spine: the density rules' windows on the density layer
//! and each window's target (windows.zig: the rule's minimum, the line's
//! `cover_density`, `density_balance` and `density_cmp`); the obstacles
//! (the `avoid` layers at their `keep`, or `keep_by`; fill already drawn at
//! `space`; the density layer itself; the critical nets at `critical_keep`,
//! coupling.zig); then per size, largest first, the sites the obstacles
//! and the larger squares already placed leave free (sites.zig, tile by
//! tile on `Options.threads` workers), taken in rows from the bottom, left
//! to right, each only while a window it lies in is below its target, if no
//! window it lies in then passes a maximum, and if no critical net's added
//! coupling then passes `max_coupling`. A window it cannot bring up stays
//! short, and the deck's own rule reports it.
//!
//! The choice runs once over the die in row order, whatever the tiles: the
//! squares do not depend on `Options.tile_sites` or `Options.threads`.
//!
//! Contents:
//! - `pub const Options = struct { tile_sites, threads }`, `pub const Filled = struct { layer, squares, coupling }`,
//!   `pub const NetCoupling = struct { net, added_ff }`, `pub const Error`, `pub const Diagnostic`
//! - `pub fn fillInto(scratch: Allocator, arena: Allocator, loaded: *const Loaded, options: Options, out: *std.ArrayList(Filled), diag: *Diagnostic) Error!void`
//! - `pub fn fillGds(gpa: Allocator, arena: Allocator, io: std.Io, dir: std.Io.Dir, inputs: Inputs, decks: []const NamedDeck, options: Options, filled: *std.ArrayList(Filled), diag: *Diagnostic) (Error || load.Error)![]u8`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Bbox = geom.Bbox;
const Dbu = geom.Dbu;
const LayerId = geom.LayerId;
const ValidatedLayer = geom.ValidatedLayer;
const ingest = @import("ingest");
const FillSpec = ingest.deck.FillSpec;
const load_ = @import("../load.zig");
const Loaded = load_.Loaded;
const Inputs = load_.Inputs;
const NamedDeck = load_.NamedDeck;
const extracted_ = @import("../extracted.zig");
const Extracted = extracted_.Extracted;
const windows = @import("windows.zig");
const Windows = windows.Windows;
const sites = @import("sites.zig");
const coupling = @import("coupling.zig");
const Critical = coupling.Critical;

/// How the site work is cut and run; neither changes the squares.
pub const Options = struct {
    /// Sites per tile side, a multiple of 8 and at least 8.
    tile_sites: u32 = 256,
    /// Workers for the tiles, at least 1.
    threads: u16 = 1,
};

/// One `fill` line's layer, its new squares (each size's in row order from
/// the bottom, the largest size first) and, per critical net in name
/// order, the coupling they add (empty without `critical`).
pub const Filled = struct { layer: LayerId, squares: []const Bbox, coupling: []const NetCoupling = &.{} };

/// A critical net and the capacitance fill added to it, fF, as PEX's
/// `pex_fill` treatment folds each square in (coupling.zig).
pub const NetCoupling = struct { net: []const u8, added_ff: f64 };

/// `NotRectilinear`: a layer a line reads is not rectilinear, is an edge
/// layer or was not computed (fill places rectangles against rectangles);
/// `NoDensityRule`: no density rule measures the line's density layer;
/// `TooManySites`: a size's sites over the die pass `sites.max_sites`;
/// an extraction error: the critical nets could not be traced.
pub const Error = error{ NotRectilinear, NoDensityRule } || sites.Error || extracted_.Error;

/// The line (its fill layer's name), the layer at fault, and the load or
/// extraction detail.
pub const Diagnostic = struct { fill: []const u8 = "", layer: []const u8 = "", load: load_.Diagnostic = .{}, extract: extracted_.Diagnostic = .none };

/// The fill each of the deck's `fill` lines draws, in deck order, into
/// `out`; squares in `arena`. The nets are traced once, if a line names
/// critical nets.
pub fn fillInto(scratch: Allocator, arena: Allocator, loaded: *const Loaded, options: Options, out: *std.ArrayList(Filled), diag: *Diagnostic) Error!void {
    assert(options.tile_sites >= 8 and options.tile_sites % 8 == 0);
    assert(options.threads >= 1);
    const specs = loaded.deck.deck.edits.fill.items;
    const timed = for (specs) |s| (if (s.critical != null) break true) else false;
    const extracted: ?Extracted = if (timed) try extracted_.extract(scratch, loaded, &diag.extract) else null;
    for (specs) |spec| try out.append(arena, try fillOne(scratch, arena, loaded, if (extracted) |*e| e else null, spec, options, diag));
}

/// `inputs.layout`'s GDSII or OASIS bytes with every `fill` line's squares
/// added on its layer's stream pair, as `gpurify fill` writes it (in
/// `arena`), and what each line drew into `filled`.
pub fn fillGds(gpa: Allocator, arena: Allocator, io: std.Io, dir: std.Io.Dir, inputs: Inputs, decks: []const NamedDeck, options: Options, filled: *std.ArrayList(Filled), diag: *Diagnostic) (Error || load_.Error)![]u8 {
    diag.load = .{ .stage = .layout, .path = inputs.layout };
    const bytes = try ingest.gds.readGdsBytes(gpa, io, dir, inputs.layout);
    defer gpa.free(bytes);
    const loaded = try load_.loadBytes(gpa, arena, io, dir, inputs, bytes, decks, &diag.load);
    var scratch: std.heap.ArenaAllocator = .init(gpa);
    defer scratch.deinit();
    try fillInto(scratch.allocator(), arena, &loaded, options, filled, diag);
    var boxes: std.ArrayList(ingest.layout.StreamBox) = .empty;
    for (filled.items) |f| {
        const pair = loaded.deck.deck.layers.streamOf(f.layer);
        for (f.squares) |b| try boxes.append(scratch.allocator(), .{ .stream = pair, .box = b });
    }
    // The edit goes into the checked top cell, the rest of the file as it is.
    return ingest.layout.withBoxesIn(arena, bytes, inputs.top.name(), boxes.items, &diag.load.gds);
}

// ---- private ----

fn fillOne(scratch: Allocator, arena: Allocator, loaded: *const Loaded, extracted: ?*const Extracted, spec: FillSpec, options: Options, diag: *Diagnostic) Error!Filled {
    const layers = &loaded.deck.deck.layers;
    const layer = layers.id(&loaded.strings, spec.layer).?; // the deck checked its fill layers
    const density = layers.id(&loaded.strings, spec.density).?;
    diag.fill = spec.layer;

    // Every density rule on the layer, its windows and their targets.
    const covered = try read(scratch, loaded, density, diag);
    var rules: std.ArrayList(Windows) = .empty;
    const die = try windows.rulesInto(scratch, loaded, density, covered, &rules);
    if (rules.items.len == 0) {
        diag.layer = spec.density;
        return error.NoDensityRule;
    }
    for (rules.items) |*w| try windows.targetsInto(w, scratch, .{ .cover = spec.cover_density, .balance = spec.density_balance, .cmp = spec.density_cmp });

    // The obstacles: the avoid layers, fill already drawn, the density layer.
    var keeps: std.ArrayList(sites.Keep) = .empty;
    const avoid = try scratch.alloc(LayerId, spec.avoid.len);
    for (spec.avoid, avoid) |name, *id| {
        id.* = layers.id(&loaded.strings, name).?;
        const clear = for (spec.keep_by) |k| (if (std.mem.eql(u8, k.layer, name)) break k.keep) else spec.keep;
        try keeps.append(scratch, .{ .rects = try read(scratch, loaded, id.*, diag), .clear = clear });
    }
    try keeps.append(scratch, .{ .rects = try read(scratch, loaded, layer, diag), .clear = spec.space });
    try keeps.append(scratch, .{ .rects = covered, .clear = 0 });
    var critical: Critical = .{};
    if (spec.critical) |c| {
        try coupling.collect(scratch, loaded, extracted.?, c, avoid, &critical);
        try keeps.append(scratch, .{ .rects = critical.rects, .clear = c.keep });
    }
    const added = try scratch.alloc(f64, critical.count());
    @memset(added, 0);
    const bound_ff: f64 = if (spec.critical) |c| (if (c.max_coupling_af) |af| af / 1000.0 else std.math.inf(f64)) else std.math.inf(f64);
    const reach = std.mem.max(Dbu, if (critical.reach.len > 0) critical.reach else &.{0});
    // A rectangle couples up to a gap of `reach` inclusive; a keep blocks on
    // positive overlap only, so the buckets list it one unit farther.
    const near = [_]sites.Keep{.{ .rects = critical.rects, .clear = reach + 1 }};
    const delta = try scratch.alloc(f64, critical.count());
    const lateral = try scratch.alloc(f64, critical.count());
    // PEX's treatment of this fill layer (`pex_fill`), floating by default.
    const treatment = for (loaded.deck.deck.pex_models.fill.items) |row| {
        if (std.mem.eql(u8, row.layer, spec.layer)) break row.treatment;
    } else .floating;
    // One piece's network at a time, its memory kept between squares.
    var piece: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
    defer piece.deinit();

    var placed: std.ArrayList(Bbox) = .empty;
    if (die.isEmpty()) return .{ .layer = layer, .squares = &.{} };
    for (spec.sizes) |size| {
        // This size's sites the obstacles and the larger squares leave free.
        const lattice: sites.Lattice = .of(die, size, spec.space, spec.stagger);
        var tiling: sites.Tiling = undefined;
        try sites.tilingInto(scratch, lattice, options.tile_sites, &tiling);
        const own = placed.items.len;
        try keeps.append(scratch, .{ .rects = try scratch.dupe(Bbox, placed.items), .clear = spec.space });
        var buckets: sites.Buckets = .{};
        try sites.bucketsInto(scratch, &tiling, keeps.items, &buckets);
        sites.block(&tiling, keeps.items, &buckets, options.threads);
        var close: sites.Buckets = .{};
        try sites.bucketsInto(scratch, &tiling, &near, &close);

        for (0..lattice.rows) |iy| for (0..lattice.cols) |ix| {
            if (tiling.blocked(@intCast(ix), @intCast(iy))) continue;
            const site = lattice.site(@intCast(ix), @intCast(iy)) orelse continue;
            const wanted = for (rules.items) |*w| (if (w.wants(site)) break true) else false;
            const allowed = for (rules.items) |*w| (if (!w.allows(site)) break false) else true;
            if (!wanted or !allowed) continue;
            if (critical.count() > 0) {
                @memset(lateral, 0);
                const ground = coupling.addSite(&critical, site, close.of(tiling.tileOf(@intCast(ix), @intCast(iy))), loaded.grid, lateral);
                _ = piece.reset(.retain_capacity);
                try coupling.load(piece.allocator(), lateral, ground, treatment, layer, delta);
                const within = for (added, delta) |a, d| (if (a + d > bound_ff) break false) else true;
                if (!within) continue;
                for (added, delta) |*a, d| a.* += d;
            }
            for (rules.items) |*w| w.add(site);
            try placed.append(scratch, site);
        };
        assert(placed.items.len >= own);
    }
    const out = try arena.alloc(NetCoupling, critical.count());
    for (out, critical.names, added) |*o, name, a| o.* = .{ .net = try arena.dupe(u8, name), .added_ff = a };
    return .{ .layer = layer, .squares = try arena.dupe(Bbox, placed.items), .coupling = out };
}

fn read(scratch: Allocator, loaded: *const Loaded, layer: LayerId, diag: *Diagnostic) Error![]const Bbox {
    return try rectsOf(scratch, loaded, layer) orelse {
        diag.layer = loaded.strings.resolve(loaded.deck.deck.layers.name(layer));
        return error.NotRectilinear;
    };
}

/// `layer` merged and cut into disjoint rectangles; null when it cannot be.
fn rectsOf(scratch: Allocator, loaded: *const Loaded, layer: LayerId) Allocator.Error!?[]const Bbox {
    const store = &loaded.store;
    if (store.isUncomputed(layer) or loaded.deck.deck.layers.isEdges(layer)) return null;
    var drawn: ValidatedLayer = .empty;
    if (try geom.view.validateLayer(scratch, store, layer, .rectilinear, &drawn) != null) return null;
    var merged: ValidatedLayer = .empty;
    try geom.boolean.unionInto(scratch, &drawn, &ValidatedLayer.empty, &merged);
    var out: std.ArrayList(Bbox) = .empty;
    var start: std.ArrayList(u32) = .empty;
    try geom.rects.decomposeInto(scratch, &merged, &out, &start);
    return out.items;
}

// ---- tests ----

test {
    _ = windows;
    _ = sites;
}
