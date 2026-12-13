//! Synthetic DRC layouts whose report is known by construction, at any size
//! from 10^3 to past the flat cap. In: a `Spec` (seed, target flat shape
//! count). Out: a `Synth`: a hierarchical GDSII library (a tile placed by
//! AREF into blocks, blocks by AREF and SREF into the top), its flat shape
//! count, and the list of injected violations, one marker box per finding
//! the deck (`scripts.deckText`) must report. The generator never measures
//! geometry: each marker is where it drew a defect, which is what makes the
//! list an oracle for the checker and for KLayout.
//!
//! The clean background holds every rule with margin: a 400 nm met1 square
//! per 1000 nm tile (600 nm apart, width 400, area 160000 nm²) with a
//! 200 nm via 100 nm inside it, and a density per block window of 0.12 to
//! 0.16 against the deck's 0.08 to 0.5. A defect block replaces one block:
//! a 4 x 4 tile hole holding one width, spacing, enclosure or area defect
//! at least 800 nm from every other shape, an empty block (a window under
//! the minimum density) or a dense block (over the maximum): a tile array
//! of 800 nm squares 200 nm apart, or, with `Spec.wide_fill`, one square
//! filling the block, which makes the layer's widest rectangle a block
//! wide.
//!
//! Contents:
//! - `pub const scripts`: `deckText`, `localDeckText`, `klayoutScript`, `klayoutLocalScript`, `readLyrdb` (synth/scripts.zig)
//! - `pub const answer`: `Kind`, the deck's limits, `Found`, `markerOf`, `expectedNames`,
//!   `foundNames` (synth/answer.zig)
//! - `pub const Spec = struct { seed, shapes, wide_fill }`, `pub const pitch`
//! - `pub const Synth = struct`, `pub const Transform = struct`, `Transform.point`, `Transform.box`
//! - `pub fn generate(arena: Allocator, spec: Spec) Allocator.Error!Synth`
//! - `pub fn transformed(arena: Allocator, s: *const Synth, t: Transform) Allocator.Error!Synth`
//! - `pub fn writeGds(gpa: Allocator, s: *const Synth, out: *std.ArrayList(u8)) gds.Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Bbox = geom.Bbox;
const gds = @import("../gds.zig");
const Rng = @import("../rng.zig").Rng;
pub const scripts = @import("scripts.zig");
pub const answer = @import("answer.zig");
const Kind = answer.Kind;
const limit_width = answer.limit_width;
const limit_space = answer.limit_space;
const limit_enclosure = answer.limit_enclosure;
const limit_area = answer.limit_area;

/// What to build: one seed fixes every byte; `shapes` is the flat polygon
/// count aimed at (the result is within a few percent, `Synth.flat_shapes`
/// exact).
pub const Spec = struct {
    seed: u64,
    shapes: u64,
    /// Draw a dense block as one block-filling square instead of a tile array.
    wide_fill: bool = false,
};

/// Tile pitch in nm; the database unit is 1 nm.
pub const pitch: i32 = 1000;
/// A built layout and its answer. Every slice lives in the generating
/// arena; the struct must not outlive it.
pub const Synth = struct {
    /// The library, children before parents; the last cell is the only root.
    cells: []const gds.Structure,
    /// The injected violations, one row each: the rule kind and the box
    /// (inclusive, nm) its report point must fall in. Rows ascend by kind.
    kind: []const Kind,
    box: []const Bbox,
    /// Polygons the library flattens to, counted from what was placed.
    flat_shapes: u64,
    /// The boundary layer's box: the die every density window starts from.
    die: Bbox,
    /// Density window side and step, in nm: one block.
    window: i64,
    /// Blocks along each side of the die.
    blocks: u32,
};

/// A placement of the whole layout under a new root, as GDSII applies it:
/// reflect about x, then turn counter-clockwise, then move.
pub const Transform = struct {
    reflect: bool = false,
    quarter_turns: u2 = 0,
    offset: [2]i32 = .{ 0, 0 },

    pub fn point(t: Transform, x: i64, y: i64) [2]i64 {
        var p: [2]i64 = .{ x, if (t.reflect) -y else y };
        for (0..t.quarter_turns) |_| {
            const turned: [2]i64 = .{ -p[1], p[0] };
            p = turned;
        }
        return .{ p[0] + t.offset[0], p[1] + t.offset[1] };
    }

    pub fn box(t: Transform, b: Bbox) Bbox {
        const a = t.point(b.xlo, b.ylo);
        const c = t.point(b.xhi, b.yhi);
        return .{ .xlo = @min(a[0], c[0]), .ylo = @min(a[1], c[1]), .xhi = @max(a[0], c[0]), .yhi = @max(a[1], c[1]) };
    }
};

