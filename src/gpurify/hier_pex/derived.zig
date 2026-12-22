//! Which instance owns each polygon of a derived layer. In: the flat
//! store, one layer the hierarchy does not hold ring for ring (a boolean
//! of drawn layers, as every shipped deck's conductors are), the
//! instances and the box each master fills. Out: `Found`.
//!
//! A derived layer is computed flat, so no arithmetic says which cell a
//! polygon comes from. It need not be known: a master's extraction equals
//! the flat run's at every placement when the instances' polygons are the
//! same rings moved, whatever drew them. So ownership is found by shape. A
//! polygon inside the box of a master's representative is a *template*;
//! it is owned when the ring is there, moved, at every instance of the
//! master, and no polygon it takes is taken twice. Every other polygon (a
//! rail merged across cells, a shape one placement's surroundings change)
//! is the top's. Masters with small boxes take first, so a frame around
//! an array does not contest the array's cells.
//!
//! Six questions:
//! 1. In/out: one layer's rings and the instances → an owner per polygon;
//!    per instance its polygons in its master's template order.
//! 2. How many: polygons of one layer (10^7), templates as many as the
//!    representatives' boxes hold, slots at most one per polygon.
//! 3. How wide: `u32` (flat ids).
//! 4. Access: a polygon by box, binary search; an instance's by offset.
//! 5. Lifetime: one PEX stage, its scratch arena.
//! 6. Parallel: none; masters in a fixed order, so the result is one.
//!
//! Contents:
//! - `pub const Placed = struct { master, dx, dy, rep, rep_box }`
//! - `pub const Found = struct { base, owner, at, rows }`
//! - `pub fn foundInto(arena: Allocator, store: *const GeometryStore, layer: LayerId, placed: Placed, out: *Found) Allocator.Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Bbox = geom.Bbox;
const LayerId = geom.LayerId;
const PolyId = geom.PolyId;
const GeometryStore = geom.GeometryStore;

/// The instances: each one's master and translation, and each master's
/// representative with the box its subtree fills there (null: nothing).
pub const Placed = struct {
    master: []const u32,
    dx: []const i64,
    dy: []const i64,
    rep: []const u32,
    rep_box: []const ?Bbox,
};

/// One layer's ownership.
pub const Found = struct {
    /// The layer's first row in the store.
    base: u32 = 0,
    /// Per row of the layer: its instance, or `top`.
    owner: []u32 = &.{},
    /// Per instance its first entry in `rows`; one more at the end.
    at: []u32 = &.{},
    /// Each instance's store rows, in its master's template order.
    rows: []u32 = &.{},
};

const top: u32 = std.math.maxInt(u32);

/// The layer's rows by box, for `find`.
const ByBox = struct {
    store: *const GeometryStore,
    rows: []const u32,

    fn box(b: ByBox, at: usize) Bbox {
        return b.store.polyBbox(id(b.rows[at]));
    }

    /// The first position whose box is not below `want`.
    fn lower(b: ByBox, want: Bbox) usize {
        var lo: usize = 0;
        var hi: usize = b.rows.len;
        while (lo < hi) {
            const mid = (lo + hi) / 2;
            if (order(b.box(mid), want) == .lt) lo = mid + 1 else hi = mid;
        }
        return lo;
    }

    /// The row whose ring is `row`'s moved by (`dx`, `dy`), or null.
    fn find(b: ByBox, row: u32, dx: i64, dy: i64) ?u32 {
        const want = moved(b.store.polyBbox(id(row)), dx, dy) orelse return null;
        const ring = b.store.polyVerts(id(row));
        for (b.lower(want)..b.rows.len) |at| {
            if (order(b.box(at), want) != .eq) return null;
            const other = b.store.polyVerts(id(b.rows[at]));
            if (other.xs.len != ring.xs.len) continue;
            const same = for (ring.xs, ring.ys, other.xs, other.ys) |x, y, ox, oy| {
                if (ox - x != dx or oy - y != dy) break false;
            } else true;
            if (same) return b.rows[at];
        }
        return null;
    }
};

/// The owners of `layer`'s rows into `out` (module doc), in `arena`.
pub fn foundInto(arena: Allocator, store: *const GeometryStore, layer: LayerId, placed: Placed, out: *Found) Allocator.Error!void {
    assert(placed.dx.len == placed.master.len and placed.dy.len == placed.master.len);
    assert(placed.rep_box.len == placed.rep.len);
    const span = store.polysOnLayer(layer);
    const owner = try arena.alloc(u32, span.len());
    @memset(owner, top);
    const sorted = try arena.alloc(u32, span.len());
    for (sorted, span.start..) |*r, p| r.* = @intCast(p);
    std.mem.sort(u32, sorted, store, lessBox);
    const by: ByBox = .{ .store = store, .rows = sorted };
    // Per master its instances, and the rows its templates take: one row
    // per instance for each template, templates in box order.
    const masters = placed.rep.len;
    const members = try arena.alloc(std.ArrayList(u32), masters);
    const taken = try arena.alloc(std.ArrayList(u32), masters);
    @memset(members, .empty);
    @memset(taken, .empty);
    for (placed.master, 0..) |m, i| try members[m].append(arena, @intCast(i));
    for (try smallestFirst(arena, placed.rep_box)) |m| {
        const box = placed.rep_box[m] orelse continue;
        const lowest = std.math.minInt(geom.Dbu);
        for (by.lower(.{ .xlo = box.xlo, .ylo = lowest, .xhi = lowest, .yhi = lowest })..sorted.len) |at| {
            const b = by.box(at);
            if (b.xlo > box.xhi) break;
            if (box.contains(b)) try take(arena, by, placed, m, members[m].items, sorted[at], span.start, owner, &taken[m]);
        }
    }
    out.* = .{ .base = span.start, .owner = owner, .at = try arena.alloc(u32, placed.master.len + 1) };
    var total: u32 = 0;
    for (placed.master, out.at[0..placed.master.len]) |m, *at| {
        at.* = total;
        total += @intCast(taken[m].items.len / members[m].items.len);
    }
    out.at[placed.master.len] = total;
    assert(total <= span.len());
    out.rows = try arena.alloc(u32, total);
    for (members, taken) |ins, rows| for (rows.items, 0..) |row, k| {
        out.rows[out.at[ins.items[k % ins.items.len]] + k / ins.items.len] = row;
    };
}

