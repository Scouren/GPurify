//! Hierarchical DRC: the deck's rules over the layout's cells, each cell's
//! findings found once per orientation and placed, with the same report the
//! flat run gives. In: a rule set, the loaded design (its library, and its
//! flat store unless load left it out) and the net column. Out: `out` and
//! `runs` as `check.drc.run` fills them, one run per rule in deck order.
//!
//! Which rule takes which path is `need.ruleNeed`'s: its kind local
//! (`kinds.route`), every layer it reads drawn and, unless the kind
//! measures any angle alike (`kinds.anyAngle`), free of slanted edges; the
//! evaluation must also prove the flat answer (`cells`). Otherwise it
//! runs flat, with every other flat rule, in one `check.drc.run` over the
//! flat store. The hierarchy is built once per run (`prepare`, or by load
//! when it leaves out the flat store: `need.flatNeed` is the condition).
//! Without a flat store every rule is per cell by that condition, and an
//! evaluation that cannot prove the flat answer refuses its rule (fail
//! closed: `refused`, nothing examined, which is also what the flat kernel
//! reports for the polygon a residue's kernel refused).
//!
//! Ids without the flat store: the flat store numbers rings by layer, then
//! roots in cell order, then the walk (own rings in file order, then each
//! placement's elements row by row). So a ring's flat id is its layer's
//! first id (`HierStore.firstId`: the roots' counts on every lower layer),
//! plus the rings before its placement path in each frame on the way down:
//! in a frame, a cell's own rings on the layer, then for each earlier
//! placement its rows × cols × its child's flat count on the layer, then
//! `element × flat count` for the element itself (`element = row·cols +
//! col`). `cells` keeps these sums per frame (`Eval.bases`).
//!
//! A derived layer's rings have no such sum: the flat store holds each
//! derived polygon layer's figures by least vertex (`x`, then `y`), outer
//! then holes, so a figure found in a frame is named by its least vertex
//! there, moved with its finding, and looked up among the outers on that
//! layer: the flat store's, or without one those `numbering` finds per
//! cell. An edge layer's findings name no shape. A cell selection's rings
//! are numbered as a drawn layer's, from its first row: the flat store's,
//! or without one every drawn ring and every derived polygon layer's below
//! it (`numbering.Numbering.firstRow`).
//!
//! Contents:
//! - `pub const Mode = enum { flat, hierarchical, tiled }`, `pub const Path = enum { flat, hierarchical }`, `pub const Trace = struct`
//! - `pub fn modeOf(option: ?Mode, deck: *const ingest.deck.hierarchy.Hierarchy) Mode`
//! - `pub fn prepare(gpa: Allocator, loaded: *const Loaded, hs: *HierStore) Allocator.Error!bool`
//! - `pub fn agrees(loaded: *const Loaded, hs: *const HierStore) bool`
//! - `pub fn run(gpa: Allocator, eval_backing: Allocator, device: Device, resident: ?*ResidentStore, rs: *const RuleSet, loaded: *const Loaded, hs: ?*const HierStore, poly_net: ?[]const u32, request: check.drc.Request, out: *Violations, runs: *std.ArrayList(RuleRun), trace: ?*Trace) Error!void`
//! - `kinds`: the route table; `need`: when the flat store is built; `cells`, `residue`, `lattice`, `stencil`: the evaluation; `numbering`: derived figures' flat numbers without the flat store; `select`: cell selections per cell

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
const layersOf = check.drc.rule_layers.layersOf;
const report = check.report;
const Violations = report.Violations;
const RuleRun = report.RuleRun;
const no_shape = report.no_shape;
const RuleSet = check.drc.RuleSet;
const Loaded = @import("../load.zig").Loaded;
pub const kinds = @import("kinds.zig");
pub const need = @import("need.zig");
pub const cells = @import("cells.zig");
pub const residue = @import("residue.zig");
pub const lattice = @import("lattice.zig");
pub const stencil = @import("stencil.zig");
pub const numbering = @import("numbering.zig");
pub const select = @import("select.zig");
const Outer = numbering.Outer;
const orderOuter = numbering.orderOuter;
const Eval = cells.Eval;
const max_layers = cells.max_layers;

/// The DRC's `Error`: the kernels'.
pub const Error = check.drc.scratch.Error;

/// How `--drc` runs the deck: every rule over the flat store, the local
/// rules per cell (this file), or the local rules on drawn layers tile by
/// tile and the rest as the hierarchical run (`tile`). The deck's control
/// names the first two; the third is the command line's.
pub const Mode = enum { flat, hierarchical, tiled };

/// The path one rule took.
pub const Path = enum { flat, hierarchical };

