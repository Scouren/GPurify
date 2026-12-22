//! Nets by name and their rectangles, for the lines that read them: the
//! critical nets fill keeps from (coupling.zig) and the net grounded fill
//! is tied to (ground.zig). In: the loaded layout and its traced nets. Out:
//! the matching nets in name order, and one layer's rectangles of each.
//!
//! Contents:
//! - `pub const Named = struct { net, name }`
//! - `pub fn matching(scratch: Allocator, loaded: *const Loaded, extracted: *const Extracted, pattern: []const u8) Allocator.Error![]const Named`
//! - `pub const Rects = struct { rects, slot }`
//! - `pub fn rectsOn(scratch: Allocator, loaded: *const Loaded, extracted: *const Extracted, nets: []const Named, layer: LayerId) Allocator.Error!Rects`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Bbox = geom.Bbox;
const LayerId = geom.LayerId;
const ValidatedLayer = geom.ValidatedLayer;
const ingest = @import("ingest");
const NetId = @import("check").topology.NetId;
const Loaded = @import("../load.zig").Loaded;
const Extracted = @import("../extracted.zig").Extracted;

/// A net and the first of its names that matched.
pub const Named = struct { net: NetId, name: []const u8 };

/// Rectangles, and for each the index of its net in the list asked with.
pub const Rects = struct { rects: []const Bbox = &.{}, slot: []const u32 = &.{} };

/// The nets one of whose names (its labels) matches `pattern` (`*` any
/// run, `?` one character), in name order, so that nothing read by their
/// index depends on net ids.
pub fn matching(scratch: Allocator, loaded: *const Loaded, extracted: *const Extracted, pattern: []const u8) Allocator.Error![]const Named {
    assert(pattern.len > 0);
    var out: std.ArrayList(Named) = .empty;
    for (0..extracted.nets.netCount()) |n| {
        const net: NetId = @fromBackingInt(@intCast(n));
        for (extracted.ports.namesOf(net)) |id| {
            const name = loaded.strings.resolve(id);
            if (!ingest.globMatches(pattern, name)) continue;
            try out.append(scratch, .{ .net = net, .name = name });
            break;
        }
    }
    std.mem.sort(Named, out.items, {}, lessName);
    return out.items;
}

/// What each of `nets` draws on `layer`: its shapes merged and cut into
/// disjoint rectangles, or, on a layer that is not rectilinear, its shapes'
/// bounding boxes, which cover them.
pub fn rectsOn(scratch: Allocator, loaded: *const Loaded, extracted: *const Extracted, nets: []const Named, layer: LayerId) Allocator.Error!Rects {
    const store = &loaded.store;
    var rects: std.ArrayList(Bbox) = .empty;
    var slot: std.ArrayList(u32) = .empty;
    var drawn: ValidatedLayer = .empty;
    if (try geom.view.validateLayer(scratch, store, layer, .rectilinear, &drawn) != null) {
        for (0..store.polyCount()) |p| {
            const poly: geom.PolyId = @fromBackingInt(@as(u32, @intCast(p)));
            if (store.polyLayer(poly) != layer) continue;
            for (nets, 0..) |n, s| if (extracted.nets.netOf(poly) == n.net) {
                const ring = store.polyVerts(poly);
                try rects.append(scratch, .ofPoints(ring.xs, ring.ys));
                try slot.append(scratch, @intCast(s));
            };
        }
        return .{ .rects = rects.items, .slot = slot.items };
    }
    const keep = try scratch.alloc(bool, drawn.len());
    for (nets, 0..) |n, s| {
        for (keep, 0..) |*kp, p| kp.* = extracted.nets.netOf(drawn.get(@intCast(p)).provenance()) == n.net;
        var mine: ValidatedLayer = .empty;
        try drawn.selectInto(scratch, keep, &mine);
        var merged: ValidatedLayer = .empty;
        try geom.boolean.unionInto(scratch, &mine, &ValidatedLayer.empty, &merged);
        var cut: std.ArrayList(Bbox) = .empty;
        var start: std.ArrayList(u32) = .empty;
        try geom.rects.decomposeInto(scratch, &merged, &cut, &start);
        try rects.appendSlice(scratch, cut.items);
        try slot.appendNTimes(scratch, @intCast(s), cut.items.len);
    }
    return .{ .rects = rects.items, .slot = slot.items };
}

// ---- private ----

fn lessName(_: void, a: Named, b: Named) bool {
    return std.mem.order(u8, a.name, b.name) == .lt;
}
