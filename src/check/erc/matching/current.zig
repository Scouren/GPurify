//! Current direction in matched units (`matching_current`, GF180MCU MP.7):
//! the units of a device must carry current the same way along the
//! channel, or, where the row allows it, equally many each way (an
//! anti-parallel arrangement whose effects cancel). A unit's direction is
//! read from where its channel-end terminals lie, not from extraction
//! order: just outside each gate edge across the channel, the layer on
//! which one end's net covers one side and the other end's net the other
//! side says which end is where. In: the store, nets, devices, the group
//! layer. Out: violations and one run per row; a unit whose sides no layer
//! tells apart refuses its row.
//!
//! Each unit's current runs from its "from" end to its "to" end: of its
//! two end nets, the one more of the group's channel ends sit on (a shared
//! source), ties to the lower net. The group's reference direction is the
//! most common one, ties to the earliest unit's. A device whose units all
//! run that way is clean; with `balanced`, so is one whose units split
//! equally between it and its reverse.
//!
//! Contents:
//! - `pub fn checkCurrent(r: Record, design: Design, t: *const CurrentTable) Allocator.Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const LayerId = geom.LayerId;
const Point = geom.Point;
const NetId = @import("../../topology/net.zig").NetId;
const pointInRegion = @import("../../topology/taps.zig").pointInRegion;
const head = @import("../head.zig");
const Record = head.Record;
const Design = head.Design;
const CurrentTable = @import("tables.zig").CurrentTable;
const group = @import("group.zig");
const Unit = group.Unit;

/// A unit's current direction: along `+x`, `-x`, `+y` or `-y`; `none`
/// when both ends are one net (no current to compare).
const Dir = enum(u8) {
    px,
    nx,
    py,
    ny,
    none,

    fn reverse(d: Dir) Dir {
        return switch (d) {
            .px => .nx,
            .nx => .px,
            .py => .ny,
            .ny => .py,
            .none => .none,
        };
    }
};

/// The layers each end's net covers just outside each gate edge: `from`
/// low and high, `to` low and high (`direction`'s scratch).
const Hits = struct {
    side: [4]std.ArrayList(LayerId) = @splat(.empty),
    found: std.ArrayList(Found) = .empty,

    fn deinit(h: *Hits, gpa: Allocator) void {
        for (&h.side) |*l| l.deinit(gpa);
        h.found.deinit(gpa);
    }
};

/// A polygon of a net holding a probe: its layer, +1 for an outer ring
/// and -1 for a hole.
const Found = struct { layer: LayerId, sign: i32 };

/// Every row over every group polygon. `examined` counts the units in
/// groups. A finding sits at a device's first unit running against the
/// reference: without `balanced` it measures the units against the
/// reference, with it the difference between the two counts; both against
/// 0.
pub fn checkCurrent(r: Record, design: Design, t: *const CurrentTable) Allocator.Error!void {
    const store = design.store;
    var units: std.ArrayList(Unit) = .empty;
    defer units.deinit(r.gpa);
    var device_of: std.ArrayList(u32) = .empty;
    defer device_of.deinit(r.gpa);
    var dirs: std.ArrayList(Dir) = .empty;
    defer dirs.deinit(r.gpa);
    var ends: std.ArrayList(NetId) = .empty;
    defer ends.deinit(r.gpa);
    var hits: Hits = .{};
    defer hits.deinit(r.gpa);
    for (t.head.rule.items, t.head.severity.items, t.group.items, t.balanced.items) |rule, severity, group_layer, balanced| {
        const before = r.out.len();
        var examined: u64 = 0;
        const groups = store.polysOnLayer(group_layer);
        const readable = groups: for (groups.start..groups.end) |g| {
            if (!try group.unitsInto(r.gpa, design, @fromBackingInt(@as(u32, @intCast(g))), &units)) continue;
            examined += units.items.len;
            if (units.items.len == 0) continue;
            // Every channel end of the group, for the "from" end's choice.
            ends.clearRetainingCapacity();
            for (units.items) |u| try ends.appendSlice(r.gpa, u.nets[1..3]);
            dirs.clearRetainingCapacity();
            for (units.items) |u| {
                const d = try direction(r.gpa, design, u, ends.items, &hits) orelse break :groups false;
                try dirs.append(r.gpa, d);
            }
            const reference = majority(dirs.items);
            const n = try group.devicesInto(r.gpa, units.items, &device_of);
            for (0..n) |dev| {
                var along: u32 = 0;
                var against: u32 = 0;
                var first_against: ?u32 = null;
                for (units.items, device_of.items, dirs.items) |u, at, d| {
                    if (at != dev) continue;
                    if (d == reference and d != .none) along += 1;
                    if (d == reference.reverse() and d != .none) {
                        against += 1;
                        if (first_against == null) first_against = u.device;
                    }
                }
                const flagged = first_against orelse continue;
                if (balanced and along == against) continue;
                const measured = if (balanced) @max(along, against) - @min(along, against) else against;
                assert(measured > 0);
                try r.deviceViolation(design, flagged, rule, severity, .count(measured), .count(0));
            }
        } else true;
        if (!readable) {
            r.out.truncate(before);
            try r.run(rule, before, .refused, 0);
            continue;
        }
        try r.run(rule, before, .ran, examined);
    }
}

