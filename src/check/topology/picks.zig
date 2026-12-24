//! Selection by net: the extracted nets and their names → which receiver
//! rows each layer selected by net keeps (`ingest.layout.NetPicks`), and
//! the net table widened over the rows the second pass then appends. A
//! net is kept by `nets` when one of its names (its labels, `PortTable`)
//! matches a pattern, by `nets_touching` when one of its shapes shares a
//! point with a shape of the argument layer, by `supply_nets` when one of
//! its names is an `lvs supply` name; the `not_` forms keep the rest, nets
//! with no name included. Semantics: docs/src/reference/deck/layers.md
//! (Selection by net).
//!
//! Contents:
//! - `pub const Picks = struct`, `deinit`, `view(p: *const Picks) NetPicks`
//! - `pub fn netPicksInto(gpa: Allocator, store: *const GeometryStore, deck: *const Deck, strings: *const StrTable, nets: *const NetTable, ports: *const PortTable, unplaced: []const PlacedLabel, out: *Picks) Allocator.Error!void`
//! - `pub fn coverInto(gpa: Allocator, store: *const GeometryStore, nets: *NetTable) Allocator.Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const LayerId = geom.LayerId;
const PolyId = geom.PolyId;
const StrId = geom.StrId;
const StrTable = geom.StrTable;
const GeometryStore = geom.GeometryStore;
const SpatialIndex = geom.index.SpatialIndex;
const Pair = geom.index.Pair;
const ingest = @import("ingest");
const Deck = ingest.deck.Deck;
const NetPicks = ingest.layout.NetPicks;
const meet = @import("meet.zig");
const PlacedLabel = ingest.provenance.PlacedLabel;
const net_mod = @import("net.zig");
const NetId = net_mod.NetId;
const NetTable = net_mod.NetTable;
const PortTable = @import("port.zig").PortTable;

/// The rows kept, CSR by layer from `netStart()`; `view` hands them to
/// `ingest.layout.deriveNetLayersInto`. Reused across runs.
pub const Picks = struct {
    start: std.ArrayList(u32) = .empty,
    rows: std.ArrayList(PolyId) = .empty,
    /// The selections whose nets are not known.
    unknown: std.ArrayList(LayerId) = .empty,
    /// Per net, whether the current selection keeps it: scratch.
    kept: std.ArrayList(bool) = .empty,
    index: SpatialIndex = .empty,
    pairs: std.ArrayList(Pair) = .empty,
    touching: std.ArrayList(Pair) = .empty,

    pub fn deinit(p: *Picks, gpa: Allocator) void {
        p.start.deinit(gpa);
        p.rows.deinit(gpa);
        p.unknown.deinit(gpa);
        p.kept.deinit(gpa);
        p.index.deinit(gpa);
        p.pairs.deinit(gpa);
        p.touching.deinit(gpa);
    }

    /// The picks as the second pass reads them.
    pub fn view(p: *const Picks) NetPicks {
        assert(p.start.items.len > 0);
        assert(p.start.items[p.start.items.len - 1] == p.rows.items.len);
        return .{ .start = p.start.items, .rows = p.rows.items, .unknown = p.unknown.items };
    }
};

