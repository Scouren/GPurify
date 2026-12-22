//! Which squares a `fill` line takes, one at a time: the state a taken
//! square changes, and the test the next one must pass. In: candidate
//! squares, each clear of what never changes (sites.zig). Out: per fill
//! layer, the squares taken, the links and the cuts that tie them.
//!
//! A square is taken if no window it lies in passes a maximum (windows.zig);
//! if some mask's shapes and fill all lie `mask_space` from it, on the mask
//! whose own shapes cover the least of its densest window; if it can be
//! tied, for grounded fill (ground.zig); and if no critical net's coupling
//! passes `max_coupling` (coupling.zig).
//!
//! Each of these only ever turns against a square as more are taken, but
//! for the tie, which a taken neighbour can give. So once a pass takes
//! nothing no later pass would, until squares are taken out (pack.zig).
//!
//! Contents:
//! - `pub const Selection = struct`, `Selection.wants`, `Selection.isShort`, `Selection.clear`, `Selection.take`, `Selection.takeOut`, `Selection.putBack`
//! - `pub const Kind = union(enum) { square, link }`, `pub const Undo = struct`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Bbox = geom.Bbox;
const Dbu = geom.Dbu;
const LayerId = geom.LayerId;
const ingest = @import("ingest");
const FillSpec = ingest.deck.FillSpec;
const FillTreatment = ingest.deck.FillTreatment;
const Windows = @import("windows.zig").Windows;
const coupling = @import("coupling.zig");
const Critical = coupling.Critical;
const near = @import("near.zig");
const Near = near.Near;
const ground = @import("ground.zig");
const Ground = ground.Ground;
const Tie = ground.Tie;

/// What a rectangle taken is: a square, with the index in `Ground.cuts` of
/// the cut that ties it, or a link.
pub const Kind = union(enum) { square: ?u32, link };

/// What `takeOut` took: where `placed` ended, each square's box and its
/// cut's (empty without one) in turn, and the coupling sums.
pub const Undo = struct { mark: usize, boxes: []Bbox, whole: []const f64, added: []const f64 };

