//! The interacting arrays of `testgen.tiles` run through GPurify for the
//! hierarchical suites: the construction (`tiles.counted`) is the oracle
//! for the number of findings per rule.
//!
//! Contents:
//! - `pub const tile_deck`, `pub const Counts`, `pub fn cellsOf(arena: Allocator, n: u16) Allocator.Error![]const gds.Structure`, `pub fn counted(n: u32) Counts`
//! - `pub const Found = struct`, `pub fn runTiles(a: Allocator, n: u16, mode: gpurify.hier_drc.Mode) !Found`,
//!   `pub fn runTile(a: Allocator, n: u16, tile: tiles.Tile, mode: gpurify.hier_drc.Mode) !Found`

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const gpurify = @import("gpurify");
const testgen = @import("testgen");
const gds = testgen.gds;
const tiles = testgen.tiles;
const gpa = testing.allocator;
const io = testing.io;

/// The two rules the construction counts.
pub const tile_deck = tiles.deck_text;

/// Findings per rule, by construction.
pub const Counts = tiles.Counts;

/// One run's findings: each as `rule x y`, sorted; the counts per rule;
/// whether the flat store was left out.
pub const Found = struct { names: []const []const u8, counts: Counts, flatless: bool };

/// The counted tile's `n` x `n` array (`tiles.cellsOf`).
pub fn cellsOf(arena: Allocator, n: u16) Allocator.Error![]const gds.Structure {
    return tiles.cellsOf(arena, n, .counted);
}

/// What the counted tile's `n` x `n` array reports.
pub fn counted(n: u32) Counts {
    return tiles.counted(n, .counted);
}

/// The counted tile's array checked in `mode` (`runTile`).
pub fn runTiles(a: Allocator, n: u16, mode: gpurify.hier_drc.Mode) !Found {
    return runTile(a, n, .counted, mode);
}

/// The `n` x `n` array of `tile` checked with `tile_deck` in `mode`, as
/// the CLI runs it.
pub fn runTile(a: Allocator, n: u16, tile: tiles.Tile, mode: gpurify.hier_drc.Mode) !Found {
    assert(n > 0);
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var bytes: std.ArrayList(u8) = .empty;
    try gds.writeLibrary(a, try tiles.cellsOf(a, n, tile), &bytes);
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