/// Fills `out` (cleared) for every layer of `deck` from `netStart()`:
/// a selection by net lists its receiver's rows on a kept net, ascending;
/// any other layer, and one the run does not read, lists none. `nets` and `ports` were extracted from
/// `store`, whose layers below `netStart()` are derived; `strings` names
/// the labels and the deck. A selection by name that one of the labels on
/// no shape (`unplaced`) alone would match is unknown: it lacks a net, or
/// keeps one it should not.
pub fn netPicksInto(gpa: Allocator, store: *const GeometryStore, deck: *const Deck, strings: *const StrTable, nets: *const NetTable, ports: *const PortTable, unplaced: []const PlacedLabel, out: *Picks) Allocator.Error!void {
    const layers = &deck.layers;
    const first = layers.netStart();
    assert(store.layerCount() == layers.len());
    assert(nets.poly_net.items.len == store.polyCount());
    out.start.clearRetainingCapacity();
    out.rows.clearRetainingCapacity();
    out.unknown.clearRetainingCapacity();
    try out.start.append(gpa, 0);
    try out.kept.resize(gpa, nets.netCount());
    for (first..layers.len()) |i| {
        const layer: LayerId = @fromBackingInt(@as(u16, @intCast(i)));
        const op = layers.op(layer).?;
        if (op.selectsByNet() and layers.useOf(layer) != .none) {
            const operands = layers.operands(layer);
            const want = switch (op) {
                .nets => |sel| blk: {
                    const patterns = layers.netPatterns(op);
                    for (out.kept.items, 0..) |*k, n| k.* = namedAny(strings, ports.namesOf(@fromBackingInt(@intCast(n))), patterns, deck.lvs.any_case);
                    for (unplaced) |l| if (ports.netsOf(l.name).len == 0 and namedAny(strings, &.{l.name}, patterns, deck.lvs.any_case)) {
                        try out.unknown.append(gpa, layer);
                        break;
                    };
                    break :blk sel.keep;
                },
                .supply_nets => |keep| blk: {
                    for (out.kept.items, 0..) |*k, n| k.* = supplyAny(ports.namesOf(@fromBackingInt(@intCast(n))), deck.lvs.supply);
                    for (unplaced) |l| if (ports.netsOf(l.name).len == 0 and supplyAny(&.{l.name}, deck.lvs.supply)) {
                        try out.unknown.append(gpa, layer);
                        break;
                    };
                    break :blk keep;
                },
                .nets_touching => |keep| blk: {
                    try touchingInto(gpa, store, deck, nets, operands[1], out);
                    break :blk keep;
                },
                // `selectsByNet` holds for the three above only.
                .@"and", .@"or", .not, .sized, .gaps, .interacting, .touching, .inside, .outside, .overlapping, .covering, .holes, .extents, .corners, .extent, .with_area, .with_width, .with_bbox, .with_holes, .with_rect, .rectangles, .edges, .part, .with_length, .oriented, .with_text, .texts_outside, .extended, .in_cells, .placements, .decompose => unreachable,
            };
            const r = store.polysOnLayer(operands[0]);
            for (r.start..r.end) |row| {
                const n = nets.poly_net.items[row];
                // A receiver is a conductor: every row of it is on a net.
                assert(n != .none);
                if (out.kept.items[@backingInt(n)] == want) try out.rows.append(gpa, @fromBackingInt(@intCast(row)));
            }
        }
        try out.start.append(gpa, @intCast(out.rows.items.len));
    }
    assert(out.start.items.len == layers.len() - first + 1);
}

/// After the second pass appended rows past those `nets` was extracted
/// from: those rows are on no net, and the hole bindings cover every
/// layer again, as every reader of `nets` and `store` together expects.
pub fn coverInto(gpa: Allocator, store: *const GeometryStore, nets: *NetTable) Allocator.Error!void {
    const rows = store.polyCount();
    const before = nets.poly_net.items.len;
    assert(rows >= before);
    try nets.poly_net.appendNTimes(gpa, .none, rows - before);
    try nets.holes.buildAll(gpa, store);
    assert(nets.poly_net.items.len == rows);
}

// ---- private ----

/// Whether one of `names` matches one of `patterns` (`*`, `?`), its letters
/// without case under `any_case`.
fn namedAny(strings: *const StrTable, names: []const StrId, patterns: []const []const u8, any_case: bool) bool {
    const matches: *const fn ([]const u8, []const u8) bool = if (any_case) ingest.globMatchesAnyCase else ingest.globMatches;
    for (names) |name| {
        const text = strings.resolve(name);
        for (patterns) |pattern| if (matches(pattern, text)) return true;
    }
    return false;
}

/// Whether one of `names` is a supply name.
fn supplyAny(names: []const StrId, supply: []const StrId) bool {
    for (names) |name| if (std.mem.indexOfScalar(StrId, supply, name) != null) return true;
    return false;
}

/// `out.kept[n]`: a shape of net `n`, on a conductor or global layer,
/// shares a point with a shape of `with`.
fn touchingInto(gpa: Allocator, store: *const GeometryStore, deck: *const Deck, nets: *const NetTable, with: LayerId, out: *Picks) Allocator.Error!void {
    @memset(out.kept.items, false);
    assert(@backingInt(with) < deck.layers.netStart());
    try out.index.build(gpa, store, with);
    const c = &deck.connectivity;
    for ([_][]const LayerId{ c.conductors, c.global }) |list| for (list) |layer| {
        try geom.index.crossLayerPairsInto(gpa, store, layer, &out.index, 0, &out.pairs);
        try meet.retainIntersectingInto(gpa, store, &nets.holes, out.pairs.items, &out.touching);
        for (out.touching.items) |p| {
            const n = nets.netOf(p.a);
            if (n != .none) out.kept.items[@backingInt(n)] = true;
        }
    };
}
