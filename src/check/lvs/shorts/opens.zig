//! Open isolation: one name drawn on two or more nets → each piece with its
//! labelled shapes, and the nearest approaches that would join the pieces
//! (gap report L02; catalog LVS-005). In: the extraction, the layout's
//! labels, its ports, the deck's connectivity and must-connect controls,
//! and a reach. Out: `lvs.open_piece` and `lvs.open_gap` rows and their
//! `RuleRun`s, only when some name is on two nets. Cites: Calibre `LVS
//! ISOLATE OPENS`; Kruskal's minimum spanning tree (Proc. AMS 7(1), 1956).
//!
//! Per split name, in `StrId` order: each piece (net, ascending) is one
//! `lvs.open_piece` row on its lowest shape carrying the name, naming its
//! highest too, measured the piece's place against the piece count, drawn
//! as the box over its labelled shapes. Then the likely missing links:
//! for every two pieces, their nearest pair of shapes on layers the deck
//! can join (one conductor layer when shapes join by touching; the two
//! layers of a via, where a gap of 0 is an overlap with no cut), no
//! farther apart than the reach; of those, the least-gap set joining every
//! piece (a minimum spanning tree), one `lvs.open_gap` row each, measured
//! the gap (whole grid units, rounded down) against the reach, drawn as
//! the two nearest edges (or the shared box at gap 0). A group of pieces
//! with nothing of the rest within the reach is one `lvs.open_gap` row on
//! its lowest labelled shape naming no second shape, measured the reach
//! against the reach: the link is farther than the reach. Rows are
//! warnings for a must-connect name, as `lvs.label_conflict` is.
//!
//! Candidates come from a sweep over the pieces' shapes by box, so the work
//! is the sort plus the pairs whose boxes are within the reach on both
//! axes; each such pair is measured exactly only while it could beat the
//! best gap of its two pieces. At most `pieces_max` pieces of a name are
//! linked; past that the pieces are still listed and the gap row says how
//! many were left out (shape `no_shape`, measured the pieces past the cap
//! against the cap).
//!
//! Contents:
//! - `pub const pieces_max: u32`
//! - `pub const Options = struct { nets, reach, markers }`
//! - `pub const Layout = struct`
//! - `pub fn isolateOpens(gpa: Allocator, design: Design, layout: Layout, strings: *const StrTable, options: Options, out: *Violations, runs: *std.ArrayList(RuleRun)) Allocator.Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Bbox = geom.Bbox;
const Dbu = geom.Dbu;
const DbuArea = geom.DbuArea;
const LayerId = geom.LayerId;
const PolyId = geom.PolyId;
const StrId = geom.StrId;
const StrTable = geom.StrTable;
const GeometryStore = geom.GeometryStore;
const Ring = geom.ops.Ring;
const ingest = @import("ingest");
const Connectivity = ingest.deck.Connectivity;
const LvsControls = ingest.deck.LvsControls;
const Label = ingest.provenance.Label;
const report = @import("../../report.zig");
const Violations = report.Violations;
const Measurement = report.Measurement;
const RuleRun = report.RuleRun;
const marker = @import("../../marker.zig");
const meet = @import("../../topology/meet.zig");
const net_mod = @import("../../topology/net.zig");
const NetId = net_mod.NetId;
const NetTable = net_mod.NetTable;
const PortTable = @import("../../topology/port.zig").PortTable;
const Design = @import("../project.zig").Design;
const mustConnect = @import("../retain.zig").mustConnect;
const quietJoin = @import("../retain.zig").quietJoin;
const rows = @import("rows.zig");
const Writer = rows.Writer;

/// The most pieces of one name linked by gaps (a working number: the
/// pairwise table is quadratic in it).
pub const pieces_max: u32 = 64;

/// What to analyse.
pub const Options = struct {
    /// Only these names; empty: every name.
    nets: []const StrId = &.{},
    /// The farthest gap reported as a missing link, grid units.
    reach: Dbu,
    /// Draw each row's marker.
    markers: bool = false,
};

