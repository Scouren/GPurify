//! Every stream pair a layout draws that its deck neither declares nor
//! ignores, for the message that refuses the layout: the flattener stops at
//! the first. In: a parsed library and the deck's layers. Out: one row per
//! pair, ascending, with how much is on it and a cell that draws it. Runs
//! only on a layout already refused. No Rust source.
//!
//! Contents:
//! - `pub const UnknownLayer = struct`
//! - `pub fn unknownInto(arena: Allocator, lib: *const Library, layers: *const LayerTable, strings: *const StrTable, depth: LabelDepth, out: *std.ArrayList(UnknownLayer)) Allocator.Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const StrTable = geom.StrTable;
const Library = @import("gds/root.zig").Library;
const LayerTable = @import("deck/layers.zig").LayerTable;
const LabelDepth = @import("flatten.zig").LabelDepth;
const counting = @import("flat_count.zig");

/// One stream pair the deck does not know. Invariant: `shapes + texts > 0`,
/// `cells >= 1`.
pub const UnknownLayer = struct {
    /// GDS layer and datatype.
    stream: [2]u16,
    /// Shapes and texts on it, as the cells hold them, placements uncounted.
    shapes: u32 = 0,
    texts: u32 = 0,
    /// How many cells draw it, and the first of them in the file.
    cells: u32 = 0,
    cell: []const u8,
};

/// Appends one row per pair the flattener would refuse `lib` for, ascending
/// by layer and datatype: every shape's, and every text's that `depth`
/// places. Cell names are copied into `arena`.
pub fn unknownInto(arena: Allocator, lib: *const Library, layers: *const LayerTable, strings: *const StrTable, depth: LabelDepth, out: *std.ArrayList(UnknownLayer)) Allocator.Error!void {
    var roots: std.ArrayList(u32) = .empty;
    try counting.rootsInto(arena, lib, &roots);
    var found: std.AutoArrayHashMapUnmanaged([2]u16, UnknownLayer) = .empty;
    const elems = lib.elems.slice();
    const texts = lib.texts.slice();
    for (0..lib.cells.len) |c| {
        const cell = lib.cells.get(c);
        const name = strings.resolve(cell.name);
        var seen: std.AutoArrayHashMapUnmanaged([2]u16, void) = .empty;
        for (elems.items(.layer)[cell.elem_start..cell.elem_end], elems.items(.datatype)[cell.elem_start..cell.elem_end]) |l, d|
            if (try rowOf(arena, layers, &found, &seen, .{ l, d }, name)) |row| {
                row.shapes += 1;
            };
        if (depth == .top and std.mem.findScalar(u32, roots.items, @intCast(c)) == null) continue;
        for (texts.items(.layer)[cell.text_start..cell.text_end], texts.items(.texttype)[cell.text_start..cell.text_end]) |l, d|
            if (try rowOf(arena, layers, &found, &seen, .{ l, d }, name)) |row| {
                row.texts += 1;
            };
    }
    const before = out.items.len;
    try out.appendSlice(arena, found.values());
    std.mem.sortUnstable(UnknownLayer, out.items[before..], {}, streamLess);
    for (out.items[before..]) |row| assert(row.cells >= 1 and row.shapes + row.texts > 0);
}

// ---- private ----

/// `pair`'s row, new or not, counting the cell `name` once (`seen` holds
/// its pairs so far); null for a pair the deck declares or ignores.
fn rowOf(arena: Allocator, layers: *const LayerTable, found: *std.AutoArrayHashMapUnmanaged([2]u16, UnknownLayer), seen: *std.AutoArrayHashMapUnmanaged([2]u16, void), pair: [2]u16, name: []const u8) Allocator.Error!?*UnknownLayer {
    if (layers.ofStream(pair[0], pair[1]) != null or layers.isIgnored(pair[0], pair[1])) return null;
    const slot = try found.getOrPut(arena, pair);
    if (!slot.found_existing) slot.value_ptr.* = .{ .stream = pair, .cell = try arena.dupe(u8, name) };
    if (!(try seen.getOrPut(arena, pair)).found_existing) slot.value_ptr.cells += 1;
    assert(slot.value_ptr.cells >= 1);
    return slot.value_ptr;
}

fn streamLess(_: void, a: UnknownLayer, b: UnknownLayer) bool {
    return if (a.stream[0] != b.stream[0]) a.stream[0] < b.stream[0] else a.stream[1] < b.stream[1];
}
