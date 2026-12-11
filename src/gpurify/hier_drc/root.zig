//! Hierarchical DRC: the deck's rules over the layout's cells, each cell's
//! findings found once per orientation and placed, with the same report the
//! flat run gives. In: a rule set, the loaded design (its flat store and
//! the library it was flattened from) and the net column. Out: `out` and
//! `runs` as `check.drc.run` fills them, one run per rule in deck order.
//!
//! Which rule takes which path is `kinds.route`'s table. A rule runs
//! hierarchically when its kind is local (`.figure` or `.reach`), every
//! layer it reads is drawn and free of slanted edges, and the evaluation
//! proves the flat answer (`cells`); otherwise it runs flat, with every
//! other flat rule, in one `check.drc.run` over the flat store. The
//! hierarchy is built once per run (`prepare`) and read by every stage's
//! `run`; a layout `prepare` finds no usable hierarchy in runs wholly
//! flat. The flat store is still built: extraction, labels and the flat
//! rules read it.
//!
//! Contents:
//! - `pub const Mode = enum { flat, hierarchical }`, `pub const Path = enum { flat, hierarchical }`, `pub const Trace = struct`
//! - `pub fn prepare(gpa: Allocator, loaded: *const Loaded, hs: *HierStore) Allocator.Error!bool`
//! - `pub fn run(gpa: Allocator, eval_backing: Allocator, device: Device, resident: ?*ResidentStore, rs: *const RuleSet, loaded: *const Loaded, hs: ?*const HierStore, poly_net: ?[]const u32, request: check.drc.Request, out: *Violations, runs: *std.ArrayList(RuleRun), trace: ?*Trace) Error!void`
//! - `kinds`: the route table; `cells`, `residue`, `lattice`: the evaluation

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Device = geom.Device;
const ResidentStore = geom.ResidentStore;
const LayerId = geom.LayerId;
const PolyId = geom.PolyId;
const HierStore = geom.hier.HierStore;
const ingest = @import("ingest");
const check = @import("check");
const report = check.report;
const Violations = report.Violations;
const RuleRun = report.RuleRun;
const no_shape = report.no_shape;
const RuleSet = check.drc.RuleSet;
const layersOf = check.drc.rule_layers.layersOf;
const Loaded = @import("../load.zig").Loaded;
pub const kinds = @import("kinds.zig");
pub const cells = @import("cells.zig");
pub const residue = @import("residue.zig");
pub const lattice = @import("lattice.zig");
const Eval = cells.Eval;
const max_layers = cells.max_layers;

/// The DRC's `Error`: the kernels'.
pub const Error = check.drc.scratch.Error;

/// How `--drc` runs the deck: every rule over the flat store, or the local
/// rules per cell (this file).
pub const Mode = enum { flat, hierarchical };

/// The path one rule took.
pub const Path = enum { flat, hierarchical };

/// What a run did, for tests and benchmarks: each rule's path, and over
/// the hierarchical rules the placement elements whose cell result was
/// reused and those expanded into a residue.
pub const Trace = struct {
    /// `rs.len()` long, filled by `run`.
    paths: []Path,
    reused: u64 = 0,
    expanded: u64 = 0,
};

