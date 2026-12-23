//! What a `fill` line's selection starts from (select.zig): its obstacles,
//! its masks' shapes and density, its ground net's shapes and its critical
//! nets. In: the loaded layout, its traced nets, the line, its density
//! rules' windows and the earlier fill. Out: a `Selection` with nothing
//! taken, and the obstacles with their clearances, for sites.zig.
//!
//! Contents:
//! - `pub fn selection(..) Error!Selection`
//! - `pub fn obstaclesInto(scratch: Allocator, keeps: []const sites.Keep, out: *Near) Allocator.Error!void`
//! - `pub fn read(scratch: Allocator, loaded: *const Loaded, layer: LayerId, diag: *Diagnostic) Error![]const Bbox`
//! - `pub fn idOf(loaded: *const Loaded, name: []const u8) LayerId`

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
const Loaded = @import("../load.zig").Loaded;
const Extracted = @import("../extracted.zig").Extracted;
const root = @import("root.zig");
const Error = root.Error;
const Diagnostic = root.Diagnostic;
const windows = @import("windows.zig");
const Windows = windows.Windows;
const sites = @import("sites.zig");
const coupling = @import("coupling.zig");
const nets = @import("nets.zig");
const near = @import("near.zig");
const Near = near.Near;
const Ground = @import("ground.zig").Ground;
const eco = @import("eco.zig");
const select = @import("select.zig");
const Selection = select.Selection;

/// The line's selection before any square is taken, and its obstacles into
/// `keeps`; all in `scratch`, an arena.
pub fn selection(scratch: Allocator, loaded: *const Loaded, extracted: ?*const Extracted, spec: *const FillSpec, rules: []Windows, covered: []const Bbox, die: Bbox, old: []const eco.Old, piece: *std.heap.ArenaAllocator, keeps: *std.ArrayList(sites.Keep), diag: *Diagnostic) Error!Selection {
    const deck = &loaded.deck.deck;
    const layers = try scratch.alloc(LayerId, @max(spec.masks.len, 1));
    layers[0] = idOf(loaded, spec.layer);
    for (spec.masks, 0..) |m, i| layers[i] = idOf(loaded, m.fill);

    // The obstacles: the avoid layers, fill already drawn, the density layer.
    const avoid = try scratch.alloc(LayerId, spec.avoid.len);
    for (spec.avoid, avoid) |name, *id| {
        id.* = idOf(loaded, name);
        const clear = for (spec.keep_by) |k| (if (std.mem.eql(u8, k.layer, name)) break k.keep) else spec.keep;
        try keeps.append(scratch, .{ .rects = try read(scratch, loaded, id.*, diag), .clear = clear });
    }
    for (layers) |l| try keeps.append(scratch, .{ .rects = try read(scratch, loaded, l, diag), .clear = spec.space });
    try keeps.append(scratch, .{ .rects = covered, .clear = 0 });
    var critical: coupling.Critical = .{};
    if (spec.critical) |c| {
        try coupling.collect(scratch, loaded, extracted.?, c, avoid, layers[0], idOf(loaded, spec.density), &critical);
        try keeps.append(scratch, .{ .rects = critical.rects[0..critical.kept], .clear = c.keep });
        try keeps.append(scratch, .{ .rects = critical.rects[critical.kept..], .clear = 0 });
    }

    // A square on a cut the design drew would join that cut's net.
    if (spec.ground) |g| try keeps.append(scratch, .{ .rects = try read(scratch, loaded, idOf(loaded, g.tie), diag), .clear = 0 });

    // Grids for asking with a square and its clearances.
    const side = 2 * (spec.sizes[0] + spec.space);
    const links = if (spec.ground) |g| g.link != null else false;
    var obstacles: Near = .of(die, side);
    if (links or old.len > 0) try obstaclesInto(scratch, keeps.items, &obstacles);
    var critical_near: Near = .of(die, side);
    for (critical.rects, 0..) |r, i| try critical_near.add(scratch, near.grow(r, critical.reach(i) + 1), 0);
    var mask_shapes: Near = .of(die, side);
    const mask_windows = try scratch.alloc([]Windows, spec.masks.len);
    for (spec.masks, mask_windows, 0..) |m, *w, i| {
        const shapes = try read(scratch, loaded, idOf(loaded, m.layer), diag);
        for (shapes) |r| try mask_shapes.add(scratch, r, @intCast(i));
        var own: std.ArrayList(Windows) = .empty;
        _ = try windows.rulesInto(scratch, loaded, idOf(loaded, spec.density), shapes, &own);
        w.* = own.items;
    }
    var old_links: Near = .of(die, side);
    for (old) |o| if (!o.cut and std.mem.indexOfScalar(LayerId, layers, o.layer) != null) try old_links.add(scratch, o.box, 0);
    return .{
        .gpa = scratch,
        .piece = piece,
        .spec = spec,
        .grid = loaded.grid,
        .rules = rules,
        .layers = layers,
        .mask_windows = mask_windows,
        .mask_shapes = mask_shapes,
        .placed = .of(die, side),
        .obstacles = obstacles,
        .ground = if (spec.ground != null) try groundOf(scratch, loaded, extracted.?, spec, layers, die, old, diag) else null,
        .old_links = old_links,
        .critical = critical,
        .critical_near = critical_near,
        // Tied fill is grounded; else PEX's treatment, floating by default.
        .treatment = if (spec.ground != null) .grounded else for (deck.pex_models.fill.items) |row| {
            if (std.mem.eql(u8, row.layer, spec.layer)) break row.treatment;
        } else .floating,
        .whole = try zeroed(f64, scratch, critical.count()),
        .added = try zeroed(f64, scratch, critical.count()),
        .lateral = try zeroed(f64, scratch, critical.count()),
        .load = try zeroed(f64, scratch, critical.count()),
        .delta = try zeroed(f64, scratch, critical.count()),
    };
}