// ---- private ----

/// Template `row` of master `m`: taken at every one of its instances
/// `ins`, or, when it is missing or already taken at one, at none.
fn take(arena: Allocator, by: ByBox, placed: Placed, m: u32, ins: []const u32, row: u32, base: u32, owner: []u32, taken: *std.ArrayList(u32)) Allocator.Error!void {
    const rep = placed.rep[m];
    const before = taken.items.len;
    try taken.ensureUnusedCapacity(arena, ins.len);
    for (ins) |i| {
        const there = by.find(row, placed.dx[i] - placed.dx[rep], placed.dy[i] - placed.dy[rep]);
        if (there == null or owner[there.? - base] != top) {
            for (taken.items[before..]) |r| owner[r - base] = top;
            taken.shrinkRetainingCapacity(before);
            return;
        }
        owner[there.? - base] = i;
        taken.appendAssumeCapacity(there.?);
    }
    assert(taken.items.len == before + ins.len);
}

/// The masters by box area ascending, then by number.
fn smallestFirst(arena: Allocator, boxes: []const ?Bbox) Allocator.Error![]const u32 {
    const out = try arena.alloc(u32, boxes.len);
    for (out, 0..) |*m, i| m.* = @intCast(i);
    std.mem.sort(u32, out, boxes, lessArea);
    assert(out.len == boxes.len);
    return out;
}

fn lessArea(boxes: []const ?Bbox, a: u32, b: u32) bool {
    const x: geom.DbuArea = if (boxes[a]) |box| box.area() else 0;
    const y: geom.DbuArea = if (boxes[b]) |box| box.area() else 0;
    return x < y or (x == y and a < b);
}

fn lessBox(store: *const GeometryStore, a: u32, b: u32) bool {
    const by = order(store.polyBbox(id(a)), store.polyBbox(id(b)));
    return by == .lt or (by == .eq and a < b);
}

fn order(a: Bbox, b: Bbox) std.math.Order {
    if (a.xlo != b.xlo) return std.math.order(a.xlo, b.xlo);
    if (a.ylo != b.ylo) return std.math.order(a.ylo, b.ylo);
    if (a.xhi != b.xhi) return std.math.order(a.xhi, b.xhi);
    return std.math.order(a.yhi, b.yhi);
}

fn moved(b: Bbox, dx: i64, dy: i64) ?Bbox {
    return .{
        .xlo = std.math.add(i64, b.xlo, dx) catch return null,
        .ylo = std.math.add(i64, b.ylo, dy) catch return null,
        .xhi = std.math.add(i64, b.xhi, dx) catch return null,
        .yhi = std.math.add(i64, b.yhi, dy) catch return null,
    };
}

fn id(row: u32) PolyId {
    return @fromBackingInt(row);
}

// ---- tests ----

test "a derived ring is an instance's when every instance of its master has it, the smaller master first" {
    // Oracle: the module doc's rule on a hand-drawn layer. Master 0 (box
    // 0..100 square) sits at x 0 and 200, master 1 (box 0..1000 x 0..100,
    // a frame around both) once. Squares: A at 10 and 210 (both
    // placements: owned), B at 50 beside the first alone (master 0 misses
    // it at 200; the frame holds it), C at 500 (the frame's), D past the
    // frame (the top's).
    const gpa = std.testing.allocator;
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var b: geom.GeometryStoreBuilder = .empty;
    defer b.deinit(gpa);
    const l0: LayerId = @fromBackingInt(0);
    for ([_]geom.Dbu{ 210, 50, 1500, 10, 500 }) |x| {
        _ = try b.push(gpa, l0, &.{ x, x + 5, x + 5, x }, &.{ 0, 0, 5, 5 });
    }
    var store: GeometryStore = .empty;
    defer store.deinit(gpa);
    var perm: std.ArrayList(u32) = .empty;
    defer perm.deinit(gpa);
    try b.finish(gpa, 1, &store, &perm);
    var f: Found = .{};
    try foundInto(arena, &store, l0, .{
        .master = &.{ 0, 0, 1 },
        .dx = &.{ 0, 200, 0 },
        .dy = &.{ 0, 0, 0 },
        .rep = &.{ 0, 2 },
        .rep_box = &.{ .{ .xlo = 0, .ylo = 0, .xhi = 100, .yhi = 100 }, .{ .xlo = 0, .ylo = 0, .xhi = 1000, .yhi = 100 } },
    }, &f);
    try std.testing.expectEqualSlices(u32, &.{ 1, 2, top, 0, 2 }, f.owner);
    try std.testing.expectEqualSlices(u32, &.{ 0, 1, 2, 4 }, f.at);
    try std.testing.expectEqualSlices(u32, &.{ 3, 0, 1, 4 }, f.rows);
}
