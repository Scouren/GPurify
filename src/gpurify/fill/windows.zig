//! A fill line's density windows and the target each window is filled to.
//! In: the deck's `density` and `global_density` rules on the line's
//! density layer, the layer's shapes, and the line's targets. Out: one
//! `Windows` per rule, its windows' covered area and their targets, and
//! the die the rules share.
//!
//! A window's target is the most of: the rule's minimum (none for a
//! maximum rule); `cover_density`; with `density_balance g`, each window
//! `v`'s level less `g` per step of Manhattan distance between the windows
//! (so two windows next to each other end within `g` of each other once
//! both reach their targets); with `density_cmp c`, the rule's highest
//! level less `c` (so the range of its windows, the planarity proxy, ends
//! within `c`). A window's level is its density before fill or its own
//! minimum and cover target, whichever is higher. Fill only adds, so a
//! window denser than its neighbours sets their targets and is never
//! lowered; a maximum caps every target, since fill never passes one.
//!
//! Contents:
//! - `pub const Windows = struct`, `Windows.wants`, `Windows.short`, `Windows.windowOf`, `Windows.levelsInto`, `Windows.allows`, `Windows.densest`, `Windows.add`, `Windows.remove`, `Windows.fraction`
//! - `pub const Targets = struct { cover, balance, cmp }`
//! - `pub fn rulesInto(scratch: Allocator, loaded: *const Loaded, density: LayerId, covered: []const Bbox, out: *std.ArrayList(Windows)) Allocator.Error!Bbox`
//! - `pub fn targetsInto(w: *Windows, scratch: Allocator, t: Targets) Allocator.Error!void`
//! - `pub fn balanceInto(level: []const f64, cols: usize, gap: f64, out: []f64) void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Bbox = geom.Bbox;
const LayerId = geom.LayerId;
const GeometryStore = geom.GeometryStore;
const check = @import("check");
const Axis = check.drc.density.Axis;
const LimitSense = check.report.LimitSense;
const Loaded = @import("../load.zig").Loaded;

/// One density rule's windows over a die, `x` by `y` of them as the check
/// sweeps them (a whole-die rule is one window, the die), each window's covered area, the rule's limit and each
/// window's target (`targetsInto`).
pub const Windows = struct {
    x: Axis,
    y: Axis,
    /// A window's area, the part a swept one hangs past the die included and
    /// empty (as `density` measures it).
    whole: f64,
    limit: f64,
    sense: LimitSense,
    covered: []i128,
    /// The fraction each window is filled to; `targetsInto` sets it.
    target: []f64 = &.{},

    /// Whether a window `b` overlaps is below its target.
    pub fn wants(w: *const Windows, b: Bbox) bool {
        assert(w.target.len == w.covered.len);
        const u = w.under(b);
        var iy = u[0][0];
        while (iy < u[0][1]) : (iy += 1) {
            var ix = u[1][0];
            while (ix < u[1][1]) : (ix += 1) {
                const s = w.slot(ix, iy);
                if (w.short(s)) return true;
            }
        }
        return false;
    }

    /// Whether window `s` (an index of `covered`) is below its target.
    pub fn short(w: *const Windows, s: usize) bool {
        return w.fraction(w.covered[s]) < w.target[s];
    }

    /// Window `s`'s box, which may hang past the die.
    pub fn windowOf(w: *const Windows, s: usize) Bbox {
        return w.window(@intCast(s % w.x.n), @intCast(s / w.x.n));
    }

    /// The density of each window `b` overlaps, no more than its target,
    /// appended to `out`.
    pub fn levelsInto(w: *const Windows, gpa: Allocator, b: Bbox, out: *std.ArrayList(f64)) Allocator.Error!void {
        const u = w.under(b);
        var iy = u[0][0];
        while (iy < u[0][1]) : (iy += 1) {
            var ix = u[1][0];
            while (ix < u[1][1]) : (ix += 1) {
                const s = w.slot(ix, iy);
                try out.append(gpa, @min(w.fraction(w.covered[s]), w.target[s]));
            }
        }
    }

    /// Whether adding `b` keeps every window it overlaps within this maximum.
    pub fn allows(w: *const Windows, b: Bbox) bool {
        if (w.sense == .minimum) return true;
        const u = w.under(b);
        var iy = u[0][0];
        while (iy < u[0][1]) : (iy += 1) {
            var ix = u[1][0];
            while (ix < u[1][1]) : (ix += 1) if (w.fraction(w.covered[w.slot(ix, iy)] + overlap(b, w.window(ix, iy))) > w.limit) return false;
        }
        return true;
    }

    /// The densest window `b` overlaps, 0 when it overlaps none.
    pub fn densest(w: *const Windows, b: Bbox) f64 {
        var most: i128 = 0;
        const u = w.under(b);
        var iy = u[0][0];
        while (iy < u[0][1]) : (iy += 1) {
            var ix = u[1][0];
            while (ix < u[1][1]) : (ix += 1) most = @max(most, w.covered[w.slot(ix, iy)]);
        }
        return w.fraction(most);
    }

    pub fn add(w: *Windows, b: Bbox) void {
        w.put(b, 1);
    }

    /// Takes back an `add` of `b`.
    pub fn remove(w: *Windows, b: Bbox) void {
        w.put(b, -1);
    }

    /// As `density` computes it, so a fraction this calls legal the rule does.
    pub fn fraction(w: *const Windows, covered: i128) f64 {
        return @as(f64, @floatFromInt(covered)) / w.whole;
    }

    // ---- private ----

    fn put(w: *Windows, b: Bbox, sign: i2) void {
        const u = w.under(b);
        var iy = u[0][0];
        while (iy < u[0][1]) : (iy += 1) {
            var ix = u[1][0];
            while (ix < u[1][1]) : (ix += 1) w.covered[w.slot(ix, iy)] += sign * overlap(b, w.window(ix, iy));
        }
    }

    /// The windows `b` overlaps with positive area: rows, then columns.
    fn under(w: *const Windows, b: Bbox) [2][2]u32 {
        return .{ w.y.hit(b.ylo, b.yhi), w.x.hit(b.xlo, b.xhi) };
    }

    fn window(w: *const Windows, ix: u32, iy: u32) Bbox {
        const x = w.x.at(ix);
        const y = w.y.at(iy);
        return .{ .xlo = x, .ylo = y, .xhi = x + w.x.side, .yhi = y + w.y.side };
    }

    fn slot(w: *const Windows, ix: u32, iy: u32) usize {
        return @as(usize, iy) * w.x.n + ix;
    }
};

