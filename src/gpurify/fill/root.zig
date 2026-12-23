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
//! to right, each only while a window it lies in is below its target and
//! only if it may be (select.zig: the maxima, its mask, its tie to the
//! ground net, `max_coupling`). A window the one lattice leaves short is
//! then packed off it (pack.zig), and the two take turns until neither
//! changes a square. A window still short is so, and the deck's own rule
//! reports it.
//!
//! The choice runs once over the die in row order, whatever the tiles: the
//! squares do not depend on `Options.tile_sites` or `Options.threads`.
//! Links alone need more passes: a square may be tied by one taken after
//! it, so the rows are walked up and down until a pass takes nothing.
//!
//! ECO fill (`Options.eco`, eco.zig) is the same spine over an edited
//! filled layout: the earlier fill is taken out, everything above is read
//! from the design alone, and each earlier square is taken back first, in
//! its order, if it still may be; then the sites as above. Without an edit
//! every square comes back and no site is wanted, so the bytes are the
//! same; an edit changes only the squares it blocks, the windows it moves
//! and what those tied.
//!
//! Contents:
//! - `pub const Options = struct { tile_sites, threads, off_lattice, eco }`, `pub const Filled = struct`,
//!   `pub const NetCoupling = struct { net, added_ff }`, `pub const Error`, `pub const EditError`, `pub const Diagnostic`
//! - `pub fn fillInto(scratch: Allocator, arena: Allocator, loaded: *const Loaded, options: Options, out: *std.ArrayList(Filled), diag: *Diagnostic) Error!void`
//! - `pub fn fillGds(gpa: Allocator, arena: Allocator, io: std.Io, dir: std.Io.Dir, inputs: Inputs, decks: []const NamedDeck, options: Options, filled: *std.ArrayList(Filled), diag: *Diagnostic) EditError![]u8`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Bbox = geom.Bbox;
const Dbu = geom.Dbu;
const LayerId = geom.LayerId;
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
const near = @import("near.zig");
const eco = @import("eco.zig");
const unplaced = @import("../unplaced.zig");
const pack = @import("pack.zig");
const Selection = @import("select.zig").Selection;
const setup = @import("setup.zig");
const read = setup.read;
const idOf = setup.idOf;

/// How the site work is cut and run, which changes no square, where
/// squares may go, and what the fill starts from.
pub const Options = struct {
    /// Sites per tile side, a multiple of 8 and at least 8.
    tile_sites: u32 = 256,
    /// Workers for the tiles, at least 1.
    threads: u16 = 1,
    /// Whether a window the line's lattice leaves short is packed off it.
    /// Off, fill is the lattice alone, as KLayout's `fill_region` lays it.
    off_lattice: bool = true,
    /// `fillGds`: the layout holds an earlier `gpurify fill`'s fill; keep
    /// what of it may stay and fill what is short.
    eco: bool = false,
};

/// What one `fill` line draws on one fill layer: its own, or one mask's.
pub const Filled = struct {
    layer: LayerId,
    /// `layer`'s name.
    name: []const u8 = "",
    /// The squares: first the `kept` earlier ones (none but for ECO fill),
    /// then the new, each size's in row order, the largest size first.
    squares: []const Bbox,
    kept: usize = 0,
    /// How many earlier squares are gone.
    removed: usize = 0,
    /// ECO fill: how many rectangles the top cell draws on `layer` that the
    /// line could not have drawn, so the design's.
    foreign: usize = 0,
    /// Grounded fill's bars between squares on `layer`, and its cuts on `tie`.
    links: []const Bbox = &.{},
    tie: ?LayerId = null,
    cuts: []const Bbox = &.{},
    /// Per critical net in name order, what the line's fill adds to it;
    /// empty without `critical`, and on every mask's row but the first.
    coupling: []const NetCoupling = &.{},
};

/// A critical net and the capacitance fill added to it, fF, as PEX's
/// `pex_fill` treatment folds each square in (coupling.zig).
pub const NetCoupling = struct { net: []const u8, added_ff: f64 };

