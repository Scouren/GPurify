//! Flat shape ids from the hierarchy, without the flat store. In: the
//! hierarchy, hierarchical LVS's working cells (which must be the
//! hierarchy's own, unexpanded) and an instance path. Out: each drawn
//! polygon's flat id at that instance.
//!
//! The flat store numbers drawn rings by layer, then the walk: a cell's
//! own rings on the layer in file order, then each placement's elements
//! row by row (hier_drc/root.zig states the same sum). So an instance has,
//! per layer its subtree holds, a base, the flat id of its first ring on
//! the layer: the root's is the layer's first id (`HierStore.firstId`);
//! a child element's is its parent's base, plus the parent's own rings on
//! the layer, plus every earlier placement's elements times its child's
//! flat count there, plus the element's index times its own child's.
//! A cell's own polygon on layer `L` (its store row among the layer's
//! first `own` rows, which hierarchical LVS pushes first and the store
//! keeps in order) is its base plus its index there. Derived and brought-in
//! polygons have none (null): the first are numbered by least vertex over
//! the whole layout, the second are a descendant's own.
//!
//! The bases of the instances on one path live on a stack (`frames`),
//! pushed on entering a child and popped on leaving. Each placement's
//! offsets per child layer are computed once per cell, on its first visit.
//!
//! Six questions:
//! 1. In/out: hierarchy, path → flat ids of drawn polygons.
//! 2. How many: per placement row one link per layer its child holds;
//!    a stack as deep as the hierarchy times its layers.
//! 3. How wide: ids and offsets `u32` (the hierarchy bounds the flat count
//!    by `u32`), sums checked in `u64`.
//! 4. Access: links by placement row; bases by frame and layer row.
//! 5. Lifetime: the ERC stage's scratch arena.
//! 6. Parallel: none; one walk at a time.
//!
//! Contents:
//! - `pub const PathIds = struct`, `pub const Error`, `PathIds.init(arena: Allocator, hs: *const HierStore, work: *const Work, derived_start: u16) Error!PathIds`,
//!   `PathIds.root(p: *PathIds, cell: CellId) Error!u32`, `PathIds.enter(p: *PathIds, frame: u32, cell: CellId, ref: u32, elem: u32) Error!u32`,
//!   `PathIds.leave(p: *PathIds, frame: u32) void`, `PathIds.ownId(p: *const PathIds, frame: u32, cell: CellId, store: *const GeometryStore, row: u32) ?u32`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const GeometryStore = geom.GeometryStore;
const hier = geom.hier;
const HierStore = hier.HierStore;
const CellId = hier.CellId;
const Work = @import("../hier_lvs/root.zig").Work;

/// `Expanded`: hierarchical LVS expanded a placement into its parent, so
/// its working cells are not the hierarchy's and no path sum names them.
/// `TooLarge`: an id past `u32`, which the hierarchy's own count forbids.
pub const Error = error{ Expanded, TooLarge } || Allocator.Error;

