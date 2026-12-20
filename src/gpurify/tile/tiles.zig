//! One rule over the layout, tile by tile. In: the hierarchy, the rule
//! alone as a one-row set, the layers it reads (drawn, ascending), its
//! reach (`reach.reachOf`) and the tile edge. Out: its findings in flat
//! ids appended to `found`, and its run, or null when a tile's kernel did
//! not run (the caller runs the rule untiled, which decides what that
//! means for the whole layer).
//!
//! The plane is cut into square tiles on a grid anchored at the origin,
//! each tile's core half-open, `[i·S, (i+1)·S)` on both axes. A tile reads
//! from the hierarchy every ring on the rule's layers whose box touches
//! its core grown by the reach (`walk.gather`), and clusters them: rings
//! within the reach of each other, transitively (`regions.clusterInto`).
//! A cluster whose every ring's box lies inside the core is closed: any
//! ring within the reach of one of its rings touches the grown core, so
//! the tile holds it, and the cluster is the whole layout's. The tile runs
//! the kernel over its closed clusters together, in flat order, and moves
//! the findings to flat ids; a tiled kind's findings and `examined` sum
//! over groups farther apart than its reach (`reach` module doc), so the
//! sum over every closed cluster is the untiled run's. A ring whose
//! cluster is not closed is passed on by its home tile, the one whose core
//! holds its box's lower-left corner, so exactly once: a closed cluster's
//! rings are all at home in the tile that closed it.
//!
//! Passed-on rings are checked again on a grid of tiles twice as wide, and
//! so on; once a tile is as wide as the layout, every ring left is checked
//! in one last step, where every cluster is closed. Each cluster is checked
//! once, whole, at the first level whose tile holds it, so the report does
//! not depend on the tile edge. Tiles of one level run in parallel, each
//! into a slot of its own, merged in tile order.
//!
//! Memory: a worker holds one tile's rings at a time (its core and the
//! reach around it); the rings passed on (each with its vertices) are held
//! from one level to the next. A cluster crossing a seam is held until the
//! level whose tile holds it: a layer drawn as one connected figure within
//! the reach (a power grid under a spacing rule) is checked in the last
//! step, whole.
//!
//! Contents:
//! - `pub const Stats = struct`, `pub const target_rings`, `pub const max_axis_tiles`
//! - `pub fn tileEdge(size: ?Dbu, box: Bbox, rings: u64) Dbu`
//! - `pub fn evaluate(gpa: Allocator, device: Device, one: *const RuleSet, hs: *const HierStore, layers: []const LayerId, halo: Dbu, edge: Dbu, request: Request, found: *Violations, stats: *Stats) Error!?RuleRun`

const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Dbu = geom.Dbu;
const Bbox = geom.Bbox;
const Device = geom.Device;
const LayerId = geom.LayerId;
const PolyId = geom.PolyId;
const GeometryStore = geom.GeometryStore;
const GeometryStoreBuilder = geom.GeometryStoreBuilder;
const HierStore = geom.hier.HierStore;
const check = @import("check");
const report = check.report;
const Violations = report.Violations;
const RuleRun = report.RuleRun;
const RuleSet = check.drc.RuleSet;
const Request = check.drc.Request;
const regions = @import("../regions.zig");
const schedule = @import("../schedule.zig");
const walk = @import("walk.zig");

/// The DRC kernels' errors.
pub const Error = check.drc.scratch.Error;

/// What a tiled rule did, summed over its rules by the caller: tiles
/// read, levels, the most rings one tile held, the most rings passed on
/// from one level to the next.
pub const Stats = struct {
    tiles: u64 = 0,
    levels: u32 = 0,
    largest: u64 = 0,
    passed: u64 = 0,
};

/// The rings a default tile aims at.
pub const target_rings: u64 = 1 << 16;

/// The most tiles a level's grid has on one axis: a smaller edge is
/// raised to it, so a level holds at most `max_axis_tiles²` tiles.
pub const max_axis_tiles: i64 = 1024;