/// One rectangle of a `gds.Structure`: layer, datatype, `[xlo, ylo, xhi, yhi]`.
const Rect = @typeInfo(@FieldType(gds.Structure, "rects")).pointer.child;

const m1: u16 = 1;
const v1: u16 = 2;
const boundary: u16 = 3;
/// The tile's met1 square and via, inside `[0, pitch)²`.
const square = [4]i32{ 300, 300, 700, 700 };
const via = [4]i32{ 400, 400, 600, 600 };
/// A defect block's hole is `hole` x `hole` tiles.
const hole: u32 = 4;
/// Tiles per block side, and blocks per die side at the least.
const min_tiles: u32 = 8;
const max_tiles: u32 = 100;
const min_blocks: u32 = 4;
/// No slot holds a defect: a clean block.
const no_defect = std.math.maxInt(u32);

/// Builds the layout `spec` asks for into `arena` (module doc).
pub fn generate(arena: Allocator, spec: Spec) Allocator.Error!Synth {
    assert(spec.shapes > 0);
    const target: f64 = @floatFromInt(spec.shapes);
    const t: u32 = @intFromFloat(std.math.clamp(@round(@sqrt(target / 32.0)), min_tiles, max_tiles));
    const per_block: f64 = @floatFromInt(2 * t * t);
    const nb: u32 = @max(min_blocks, @as(u32, @intFromFloat(@round(@sqrt(target / per_block)))));
    const side: i32 = @intCast(@as(i64, t) * pitch);
    assert(@as(i64, nb) * side < std.math.maxInt(i32));
    var rng: Rng = .init(spec.seed);

    // Which defects, and in which block slots.
    var kinds: std.ArrayList(Kind) = .empty;
    for (std.enums.values(Kind)) |k| try kinds.appendNTimes(arena, k, 1 + rng.below(2));
    const slots = try arena.alloc(u32, nb * nb);
    for (slots, 0..) |*s, i| s.* = @intCast(i);
    rng.shuffle(u32, slots);
    assert(kinds.items.len <= slots.len);
    const defect_at = try arena.alloc(u32, nb * nb);
    @memset(defect_at, no_defect);
    for (kinds.items, 0..) |_, d| defect_at[slots[d]] = @intCast(d);

    // Shared cells: the tile, the clean block, the dense block.
    var cells: std.ArrayList(gds.Structure) = .empty;
    try cells.append(arena, .{ .name = "TILE", .rects = try arena.dupe(Rect, &.{ .{ m1, 0, square }, .{ v1, 0, via } }) });
    try cells.append(arena, .{ .name = "BLOCK", .refs = try arena.dupe(gds.Placement, &.{tileArray(0, 0, t, t)}) });
    // The fill tile only under an array of it: an unplaced cell is a second root.
    if (!spec.wide_fill) try cells.append(arena, .{ .name = "FILL", .rects = try arena.dupe(Rect, &.{.{ m1, 0, .{ 100, 100, pitch - 100, pitch - 100 } }}) });
    try cells.append(arena, if (spec.wide_fill)
        .{ .name = "DENSE", .rects = try arena.dupe(Rect, &.{.{ m1, 0, .{ 300, 300, side - 300, side - 300 } }}) }
    else
        .{ .name = "DENSE", .refs = try arena.dupe(gds.Placement, &.{.{ .cell = "FILL", .array = .{ .cols = @intCast(t), .rows = @intCast(t), .col_step = .{ pitch, 0 }, .row_step = .{ 0, pitch } } }}) });
    const clean_shapes: u64 = 2 * @as(u64, t) * t;
    var flat: u64 = 1; // the boundary rectangle

    // One cell per hole defect; one marker per defect of every kind.
    const box = try arena.alloc(Bbox, kinds.items.len);
    const cell_of = try arena.alloc([]const u8, kinds.items.len);
    const h0: u32 = (t - hole) / 2;
    for (kinds.items, box, cell_of, 0..) |k, *b, *cell, d| {
        const slot = slots[d];
        const ox: i64 = @as(i64, slot % nb) * side;
        const oy: i64 = @as(i64, slot / nb) * side;
        switch (k) {
            .density_low => {
                cell.* = "";
                b.* = .{ .xlo = ox, .ylo = oy, .xhi = ox + side, .yhi = oy + side };
            },
            .density_high => {
                cell.* = "DENSE";
                b.* = .{ .xlo = ox, .ylo = oy, .xhi = ox + side, .yhi = oy + side };
                flat += if (spec.wide_fill) 1 else @as(u64, t) * t;
            },
            .width, .space, .enclosure, .area => {
                const hx: i32 = @intCast(h0 * @as(u32, @intCast(pitch)));
                var rects: std.ArrayList(Rect) = .empty;
                const marker = try holeDefect(arena, &rng, k, hx, &rects);
                cell.* = try std.fmt.allocPrint(arena, "D{d}", .{d});
                try cells.append(arena, .{ .name = cell.*, .rects = rects.items, .refs = try holeArrays(arena, t, h0) });
                b.* = .{ .xlo = ox + marker[0], .ylo = oy + marker[1], .xhi = ox + marker[2], .yhi = oy + marker[3] };
                flat += clean_shapes - 2 * hole * hole + @as(u64, rects.items.len);
            },
        }
    }

    // The top: the boundary, then each row of slots as runs of clean
    // blocks (one AREF per run) between the defect slots.
    var refs: std.ArrayList(gds.Placement) = .empty;
    for (0..nb) |row| {
        const r: u32 = @intCast(row);
        var c: u32 = 0;
        while (c < nb) {
            const at: [2]i32 = .{ @intCast(@as(i64, c) * side), @intCast(@as(i64, r) * side) };
            const d = defect_at[r * nb + c];
            if (d != no_defect) {
                if (cell_of[d].len != 0) try refs.append(arena, .{ .cell = cell_of[d], .at = at });
                c += 1;
                continue;
            }
            var run: u32 = 1;
            while (c + run < nb and defect_at[r * nb + c + run] == no_defect) run += 1;
            try refs.append(arena, .{ .cell = "BLOCK", .at = at, .array = .{ .cols = @intCast(run), .rows = 1, .col_step = .{ side, 0 }, .row_step = .{ 0, side } } });
            flat += clean_shapes * run;
            c += run;
        }
    }
    const die_side: i32 = @intCast(@as(i64, nb) * side);
    try cells.append(arena, .{ .name = "TOP", .rects = try arena.dupe(Rect, &.{.{ boundary, 0, .{ 0, 0, die_side, die_side } }}), .refs = refs.items });
    return .{
        .cells = cells.items,
        .kind = kinds.items,
        .box = box,
        .flat_shapes = flat,
        .die = .{ .xlo = 0, .ylo = 0, .xhi = die_side, .yhi = die_side },
        .window = side,
        .blocks = nb,
    };
}

