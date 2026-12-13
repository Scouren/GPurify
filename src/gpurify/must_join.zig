//! The must-join check of a LEF/DEF layout (`lvs must_join_all_ports`,
//! catalog LVS-002, report id L01): each port of each pin of a placed
//! macro stating `LEF58_MUSTJOINALLPORTS` → the layout polygon it lies on
//! → `lvs.must_join` rows where one pin's ports lie on two nets or more.
//! Ports of other macros are not checked: they stay separate shapes, as
//! they always were. A layout read from GDSII or OASIS states no LEF
//! property, so the row is refused there.
//!
//! A port is found by a probe: a point on its first shape on a conductor
//! layer (a rectangle's centre, a polygon's first vertex), bound to the
//! shape under it as a label on that layer binds.
//!
//! Contents:
//! - `pub fn checkMustJoin(scratch: Allocator, loaded: *const Loaded, extracted: *const Extracted, out: *Violations, runs: *std.ArrayList(RuleRun)) Allocator.Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const PolyId = geom.PolyId;
const LayerId = geom.LayerId;
const ingest = @import("ingest");
const lefdef = ingest.lefdef;
const Connectivity = ingest.deck.Connectivity;
const Provenance = ingest.Provenance;
const check = @import("check");
const report = check.report;
const Violations = report.Violations;
const RuleRun = report.RuleRun;
const lvs = check.lvs;
const Loaded = @import("load.zig").Loaded;
const Extracted = @import("extracted.zig").Extracted;

/// Each port's polygon, pins as `start` (a CSR over `polys`).
const Probed = struct { polys: []const PolyId, start: []const u32 };

/// A port's probe point and its conductor layer.
const Probe = struct { x: geom.Dbu, y: geom.Dbu, layer: LayerId };

/// Under `lvs must_join_all_ports`, the `lvs.must_join` row (module doc);
/// nothing without it. Refused when the layout was no LEF/DEF design, or a
/// port has no shape on a conductor layer, or lies on no shape.
pub fn checkMustJoin(scratch: Allocator, loaded: *const Loaded, extracted: *const Extracted, out: *Violations, runs: *std.ArrayList(RuleRun)) Allocator.Error!void {
    const deck = &loaded.deck.deck;
    if (!deck.lvs.must_join_all_ports) return;
    const design: lvs.Design = .{ .store = &loaded.store, .nets = &extracted.nets, .devices = &extracted.devices };
    var arena_state: std.heap.ArenaAllocator = .init(scratch);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const probed = try probe(arena, loaded);
    const found = probed orelse return lvs.checkMustJoin(scratch, design, &.{}, &.{0}, &loaded.strings, true, out, runs);
    try lvs.checkMustJoin(scratch, design, found.polys, found.start, &loaded.strings, false, out, runs);
}

// ---- private ----

/// The polygon under each port's probe; null when the row is refused.
fn probe(arena: Allocator, loaded: *const Loaded) Allocator.Error!?Probed {
    const d = loaded.design orelse return null;
    const deck = &loaded.deck.deck;
    const conductors = deck.connectivity.conductors;
    var diag: lefdef.Diagnostic = .{};
    const ports = lefdef.mustJoinPorts(arena, &d.def, &d.lef, &diag) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return null,
    };
    var p: Provenance = .{};
    var start: std.ArrayList(u32) = .empty;
    try start.append(arena, 0);
    for (ports, 0..) |port, k| {
        // A probe's name is its port's row: binding reads no name.
        const at = point(port.shapes, &deck.layers, &loaded.strings, conductors) orelse return null;
        try p.placeLabel(arena, .{ .x = at.x, .y = at.y, .layer = at.layer, .name = @fromBackingInt(@intCast(k)) });
        const next_pin = k + 1 == ports.len or ports[k + 1].component != port.component or ports[k + 1].pin != port.pin;
        if (next_pin) try start.append(arena, @intCast(k + 1));
    }
    // Each conductor is its own label layer, as for temporary labels.
    const own: Connectivity = .{ .conductors = conductors, .label_layer = conductors, .label_names = conductors };
    var unplaced: ingest.provenance.PlacedLabel = undefined;
    ingest.resolveLabels(arena, &p, &loaded.store, &own, &unplaced) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Unplaced => return null,
    };
    const polys = try arena.alloc(PolyId, ports.len);
    const labels = p.labels();
    assert(labels.len == ports.len);
    for (labels) |l| polys[@backingInt(l.name)] = l.poly;
    assert(start.items[start.items.len - 1] == ports.len);
    return .{ .polys = polys, .start = start.items };
}

/// A point on the first of `shapes` on a conductor layer, the centre of a
/// rectangle, else the first vertex (the boundary binds); null when none
/// is on one.
fn point(shapes: []const lefdef.Shape, layers: *const ingest.deck.LayerTable, strings: *const geom.StrTable, conductors: []const LayerId) ?Probe {
    for (shapes) |s| {
        const layer = layers.id(strings, s.layer) orelse continue;
        if (std.mem.indexOfScalar(LayerId, conductors, layer) == null) continue;
        const b = s.bbox();
        const boxed = for (s.ring) |v| {
            if ((v[0] != b[0] and v[0] != b[2]) or (v[1] != b[1] and v[1] != b[3])) break false;
        } else s.ring.len == 4;
        if (boxed) return .{ .x = @divFloor(b[0] + b[2], 2), .y = @divFloor(b[1] + b[3], 2), .layer = layer };
        return .{ .x = s.ring[0][0], .y = s.ring[0][1], .layer = layer };
    }
    return null;
}
