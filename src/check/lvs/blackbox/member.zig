//! Which black box each layout device belongs to (report id L29, catalog
//! LVS-033): membership by cell, never by extent. A device is box `b`'s when
//! every drawn shape that shares area with its marker, on a layer its
//! marker layer is derived from, was drawn under `b`'s placement, and one
//! is. A parent's device drawn in a gap of a box stays; one whose shapes
//! the parent and the box both draw is the parent's, as KLayout extracts a
//! device in the cell its shapes meet in. In: the design, its layers, the
//! rows each box drew (`Provenance.boxOfRow`). Out: a box per device.
//!
//! Contents:
//! - `pub const Error`
//! - `pub fn boxOfDevicesInto(gpa: Allocator, design: Design, layers: *const LayerTable, p: *const Provenance, out: []u32, bad_layer: *LayerId) (Error || Allocator.Error)!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const LayerId = geom.LayerId;
const PolyId = geom.PolyId;
const Bbox = geom.Bbox;
const ValidatedLayer = geom.ValidatedLayer;
const derive = geom.derive;
const ingest = @import("ingest");
const LayerTable = ingest.deck.LayerTable;
const Provenance = ingest.provenance.Provenance;
const no_box = ingest.provenance.no_box;
const Design = @import("../project.zig").Design;

pub const Error = error{
    /// A layer membership reads that does not validate (`bad_layer` names
    /// it): which shapes share area with a marker is unknowable.
    InvalidLayer,
};

/// No defining shape seen yet.
const unset: u32 = no_box - 1;

/// The drawn layers' validations, each made once, and the walk to them.
const Drawn = struct {
    layer: []?ValidatedLayer,
    seen: []bool,
    found: std.ArrayList(LayerId) = .empty,
    stack: std.ArrayList(LayerId) = .empty,

    fn init(gpa: Allocator, count: u32) Allocator.Error!Drawn {
        const layer = try gpa.alloc(?ValidatedLayer, count);
        errdefer gpa.free(layer);
        @memset(layer, null);
        const seen = try gpa.alloc(bool, count);
        return .{ .layer = layer, .seen = seen };
    }

    fn deinit(d: *Drawn, gpa: Allocator) void {
        for (d.layer) |*l| if (l.*) |*v| v.deinit(gpa);
        gpa.free(d.layer);
        gpa.free(d.seen);
        d.found.deinit(gpa);
        d.stack.deinit(gpa);
    }

    /// The drawn layers `layer` is derived from (itself when drawn),
    /// ascending; valid until the next call.
    fn ancestors(d: *Drawn, gpa: Allocator, layers: *const LayerTable, layer: LayerId) Allocator.Error![]const LayerId {
        @memset(d.seen, false);
        d.found.clearRetainingCapacity();
        d.stack.clearRetainingCapacity();
        try d.stack.append(gpa, layer);
        d.seen[@backingInt(layer)] = true;
        // Each layer enters the stack once: at most `seen.len` rounds.
        for (0..d.seen.len) |_| {
            const at = d.stack.pop() orelse break;
            if (!layers.isDerived(at)) try d.found.append(gpa, at);
            for (layers.operands(at)) |o| {
                if (d.seen[@backingInt(o)]) continue;
                d.seen[@backingInt(o)] = true;
                try d.stack.append(gpa, o);
            }
        } else assert(d.stack.items.len == 0);
        std.mem.sortUnstable(LayerId, d.found.items, {}, lessLayer);
        return d.found.items;
    }

    /// Drawn layer `layer` validated, or null for a defect.
    fn validated(d: *Drawn, gpa: Allocator, store: *const geom.GeometryStore, layer: LayerId) Allocator.Error!?*const ValidatedLayer {
        const slot = &d.layer[@backingInt(layer)];
        if (slot.* == null) {
            var v: ValidatedLayer = .empty;
            if (try geom.view.validateLayer(gpa, store, layer, .any, &v) != null) {
                v.deinit(gpa);
                return null;
            }
            slot.* = v;
        }
        return &slot.*.?;
    }
};

