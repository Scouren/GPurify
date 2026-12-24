//! What the antenna rows of one run ask again and again, computed once: a
//! layer's merged figures, the nets as the stack stands at each etch, and
//! which conductor shapes each gate, diode or cut lies over. A deck states
//! a row a metal and each row collects every metal below it, so the lowest
//! would be merged, and the first stage's nets traced, once a row.
//!
//! In: the design and its etch stack. Out: figures by layer
//! (`Held.figuresOf`) and each store row's net at a stage
//! (`Held.netsInto`). Ported from crates/check/src/erc/rules/antenna.rs
//! (`attach`, `stage_nets`).
//!
//! Six questions:
//! 1. In/out: layers and stages asked → figures and a net a store row.
//! 2. How many: a layer or a stage once each, a deck's tens; a layer's
//!    overlaps once a conductor.
//! 3. How wide: 4 bytes a row and stage, 4 bytes an overlap.
//! 4. Access: whole layers, in store order.
//! 5. Lifetime: the antenna rows of one ERC run, in memory given back.
//! 6. Parallel: none; the rows run one after another.
//!
//! Contents:
//! - `pub const Held = struct`, `init(gpa: Allocator, design: Design, stack: Stack) Held`, `deinit`,
//!   `figuresOf(h, layer: LayerId) Allocator.Error!?*const Figures`,
//!   `netsInto(h, stage: ?usize, layers: []const LayerId, net_of: []NetId) Allocator.Error!?usize`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const LayerId = geom.LayerId;
const rects = @import("../../rects.zig");
const net_ = @import("../../topology/net.zig");
const NetId = net_.NetId;
const NetTable = net_.NetTable;
const Design = @import("../head.zig").Design;
const Scratch = @import("../scratch.zig").Scratch;
const Stack = @import("tables.zig").Stack;
const stage_ = @import("stage.zig");
const Figures = stage_.Figures;

