//! One rule evaluated per cell. In: the hierarchical store, the rule alone
//! as a one-row set, its layers and halo. Out: a tree of results, one per
//! (cell, orientation) the layout places, each its own findings in the
//! cell's frame plus the placements whose results it reuses.
//!
//! Within a frame (a cell under one orientation, or the roots), every
//! placement element whose box comes within the halo of anything else the
//! frame holds (an own ring, another placement, another element of its own
//! array) is expanded: its rings join the frame's residue and its
//! placements are tried in the frame in turn. Every other element is
//! isolated: nothing outside it comes within the halo, so its findings are
//! exactly its cell's, evaluated once per orientation and moved. What is
//! left, the residue, is checked by the flat kernel on a store of its own,
//! its rows in flat order, so ids map back in order. Two shapes within the
//! halo of each other are therefore always checked together: a figure that
//! crosses a cell boundary, a pair across siblings, an array's touching
//! neighbours. An evaluation that cannot match the flat run (a kernel that
//! did not run, a coordinate out of the domain) is `error.FallBack`.
//!
//! An array whose own elements interact is expanded whole, unless the rule
//! is pair-local and the array has a stencil (`stencil`): then it is
//! evaluated by pitch, each pattern of elements reusing one template, and
//! the elements within the halo of something outside the array (and their
//! forward neighbours) join the residue, flattened, which keeps the pairs
//! they own.
//!
//! A rule on derived layers (`need.localDerived`) is evaluated over their
//! drawn operands: those are the layers frames isolate and residues hold,
//! and each residue computes the derived layers from them before the
//! kernel runs. A finding's shape on a derived layer is then named by its
//! figure's least vertex (`DerivedKey`), which the emitter turns into the
//! flat store's number; such a rule is never evaluated by pitch. A
//! derived figure merges every touching figure under it, so a group of
//! touching boxes isolates like one box of their union: the flat kernel's
//! candidate pairs, and so its `examined`, go by the merged figure's box.
//! A sized layer reaches past its operands' boxes, by at most the sum of
//! the growths down its chain (`Eval.reach`): every box frames isolate
//! then grows by that much, so figures whose sized forms touch or come
//! within the halo of each other share a residue, as in the flat run.
//!
//! A cell selection the rule reads (`select`) is one of its layers: its
//! rings are its drawn operand's, kept by the cell's own match and the
//! mask its placement carries (the selections a cell above it matches),
//! so a cell's result is memoised per mask and a placement hands its
//! children its mask with its own matches added.
//!
//! A `with_text` layer keeps the figures holding a text, in whichever cell
//! each is drawn (`layout select_text_depth`). A cell's own texts the rule
//! reads are points it draws: they count in its box, isolate in a frame as
//! its rings do, and its residue derives the layer with them. So a text
//! over another cell's figure brings that cell into the same residue, and
//! one no other cell comes near is read where it lies.
//!
//! Contents:
//! - `pub const max_layers`, `pub const per_cell_layer`, `pub const Error`
//! - `pub const Item = struct`, `pub const Inst = struct`, `pub const Block = struct`, `pub const Result = struct`, `pub const Names = struct`, `pub const DerivedKey = struct`
//! - `pub const Eval = struct`, `Eval.init(arena: Allocator, hs: *const HierStore, device: Device, one: *const RuleSet, store_layers: u32, layers: []const LayerId, halo: Dbu) Allocator.Error!Eval`, `Eval.deriving(e: *Eval, derived: []const LayerId, table: *const LayerTable) void`,
//!   `Eval.selecting(e: *Eval, table: *const LayerTable, drawn: u32, tags: []const u64) Allocator.Error!void`,
//!   `Eval.naming(e: *Eval, table: *const LayerTable, drawn: u32, names: Names) Allocator.Error!bool`,
//!   `Eval.texting(e: *Eval, texts: *const CellTexts, strings: *const geom.StrTable) Allocator.Error!bool`, `Eval.textsOf(e: *const Eval, cell: CellId) Rows`,
//!   `Eval.top(e: *Eval) Error!u32`, `Eval.ownOf(e, cell: CellId, k: usize, mask: u16) Rows`, `Eval.flatOf(e, cell: CellId, k: usize, mask: u16) u32`,
//!   `Eval.flatten(e: *Eval, it: Item, element: u32, blocks: *std.ArrayList(Block)) Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Dbu = geom.Dbu;
const Bbox = geom.Bbox;
const LayerId = geom.LayerId;
const Device = geom.Device;
const hier = geom.hier;
const HierStore = hier.HierStore;
const CellId = hier.CellId;
const Place = hier.Place;
const Rows = hier.Rows;
const check = @import("check");
const Violation = check.report.Violation;
const RuleSet = check.drc.RuleSet;
const ingest = @import("ingest");
const LayerTable = ingest.deck.LayerTable;
const CellTexts = ingest.layout.CellTexts;
const PlacedLabel = ingest.provenance.PlacedLabel;
const lattice = @import("lattice.zig");
const Lattice = lattice.Lattice;
const residue = @import("residue.zig");
const stencil = @import("stencil.zig");
const kinds = @import("kinds.zig");
const select = @import("select.zig");
const max_derived = @import("need.zig").max_derived;