/// Tiles a level runs at once; their slots are merged, in tile order,
/// before the next batch starts.
const batch_tiles = 64;

/// The tiles of a level read from the hierarchy: core `[ix·edge,
/// (ix+1)·edge)` for `ix` in `x[0]..x[1]` inclusive, the same on y.
const Grid = struct { x: [2]i64 = .{ 0, 0 }, y: [2]i64 = .{ 0, 0 } };

const Level = struct {
    edge: Dbu,
    grid: Grid = .{},
    /// Read from the rings passed on, not the hierarchy.
    from_passed: bool = false,
    /// The last level: one tile, every cluster closes.
    last: bool = false,
};

/// One tile's result, filled by the worker that ran it.
const Slot = struct {
    result: Error!void = {},
    declined: bool = false,
    examined: u64 = 0,
    rings: u64 = 0,
    violations: Violations = .{},
    /// The rings this tile passes on, with their flat ids.
    passed: GeometryStore = .empty,
    passed_ids: []u32 = &.{},

    fn deinit(s: *Slot, gpa: Allocator) void {
        s.violations.deinit(gpa);
        s.passed.deinit(gpa);
        gpa.free(s.passed_ids);
    }
};

/// A tile's key and core.
const Tile = struct {
    ix: i64,
    iy: i64,

    /// Whether `b` lies inside the half-open core.
    fn holds(t: Tile, edge: Dbu, b: Bbox) bool {
        return b.xlo >= t.ix * edge and b.xhi < (t.ix + 1) * edge and b.ylo >= t.iy * edge and b.yhi < (t.iy + 1) * edge;
    }

    /// Whether the core holds `b`'s lower-left corner.
    fn home(t: Tile, edge: Dbu, b: Bbox) bool {
        return @divFloor(b.xlo, edge) == t.ix and @divFloor(b.ylo, edge) == t.iy;
    }

    /// The core's closed hull grown by `halo`.
    fn query(t: Tile, edge: Dbu, halo: Dbu) Bbox {
        return .{ .xlo = t.ix * edge - halo, .ylo = t.iy * edge - halo, .xhi = (t.ix + 1) * edge - 1 + halo, .yhi = (t.iy + 1) * edge - 1 + halo };
    }
};

/// A level's tiles: the grid's, by index, or a list, each with the passed
/// rings it holds (CSR over `members`).
const Tasks = struct {
    grid: ?Grid = null,
    tiles: []const Tile = &.{},
    starts: []const u32 = &.{},
    members: []const u32 = &.{},

    fn count(t: *const Tasks) usize {
        const g = t.grid orelse return t.tiles.len;
        return @intCast((g.x[1] - g.x[0] + 1) * (g.y[1] - g.y[0] + 1));
    }

    /// Tile `k`, row by row on a grid.
    fn at(t: *const Tasks, k: usize) Tile {
        const g = t.grid orelse return t.tiles[k];
        const nx: usize = @intCast(g.x[1] - g.x[0] + 1);
        return .{ .ix = g.x[0] + @as(i64, @intCast(k % nx)), .iy = g.y[0] + @as(i64, @intCast(k / nx)) };
    }
};

