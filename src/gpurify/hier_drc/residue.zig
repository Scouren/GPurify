//! A frame's residue checked by the flat kernel. In: the evaluation (its
//! rule, layers and tables) and the frame's blocks, each a cell's own rings
//! placed. Out: the kernel's findings appended to `Eval.found`, every shape
//! renamed to its frame id, their markers (when asked for) to
//! `Eval.found_markers`, and the count of items it examined.
//!
//! The residue store holds, per rule layer, the blocks' rings in ascending
//! frame id, so the kernel sees the rings in the order the flat store holds
//! them and the renaming is monotone: a finding that names "the lower id"
//! names the same ring in both runs.
//!
//! A rule on derived layers has them computed in the residue store from
//! their operands (`ingest.layout.deriveLayerInto`) before the kernel
//! runs, and a layer the frame cannot compute falls back; a finding's
//! shape on one is named by its figure's least vertex and ring count
//! (`cells.DerivedKey`), its flat number found when it is placed.
//!
//! A cell selection's rings (its operand's, those the evaluation keeps:
//! `cells.Eval.ownOf`) are appended on its own layer among the derived
//! layers, in id order, as the flat store holds them: after the drawn
//! layers and every lower derived layer. A `with_text` layer is derived
//! with the texts of the blocks' own cells, placed as they are.
//!
//! Contents:
//! - `pub const Found = struct { rows: Rows, examined: u64 }`, `pub const Trial = struct { examined: u64, found: u64 }`
//! - `pub fn check(e: *Eval, blocks: []const Block) Error!Found`
//! - `pub fn trial(e: *Eval, blocks: []const Block) Error!Trial`
//! - `pub fn keep(e: *Eval, rows: Rows, pred: anytype) u32`

const std = @import("std");
const assert = std.debug.assert;
const geom = @import("geom");
const LayerId = geom.LayerId;
const PolyId = geom.PolyId;
const Rows = geom.hier.Rows;
const ingest = @import("ingest");
const check_ = @import("check");
const report = check_.report;
const no_shape = report.no_shape;
const cells = @import("cells.zig");
const Eval = cells.Eval;
const Block = cells.Block;
const Error = cells.Error;
const max_layers = cells.max_layers;

/// The rows of `Eval.found` one residue added, and what it examined.
pub const Found = struct { rows: Rows, examined: u64 };

/// What a residue checked only to count examined, and its findings.
pub const Trial = struct { examined: u64, found: u64 };

/// Blocks by their first frame id on rule layer `k`.
const BaseOrder = struct {
    e: *const Eval,
    blocks: []const Block,
    k: usize,

    fn less(o: BaseOrder, a: u32, b: u32) bool {
        const bases = o.e.bases.items;
        return bases[o.blocks[a].base + o.k] < bases[o.blocks[b].base + o.k];
    }
};

