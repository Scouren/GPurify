//! Cell selections per cell (`in_cells`, `not_in_cells`). In: the library's
//! cell names, the deck's layer table and the hierarchy. Out: each cell's
//! own tag, per selection each cell's subtree count of selected rings, and
//! an evaluation's selection layers (`Slots`).
//!
//! The flat store holds a selection's rows as its drawn operand's, in flat
//! order, those whose placement path (root included) holds a cell matching
//! the selection's patterns (`keep`) or holds none (`not_in_cells`). So a
//! ring's answer is its own cell's tag or-ed with every cell's above it:
//! one bit inherited from the placement path, which an evaluation carries
//! per placement (`cells.Item.mask`) and keys each memoised cell result
//! by. Under a matching cell a subtree's rings are all in, or none: a
//! parent-dependent answer, settled by the bit the parent hands down.
//! Under none, a cell's count is `free` (below), its own match included.
//!
//! A selection read by a rule is one of its layers, as a drawn layer is
//! (`need.RuleLayers.ids`): its rings are its operand's, kept per cell
//! and inherited bit, and numbered in the operand's flat order from the
//! selection layer's first row, so a frame id maps back as a drawn one.
//!
//! Contents:
//! - `pub const Selection = struct { bit: u6, keep: bool }`
//! - `pub const Slots = struct`, `Slots.keeps(s: *const Slots, cell: CellId, k: usize, mask: u16) bool`, `Slots.childMask(s: *const Slots, cell: CellId, mask: u16) u16`
//! - `pub fn selectionOf(table: *const LayerTable, layer: LayerId) Selection`
//! - `pub fn tagsInto(gpa: Allocator, lib: *const Library, strings: *const StrTable, table: *const LayerTable) Allocator.Error![]u64`
//! - `pub fn freeInto(hs: *const HierStore, source: LayerId, sel: Selection, tags: []const u64, free: []u32) void`
//! - `pub fn rowCount(hs: *const HierStore, free: []const u32) u64`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const LayerId = geom.LayerId;
const StrTable = geom.StrTable;
const HierStore = geom.hier.HierStore;
const CellId = geom.hier.CellId;
const ingest = @import("ingest");
const LayerTable = ingest.deck.LayerTable;
const Library = ingest.gds.Library;
const max_layers = @import("cells.zig").max_layers;

/// A selection layer's bit in a cell's tag (its place among the deck's
/// selections, as the flattener counts them) and whether it keeps the
/// matching rows (`in_cells`) or the others.
pub const Selection = struct { bit: u6, keep: bool };

/// An evaluation's selection layers: bit `k` of `any` when rule layer `k`
/// is one. A placement carries a mask of the same bits: those whose
/// selection a cell above it matches.
pub const Slots = struct {
    any: u16 = 0,
    sel: [max_layers]Selection = undefined,
    /// Per selection layer `k`: its drawn operand, whose rings it holds.
    source: [max_layers]LayerId = undefined,
    /// Per selection layer `k`, per cell: `freeInto`'s count.
    free: [max_layers][]const u32 = undefined,
    /// Per cell: bit `k` when it matches layer `k`'s selection itself.
    match: []const u16 = &.{},

    /// Whether `cell`'s own rings of selection layer `k` are in, placed
    /// under `mask`.
    pub fn keeps(s: *const Slots, cell: CellId, k: usize, mask: u16) bool {
        assert(s.any >> @intCast(k) & 1 == 1);
        assert(mask & ~s.any == 0);
        const tagged = (mask | s.match[@backingInt(cell)]) >> @intCast(k) & 1 == 1;
        return tagged == s.sel[k].keep;
    }

    /// The mask `cell`'s placements carry when it is placed under `mask`.
    pub fn childMask(s: *const Slots, cell: CellId, mask: u16) u16 {
        assert(mask & ~s.any == 0);
        if (s.any == 0) return 0;
        const out = mask | s.match[@backingInt(cell)];
        assert(out & ~s.any == 0);
        return out;
    }
};

/// `layer`'s selection; `layer` is an `in_cells` or `not_in_cells` layer.
pub fn selectionOf(table: *const LayerTable, layer: LayerId) Selection {
    const op = table.op(layer).?;
    assert(op == .in_cells);
    var bit: u32 = 0;
    for (table.derived_ops.items[0 .. @backingInt(layer) - table.derived_start]) |o| bit += @intFromBool(o == .in_cells);
    // The flattener's tags are 64 bits wide, one per selection.
    assert(bit < 64);
    return .{ .bit = @intCast(bit), .keep = op.in_cells.keep };
}

/// Each cell's own tag, on `gpa` (the caller frees it): bit `k` when its
/// name matches one of the patterns of the deck's `k`th selection (the
/// flattener's rule). Empty without a selection.
pub fn tagsInto(gpa: Allocator, lib: *const Library, strings: *const StrTable, table: *const LayerTable) Allocator.Error![]u64 {
    var any = false;
    for (table.derived_ops.items) |op| any = any or op == .in_cells;
    if (!any) return &.{};
    const names = lib.cells.items(.name);
    const tags = try gpa.alloc(u64, names.len);
    for (names, tags) |name_id, *tag| {
        const name = strings.resolve(name_id);
        tag.* = 0;
        var k: u6 = 0;
        for (table.derived_ops.items) |op| {
            if (op != .in_cells) continue;
            for (table.cellSelection(op)) |pattern| {
                if (ingest.globMatches(pattern, name)) tag.* |= @as(u64, 1) << k;
            }
            k +%= 1;
        }
    }
    return tags;
}

/// Per cell into `free`: how many rings of `source` its subtree adds to
/// selection `sel` when no cell above it matches. A matching cell keeps
/// its whole subtree (`keep`) or none of it; any other its own rings
/// unless `keep`, and its placements' counts. Children come first in
/// `hs.topo`.
pub fn freeInto(hs: *const HierStore, source: LayerId, sel: Selection, tags: []const u64, free: []u32) void {
    assert(free.len == hs.cellCount() and tags.len == hs.cellCount());
    assert(hs.topo.items.len == hs.cellCount());
    for (hs.topo.items) |cell| {
        const c = @backingInt(cell);
        const row = hs.layerRow(cell, source);
        const total: u32 = if (row) |r| hs.layer_flat.items[r] else 0;
        if (tags[c] >> sel.bit & 1 == 1) {
            free[c] = if (sel.keep) total else 0;
            continue;
        }
        var n: u64 = 0;
        if (!sel.keep) if (row) |r| {
            const own = hs.layer_own.items[r];
            n += own.end - own.start;
        };
        const refs = hs.refs(cell);
        for (refs.start..refs.end) |ref| {
            const child = @backingInt(hs.ref_child.items[ref]);
            n += @as(u64, hs.ref_rows.items[ref]) * hs.ref_cols.items[ref] * free[child];
        }
        // A part of the subtree's rings.
        assert(n <= total);
        free[c] = @intCast(n);
    }
}

/// The selection's rows in the flat store: every root's count, placed
/// under nothing.
pub fn rowCount(hs: *const HierStore, free: []const u32) u64 {
    assert(free.len == hs.cellCount());
    var n: u64 = 0;
    for (hs.roots.items) |root| n += free[@backingInt(root)];
    return n;
}

comptime {
    // One mask bit per rule layer.
    assert(max_layers <= @bitSizeOf(u16));
}