/// Per device `d`, into `out[d]`: the black box its marker's defining
/// shapes were all drawn under, or `no_box`. Only a marker within some box's
/// extent is read; validates its layer and each drawn layer it derives from.
pub fn boxOfDevicesInto(gpa: Allocator, design: Design, layers: *const LayerTable, p: *const Provenance, out: []u32, bad_layer: *LayerId) (Error || Allocator.Error)!void {
    const markers = design.devices.marker.items;
    assert(out.len == markers.len);
    assert(p.blackBoxCount() < unset);
    @memset(out, no_box);
    if (p.blackBoxCount() == 0 or markers.len == 0) return;

    // Candidates, by marker layer then row: markers some box's extent holds.
    const store = design.store;
    const boxes = try gpa.alloc(Bbox, markers.len);
    defer gpa.free(boxes);
    for (boxes, markers) |*b, m| b.* = store.polyBbox(m);
    var pairs: std.ArrayList([2]u32) = .empty;
    defer pairs.deinit(gpa);
    try derive.boxPairs(gpa, boxes, p.box_extent.items, &pairs);
    var candidates: std.ArrayList(u32) = .empty;
    defer candidates.deinit(gpa);
    for (pairs.items) |de| {
        const fresh = candidates.items.len == 0 or candidates.items[candidates.items.len - 1] != de[0];
        if (fresh and p.box_extent.items[de[1]].contains(boxes[de[0]])) try candidates.append(gpa, de[0]);
    }
    std.mem.sortUnstable(u32, candidates.items, markers, lessByMarker);

    var drawn: Drawn = try .init(gpa, store.layerCount());
    defer drawn.deinit(gpa);
    var marker_layer: ValidatedLayer = .empty;
    defer marker_layer.deinit(gpa);
    var parts: ValidatedLayer = .empty;
    defer parts.deinit(gpa);
    var state: std.ArrayList(u32) = .empty;
    defer state.deinit(gpa);
    var at: usize = 0;
    while (at < candidates.items.len) {
        const layer = store.polyLayer(markers[candidates.items[at]]);
        var end = at;
        while (end < candidates.items.len and store.polyLayer(markers[candidates.items[end]]) == layer) end += 1;
        const group = candidates.items[at..end];
        at = end;
        if (try geom.view.validateLayer(gpa, store, layer, .any, &marker_layer) != null) {
            bad_layer.* = layer;
            return error.InvalidLayer;
        }
        // The group's markers as polygons of their layer, the group in
        // polygon order to match `parts`.
        const rows = store.polysOnLayer(layer);
        const slot = try gpa.alloc(u32, rows.len());
        defer gpa.free(slot);
        @memset(slot, unset);
        for (0..marker_layer.len()) |idx| slot[@backingInt(marker_layer.get(@intCast(idx)).provenance()) - rows.start] = @intCast(idx);
        const keep = try gpa.alloc(bool, marker_layer.len());
        defer gpa.free(keep);
        @memset(keep, false);
        const device_of = try gpa.alloc(u32, marker_layer.len());
        defer gpa.free(device_of);
        for (group) |d| {
            const idx = slot[@backingInt(markers[d]) - rows.start];
            assert(idx != unset and !keep[idx]);
            keep[idx] = true;
            device_of[idx] = d;
        }
        var k: usize = 0;
        for (keep, 0..) |kept, idx| if (kept) {
            group[k] = device_of[idx];
            k += 1;
        };
        assert(k == group.len);
        try marker_layer.selectInto(gpa, keep, &parts);
        try state.resize(gpa, group.len);
        @memset(state.items, unset);
        for (try drawn.ancestors(gpa, layers, layer)) |source| {
            const shapes = try drawn.validated(gpa, store, source) orelse {
                bad_layer.* = source;
                return error.InvalidLayer;
            };
            try derive.sharingAreaPairs(gpa, &parts, shapes, &pairs);
            for (pairs.items) |kj| {
                const row = @backingInt(shapes.get(kj[1]).provenance());
                state.items[kj[0]] = fold(state.items[kj[0]], p.boxOfRow(row) orelse no_box);
            }
        }
        for (group, state.items) |d, s| out[d] = if (s == unset) no_box else s;
    }
}

// ---- private ----

fn fold(state: u32, box: u32) u32 {
    if (state == unset) return box;
    return if (state == box) state else no_box;
}

fn lessByMarker(markers: []const PolyId, a: u32, b: u32) bool {
    return @backingInt(markers[a]) < @backingInt(markers[b]);
}

fn lessLayer(_: void, a: LayerId, b: LayerId) bool {
    return @backingInt(a) < @backingInt(b);
}
