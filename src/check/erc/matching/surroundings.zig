//! Identical surroundings and STI context of matched units
//! (`matching_surroundings`, GF180MCU MP.5, MP.10): what is drawn on the
//! listed layers within `window` of each unit's gate must be the same for
//! every unit of a group, up to the group's symmetry. Each unit is compared
//! with the group's first unit in the unit's own frame (its gate box
//! centred at the origin): translated, and with `mirror` also mirrored
//! across either axis of the gate or both, the first match clearing the
//! unit. Listing the active (OD) layer compares the shallow-trench context,
//! so the LOD distances BSIM4 reads as `SA` and `SB` agree too.
//!
//! The comparison is exact: the window is cut into cells at every vertex
//! coordinate either unit's shapes have inside it, and each cell's centre
//! is covered or not on each layer (holes subtract). In: the store, the
//! devices, the group and listed layers. Out: violations and one run per
//! row; a listed layer that was not computed, or a shape with an edge off
//! the axes in a window, refuses its row.
//!
//! Contents:
//! - `pub fn checkSurroundings(r: Record, design: Design, t: *const SurroundingsTable) Allocator.Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Bbox = geom.Bbox;
const Dbu = geom.Dbu;
const DbuArea = geom.DbuArea;
const LayerId = geom.LayerId;
const GeometryStore = geom.GeometryStore;
const report = @import("../../report.zig");
const head = @import("../head.zig");
const Record = head.Record;
const Design = head.Design;
const SurroundingsTable = @import("tables.zig").SurroundingsTable;
const group = @import("group.zig");
const Unit = group.Unit;

/// One unit's shapes in its window, in its own frame doubled (`2x - (xlo
/// + xhi)`, so the frame's centre is exact): ring `i` is on listed layer
/// `layer[i]`, an outer ring (`sign` +1) or a hole (-1), its vertices
/// `xs`/`ys[start[i]..start[i + 1]]`.
const Shapes = struct {
    layer: std.ArrayList(u32) = .empty,
    sign: std.ArrayList(i32) = .empty,
    start: std.ArrayList(u32) = .empty,
    xs: std.ArrayList(i64) = .empty,
    ys: std.ArrayList(i64) = .empty,

    fn deinit(s: *Shapes, gpa: Allocator) void {
        inline for (@typeInfo(Shapes).@"struct".field_names) |f| @field(s, f).deinit(gpa);
    }

    fn clear(s: *Shapes) void {
        inline for (@typeInfo(Shapes).@"struct".field_names) |f| @field(s, f).clearRetainingCapacity();
    }

    fn ring(s: *const Shapes, i: usize) [2][]const i64 {
        const from = s.start.items[i];
        const to = if (i + 1 < s.start.items.len) s.start.items[i + 1] else @as(u32, @intCast(s.xs.items.len));
        return .{ s.xs.items[from..to], s.ys.items[from..to] };
    }
};

/// How one unit differs from the first: the differing area in doubled
/// units squared (four per database unit squared), and the first differing
/// cell's listed layer and low corner in the unit's doubled frame.
const Diff = struct { area4: DbuArea, layer: u32, at: [2]i64 };

/// The mirror images tried, in order: as drawn, across the gate's vertical
/// axis, its horizontal axis, both.
const images = [4][2]i64{ .{ 1, 1 }, .{ -1, 1 }, .{ 1, -1 }, .{ -1, -1 } };