/// Places a result tree's findings in the flat layout.
const Emitter = struct {
    gpa: Allocator,
    e: *const Eval,
    out: *Violations,

    /// Result `id`'s findings moved by `shift`, frame ids on rule layer `k`
    /// plus `offsets[k]`, then each instance's, recursively.
    fn emit(m: *Emitter, id: u32, shift: [2]i64, offsets: [max_layers]u32, depth: u32) Error!void {
        // A frame nests one placement level below its parent.
        assert(depth <= std.math.maxInt(u16));
        const e = m.e;
        const r = e.results.items[id];
        for (e.found.items[r.found.start..r.found.end], e.found_layers.items[r.found.start..r.found.end], e.found_markers.items[r.found.start..r.found.end]) |v0, layers, marker| {
            var v = v0;
            v.at.x += shift[0];
            v.at.y += shift[1];
            v.shape_a = m.flatId(v.shape_a, layers[0], offsets);
            v.shape_b = m.flatId(v.shape_b, layers[1], offsets);
            try m.out.push(m.gpa, v);
            // The marker moves as the point does: copied, then shifted.
            if (marker) |mk| {
                try m.out.setMarker(m.gpa, m.out.len() - 1, mk);
                const points = m.out.marker_points.items;
                for (points[points.len - mk.points.len ..]) |*p| p.* = .{ .x = p.x + shift[0], .y = p.y + shift[1] };
            }
        }
        for (e.insts.items[r.insts.start..r.insts.end]) |inst| {
            const child = e.results.items[inst.result];
            if (child.total == 0) continue;
            const it = inst.item;
            const excluded = e.excluded.items[inst.excluded.start..inst.excluded.end];
            var skip: usize = 0;
            const count: u64 = @as(u64, it.rows) * it.cols;
            for (0..count) |el| {
                if (skip < excluded.len and excluded[skip] == el) {
                    skip += 1;
                    continue;
                }
                const row: i64 = @intCast(el / it.cols);
                const col: i64 = @intCast(el % it.cols);
                const moved: [2]i64 = .{ shift[0] + it.first.dx + col * it.col[0] + row * it.row[0], shift[1] + it.first.dy + col * it.col[1] + row * it.row[1] };
                var inner = offsets;
                for (0..e.layers.len) |k| inner[k] += e.bases.items[it.base + k] + @as(u32, @intCast(el)) * e.flatOf(it.child, k);
                try m.emit(inst.result, moved, inner, depth + 1);
            }
            assert(skip == excluded.len);
        }
    }

    fn flatId(m: *const Emitter, shape: PolyId, layer: LayerId, offsets: [max_layers]u32) PolyId {
        if (shape == no_shape) return shape;
        const k = std.mem.findScalar(LayerId, m.e.layers, layer).?;
        return @fromBackingInt(offsets[k] + @backingInt(shape));
    }
};

/// Fills `hs` (replaced; the caller deinits it with `gpa`) with
/// `loaded`'s hierarchy, once per run. False when there is none to use,
/// and every rule then runs flat: no library; a DEF, which its reader
/// flattens into one cell before the library is made, so there is nothing
/// to reuse; a library the hierarchical load refuses; or cells that do not
/// count to the flat store on some drawn layer.
pub fn prepare(gpa: Allocator, loaded: *const Loaded, hs: *HierStore) Allocator.Error!bool {
    const lib = if (loaded.library) |*l| l else return false;
    if (loaded.design != null) return false;
    var diag: ingest.gds.Diagnostic = .{};
    ingest.layout.hierarchyInto(gpa, lib, &loaded.deck.deck.layers, .reject, hs, &diag) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return false,
    };
    const store = &loaded.store;
    if (hs.layer_count != store.layerCount()) return false;
    const rs = &loaded.deck.drc;
    const drawn: u32 = if (rs.first_derived) |l| @min(@backingInt(l), store.layerCount()) else store.layerCount();
    for (0..drawn) |l| {
        const layer: LayerId = @fromBackingInt(@as(u16, @intCast(l)));
        var total: u64 = 0;
        for (hs.roots.items) |root| {
            if (hs.layerRow(root, layer)) |row| total += hs.layer_flat.items[row];
        }
        if (total != store.polysOnLayer(layer).len()) return false;
    }
    return true;
}

