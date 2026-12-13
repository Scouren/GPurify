//! Random cell hierarchies for the hierarchical DRC's differentials. In: a
//! `Spec` (seed, cell count, the stream pairs to draw on). Out: GDSII
//! structures, children before parents, every placement naming an earlier
//! cell: random rectangles (odd and negative coordinates, sizes around the
//! test deck's limits), and placements with every reflection and quarter
//! turn, magnification 1 or 2, and arrays whose steps abut, overlap, gap or
//! skew. Placements land near the parent's own shapes, so shapes cross cell
//! boundaries, siblings touch and arrays' neighbours interact; asked for
//! (`Spec.slanted`), some rectangles lose a corner to a 45-degree cut. Several
//! cells may be left unplaced: each is a root. Bounded: at most `cells`
//! cells of at most `max_rects` rectangles and `max_refs` placements, arrays
//! at most 4 x 4, and no cell flattening to more than `max_flat` +
//! `max_rects` rectangles (a placement that would pass `max_flat` loses its
//! array, then places `C0` instead), so nested arrays cannot multiply out.
//!
//! Contents:
//! - `pub const Spec = struct`
//! - `pub fn generate(arena: Allocator, spec: Spec) Allocator.Error![]const gds.Structure`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const gds = @import("gds.zig");
const Rng = @import("rng.zig").Rng;

/// What to draw. One seed fixes every byte.
pub const Spec = struct {
    seed: u64,
    /// Cells in the library, 1 to 64.
    cells: u32 = 6,
    max_rects: u32 = 6,
    max_refs: u32 = 3,
    /// The `(layer, datatype)` pairs rectangles are drawn on; non-empty.
    layers: []const [2]u16,
    /// Typical rectangle side, in database units.
    feature: i32 = 60,
    /// How far from the parent's origin a placement lands, in features:
    /// 4 crowds siblings together, 20 leaves most of them apart.
    spread: i32 = 4,
    /// The most rectangles any one cell may flatten to.
    max_flat: u64 = 400,
    /// About a third of the rectangles lose a corner to a 45-degree cut
    /// (`Structure.polys`); false draws the same bytes as before it existed.
    slanted: bool = false,
};

/// The library for `spec`, in `arena`. Cell `i` is named `C<i>` and places
/// only cells below `i`.
pub fn generate(arena: Allocator, spec: Spec) Allocator.Error![]const gds.Structure {
    assert(spec.cells >= 1 and spec.cells <= 64);
    assert(spec.layers.len >= 1 and spec.feature >= 4 and spec.spread >= 1);
    // A cut half the shortest side (a quarter feature) deep is at least 1.
    assert(!spec.slanted or spec.feature >= 8);
    var rng: Rng = .init(spec.seed);
    const cells = try arena.alloc(gds.Structure, spec.cells);
    // Each cell's rough extent, for placing near it: the box of its rects.
    const extent = try arena.alloc([4]i32, spec.cells);
    // Each cell's flat rectangle count.
    const flat = try arena.alloc(u64, spec.cells);
    const f = spec.feature;
    const reach = spec.spread * f;
    for (cells, extent, flat, 0..) |*cell, *ext, *count, i| {
        const rect_count = rng.below(spec.max_rects + 1);
        count.* = rect_count;
        const rects = try arena.alloc(struct { u16, u16, [4]i32 }, rect_count);
        var polys: std.ArrayList(struct { u16, u16, []const [2]i32 }) = .empty;
        ext.* = .{ 0, 0, f, f };
        var kept: usize = 0;
        for (0..rects.len) |_| {
            const r = &rects[kept];
            const layer = spec.layers[@intCast(rng.below(spec.layers.len))];
            const x: i32 = @intCast(rng.range(-3 * f, 3 * f));
            const y: i32 = @intCast(rng.range(-3 * f, 3 * f));
            const w: i32 = @intCast(rng.range(@divTrunc(f, 4), 2 * f));
            const h: i32 = @intCast(rng.range(@divTrunc(f, 4), 2 * f));
            r.* = .{ layer[0], layer[1], .{ x, y, x + w, y + h } };
            ext.* = .{ @min(ext[0], x), @min(ext[1], y), @max(ext[2], x + w), @max(ext[3], y + h) };
            if (spec.slanted and rng.below(3) == 0) {
                try polys.append(arena, .{ layer[0], layer[1], try chamfered(arena, r[2]) });
            } else kept += 1;
        }
        const ref_count: u64 = if (i == 0) 0 else rng.below(spec.max_refs + 1);
        const refs = try arena.alloc(gds.Placement, ref_count);
        for (refs) |*p| {
            const child: usize = @intCast(rng.below(i));
            const ce = extent[child];
            const span_x = ce[2] - ce[0];
            const span_y = ce[3] - ce[1];
            p.* = .{
                .cell = try std.fmt.allocPrint(arena, "C{d}", .{child}),
                .reflect = rng.below(2) == 1,
                .quarter_turns = @intCast(rng.below(4)),
                .mag = if (rng.below(6) == 0) 2 else 1,
                .at = .{ @intCast(rng.range(-reach, reach)), @intCast(rng.range(-reach, reach)) },
            };
            if (rng.below(3) == 0) {
                const step_x = stepNear(&rng, span_x, f);
                const step_y = stepNear(&rng, span_y, f);
                // Mostly an axis-aligned lattice; sometimes skewed.
                const skew: i32 = if (rng.below(5) == 0) @intCast(rng.range(-f, f)) else 0;
                p.array = .{ .cols = @intCast(rng.range(1, 5)), .rows = @intCast(rng.range(1, 5)), .col_step = .{ step_x, skew }, .row_step = .{ skew, step_y } };
            }
            // The budget: drop the array, then fall back to `C0`.
            const copies: u64 = if (p.array) |a| @as(u64, a.cols) * a.rows else 1;
            if (count.* + copies * flat[child] > spec.max_flat) p.array = null;
            if (count.* + flat[child] > spec.max_flat) p.cell = "C0";
            const placed: usize = if (p.cell.len == 2 and p.cell[1] == '0') 0 else child;
            count.* += (if (p.array) |a| @as(u64, a.cols) * a.rows else 1) * flat[placed];
            ext.* = .{ @min(ext[0], p.at[0] - reach), @min(ext[1], p.at[1] - reach), @max(ext[2], p.at[0] + reach), @max(ext[3], p.at[1] + reach) };
        }
        assert(kept + polys.items.len == rects.len);
        cell.* = .{ .name = try std.fmt.allocPrint(arena, "C{d}", .{i}), .rects = rects[0..kept], .polys = polys.items, .refs = refs };
    }
    return cells;
}