/// `s` placed under a new root by `t`: the same cells, one more on top, the
/// markers and the die moved with it. The deck and windows stay valid,
/// since the die is square and a whole number of windows on each side.
pub fn transformed(arena: Allocator, s: *const Synth, t: Transform) Allocator.Error!Synth {
    const cells = try arena.alloc(gds.Structure, s.cells.len + 1);
    @memcpy(cells[0..s.cells.len], s.cells);
    const root = s.cells[s.cells.len - 1].name;
    cells[s.cells.len] = .{ .name = "MOVED", .refs = try arena.dupe(gds.Placement, &.{.{ .cell = root, .reflect = t.reflect, .quarter_turns = t.quarter_turns, .at = t.offset }}) };
    const box = try arena.alloc(Bbox, s.box.len);
    for (box, s.box) |*to, from| to.* = t.box(from);
    var out = s.*;
    out.cells = cells;
    out.box = box;
    out.die = t.box(s.die);
    return out;
}

/// The library as GDSII bytes, appended to `out`.
pub fn writeGds(gpa: Allocator, s: *const Synth, out: *std.ArrayList(u8)) gds.Error!void {
    return gds.writeLibrary(gpa, s.cells, out);
}

// ---- private ----

/// `cols` x `rows` tiles from tile `(x0, y0)`, as one AREF.
fn tileArray(x0: u32, y0: u32, cols: u32, rows: u32) gds.Placement {
    assert(cols > 0 and rows > 0);
    assert(cols <= max_tiles and rows <= max_tiles);
    return .{ .cell = "TILE", .at = .{ @intCast(x0 * @as(u32, @intCast(pitch))), @intCast(y0 * @as(u32, @intCast(pitch))) }, .array = .{ .cols = @intCast(cols), .rows = @intCast(rows), .col_step = .{ pitch, 0 }, .row_step = .{ 0, pitch } } };
}