/// One rule's run: what every tile reads, and the rings passed on.
const Rule = struct {
    gpa: Allocator,
    one: *const RuleSet,
    hs: *const HierStore,
    layers: []const LayerId,
    halo: Dbu,
    request: Request,
    device: Device,
    passed: GeometryStore = .empty,
    passed_ids: []u32 = &.{},

    /// The kernel over an empty store: the untiled run of empty layers.
    fn whole(r: *Rule) Error!?RuleRun {
        var store: GeometryStore = .empty;
        defer store.deinit(r.gpa);
        var builder: GeometryStoreBuilder = .empty;
        var perm: std.ArrayList(u32) = .empty;
        defer perm.deinit(r.gpa);
        try builder.finish(r.gpa, r.hs.layer_count, &store, &perm);
        var v: Violations = .{};
        defer v.deinit(r.gpa);
        var runs: std.ArrayList(RuleRun) = .empty;
        defer runs.deinit(r.gpa);
        try check.drc.runWith(r.gpa, r.device, null, r.one, &store, null, r.request, &v, &runs);
        assert(v.len() == 0);
        return if (runs.items[0].outcome == .ran) runs.items[0] else null;
    }

    /// Runs `level`'s tiles in batches; their findings into `found`,
    /// their examined into `examined`, the rings they pass on into
    /// `passed`. False when a tile's kernel did not run.
    fn runLevel(r: *Rule, level: *const Level, found: *Violations, examined: *u64, stats: *Stats) Error!bool {
        const gpa = r.gpa;
        var tiles: std.ArrayList(Tile) = .empty;
        defer tiles.deinit(gpa);
        var starts: std.ArrayList(u32) = .empty;
        defer starts.deinit(gpa);
        var members: std.ArrayList(u32) = .empty;
        defer members.deinit(gpa);
        var tasks: Tasks = .{};
        if (level.last) {
            try tiles.append(gpa, .{ .ix = 0, .iy = 0 });
            try starts.appendSlice(gpa, &.{ 0, @intCast(r.passed_ids.len) });
            for (0..r.passed_ids.len) |i| try members.append(gpa, @intCast(i));
        } else if (level.from_passed) {
            try r.bucket(level.edge, &tiles, &starts, &members);
        } else tasks.grid = level.grid;
        tasks.tiles = tiles.items;
        tasks.starts = starts.items;
        tasks.members = members.items;
        // The rings passed on, in the order the tiles pass them.
        var next: GeometryStoreBuilder = .empty;
        defer next.deinit(gpa);
        var next_ids: std.ArrayList(u32) = .empty;
        defer next_ids.deinit(gpa);
        const total = tasks.count();
        var first: usize = 0;
        while (first < total) : (first += batch_tiles) {
            const slots = try gpa.alloc(Slot, @min(batch_tiles, total - first));
            @memset(slots, .{});
            defer {
                for (slots) |*s| s.deinit(gpa);
                gpa.free(slots);
            }
            var job: Job = .{ .r = r, .level = level, .tasks = &tasks, .first = first, .slots = slots };
            job.runOn(schedule.workers(r.device));
            for (slots) |*s| {
                try s.result;
                if (s.declined) return false;
            }
            for (slots) |*s| {
                try found.extend(gpa, &s.violations);
                examined.* += s.examined;
                stats.largest = @max(stats.largest, s.rings);
                for (s.passed_ids, 0..) |id, row| {
                    const ring = s.passed.polyVerts(@fromBackingInt(@as(u32, @intCast(row))));
                    _ = try next.push(gpa, s.passed.polyLayer(@fromBackingInt(@as(u32, @intCast(row)))), ring.xs, ring.ys);
                    try next_ids.append(gpa, id);
                }
            }
        }
        stats.tiles += total;
        try r.setPassed(&next, next_ids.items);
        stats.passed = @max(stats.passed, r.passed_ids.len);
        return true;
    }

    /// The passed rings dealt to the tiles of edge `e` whose grown core
    /// they touch: tiles ascending by (y, x), each tile's rings ascending.
    fn bucket(r: *Rule, e: Dbu, tiles: *std.ArrayList(Tile), starts: *std.ArrayList(u32), members: *std.ArrayList(u32)) Allocator.Error!void {
        const gpa = r.gpa;
        const Entry = struct { iy: i64, ix: i64, ring: u32 };
        var entries: std.ArrayList(Entry) = .empty;
        defer entries.deinit(gpa);
        for (0..r.passed_ids.len) |i| {
            const b = r.passed.polyBbox(@fromBackingInt(@as(u32, @intCast(i))));
            const x = [2]i64{ @divFloor(b.xlo - r.halo, e), @divFloor(b.xhi + r.halo, e) };
            const y = [2]i64{ @divFloor(b.ylo - r.halo, e), @divFloor(b.yhi + r.halo, e) };
            assert(x[0] <= x[1] and y[0] <= y[1]);
            var iy = y[0];
            while (iy <= y[1]) : (iy += 1) {
                var ix = x[0];
                while (ix <= x[1]) : (ix += 1) try entries.append(gpa, .{ .iy = iy, .ix = ix, .ring = @intCast(i) });
            }
        }
        std.mem.sort(Entry, entries.items, {}, struct {
            fn less(_: void, a: Entry, b: Entry) bool {
                if (a.iy != b.iy) return a.iy < b.iy;
                if (a.ix != b.ix) return a.ix < b.ix;
                return a.ring < b.ring;
            }
        }.less);
        for (entries.items, 0..) |en, k| {
            const fresh = k == 0 or entries.items[k - 1].iy != en.iy or entries.items[k - 1].ix != en.ix;
            if (fresh) {
                try tiles.append(gpa, .{ .ix = en.ix, .iy = en.iy });
                try starts.append(gpa, @intCast(members.items.len));
            }
            try members.append(gpa, en.ring);
        }
        try starts.append(gpa, @intCast(members.items.len));
        assert(starts.items.len == tiles.items.len + 1);
    }

    /// `acc`'s rings (arrival order, flat ids `ids`) ascending by flat id
    /// as the next level's `passed`.
    fn setPassed(r: *Rule, acc: *const GeometryStoreBuilder, ids: []const u32) Allocator.Error!void {
        const gpa = r.gpa;
        assert(acc.poly_layer.items.len == ids.len);
        const order = try gpa.alloc(u32, ids.len);
        defer gpa.free(order);
        for (order, 0..) |*o, k| o.* = @intCast(k);
        std.mem.sort(u32, order, ids, struct {
            fn less(by: []const u32, a: u32, b: u32) bool {
                return by[a] < by[b];
            }
        }.less);
        var builder: GeometryStoreBuilder = .empty;
        defer builder.deinit(gpa);
        const sorted = try gpa.alloc(u32, ids.len);
        errdefer gpa.free(sorted);
        for (order, sorted, 0..) |o, *id, k| {
            // Each ring is passed on once: by its home tile.
            if (k > 0) assert(ids[order[k - 1]] < ids[o]);
            const start = acc.poly_vert_start.items[o];
            const len = acc.poly_vert_len.items[o];
            _ = try builder.push(gpa, acc.poly_layer.items[o], acc.verts_x.items[start..][0..len], acc.verts_y.items[start..][0..len]);
            id.* = ids[o];
        }
        var perm: std.ArrayList(u32) = .empty;
        defer perm.deinit(gpa);
        var store: GeometryStore = .empty;
        errdefer store.deinit(gpa);
        try builder.finish(gpa, r.hs.layer_count, &store, &perm);
        // Ascending flat id is ascending layer: nothing moved.
        for (perm.items, 0..) |p, k| assert(p == k);
        r.passed.deinit(gpa);
        gpa.free(r.passed_ids);
        r.passed = store;
        r.passed_ids = sorted;
    }
};

