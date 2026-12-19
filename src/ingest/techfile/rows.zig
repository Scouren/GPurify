//! The row writes both readers share: a layer, a via or a table appended
//! to a `Technology` with every column it does not state NaN or `none`;
//! a number, a table's grid checked; and the layers put bottom-up. In:
//! a reader's values. Out: the table's rows. No citation.
//!
//! Contents:
//! - `pub fn pushLayer(arena: Allocator, t: *Technology, name: []const u8, kind: Kind) Allocator.Error!u32`
//! - `pub fn pushVia(arena: Allocator, t: *Technology, name: []const u8) Allocator.Error!u32`
//! - `pub fn pushTable(arena: Allocator, t: *Technology, x: []const f64, y: []const f64, values: []const f64) Allocator.Error!u32`
//! - `pub fn number(text: []const u8) ?f64`, `pub fn ascending(grid: []const f64) bool`
//! - `pub fn sortBottomUp(arena: Allocator, t: *Technology) Allocator.Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const root = @import("root.zig");
const Technology = root.Technology;
const Kind = root.Kind;
const none = root.none;

const nan = std.math.nan(f64);

/// Appends a layer row of `kind`, every value NaN and no table; returns
/// its row.
pub fn pushLayer(arena: Allocator, t: *Technology, name: []const u8, kind: Kind) Allocator.Error!u32 {
    const row = t.layerCount();
    try t.layer_name.append(arena, name);
    try t.layer_kind.append(arena, kind);
    inline for (.{ &t.bottom_um, &t.thickness_um, &t.er, &t.wmin_um, &t.smin_um, &t.rpsq_ohm, &t.rho_ohm_um }) |col| try col.append(arena, nan);
    try t.etch_table.append(arena, none);
    try t.rho_table.append(arena, none);
    assert(t.rho_table.items.len == t.layer_name.items.len);
    return row;
}

/// Appends a via row joining no layer yet, every value NaN; returns its row.
pub fn pushVia(arena: Allocator, t: *Technology, name: []const u8) Allocator.Error!u32 {
    const row = t.viaCount();
    try t.via_name.append(arena, name);
    try t.via_from.append(arena, none);
    try t.via_to.append(arena, none);
    try t.via_rpv_ohm.append(arena, nan);
    try t.via_area_um2.append(arena, nan);
    try t.via_rpv_table.append(arena, none);
    return row;
}

/// Appends a table over `x` (and `y`, empty for one axis) holding
/// `values`, row-major by `x`; returns its row.
pub fn pushTable(arena: Allocator, t: *Technology, x: []const f64, y: []const f64, values: []const f64) Allocator.Error!u32 {
    assert(x.len > 0 and values.len == x.len * @max(1, y.len));
    const row: u32 = @intCast(t.table_start.items.len);
    try t.table_start.append(arena, @intCast(t.numbers.items.len));
    try t.table_x_len.append(arena, @intCast(x.len));
    try t.table_y_len.append(arena, @intCast(y.len));
    try t.numbers.appendSlice(arena, x);
    try t.numbers.appendSlice(arena, y);
    try t.numbers.appendSlice(arena, values);
    return row;
}

/// A finite decimal number, or null.
pub fn number(text: []const u8) ?f64 {
    const v = std.fmt.parseFloat(f64, text) catch return null;
    return if (std.math.isFinite(v)) v else null;
}

/// Whether a table's grid is non-empty, at or above zero and strictly
/// ascending.
pub fn ascending(grid: []const f64) bool {
    if (grid.len == 0 or !(grid[0] >= 0.0)) return false;
    for (grid[0 .. grid.len - 1], grid[1..]) |a, b| if (!(b > a)) return false;
    return true;
}

/// Puts the layer rows in ascending order of their bottoms, a tie kept
/// in the order read, and renumbers the vias' layers to match.
pub fn sortBottomUp(arena: Allocator, t: *Technology) Allocator.Error!void {
    const n = t.layerCount();
    const order = try arena.alloc(u32, n);
    for (order, 0..) |*o, i| o.* = @intCast(i);
    std.mem.sort(u32, order, t, struct {
        fn less(tech: *Technology, a: u32, b: u32) bool {
            return tech.bottom_um.items[a] < tech.bottom_um.items[b];
        }
    }.less);
    inline for (.{ "layer_name", "layer_kind", "bottom_um", "thickness_um", "er", "wmin_um", "smin_um", "rpsq_ohm", "rho_ohm_um", "etch_table", "rho_table" }) |field| {
        const col = @field(t, field).items;
        const copy = try arena.dupe(@TypeOf(col[0]), col);
        for (order, col) |from, *to| to.* = copy[from];
    }
    const new_of = try arena.alloc(u32, n);
    for (order, 0..) |from, to| new_of[from] = @intCast(to);
    for (t.via_from.items, t.via_to.items) |*from, *to| {
        if (from.* != none) from.* = new_of[from.*];
        if (to.* != none) to.* = new_of[to.*];
    }
}

// ---- tests ----

test "sortBottomUp orders rows by bottom and renumbers the vias" {
    // Oracle: construct-from-answer. Rows read top-down (bottoms 2, 0, 1)
    // come out 0, 1, 2; a via from row 2 (bottom 1) to row 0 (bottom 2)
    // reads from 1 to 2 after.
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var t: Technology = .{};
    for ([_][]const u8{ "top", "low", "mid" }, [_]f64{ 2, 0, 1 }) |name, b| {
        const row = try pushLayer(arena, &t, name, .conductor);
        t.bottom_um.items[row] = b;
    }
    const via = try pushVia(arena, &t, "v");
    t.via_from.items[via] = 2;
    t.via_to.items[via] = 0;
    try sortBottomUp(arena, &t);
    try std.testing.expectEqualStrings("low", t.layer_name.items[0]);
    try std.testing.expectEqualStrings("mid", t.layer_name.items[1]);
    try std.testing.expectEqualStrings("top", t.layer_name.items[2]);
    try std.testing.expectEqual(@as(u32, 1), t.via_from.items[0]);
    try std.testing.expectEqual(@as(u32, 2), t.via_to.items[0]);
    try std.testing.expect(ascending(&.{ 0, 0.1, 0.2 }));
    try std.testing.expect(!ascending(&.{ 0.1, 0.1 }));
    try std.testing.expect(!ascending(&.{}));
}