/// Runs every rule of `rs` as `check.drc.run` would over `loaded.store`,
/// the local ones per cell of `hs` (`prepare`'s; null runs every rule
/// flat). `out` and `runs` are cleared first; on an error both are left
/// empty. `trace`, when given, is filled (`Trace`). One rule's evaluation
/// lives in an arena over `eval_backing`, freed before the next rule:
/// the caller chooses what bounds and counts it. Asked for markers, each
/// finding carries the one the flat run gives it, moved with its point.
pub fn run(gpa: Allocator, eval_backing: Allocator, device: Device, resident: ?*ResidentStore, rs: *const RuleSet, loaded: *const Loaded, hs: ?*const HierStore, poly_net: ?[]const u32, request: check.drc.Request, out: *Violations, runs: *std.ArrayList(RuleRun), trace: ?*Trace) Error!void {
    const n = rs.len();
    if (trace) |t| assert(t.paths.len == n);
    errdefer {
        out.truncate(0);
        runs.clearRetainingCapacity();
    }
    const store = &loaded.store;
    const drawn: u32 = if (rs.first_derived) |l| @min(@backingInt(l), store.layerCount()) else store.layerCount();
    // Per rule: its run when evaluated per cell, null to run it flat.
    const local = try gpa.alloc(?RuleRun, n);
    defer gpa.free(local);
    @memset(local, null);
    var found: Violations = .{};
    defer found.deinit(gpa);
    if (hs) |h| for (0..n) |at| {
        const before = found.len();
        local[at] = try evaluate(gpa, eval_backing, device, rs, @intCast(at), h, store, drawn, request, &found, trace);
        assert(local[at] != null or found.len() == before);
    };
    // The rest flat, together, as a set of their own.
    var flat_rs = rs.*;
    flat_rs.order = .empty;
    flat_rs.id = .empty;
    flat_rs.severity = .empty;
    defer flat_rs.order.deinit(gpa);
    defer flat_rs.id.deinit(gpa);
    defer flat_rs.severity.deinit(gpa);
    for (local, 0..) |l, at| if (l == null) {
        try flat_rs.order.append(gpa, rs.order.items[at]);
        try flat_rs.id.append(gpa, rs.id.items[at]);
        try flat_rs.severity.append(gpa, rs.severity.items[at]);
    };
    var flat_runs: std.ArrayList(RuleRun) = .empty;
    defer flat_runs.deinit(gpa);
    try check.drc.runWith(gpa, device, resident, &flat_rs, store, poly_net, request, out, &flat_runs);
    assert(flat_runs.items.len == flat_rs.len());
    try out.extend(gpa, &found);
    runs.clearRetainingCapacity();
    var next: usize = 0;
    for (local, 0..) |l, at| {
        if (trace) |t| t.paths[at] = if (l == null) .flat else .hierarchical;
        if (l) |r| {
            try runs.append(gpa, r);
        } else {
            assert(flat_runs.items[next].rule == rs.id.items[at]);
            try runs.append(gpa, flat_runs.items[next]);
            next += 1;
        }
    }
    assert(next == flat_runs.items.len and runs.items.len == n);
}

// ---- private ----

/// Rule `at` per cell, its findings appended to `found` in flat ids; its
/// run, or null (`found` unchanged) when it must run flat.
fn evaluate(gpa: Allocator, eval_backing: Allocator, device: Device, rs: *const RuleSet, at: u32, hs: *const HierStore, store: *const geom.GeometryStore, drawn: u32, request: check.drc.Request, found: *Violations, trace: ?*Trace) Error!?RuleRun {
    const rule = rs.get(at);
    const halo = kinds.haloOf(rule) orelse return null;
    var layers_buf: [max_layers]LayerId = undefined;
    var w: usize = 0;
    const read = layersOf(rule);
    for (read.main ++ read.more) |maybe| if (maybe) |l| {
        if (std.mem.findScalar(LayerId, layers_buf[0..w], l) != null) continue;
        if (@backingInt(l) >= drawn or hs.isSlanted(l)) return null;
        layers_buf[w] = l;
        w += 1;
    };
    if (w == 0) return null;
    const layers = layers_buf[0..w];
    std.mem.sortUnstable(LayerId, layers, {}, layerLess);
    var arena_state: std.heap.ArenaAllocator = .init(eval_backing);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    // The rule alone: views into `rs`'s columns, never grown or freed.
    var one = rs.*;
    one.order = .fromOwnedSlice(rs.order.items[at..][0..1]);
    one.id = .fromOwnedSlice(rs.id.items[at..][0..1]);
    one.severity = .fromOwnedSlice(rs.severity.items[at..][0..1]);
    var e = try Eval.init(arena, hs, device, &one, store.layerCount(), layers, halo);
    e.markers = request.markers;
    const top = e.top() catch |err| switch (err) {
        error.FallBack => return null,
        else => |other| return other,
    };
    const before = found.len();
    var offsets: [max_layers]u32 = @splat(0);
    for (layers, 0..) |l, k| offsets[k] = store.polysOnLayer(l).start;
    var emitter: Emitter = .{ .gpa = gpa, .e = &e, .out = found };
    try emitter.emit(top, .{ 0, 0 }, offsets, 0);
    const result = e.results.items[top];
    if (trace) |t| {
        t.reused += e.reused;
        t.expanded += e.expanded;
    }
    assert(result.total == std.math.maxInt(u64) or found.len() - before == result.total);
    var r: std.ArrayList(RuleRun) = .empty;
    defer r.deinit(gpa);
    try report.recordRun(gpa, &r, found, before, rs.id.items[at], .ran, result.examined);
    return r.items[0];
}

fn layerLess(_: void, a: LayerId, b: LayerId) bool {
    return @backingInt(a) < @backingInt(b);
}

// ---- tests ----

test {
    _ = kinds;
    _ = cells;
    _ = residue;
    _ = lattice;
}