/// The most drawn layers (and cell selections) one evaluation holds:
/// those the rule reads itself (`layersOf`) and those under the derived
/// layers it reads (ihp_sg13g2's Gat.a3 reads 13 under 15 derived layers,
/// its Ant.h 10 under 20). Each costs an evaluation `per_cell_layer` bytes
/// per cell (`Eval.own`, `Eval.flat`) and a placement's mask one bit
/// (`select.Slots`, a `u16`).
pub const max_layers = 16;

/// What one drawn layer of a rule adds to its evaluation per cell.
pub const per_cell_layer = @sizeOf(Rows) + @sizeOf(u32);

comptime {
    const Read = check.drc.rule_layers.Layers;
    assert(max_layers >= @typeInfo(@FieldType(Read, "main")).array.len + @typeInfo(@FieldType(Read, "more")).array.len);
    // `need.RuleLayers` counts them in a `u8`; a mask holds a bit each.
    assert(max_layers <= std.math.maxInt(u8) and max_layers <= @bitSizeOf(u16));
    assert(max_derived <= std.math.maxInt(u8));
    assert(per_cell_layer == 12);
}

/// What stops an evaluation: the kernel's own errors, or `FallBack`: this
/// rule cannot be shown equal to the flat run here and runs flat.
pub const Error = check.drc.scratch.Error || error{FallBack};

/// An array of one child placed in a frame: element `(r, c)` is `first`
/// moved by `c·col + r·row`.
pub const Item = struct {
    child: CellId,
    first: Place,
    col: [2]i64,
    row: [2]i64,
    cols: u32,
    rows: u32,
    /// Row of `Eval.bases`: per rule layer, the frame id of element
    /// `(0, 0)`'s first ring on it.
    base: u32,
    /// The selections a cell above `child` matches (`select.Slots`).
    mask: u16,
};

/// The isolated elements of one item: every element of `span` not in
/// `excluded` (rows of `Eval.excluded`, ascending element indices
/// `r·cols + c`) reuses `result`. `span` is the whole array, or one
/// pattern of an array evaluated by pitch (`stencil`).
pub const Inst = struct { result: u32, item: Item, excluded: Rows, span: lattice.Span };

/// A cell's own rings in a frame's residue, placed by `place` under the
/// selections `mask` (`select.Slots`); its first ring per rule layer at
/// frame id `bases[base..]`.
pub const Block = struct { cell: CellId, place: Place, base: u32, mask: u16 };

/// One (cell, orientation)'s, or the roots', findings in its frame.
pub const Result = struct {
    /// Rows of `Eval.found`: the residue's own findings.
    found: Rows,
    /// Rows of `Eval.insts`.
    insts: Rows,
    /// Items examined and findings, the instances' included, saturating.
    examined: u64,
    total: u64,
};

/// What a run's rules read besides rings: each cell's own selection tag
/// (`select.tagsInto`; empty without a library) and own texts
/// (`ingest.layout.cellTextsInto`; null without a library), named in
/// `strings`.
pub const Names = struct { tags: []const u64, texts: ?*const CellTexts, strings: *const geom.StrTable };

/// A residue finding's shape on a derived layer, in its frame: its
/// figure's least vertex (`x`, then `y`), the ring's place after the
/// figure's outer ring (0 for the outer, then its holes) and the figure's
/// ring count (its outer and holes: the rows it takes in the flat store).
pub const DerivedKey = struct { x: i64, y: i64, ring: u32, rings: u32 };