/// Every rectangle of `keeps`, grown by its clearance, into `out`.
pub fn obstaclesInto(scratch: Allocator, keeps: []const sites.Keep, out: *Near) Allocator.Error!void {
    for (keeps) |k| for (k.rects) |r| try out.add(scratch, near.grow(r, k.clear), 0);
}

/// `layer` merged and cut into disjoint rectangles; `NotRectilinear`,
/// naming it, when it cannot be.
pub fn read(scratch: Allocator, loaded: *const Loaded, layer: LayerId, diag: *Diagnostic) Error![]const Bbox {
    const store = &loaded.store;
    diag.layer = loaded.strings.resolve(loaded.deck.deck.layers.name(layer));
    if (store.isUncomputed(layer) or loaded.deck.deck.layers.isEdges(layer)) return error.NotRectilinear;
    var drawn: ValidatedLayer = .empty;
    if (try geom.view.validateLayer(scratch, store, layer, .rectilinear, &drawn) != null) return error.NotRectilinear;
    var merged: ValidatedLayer = .empty;
    try geom.boolean.unionInto(scratch, &drawn, &ValidatedLayer.empty, &merged);
    var out: std.ArrayList(Bbox) = .empty;
    var start: std.ArrayList(u32) = .empty;
    try geom.rects.decomposeInto(scratch, &merged, &out, &start);
    return out.items;
}

/// The layer named `name`: the deck checked every one a `fill` line names.
pub fn idOf(loaded: *const Loaded, name: []const u8) LayerId {
    return loaded.deck.deck.layers.id(&loaded.strings, name).?;
}

// ---- private ----

/// The ground net's shapes where each fill layer's cuts land, and the cuts
/// drawn. `NoGroundNet` when a fill layer has none to land on.
fn groundOf(scratch: Allocator, loaded: *const Loaded, extracted: *const Extracted, spec: *const FillSpec, layers: []const LayerId, die: Bbox, old: []const eco.Old, diag: *Diagnostic) Error!Ground {
    const deck = &loaded.deck.deck;
    const rule = spec.ground.?;
    const tie = idOf(loaded, rule.tie);
    const side = 2 * (spec.sizes[0] + spec.space);
    var g: Ground = .{ .rule = rule, .shapes = .of(die, side), .cuts = .of(die, side), .old = .of(die, side) };
    const found = try nets.matching(scratch, loaded, extracted, rule.net);
    for (layers, 0..) |on, i| {
        const lands = ingest.deck.tieOf(&deck.layers, deck.connectivity, tie, on).?; // the deck was refused without one (E3009)
        _ = try read(scratch, loaded, lands, diag);
        // Several nets the pattern matches are each ground.
        const shapes = try nets.rectsOn(scratch, loaded, extracted, found, lands);
        for (shapes.rects) |r| try g.shapes.add(scratch, r, @intCast(i));
        if (shapes.rects.len == 0) {
            diag.net = rule.net;
            return error.NoGroundNet;
        }
    }
    for (try read(scratch, loaded, tie, diag)) |r| try g.cuts.add(scratch, r, 0);
    for (old) |o| if (o.cut and o.layer == tie) try g.old.add(scratch, o.box, 0);
    assert(g.shapes.boxes.items.len > 0);
    return g;
}

fn zeroed(T: type, scratch: Allocator, n: usize) Allocator.Error![]T {
    const out = try scratch.alloc(T, n);
    @memset(out, 0);
    return out;
}
