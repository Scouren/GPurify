//! Interlayer coupling: the plates two layers face each other with. In:
//! every region's rectangles and trapezoids (`RectStore`) and the stack.
//! Out, into `Shares`: per pair of regions on two layers `ε₀εr·A/d`, `A`
//! the area where nothing else conducts between them, and per region the
//! plate capacitance to ground it loses over the area it stands above
//! another conductor.
//!
//! Metal between two plates takes the field: a plate covered whole by the
//! layers between couples nothing past them. So `A` is measured on the
//! plan view, where at every point the layers present are stacked by
//! height and only neighbours in that stack face each other. A layer
//! hides what is under it from what is above when any of its thickness is
//! in the gap; a layer the pattern tables price hides too and is not
//! priced here. The metal between hides by its drawn shape: field that
//! passes a narrow wire on both sides is not counted (docs, PEX-003).
//!
//! Inside a recognised capacitor its two plates' area is the device's, not
//! theirs (capacitors.zig): each of its pieces is swept once more, as a
//! window, and what its plates face there is taken off again.
//!
//! The plan view is halved until few rectangles share a window, and swept
//! there, so the time grows with the rectangles and the area drawn, not
//! with the pairs above one another. Every abscissa is a multiple of ½ and
//! every area of 1/8, exact in `f64`, so the sums do not depend on how
//! the plane was cut.
//!
//! Contents:
//! - `pub fn overlapsInto(gpa: Allocator, rects: *const RectStore, problem: Problem, shares: *Shares) Allocator.Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Bbox = geom.Bbox;
const Dbu = geom.Dbu;
const PolyId = geom.PolyId;
const stack_mod = @import("stack.zig");
const RectStore = @import("rects.zig").RectStore;
const Trap = @import("trapezoid.zig").Trap;
const closed_form = @import("closed_form.zig");
const levels_mod = @import("levels.zig");
const Level = levels_mod.Level;
const Shares = @import("shares.zig").Shares;
const Problem = @import("analytical.zig").Problem;

/// Rectangles a window is swept at (a rounded tuning constant), or twice
/// the levels where that is more: a window can hold one covering it whole
/// on every level, and halving it would not thin those.
const window_rects: usize = 32;

/// A pair of regions, the lower one first, with a row of each and the area
/// they face over, square database units.
const Facing = struct { regions: [2]u32, rows: [2]u32, area: f64 };

/// One rectangle in a window's sweep: its row, its level and its sides.
const Shape = struct { row: u32, level: u16, t: Trap, sloped: bool };

/// An interval end in one slab: `y`, the shape, and whether it opens.
const End = struct {
    y: f64,
    shape: u32,
    opens: bool,

    fn less(_: void, a: End, b: End) bool {
        return a.y < b.y;
    }
};