/// One rule's evaluation; everything lives in `arena`, dropped after the rule.
pub const Eval = struct {
    arena: Allocator,
    hs: *const HierStore,
    device: Device,
    /// The rule alone, as the kernel takes it.
    one: *const RuleSet,
    /// The layer count of the flat store, which a residue store copies.
    store_layers: u32,
    /// The rule's layers, ascending, at most `max_layers`.
    layers: []const LayerId,
    halo: Dbu,
    /// Per cell and rule layer `k` (row `cell·layers.len + k`): the cell's
    /// own rings on it, and its subtree's flat count.
    own: []Rows,
    flat: []u32,
    /// Per cell: its subtree's box over the rule's layers and the texts it
    /// reads; empty for none.
    box: []Bbox,
    memo: std.AutoHashMapUnmanaged(Key, u32) = .empty,
    /// Whether the rule is pair-local (`kinds.pairLocal`): interacting
    /// arrays are then evaluated by pitch, their templates memoised here.
    pair_local: bool,
    templates: std.AutoHashMapUnmanaged(stencil.Key, u32) = .empty,
    results: std.ArrayList(Result) = .empty,
    insts: std.ArrayList(Inst) = .empty,
    bases: std.ArrayList(u32) = .empty,
    excluded: std.ArrayList(u32) = .empty,
    /// Residue findings in their frames; each shape a frame id, the layer
    /// of each in `found_layers`.
    found: std.ArrayList(Violation) = .empty,
    found_layers: std.ArrayList([2]LayerId) = .empty,
    /// Whether the run asked for markers (`check.drc.Request`); each
    /// `found` row's marker in its frame, null when it has none.
    markers: bool = false,
    found_markers: std.ArrayList(?check.report.Marker) = .empty,
    scratch: hier.Scratch = .{},
    /// Placement elements whose cell's result was reused, and elements
    /// expanded into a residue, over every frame evaluated.
    reused: u64 = 0,
    expanded: u64 = 0,
    /// Of the reused, the elements of interacting arrays (`stencil`).
    stencilled: u64 = 0,
    /// The derived layers the rule reads, ascending, computed in each
    /// residue from their operands among `layers` by `table`'s operations;
    /// empty for a rule on drawn layers alone (`deriving`).
    derived: []const LayerId = &.{},
    table: ?*const LayerTable = null,
    /// How far a derived figure can reach past the boxes of the drawn
    /// rings it is made from (`sized`, summed down each chain, the most
    /// of any): each box frames isolate grows by it.
    reach: Dbu = 0,
    /// A `found` shape on a derived layer is a row here.
    derived_keys: std.ArrayList(DerivedKey) = .empty,
    /// The rule layers that are cell selections (`selecting`).
    slots: select.Slots = .{},
    /// Each cell's own texts the rule's `with_text` layers read, in its
    /// frame, named in `strings`: cell `c`'s are rows `text_start[c]` to
    /// `text_start[c + 1]`; `text_start` empty for a rule reading none
    /// (`texting`).
    texts: std.MultiArrayList(PlacedLabel) = .empty,
    text_start: []const u32 = &.{},
    strings: ?*const geom.StrTable = null,

    /// The per-cell tables for `layers` (ascending, 1 to `max_layers`).
    pub fn init(arena: Allocator, hs: *const HierStore, device: Device, one: *const RuleSet, store_layers: u32, layers: []const LayerId, halo: Dbu) Allocator.Error!Eval {
        assert(layers.len >= 1 and layers.len <= max_layers);
        assert(halo >= 0 and one.len() == 1);
        const n = hs.cellCount();
        const w = layers.len;
        var e: Eval = .{ .arena = arena, .hs = hs, .device = device, .one = one, .store_layers = store_layers, .layers = layers, .halo = halo, .pair_local = kinds.pairLocal(std.meta.activeTag(one.get(0))), .own = try arena.alloc(Rows, n * w), .flat = try arena.alloc(u32, n * w), .box = try arena.alloc(Bbox, n) };
        @memset(e.box, Bbox.empty);
        for (layers, 0..) |layer, k| e.fillLayer(k, layer);
        return e;
    }

    /// Sets the rule layers that are cell selections of `table` (those
    /// from `drawn` on, each `in_cells` of a drawn layer): each holds its
    /// operand's rings, kept per cell and the mask its placement carries
    /// (`select`); `tags` are the cells' own (`select.tagsInto`). Such a
    /// rule is not evaluated by pitch, whose templates have no mask.
    pub fn selecting(e: *Eval, table: *const LayerTable, drawn: u32, tags: []const u64) Allocator.Error!void {
        const n = e.hs.cellCount();
        assert(e.slots.any == 0 and tags.len == n);
        const match = try e.arena.alloc(u16, n);
        @memset(match, 0);
        for (e.layers, 0..) |layer, k| {
            if (@backingInt(layer) < drawn) continue;
            const source = table.operands(layer)[0];
            assert(table.op(layer).? == .in_cells and @backingInt(source) < drawn);
            const sel = select.selectionOf(table, layer);
            const free = try e.arena.alloc(u32, n);
            select.freeInto(e.hs, source, sel, tags, free);
            e.slots.any |= @as(u16, 1) << @intCast(k);
            e.slots.sel[k] = sel;
            e.slots.source[k] = source;
            e.slots.free[k] = free;
            e.fillLayer(k, source);
            for (match, tags) |*m, tag| m.* |= @as(u16, @intCast(tag >> sel.bit & 1)) << @intCast(k);
        }
        e.slots.match = match;
        if (e.slots.any != 0) e.pair_local = false;
    }

    /// Sets the derived layers the rule reads and those they are made from
    /// (ascending, at least one), computed in each residue in that order
    /// from the drawn layers among `layers`; the rule is then not
    /// evaluated by pitch, whose ownership reads frame ids.
    pub fn deriving(e: *Eval, derived: []const LayerId, table: *const LayerTable) void {
        assert(derived.len >= 1 and e.derived.len == 0);
        for (derived) |l| assert(table.isDerived(l) and std.mem.findScalar(LayerId, e.layers, l) == null);
        assert(derived.len <= max_derived);
        e.derived = derived;
        e.table = table;
        e.pair_local = false;
        // Operands come before what they make, so each layer's reach is
        // its own growth past the farthest of its derived operands'.
        var reach: [max_derived]Dbu = undefined;
        for (derived, 0..) |l, i| {
            var below: Dbu = 0;
            for (table.operands(l)) |o| if (std.mem.findScalar(LayerId, derived[0..i], o)) |j| {
                below = @max(below, reach[j]);
            };
            const own: Dbu = switch (table.op(l).?) {
                .sized => |by| @max(0, by.dx, by.dy),
                .gaps => |distance| distance,
                else => 0,
            };
            reach[i] = below +| own;
            e.reach = @max(e.reach, reach[i]);
        }
        assert(e.reach >= 0);
    }

    /// Sets what the rule reads by name (`selecting`, `texting`) from
    /// `names`, after `deriving`; false when `names` lacks it (the tags or
    /// the texts are not known), and the rule cannot be evaluated here.
    pub fn naming(e: *Eval, table: *const LayerTable, drawn: u32, names: Names) Allocator.Error!bool {
        // Cell selections follow the drawn layers among `layers`.
        if (@backingInt(e.layers[e.layers.len - 1]) >= drawn) {
            if (names.tags.len != e.hs.cellCount()) return false;
            try e.selecting(table, drawn, names.tags);
        }
        for (e.derived) |l| if (table.op(l).? == .with_text) {
            return e.texting(names.texts orelse return false, names.strings);
        };
        return true;
    }

    /// Sets the cells' own texts (`ingest.layout.cellTextsInto`) for the
    /// `with_text` layers among the derived ones (`deriving` first): those
    /// one of them reads are kept, and each joins its cell's box and the
    /// box of every cell placing it. A text none of the rule's patterns
    /// matches isolates nothing. False when a box leaves the domain.
    pub fn texting(e: *Eval, texts: *const CellTexts, strings: *const geom.StrTable) Allocator.Error!bool {
        const n = e.hs.cellCount();
        assert(e.text_start.len == 0 and e.derived.len >= 1);
        assert(texts.start.items.len == n + 1);
        const start = try e.arena.alloc(u32, n + 1);
        start[0] = 0;
        for (start[1..], 0..) |*past, c| {
            const rows = texts.of(@intCast(c));
            for (rows[0]..rows[1]) |row| {
                const t = texts.placed.get(row);
                const read = for (e.derived) |l| {
                    if (ingest.layout.selectionReads(e.table.?, l, t.layer, strings.resolve(t.name))) break true;
                } else false;
                if (read) try e.texts.append(e.arena, t);
            }
            past.* = @intCast(e.texts.len);
        }
        e.text_start = start;
        e.strings = strings;
        return e.texts.len == 0 or e.growBoxes();
    }

    /// Cell `cell`'s own rows of `texts`.
    pub fn textsOf(e: *const Eval, cell: CellId) Rows {
        if (e.text_start.len == 0) return .{ .start = 0, .end = 0 };
        const c = @backingInt(cell);
        return .{ .start = e.text_start[c], .end = e.text_start[c + 1] };
    }

    /// Evaluates the roots' frame (the flat layout: every root at the
    /// origin, in cell order) and returns its result.
    pub fn top(e: *Eval) Error!u32 {
        var blocks: std.ArrayList(Block) = .empty;
        var items: std.ArrayList(Item) = .empty;
        var running: [max_layers]u32 = @splat(0);
        for (e.hs.roots.items) |root| {
            const at: u32 = @intCast(e.bases.items.len);
            try e.bases.appendSlice(e.arena, running[0..e.layers.len]);
            if (!e.box[@backingInt(root)].isEmpty()) try items.append(e.arena, .{ .child = root, .first = .identity, .col = .{ 0, 0 }, .row = .{ 0, 0 }, .cols = 1, .rows = 1, .base = at, .mask = 0 });
            for (running[0..e.layers.len], 0..) |*r, k| r.* += e.flatOf(root, k, 0);
        }
        return e.evaluateFrame(&blocks, &items);
    }

    /// The cell's own rings on rule layer `k`, placed under the
    /// selections `mask`: none of a selection that leaves them out.
    pub fn ownOf(e: *const Eval, cell: CellId, k: usize, mask: u16) Rows {
        const rows = e.own[@backingInt(cell) * e.layers.len + k];
        if (e.slots.any >> @intCast(k) & 1 == 0 or e.slots.keeps(cell, k, mask)) return rows;
        return .{ .start = rows.end, .end = rows.end };
    }

    /// The cell's subtree's flat ring count on rule layer `k`, placed
    /// under the selections `mask`: of a selection, all or none under a
    /// matching cell, else the count with none above (`select.freeInto`).
    pub fn flatOf(e: *const Eval, cell: CellId, k: usize, mask: u16) u32 {
        const all = e.flat[@backingInt(cell) * e.layers.len + k];
        if (e.slots.any >> @intCast(k) & 1 == 0) return all;
        if (mask >> @intCast(k) & 1 == 1) return if (e.slots.sel[k].keep) all else 0;
        return e.slots.free[k][@backingInt(cell)];
    }

    /// Element `element` of `it` and everything below it into `blocks`,
    /// every placement expanded: nothing reused, so every finding inside it
    /// is a residue's.
    pub fn flatten(e: *Eval, it: Item, element: u32, blocks: *std.ArrayList(Block)) Error!void {
        assert(element < @as(u64, it.rows) * it.cols);
        var items: std.ArrayList(Item) = .empty;
        try e.expand(it, element, blocks, &items);
        var levels: u32 = 0;
        while (items.items.len != 0) : (levels += 1) {
            // Each round goes one placement level down.
            assert(levels <= 1024);
            var next: std.ArrayList(Item) = .empty;
            for (items.items) |sub| for (0..@as(u64, sub.rows) * sub.cols) |el| try e.expand(sub, @intCast(el), blocks, &next);
            items = next;
        }
    }

    // ---- private ----

    /// Each cell's box grown to its own texts and to its placements'
    /// boxes, children first (`hs.topo`); false when one leaves the domain.
    fn growBoxes(e: *Eval) bool {
        const hs = e.hs;
        assert(hs.topo.items.len == hs.cellCount());
        for (hs.topo.items) |cell| {
            const box = &e.box[@backingInt(cell)];
            const own = e.textsOf(cell);
            for (e.texts.items(.x)[own.start..own.end], e.texts.items(.y)[own.start..own.end]) |x, y| box.* = box.merge(.point(x, y));
            const refs = hs.refs(cell);
            for (refs.start..refs.end) |ref| {
                const child = e.box[@backingInt(hs.ref_child.items[ref])];
                if (child.isEmpty()) continue;
                const first = hs.refPlace(@intCast(ref)).applyBox(child) orelse return false;
                const l: Lattice = .{ .first = first, .col = hs.ref_col_step.items[ref], .row = hs.ref_row_step.items[ref], .cols = hs.ref_cols.items[ref], .rows = hs.ref_rows.items[ref] };
                box.* = box.merge(l.box());
            }
        }
        return true;
    }

    /// `cell` under `orient` (no translation) and the selections `mask`,
    /// once per triple.
    fn evaluateCell(e: *Eval, cell: CellId, orient: Place, mask: u16) Error!u32 {
        assert(orient.dx == 0 and orient.dy == 0);
        const key: Key = .{ .cell = @backingInt(cell), .mag = orient.mag, .flip = orient.flip, .quadrant = orient.quadrant, .mask = mask };
        if (e.memo.get(key)) |known| return known;
        var blocks: std.ArrayList(Block) = .empty;
        var items: std.ArrayList(Item) = .empty;
        const base: u32 = @intCast(e.bases.items.len);
        try e.bases.appendNTimes(e.arena, 0, e.layers.len);
        try blocks.append(e.arena, .{ .cell = cell, .place = orient, .base = base, .mask = mask });
        try e.pushRefs(cell, orient, base, mask, &items);
        const id = try e.evaluateFrame(&blocks, &items);
        try e.memo.put(e.arena, key, id);
        return id;
    }

    /// The frame holding `blocks` (rings already in its residue) and
    /// `items` (placements to try): isolate, expand, repeat one level at a
    /// time, then check the residue. Results of the children it reuses are
    /// evaluated first, so this frame's rows are appended contiguously.
    fn evaluateFrame(e: *Eval, blocks: *std.ArrayList(Block), items: *std.ArrayList(Item)) Error!u32 {
        var insts: std.ArrayList(Inst) = .empty;
        var excluded: std.ArrayList(u32) = .empty;
        // Arrays by pitch whose border joined the residue, and what that
        // border alone examined and found: their pairs inside the array.
        var inside: std.ArrayList(stencil.Inside) = .empty;
        var border: stencil.Border = .{ .alone = 0, .owned = 0 };
        var levels: u32 = 0;
        while (items.items.len != 0) : (levels += 1) {
            // Each round goes one placement level down.
            assert(levels <= 1024);
            var marks: std.ArrayList(std.ArrayList(u32)) = .empty;
            var plans: std.ArrayList(?stencil.Plan) = .empty;
            try e.isolate(blocks.items, items.items, &marks, &plans);
            var next: std.ArrayList(Item) = .empty;
            for (items.items, marks.items, plans.items) |it, mine, plan| {
                const count = @as(u64, it.rows) * it.cols;
                assert(mine.items.len <= count);
                e.reused += count - mine.items.len;
                e.expanded += mine.items.len;
                if (plan) |p| {
                    e.stencilled += count - mine.items.len;
                    try stencil.instsInto(e, it, p, mine.items, &insts, &excluded);
                    if (mine.items.len == 0) continue;
                    const b = try stencil.border(e, it, p, mine.items, blocks);
                    border.alone += b.alone;
                    border.owned += b.owned;
                    try inside.append(e.arena, .{ .item = it, .border = mine.items });
                    continue;
                }
                if (mine.items.len < count) {
                    const child = try e.evaluateCell(it.child, it.first.orientation(), it.mask);
                    const from: u32 = @intCast(excluded.items.len);
                    try excluded.appendSlice(e.arena, mine.items);
                    try insts.append(e.arena, .{ .result = child, .item = it, .excluded = .{ .start = from, .end = @intCast(excluded.items.len) }, .span = .{ .row = .{ 0, it.rows - 1 }, .col = .{ 0, it.cols - 1 } } });
                }
                for (mine.items) |element| try e.expand(it, element, blocks, &next);
            }
            items.* = next;
        }
        const found = try residue.check(e, blocks.items);
        // Of the pairs inside an array by pitch, the border's own stay.
        const end = if (inside.items.len == 0) found.rows.end else residue.keep(e, found.rows, stencil.Owned{ .e = e, .inside = inside.items });
        assert(found.examined >= border.alone);
        var result: Result = .{ .found = .{ .start = found.rows.start, .end = end }, .insts = undefined, .examined = found.examined - border.alone + border.owned, .total = end - found.rows.start };
        const shift: u32 = @intCast(e.excluded.items.len);
        try e.excluded.appendSlice(e.arena, excluded.items);
        const first_inst: u32 = @intCast(e.insts.items.len);
        for (insts.items) |inst| {
            var moved = inst;
            moved.excluded = .{ .start = inst.excluded.start + shift, .end = inst.excluded.end + shift };
            try e.insts.append(e.arena, moved);
            const copies = inst.span.count() - (inst.excluded.end - inst.excluded.start);
            const child = e.results.items[inst.result];
            result.examined +|= copies *| child.examined;
            result.total +|= copies *| child.total;
        }
        result.insts = .{ .start = first_inst, .end = @intCast(e.insts.items.len) };
        try e.results.append(e.arena, result);
        return @intCast(e.results.items.len - 1);
    }

    /// `cell`'s placements as items of a frame where the cell sits at
    /// `at` under the selections `mask`, its first ring per layer at frame
    /// id `bases[base..]`: each array's ids follow the cell's own rings
    /// and every earlier array's.
    fn pushRefs(e: *Eval, cell: CellId, at: Place, base: u32, mask: u16, items: *std.ArrayList(Item)) Error!void {
        const hs = e.hs;
        const below = e.slots.childMask(cell, mask);
        var running: [max_layers]u32 = undefined;
        for (0..e.layers.len) |k| {
            const own = e.ownOf(cell, k, mask);
            running[k] = e.bases.items[base + k] + (own.end - own.start);
        }
        const refs = hs.refs(cell);
        const linear = at.orientation();
        for (refs.start..refs.end) |ref| {
            const child = hs.ref_child.items[ref];
            const copies = hs.ref_rows.items[ref] * hs.ref_cols.items[ref];
            if (!e.box[@backingInt(child)].isEmpty()) {
                const first = at.compose(hs.refPlace(@intCast(ref))) orelse return error.FallBack;
                const cs = hs.ref_col_step.items[ref];
                const rs = hs.ref_row_step.items[ref];
                const col = linear.apply(cs[0], cs[1]) orelse return error.FallBack;
                const row = linear.apply(rs[0], rs[1]) orelse return error.FallBack;
                const at_base: u32 = @intCast(e.bases.items.len);
                try e.bases.appendSlice(e.arena, running[0..e.layers.len]);
                try items.append(e.arena, .{ .child = child, .first = first, .col = col, .row = row, .cols = hs.ref_cols.items[ref], .rows = hs.ref_rows.items[ref], .base = at_base, .mask = below });
            }
            for (running[0..e.layers.len], 0..) |*r, k| r.* += copies * e.flatOf(child, k, below);
        }
    }

    /// Per item, into `marks`: the elements, ascending, that come within the
    /// halo of something else in the frame (every element when the array's
    /// own elements do), and into `plans` its evaluation by pitch, if any:
    /// then the array's own elements do, and `marks` holds only those
    /// within the halo of something outside it. Boxes are filed in one index: the items once as
    /// queries, and again with every residue ring as what they may meet.
    /// Everything lives in the rule's arena: no deinit here, which a failed
    /// `finish` (it frees the store itself) would turn into a double free.
    fn isolate(e: *Eval, blocks: []const Block, items: []const Item, marks: *std.ArrayList(std.ArrayList(u32)), plans: *std.ArrayList(?stencil.Plan)) Error!void {
        const lats = try e.arena.alloc(Lattice, items.len);
        for (items, lats) |it, *l| {
            const placed = grown(it.first.applyBox(e.box[@backingInt(it.child)]) orelse return error.FallBack, e.reach) orelse return error.FallBack;
            l.* = .{ .first = placed, .col = it.col, .row = it.row, .cols = it.cols, .rows = it.rows };
        }
        var store = try e.fileBoxes(lats, blocks, &.{});
        // A derived layer merges touching figures into one, whose box may
        // reach what none of their own boxes comes near: such a group's box
        // meets the items too.
        if (e.derived.len != 0) {
            var merged: std.ArrayList(Bbox) = .empty;
            try lattice.mergedBoxesInto(e.arena, &store, @fromBackingInt(1), &merged);
            if (merged.items.len != 0) store = try e.fileBoxes(lats, blocks, merged.items);
        }
        var ix: geom.index.SpatialIndex = .empty;
        try ix.build(e.arena, &store, @fromBackingInt(1));
        var pairs: std.ArrayList(geom.index.Pair) = .empty;
        try geom.index.crossLayerPairsInto(e.arena, &store, @fromBackingInt(0), &ix, e.halo, &pairs);
        const others: u32 = @intCast(items.len);
        var spans = try e.arena.alloc(std.ArrayList(lattice.Span), items.len);
        for (spans) |*s| s.* = .empty;
        const all = try e.arena.alloc(bool, items.len);
        @memset(all, false);
        for (pairs.items) |p| {
            const i = @backingInt(p.a);
            const j = @backingInt(p.b) - others;
            if (j == i or all[i]) continue;
            const span = lattice.nearSpan(lats[i], store.polyBbox(p.b), e.halo) orelse continue;
            if (span.count() == lats[i].count()) all[i] = true else try spans[i].append(e.arena, span);
        }
        try plans.resize(e.arena, items.len);
        for (lats, all, plans.items) |l, *every, *p| {
            p.* = null;
            if (every.* or !lattice.selfNear(l, e.halo)) continue;
            if (e.pair_local) p.* = try stencil.plan(e.arena, l, e.halo);
            if (p.* == null) every.* = true;
        }
        try marks.resize(e.arena, items.len);
        for (marks.items, lats, all, spans) |*m, l, every, s| {
            m.* = .empty;
            if (every) {
                try m.ensureTotalCapacity(e.arena, @intCast(l.count()));
                for (0..@as(u32, @intCast(l.count()))) |k| m.appendAssumeCapacity(@intCast(k));
                continue;
            }
            for (s.items) |span| for (span.row[0]..span.row[1] + 1) |r| for (span.col[0]..span.col[1] + 1) |c| {
                try m.append(e.arena, @intCast(r * l.cols + c));
            };
            std.mem.sortUnstable(u32, m.items, {}, std.sort.asc(u32));
            m.shrinkRetainingCapacity(dedup(m.items));
        }
    }

    /// The isolation boxes: on layer 0 each item's, on layer 1 each item's
    /// again, every residue ring's, then `extra`, then each text's point of
    /// the residue's cells, in that order.
    fn fileBoxes(e: *Eval, lats: []const Lattice, blocks: []const Block, extra: []const Bbox) Error!geom.GeometryStore {
        var boxes: geom.GeometryStoreBuilder = .empty;
        for ([_]u16{ 0, 1 }) |layer| for (lats) |l| try pushBox(e.arena, &boxes, layer, l.box());
        for (blocks) |b| for (0..e.layers.len) |k| {
            const own = e.ownOf(b.cell, k, b.mask);
            for (own.start..own.end) |ring| {
                const box = b.place.applyBox(e.hs.ring_bbox.items[ring]) orelse return error.FallBack;
                try pushBox(e.arena, &boxes, 1, grown(box, e.reach) orelse return error.FallBack);
            }
        };
        for (extra) |box| try pushBox(e.arena, &boxes, 1, box);
        for (blocks) |b| {
            const own = e.textsOf(b.cell);
            for (own.start..own.end) |row| {
                const at: Bbox = .point(e.texts.items(.x)[row], e.texts.items(.y)[row]);
                try pushBox(e.arena, &boxes, 1, b.place.applyBox(at) orelse return error.FallBack);
            }
        }
        var store: geom.GeometryStore = .empty;
        var perm: std.ArrayList(u32) = .empty;
        try boxes.finish(e.arena, 2, &store, &perm);
        assert(store.polysOnLayer(@fromBackingInt(0)).len() == lats.len);
        return store;
    }

    /// Element `element` of `it` expanded into the frame: its cell's own
    /// rings join the residue, its placements become items of the next round.
    fn expand(e: *Eval, it: Item, element: u32, blocks: *std.ArrayList(Block), next: *std.ArrayList(Item)) Error!void {
        assert(element < @as(u64, it.rows) * it.cols);
        const r: i64 = element / it.cols;
        const c: i64 = element % it.cols;
        var place = it.first;
        place.dx = std.math.add(i64, place.dx, c * it.col[0] + r * it.row[0]) catch return error.FallBack;
        place.dy = std.math.add(i64, place.dy, c * it.col[1] + r * it.row[1]) catch return error.FallBack;
        const base: u32 = @intCast(e.bases.items.len);
        for (0..e.layers.len) |k| try e.bases.append(e.arena, e.bases.items[it.base + k] + element * e.flatOf(it.child, k, it.mask));
        try blocks.append(e.arena, .{ .cell = it.child, .place = place, .base = base, .mask = it.mask });
        try e.pushRefs(it.child, place, base, it.mask, next);
    }

    /// Rule layer `k`'s per-cell rows from the hierarchy's rows of `layer`
    /// (itself, or a selection's operand), its rings in each cell's box.
    fn fillLayer(e: *Eval, k: usize, layer: LayerId) void {
        const hs = e.hs;
        const w = e.layers.len;
        assert(k < w and @backingInt(layer) < hs.layer_count);
        for (e.box, 0..) |*box, c| {
            const cell: CellId = @fromBackingInt(@intCast(c));
            const end = hs.rings(cell).end;
            const row = hs.layerRow(cell, layer);
            e.own[c * w + k] = if (row) |r| hs.layer_own.items[r] else .{ .start = end, .end = end };
            e.flat[c * w + k] = if (row) |r| hs.layer_flat.items[r] else 0;
            if (row) |r| box.* = box.merge(hs.layer_box.items[r]);
        }
    }
};

