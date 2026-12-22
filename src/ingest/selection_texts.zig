//! The texts selections read (`with_text`, `without_text`,
//! `texts_outside`), apart from the net labels: a parsed `Library` and the
//! deck's `LayerTable` → which `TEXT`s a selection reads, how many each
//! cell flattens to, and each cell's own in its frame. A selection reads
//! every cell's texts, or the roots' alone, as
//! `LayerTable.select_text_depth` says; `layout text_depth` speaks of
//! labels only, and no text here ever names a net.
//!
//! Contents:
//! - `pub const CellTexts = struct`, `CellTexts.deinit(t: *CellTexts, gpa: Allocator) void`, `CellTexts.of(t: *const CellTexts, cell: u32) [2]u32`
//! - `pub fn reads(layers: *const LayerTable, derived: LayerId, text_layer: LayerId, text: []const u8) bool`
//! - `pub fn chosenInto(gpa: Allocator, lib: *const Library, layers: *const LayerTable, strings: *const StrTable, out: *std.ArrayList(bool)) Allocator.Error!void`
//! - `pub fn belowInto(gpa: Allocator, lib: *const Library, chosen: []const bool, out: *std.ArrayList(u64)) Allocator.Error!void`
//! - `pub fn cellTextsInto(gpa: Allocator, lib: *const Library, layers: *const LayerTable, strings: *const StrTable, out: *CellTexts) Allocator.Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const LayerId = geom.LayerId;
const StrTable = geom.StrTable;
const Library = @import("gds/root.zig").Library;
const LayerTable = @import("deck/layers.zig").LayerTable;
const PlacedLabel = @import("provenance.zig").PlacedLabel;
const counting = @import("flat_count.zig");
const glob = @import("glob.zig");

/// Each cell's own texts a selection reads, in the cell's frame, as CSR.
/// Invariant: `start` is one longer than the library's cells.
pub const CellTexts = struct {
    placed: std.MultiArrayList(PlacedLabel) = .empty,
    start: std.ArrayList(u32) = .empty,

    pub fn deinit(t: *CellTexts, gpa: Allocator) void {
        t.placed.deinit(gpa);
        t.start.deinit(gpa);
    }

    /// Cell `cell`'s rows of `placed`: `[first, past]`.
    pub fn of(t: *const CellTexts, cell: u32) [2]u32 {
        assert(cell + 1 < t.start.items.len);
        return .{ t.start.items[cell], t.start.items[cell + 1] };
    }
};

/// Whether derived layer `derived` of `layers` selects by the text `text`
/// on `text_layer`: a `with_text` whose pattern matches it, or a
/// `texts_outside` of that layer. False for any other operation.
pub fn reads(layers: *const LayerTable, derived: LayerId, text_layer: LayerId, text: []const u8) bool {
    const operands = layers.operands(derived);
    return switch (layers.op(derived).?) {
        .texts_outside => operands[0] == text_layer,
        .with_text => |w| operands[1] == text_layer and
            if (w.any_case) glob.globMatchesAnyCase(layers.text(w.text), text) else glob.globMatches(layers.text(w.text), text),
        else => false, // else: no other operation reads texts (`DerivedOp`)
    };
}

/// Per text of `lib` into `out` (cleared and refilled), whether a
/// selection of `layers` reads it; empty when the deck selects by no text.
pub fn chosenInto(gpa: Allocator, lib: *const Library, layers: *const LayerTable, strings: *const StrTable, out: *std.ArrayList(bool)) Allocator.Error!void {
    out.clearRetainingCapacity();
    var readers: std.ArrayList(LayerId) = .empty;
    defer readers.deinit(gpa);
    for (layers.derived_ops.items, layers.derived_start..) |op, i| switch (op) {
        .with_text, .texts_outside => try readers.append(gpa, @fromBackingInt(@as(u16, @intCast(i)))),
        else => {}, // else: reads no text (`reads`)
    };
    if (readers.items.len == 0) return;
    const texts = lib.texts.slice();
    try out.ensureTotalCapacity(gpa, texts.len);
    for (texts.items(.layer), texts.items(.texttype), texts.items(.string)) |l, t, name| {
        const on = layers.ofStream(l, t);
        out.appendAssumeCapacity(on != null and for (readers.items) |r| {
            if (reads(layers, r, on.?, strings.resolve(name))) break true;
        } else false);
    }
    assert(out.items.len == lib.texts.len);
}

/// Per cell of `lib` into `out` (cleared and refilled), how many texts of
/// `chosen` (`chosenInto`'s, not empty) one placement of it flattens to,
/// saturating. The hierarchy is acyclic and within the depth cap, as
/// `flatCountsInto` found it.
pub fn belowInto(gpa: Allocator, lib: *const Library, chosen: []const bool, out: *std.ArrayList(u64)) Allocator.Error!void {
    assert(chosen.len == lib.texts.len);
    const known = try gpa.alloc(bool, lib.cells.len);
    defer gpa.free(known);
    @memset(known, false);
    try out.resize(gpa, lib.cells.len);
    for (0..lib.cells.len) |cell| _ = below(lib, chosen, out.items, known, @intCast(cell), 0);
}

/// Every cell's own texts into `out` (cleared and refilled), in file
/// order, named as written: those a selection of `layers` reads, and under
/// `select_text_depth top` only the roots'. A text off the coordinate
/// domain, which the flattener refuses, is left out: a caller runs only on
/// a layout the load accepted.
pub fn cellTextsInto(gpa: Allocator, lib: *const Library, layers: *const LayerTable, strings: *const StrTable, out: *CellTexts) Allocator.Error!void {
    out.placed.clearRetainingCapacity();
    out.start.clearRetainingCapacity();
    var chosen: std.ArrayList(bool) = .empty;
    defer chosen.deinit(gpa);
    try chosenInto(gpa, lib, layers, strings, &chosen);
    var roots: std.ArrayList(u32) = .empty;
    defer roots.deinit(gpa);
    try counting.rootsInto(gpa, lib, &roots);
    try out.start.append(gpa, 0);
    for (0..lib.cells.len) |c| {
        const cell = lib.cells.get(c);
        const read = chosen.items.len != 0 and
            (layers.select_text_depth == .all or std.mem.findScalar(u32, roots.items, @intCast(c)) != null);
        if (read) for (cell.text_start..cell.text_end) |t| {
            const text = lib.texts.get(t);
            if (!chosen.items[t] or !geom.inDomain(text.x) or !geom.inDomain(text.y)) continue;
            try out.placed.append(gpa, .{ .x = text.x, .y = text.y, .layer = layers.ofStream(text.layer, text.texttype).?, .name = text.string });
        };
        try out.start.append(gpa, @intCast(out.placed.len));
    }
    assert(out.start.items.len == lib.cells.len + 1);
}

// ---- private ----

/// `belowInto` for one cell, memoised in `out`/`known`.
fn below(lib: *const Library, chosen: []const bool, out: []u64, known: []bool, cell: u32, level: u32) u64 {
    assert(level <= counting.max_hierarchy_depth);
    if (known[cell]) return out[cell];
    const entry = lib.cells.get(cell);
    var count: u64 = 0;
    for (chosen[entry.text_start..entry.text_end]) |c| count += @intFromBool(c);
    const refs = lib.refs.slice();
    for (entry.ref_start..entry.ref_end) |i| {
        const r = refs.get(i);
        count +|= @as(u64, r.rows) * r.cols *| below(lib, chosen, out, known, r.child, level + 1);
    }
    out[cell] = count;
    known[cell] = true;
    return count;
}
