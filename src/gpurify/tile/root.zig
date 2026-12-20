//! Tiled DRC: `--hierarchy tiled`. In: a rule set, the loaded design and
//! its hierarchy (`hier_drc.prepare`'s, or load's when it left out the flat
//! store). Out: `out` and `runs` as `check.drc.run` fills them over the
//! flat store, one run per rule in deck order: the same report bytes.
//!
//! A rule runs tiled (`tiles`) when its kind tiles (`reach.tiling`), it
//! would run per cell (`hier_drc.need.ruleNeed`: every layer it reads is
//! drawn and free of slanted edges unless its kind measures any angle
//! alike) and it reads no derived layer and no cell selection: a tile
//! reads drawn rings from the hierarchy, expanding only what touches it.
//! Every other rule, and a tiled rule whose tile did not run, runs as the
//! hierarchical run would run it (`hier_drc.run`: per cell, or on the flat
//! store). Without a flat store load has already held every rule to
//! `ruleNeed`, so nothing here needs one.
//!
//! The tile edge is the command line's (`Options.size`) or one chosen
//! from each rule's ring count (`tiles.tileEdge`); the report does not
//! depend on it. An asked edge under the layout's longer side over
//! `tiles.max_axis_tiles` is raised to it (`edgeUsed`), and the run says so.
//!
//! Contents:
//! - `pub const Options = struct { size }`, `pub const Path = enum { tiled, untiled }`, `pub const Trace = struct`
//! - `pub fn edgeOf(um: ?f64, grid: Grid) ?Dbu`, `pub fn edgeUsed(size: ?Dbu, hs: *const HierStore) ?Dbu`
//! - `pub fn tileable(rs: *const RuleSet, table: *const LayerTable, at: u32, hs: *const HierStore, layers: *need.RuleLayers) ?Dbu`
//! - `pub fn run(gpa: Allocator, device: Device, resident: ?*ResidentStore, rs: *const RuleSet, loaded: *const Loaded, hs: *const HierStore, poly_net: ?[]const u32, request: Request, options: Options, out: *Violations, runs: *std.ArrayList(RuleRun), trace: ?*Trace) Error!void`
//! - `reach`: the tiling table; `tiles`: one rule tiled; `walk`: a tile's rings from the hierarchy

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Dbu = geom.Dbu;
const Bbox = geom.Bbox;
const Grid = geom.Grid;
const Device = geom.Device;
const ResidentStore = geom.ResidentStore;
const HierStore = geom.hier.HierStore;
const ingest = @import("ingest");
const LayerTable = ingest.deck.LayerTable;
const check = @import("check");
const report = check.report;
const Violations = report.Violations;
const RuleRun = report.RuleRun;
const RuleSet = check.drc.RuleSet;
const Request = check.drc.Request;
const Loaded = @import("../load.zig").Loaded;
const hier_drc = @import("../hier_drc/root.zig");
const need = hier_drc.need;
pub const reach = @import("reach.zig");
pub const tiles = @import("tiles.zig");
pub const walk = @import("walk.zig");

/// The kernels' errors.
pub const Error = hier_drc.Error;

/// How a tiled run cuts the layout.
pub const Options = struct {
    /// The tile edge in database units; null chooses one per rule
    /// (`tiles.tileEdge`). At least 1.
    size: ?Dbu = null,
};

/// The path one rule took.
pub const Path = enum { tiled, untiled };

/// What a tiled run did, for tests and the docs' memory statement.
pub const Trace = struct {
    /// `rs.len()` long, filled by `run`.
    paths: []Path,
    stats: tiles.Stats = .{},
};

/// A tile edge of `um` micrometres on `grid`, rounded to the nearest
/// database unit and at least 1 (any edge gives the same report); null
/// for none. Asserts a positive, finite edge.
pub fn edgeOf(um: ?f64, grid: Grid) ?Dbu {
    const e = um orelse return null;
    assert(std.math.isFinite(e) and e > 0);
    assert(grid.dbu_per_um > 0);
    const units = @min(@round(e * @as(f64, @floatFromInt(grid.dbu_per_um))), @as(f64, @floatFromInt(geom.max_abs_dbu)));
    return @max(1, @as(Dbu, @intFromFloat(units)));
}