/// The layout facts beyond the extraction.
pub const Layout = struct {
    connectivity: *const Connectivity,
    /// The layout's own labels, bound to shapes.
    labels: []const Label,
    ports: *const PortTable,
    controls: *const LvsControls,
};

/// One candidate link: two pieces, a shape of each, their squared gap and
/// nearest edges.
const Link = struct {
    pieces: [2]u32,
    shapes: [2]PolyId,
    d2: DbuArea,
    edges: ?[4]geom.Point,

    /// By gap, then shapes: a total order, so ties resolve the same way.
    fn less(_: void, a: Link, b: Link) bool {
        if (a.d2 != b.d2) return a.d2 < b.d2;
        if (a.shapes[0] != b.shapes[0]) return @backingInt(a.shapes[0]) < @backingInt(b.shapes[0]);
        return @backingInt(a.shapes[1]) < @backingInt(b.shapes[1]);
    }
};

/// One shape in the sweep.
const Item = struct { xlo: Dbu, poly: PolyId, piece: u32, side: u1 };

/// Isolates every open (module doc). Appends rows and one `RuleRun` per
/// open id when some name is on two nets; nothing otherwise. Asserts the
/// reach is not negative.
pub fn isolateOpens(gpa: Allocator, design: Design, layout: Layout, strings: *const StrTable, options: Options, out: *Violations, runs: *std.ArrayList(RuleRun)) Allocator.Error!void {
    assert(options.reach >= 0);
    if (layout.ports.splitName() == null) return;
    var w: Writer = .{ .store = design.store, .strings = strings, .markers = options.markers };
    defer w.deinit(gpa);
    var pairs: std.ArrayList([2]LayerId) = .empty;
    defer pairs.deinit(gpa);
    try joinableLayersInto(gpa, layout.connectivity, &pairs);
    var split: u64 = 0;
    const names = layout.ports.by_name.items;
    var at: usize = 0;
    while (at < names.len) {
        const name = names[at];
        const nets = layout.ports.netsOf(name);
        at += nets.len;
        if (nets.len < 2 or quietJoin(name, layout.controls)) continue;
        if (options.nets.len > 0 and std.mem.indexOfScalar(StrId, options.nets, name) == null) continue;
        split += 1;
        const severity: report.Severity = if (mustConnect(name, strings, layout.controls)) .warning else .@"error";
        try pieceRows(gpa, design, layout.labels, name, nets, severity, &w);
        try gapRows(gpa, design, layout.labels, pairs.items, name, nets, severity, options.reach, &w);
    }
    try w.flush(gpa, strings, &.{ .open_piece, .open_gap }, split, out, runs);
}

// ---- private ----

/// Every pair of layers the deck can join: a conductor with itself when
/// shapes join by touching, and the two layers of each via.
fn joinableLayersInto(gpa: Allocator, c: *const Connectivity, out: *std.ArrayList([2]LayerId)) Allocator.Error!void {
    if (c.intra_layer_touch) for (c.conductors) |l| try out.append(gpa, .{ l, l });
    for (c.via_connects) |v| {
        const pair = [2]LayerId{ @fromBackingInt(@min(@backingInt(v[0]), @backingInt(v[1]))), @fromBackingInt(@max(@backingInt(v[0]), @backingInt(v[1]))) };
        const seen = for (out.items) |p| {
            if (p[0] == pair[0] and p[1] == pair[1]) break true;
        } else false;
        if (!seen) try out.append(gpa, pair);
    }
    assert(out.items.len <= c.conductors.len + c.via_connects.len);
}