/// `NotRectilinear`: a layer a line reads is not rectilinear, is an edge
/// layer or was not computed (fill places rectangles against rectangles);
/// `NoDensityRule`: no density rule measures the line's density layer;
/// `NoGroundNet`: no net the line's `ground` matches has a shape on the
/// conductor its cuts land on; `UnplacedNet`: a label on no shape names a
/// net the line's `ground` or `critical` matches, so which shapes are that
/// net's is not known (`Diagnostic.net` says which label); `TooManySites`: a size's sites over the die
/// pass `sites.max_sites`; an extraction error: the critical nets or the
/// ground net could not be traced.
pub const Error = error{ NotRectilinear, NoDensityRule, NoGroundNet, UnplacedNet } || sites.Error || extracted_.Error;

/// What `fillGds` adds: a layout that does not load, and ECO fill's refusals.
pub const EditError = Error || load_.Error || eco.Error;

/// The line (its fill layer's name), the layer at fault, the ground net's
/// pattern for `NoGroundNet`, the label and its place for `UnplacedNet`, and the load or extraction detail.
pub const Diagnostic = struct { fill: []const u8 = "", layer: []const u8 = "", net: []const u8 = "", load: load_.Diagnostic = .{}, extract: extracted_.Diagnostic = .none };

/// The fill each of the deck's `fill` lines draws, in deck order, into
/// `out`, one row per line, or per mask of a line with `masks`; the lists
/// in `arena`. The nets are traced once, if a line reads one.
pub fn fillInto(scratch: Allocator, arena: Allocator, loaded: *const Loaded, options: Options, out: *std.ArrayList(Filled), diag: *Diagnostic) Error!void {
    return refillInto(scratch, arena, loaded, options, &.{}, out, diag);
}

/// `inputs.layout`'s GDSII or OASIS bytes with every `fill` line's fill
/// added on its layers' stream pairs, as `gpurify fill` writes it (in
/// `arena`), and what each line drew into `filled`.
pub fn fillGds(gpa: Allocator, arena: Allocator, io: std.Io, dir: std.Io.Dir, inputs: Inputs, decks: []const NamedDeck, options: Options, filled: *std.ArrayList(Filled), diag: *Diagnostic) EditError![]u8 {
    diag.load = .{ .stage = .layout, .path = inputs.layout };
    const bytes = try ingest.gds.readGdsBytes(gpa, io, dir, inputs.layout);
    defer gpa.free(bytes);
    var scratch_state: std.heap.ArenaAllocator = .init(gpa);
    defer scratch_state.deinit();
    const scratch = scratch_state.allocator();
    const top = inputs.top.name();
    var found: eco.Found = .{ .old = &.{}, .spans = &.{}, .foreign = &.{}, .base = bytes };
    if (options.eco) {
        // The deck names the fill's layers; the design is what is left.
        const edited = try load_.loadBytes(gpa, scratch, io, dir, inputs, bytes, decks, &diag.load);
        diag.load = .{ .stage = .layout, .path = inputs.layout };
        found = try eco.find(scratch, bytes, top, &edited.deck.deck, &edited.strings, &diag.load.gds);
    }
    const loaded = try load_.loadBytes(gpa, arena, io, dir, inputs, found.base, decks, &diag.load);
    try refillInto(scratch, arena, &loaded, options, found.old, filled, diag);
    // Both run along the fill lines and their masks.
    if (options.eco) for (filled.items, found.foreign) |*f, n| {
        f.foreign = n;
    };
    const layers = &loaded.deck.deck.layers;
    var boxes: std.ArrayList(ingest.layout.StreamBox) = .empty;
    for (filled.items) |f| {
        for ([_][]const Bbox{ f.squares, f.links }) |list| for (list) |b| try boxes.append(scratch, .{ .stream = layers.streamOf(f.layer), .box = b });
        for (f.cuts) |b| try boxes.append(scratch, .{ .stream = layers.streamOf(f.tie.?), .box = b });
    }
    // The edit goes into the checked top cell, the rest of the file as it is.
    if (options.eco) return eco.rewrite(arena, bytes, top, &found, layers, boxes.items, &diag.load.gds);
    return ingest.layout.withBoxesIn(arena, bytes, top, boxes.items, &diag.load.gds);
}

// ---- private ----