/// One batch of a level's tiles, taken by workers one at a time.
const Job = struct {
    r: *Rule,
    level: *const Level,
    tasks: *const Tasks,
    /// The batch's first task; slot `k` is task `first + k`.
    first: usize,
    slots: []Slot,
    next: std.atomic.Value(usize) = .init(0),

    /// `w` workers, this thread one of them; a thread that cannot be
    /// spawned leaves its tiles to the others.
    fn runOn(job: *Job, w: u16) void {
        assert(w >= 1 and w <= schedule.max_workers);
        var pool: [schedule.max_workers]std.Thread = undefined;
        var spawned: usize = 0;
        if (!builtin.single_threaded) for (pool[0 .. w - 1]) |*th| {
            th.* = std.Thread.spawn(.{}, work, .{ job, w }) catch break;
            spawned += 1;
        };
        work(job, w);
        for (pool[0..spawned]) |th| th.join();
    }

    fn work(job: *Job, w: u16) void {
        var arena_state: std.heap.ArenaAllocator = .init(job.r.gpa);
        defer arena_state.deinit();
        var kernels = job.r.device;
        kernels.threads = @max(1, kernels.threads / w);
        for (0..job.slots.len) |_| {
            const k = job.next.fetchAdd(1, .monotonic);
            if (k >= job.slots.len) break;
            job.slots[k].result = job.tile(arena_state.allocator(), kernels, k);
            _ = arena_state.reset(.retain_capacity);
        }
    }

    /// Slot `k`'s tile: its rings read, its closed clusters checked, the
    /// rest at home here passed on.
    fn tile(job: *Job, arena: Allocator, kernels: Device, k: usize) Error!void {
        const r = job.r;
        const level = job.level;
        const slot = &job.slots[k];
        const task = job.first + k;
        const tl = job.tasks.at(task);
        var store: GeometryStore = .empty;
        var ids: std.ArrayList(u32) = .empty;
        if (level.from_passed) {
            const rows = job.tasks.members[job.tasks.starts[task]..job.tasks.starts[task + 1]];
            const kept = try arena.alloc(PolyId, rows.len);
            for (rows, kept) |row, *p| p.* = @fromBackingInt(row);
            try regions.subStore(arena, &r.passed, kept, &store);
            for (rows) |row| try ids.append(arena, r.passed_ids[row]);
        } else {
            var builder: GeometryStoreBuilder = .empty;
            walk.gather(arena, r.hs, r.layers, tl.query(level.edge, r.halo), &builder, &ids) catch |err| switch (err) {
                error.FallBack => {
                    slot.declined = true;
                    return;
                },
                error.OutOfMemory => return error.OutOfMemory,
            };
            var perm: std.ArrayList(u32) = .empty;
            try builder.finish(arena, r.hs.layer_count, &store, &perm);
            for (perm.items, 0..) |p, i| assert(p == i);
        }
        const n = store.polyCount();
        slot.rings = n;
        assert(ids.items.len == n);
        if (n == 0) return;
        const parent = try arena.alloc(u32, n);
        try regions.clusterInto(arena, &store, r.layers, r.halo, parent);
        // A cluster is open when a ring of it leaves the core.
        const open = try arena.alloc(bool, n);
        @memset(open, false);
        if (!level.last) for (0..n) |i| {
            if (!tl.holds(level.edge, store.polyBbox(@fromBackingInt(@as(u32, @intCast(i)))))) open[parent[i]] = true;
        };
        var closed: std.ArrayList(PolyId) = .empty;
        var closed_flat: std.ArrayList(PolyId) = .empty;
        var passing: std.ArrayList(PolyId) = .empty;
        for (0..n) |i| {
            const row: PolyId = @fromBackingInt(@as(u32, @intCast(i)));
            if (!open[parent[i]]) {
                try closed.append(arena, row);
                try closed_flat.append(arena, @fromBackingInt(ids.items[i]));
            } else if (tl.home(level.edge, store.polyBbox(row))) try passing.append(arena, row);
        }
        if (closed.items.len != 0) try job.checkClosed(arena, kernels, &store, closed.items, closed_flat.items, slot);
        if (passing.items.len == 0 or slot.declined) return;
        try regions.subStore(r.gpa, &store, passing.items, &slot.passed);
        slot.passed_ids = try r.gpa.alloc(u32, passing.items.len);
        for (passing.items, slot.passed_ids) |row, *id| id.* = ids.items[@backingInt(row)];
    }

    /// The kernel over `rows` of `store`, its findings in flat ids
    /// (`flat`) into `slot`; `declined` when it did not run.
    fn checkClosed(job: *Job, arena: Allocator, kernels: Device, store: *const GeometryStore, rows: []const PolyId, flat: []const PolyId, slot: *Slot) Error!void {
        const r = job.r;
        assert(rows.len == flat.len and rows.len != 0);
        var closed: GeometryStore = .empty;
        try regions.subStore(arena, store, rows, &closed);
        var runs: std.ArrayList(RuleRun) = .empty;
        defer runs.deinit(r.gpa);
        try check.drc.runWith(r.gpa, kernels, null, r.one, &closed, null, r.request, &slot.violations, &runs);
        assert(runs.items.len == 1);
        if (runs.items[0].outcome != .ran) {
            slot.declined = true;
            return;
        }
        regions.toFlat(&slot.violations, flat);
        slot.examined = runs.items[0].examined;
    }
};