// ---- private ----

/// Box `b` with its upper-right corner cut at 45 degrees, half its shorter
/// side deep: five vertices, counter-clockwise.
fn chamfered(arena: Allocator, b: [4]i32) Allocator.Error![]const [2]i32 {
    const cut = @divTrunc(@min(b[2] - b[0], b[3] - b[1]), 2);
    assert(cut >= 1 and b[0] < b[2] and b[1] < b[3]);
    return arena.dupe([2]i32, &.{ .{ b[0], b[1] }, .{ b[2], b[1] }, .{ b[2], b[3] - cut }, .{ b[2] - cut, b[3] }, .{ b[0], b[3] } });
}

/// An array step for a child `span` wide: abutting, overlapping, a small
/// gap, a wide gap, or zero (every element on one spot).
fn stepNear(rng: *Rng, span: i32, f: i32) i32 {
    assert(span >= 0 and f > 0);
    return switch (rng.below(6)) {
        0 => span,
        1 => @max(1, span - @as(i32, @intCast(rng.range(1, f)))),
        2 => span + @as(i32, @intCast(rng.range(1, f))),
        3 => span + 3 * f,
        4 => 0,
        else => -span - @as(i32, @intCast(rng.range(0, f))),
    };
}

// ---- tests ----

test "every placement names an earlier cell" {
    // Oracle: property. The library is acyclic by construction (children
    // first), every name resolves, no cell flattens past the budget (counted
    // here from the placements), and a seed gives the same library twice.
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const layers = [_][2]u16{ .{ 1, 0 }, .{ 2, 0 } };
    for (0..20) |seed| {
        const a = try generate(arena.allocator(), .{ .seed = seed, .cells = 8, .layers = &layers });
        const b = try generate(arena.allocator(), .{ .seed = seed, .cells = 8, .layers = &layers });
        var flat: [8]u64 = undefined;
        for (a, b, 0..) |ca, cb, i| {
            flat[i] = ca.rects.len;
            for (ca.refs) |p| {
                const child = try std.fmt.parseInt(usize, p.cell[1..], 10);
                flat[i] += (if (p.array) |arr| @as(u64, arr.cols) * arr.rows else 1) * flat[child];
            }
            try std.testing.expect(flat[i] <= 400 + 6);
            try std.testing.expectEqualStrings(ca.name, cb.name);
            try std.testing.expectEqual(ca.rects.len, cb.rects.len);
            for (ca.refs) |p| {
                const child = try std.fmt.parseInt(usize, p.cell[1..], 10);
                try std.testing.expect(child < i);
            }
        }
    }
}
