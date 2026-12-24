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
//!    cell's store and its nets join the children's at each element;
//! 4. `compareInto` (compare.zig): the cells paired with the reference's
//!    subcircuits (pairs.zig), the unbalanced ones inlined (plan.zig),
//!    each compared pair's graphs (layout_graph.zig, reference_graph.zig)
//!    compared bottom up.
//!
//! Contents:
//! - `pub const Extraction = struct`, `pub fn extractInto(arena: Allocator, hs: *const HierStore, lib: *const Library, top: CellId, deck: *const Deck, strings: *const StrTable, names: *const NetNames, out: *Extraction, diag: *Diagnostic) Error!void`
//! - `pub fn topLabelsInto(arena: Allocator, lib: *const Library, top: CellId, layers: *const LayerTable, out: *std.ArrayList(PlacedLabel)) Allocator.Error!void`
//! - `pub fn compareFlatReason(controls: *const LvsControls, netlist: *const Netlist) ?[]const u8`
//! - `pub fn controlsFlatReason(controls: *const LvsControls) ?[]const u8`
//! - re-exports: `Rules`, `Class`, `flatReason` (layers.zig); `Work`, `Ref` (work.zig);
//!   `Circuit`, `Join`, `no_net`, `Error`, `Diagnostic` (cells.zig); `query`, `touch`;
//!   `Compared`, `CompareInputs`, `CompareError`, `compareInto` (compare.zig); `pairs`, `plan`, `cellgraph`, `where`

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
const NetNames = ingest.NetNames;
const PlacedLabel = ingest.provenance.PlacedLabel;
const LvsControls = ingest.deck.LvsControls;
const Netlist = ingest.netlist.Netlist;
const layers_ = @import("layers.zig");
const work = @import("work.zig");
const cells = @import("cells.zig");
pub const query = @import("query.zig");
pub const touch = @import("touch.zig");
pub const pairs = @import("pairs.zig");
pub const plan = @import("plan.zig");
pub const cellgraph = @import("cellgraph.zig");
pub const where = @import("where.zig");
const compare = @import("compare.zig");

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
pub const Compared = compare.Compared;
pub const CompareInputs = compare.Inputs;
pub const CompareError = compare.Error;
pub const compareInto = compare.compareInto;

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
/// into `out`, children first, its nets named as `names` spells them.
pub fn extractInto(arena: Allocator, hs: *const HierStore, lib: *const Library, top: CellId, deck: *const Deck, strings: *const StrTable, names: *const NetNames, out: *Extraction, diag: *Diagnostic) Error!void {
    assert(@backingInt(top) < hs.cellCount());
    assert(hs.topo.items.len == hs.cellCount());
    out.rules = try .of(arena, deck);
    out.work = try .init(arena, hs);
    out.circuits = try arena.alloc(Circuit, hs.cellCount());
    for (out.circuits) |*c| c.* = .{};
    out.top = top;
    var labels: std.ArrayList(PlacedLabel) = .empty;
    try topLabelsInto(arena, lib, top, &deck.layers, &labels);
    for (labels.items) |*l| l.name = names.of(strings, l.name);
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

/// The `lvs` statement or reference construct that reads across cells
/// what a cell-by-cell comparison would read within one, so the run
/// compares flat; null when none does. `flatReason` answers for the
/// extraction.
pub fn compareFlatReason(controls: *const LvsControls, netlist: *const Netlist) ?[]const u8 {
    if (netlist.global_net.items.len != 0) return "the reference states a global net, one net across every subcircuit";
    return controlsFlatReason(controls);
}

/// The part of `compareFlatReason` the reference does not enter: the
/// `lvs` statements alone.
pub fn controlsFlatReason(controls: *const LvsControls) ?[]const u8 {
    if (controls.ports_by_name or controls.same_nets.len != 0) return "`lvs ports_by_name` and `lvs same_nets` pair the top's nets by name";
    if (controls.port_text.len != 0) return "`lvs port_text` names the top's ports by text layer";
    if (controls.ignore_ports or controls.globals_are_ports) return "`lvs ignore_ports` and `lvs globals_are_ports` set the top's ports";
    if (controls.open_names == .keep_one) return "`lvs open_names keep_one` names one piece of an open across the layout";
    if (controls.connect_implicit.len != 0 or controls.connect_explicit.len != 0 or controls.virtual_colon) return "a must-connect statement joins nets by their labels across the layout";
    if (controls.recognize_gates or controls.split_gates) return "`lvs recognize_gates` and `lvs split_gates` read transistor chains across cells";
    if (controls.filter_unused.len != 0) return "`lvs filter_unused` judges a transistor by what its nets reach across cells";
    if (controls.ignore_shorted.len != 0) return "`lvs ignore_shorted` judges a device by nets its parents may join";
    return null;
}

/// The texts `top` itself draws, on deck layers, in its frame: the labels
/// the flattener places under `layout text_depth top`.
pub fn topLabelsInto(arena: Allocator, lib: *const Library, top: CellId, layers: *const LayerTable, out: *std.ArrayList(PlacedLabel)) Allocator.Error!void {
    const cell = lib.cells.get(@backingInt(top));
    const texts = lib.texts.slice();
    for (cell.text_start..cell.text_end) |t| {
        const layer = layers.ofStream(texts.items(.layer)[t], texts.items(.texttype)[t]) orelse continue;
        try out.append(arena, .{ .x = texts.items(.x)[t], .y = texts.items(.y)[t], .layer = layer, .name = texts.items(.string)[t], .cell = cell.name });
    }
}

// ---- tests ----

test {
    _ = layers_;
    _ = work;
    _ = query;
    _ = touch;
    _ = cells;
    _ = pairs;
    _ = plan;
    _ = where;
    _ = cellgraph;
    _ = compare;
    _ = @import("context.zig");
    _ = @import("layout_graph.zig");
    _ = @import("reference_graph.zig");
}