/// The tile edge for a layout box `box` holding `rings`: `size` when
/// given, else the edge of a square of the box's area shared out at
/// `target_rings` a tile; at least 1 and at least the box's longer side
/// over `max_axis_tiles`.
pub fn tileEdge(size: ?Dbu, box: Bbox, rings: u64) Dbu {
    assert(!box.isEmpty());
    const w: i64 = box.xhi - box.xlo + 1;
    const h: i64 = box.yhi - box.ylo + 1;
    const floor_edge = @divFloor(@max(w, h) + max_axis_tiles - 1, max_axis_tiles);
    const wanted: Dbu = size orelse blk: {
        const tiles: f64 = @floatFromInt(@max(1, (rings + target_rings - 1) / target_rings));
        const area = @as(f64, @floatFromInt(w)) * @as(f64, @floatFromInt(h));
        break :blk @intFromFloat(@ceil(@sqrt(area / tiles)));
    };
    const edge = @max(wanted, floor_edge, 1);
    assert(edge >= 1);
    return edge;
}

/// The rule `one` holds over `hs`, tiled (module doc), its findings
/// appended to `found`; null, `found` unchanged, when a tile's kernel did
/// not run or a placed coordinate left the domain. Asserts `layers`
/// ascending and `halo`, `edge` in range.
pub fn evaluate(gpa: Allocator, device: Device, one: *const RuleSet, hs: *const HierStore, layers: []const LayerId, halo: Dbu, edge: Dbu, request: Request, found: *Violations, stats: *Stats) Error!?RuleRun {
    assert(one.len() == 1);
    assert(halo >= 0 and edge >= 1);
    const before = found.len();
    errdefer found.truncate(before);
    var r: Rule = .{ .gpa = gpa, .one = one, .hs = hs, .layers = layers, .halo = halo, .request = request, .device = device };
    defer r.passed.deinit(gpa);
    defer gpa.free(r.passed_ids);
    const box = walk.extent(hs, layers);
    // Nothing on the layers: the kernel over an empty store, as untiled.
    if (box.isEmpty()) return r.whole();
    const span = @max(box.xhi - box.xlo, box.yhi - box.ylo);
    var level: Level = .{ .edge = edge, .grid = gridOf(box, edge) };
    var examined: u64 = 0;
    // The edge doubles each level and the last is one tile: at most one
    // level per bit of the domain, and one more.
    for (0..64) |_| {
        stats.levels += 1;
        if (!try r.runLevel(&level, found, &examined, stats)) {
            found.truncate(before);
            return null;
        }
        if (r.passed_ids.len == 0) break;
        assert(!level.last);
        level = if (level.edge > span) .{ .edge = level.edge, .from_passed = true, .last = true } else .{ .edge = level.edge * 2, .from_passed = true };
    } else unreachable;
    assert(r.passed_ids.len == 0);
    var runs: std.ArrayList(RuleRun) = .empty;
    defer runs.deinit(gpa);
    try report.recordRun(gpa, &runs, found, before, one.id.items[0], .ran, examined);
    return runs.items[0];
}

// ---- private ----

/// The grid of `edge`-wide tiles covering `box`.
fn gridOf(box: Bbox, edge: Dbu) Grid {
    assert(edge >= 1 and !box.isEmpty());
    return .{ .x = .{ @divFloor(box.xlo, edge), @divFloor(box.xhi, edge) }, .y = .{ @divFloor(box.ylo, edge), @divFloor(box.yhi, edge) } };
}
