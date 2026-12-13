//! Hierarchical LVS (report ids L22, S02; catalog LVS-010, LVS-017): the
//! layout extracted cell by cell, never flattened, and compared with the
//! reference cell pair by cell pair. The flat comparison stays the oracle:
//! a deck statement that reads context across cells (`flatReason`) sends
//! the whole run flat.
//!
//! The spine, one transform per line:
//! 1. `Rules.of` (layers.zig): which layers join across a boundary and
//!    which force a placement to be expanded;
//! 2. `Work.init` (work.zig): the working hierarchy;
//! 3. per cell, children first, `extractCell` (cells.zig): `touch.resolve`
//!    expands what cannot stay whole and finds the children's shapes the
//!    cell meets (`query.collect`), then the flat extraction runs on the
//!    cell's store and its nets join the children's at each element.
//!
//! Contents:
//! - `pub const Extraction = struct`, `pub fn extractInto(arena: Allocator, hs: *const HierStore, lib: *const Library, top: CellId, deck: *const Deck, strings: *const StrTable, out: *Extraction, diag: *Diagnostic) Error!void`
//! - `pub fn topLabelsInto(arena: Allocator, lib: *const Library, top: CellId, layers: *const LayerTable, out: *std.ArrayList(PlacedLabel)) Allocator.Error!void`
//! - re-exports: `Rules`, `Class`, `flatReason` (layers.zig); `Work`, `Ref` (work.zig);
//!   `Circuit`, `Join`, `no_net`, `Error`, `Diagnostic` (cells.zig); `query`, `touch`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const StrTable = geom.StrTable;
const hier = geom.hier;
const HierStore = hier.HierStore;
const CellId = hier.CellId;
const ingest = @import("ingest");
const Deck = ingest.deck.Deck;
const LayerTable = ingest.deck.LayerTable;
const Library = ingest.gds.Library;
const PlacedLabel = ingest.provenance.PlacedLabel;
const layers_ = @import("layers.zig");
const work = @import("work.zig");
const cells = @import("cells.zig");
pub const query = @import("query.zig");
pub const touch = @import("touch.zig");

pub const Rules = layers_.Rules;
pub const Class = layers_.Class;
pub const flatReason = layers_.flatReason;
pub const Work = work.Work;
pub const Ref = work.Ref;
pub const Circuit = cells.Circuit;
pub const Join = cells.Join;
pub const no_net = cells.no_net;
pub const Error = cells.Error;
pub const Diagnostic = cells.Diagnostic;

/// A layout extracted cell by cell. `circuits[c]` is cell `c`'s, done for
/// each cell of `order` (the top's subtree as the working hierarchy left
/// it, children first, the top last). Lives in the caller's arena.
pub const Extraction = struct {
    rules: Rules,
    work: Work,
    circuits: []Circuit,
    top: CellId,
    order: []const CellId,
};

/// Extracts every cell under `top` (a root of `hs`, read from `lib`)
/// into `out`, children first.
pub fn extractInto(arena: Allocator, hs: *const HierStore, lib: *const Library, top: CellId, deck: *const Deck, strings: *const StrTable, out: *Extraction, diag: *Diagnostic) Error!void {
    assert(@backingInt(top) < hs.cellCount());
    assert(hs.topo.items.len == hs.cellCount());
    out.rules = try .of(arena, deck);
    out.work = try .init(arena, hs);
    out.circuits = try arena.alloc(Circuit, hs.cellCount());
    for (out.circuits) |*c| c.* = .{};
    out.top = top;
    var labels: std.ArrayList(PlacedLabel) = .empty;
    try topLabelsInto(arena, lib, top, &deck.layers, &labels);
    // The top's subtree as drawn: expansion only ever removes cells from it.
    const reached = try arena.alloc(bool, hs.cellCount());
    @memset(reached, false);
    reached[@backingInt(top)] = true;
    var topo = std.mem.reverseIterator(hs.topo.items);
    while (topo.next()) |cell| {
        if (!reached[@backingInt(cell)]) continue;
        const r = hs.refs(cell);
        for (hs.ref_child.items[r.start..r.end]) |child| reached[@backingInt(child)] = true;
    }
    for (hs.topo.items) |cell| {
        if (!reached[@backingInt(cell)]) continue;
        const own_labels = if (cell == top) labels.items else &.{};
        try cells.extractCell(arena, &out.work, &out.rules, deck, strings, cell, own_labels, out.circuits, diag);
    }
    // What the top still places, children first.
    @memset(reached, false);
    reached[@backingInt(top)] = true;
    topo = std.mem.reverseIterator(hs.topo.items);
    var order: std.ArrayList(CellId) = .empty;
    while (topo.next()) |cell| {
        if (!reached[@backingInt(cell)]) continue;
        try order.append(arena, cell);
        for (out.work.cells[@backingInt(cell)].refs.items) |ref| reached[@backingInt(ref.child)] = true;
    }
    std.mem.reverse(CellId, order.items);
    out.order = order.items;
    assert(out.order[out.order.len - 1] == top);
}

/// The texts `top` itself draws, on deck layers, in its frame: the labels
/// the flattener places under `layout text_depth top`.
pub fn topLabelsInto(arena: Allocator, lib: *const Library, top: CellId, layers: *const LayerTable, out: *std.ArrayList(PlacedLabel)) Allocator.Error!void {
    const cell = lib.cells.get(@backingInt(top));
    const texts = lib.texts.slice();
    for (cell.text_start..cell.text_end) |t| {
        const layer = layers.ofStream(texts.items(.layer)[t], texts.items(.texttype)[t]) orelse continue;
        try out.append(arena, .{ .x = texts.items(.x)[t], .y = texts.items(.y)[t], .layer = layer, .name = texts.items(.string)[t] });
    }
}

// ---- tests ----

test {
    _ = layers_;
    _ = work;
    _ = query;
    _ = touch;
    _ = cells;
}