/// The edge every tiled rule of a run over `hs` uses when `size` is
/// asked: `size`, raised to the whole layout's longer side over
/// `tiles.max_axis_tiles` when under it. No rule's layers span more
/// than the whole layout, so `tiles.tileEdge` raises it no further.
/// Null when none is asked.
pub fn edgeUsed(size: ?Dbu, hs: *const HierStore) ?Dbu {
    const s = size orelse return null;
    assert(s >= 1);
    var box = Bbox.empty;
    for (hs.roots.items) |root| {
        const rows = hs.layerRows(root);
        for (hs.layer_box.items[rows.start..rows.end]) |b| box = box.merge(b);
    }
    const used = if (box.isEmpty()) s else tiles.tileEdge(s, box, 0);
    assert(used >= s);
    return used;
}

/// The reach of rule `at` when it runs tiled (module doc), else null;
/// its layers in `layers` either way that `ruleNeed` fills them.
pub fn tileable(rs: *const RuleSet, table: *const LayerTable, at: u32, hs: *const HierStore, layers: *need.RuleLayers) ?Dbu {
    assert(at < rs.len());
    const r = reach.reachOf(rs.get(at)) orelse return null;
    if (need.ruleNeed(rs, table, at, hs, layers) != null) return null;
    if (layers.derivedSlice().len != 0) return null;
    const drawn = need.drawnLayers(rs, hs.layer_count);
    for (layers.slice()) |l| if (@backingInt(l) >= drawn) return null;
    assert(layers.len != 0);
    return r;
}

/// Runs every rule of `rs` as `check.drc.run` would over the flat store
/// (module doc). `out` and `runs` are cleared first; on an error both are
/// left empty. `trace`, when given, is filled.
pub fn run(gpa: Allocator, device: Device, resident: ?*ResidentStore, rs: *const RuleSet, loaded: *const Loaded, hs: *const HierStore, poly_net: ?[]const u32, request: Request, options: Options, out: *Violations, runs: *std.ArrayList(RuleRun), trace: ?*Trace) Error!void {
    const n = rs.len();
    if (trace) |t| assert(t.paths.len == n);
    if (options.size) |s| assert(s >= 1);
    errdefer {
        out.truncate(0);
        runs.clearRetainingCapacity();
    }
    const tiled = try gpa.alloc(?RuleRun, n);
    defer gpa.free(tiled);
    @memset(tiled, null);
    var found: Violations = .{};
    defer found.deinit(gpa);
    var stats: tiles.Stats = .{};
    for (0..n) |at| {
        var read: need.RuleLayers = .{};
        const halo = tileable(rs, &loaded.deck.deck.layers, @intCast(at), hs, &read) orelse continue;
        const layers = read.slice();
        // The rule alone: views into `rs`'s columns, never grown or freed.
        var one = rs.*;
        one.order = .fromOwnedSlice(rs.order.items[at..][0..1]);
        one.id = .fromOwnedSlice(rs.id.items[at..][0..1]);
        one.severity = .fromOwnedSlice(rs.severity.items[at..][0..1]);
        const box = walk.extent(hs, layers);
        const edge = if (box.isEmpty()) 1 else tiles.tileEdge(options.size, box, walk.flatCount(hs, layers));
        tiled[at] = try tiles.evaluate(gpa, device, &one, hs, layers, halo, edge, request, &found, &stats);
    }
    // The rest as the hierarchical run would run them, as a set of their own.
    var rest = rs.*;
    rest.order = .empty;
    rest.id = .empty;
    rest.severity = .empty;
    defer rest.order.deinit(gpa);
    defer rest.id.deinit(gpa);
    defer rest.severity.deinit(gpa);
    for (tiled, 0..) |t, at| if (t == null) {
        try rest.order.append(gpa, rs.order.items[at]);
        try rest.id.append(gpa, rs.id.items[at]);
        try rest.severity.append(gpa, rs.severity.items[at]);
    };
    var rest_runs: std.ArrayList(RuleRun) = .empty;
    defer rest_runs.deinit(gpa);
    if (rest.len() != 0) {
        try hier_drc.run(gpa, gpa, device, resident, &rest, loaded, hs, poly_net, request, out, &rest_runs, null);
    } else out.truncate(0);
    assert(rest_runs.items.len == rest.len());
    try out.extend(gpa, &found);
    runs.clearRetainingCapacity();
    var next: usize = 0;
    for (tiled, 0..) |t, at| {
        if (trace) |tr| tr.paths[at] = if (t == null) .untiled else .tiled;
        if (t) |r| {
            try runs.append(gpa, r);
        } else {
            assert(rest_runs.items[next].rule == rs.id.items[at]);
            try runs.append(gpa, rest_runs.items[next]);
            next += 1;
        }
    }
    if (trace) |tr| tr.stats = stats;
    assert(next == rest_runs.items.len and runs.items.len == n);
}

// ---- tests ----

test {
    _ = reach;
    _ = tiles;
    _ = walk;
}