/// One row per piece: its lowest and highest shapes carrying `name`.
fn pieceRows(gpa: Allocator, design: Design, labels: []const Label, name: StrId, nets: []const NetId, severity: report.Severity, w: *Writer) Allocator.Error!void {
    for (nets, 1..) |net, place| {
        var lo: PolyId = report.no_shape;
        var hi: PolyId = report.no_shape;
        var extent: Bbox = .empty;
        for (labels) |l| {
            if (l.name != name or design.nets.netOf(l.poly) != net) continue;
            if (lo == report.no_shape or @backingInt(l.poly) < @backingInt(lo)) lo = l.poly;
            if (hi == report.no_shape or @backingInt(l.poly) > @backingInt(hi)) hi = l.poly;
            extent = extent.merge(design.store.polyBbox(l.poly));
        }
        assert(lo != report.no_shape);
        try w.push(gpa, .{
            .kind = .open_piece,
            .a = lo,
            .b = if (hi == lo) report.no_shape else hi,
            .measured = .count(@intCast(place)),
            .limit = .count(@intCast(nets.len)),
            .names = null,
            .mark = .{ .box = extent },
            .severity = severity,
        });
    }
}

/// The least-gap links joining the pieces of `name`, one row each, and a
/// row per group with nothing of the rest within the reach.
fn gapRows(gpa: Allocator, design: Design, labels: []const Label, layer_pairs: []const [2]LayerId, name: StrId, nets_all: []const NetId, severity: report.Severity, reach: Dbu, w: *Writer) Allocator.Error!void {
    const nets = nets_all[0..@min(nets_all.len, pieces_max)];
    const c: u32 = @intCast(nets.len);
    const best = try gpa.alloc(?Link, c * c);
    defer gpa.free(best);
    @memset(best, null);
    var items: std.ArrayList(Item) = .empty;
    defer items.deinit(gpa);
    for (layer_pairs) |lp| {
        items.clearRetainingCapacity();
        for (nets, 0..) |net, piece| for (design.nets.polysOf(net)) |p| {
            if (design.nets.holes.isHole(p)) continue;
            const layer = design.store.polyLayer(p);
            if (layer != lp[0] and layer != lp[1]) continue;
            const side: u1 = @intFromBool(lp[0] != lp[1] and layer == lp[1]);
            try items.append(gpa, .{ .xlo = design.store.polyBbox(p).xlo, .poly = p, .piece = @intCast(piece), .side = side });
        };
        try sweep(gpa, design, items.items, lp[0] != lp[1], reach, c, best);
    }
    var links: std.ArrayList(Link) = .empty;
    defer links.deinit(gpa);
    for (best) |b| if (b) |l| try links.append(gpa, l);
    std.mem.sortUnstable(Link, links.items, {}, Link.less);
    // Kruskal over the pieces.
    const root = try gpa.alloc(u32, c);
    defer gpa.free(root);
    for (root, 0..) |*r, i| r.* = @intCast(i);
    var joined: u32 = 0;
    for (links.items) |l| {
        const a = find(root, l.pieces[0]);
        const b = find(root, l.pieces[1]);
        if (a == b) continue;
        root[@max(a, b)] = @min(a, b);
        joined += 1;
        try w.push(gpa, .{
            .kind = .open_gap,
            .a = l.shapes[0],
            .b = l.shapes[1],
            .measured = .length(geom.ops.isqrt(l.d2)),
            .limit = .length(reach),
            .names = null,
            .mark = if (l.edges) |e| .{ .gap = e } else .{ .join = l.shapes },
            .severity = severity,
        });
    }
    assert(joined < c);
    // Each group but piece 1's: nothing of the rest within the reach.
    for (0..c) |piece| {
        if (piece == 0 or find(root, @intCast(piece)) != piece) continue;
        try w.push(gpa, .{ .kind = .open_gap, .a = lowestLabelled(design, labels, name, nets[piece]), .measured = .length(reach), .limit = .length(reach), .names = null, .severity = severity });
    }
    if (nets_all.len > nets.len) {
        const past: u32 = @intCast(nets_all.len - nets.len);
        try w.push(gpa, .{ .kind = .open_gap, .a = lowestLabelled(design, labels, name, nets_all[nets.len]), .measured = .count(past), .limit = .count(pieces_max), .names = null, .severity = severity });
    }
}

