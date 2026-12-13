//! An interacting array whose DRC findings are known by construction: an
//! `n` x `n` array of one tile on layer `a` (1, 0), for the hierarchical
//! suites and the array rows of `bench-e2e`. In: `n` and a `Tile`. Out:
//! the GDSII structures, the deck and KLayout script of its two rules
//! (width >= 40 nm, space >= 50 nm), and the findings each rule reports.
//!
//! A tile is a bar and a square 100 nm tall, the bar left of the square;
//! the next tile's bar is `gap_out` right of the square, and rows are
//! 300 nm apart (200 nm between shapes, past the spacing limit). Every
//! element is within the spacing halo of its x neighbours, so no element
//! is isolated.
//! - `.counted`: a 20 nm bar 40 nm from the square, 30 nm to the next bar:
//!   a width finding and a spacing finding per tile, and a spacing finding
//!   per pair of x neighbours.
//! - `.quiet`: a 40 nm bar 50 nm from the square, 50 nm to the next bar:
//!   every gap exactly at the limit, so the elements interact (the halo
//!   reaches) and nothing is reported.
//!
//! Contents:
//! - `pub const Tile = enum { counted, quiet }`, `pub const deck_text`, `pub const klayout_script`
//! - `pub fn pitchX(tile: Tile) i32`, `pub const pitch_y`
//! - `pub fn cellsOf(arena: Allocator, n: u16, tile: Tile) Allocator.Error![]const gds.Structure`
//! - `pub const Counts = struct { width, space }`, `pub fn counted(n: u32, tile: Tile) Counts`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const gds = @import("gds.zig");

/// Which tile the array repeats (module doc).
pub const Tile = enum { counted, quiet };

/// The two rules the construction counts.
pub const deck_text =
    \\grid 1nm
    \\layer a = gds(1, 0)
    \\rule a.width width(a) >= 40nm
    \\rule a.space space(a) >= 50nm
    \\
;

/// `deck_text`'s two rules for KLayout (`-rd input=`, `report=`, `mode=`,
/// `threads=`), its markers flattened to the top's frame. `mode` is `deep`
/// or `flat`.
pub const klayout_script =
    \\source($input)
    \\report("tiles", $report)
    \\$mode == "deep" ? deep : flat
    \\threads($threads.to_i)
    \\a = input(1, 0)
    \\a.width(40.nm).flatten.output("a.width")
    \\a.space(50.nm).flatten.output("a.space")
    \\
;

/// The array's row step: 200 nm between rows of 100 nm shapes.
pub const pitch_y = 300;

/// Findings per rule.
pub const Counts = struct { width: u64, space: u64 };

/// The column step: the square's right edge plus the gap to the next bar
/// (30 nm counted, 50 nm quiet).
pub fn pitchX(tile: Tile) i32 {
    const e = edges(tile);
    const p = e[2] + @as(i32, if (tile == .counted) 30 else 50);
    assert(p > e[2]);
    return p;
}

/// The tile `T` and a top `TOP` placing it as one `n` x `n` array at the
/// origin.
pub fn cellsOf(arena: Allocator, n: u16, tile: Tile) Allocator.Error![]const gds.Structure {
    assert(n > 0);
    const e = edges(tile);
    const rects = try arena.dupe(struct { u16, u16, [4]i32 }, &.{ .{ 1, 0, .{ 0, 0, e[0], 100 } }, .{ 1, 0, .{ e[1], 0, e[2], 100 } } });
    const refs = try arena.alloc(gds.Placement, 1);
    refs[0] = .{ .cell = "T", .array = .{ .cols = n, .rows = n, .col_step = .{ pitchX(tile), 0 }, .row_step = .{ 0, pitch_y } } };
    const cells = try arena.alloc(gds.Structure, 2);
    cells[0] = .{ .name = "T", .rects = rects };
    cells[1] = .{ .name = "TOP", .refs = refs };
    assert(cells.len == 2);
    return cells;
}

/// What an `n` x `n` array of `tile` reports (module doc): counted, a
/// width finding per tile and a spacing finding per tile and per pair of
/// x neighbours (`n` rows of `n - 1`); quiet, nothing.
pub fn counted(n: u32, tile: Tile) Counts {
    assert(n > 0);
    if (tile == .quiet) return .{ .width = 0, .space = 0 };
    const nn: u64 = @as(u64, n) * n;
    const c: Counts = .{ .width = nn, .space = nn + @as(u64, n) * (n - 1) };
    assert(c.space >= c.width);
    return c;
}

// ---- private ----

/// The bar's right edge, the square's left and right edges: `x` of the
/// three, the bar starting at 0.
fn edges(tile: Tile) [3]i32 {
    return switch (tile) {
        .counted => .{ 20, 60, 160 },
        .quiet => .{ 40, 90, 190 },
    };
}