/// What a run did, for tests and benchmarks: each rule's path, and over
/// the hierarchical rules the placement elements whose cell result was
/// reused and those expanded into a residue, of the reused those of
/// interacting arrays evaluated by pitch, and the rules refused for want
/// of a flat store.
pub const Trace = struct {
    /// `rs.len()` long, filled by `run`.
    paths: []Path,
    reused: u64 = 0,
    expanded: u64 = 0,
    stencilled: u64 = 0,
    refused: u32 = 0,
};

/// Places a result tree's findings in the flat layout.
const Emitter = struct {
    gpa: Allocator,
    e: *const Eval,
    out: *Violations,
    /// Per derived layer of the rule (`Eval.derived`), its flat outers by
    /// least vertex.
    outers: []const []const Outer = &.{},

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
            v.shape_a = m.flatId(v.shape_a, layers[0], offsets, shift);
            v.shape_b = m.flatId(v.shape_b, layers[1], offsets, shift);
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
            const span = inst.span;
            for (span.row[0]..span.row[1] + 1) |ri| for (span.col[0]..span.col[1] + 1) |ci| {
                const el = ri * it.cols + ci;
                if (skip < excluded.len and excluded[skip] == el) {
                    skip += 1;
                    continue;
                }
                const row: i64 = @intCast(ri);
                const col: i64 = @intCast(ci);
                const moved: [2]i64 = .{ shift[0] + it.first.dx + col * it.col[0] + row * it.row[0], shift[1] + it.first.dy + col * it.col[1] + row * it.row[1] };
                var inner = offsets;
                for (0..e.layers.len) |k| inner[k] += e.bases.items[it.base + k] + @as(u32, @intCast(el)) * e.flatOf(it.child, k, it.mask);
                try m.emit(inst.result, moved, inner, depth + 1);
            };
            assert(skip == excluded.len);
        }
    }

    /// A frame id on rule layer `k` plus `offsets[k]`; on a derived layer,
    /// the flat row of the figure whose least vertex is the key's moved by
    /// `shift`, plus the ring's place after its outer. The figure is the
    /// flat run's (the frame held all it touches), so it is there.
    fn flatId(m: *const Emitter, shape: PolyId, layer: LayerId, offsets: [max_layers]u32, shift: [2]i64) PolyId {
        if (shape == no_shape) return shape;
        if (std.mem.findScalar(LayerId, m.e.layers, layer)) |k| return @fromBackingInt(offsets[k] + @backingInt(shape));
        const d = std.mem.findScalar(LayerId, m.e.derived, layer).?;
        const key = m.e.derived_keys.items[@backingInt(shape)];
        const at: [2]i64 = .{ key.x + shift[0], key.y + shift[1] };
        const i = std.sort.binarySearch(Outer, m.outers[d], at, orderOuter).?;
        return @fromBackingInt(m.outers[d][i].row + key.ring);
    }
};

/// Where a derived figure's flat number comes from: the flat store, which
/// holds the same flat ids the hierarchy computes, or the run's per-cell
/// counts.
const Ids = union(enum) { store: *const geom.GeometryStore, counted: *numbering.Numbering };

/// How a run's DRC goes: the command line's choice when it makes one,
/// else the deck's whole-run `hierarchy` control, else flat. The two give
/// the same report, so the command line, which names this run, wins.
pub fn modeOf(option: ?Mode, deck: *const ingest.deck.hierarchy.Hierarchy) Mode {
    if (option) |m| return m;
    const stated = deck.mode orelse return .flat;
    return switch (stated) {
        .flat => .flat,
        .hierarchical => .hierarchical,
    };
}

/// Fills `hs` (replaced; the caller deinits it with `gpa`) with
/// `loaded`'s hierarchy, once per run. False when there is none to use,
/// and every rule then runs flat: no library; a DEF, which its reader
/// flattens into one cell before the library is made, so there is nothing
/// to reuse; or a library the hierarchical load refuses. A hierarchy read
/// counts to the flat store (`agrees`, asserted).
pub fn prepare(gpa: Allocator, loaded: *const Loaded, hs: *HierStore) Allocator.Error!bool {
    const lib = if (loaded.library) |*l| l else return false;
    if (loaded.design != null) return false;
    var diag: ingest.gds.Diagnostic = .{};
    ingest.layout.hierarchyInto(gpa, lib, &loaded.deck.deck.layers, .reject, hs, &diag) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return false,
    };
    assert(agrees(loaded, hs));
    return true;
}