/// The walk's flat ids (module doc).
pub const PathIds = struct {
    arena: Allocator,
    hs: *const HierStore,
    derived_start: u16,
    /// Per placement row, where its links start; per cell, whether set.
    link_start: []u32,
    links: std.ArrayList(Link) = .empty,
    done: []bool,
    /// Bases of the instances on the current path, each frame as long as
    /// its cell's layer rows.
    frames: std.ArrayList(u32) = .empty,

    /// Ids over `hs`, or `Expanded` when `work` is not `hs` as drawn.
    pub fn init(arena: Allocator, hs: *const HierStore, work: *const Work, derived_start: u16) Error!PathIds {
        assert(work.cells.len == hs.cellCount());
        for (work.cells, 0..) |c, k| {
            const cell: CellId = @fromBackingInt(@as(u32, @intCast(k)));
            const rings = hs.rings(cell);
            const refs = hs.refs(cell);
            if (c.own_ring.items.len != rings.end - rings.start or c.refs.items.len != refs.end - refs.start) return error.Expanded;
            for (c.own_ring.items, c.own_place.items, rings.start..) |ring, place, want| {
                if (ring != want or !std.meta.eql(place, hier.Place.identity)) return error.Expanded;
            }
            for (c.refs.items, refs.start..) |r, row| {
                const same = r.child == hs.ref_child.items[row] and std.meta.eql(r.place, hs.refPlace(@intCast(row))) and
                    r.cols == hs.ref_cols.items[row] and r.rows == hs.ref_rows.items[row];
                if (!same) return error.Expanded;
            }
        }
        const link_start = try arena.alloc(u32, hs.ref_child.items.len);
        const done = try arena.alloc(bool, hs.cellCount());
        @memset(done, false);
        return .{ .arena = arena, .hs = hs, .derived_start = derived_start, .link_start = link_start, .done = done };
    }

    /// Pushes the root instance's frame and returns it.
    pub fn root(p: *PathIds, cell: CellId) Error!u32 {
        const hs = p.hs;
        assert(hs.roots.items.len == 1 and hs.roots.items[0] == cell);
        const frame: u32 = @intCast(p.frames.items.len);
        const rows = hs.layerRows(cell);
        for (rows.start..rows.end) |row| try p.frames.append(p.arena, hs.firstId(hs.layer_id.items[row]));
        return frame;
    }

    /// Pushes the frame of element `elem` of `cell`'s placement `ref`
    /// (its index among the cell's) under the instance at `frame`.
    pub fn enter(p: *PathIds, frame: u32, cell: CellId, ref: u32, elem: u32) Error!u32 {
        const hs = p.hs;
        const refs = hs.refs(cell);
        assert(ref < refs.end - refs.start);
        if (!p.done[@backingInt(cell)]) try p.linkCell(cell);
        const row = refs.start + ref;
        const child = hs.ref_child.items[row];
        const crows = hs.layerRows(child);
        const links = p.links.items[p.link_start[row]..][0 .. crows.end - crows.start];
        const out: u32 = @intCast(p.frames.items.len);
        for (links, crows.start..) |l, crow| {
            const id = @as(u64, p.frames.items[frame + l.parent_row]) + l.off + @as(u64, elem) * hs.layer_flat.items[crow];
            if (id > std.math.maxInt(u32)) return error.TooLarge;
            try p.frames.append(p.arena, @intCast(id));
        }
        return out;
    }

    /// Pops `frame` and every frame above it.
    pub fn leave(p: *PathIds, frame: u32) void {
        assert(frame <= p.frames.items.len);
        p.frames.shrinkRetainingCapacity(frame);
    }

    /// The flat id of `cell`'s store row `row` at the instance of `frame`,
    /// or null when the row is derived or brought in (module doc).
    pub fn ownId(p: *const PathIds, frame: u32, cell: CellId, store: *const GeometryStore, row: u32) ?u32 {
        const hs = p.hs;
        const layer = store.polyLayer(@fromBackingInt(row));
        if (@backingInt(layer) >= p.derived_start) return null;
        const lrow = hs.layerRow(cell, layer) orelse return null;
        const own = hs.layer_own.items[lrow];
        const on = store.polysOnLayer(layer);
        assert(row >= on.start and row < on.end);
        const k = row - on.start;
        if (k >= own.end - own.start) return null;
        return p.frames.items[frame + (lrow - hs.layerRows(cell).start)] + k;
    }

    /// Every placement of `cell`: per child layer row, its parent row and
    /// the offset of its first element there.
    fn linkCell(p: *PathIds, cell: CellId) Error!void {
        const hs = p.hs;
        const prows = hs.layerRows(cell);
        const running = try p.arena.alloc(u64, prows.end - prows.start);
        for (running, prows.start..) |*r, row| r.* = hs.layer_own.items[row].end - hs.layer_own.items[row].start;
        const refs = hs.refs(cell);
        for (refs.start..refs.end) |row| {
            p.link_start[row] = @intCast(p.links.items.len);
            const child = hs.ref_child.items[row];
            const count = @as(u64, hs.ref_cols.items[row]) * hs.ref_rows.items[row];
            const crows = hs.layerRows(child);
            for (crows.start..crows.end) |crow| {
                const prow = hs.layerRow(cell, hs.layer_id.items[crow]) orelse unreachable; // a parent's subtree holds its child's
                const at = prow - prows.start;
                if (running[at] > std.math.maxInt(u32)) return error.TooLarge;
                try p.links.append(p.arena, .{ .parent_row = at, .off = @intCast(running[at]) });
                running[at] += count * hs.layer_flat.items[crow];
            }
        }
        p.done[@backingInt(cell)] = true;
    }
};

/// One child layer row's link to its parent: the parent's layer row
/// (relative to the parent's first) and the offset of the placement's
/// first element there.
const Link = struct { parent_row: u32, off: u32 };
