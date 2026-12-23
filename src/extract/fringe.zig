//! The fringe of a wire's side, shared over what it lands on. In: strips, the ground
//! beside a stretch of sidewall up to the neighbour it faces or to the end
//! of its reach (lateral.zig), and every other layer's rectangles. Out, into
//! `Shares`: the coupling of the two sidewalls, the fringe to the nearest
//! conductor under and over the strip, and what the ground C loses.
//!
//! A deck's `fringe_cap` is a side's with nothing near it. A neighbour
//! takes part of it, more the nearer it stands, and so does metal below or
//! above; charging both the whole fringe to ground and the coupling, or
//! the plate `t/s` alone for the coupling, reads a dense bus far off
//! FastCap (docs, PEX-003). The forms are wire_fringe.zig's; the deck's own
//! fringe caps the ground's share, so a side alone keeps exactly what the
//! deck states.
//!
//! Over a strip the nearest conductor above and below change from place to
//! place: it is cut into cells where they do not, each cell takes the
//! share of the fringe that lands in it, and the coupling is the cells'
//! mean. In the last tenth of the reach a neighbour counts less, a side alone more
//! (`wire_fringe.nearness`), so no value jumps as one leaves the reach.
//! Inside a recognised capacitor the fringe from one of its plates to the
//! other is the device's and couples nothing (capacitors.zig); the ground
//! loses it all the same.
//! 45 degree shapes neither take fringe nor share theirs. No end or corner
//! is priced, so short pieces read low.
//!
//! Contents:
//! - `pub const Strip = struct { row, other, side, axis, up, edge, far, run }`, `pub const Side = struct { layer: LayerId, k: f64, reach: Dbu }`
//! - `pub const Pricer = struct`, `start(p: *Pricer) Allocator.Error!void`, `deinit`, `prices(p: *const Pricer, layer: LayerId) bool`,
//!   `price(p: *Pricer, strip: Strip, shares: *Shares) Allocator.Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Bbox = geom.Bbox;
const Dbu = geom.Dbu;
const LayerId = geom.LayerId;
const index = geom.index;
const stack_mod = @import("stack.zig");
const levels_mod = @import("levels.zig");
const Level = levels_mod.Level;
const RectStore = @import("rects.zig").RectStore;
const Shares = @import("shares.zig").Shares;
const closed_form = @import("closed_form.zig");
const wire = @import("wire_fringe.zig");
const Problem = @import("analytical.zig").Problem;

/// The layer whose cross-section a strip's sides have, the dielectric they
/// face each other through, and how far a side looks.
pub const Side = struct { layer: LayerId, k: f64, reach: Dbu };

/// The ground beside a stretch of `row`'s sidewall, nothing on its own
/// layer in it.
pub const Strip = struct {
    row: u32,
    /// The row whose sidewall ends the strip; null when none does.
    other: ?u32,
    side: Side,
    /// 0: the strip runs along y and leaves the wall along x; 1: the other way.
    axis: u1,
    /// Whether it leaves toward greater coordinates.
    up: bool,
    /// Where `row`'s wall stands, and where the strip ends.
    edge: Dbu,
    far: Dbu,
    run: [2]Dbu,
};

