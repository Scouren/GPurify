//! Each layout cell extracted once: its own shapes and the children's
//! shapes its placements touch, through the flat extraction (`extract.zig`
//! of the run: derived layers, nets, devices, labels) on a store of that
//! cell alone, and each net that reaches a child joined to the child's net
//! at that element. A child's net joined from outside becomes its pin; a
//! net deeper than the child reached from outside passes up through each
//! cell between as a pin with no shape of its own.
//!
//! Six questions:
//! 1. In/out: the working hierarchy and the touches (`touch.zig`) →
//!    per cell a `Circuit`: the extraction, each own row's net, the joins
//!    `(placement, element, child net) → net`, which nets are pins.
//! 2. How many: nets as the cell's store makes plus one per pass-through;
//!    joins one per element and child net that meets the cell's nets.
//! 3. How wide: nets `u32` (as `NetId`), placement rows and elements
//!    `u32` (a lattice holds at most 2^30), `no_net` the sentinel.
//! 4. Access: a cell's joins by key (`memo`), its nets by row.
//! 5. Lifetime: one LVS stage, in its arena.
//! 6. Parallel: none; children are finished before their parents.
//!
//! Contents:
//! - `pub const no_net`, `pub const Join = struct`, `pub const Circuit = struct`,
//!   `Circuit.netCount(c: *const Circuit) u32`, `Circuit.find(c: *const Circuit, net: u32) u32`
//! - `pub const Error`, `pub const Diagnostic = struct`
//! - `pub fn extractCell(arena: Allocator, w: *Work, rules: *const Rules, deck: *const Deck, strings: *const StrTable, cell: CellId, labels: []const PlacedLabel, circuits: []Circuit, diag: *Diagnostic) Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const StrTable = geom.StrTable;
const GeometryStore = geom.GeometryStore;
const PolyId = geom.PolyId;
const hier = geom.hier;
const CellId = hier.CellId;
const ingest = @import("ingest");
const Deck = ingest.deck.Deck;
const Provenance = ingest.Provenance;
const PlacedLabel = ingest.provenance.PlacedLabel;
const extracted_ = @import("../extracted.zig");
const NetTable = @import("check").topology.net.NetTable;
const Extracted = extracted_.Extracted;
const Work = @import("work.zig").Work;
const Rules = @import("layers.zig").Rules;
const query = @import("query.zig");
const Step = query.Step;
const touch = @import("touch.zig");

/// A shape on no net: a cut, an implant.
pub const no_net: u32 = std.math.maxInt(u32);

/// Element `elem` of placement `ref`'s child net `child_net` is net `net`.
pub const Join = struct { ref: u32, elem: u32, child_net: u32, net: u32 };

/// One cell's extraction (module doc). Nets `[0, extracted.nets.netCount())`
/// are the store's; the rest pass through. Every net query goes through
/// `find`: joins found inside the cell make one net of several.
pub const Circuit = struct {
    store: GeometryStore = .empty,
    extracted: Extracted = .{},
    provenance: Provenance = .{},
    /// Per own row of the working cell, its net or `no_net`.
    own_net: []const u32 = &.{},
    root: std.ArrayList(u32) = .empty,
    pin: std.ArrayList(bool) = .empty,
    joins: std.ArrayList(Join) = .empty,
    memo: std.AutoHashMapUnmanaged([3]u32, u32) = .empty,
    /// Whether `extractCell` ran on it.
    done: bool = false,

    /// The cell's nets: its extraction's and its pass-through nets.
    pub fn netCount(c: *const Circuit) u32 {
        return @intCast(c.root.items.len);
    }

    /// The net `net` was joined into.
    pub fn find(c: *const Circuit, net: u32) u32 {
        assert(net < c.netCount());
        var at = net;
        var steps: u32 = 0;
        while (c.root.items[at] != at) : (steps += 1) {
            assert(steps < c.netCount());
            at = c.root.items[at];
        }
        return at;
    }
};

/// A cell's extraction refused by the flat extraction (`Extracted`'s
/// errors, labels on no shape), or a coordinate off the domain
/// (`Overflow`: the caller compares flat).
pub const Error = extracted_.Error || ingest.LabelError || error{Overflow};

/// Which cell failed, and the flat extraction's own detail.
pub const Diagnostic = struct {
    cell: CellId = .none,
    extract: extracted_.Diagnostic = .none,
    label: PlacedLabel = undefined,
};