/// Every two shapes of different pieces (and, across layers, of different
/// sides) whose boxes are within the reach: kept in `best` when nearer
/// than what their pieces had.
fn sweep(gpa: Allocator, design: Design, items: []Item, across: bool, reach: Dbu, c: u32, best: []?Link) Allocator.Error!void {
    std.mem.sortUnstable(Item, items, {}, lessItem);
    const store = design.store;
    const reach2: DbuArea = @as(DbuArea, reach) * reach;
    for (items, 0..) |a, i| {
        const ba = store.polyBbox(a.poly);
        for (items[i + 1 ..]) |b| {
            if (b.xlo > ba.xhi + reach) break;
            if (a.piece == b.piece or (across and a.side == b.side)) continue;
            const bb = store.polyBbox(b.poly);
            if (!ba.within(bb, reach)) continue;
            const lo = @min(a.piece, b.piece);
            const hi = @max(a.piece, b.piece);
            const shapes: [2]PolyId = if (a.piece == lo) .{ a.poly, b.poly } else .{ b.poly, a.poly };
            const slot = &best[lo * c + hi];
            const dx = @max(0, @max(ba.xlo, bb.xlo) - @min(ba.xhi, bb.xhi));
            const dy = @max(0, @max(ba.ylo, bb.ylo) - @min(ba.yhi, bb.yhi));
            const floor2: DbuArea = @as(DbuArea, dx) * dx + @as(DbuArea, dy) * dy;
            if (slot.*) |s| if (floor2 > s.d2) continue;
            const link = try measure(gpa, design, shapes, .{ lo, hi }, across) orelse continue;
            if (link.d2 > reach2) continue;
            if (slot.* == null or Link.less({}, link, slot.*.?)) slot.* = link;
        }
    }
}

fn lessItem(_: void, a: Item, b: Item) bool {
    if (a.xlo != b.xlo) return a.xlo < b.xlo;
    return @backingInt(a.poly) < @backingInt(b.poly);
}

/// Two shapes' exact gap: 0 when they share a point (only across layers:
/// a via missing), else their nearest edges.
fn measure(gpa: Allocator, design: Design, shapes: [2]PolyId, pieces: [2]u32, across: bool) Allocator.Error!?Link {
    if (across and try meet.polysIntersect(gpa, design.store, &design.nets.holes, shapes[0], shapes[1])) {
        return .{ .pieces = pieces, .shapes = shapes, .d2 = 0, .edges = null };
    }
    var rings: [2]std.ArrayList(Ring) = .{ .empty, .empty };
    defer for (&rings) |*r| r.deinit(gpa);
    for (shapes, &rings) |p, *r| {
        try r.append(gpa, design.store.polyVerts(p));
        for (design.nets.holes.holesOf(p)) |h| try r.append(gpa, design.store.polyVerts(h));
    }
    const found = marker.edgePair(rings[0].items, rings[1].items, .nearest) orelse return null;
    return .{ .pieces = pieces, .shapes = shapes, .d2 = found.d2, .edges = found.points };
}

fn find(root: []u32, x: u32) u32 {
    var at = x;
    for (0..root.len) |_| {
        if (root[at] == at) return at;
        at = root[at];
    }
    unreachable;
}

fn lowestLabelled(design: Design, labels: []const Label, name: StrId, net: NetId) PolyId {
    var lo: PolyId = report.no_shape;
    for (labels) |l| {
        if (l.name != name or design.nets.netOf(l.poly) != net) continue;
        if (lo == report.no_shape or @backingInt(l.poly) < @backingInt(lo)) lo = l.poly;
    }
    assert(lo != report.no_shape);
    return lo;
}