/// A memo key: a cell, an orientation and the selections above it.
const Key = struct { cell: u32, mag: i64, flip: bool, quadrant: u2, mask: u16 };

// ---- private ----

/// One box as a counter-clockwise ring on `layer`.
fn pushBox(gpa: Allocator, b: *geom.GeometryStoreBuilder, layer: u16, box: Bbox) Allocator.Error!void {
    assert(!box.isEmpty());
    const xs = [_]Dbu{ box.xlo, box.xhi, box.xhi, box.xlo };
    const ys = [_]Dbu{ box.ylo, box.ylo, box.yhi, box.yhi };
    _ = try b.push(gpa, @fromBackingInt(layer), &xs, &ys);
}

/// `box` grown by `by` on every side; null past the coordinate domain.
fn grown(box: Bbox, by: Dbu) ?Bbox {
    assert(by >= 0 and !box.isEmpty());
    // Both within the domain, so the sums below stay far inside `Dbu`.
    if (by > geom.max_abs_dbu) return null;
    const out: Bbox = .{ .xlo = box.xlo - by, .ylo = box.ylo - by, .xhi = box.xhi + by, .yhi = box.yhi + by };
    if (@max(@abs(out.xlo), @abs(out.ylo), @abs(out.xhi), @abs(out.yhi)) > geom.max_abs_dbu) return null;
    assert(out.contains(box));
    return out;
}

/// Drops consecutive repeats of a sorted slice in place; returns the length.
fn dedup(items: []u32) usize {
    var kept: usize = 0;
    for (items) |v| {
        if (kept > 0 and items[kept - 1] == v) continue;
        items[kept] = v;
        kept += 1;
    }
    return kept;
}