/// A `fill` line's density targets (`FillSpec`): null states none.
pub const Targets = struct { cover: ?f64 = null, balance: ?f64 = null, cmp: ?f64 = null };

/// A rule's window sweep.
const Sweep = struct { side: i64, step: i64, edge: check.drc.rows.WindowEdge };

/// Every density rule on `density`, its windows over its own die and
/// their area of `covered`, into `out`; the die all of them share (the
/// intersection of their dies), empty when none has one.
pub fn rulesInto(scratch: Allocator, loaded: *const Loaded, density: LayerId, covered: []const Bbox, out: *std.ArrayList(Windows)) Allocator.Error!Bbox {
    const store = &loaded.store;
    const deck = &loaded.deck;
    const drawn: usize = if (deck.drc.first_derived) |l| @backingInt(l) else store.layerCount();
    const drawn_extent = extentOf(store, 0, drawn);
    var die = Bbox.empty;
    for (deck.drc.order.items) |slot| {
        const boundary: ?LayerId, const swept: ?Sweep, const limit: f64, const sense: LimitSense = switch (slot.kind) {
            .density => blk: {
                const r = deck.drc.table(.density).get(slot.row);
                if (r.layer != density) continue;
                break :blk .{ r.boundary, .{ .side = r.window, .step = r.step, .edge = r.edge }, r.limit, r.sense };
            },
            .global_density => blk: {
                const r = deck.drc.table(.global_density).get(slot.row);
                if (r.layer != density) continue;
                break :blk .{ r.boundary, null, r.limit, r.sense };
            },
            else => continue,
        };
        const own = if (boundary) |b| extentOf(store, @backingInt(b), @backingInt(b) + 1) else drawn_extent;
        if (own.isEmpty()) continue;
        die = if (die.isEmpty()) own else (die.intersection(own) orelse Bbox.empty);
        const x = try axisOf(swept, own.xlo, own.xhi);
        const y = try axisOf(swept, own.ylo, own.yhi);
        var windows: Windows = .{ .x = x, .y = y, .whole = @floatFromInt(@as(i128, x.side) * y.side), .limit = limit, .sense = sense, .covered = &.{} };
        windows.covered = try scratch.alloc(i128, @as(usize, x.n) * y.n);
        @memset(windows.covered, 0);
        for (covered) |r| if (r.intersection(own)) |inside| windows.add(inside);
        try out.append(scratch, windows);
    }
    return die;
}

