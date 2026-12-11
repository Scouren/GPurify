//! An interacting array whose findings are counted by construction, for
//! the hierarchical suites: an `n` x `n` array of tile `T` on layer `a`
//! (1, 0), each tile a 20 nm bar 40 nm from a 100 nm square, and each
//! square 30 nm from the next tile's bar across x. Under `tile_deck`
//! (width >= 40 nm, space >= 50 nm) each tile has one width finding (its
//! bar) and one spacing finding (bar to square), and each pair of
//! neighbours across x one more spacing finding; rows are 200 nm apart,
//! past the spacing limit. Every element is within the spacing halo of
//! its x neighbours, so none is isolated.
//!
//! Contents:
//! - `pub const tile_deck`, `pub const pitch_x`, `pub const pitch_y`
//! - `pub fn cellsOf(arena: Allocator, n: u16) Allocator.Error![]const gds.Structure`
//! - `pub const Counts = struct { width, space }`, `pub fn counted(n: u32) Counts`
//! - `pub const Found = struct`, `pub fn runTiles(a: Allocator, n: u16, mode: gpurify.hier_drc.Mode) !Found`

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const gpurify = @import("gpurify");
const gds = @import("testgen").gds;
const gpa = testing.allocator;
const io = testing.io;

/// The two rules the construction counts.
pub const tile_deck =
    \\grid 1nm
    \\layer a = gds(1, 0)
    \\rule a.width width(a) >= 40nm
    \\rule a.space space(a) >= 50nm
    \\
;

/// The array's column step: the square (60..160) is 30 nm short of the
/// next bar (190).
pub const pitch_x = 190;

/// The array's row step: 200 nm between rows of 100 nm shapes.
pub const pitch_y = 300;

/// Findings per rule, by construction.
pub const Counts = struct { width: u64, space: u64 };

/// One run's findings: each as `rule x y`, sorted; the counts per rule;
/// whether the flat store was left out.
pub const Found = struct { names: []const []const u8, counts: Counts, flatless: bool };

/// The tile and a top placing it as one `n` x `n` array at the origin.
pub fn cellsOf(arena: Allocator, n: u16) Allocator.Error![]const gds.Structure {
    assert(n > 0);
    const refs = try arena.alloc(gds.Placement, 1);
    refs[0] = .{ .cell = "T", .array = .{ .cols = n, .rows = n, .col_step = .{ pitch_x, 0 }, .row_step = .{ 0, pitch_y } } };
    const cells = try arena.alloc(gds.Structure, 2);
    cells[0] = .{ .name = "T", .rects = &.{ .{ 1, 0, .{ 0, 0, 20, 100 } }, .{ 1, 0, .{ 60, 0, 160, 100 } } } };
    cells[1] = .{ .name = "TOP", .refs = refs };
    assert(cells.len == 2);
    return cells;
}

/// What an `n` x `n` array reports: a width finding per tile, a spacing
/// finding per tile and one per pair of x neighbours (`n` rows of `n - 1`).
pub fn counted(n: u32) Counts {
    assert(n > 0);
    const nn: u64 = @as(u64, n) * n;
    const c: Counts = .{ .width = nn, .space = nn + @as(u64, n) * (n - 1) };
    assert(c.space >= c.width);
    return c;
}

/// The `n` x `n` array checked with `tile_deck` in `mode`, as the CLI runs it.
pub fn runTiles(a: Allocator, n: u16, mode: gpurify.hier_drc.Mode) !Found {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var bytes: std.ArrayList(u8) = .empty;
    try gds.writeLibrary(a, try cellsOf(a, n), &bytes);
    try tmp.dir.writeFile(io, .{ .sub_path = "t.gds", .data = bytes.items });
    try tmp.dir.writeFile(io, .{ .sub_path = "t.deck", .data = tile_deck });
    var run_arena: std.heap.ArenaAllocator = .init(gpa);
    defer run_arena.deinit();
    var diag: gpurify.RunDiagnostic = .{};
    const r = try gpurify.run(gpa, run_arena.allocator(), io, tmp.dir, .{ .layout = "t.gds", .deck = "t.deck" }, .{ .checks = .{ .drc = true }, .drc_mode = mode }, &.{}, &diag);
    for (r.outputs.runs.items) |run| try testing.expect(run.outcome == .ran);
    const v = &r.outputs.violations;
    const names = try a.alloc([]const u8, v.len());
    var counts: Counts = .{ .width = 0, .space = 0 };
    for (names, v.rule.items, v.at.items) |*name, id, p| {
        const rule = r.loaded.strings.resolve(id);
        name.* = try std.fmt.allocPrint(a, "{s} {d} {d}", .{ rule, p.x, p.y });
        if (std.mem.eql(u8, rule, "a.width")) counts.width += 1 else counts.space += 1;
    }
    std.mem.sortUnstable([]const u8, names, {}, lessName);
    return .{ .names = names, .counts = counts, .flatless = r.loaded.hierarchy != null };
}

// ---- private ----

fn lessName(_: void, x: []const u8, y: []const u8) bool {
    return std.mem.order(u8, x, y) == .lt;
}