/// Checks the rings of `blocks` with the evaluation's rule; `FallBack` when
/// the kernel did not run to completion or a ring leaves the domain once
/// placed. Every block's base names `layers.len` rows of `Eval.bases`.
pub fn check(e: *Eval, blocks: []const Block) Error!Found {
    const w = e.layers.len;
    assert(w >= 1 and w <= max_layers);
    const first: u32 = @intCast(e.found.items.len);
    var builder: geom.GeometryStoreBuilder = .empty;
    // A selection's rings, its operand's, appended on its own layer in id
    // order with the derived layers (`appendLayer` keeps later layers empty).
    var selected: [max_layers]geom.GeometryStoreBuilder = @splat(.empty);
    // Per rule layer, each residue ring's frame id in push order.
    var frame_ids: [max_layers]std.ArrayList(u32) = @splat(.empty);
    const order = try e.arena.alloc(u32, blocks.len);
    for (0..w) |k| {
        for (order, 0..) |*o, i| o.* = @intCast(i);
        std.mem.sortUnstable(u32, order, BaseOrder{ .e = e, .blocks = blocks, .k = k }, BaseOrder.less);
        for (order) |i| {
            const b = blocks[i];
            const own = e.ownOf(b.cell, k, b.mask);
            const base = e.bases.items[b.base + k];
            const slot = e.slots.any >> @intCast(k) & 1 == 1;
            const into = if (slot) &selected[k] else &builder;
            for (own.start..own.end) |ring| {
                assert(e.hs.ring_layer.items[ring] == if (slot) e.slots.source[k] else e.layers[k]);
                if (!try e.hs.pushPlaced(e.arena, @intCast(ring), b.place, &e.scratch, into)) return error.FallBack;
                try frame_ids[k].append(e.arena, base + @as(u32, @intCast(ring - own.start)));
            }
        }
        // Blocks own disjoint id runs, so the sorted pushes ascend.
        for (frame_ids[k].items[@min(1, frame_ids[k].items.len)..], 0..) |id, i| assert(frame_ids[k].items[i] < id);
    }
    var rings = builder.poly_layer.items.len;
    for (selected[0..w]) |sb| rings += sb.poly_layer.items.len;
    if (rings == 0) return .{ .rows = .{ .start = first, .end = first }, .examined = 0 };
    var store: geom.GeometryStore = .empty;
    var perm: std.ArrayList(u32) = .empty;
    try builder.finish(e.arena, @intCast(e.store_layers), &store, &perm);
    // Derived layers and selections in id order (each list ascends).
    var texts: ?ingest.layout.PlacedSlice = null;
    var d: usize = 0;
    var sk: usize = 0;
    while (d < e.derived.len or sk < w) {
        if (sk < w and e.slots.any >> @intCast(sk) & 1 == 0) {
            sk += 1;
            continue;
        }
        if (sk < w and (d == e.derived.len or @backingInt(e.layers[sk]) < @backingInt(e.derived[d]))) {
            const sb = &selected[sk];
            try store.appendLayer(e.arena, e.layers[sk], sb.verts_x.items, sb.verts_y.items, sb.poly_vert_start.items, sb.poly_vert_len.items);
            sk += 1;
            continue;
        }
        const l = e.derived[d];
        d += 1;
        if (e.table.?.op(l).? == .with_text) {
            if (texts == null) texts = try textsOf(e, blocks);
            try ingest.layout.deriveTextLayerInto(e.arena, &store, e.table.?, l, texts.?, e.strings.?);
        } else try ingest.layout.deriveLayerInto(e.arena, &store, e.table.?, l);
        // A layer this frame cannot compute fails closed: a frame alone
        // does not show whether the flat run computes it.
        if (store.isUncomputed(l)) return error.FallBack;
    }
    assert(d == e.derived.len and sk == w);
    var out: report.Violations = .{};
    var runs: std.ArrayList(report.RuleRun) = .empty;
    try check_.drc.runWith(e.arena, e.device, null, e.one, &store, null, .{ .markers = e.markers }, &out, &runs);
    assert(runs.items.len == 1);
    if (runs.items[0].outcome != .ran) return error.FallBack;
    assert(out.fix_row.items.len == 0 and out.load_row.items.len == 0);
    try e.found.ensureUnusedCapacity(e.arena, out.len());
    try e.found_layers.ensureUnusedCapacity(e.arena, out.len());
    try e.found_markers.ensureUnusedCapacity(e.arena, out.len());
    for (0..out.len()) |row| {
        var v = out.get(@intCast(row));
        // The residue store's frame is the cell's under its orientation, so
        // a marker moves with the finding's point, by translation alone.
        const marker: ?report.Marker = if (out.markerOf(@intCast(row))) |m| .{ .shape = m.shape, .points = try e.arena.dupe(geom.Point, m.points) } else null;
        var layers: [2]LayerId = .{ v.layer, v.layer };
        inline for (.{ "shape_a", "shape_b" }, 0..) |name, side| {
            const shape = @field(v, name);
            if (shape != no_shape) {
                const layer = store.polyLayer(shape);
                if (std.mem.findScalar(LayerId, e.layers, layer)) |k| {
                    const local = @backingInt(shape) - store.polysOnLayer(layer).start;
                    @field(v, name) = @fromBackingInt(frame_ids[k].items[local]);
                } else if (std.mem.findScalar(LayerId, e.derived, layer) != null) {
                    @field(v, name) = try derivedKey(e, &store, shape);
                } else return error.FallBack;
                layers[side] = layer;
            }
        }
        e.found.appendAssumeCapacity(v);
        e.found_layers.appendAssumeCapacity(layers);
        e.found_markers.appendAssumeCapacity(marker);
    }
    assert(e.found_markers.items.len == e.found.items.len);
    return .{ .rows = .{ .start = first, .end = @intCast(e.found.items.len) }, .examined = runs.items[0].examined };
}