/// `fillInto` from the earlier fill `old`, which `loaded` does not hold.
fn refillInto(scratch: Allocator, arena: Allocator, loaded: *const Loaded, options: Options, old: []const eco.Old, out: *std.ArrayList(Filled), diag: *Diagnostic) Error!void {
    assert(options.tile_sites >= 8 and options.tile_sites % 8 == 0);
    assert(options.threads >= 1);
    const specs = loaded.deck.deck.edits.fill.items;
    const traced = for (specs) |s| (if (s.critical != null or s.ground != null) break true) else false;
    const extracted: ?Extracted = if (traced) try extracted_.extract(scratch, scratch, loaded, &diag.extract) else null;
    for (specs) |*spec| try fillOne(scratch, arena, loaded, if (extracted) |*e| e else null, spec, options, old, out, diag);
}

fn fillOne(scratch: Allocator, arena: Allocator, loaded: *const Loaded, extracted: ?*const Extracted, spec: *const FillSpec, options: Options, old: []const eco.Old, out: *std.ArrayList(Filled), diag: *Diagnostic) Error!void {
    diag.fill = spec.layer;
    // Every density rule on the layer, its windows and their targets.
    const density = idOf(loaded, spec.density);
    const covered = try read(scratch, loaded, density, diag);
    var rules: std.ArrayList(Windows) = .empty;
    const die = try windows.rulesInto(scratch, loaded, density, covered, &rules);
    if (rules.items.len == 0) {
        diag.layer = spec.density;
        return error.NoDensityRule;
    }
    for (rules.items) |*w| try windows.targetsInto(w, scratch, .{ .cover = spec.cover_density, .balance = spec.density_balance, .cmp = spec.density_cmp });

    var piece: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
    defer piece.deinit();
    var keeps: std.ArrayList(sites.Keep) = .empty;
    if (spec.critical) |c| try requirePlaced(arena, loaded, extracted.?, c.net, diag);
    if (spec.ground) |g| try requirePlaced(arena, loaded, extracted.?, g.net, diag);
    var state = try setup.selection(scratch, loaded, extracted, spec, rules.items, covered, die, old, &piece, &keeps, diag);
    if (!die.isEmpty()) {
        try takeBack(&state, old, die);
        // Each turn lifts a window and lowers none, so the turns end.
        while (true) {
            for (spec.sizes) |size| try takeSites(&state, scratch, .of(die, size, spec.space, spec.stagger), &keeps, options);
            if (!options.off_lattice or !state.isShort()) break;
            if (state.obstacles.boxes.items.len == 0) try setup.obstaclesInto(scratch, keeps.items, &state.obstacles);
            if (!try pack.shortInto(&state, die)) break;
        }
    }
    try report(arena, &state, loaded, old, out);
}

/// Takes the earlier squares that may still be drawn, in file order: first
/// as they were tied, round and round while one more can be, then tied any
/// way there is.
fn takeBack(state: *Selection, old: []const eco.Old, die: Bbox) Allocator.Error!void {
    const back = try state.gpa.alloc(bool, old.len);
    @memset(back, false);
    for ([_]bool{ true, false }) |as_tied| {
        var more = true;
        for (0..old.len + 1) |_| {
            if (!more) break;
            more = false;
            for (old, back) |o, *b| {
                const on = std.mem.indexOfScalar(LayerId, state.layers, o.layer) orelse continue;
                if (b.* or o.cut or !within(die, o.box)) continue;
                // A bar of the earlier fill is drawn again by what it ties.
                if (state.ground != null and !eco.isSquare(state.spec, o.box)) continue;
                if (!try state.clear(o.box)) continue;
                if ((try state.placed.within(state.gpa, near.grow(o.box, state.spec.space))).len > 0) continue;
                if (!try state.take(o.box, @intCast(on), as_tied)) continue;
                b.* = true;
                // Without ties a later square never makes room for this one.
                more = state.ground != null;
            }
        }
        if (state.ground == null) break;
    }
    state.kept_end = state.placed.boxes.items.len;
}