/// Every row over every group polygon. `examined` counts the units in
/// groups. A finding sits at a unit whose surroundings no allowed image of
/// the first unit's matches, on the layer of the first difference and at
/// its corner, measuring the smallest differing area against 0.
pub fn checkSurroundings(r: Record, design: Design, t: *const SurroundingsTable) Allocator.Error!void {
    const store = design.store;
    var units: std.ArrayList(Unit) = .empty;
    defer units.deinit(r.gpa);
    var first: Shapes = .{};
    defer first.deinit(r.gpa);
    var other: Shapes = .{};
    defer other.deinit(r.gpa);
    var cuts: [2]std.ArrayList(i64) = .{ .empty, .empty };
    defer for (&cuts) |*c| c.deinit(r.gpa);
    for (t.head.rule.items, t.head.severity.items, t.group.items, t.window.items, t.mirror.items, 0..) |rule, severity, group_layer, window, mirror, row| {
        const before = r.out.len();
        const layers = t.layer.items[t.layer_start.items[row]..t.layer_start.items[row + 1]];
        assert(layers.len > 0 and window >= 0);
        const computed = for (layers) |l| (if (store.isUncomputed(l)) break false) else true;
        var examined: u64 = 0;
        const groups = store.polysOnLayer(group_layer);
        const readable = computed and groups: for (groups.start..groups.end) |g| {
            if (!try group.unitsInto(r.gpa, design, @fromBackingInt(@as(u32, @intCast(g))), &units)) continue;
            examined += units.items.len;
            if (units.items.len < 2) continue;
            const ref = units.items[0];
            for (units.items[1..]) |v| {
                const box = store.polyBbox(v.marker);
                // Half the window's extent, doubled, in the unit's frame.
                const half = [2]i64{ box.width() + 2 * window, box.height() + 2 * window };
                if (!try collect(r.gpa, store, layers, group.centre2(store, ref.marker), half, &first)) break :groups false;
                if (!try collect(r.gpa, store, layers, group.centre2(store, v.marker), half, &other)) break :groups false;
                var best: ?Diff = null;
                for (images[0..if (mirror) 4 else 1]) |image| {
                    const d = try compare(r.gpa, &first, image, &other, layers.len, half, &cuts) orelse {
                        best = null;
                        break;
                    };
                    if (best == null or d.area4 < best.?.area4) best = d;
                }
                const d = best orelse continue;
                const c = group.centre2(store, v.marker);
                try r.out.push(r.gpa, .{
                    .rule = rule,
                    .layer = layers[d.layer],
                    .severity = severity,
                    .at = .{ .x = @divFloor(d.at[0] + c[0], 2), .y = @divFloor(d.at[1] + c[1], 2) },
                    .measured = .area(@divFloor(d.area4 + 3, 4)),
                    .limit = .area(0),
                    .shape_a = v.marker,
                    .shape_b = report.no_shape,
                });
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

/// The shapes on `layers` whose box meets the window `half` round the
/// doubled centre `c`, into `out` (cleared) in that frame; false when one
/// has an edge off the axes.
fn collect(gpa: Allocator, store: *const GeometryStore, layers: []const LayerId, c: [2]i64, half: [2]i64, out: *Shapes) Allocator.Error!bool {
    out.clear();
    const window: Bbox = .{ .xlo = @divFloor(c[0] - half[0], 2), .ylo = @divFloor(c[1] - half[1], 2), .xhi = @divFloor(c[0] + half[0] + 1, 2), .yhi = @divFloor(c[1] + half[1] + 1, 2) };
    for (layers, 0..) |layer, k| {
        const rows = store.polysOnLayer(layer);
        // ponytail: every polygon of the layer per unit; a box index if
        // matched groups sit on dense layers.
        for (rows.start..rows.end) |p| {
            const poly: geom.PolyId = @fromBackingInt(@as(u32, @intCast(p)));
            if (!store.polyBbox(poly).overlaps(window)) continue;
            const ring = store.polyVerts(poly);
            for (0..ring.xs.len) |i| {
                const j = (i + 1) % ring.xs.len;
                if (ring.xs[i] != ring.xs[j] and ring.ys[i] != ring.ys[j]) return false;
            }
            try out.layer.append(gpa, @intCast(k));
            try out.sign.append(gpa, if (geom.ops.windingOf(ring.xs, ring.ys) == .cw) -1 else 1);
            try out.start.append(gpa, @intCast(out.xs.items.len));
            for (ring.xs, ring.ys) |x, y| {
                try out.xs.append(gpa, 2 * x - c[0]);
                try out.ys.append(gpa, 2 * y - c[1]);
            }
        }
    }
    return true;
}

/// How `b` differs from `a` under `image` (each of `a`'s coordinates times
/// its sign), layer by layer within the window `half`; null when they are
/// the same.
fn compare(gpa: Allocator, a: *const Shapes, image: [2]i64, b: *const Shapes, layer_count: usize, half: [2]i64, cuts: *[2]std.ArrayList(i64)) Allocator.Error!?Diff {
    var diff: ?Diff = null;
    for (0..layer_count) |k| {
        // The cell boundaries: the window's edges and every vertex
        // coordinate inside it, of either side.
        for (cuts, 0..) |*cut, axis| {
            cut.clearRetainingCapacity();
            try cut.appendSlice(gpa, &.{ -half[axis], half[axis] });
            for ([2]*const Shapes{ a, b }, [2]i64{ image[axis], 1 }) |s, sign| for (s.layer.items, 0..) |l, i| if (l == k) {
                for (s.ring(i)[axis]) |v| if (v * sign > -half[axis] and v * sign < half[axis]) try cut.append(gpa, v * sign);
            };
            std.mem.sortUnstable(i64, cut.items, {}, std.sort.asc(i64));
            cut.shrinkRetainingCapacity(dedupe(cut.items));
        }
        const xs = cuts[0].items;
        const ys = cuts[1].items;
        for (0..ys.len - 1) |j| for (0..xs.len - 1) |i| {
            // The cell's centre, doubled once more so it is exact.
            const p = [2]i64{ xs[i] + xs[i + 1], ys[j] + ys[j + 1] };
            if (covered(a, k, image, p) == covered(b, k, .{ 1, 1 }, p)) continue;
            const area4: DbuArea = @as(DbuArea, xs[i + 1] - xs[i]) * (ys[j + 1] - ys[j]);
            if (diff) |*d| {
                d.area4 += area4;
            } else diff = .{ .area4 = area4, .layer = @intCast(k), .at = .{ xs[i], ys[j] } };
        };
    }
    return diff;
}

/// Whether listed layer `k` of `s`, under `image`, covers `p` (in the frame
/// doubled twice): its outer rings holding `p` outnumber its holes holding
/// it. Every edge is on an axis and `p` on none, so a ray along +x crosses
/// only vertical edges, each cleanly.
fn covered(s: *const Shapes, k: usize, image: [2]i64, p: [2]i64) bool {
    var depth: i32 = 0;
    for (s.layer.items, s.sign.items, 0..) |l, sign, i| {
        if (l != k) continue;
        const ring = s.ring(i);
        var inside = false;
        for (0..ring[0].len) |e| {
            const f = (e + 1) % ring[0].len;
            const ax = 2 * image[0] * ring[0][e];
            const ay = 2 * image[1] * ring[1][e];
            const by = 2 * image[1] * ring[1][f];
            if ((ay > p[1]) != (by > p[1]) and ax > p[0]) inside = !inside;
        }
        if (inside) depth += sign;
    }
    return depth > 0;
}

/// Drops repeats from sorted `v` in place; returns the new length.
fn dedupe(v: []i64) usize {
    if (v.len == 0) return 0;
    var n: usize = 1;
    for (v[1..]) |x| if (x != v[n - 1]) {
        v[n] = x;
        n += 1;
    };
    return n;
}