/// A `t` x `t` tile block less the `hole` x `hole` tiles from `(h0, h0)`:
/// the rows below and above the hole, then its left and right sides.
fn holeArrays(arena: Allocator, t: u32, h0: u32) Allocator.Error![]const gds.Placement {
    assert(h0 > 0 and h0 + hole < t);
    const past = h0 + hole;
    return arena.dupe(gds.Placement, &.{
        tileArray(0, 0, t, h0),
        tileArray(0, past, t, t - past),
        tileArray(0, h0, h0, hole),
        tileArray(past, h0, t - past, hole),
    });
}

/// One defect of kind `k` drawn into `rects`, in block coordinates, inside
/// the hole whose lower-left is `(hx, hx)`: everything within
/// `[hx + 500, hx + 3500]²`, at least 800 nm from the nearest tile square.
/// Returns the marker box the finding's point must fall in.
fn holeDefect(arena: Allocator, rng: *Rng, k: Kind, hx: i32, rects: *std.ArrayList(Rect)) Allocator.Error![4]i64 {
    const c = hx + 2000; // the hole's centre
    const marker: [4]i32 = switch (k) {
        // A bar narrower than the limit, long enough to keep its area.
        .width => blk: {
            const w: i32 = @intCast(rng.range(40, limit_width - 4));
            const r = [4]i32{ c - 500, c - 1500, c - 500 + w, c + 1500 };
            try rects.append(arena, .{ m1, 0, r });
            break :blk r;
        },
        // Two 400 nm squares facing across a gap under the limit.
        .space => blk: {
            const g: i32 = @intCast(rng.range(30, limit_space - 4));
            try rects.append(arena, .{ m1, 0, .{ c - 400, c - 200, c, c + 200 } });
            try rects.append(arena, .{ m1, 0, .{ c + g, c - 200, c + g + 400, c + 200 } });
            break :blk .{ c, c - 200, c + g, c + 200 };
        },
        // A via whose left side sits closer than the limit to its metal's.
        .enclosure => blk: {
            const e: i32 = @intCast(rng.range(3, limit_enclosure - 4));
            const host = [4]i32{ c - 300, c - 300, c + 300, c + 300 };
            try rects.append(arena, .{ m1, 0, host });
            try rects.append(arena, .{ v1, 0, .{ host[0] + e, c - 100, host[0] + e + 200, c + 100 } });
            break :blk host;
        },
        // A square wide enough to pass width, too small to pass area.
        .area => blk: {
            const a: i32 = @intCast(rng.range(limit_width + 10, 191));
            assert(@as(i64, a) * a < limit_area);
            const r = [4]i32{ c, c, c + a, c + a };
            try rects.append(arena, .{ m1, 0, r });
            break :blk r;
        },
        .density_low, .density_high => unreachable,
    };
    return .{ marker[0], marker[1], marker[2], marker[3] };
}

// ---- tests ----

test "Transform.point: reflect about x, then quarter turns counter-clockwise, then move" {
    // Oracle: hand-worked: (1, 2) turned once is (-2, 1), twice (-1, -2),
    // three times (2, -1); reflected first it is (1, -2), then turned once
    // (2, 1). A turn computed in place would give (-2, -2).
    const cases = [_]struct { Transform, [2]i64 }{
        .{ .{}, .{ 1, 2 } },
        .{ .{ .quarter_turns = 1 }, .{ -2, 1 } },
        .{ .{ .quarter_turns = 2 }, .{ -1, -2 } },
        .{ .{ .quarter_turns = 3 }, .{ 2, -1 } },
        .{ .{ .reflect = true }, .{ 1, -2 } },
        .{ .{ .reflect = true, .quarter_turns = 1, .offset = .{ 10, 20 } }, .{ 12, 21 } },
    };
    for (cases) |c| try std.testing.expectEqual(c[1], c[0].point(1, 2));
}