/// Whether finished `hs` counts to `loaded.store` on every drawn layer
/// and has its layer count. A contract, never a branch: the hierarchical
/// reader and the flattener read one library with one count
/// (`ingest.flat_count`) and one element rule, and every row the flat
/// store adds after flattening is on a derived layer. `prepare` and a
/// hierarchical DRC over `Loaded.read_hierarchy` assert it.
pub fn agrees(loaded: *const Loaded, hs: *const HierStore) bool {
    assert(hs.layer_start.items.len == @as(usize, hs.layer_count) + 1);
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
/// the local ones per cell of `hs` (`prepare`'s, or `loaded.hierarchy`;
/// null runs every rule flat). Without a flat store (`loaded.hierarchy`
/// set) every rule must pass `need.ruleNeed`, which load's condition
/// asserted, and one whose evaluation falls back is refused. `out` and
/// `runs` are cleared first; on an error both are left empty. `trace`,
/// when given, is filled (`Trace`). One rule's evaluation lives in an
/// arena over `eval_backing`, freed before the next rule: the caller
/// chooses what bounds and counts it. Asked for markers, each
/// finding carries the one the flat run gives it, moved with its point.
pub fn run(gpa: Allocator, eval_backing: Allocator, device: Device, resident: ?*ResidentStore, rs: *const RuleSet, loaded: *const Loaded, hs: ?*const HierStore, poly_net: ?[]const u32, request: check.drc.Request, out: *Violations, runs: *std.ArrayList(RuleRun), trace: ?*Trace) Error!void {
    const n = rs.len();
    if (trace) |t| assert(t.paths.len == n);
    const no_flat = loaded.hierarchy != null;
    if (no_flat) assert(hs != null);
    if (no_flat) assert(loaded.store.layerCount() == 0);
    errdefer {
        out.truncate(0);
        runs.clearRetainingCapacity();
    }
    const store: ?*const geom.GeometryStore = if (no_flat) null else &loaded.store;
    // Per rule: its run when evaluated per cell, null to run it flat.
    const local = try gpa.alloc(?RuleRun, n);
    defer gpa.free(local);
    @memset(local, null);
    // Each cell's own selection tag and the texts selections read; none
    // without a library, and a rule reading them then runs flat or refuses.
    const table = &loaded.deck.deck.layers;
    const tags: []u64 = if (loaded.library) |*lib| try select.tagsInto(gpa, lib, &loaded.strings, table) else &.{};
    defer if (tags.len != 0) gpa.free(tags);
    var texts: ingest.layout.CellTexts = .{};
    defer texts.deinit(gpa);
    if (loaded.library) |*lib| try ingest.layout.cellTextsInto(gpa, lib, table, &loaded.strings, &texts);
    const names: cells.Names = .{ .tags = tags, .texts = if (loaded.library != null) &texts else null, .strings = &loaded.strings };
    // Without a flat store, derived figures are numbered per cell.
    var numbers: ?numbering.Numbering = if (no_flat and n != 0) try .init(gpa, eval_backing, device, hs.?, table, rs, names) else null;
    defer if (numbers) |*m| m.deinit();
    var found: Violations = .{};
    defer found.deinit(gpa);
    if (hs) |h| for (0..n) |at| {
        const before = found.len();
        local[at] = try evaluate(gpa, eval_backing, device, rs, table, names, @intCast(at), h, if (store) |s| .{ .store = s } else .{ .counted = &numbers.? }, request, &found, trace);
        assert(local[at] != null or found.len() == before);
        if (local[at] == null and no_flat) {
            // Fail closed: nothing to fall back to.
            local[at] = .{ .rule = rs.id.items[at], .outcome = .refused, .examined = 0, .violations = 0 };
            if (trace) |t| t.refused += 1;
        }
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
    if (flat_rs.len() != 0) {
        try check.drc.runWith(gpa, device, resident, &flat_rs, store.?, poly_net, request, out, &flat_runs);
    } else out.truncate(0);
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
/// run, or null (`found` unchanged) when it must run flat, or without a
/// flat store when a figure it names cannot be numbered, or when what it
/// reads by name is not in `names`.
fn evaluate(gpa: Allocator, eval_backing: Allocator, device: Device, rs: *const RuleSet, table: *const ingest.deck.LayerTable, names: cells.Names, at: u32, hs: *const HierStore, ids: Ids, request: check.drc.Request, found: *Violations, trace: ?*Trace) Error!?RuleRun {
    const rule = rs.get(at);
    const store: ?*const geom.GeometryStore = if (ids == .store) ids.store else null;
    var read: need.RuleLayers = .{};
    if (need.ruleNeed(rs, table, at, hs, &read)) |why| if (why != .derived_ids or store == null) return null;
    const halo = kinds.haloOf(rule).?;
    const layers = read.slice();
    const derived = read.derivedSlice();
    var arena_state: std.heap.ArenaAllocator = .init(eval_backing);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    // The flat outers of each derived polygon layer the rule reads, whose
    // figures its findings name; none for an edge layer or one it reads
    // only through another.
    var outers: [need.max_derived][]const Outer = @splat(&.{});
    const read_rows = layersOf(rule);
    for (derived, 0..) |l, d| {
        if (store) |s| if (s.isUncomputed(l)) return null;
        const named = !table.isEdges(l) and for (read_rows.main ++ read_rows.more) |maybe| {
            if (maybe) |m| if (m == l) break true;
        } else false;
        if (named) outers[d] = switch (ids) {
            .store => |s| try outersOf(arena, s, l),
            .counted => |c| try c.outers(arena, l),
        } orelse return null;
    }
    // The rule alone: views into `rs`'s columns, never grown or freed.
    var one = rs.*;
    one.order = .fromOwnedSlice(rs.order.items[at..][0..1]);
    one.id = .fromOwnedSlice(rs.id.items[at..][0..1]);
    one.severity = .fromOwnedSlice(rs.severity.items[at..][0..1]);
    var e = try Eval.init(arena, hs, device, &one, hs.layer_count, layers, halo);
    const drawn = need.drawnLayers(rs, hs.layer_count);
    if (derived.len != 0) e.deriving(derived, table);
    if (!try e.naming(table, drawn, names)) return null;
    e.markers = request.markers;
    const top = e.top() catch |err| switch (err) {
        error.FallBack => return null,
        else => |other| return other,
    };
    const before = found.len();
    var offsets: [max_layers]u32 = @splat(0);
    for (layers, 0..) |l, k| {
        if (@backingInt(l) >= drawn) {
            // A selection's rings from its first row.
            offsets[k] = switch (ids) {
                .store => |s| s.polysOnLayer(l).start,
                .counted => |c| try c.firstRow(l) orelse return null,
            };
            continue;
        }
        offsets[k] = hs.firstId(l);
        // The two numberings agree: the hierarchy's sums and the store's rows.
        if (store) |s| assert(offsets[k] == s.polysOnLayer(l).start);
    }
    var emitter: Emitter = .{ .gpa = gpa, .e = &e, .out = found, .outers = outers[0..derived.len] };
    try emitter.emit(top, .{ 0, 0 }, offsets, 0);
    // Without a flat store only this run knows where a derived layer's rows
    // start, which the report counts its shapes from.
    if (ids == .counted and found.len() != before) {
        for (derived, outers[0..derived.len]) |l, own| if (own.len != 0) try found.layers.name(gpa, table.name(l), @fromBackingInt(own[0].row));
        for (layers, offsets[0..layers.len]) |l, first| if (@backingInt(l) >= drawn and try ids.counted.count(l) != @as(?u32, 0)) try found.layers.name(gpa, table.name(l), @fromBackingInt(first));
    }
    const result = e.results.items[top];
    if (trace) |t| {
        t.reused += e.reused;
        t.expanded += e.expanded;
        t.stencilled += e.stencilled;
    }
    assert(result.total == std.math.maxInt(u64) or found.len() - before == result.total);
    var r: std.ArrayList(RuleRun) = .empty;
    defer r.deinit(gpa);
    try report.recordRun(gpa, &r, found, before, rs.id.items[at], .ran, result.examined);
    return r.items[0];
}

/// `layer`'s outer rings in `store` by least vertex, or null when the
/// store does not hold them in that order (the figures could not be
/// named by it: the rule runs flat).
fn outersOf(arena: Allocator, store: *const geom.GeometryStore, layer: LayerId) Allocator.Error!?[]const Outer {
    const rows = store.polysOnLayer(layer);
    var list: std.ArrayList(Outer) = .empty;
    for (rows.start..rows.end) |row| {
        const ring = store.polyVerts(@fromBackingInt(@as(u32, @intCast(row))));
        if (geom.ops.area2(ring.xs, ring.ys) <= 0) continue;
        var o: Outer = .{ .x = ring.xs[0], .y = ring.ys[0], .row = @intCast(row) };
        for (ring.xs, ring.ys) |x, y| {
            if (x < o.x or (x == o.x and y < o.y)) o = .{ .x = x, .y = y, .row = o.row };
        }
        if (list.items.len != 0 and orderOuter(.{ o.x, o.y }, list.items[list.items.len - 1]) != .gt) return null;
        try list.append(arena, o);
    }
    assert(list.items.len <= rows.len());
    return list.items;
}

// ---- tests ----

test {
    _ = kinds;
    _ = need;
    _ = cells;
    _ = residue;
    _ = lattice;
    _ = stencil;
    _ = numbering;
    _ = select;
}