// ---- private ----

/// Unit `u`'s direction, from its "from" end to its other end (the module
/// doc), `ends` being every channel end of its group; null when its
/// channel axis is unknown or no layer tells its two sides apart, or two
/// layers disagree.
fn direction(gpa: Allocator, design: Design, u: Unit, ends: []const NetId, hits: *Hits) Allocator.Error!?Dir {
    const a = u.nets[1];
    const b = u.nets[2];
    if (a == b) return .none;
    const count_a = std.mem.count(NetId, ends, &.{a});
    const count_b = std.mem.count(NetId, ends, &.{b});
    // `a < b` (`unitsInto` sorts the ends), so a tie goes to `a`.
    const from, const to = if (count_b > count_a) .{ b, a } else .{ a, b };
    const along_x = group.alongX(design.store, u) orelse return null;
    const box = design.store.polyBbox(u.marker);
    // One database unit outside each gate edge across the channel, at the
    // middle of the gate's width.
    const low: Point, const high: Point = if (along_x) blk: {
        const y = box.ylo + @divFloor(box.yhi - box.ylo, 2);
        break :blk .{ .{ .x = box.xlo - 1, .y = y }, .{ .x = box.xhi + 1, .y = y } };
    } else blk: {
        const x = box.xlo + @divFloor(box.xhi - box.xlo, 2);
        break :blk .{ .{ .x = x, .y = box.ylo - 1 }, .{ .x = x, .y = box.yhi + 1 } };
    };
    for ([4]NetId{ from, from, to, to }, [4]Point{ low, high, low, high }, &hits.side) |net, p, *out| try coveringInto(gpa, design, net, p, &hits.found, out);
    const s = &hits.side;
    // The layers on which `from` covers one side and `to` the other; they
    // must agree.
    var from_low: ?bool = null;
    for ([2][]const LayerId{ s[0].items, s[1].items }) |candidates| for (candidates) |layer| {
        const fl = has(s[0].items, layer);
        const fh = has(s[1].items, layer);
        const tl = has(s[2].items, layer);
        const th = has(s[3].items, layer);
        const here: ?bool = if (fl and !fh and th and !tl) true else if (fh and !fl and tl and !th) false else null;
        const said = here orelse continue;
        if (from_low) |earlier| if (earlier != said) return null;
        from_low = said;
    };
    const low_first = from_low orelse return null;
    return if (along_x) (if (low_first) .px else .nx) else (if (low_first) .py else .ny);
}

/// The layers on which net `net` covers `p` into `out` (cleared): those
/// where its outer rings containing `p` outnumber its hole rings
/// containing it. `found` is scratch.
fn coveringInto(gpa: Allocator, design: Design, net: NetId, p: Point, found: *std.ArrayList(Found), out: *std.ArrayList(LayerId)) Allocator.Error!void {
    out.clearRetainingCapacity();
    found.clearRetainingCapacity();
    const store = design.store;
    // ponytail: each of the net's polygons per probe; a box index if
    // matched units sit on very large nets.
    for (design.nets.polysOf(net)) |q| {
        const box = store.polyBbox(q);
        if (p.x < box.xlo or p.x > box.xhi or p.y < box.ylo or p.y > box.yhi) continue;
        const ring = store.polyVerts(q);
        if (!pointInRegion(ring.xs, ring.ys, p)) continue;
        try found.append(gpa, .{ .layer = store.polyLayer(q), .sign = if (geom.ops.windingOf(ring.xs, ring.ys) == .cw) -1 else 1 });
    }
    for (found.items) |f| {
        if (has(out.items, f.layer)) continue;
        var depth: i32 = 0;
        for (found.items) |g| if (g.layer == f.layer) {
            depth += g.sign;
        };
        if (depth > 0) try out.append(gpa, f.layer);
    }
}

fn has(layers: []const LayerId, layer: LayerId) bool {
    return std.mem.indexOfScalar(LayerId, layers, layer) != null;
}

/// The most common direction among `dirs` other than `none`, ties to the
/// one met first; `none` when every unit has none.
fn majority(dirs: []const Dir) Dir {
    var counts: [4]u32 = @splat(0);
    for (dirs) |d| if (d != .none) {
        counts[@backingInt(d)] += 1;
    };
    var best: Dir = .none;
    for (dirs) |d| if (d != .none) {
        if (best == .none or counts[@backingInt(d)] > counts[@backingInt(best)]) best = d;
    };
    return best;
}