/// Each window's target from its rule, its coverage now and `t` (module
/// doc), into `w.target` (in `scratch`).
pub fn targetsInto(w: *Windows, scratch: Allocator, t: Targets) Allocator.Error!void {
    const n = w.covered.len;
    assert(n == @as(usize, w.x.n) * w.y.n);
    w.target = try scratch.alloc(f64, n);
    if (n == 0) return; // a die no window fits inside
    const level = try scratch.alloc(f64, n);
    const own: f64 = if (w.sense == .minimum) w.limit else 0;
    for (w.target, level, w.covered) |*target, *l, c| {
        target.* = @max(own, t.cover orelse 0);
        l.* = @max(w.fraction(c), target.*);
    }
    if (t.balance) |g| {
        const spread = try scratch.alloc(f64, n);
        balanceInto(level, w.x.n, g, spread);
        for (w.target, spread) |*target, s| target.* = @max(target.*, s);
    }
    if (t.cmp) |c| {
        const top = std.mem.max(f64, level);
        for (w.target) |*target| target.* = @max(target.*, top - c);
    }
    assert(w.target.len == n);
}

/// `out[s]` is the most over every window `v` of `level[v]` less `gap`
/// per step of Manhattan distance from `s` to `v`, on a grid `cols` wide:
/// the max-plus distance transform, one pass each way along the rows, then
/// along the columns (the L1 distance is separable).
pub fn balanceInto(level: []const f64, cols: usize, gap: f64, out: []f64) void {
    assert(level.len == out.len and cols > 0);
    assert(level.len % cols == 0 and gap > 0);
    @memcpy(out, level);
    const rows = level.len / cols;
    for (0..rows) |r| {
        const row = out[r * cols ..][0..cols];
        for (1..cols) |i| row[i] = @max(row[i], row[i - 1] - gap);
        var i = cols - 1;
        while (i > 0) : (i -= 1) row[i - 1] = @max(row[i - 1], row[i] - gap);
    }
    for (0..cols) |c| {
        for (1..rows) |r| out[r * cols + c] = @max(out[r * cols + c], out[(r - 1) * cols + c] - gap);
        var r = rows - 1;
        while (r > 0) : (r -= 1) out[(r - 1) * cols + c] = @max(out[(r - 1) * cols + c], out[r * cols + c] - gap);
    }
}

// ---- private ----

/// The one window `lo..hi`.
fn whole(lo: i64, hi: i64) Axis {
    return .{ .lo = lo, .last = lo, .side = hi - lo, .stride = @max(hi - lo, 1), .n = 1 };
}

fn axisOf(swept: ?Sweep, lo: i64, hi: i64) Allocator.Error!Axis {
    const s = swept orelse return whole(lo, hi);
    // More windows than `u32` are more than memory holds.
    return Axis.over(lo, hi, s.side, s.step, s.edge) orelse error.OutOfMemory;
}

fn overlap(a: Bbox, b: Bbox) i128 {
    const w = @max(@min(a.xhi, b.xhi) - @max(a.xlo, b.xlo), 0);
    const h = @max(@min(a.yhi, b.yhi) - @max(a.ylo, b.ylo), 0);
    return @as(i128, w) * h;
}

fn extentOf(store: *const GeometryStore, first: usize, end: usize) Bbox {
    var out = Bbox.empty;
    for (first..end) |l| for (store.layerBboxes(@fromBackingInt(@as(u16, @intCast(l))))) |b| {
        out = out.merge(b);
    };
    return out;
}

// ---- tests ----

test "the balance spread is the most of every level less the gap per step" {
    // Oracle: brute force. For random grids, every cell's value is the
    // maximum over all cells of `level - gap·(|dx| + |dy|)`, taken pair by
    // pair, against the separable passes.
    var prng: std.Random.DefaultPrng = .init(0xF1_11);
    const r = prng.random();
    for (0..50) |_| {
        const cols = r.intRangeAtMost(usize, 1, 7);
        const rows = r.intRangeAtMost(usize, 1, 7);
        var level: [49]f64 = undefined;
        var got: [49]f64 = undefined;
        const n = cols * rows;
        for (level[0..n]) |*l| l.* = @as(f64, @floatFromInt(r.intRangeAtMost(u32, 0, 100))) / 100.0;
        const gap: f64 = @as(f64, @floatFromInt(r.intRangeAtMost(u32, 1, 30))) / 100.0;
        balanceInto(level[0..n], cols, gap, got[0..n]);
        for (0..n) |s| {
            var want: f64 = -std.math.inf(f64);
            for (0..n) |v| {
                const dx = @abs(@as(i64, @intCast(s % cols)) - @as(i64, @intCast(v % cols)));
                const dy = @abs(@as(i64, @intCast(s / cols)) - @as(i64, @intCast(v / cols)));
                want = @max(want, level[v] - gap * @as(f64, @floatFromInt(dx + dy)));
            }
            try std.testing.expectApproxEqAbs(want, got[s], 1e-12);
        }
    }
}