pub const Selection = struct {
    /// An arena: nothing here is freed one by one.
    gpa: Allocator,
    /// One square's coupling network at a time, its memory kept between.
    piece: *std.heap.ArenaAllocator,
    spec: *const FillSpec,
    grid: geom.Grid,
    rules: []Windows,
    /// The fill layers: the line's, or each mask's.
    layers: []const LayerId,
    /// Where the earlier fill's squares end in `placed`.
    kept_end: usize = 0,
    /// Per mask, the line's rules' windows over that mask's shapes alone;
    /// empty without `masks`.
    mask_windows: []const []Windows,
    /// Each mask's drawn shapes, tagged with the mask.
    mask_shapes: Near,
    /// Every square and link taken, in the order taken, tagged with its
    /// fill layer's index; one taken out has an empty box. `kinds` runs
    /// along it.
    placed: Near,
    kinds: std.ArrayList(Kind) = .empty,
    /// What no square may overlap, grown by its clearance; filled for a
    /// line that links or a re-fill, else once a window stays short.
    obstacles: Near,
    ground: ?Ground,
    /// The links of the fill a re-fill starts from.
    old_links: Near,
    critical: Critical,
    /// `critical.rects`, grown by one more than their reach: a rectangle
    /// couples across a gap of its reach inclusive.
    critical_near: Near,
    treatment: FillTreatment,
    /// Per critical net, what fill added so far: the lateral coupling
    /// whole, which `max_coupling` bounds, and the load under `treatment`.
    whole: []f64,
    added: []f64,
    lateral: []f64,
    load: []f64,
    delta: []f64,
    ties: std.ArrayList(Tie) = .empty,

    /// Whether a window `b` lies in is below its target.
    pub fn wants(s: *const Selection, b: Bbox) bool {
        return for (s.rules) |*w| (if (w.wants(b)) break true) else false;
    }

    /// Whether any window is below its target.
    pub fn isShort(s: *const Selection) bool {
        for (s.rules) |*w| for (0..w.covered.len) |k| if (w.short(k)) return true;
        return false;
    }

    /// Whether `b` overlaps no obstacle, for a box off the lattice.
    pub fn clear(s: *Selection, b: Bbox) Allocator.Error!bool {
        return (try s.obstacles.within(s.gpa, b)).len == 0;
    }

    /// Takes `square`, on fill layer `only` or the best mask, if it may
    /// be; with `old`, tied only as the fill a re-fill starts from tied it.
    pub fn take(s: *Selection, square: Bbox, only: ?u32, old: bool) Allocator.Error!bool {
        assert(square.xlo < square.xhi and square.ylo < square.yhi);
        if (!s.allows(square)) return false;
        var tried: u32 = 0;
        var skip: u64 = 0;
        while (tried < s.layers.len) : (tried += 1) {
            const on = only orelse s.lightest(square, skip);
            skip |= @as(u64, 1) << @intCast(on);
            if (try s.clearOnMask(square, on) and try s.takeOn(square, on, old)) return true;
            if (only != null) return false;
        }
        return false;
    }

    /// Takes out squares `at` (indices of `placed`), none linked and none a
    /// critical net couples to.
    pub fn takeOut(s: *Selection, at: []const u32) Allocator.Error!Undo {
        const boxes = try s.gpa.alloc(Bbox, 2 * at.len);
        for (at, 0..) |i, k| {
            boxes[2 * k] = s.placed.boxes.items[i];
            boxes[2 * k + 1] = if (s.kinds.items[i].square) |c| s.ground.?.cuts.boxes.items[c] else .empty;
            s.drop(i);
        }
        return .{ .mark = s.placed.boxes.items.len, .boxes = boxes, .whole = try s.gpa.dupe(f64, s.whole), .added = try s.gpa.dupe(f64, s.added) };
    }

    /// Undoes `takeOut` of `at` and every `take` since.
    pub fn putBack(s: *Selection, at: []const u32, undo: Undo) Allocator.Error!void {
        for (undo.mark..s.placed.boxes.items.len) |i| s.drop(@intCast(i));
        for (at, 0..) |i, k| {
            const b = undo.boxes[2 * k];
            s.placed.boxes.items[i] = b;
            if (s.kinds.items[i].square) |c| s.ground.?.cuts.boxes.items[c] = undo.boxes[2 * k + 1];
            for (s.rules) |*w| w.add(b);
            if (s.mask_windows.len > 0) for (s.mask_windows[s.placed.tags.items[i]]) |*w| w.add(b);
        }
        @memcpy(s.whole, undo.whole);
        @memcpy(s.added, undo.added);
    }

    // ---- private ----

    /// Takes square `i` of `placed` out of everything but the coupling.
    fn drop(s: *Selection, i: u32) void {
        const b = s.placed.boxes.items[i];
        for (s.rules) |*w| w.remove(b);
        if (s.mask_windows.len > 0) for (s.mask_windows[s.placed.tags.items[i]]) |*w| w.remove(b);
        if (s.kinds.items[i].square) |c| s.ground.?.cuts.remove(c);
        s.placed.remove(i);
    }

    fn allows(s: *const Selection, b: Bbox) bool {
        return for (s.rules) |*w| (if (!w.allows(b)) break false) else true;
    }

    /// The mask not in `skip` whose shapes and fill cover the least of the
    /// densest of its windows over `b`, the first of equals.
    fn lightest(s: *const Selection, b: Bbox, skip: u64) u32 {
        if (s.layers.len == 1) return 0;
        var best: ?u32 = null;
        var least: f64 = undefined;
        for (s.mask_windows, 0..) |rules, m| {
            if (skip >> @intCast(m) & 1 == 1) continue;
            var most: f64 = 0;
            for (rules) |*w| most = @max(most, w.densest(b));
            if (best == null or most < least) {
                best = @intCast(m);
                least = most;
            }
        }
        return best.?; // `take` asks once per mask
    }

    fn clearOnMask(s: *Selection, b: Bbox, on: u32) Allocator.Error!bool {
        const space = s.spec.mask_space;
        if (space == 0) return true;
        for ([_]*Near{ &s.mask_shapes, &s.placed }) |n| for (try n.within(s.gpa, near.grow(b, space))) |i| {
            if (n.tags.items[i] == on and !near.apart(b, n.boxes.items[i], space)) return false;
        };
        return true;
    }

    fn takeOn(s: *Selection, square: Bbox, on: u32, old: bool) Allocator.Error!bool {
        const g = if (s.ground) |*g| g else return s.commit(square, on, null);
        s.ties.clearRetainingCapacity();
        try g.cutsInto(s.gpa, square, on, old, &s.ties);
        try s.linksInto(square, on, old);
        for (s.ties.items) |t| if (try s.commit(square, on, t)) return true;
        return false;
    }

    /// The links from `square` to the tied squares beside it on fill layer
    /// `on` that no obstacle meets, into `ties`. A square links to one no
    /// smaller only: the larger squares are all drawn before it, so a
    /// smaller one drawn later never ties a site passed over.
    fn linksInto(s: *Selection, square: Bbox, on: u32, old: bool) Allocator.Error!void {
        const width = s.ground.?.rule.link orelse return;
        const gap = s.spec.space;
        for (try s.placed.within(s.gpa, near.grow(square, gap + 1))) |i| {
            const other = s.placed.boxes.items[i];
            if (s.placed.tags.items[i] != on or other.width() < square.width() or other.height() < square.height()) continue;
            const bar = ground.linkOf(square, other, gap, width) orelse continue;
            if (!try s.clear(bar)) continue;
            if (old) {
                const was = for (try s.old_links.within(s.gpa, bar)) |k| (if (std.meta.eql(s.old_links.boxes.items[k], bar)) break true) else false;
                if (!was) continue;
            }
            try s.ties.append(s.gpa, .{ .link = bar });
        }
    }

    /// Records `square` and its tie, unless its link passes a maximum or
    /// the two pass a critical net's bound.
    fn commit(s: *Selection, square: Bbox, on: u32, tie: ?Tie) Allocator.Error!bool {
        const link: ?Bbox = if (tie) |t| (if (t == .link) t.link else null) else null;
        if (s.critical.count() > 0) {
            @memset(s.delta, 0);
            @memset(s.load, 0);
            try s.couple(square, on);
            if (link) |b| try s.couple(b, on);
            const bound = if (s.spec.critical.?.max_coupling_af) |af| af / 1000.0 else std.math.inf(f64);
            for (s.whole, s.delta) |w, d| if (w + d > bound) return false;
        }
        for (s.rules) |*w| w.add(square);
        if (link) |b| {
            if (!s.allows(b)) {
                for (s.rules) |*w| w.remove(square);
                return false;
            }
            for (s.rules) |*w| w.add(b);
        }
        for (s.whole, s.delta) |*w, d| w.* += d;
        for (s.added, s.load) |*a, l| a.* += l;
        const cut: ?u32 = if (tie) |t| (if (t == .cut) try s.ground.?.draw(s.gpa, t.cut) else null) else null;
        try s.put(square, on, .{ .square = cut });
        if (link) |b| try s.put(b, on, .link);
        return true;
    }

    /// `piece` into the placed fill and its mask's windows.
    fn put(s: *Selection, piece: Bbox, on: u32, kind: Kind) Allocator.Error!void {
        try s.placed.add(s.gpa, piece, on);
        try s.kinds.append(s.gpa, kind);
        if (s.mask_windows.len > 0) for (s.mask_windows[on]) |*w| w.add(piece);
    }

    /// Adds `piece`'s lateral coupling to `delta` and its load to `load`.
    fn couple(s: *Selection, piece: Bbox, on: u32) Allocator.Error!void {
        @memset(s.lateral, 0);
        const to_ground = coupling.addSite(&s.critical, piece, try s.critical_near.within(s.gpa, piece), s.grid, s.lateral);
        for (s.delta, s.lateral) |*d, l| d.* += l;
        _ = s.piece.reset(.retain_capacity);
        try coupling.load(s.piece.allocator(), s.lateral, to_ground, s.treatment, s.layers[on], s.load);
    }
};