/// The plan view's sweep: the levels, the windows still to cut, what one
/// window needs, and the area found per pair of regions.
const Sweep = struct {
    gpa: Allocator,
    rects: *const RectStore,
    levels: std.ArrayList(Level) = .empty,
    /// Per layer, its index in `levels`.
    level_of: std.ArrayList(u16) = .empty,
    /// The rows of every window on the path down, each window's a run.
    stack: std.ArrayList(u32) = .empty,
    found: std.AutoHashMapUnmanaged([2]u32, Facing) = .empty,
    // One window's lists, reused.
    shapes: std.ArrayList(Shape) = .empty,
    cuts: std.ArrayList(f64) = .empty,
    ends: std.ArrayList(End) = .empty,
    /// Per level, the shape at the sweep's height, `none` where there is none.
    on: std.ArrayList(u32) = .empty,
    /// Per two shapes of the window, the area they face over, and the pairs
    /// it is positive for.
    area: std.ArrayList(f64) = .empty,
    touched: std.ArrayList([2]u32) = .empty,
    /// Per region, the area it stands above another conductor.
    hidden: std.ArrayList(f64) = .empty,
    /// Per level, whether the shape on it stands above one now.
    above: std.ArrayList(bool) = .empty,
    /// The capacitor piece in hand, and its trapezoid: the sweep is inside
    /// it, and takes away what its plates face. Null: it adds.
    inside: ?struct { piece: u32, t: Trap } = null,

    const none = std.math.maxInt(u32);
    /// Halvings: 2 axes of at most 2^42 units.
    const max_depth = 90;

    fn deinit(s: *Sweep) void {
        inline for (.{ "levels", "level_of", "stack", "found", "shapes", "cuts", "ends", "on", "area", "touched", "hidden", "above" }) |f| @field(s, f).deinit(s.gpa);
    }

    /// Lists the levels and every row on one, and returns the window that
    /// holds them; null when there is nothing to face.
    fn start(s: *Sweep, problem: Problem) Allocator.Error!?Bbox {
        const store = &s.rects.store;
        try levels_mod.levelsInto(s.gpa, s.rects, problem, &s.levels);
        if (s.levels.items.len < 2) return null;
        try s.level_of.resize(s.gpa, store.layerCount());
        var window = Bbox.empty;
        for (s.levels.items, 0..) |level, i| {
            s.level_of.items[@backingInt(level.layer)] = @intCast(i);
            const rows = store.polysOnLayer(level.layer);
            for (rows.start..rows.end) |row| {
                if (s.rects.isAbsent(@intCast(row))) continue;
                try s.stack.append(s.gpa, @intCast(row));
                window = window.merge(store.polyBbox(@fromBackingInt(@intCast(row))));
            }
        }
        try s.on.appendNTimes(s.gpa, none, s.levels.items.len);
        try s.above.appendNTimes(s.gpa, false, s.levels.items.len);
        return window;
    }

    /// Takes off what the plates of every recognised capacitor face inside
    /// it, exactly: the areas are the same sums cut otherwise.
    fn takeOwn(s: *Sweep) Allocator.Error!void {
        const own = s.rects.own orelse return;
        if (own.len() == 0 or s.found.count() == 0) return;
        var indexes: std.ArrayList(geom.index.SpatialIndex) = .empty;
        defer {
            for (indexes.items) |*ix| ix.deinit(s.gpa);
            indexes.deinit(s.gpa);
        }
        for (s.levels.items) |level| {
            try indexes.append(s.gpa, .empty);
            try indexes.items[indexes.items.len - 1].build(s.gpa, &s.rects.store, level.layer);
        }
        for (0..own.len()) |piece| {
            const t = own.trapOf(@intCast(piece));
            s.inside = .{ .piece = @intCast(piece), .t = t };
            s.stack.clearRetainingCapacity();
            for (indexes.items) |*ix| try geom.index.rowsInAppend(s.gpa, &s.rects.store, ix, t.box(), &s.stack);
            var kept: usize = 0;
            for (s.stack.items) |row| if (!s.rects.isAbsent(row)) {
                s.stack.items[kept] = row;
                kept += 1;
            };
            s.stack.shrinkRetainingCapacity(kept);
            try s.halve(.{ 0, kept }, t.box(), 0);
        }
        s.inside = null;
    }

    fn most(s: *const Sweep) usize {
        return @max(window_rects, 2 * s.levels.items.len);
    }

    fn levelOf(s: *const Sweep, row: u32) Level {
        return s.levels.items[s.level_of.items[@backingInt(s.rects.store.polyLayer(@fromBackingInt(row)))]];
    }

    /// Sweeps `window` with the rows `stack[run[0]..run[1]]` in it, halving
    /// it across its longer side until few are.
    fn halve(s: *Sweep, run: [2]usize, window: Bbox, depth: u32) Allocator.Error!void {
        assert(depth <= max_depth);
        const w = window.xhi - window.xlo;
        const h = window.yhi - window.ylo;
        if (run[1] - run[0] < 2 or w <= 0 or h <= 0) return;
        if (run[1] - run[0] <= s.most() or @max(w, h) == 1) return s.sweepWindow(s.stack.items[run[0]..run[1]], window);
        var halves = [2]Bbox{ window, window };
        if (w >= h) {
            halves[0].xhi = window.xlo + @divFloor(w, 2);
            halves[1].xlo = halves[0].xhi;
        } else {
            halves[0].yhi = window.ylo + @divFloor(h, 2);
            halves[1].ylo = halves[0].yhi;
        }
        for (halves) |half| {
            const from = s.stack.items.len;
            for (run[0]..run[1]) |i| {
                const box = s.rects.store.polyBbox(@fromBackingInt(s.stack.items[i]));
                if (box.xlo < half.xhi and box.xhi > half.xlo and box.ylo < half.yhi and box.yhi > half.ylo) try s.stack.append(s.gpa, s.stack.items[i]);
            }
            try s.halve(.{ from, s.stack.items.len }, half, depth + 1);
            s.stack.shrinkRetainingCapacity(from);
        }
    }

    /// Cuts `window` into slabs no side ends or crosses another inside, and
    /// adds each slab's faces.
    fn sweepWindow(s: *Sweep, rows: []const u32, window: Bbox) Allocator.Error!void {
        s.shapes.clearRetainingCapacity();
        s.cuts.clearRetainingCapacity();
        s.touched.clearRetainingCapacity();
        var sloped = false;
        try s.cuts.appendSlice(s.gpa, &.{ @floatFromInt(window.xlo), @floatFromInt(window.xhi) });
        for (rows) |row| {
            const id: PolyId = @fromBackingInt(row);
            const slopes = s.rects.slopes.items[row];
            const t: Trap = .of(s.rects.store.polyBbox(id), slopes);
            sloped = sloped or !slopes.isFlat();
            try s.shapes.append(s.gpa, .{ .row = row, .level = s.level_of.items[@backingInt(s.rects.store.polyLayer(id))], .t = t, .sloped = !slopes.isFlat() });
            for ([2]Dbu{ t.xlo, t.xhi }) |x| if (x > window.xlo and x < window.xhi) try s.cuts.append(s.gpa, @floatFromInt(x));
        }
        if (s.inside) |in| sloped = sloped or !in.t.slopes().isFlat();
        if (sloped) try s.crossings(window);
        if (s.area.items.len < rows.len * rows.len) try s.area.appendNTimes(s.gpa, 0.0, rows.len * rows.len - s.area.items.len);
        std.mem.sortUnstable(f64, s.cuts.items, {}, std.sort.asc(f64));
        for (s.cuts.items[0 .. s.cuts.items.len - 1], s.cuts.items[1..]) |x0, x1| {
            if (x1 > x0) try s.slab(window, x0, x1);
        }
        const n = rows.len;
        for (s.touched.items) |p| {
            const cell = &s.area.items[p[0] * n + p[1]];
            defer cell.* = 0.0;
            const lower = s.shapes.items[p[0]].row;
            const upper = s.shapes.items[p[1]].row;
            const key = [2]u32{ s.rects.region.items[lower], s.rects.region.items[upper] };
            if (s.inside) |in| {
                if (s.rects.isOwn(in.piece, lower, upper)) s.found.getPtr(key).?.area -= cell.*;
                continue;
            }
            const slot = try s.found.getOrPut(s.gpa, key);
            if (!slot.found_existing) slot.value_ptr.* = .{ .regions = key, .rows = .{ lower, upper }, .area = 0.0 };
            slot.value_ptr.area += cell.*;
        }
    }

    /// Adds the abscissae where a 45 degree side crosses another shape's
    /// side or the window's edge: a whole unit or a half.
    fn crossings(s: *Sweep, window: Bbox) Allocator.Error!void {
        for (s.shapes.items) |a| if (a.sloped) try s.crossed(window, a.t);
        if (s.inside) |in| try s.crossed(window, in.t);
    }

    /// Adds where the 45 degree sides of `t` meet the shapes' and the window's.
    fn crossed(s: *Sweep, window: Bbox, t: Trap) Allocator.Error!void {
        for ([2][2]f64{ side(t, .bottom), side(t, .top) }) |line| {
            if (line[1] == 0.0) continue;
            for (s.shapes.items) |b| for ([2][2]f64{ side(b.t, .bottom), side(b.t, .top) }) |other| try s.meetAt(window, line, other);
            if (s.inside) |in| for ([2][2]f64{ side(in.t, .bottom), side(in.t, .top) }) |other| try s.meetAt(window, line, other);
            for ([2]Dbu{ window.ylo, window.yhi }) |y| try s.meetAt(window, line, .{ @floatFromInt(y), 0.0 });
        }
    }

    /// Adds where the lines `y = a[0] + a[1] x` and `b` meet inside `window`.
    fn meetAt(s: *Sweep, window: Bbox, a: [2]f64, b: [2]f64) Allocator.Error!void {
        if (a[1] == b[1]) return;
        const x = (b[0] - a[0]) / (a[1] - b[1]);
        if (x > @as(f64, @floatFromInt(window.xlo)) and x < @as(f64, @floatFromInt(window.xhi))) try s.cuts.append(s.gpa, x);
    }

    /// Adds the faces between `x0` and `x1`, where every side is one line
    /// and no two cross: each interval is as wide on average as in the middle.
    fn slab(s: *Sweep, window: Bbox, x0: f64, x1: f64) Allocator.Error!void {
        const x = (x0 + x1) / 2.0;
        var lo: f64 = @floatFromInt(window.ylo);
        var hi: f64 = @floatFromInt(window.yhi);
        if (s.inside) |in| {
            const sides = [2][2]f64{ side(in.t, .bottom), side(in.t, .top) };
            lo = @max(lo, sides[0][0] + sides[0][1] * x);
            hi = @min(hi, sides[1][0] + sides[1][1] * x);
        }
        s.ends.clearRetainingCapacity();
        for (s.shapes.items, 0..) |shape, i| {
            if (x < @as(f64, @floatFromInt(shape.t.xlo)) or x > @as(f64, @floatFromInt(shape.t.xhi))) continue;
            const b = side(shape.t, .bottom);
            const t = side(shape.t, .top);
            const from = @max(lo, b[0] + b[1] * x);
            const to = @min(hi, t[0] + t[1] * x);
            if (to <= from) continue;
            try s.ends.appendSlice(s.gpa, &.{ .{ .y = from, .shape = @intCast(i), .opens = true }, .{ .y = to, .shape = @intCast(i), .opens = false } });
        }
        std.mem.sortUnstable(End, s.ends.items, {}, End.less);
        for (s.ends.items, 0..) |e, i| {
            const at = &s.on.items[s.shapes.items[e.shape].level];
            // Two shapes of a level that touch: the one opening stays.
            if (e.opens) at.* = e.shape else if (at.* == e.shape) at.* = none;
            if (i + 1 == s.ends.items.len) break;
            const run = s.ends.items[i + 1].y - e.y;
            if (run > 0.0) try s.faces(run * (x1 - x0));
        }
        for (s.on.items) |at| assert(at == none);
    }

    /// Adds `area` to every two of the shapes `on` now that face each other,
    /// and to what each that stands above one hides from the ground.
    fn faces(s: *Sweep, area: f64) Allocator.Error!void {
        const n = s.shapes.items.len;
        // The highest top so far: a layer inside another's height is hidden by it.
        var highest = -std.math.inf(f64);
        @memset(s.above.items, false);
        for (s.on.items, s.levels.items, 0..) |a, low, i| {
            if (a == none) continue;
            defer highest = @max(highest, low.top);
            if (highest > low.top) continue;
            var roof = std.math.inf(f64);
            for (s.on.items[i + 1 ..], s.levels.items[i + 1 ..], s.above.items[i + 1 ..]) |b, high, *above| {
                if (b == none) continue;
                if (high.bottom > roof) break;
                if (high.top > low.top) roof = high.bottom;
                if (!(high.bottom > low.top) or !(low.k > 0.0) or !low.priced or !high.priced) continue;
                if (!above.* and s.inside == null) {
                    above.* = true;
                    s.hidden.items[s.rects.region.items[s.shapes.items[b].row]] += area;
                }
                if (s.rects.sameNet(s.shapes.items[a].row, s.shapes.items[b].row)) continue;
                const cell = &s.area.items[a * n + b];
                if (cell.* == 0.0) try s.touched.append(s.gpa, .{ a, b });
                cell.* += area;
            }
        }
    }
};