/// Prices strips one at a time; the layers' indexes and the lists a strip
/// needs are kept between them.
pub const Pricer = struct {
    gpa: Allocator,
    rects: *const RectStore,
    problem: Problem,
    levels: std.ArrayList(Level) = .empty,
    indexes: std.ArrayList(index.SpatialIndex) = .empty,
    rows: std.ArrayList(u32) = .empty,
    shapes: std.ArrayList(Shape) = .empty,
    /// The shapes over the slab of the run in hand.
    on: std.ArrayList(Shape) = .empty,
    cuts: std.ArrayList(Dbu) = .empty,
    outs: std.ArrayList(Dbu) = .empty,

    pub fn deinit(p: *Pricer) void {
        for (p.indexes.items) |*ix| ix.deinit(p.gpa);
        inline for (.{ "levels", "indexes", "rows", "shapes", "on", "cuts", "outs" }) |f| @field(p, f).deinit(p.gpa);
    }

    /// Lists and indexes the layers. Call once, before `price`.
    pub fn start(p: *Pricer) Allocator.Error!void {
        assert(p.indexes.items.len == 0);
        try levels_mod.levelsInto(p.gpa, p.rects, p.problem, &p.levels);
        for (p.levels.items) |level| {
            try p.indexes.append(p.gpa, .empty);
            try p.indexes.items[p.indexes.items.len - 1].build(p.gpa, &p.rects.store, level.layer);
        }
    }

    /// Whether `layer`'s strips can be priced: it stands above the
    /// substrate and the deck states a fringe for it. One that cannot
    /// keeps its ground C whole and couples as plates (lateral.zig).
    pub fn prices(p: *const Pricer, layer: LayerId) bool {
        const row = @backingInt(layer);
        const stack = p.problem.stack;
        const h = stack_mod.value(stack.height_nm, row);
        const f = stack_mod.value(stack.fringe_cap_af_um, row);
        const t = stack_mod.value(stack.thickness_nm, row);
        return h > 0.0 and std.math.isFinite(h) and f > 0.0 and std.math.isFinite(f) and t > 0.0 and std.math.isFinite(t);
    }

    /// Adds what `strip` couples and takes from the ground to `shares`.
    /// Asserts `prices(strip.side.layer)`.
    pub fn price(p: *Pricer, strip: Strip, shares: *Shares) Allocator.Error!void {
        assert(p.prices(strip.side.layer) and strip.side.k > 0.0 and strip.side.reach > 0);
        assert(strip.run[0] < strip.run[1] and (strip.up and strip.edge < strip.far or !strip.up and strip.far < strip.edge));
        const row = @backingInt(strip.side.layer);
        const stack = p.problem.stack;
        const h = stack.height_nm[row] / closed_form.nm_per_um;
        const t = stack.thickness_nm[row] / closed_form.nm_per_um;
        const k = closed_form.epsilon0_af_per_um * strip.side.k;
        const gap = if (strip.other == null) std.math.inf(f64) else closed_form.micrometres(@intCast(@abs(strip.far - strip.edge)), p.problem.grid);
        const section: Section = .{
            .k = k,
            .t = t,
            .h = h,
            .ratio = stack.fringe_cap_af_um[row] / (k * wire.alone(t, h)),
            .gap = gap,
            .near = if (strip.other == null) 0.0 else wire.nearness(gap, closed_form.micrometres(strip.side.reach, p.problem.grid)),
        };
        // Along the run in pieces no longer than the reach, so a long wire
        // meets few shapes at a time.
        var from = strip.run[0];
        while (from < strip.run[1]) {
            const to = @min(from + strip.side.reach, strip.run[1]);
            try p.piece(strip, section, .{ from, to }, shares);
            from = to;
        }
    }

    /// Prices `strip` over the stretch `run` of it.
    fn piece(p: *Pricer, strip: Strip, section: Section, run: [2]Dbu, shares: *Shares) Allocator.Error!void {
        try p.gather(strip, run);
        // A side alone over bare ground keeps the deck's fringe.
        if (p.shapes.items.len == 0 and strip.other == null) return;
        p.cuts.clearRetainingCapacity();
        try p.cuts.appendSlice(p.gpa, &run);
        for (p.shapes.items) |s| try p.cuts.appendSlice(p.gpa, &s.run);
        std.mem.sortUnstable(Dbu, p.cuts.items, {}, std.sort.asc(Dbu));
        const width: Dbu = @intCast(@abs(strip.far - strip.edge));
        for (p.cuts.items[0 .. p.cuts.items.len - 1], p.cuts.items[1..]) |lo, hi| {
            if (lo == hi) continue;
            p.on.clearRetainingCapacity();
            p.outs.clearRetainingCapacity();
            try p.outs.appendSlice(p.gpa, &.{ 0, width });
            for (p.shapes.items) |s| if (s.run[0] <= lo and s.run[1] >= hi) {
                try p.on.append(p.gpa, s);
                try p.outs.appendSlice(p.gpa, &s.out);
            };
            std.mem.sortUnstable(Dbu, p.outs.items, {}, std.sort.asc(Dbu));
            try p.slab(strip, section, closed_form.micrometres(hi - lo, p.problem.grid), shares);
        }
    }

    /// The rectangles of the other layers over or under `run` of `strip`,
    /// into `shapes`, cut to it, then the recognised capacitors' pieces there.
    fn gather(p: *Pricer, strip: Strip, run: [2]Dbu) Allocator.Error!void {
        const span = [2]Dbu{ @min(strip.edge, strip.far), @max(strip.edge, strip.far) };
        const box: Bbox = if (strip.axis == 0) .{ .xlo = span[0], .xhi = span[1], .ylo = run[0], .yhi = run[1] } else .{ .xlo = run[0], .xhi = run[1], .ylo = span[0], .yhi = span[1] };
        const stack = p.problem.stack;
        const bottom = stack.height_nm[@backingInt(strip.side.layer)];
        const top = bottom + stack.thickness_nm[@backingInt(strip.side.layer)];
        p.shapes.clearRetainingCapacity();
        for (p.levels.items, p.indexes.items, 0..) |level, *ix, l| {
            if (!(level.top < bottom) and !(level.bottom > top)) continue;
            // Metal over the wire that the tables price is not there for it.
            if (level.bottom > top and !level.priced) continue;
            p.rows.clearRetainingCapacity();
            try index.rowsInAppend(p.gpa, &p.rects.store, ix, box, &p.rows);
            for (p.rows.items) |r| {
                if (p.rects.isAbsent(r) or p.rects.slant.items[r] != stack_mod.none) continue;
                try p.cutTo(strip, box, p.rects.store.polyBbox(@fromBackingInt(r)), .{ .row = r, .level = @intCast(l), .over = level.bottom > top, .out = undefined, .run = undefined });
            }
        }
        const own = p.rects.own orelse return;
        if (p.shapes.items.len == 0) return; // no plate over or under it
        p.rows.clearRetainingCapacity();
        try own.rowsInAppend(p.gpa, box, &p.rows);
        for (p.rows.items) |r| {
            const t = own.trapOf(r);
            if (t.slopes().isFlat()) try p.cutTo(strip, box, t.box(), .{ .row = r, .level = Shape.own, .over = false, .out = undefined, .run = undefined });
        }
    }

    /// Appends `shape`, whose rectangle is `b`, cut to `box` of `strip`;
    /// nothing where they share no area.
    fn cutTo(p: *Pricer, strip: Strip, box: Bbox, b: Bbox, shape: Shape) Allocator.Error!void {
        const x = [2]Dbu{ @max(b.xlo, box.xlo), @min(b.xhi, box.xhi) };
        const y = [2]Dbu{ @max(b.ylo, box.ylo), @min(b.yhi, box.yhi) };
        if (x[0] >= x[1] or y[0] >= y[1]) return;
        const across = if (strip.axis == 0) x else y;
        var s = shape;
        s.out = if (strip.up) .{ across[0] - strip.edge, across[1] - strip.edge } else .{ strip.edge - across[1], strip.edge - across[0] };
        s.run = if (strip.axis == 0) y else x;
        try p.shapes.append(p.gpa, s);
    }

    /// Whether the cell from `x0` to `x1` lies in a capacitor whose plates
    /// rows `a` and `b` are.
    fn isOwn(p: *const Pricer, x0: Dbu, x1: Dbu, a: u32, b: u32) bool {
        for (p.on.items) |s| {
            if (s.level == Shape.own and s.out[0] <= x0 and s.out[1] >= x1 and p.rects.isOwn(s.row, a, b)) return true;
        }
        return false;
    }

    /// Prices a slab `length` µm of run long, over which `on` does not
    /// change; `outs` are its cuts away from the wall.
    fn slab(p: *Pricer, strip: Strip, section: Section, length: f64, shares: *Shares) Allocator.Error!void {
        const grid = p.problem.grid;
        const walls: usize = if (strip.other == null) 1 else 2;
        const rows = [2]u32{ strip.row, strip.other orelse strip.row };
        var ground: [2]f64 = @splat(0.0);
        var facing: f64 = 0.0;
        for (p.outs.items[0 .. p.outs.items.len - 1], p.outs.items[1..]) |x0, x1| {
            if (x0 == x1) continue;
            const near = p.nearest(x0, x1);
            const d = [2]f64{
                if (near[0]) |s| section.h - p.levels.items[s.level].top / closed_form.nm_per_um else section.h,
                if (near[1]) |s| p.levels.items[s.level].bottom / closed_form.nm_per_um - section.h - section.t else 0.0,
            };
            for (0..walls) |i| {
                const from = closed_form.micrometres(if (i == 0) x0 else p.outs.items[p.outs.items.len - 1] - x1, grid);
                const to = closed_form.micrometres(if (i == 0) x1 else p.outs.items[p.outs.items.len - 1] - x0, grid);
                const below = length * section.k * section.lands(d[0], near[1] != null, from, to);
                const low = if (near[0]) |s| (if (p.levels.items[s.level].priced) s.row else null) else null;
                if (low) |r| {
                    if (!p.rects.sameNet(rows[i], r) and !p.isOwn(x0, x1, rows[i], r)) try shares.add(p.gpa, p.rects, .{ rows[i], r }, below / 1000.0);
                } else ground[i] += below;
                if (near[1]) |s| if (!p.rects.sameNet(rows[i], s.row) and !p.isOwn(x0, x1, rows[i], s.row)) {
                    const above = length * section.k * section.lands(d[1], true, from, to);
                    try shares.add(p.gpa, p.rects, .{ rows[i], s.row }, above / 1000.0);
                };
                if (walls == 2) {
                    const width = p.rects.width.items[p.rects.region.items[rows[i]]];
                    const w = @min(width, @as(f64, @floatFromInt(strip.side.reach))) / @as(f64, @floatFromInt(grid.dbu_per_um));
                    const c = if (near[1] == null)
                        wire.facingOverPlane(section.gap, d[0], section.t, w)
                    else
                        (wire.facingBetweenPlanes(section.gap, d[0], section.t, w) + wire.facingBetweenPlanes(section.gap, d[1], section.t, w)) / 2.0;
                    facing += c / 2.0 * (to - from) / section.gap;
                }
            }
        }
        // Past the strip a side alone looks at bare ground.
        const past = 1.0 - wire.landed(closed_form.micrometres(p.outs.items[p.outs.items.len - 1], grid), section.h);
        for (ground[0..walls]) |*g| g.* += (1.0 - section.near) * length * section.k * section.ratio * wire.alone(section.t, section.h) * past;
        const whole = length * section.k * section.ratio * wire.alone(section.t, section.h);
        for (rows[0..walls], ground[0..walls]) |r, g| shares.taken[p.rects.region.items[r]] += @max(whole - g, 0.0) / 1000.0;
        if (walls == 2 and !p.rects.sameNet(rows[0], rows[1])) try shares.add(p.gpa, p.rects, rows, section.near * length * section.k * facing / 1000.0);
    }

    /// The nearest shape under and the nearest over the cell from `x0` to
    /// `x1` away from the wall.
    fn nearest(p: *const Pricer, x0: Dbu, x1: Dbu) [2]?Shape {
        assert(x0 < x1);
        var found: [2]?Shape = .{ null, null };
        for (p.on.items) |s| {
            if (s.level == Shape.own or s.out[0] > x0 or s.out[1] < x1) continue;
            const level = p.levels.items[s.level];
            const i: usize = @intFromBool(s.over);
            const best = found[i] orelse {
                found[i] = s;
                continue;
            };
            const held = p.levels.items[best.level];
            const closer = if (i == 0) level.top > held.top else level.bottom < held.bottom;
            if (closer) found[i] = s;
        }
        return found;
    }
};