/// One size's sites the obstacles and the squares drawn so far leave free,
/// each taken while it is wanted and may be.
fn takeSites(state: *Selection, scratch: Allocator, lattice: sites.Lattice, keeps: *std.ArrayList(sites.Keep), options: Options) Error!void {
    var tiling: sites.Tiling = undefined;
    try sites.tilingInto(scratch, lattice, options.tile_sites, &tiling);
    // The larger squares and links; the obstacles stay the first of `keeps`.
    var placed: std.ArrayList(Bbox) = .empty;
    for (state.placed.boxes.items) |b| if (!b.isEmpty()) try placed.append(scratch, b);
    try keeps.append(scratch, .{ .rects = placed.items, .clear = state.spec.space });
    defer _ = keeps.pop();
    var buckets: sites.Buckets = .{};
    try sites.bucketsInto(scratch, &tiling, keeps.items, &buckets);
    sites.block(&tiling, keeps.items, &buckets, options.threads);

    const linked = if (state.ground) |g| g.rule.link != null else false;
    // A pass that goes on took a square, so there are no more than sites.
    for (0..@as(u64, lattice.rows) * lattice.cols + 1) |pass| {
        var took = false;
        for (0..lattice.rows) |r| for (0..lattice.cols) |c| {
            const iy: u32 = @intCast(if (pass % 2 == 0) r else lattice.rows - 1 - r);
            const ix: u32 = @intCast(if (pass % 2 == 0) c else lattice.cols - 1 - c);
            if (tiling.blocked(ix, iy)) continue;
            const site = lattice.site(ix, iy) orelse continue;
            if (!state.wants(site) or !try state.take(site, null, false)) continue;
            tiling.take(ix, iy);
            took = true;
        };
        if (!linked or !took) break;
    }
}

/// Refuses a net pattern that matches a name only a label on no shape
/// carries: fill would treat that net's shapes as any other's.
fn requirePlaced(arena: Allocator, loaded: *const Loaded, extracted: *const Extracted, pattern: []const u8, diag: *Diagnostic) Error!void {
    for (try unplaced.lostOf(arena, &loaded.provenance, &extracted.ports)) |l| {
        const name = loaded.strings.resolve(l.name);
        if (!ingest.globMatches(pattern, name)) continue;
        diag.net = try std.fmt.allocPrint(arena, "{s} {s}", .{ name, try unplaced.whereOf(arena, loaded, l) });
        return error.UnplacedNet;
    }
}

/// One `Filled` per fill layer of the line, its lists in `arena`.
fn report(arena: Allocator, state: *const Selection, loaded: *const Loaded, old: []const eco.Old, out: *std.ArrayList(Filled)) Allocator.Error!void {
    const coupled = try arena.alloc(NetCoupling, state.critical.count());
    for (coupled, state.critical.names, state.added) |*o, name, a| o.* = .{ .net = try arena.dupe(u8, name), .added_ff = a };
    for (state.layers, 0..) |layer, i| {
        var before: usize = 0;
        for (old) |o| before += @intFromBool(o.layer == layer and !o.cut and (state.ground == null or eco.isSquare(state.spec, o.box)));
        var kept: usize = 0;
        var squares: std.ArrayList(Bbox) = .empty;
        var links: std.ArrayList(Bbox) = .empty;
        var cuts: std.ArrayList(Bbox) = .empty;
        for (state.placed.boxes.items, state.placed.tags.items, state.kinds.items, 0..) |b, on, kind, at| {
            if (on != i or b.isEmpty()) continue;
            switch (kind) {
                .link => try links.append(arena, b),
                .square => |cut| {
                    try squares.append(arena, b);
                    kept += @intFromBool(at < state.kept_end);
                    if (cut) |c| try cuts.append(arena, state.ground.?.cuts.boxes.items[c]);
                },
            }
        }
        assert(kept <= before);
        try out.append(arena, .{
            .layer = layer,
            .name = try arena.dupe(u8, loaded.strings.resolve(loaded.deck.deck.layers.name(layer))),
            .squares = squares.items,
            .kept = kept,
            .removed = before - kept,
            .links = links.items,
            .tie = if (state.spec.ground) |g| idOf(loaded, g.tie) else null,
            .cuts = cuts.items,
            .coupling = if (i == 0) coupled else &.{},
        });
    }
}

fn within(outer: Bbox, b: Bbox) bool {
    return outer.xlo <= b.xlo and outer.ylo <= b.ylo and b.xhi <= outer.xhi and b.yhi <= outer.yhi;
}

// ---- tests ----

test {
    _ = windows;
    _ = sites;
    _ = near;
}