/// What checking `blocks` alone examines and how many findings it gives;
/// the findings are dropped (`check`, then truncated).
pub fn trial(e: *Eval, blocks: []const Block) Error!Trial {
    const found = try check(e, blocks);
    assert(found.rows.end == e.found.items.len);
    truncate(e, found.rows.start);
    assert(e.found_markers.items.len == e.found.items.len);
    return .{ .examined = found.examined, .found = found.rows.end - found.rows.start };
}

/// `rows`, the last rows of `Eval.found`, narrowed in place to those
/// `pred.keeps(violation, layers)` accepts, in order; returns their end,
/// which is the new length of `Eval.found`.
pub fn keep(e: *Eval, rows: Rows, pred: anytype) u32 {
    assert(rows.end == e.found.items.len);
    assert(rows.start <= rows.end);
    var kept: u32 = rows.start;
    for (rows.start..rows.end) |row| {
        if (!pred.keeps(e.found.items[row], e.found_layers.items[row])) continue;
        e.found.items[kept] = e.found.items[row];
        e.found_layers.items[kept] = e.found_layers.items[row];
        e.found_markers.items[kept] = e.found_markers.items[row];
        kept += 1;
    }
    truncate(e, kept);
    return kept;
}

// ---- private ----

/// The texts of the blocks' own cells (`cells.Eval.texts`), each placed as
/// its block.
fn textsOf(e: *const Eval, blocks: []const Block) Error!ingest.layout.PlacedSlice {
    var out: std.MultiArrayList(ingest.provenance.PlacedLabel) = .empty;
    for (blocks) |b| {
        const own = e.textsOf(b.cell);
        for (own.start..own.end) |row| {
            var t = e.texts.get(row);
            const at = b.place.apply(t.x, t.y) orelse return error.FallBack;
            if (!geom.inDomain(at[0]) or !geom.inDomain(at[1])) return error.FallBack;
            t.x = at[0];
            t.y = at[1];
            try out.append(e.arena, t);
        }
    }
    return out.slice();
}

/// Names `shape`, a ring of a derived layer of `store`, by its figure's
/// least vertex and its place after the figure's outer ring (derived
/// layers store each outer, then its holes): a row of `Eval.derived_keys`.
fn derivedKey(e: *Eval, store: *const geom.GeometryStore, shape: PolyId) Error!PolyId {
    const rows = store.polysOnLayer(store.polyLayer(shape));
    var outer: u32 = @backingInt(shape);
    assert(outer >= rows.start and outer < rows.end);
    while (true) {
        const ring = store.polyVerts(@fromBackingInt(outer));
        if (geom.ops.area2(ring.xs, ring.ys) > 0) break;
        // A hole follows its outer, which is on the same layer.
        assert(outer > rows.start);
        outer -= 1;
    }
    const ring = store.polyVerts(@fromBackingInt(outer));
    var least: [2]i64 = .{ ring.xs[0], ring.ys[0] };
    for (ring.xs, ring.ys) |x, y| {
        if (x < least[0] or (x == least[0] and y < least[1])) least = .{ x, y };
    }
    // Its holes follow it, up to the next outer or the layer's end.
    var next = outer + 1;
    while (next < rows.end) : (next += 1) {
        const hole = store.polyVerts(@fromBackingInt(next));
        if (geom.ops.area2(hole.xs, hole.ys) > 0) break;
    }
    assert(next > @backingInt(shape));
    try e.derived_keys.append(e.arena, .{ .x = least[0], .y = least[1], .ring = @backingInt(shape) - outer, .rings = next - outer });
    return @fromBackingInt(@as(u32, @intCast(e.derived_keys.items.len - 1)));
}

fn truncate(e: *Eval, len: u32) void {
    e.found.shrinkRetainingCapacity(len);
    e.found_layers.shrinkRetainingCapacity(len);
    e.found_markers.shrinkRetainingCapacity(len);
}

comptime {
    // A residue renames ids within one rule layer; the shape type is a row.
    assert(@sizeOf(PolyId) == 4);
}