/// Adds, per pair of regions of different nets on two layers one above
/// the other, `ε₀εr·A/d`: `εr` the dielectric above the lower, `d` the gap,
/// `A` where the plan views overlap and no other conductor is in the gap.
/// Over the area a region stands above another, of its own net too, its
/// plate faces that and not the ground, and its ground C loses it. The area
/// two plates of a recognised capacitor face over inside it is left out of
/// `A`. A layer
/// the pattern tables price is left to them.
pub fn overlapsInto(gpa: Allocator, rects: *const RectStore, problem: Problem, shares: *Shares) Allocator.Error!void {
    var sweep: Sweep = .{ .gpa = gpa, .rects = rects };
    defer sweep.deinit();
    try sweep.hidden.appendNTimes(gpa, 0.0, shares.taken.len);
    const window = try sweep.start(problem) orelse return;
    try sweep.halve(.{ 0, sweep.stack.items.len }, window, 0);
    try sweep.takeOwn();
    var it = sweep.found.valueIterator();
    while (it.next()) |f| {
        const low = sweep.levelOf(f.rows[0]);
        const high = sweep.levelOf(f.rows[1]);
        const gap_nm = high.bottom - low.top;
        assert(gap_nm > 0.0 and f.area >= 0.0);
        const per_um2 = closed_form.epsilon0_af_per_um * low.k / (gap_nm / closed_form.nm_per_um);
        try shares.add(gpa, rects, f.rows, closed_form.groundCapacitanceOf(per_um2, 0.0, f.area, 0.0, problem.grid));
    }
    for (rects.region.items, 0..) |region, row| {
        if (region == stack_mod.none or sweep.hidden.items[region] == 0.0) continue;
        const layer = rects.store.polyLayer(@fromBackingInt(@intCast(row)));
        shares.taken[region] += closed_form.groundCapacitanceOf(stack_mod.value(problem.stack.area_cap_af_um2, @backingInt(layer)), 0.0, sweep.hidden.items[region], 0.0, problem.grid);
        sweep.hidden.items[region] = 0.0; // its other rows are on the layer too
    }
}

// ---- private ----

/// A side of `t` as `y = c[0] + c[1] x`.
fn side(t: Trap, which: enum { bottom, top }) [2]f64 {
    const ends = switch (which) {
        .bottom => [2]Dbu{ t.bl, t.br },
        .top => [2]Dbu{ t.tl, t.tr },
    };
    const slope = std.math.sign(ends[1] - ends[0]);
    return .{ @floatFromInt(ends[0] - slope * t.xlo), @floatFromInt(slope) };
}