/// Extracts `cell` into `circuits[cell]`, its children already extracted;
/// `labels` are the texts placed in its frame (the top's alone, under the
/// deck's `layout text_depth top`). May expand placements of `cell` in `w`
/// and add pass-through nets to its descendants.
pub fn extractCell(arena: Allocator, w: *Work, rules: *const Rules, deck: *const Deck, strings: *const StrTable, cell: CellId, labels: []const PlacedLabel, circuits: []Circuit, diag: *Diagnostic) Error!void {
    const out = &circuits[@backingInt(cell)];
    assert(!out.done);
    diag.cell = cell;
    var points: std.ArrayList(touch.Point) = .empty;
    for (labels) |l| {
        if (std.mem.findScalar(geom.LayerId, deck.connectivity.label_layer, l.layer) == null) continue;
        try points.append(arena, .{ .x = l.x, .y = l.y, .layer = l.layer });
    }
    var hits: query.Hits = .{};
    _ = try touch.resolve(arena, w, rules, cell, points.items, &hits);
    const c = &w.cells[@backingInt(cell)];
    const own_rows: u32 = @intCast(c.own_ring.items.len);

    // The cell's store: its own rows, then what it brings in.
    var builder: geom.GeometryStoreBuilder = .empty;
    var scratch: hier.Scratch = .{};
    for (c.own_ring.items, c.own_place.items) |ring, p| {
        if (!try w.hs.pushPlaced(arena, ring, p, &scratch, &builder)) return error.Overflow;
    }
    for (hits.hit.items) |h| {
        const ring = w.cells[@backingInt(h.cell)].own_ring.items[h.own];
        if (!try w.hs.pushPlaced(arena, ring, h.place, &scratch, &builder)) return error.Overflow;
    }
    var perm: std.ArrayList(u32) = .empty;
    try builder.finish(arena, @intCast(deck.layers.len()), &out.store, &perm);
    const row_of = try arena.alloc(u32, perm.items.len);
    for (perm.items, 0..) |arrival, row| row_of[arrival] = @intCast(row);

    for (labels) |l| try out.provenance.placeLabel(arena, l);
    try ingest.layout.deriveLayersInto(arena, &out.store, &deck.layers, &out.provenance, strings, &.{});
    try ingest.resolveLabels(arena, &out.provenance, &out.store, &deck.connectivity, &diag.label);
    out.extracted = try extracted_.extractLayout(arena, &out.store, deck, &out.provenance, &diag.extract);

    const nets = &out.extracted.nets;
    const n = nets.netCount();
    try out.root.ensureTotalCapacity(arena, n);
    try out.pin.appendNTimes(arena, false, n);
    for (0..n) |i| out.root.appendAssumeCapacity(@intCast(i));
    const own_net = try arena.alloc(u32, own_rows);
    for (own_net, 0..) |*o, i| o.* = netOrNone(nets, row_of[i]);
    out.own_net = own_net;

    // Each brought-in shape's net here and its child net, then the joins:
    // a net that meets two children, or a child and a shape or label of
    // its own, joins each child net on it.
    const owned = try arena.alloc(bool, n);
    @memset(owned, false);
    for (own_net) |net| if (net != no_net) {
        owned[net] = true;
    };
    for (out.extracted.ports.net.items) |net| owned[@backingInt(net)] = true;
    const Meet = struct { net: u32, key: [3]u32 };
    var meets: std.ArrayList(Meet) = .empty;
    for (hits.hit.items, 0..) |h, j| {
        const net = netOrNone(nets, row_of[own_rows + j]);
        if (net == no_net) continue;
        const deep = circuits[@backingInt(h.cell)].own_net[h.own];
        if (deep == no_net) continue;
        const path = hits.path(h);
        const child = c.refs.items[path[0].ref].child;
        const child_net = try through(arena, w, circuits, child, path[1..], circuits[@backingInt(h.cell)].find(deep));
        try meets.append(arena, .{ .net = net, .key = .{ path[0].ref, path[0].elem, child_net } });
    }
    std.mem.sortUnstable(Meet, meets.items, {}, struct {
        fn less(_: void, a: Meet, b: Meet) bool {
            if (a.net != b.net) return a.net < b.net;
            return std.mem.order(u32, &a.key, &b.key) == .lt;
        }
    }.less);
    var i: usize = 0;
    while (i < meets.items.len) {
        var end = i + 1;
        while (end < meets.items.len and meets.items[end].net == meets.items[i].net) end += 1;
        const group = meets.items[i..end];
        const distinct = std.mem.order(u32, &group[0].key, &group[group.len - 1].key) != .eq;
        if (owned[group[0].net] or distinct) for (group) |m| try join(arena, w, circuits, cell, m.key, m.net);
        i = end;
    }
    for (out.root.items, 0..) |_, net| out.root.items[net] = out.find(@intCast(net));
    out.done = true;
}

// ---- private ----

fn netOrNone(nets: *const NetTable, row: u32) u32 {
    const net = nets.netOf(@fromBackingInt(row));
    return if (net == .none) no_net else @backingInt(net);
}

/// Joins `net` of `cell` to the child net `key` names, marking that child
/// net a pin; a key already joined unites the two nets.
fn join(arena: Allocator, w: *const Work, circuits: []Circuit, cell: CellId, key: [3]u32, net: u32) Allocator.Error!void {
    const out = &circuits[@backingInt(cell)];
    const child = w.cells[@backingInt(cell)].refs.items[key[0]].child;
    circuits[@backingInt(child)].pin.items[key[2]] = true;
    const got = try out.memo.getOrPut(arena, key);
    if (!got.found_existing) {
        got.value_ptr.* = net;
        try out.joins.append(arena, .{ .ref = key[0], .elem = key[1], .child_net = key[2], .net = net });
        return;
    }
    const a = out.find(got.value_ptr.*);
    const b = out.find(net);
    if (a != b) out.root.items[@max(a, b)] = @min(a, b);
}

/// The net of `cell` that child net `deep` at the end of `path` is, a new
/// pass-through net where no shape of `cell` joins it; marks each net it
/// passes through a pin of its cell.
fn through(arena: Allocator, w: *const Work, circuits: []Circuit, cell: CellId, path: []const Step, deep: u32) Allocator.Error!u32 {
    const out = &circuits[@backingInt(cell)];
    assert(out.done);
    if (path.len == 0) return out.find(deep);
    const child = w.cells[@backingInt(cell)].refs.items[path[0].ref].child;
    const child_net = try through(arena, w, circuits, child, path[1..], deep);
    const key: [3]u32 = .{ path[0].ref, path[0].elem, child_net };
    if (out.memo.get(key)) |net| return out.find(net);
    const net: u32 = out.netCount();
    try out.root.append(arena, net);
    try out.pin.append(arena, false);
    try join(arena, w, circuits, cell, key, net);
    return net;
}
