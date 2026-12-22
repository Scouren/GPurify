//! Grounded fill: what ties a square to the line's ground net. In: the
//! net's rectangles on the conductor the tie cut joins the fill layer to
//! (ingest's `tieOf`), the cuts already drawn, and the squares already
//! tied. Out: per square, the cuts and links that would tie it.
//!
//! A square is tied by one cut, which it and a shape of the net hold with
//! `tie_enclosure` all round and which keeps `tie_space` from every other
//! cut; or, with `link`, by a bar on its own layer across the gap to a tied
//! square beside it. A square with neither is not drawn, so every square
//! drawn is on the net.
//!
//! Contents:
//! - `pub const Tie = union(enum) { cut, link }`
//! - `pub const Ground = struct`, `Ground.cutsInto`, `Ground.draw`
//! - `pub fn linkOf(a: Bbox, b: Bbox, gap: Dbu, width: Dbu) ?Bbox`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Bbox = geom.Bbox;
const Dbu = geom.Dbu;
const FillGround = @import("ingest").deck.FillGround;
const near = @import("near.zig");
const Near = near.Near;

/// One way to tie a square: a cut in it, or a bar to its neighbour.
pub const Tie = union(enum) { cut: Bbox, link: Bbox };

/// The net and the cuts, as they stand.
pub const Ground = struct {
    rule: FillGround,
    /// The net's rectangles, tagged with the index of the fill layer whose
    /// cut lands on them; one tag's are disjoint.
    shapes: Near,
    /// Every cut on the tie layer: the design's, and those drawn.
    cuts: Near,
    /// The cuts of the fill a re-fill starts from.
    old: Near,

    /// The cuts that tie `square` of fill layer `on`, the best first, into
    /// `out`: with `old`, those it had; else one per shape of the net under
    /// it, in the middle of what the two share, or at a corner of it.
    pub fn cutsInto(g: *Ground, gpa: Allocator, square: Bbox, on: u32, old: bool, out: *std.ArrayList(Tie)) Allocator.Error!void {
        const e = g.rule.enclosure;
        if (old) {
            for (try g.old.within(gpa, square)) |i| {
                const c = g.old.boxes.items[i];
                const held = near.grow(c, e);
                if (!holds(square, held) or !try g.onNet(gpa, held, on)) continue;
                if (try g.clear(gpa, c)) try out.append(gpa, .{ .cut = c });
            }
            return;
        }
        for (try g.shapes.within(gpa, square)) |i| {
            if (g.shapes.tags.items[i] != on) continue;
            const both = square.intersection(g.shapes.boxes.items[i]).?;
            // The lower-left corner's range.
            const lo = [2]Dbu{ both.xlo + e, both.ylo + e };
            const hi = [2]Dbu{ both.xhi - e - g.rule.size, both.yhi - e - g.rule.size };
            if (lo[0] > hi[0] or lo[1] > hi[1]) continue;
            const at = [5][2]Dbu{ .{ @divFloor(lo[0] + hi[0], 2), @divFloor(lo[1] + hi[1], 2) }, lo, .{ hi[0], lo[1] }, .{ lo[0], hi[1] }, hi };
            for (at) |p| {
                const c: Bbox = .{ .xlo = p[0], .ylo = p[1], .xhi = p[0] + g.rule.size, .yhi = p[1] + g.rule.size };
                if (!try g.clear(gpa, c)) continue;
                try out.append(gpa, .{ .cut = c });
                break;
            }
        }
    }

    /// Records a cut drawn; its index in `cuts`.
    pub fn draw(g: *Ground, gpa: Allocator, cut: Bbox) Allocator.Error!u32 {
        try g.cuts.add(gpa, cut, 0);
        return @intCast(g.cuts.boxes.items.len - 1);
    }

    // ---- private ----

    /// Whether the net covers all of `b`: its rectangles are disjoint, so
    /// the areas they share with it add up to its own.
    fn onNet(g: *Ground, gpa: Allocator, b: Bbox, on: u32) Allocator.Error!bool {
        var covered: i128 = 0;
        for (try g.shapes.within(gpa, b)) |i| {
            if (g.shapes.tags.items[i] != on) continue;
            covered += area(b.intersection(g.shapes.boxes.items[i]).?);
        }
        assert(covered <= area(b));
        return covered == area(b);
    }

    fn clear(g: *Ground, gpa: Allocator, cut: Bbox) Allocator.Error!bool {
        for (try g.cuts.within(gpa, near.grow(cut, g.rule.space))) |i| {
            if (!near.apart(cut, g.cuts.boxes.items[i], g.rule.space)) return false;
        }
        return true;
    }
};

/// The bar `width` wide across the gap between two squares exactly `gap`
/// apart on one axis, in the middle of the run they face each other along;
/// null when they are not so, or face along less than `width`.
pub fn linkOf(a: Bbox, b: Bbox, gap: Dbu, width: Dbu) ?Bbox {
    assert(gap > 0 and width > 0);
    const x = [2]Dbu{ @max(a.xlo, b.xlo), @min(a.xhi, b.xhi) };
    const y = [2]Dbu{ @max(a.ylo, b.ylo), @min(a.yhi, b.yhi) };
    if (x[0] - x[1] == gap and y[1] - y[0] >= width) {
        const at = y[0] + @divFloor(y[1] - y[0] - width, 2);
        return .{ .xlo = x[1], .ylo = at, .xhi = x[0], .yhi = at + width };
    }
    if (y[0] - y[1] == gap and x[1] - x[0] >= width) {
        const at = x[0] + @divFloor(x[1] - x[0] - width, 2);
        return .{ .xlo = at, .ylo = y[1], .xhi = at + width, .yhi = y[0] };
    }
    return null;
}

// ---- private ----

fn holds(outer: Bbox, inner: Bbox) bool {
    return outer.xlo <= inner.xlo and outer.ylo <= inner.ylo and inner.xhi <= outer.xhi and inner.yhi <= outer.yhi;
}

fn area(b: Bbox) i128 {
    return @as(i128, b.xhi - b.xlo) * (b.yhi - b.ylo);
}