/// See the file's doc. A layer that will not validate rectilinear is
/// answered null each time, for the row that asked to refuse.
pub const Held = struct {
    gpa: Allocator,
    design: Design,
    stack: Stack,
    scratch: Scratch = .{},
    figures: std.AutoHashMapUnmanaged(LayerId, *Figures) = .empty,
    /// By stage, `finished` for the finished nets.
    standing: std.AutoHashMapUnmanaged(usize, *Standing) = .empty,
    /// Per layer attached, the polygon of each of its rows (`LayerRects`).
    polygons: std.AutoHashMapUnmanaged(LayerId, []u32) = .empty,
    /// By layer and conductor.
    overlaps: std.AutoHashMapUnmanaged([2]LayerId, Overlaps) = .empty,

    /// The key of the finished nets in `standing`: no conductor's index.
    const finished = std.math.maxInt(usize);

    pub fn init(gpa: Allocator, design: Design, stack: Stack) Held {
        return .{ .gpa = gpa, .design = design, .stack = stack };
    }

    pub fn deinit(h: *Held) void {
        const gpa = h.gpa;
        h.scratch.deinit(gpa);
        var figures = h.figures.valueIterator();
        while (figures.next()) |f| {
            f.*.deinit(gpa);
            gpa.destroy(f.*);
        }
        h.figures.deinit(gpa);
        var standing = h.standing.valueIterator();
        while (standing.next()) |s| {
            s.*.deinit(gpa);
            gpa.destroy(s.*);
        }
        h.standing.deinit(gpa);
        var polygons = h.polygons.valueIterator();
        while (polygons.next()) |p| gpa.free(p.*);
        h.polygons.deinit(gpa);
        var overlaps = h.overlaps.valueIterator();
        while (overlaps.next()) |o| o.deinit(gpa);
        h.overlaps.deinit(gpa);
    }

    /// `layer` merged, valid until `deinit`.
    pub fn figuresOf(h: *Held, layer: LayerId) Allocator.Error!?*const Figures {
        if (h.figures.get(layer)) |f| return f;
        const f = try h.gpa.create(Figures);
        errdefer h.gpa.destroy(f);
        f.* = .{};
        errdefer f.deinit(h.gpa);
        if (!try stage_.mergedInto(h.gpa, h.design, layer, &h.scratch, f)) {
            f.deinit(h.gpa);
            h.gpa.destroy(f);
            return null;
        }
        try h.figures.put(h.gpa, layer, f);
        return f;
    }

    /// Puts every store row of `layers` on its net as the stack stands at
    /// `stage` (null: the finished nets) into `net_of`: a conductor's rows
    /// on the stage's nets, any other layer attached. The stage's net
    /// count, or null when a layer will not validate.
    pub fn netsInto(h: *Held, stage: ?usize, layers: []const LayerId, net_of: []NetId) Allocator.Error!?usize {
        assert(net_of.len == h.design.store.polyCount());
        const s = try h.standingAt(stage);
        for (layers) |layer| {
            const r = h.design.store.polysOnLayer(layer);
            if (s.count == 0) {
                @memset(net_of[r.start..r.end], .none);
                continue;
            }
            const nets = s.nets.get(layer) orelse (try h.attach(s, layer) orelse return null);
            @memcpy(net_of[r.start..r.end], nets);
        }
        return s.count;
    }

    fn standingAt(h: *Held, stage: ?usize) Allocator.Error!*Standing {
        const key = stage orelse finished;
        if (h.standing.get(key)) |s| return s;
        const gpa = h.gpa;
        const s = try gpa.create(Standing);
        errdefer gpa.destroy(s);
        s.* = .{};
        errdefer s.deinit(gpa);
        var traced: NetTable = .{};
        defer traced.deinit(gpa);
        const nets: *const NetTable = if (stage) |top| blk: {
            var st: stage_.Stage = .{};
            defer st.deinit(gpa);
            try st.fill(gpa, h.stack, top);
            const c = st.connectivity();
            try net_.extractNetsInto(gpa, gpa, h.design.store, &c, &traced);
            break :blk &traced;
        } else h.design.nets;
        s.count = nets.netCount();
        const store = h.design.store;
        if (s.count != 0) for (0..if (stage) |top| top + 1 else store.layerCount()) |k| {
            const layer: LayerId = if (stage != null) h.stack.conductors[k] else @fromBackingInt(@as(u16, @intCast(k)));
            // Nothing reads it, connectivity included: it carries no net.
            if (stage == null and store.isSkipped(layer)) continue;
            const r = store.polysOnLayer(layer);
            // Of the finished nets, every layer carrying one.
            if (stage == null) for (r.start..r.end) |row| {
                if (nets.netOf(@fromBackingInt(@as(u32, @intCast(row)))) != .none) break;
            } else continue;
            if (s.nets.contains(layer)) continue;
            const on = try gpa.alloc(NetId, r.len());
            errdefer gpa.free(on);
            for (on, r.start..) |*n, row| n.* = nets.netOf(@fromBackingInt(@as(u32, @intCast(row))));
            try s.conductors.append(gpa, layer);
            try s.nets.put(gpa, layer, on);
        };
        try h.standing.put(gpa, key, s);
        return s;
    }

    /// The net of every row on `layer`, a non-conductor: that of the one
    /// standing conductor it overlaps with positive area (touching alone
    /// does not join), the lowest net among that conductor's shapes there. A
    /// cut joins only conductors its `connect via` rows name; a MOS gate
    /// terminal layer is taken first; one another overlapped conductor
    /// reaches upward through cuts is routed over it and passed over; of the
    /// rest the topmost wins. Null when a layer will not validate.
    fn attach(h: *Held, s: *Standing, layer: LayerId) Allocator.Error!?[]const NetId {
        const gpa = h.gpa;
        const rows = h.design.store.polysOnLayer(layer);
        const conductors = s.conductors.items;
        if (rows.len() != 0 and !try h.overlap(layer, conductors)) return null;
        const on = try gpa.alloc(NetId, rows.len());
        errdefer gpa.free(on);
        if (rows.len() != 0) {
            var pick: stage_.Pick = try .of(gpa, h.stack, conductors, layer);
            defer pick.deinit(gpa);
            const hit = try gpa.alloc(NetId, conductors.len);
            defer gpa.free(hit);
            for (on, h.polygons.get(layer).?) |*net, polygon| {
                for (hit, conductors) |*lowest, conductor| {
                    lowest.* = .none;
                    const theirs = s.nets.get(conductor).?;
                    for (h.overlaps.getPtr(.{ layer, conductor }).?.of(polygon)) |k| lowest.* = @fromBackingInt(@min(@backingInt(lowest.*), @backingInt(theirs[k])));
                }
                net.* = if (pick.top(hit, true) orelse pick.top(hit, false)) |c| hit[c] else .none;
            }
        }
        try s.nets.put(gpa, layer, on);
        return on;
    }

    /// Fills `polygons` for `layer` and `overlaps` for it and each of
    /// `conductors`, those not yet held. False when a layer read will not
    /// validate.
    fn overlap(h: *Held, layer: LayerId, conductors: []const LayerId) Allocator.Error!bool {
        const gpa = h.gpa;
        const store = h.design.store;
        for (conductors) |c| {
            if (!h.overlaps.contains(.{ layer, c })) break;
        } else if (h.polygons.contains(layer)) return true;
        if (try geom.view.validateLayer(gpa, store, layer, .rectilinear, &h.scratch.layer_a) != null) return false;
        var mine: rects.LayerRects = .{};
        defer mine.deinit(gpa);
        try mine.build(gpa, store, layer, &h.scratch.layer_a);
        if (!h.polygons.contains(layer)) {
            const of_row = try gpa.dupe(u32, mine.poly_of_row.items);
            errdefer gpa.free(of_row);
            try h.polygons.put(gpa, layer, of_row);
        }
        var theirs: rects.LayerRects = .{};
        defer theirs.deinit(gpa);
        var labels: std.ArrayList(u32) = .empty;
        defer labels.deinit(gpa);
        var under: rects.SortedRects = .{};
        defer under.deinit(gpa);
        for (conductors) |conductor| {
            if (h.overlaps.contains(.{ layer, conductor })) continue;
            if (try geom.view.validateLayer(gpa, store, conductor, .rectilinear, &h.scratch.layer_b) != null) return false;
            try theirs.build(gpa, store, conductor, &h.scratch.layer_b);
            try theirs.rowLabelsInto(gpa, &labels);
            try under.build(gpa, theirs.rects.items, labels.items);
            const first = store.polysOnLayer(conductor).start;
            var found: Overlaps = .{};
            errdefer found.deinit(gpa);
            try found.start.append(gpa, 0);
            for (0..mine.len()) |polygon| {
                const from = found.row.items.len;
                for (mine.of(@intCast(polygon))) |r| {
                    var it = under.overlapping(r);
                    while (it.next()) |x| try found.row.append(gpa, x.label - first);
                }
                const new = found.row.items[from..];
                std.mem.sortUnstable(u32, new, {}, std.sort.asc(u32));
                var kept: usize = 0;
                for (new) |x| if (kept == 0 or new[kept - 1] != x) {
                    new[kept] = x;
                    kept += 1;
                };
                found.row.shrinkRetainingCapacity(from + kept);
                try found.start.append(gpa, @intCast(found.row.items.len));
            }
            try h.overlaps.put(gpa, .{ layer, conductor }, found);
        }
        return true;
    }
};