/// A rectangle under or over a strip: how far from the wall it spans, the
/// stretch of the run, its level, and whether that is over the strip; or, on
/// level `own`, a recognised capacitor's piece, `row` its number.
const Shape = struct {
    row: u32,
    level: u32,
    over: bool,
    out: [2]Dbu,
    run: [2]Dbu,

    const own = std.math.maxInt(u32);
};

/// A strip's cross-section in µm and `ε₀εr` in aF/µm; `ratio` is the
/// deck's fringe over `wire.alone` at the deck's height.
const Section = struct {
    k: f64,
    t: f64,
    h: f64,
    ratio: f64,
    /// To the neighbour, and how much of it counts (`wire_fringe.nearness`).
    gap: f64,
    near: f64,

    /// Over `ε₀εr`: the fringe of a side to the plane at `d` that lands
    /// between `from` and `to` of the wall, `both` when there is a plane on
    /// the other side of the wire too.
    fn lands(s: Section, d: f64, both: bool, from: f64, to: f64) f64 {
        assert(from < to and to <= s.gap * (1.0 + 1e-9));
        const own = s.ratio * wire.alone(s.t, d);
        const part = wire.landed(to, d) - wire.landed(from, d);
        const open = if (both) @min(own, wire.betweenPlanes(std.math.inf(f64), d, s.t)) else own;
        if (s.near == 0.0) return open * part;
        const faced = @min(own, if (both) wire.betweenPlanes(s.gap, d, s.t) else wire.overPlane(s.gap, d, s.t));
        return (s.near * faced / wire.landed(s.gap, d) + (1.0 - s.near) * open) * part;
    }
};