/// The rows of one layer per store polygon of another, CSR: `row[k]` for
/// `start[p] <= k < start[p + 1]` are the conductor's rows polygon `p`
/// overlaps with positive area, ascending, counted from the layer's first.
const Overlaps = struct {
    start: std.ArrayList(u32) = .empty,
    row: std.ArrayList(u32) = .empty,

    fn deinit(o: *Overlaps, gpa: Allocator) void {
        o.start.deinit(gpa);
        o.row.deinit(gpa);
    }

    fn of(o: *const Overlaps, polygon: usize) []const u32 {
        return o.row.items[o.start.items[polygon]..o.start.items[polygon + 1]];
    }
};

/// The nets as the stack stands at one stage. `nets[l]`, once layer `l` was
/// asked: each of its rows' net, in store order.
const Standing = struct {
    count: usize = 0,
    /// The conductors standing, bottom-up.
    conductors: std.ArrayList(LayerId) = .empty,
    nets: std.AutoHashMapUnmanaged(LayerId, []NetId) = .empty,

    fn deinit(s: *Standing, gpa: Allocator) void {
        s.conductors.deinit(gpa);
        var it = s.nets.valueIterator();
        while (it.next()) |n| gpa.free(n.*);
        s.nets.deinit(gpa);
    }
};
