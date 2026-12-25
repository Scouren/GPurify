//! The recognised capacitors as `extract` takes them: the devices whose
//! own coupling PEX leaves to their models (extract/capacitors.zig). In:
//! the devices recognised, the deck's `device` rows, the drawn store. Out:
//! one row per marker ring, what a field-solved run says of them, and the
//! markers that are no device, which LVS reports as `lvs.terminal_net`.
//!
//! PEX recognises devices whether or not LVS runs, so what it leaves out
//! does not depend on the checks selected.
//!
//! Contents:
//! - `pub fn capacitorsOf(arena: Allocator, loaded: *const Loaded, extracted: *const Extracted) Allocator.Error!Capacitors`
//! - `pub fn notesOf(arena: Allocator, capacitors: Capacitors, solved: []const u32) Allocator.Error![]const []const u8`
//! - `pub fn refusedNotes(arena: Allocator, loaded: *const Loaded, extracted: *const Extracted) Allocator.Error![]const []const u8`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const LayerId = geom.LayerId;
const PolyId = geom.PolyId;
const Connectivity = @import("ingest").deck.Connectivity;
const topology = @import("check").topology;
const Capacitors = @import("extract").capacitors.Capacitors;
const Loaded = @import("load.zig").Loaded;
const Extracted = @import("extracted.zig").Extracted;
const layerName = @import("pex_corners.zig").layerName;
const placeName = @import("lvs_result/root.zig").placeName;

/// The refused markers a run names one by one.
const max_named = 16;

/// Every `capacitor` device's marker rings with its first two terminals'
/// layers and nets, in device order; its third, a body, is no plate. A plate
/// on a layer PEX has no row of (`pex <layer> sheet unstated`) is priced as
/// the metal its vias join it to, and the marker is a row for each.
pub fn capacitorsOf(arena: Allocator, loaded: *const Loaded, extracted: *const Extracted) Allocator.Error!Capacitors {
    const devices = &extracted.devices;
    const rows = &loaded.deck.deck.devices;
    var ring: std.ArrayList(PolyId) = .empty;
    var layers: std.ArrayList([2]LayerId) = .empty;
    var nets: std.ArrayList([2]u32) = .empty;
    for (devices.kind.items, devices.recogniser.items, devices.marker.items, 0..) |kind, row, marker, d| {
        if (kind != .capacitor) continue;
        const terminals = rows.terminal[rows.terminal_start[row]..rows.terminal_start[row + 1]];
        const on = devices.terminalsOf(@fromBackingInt(@as(u32, @intCast(d)))).nets;
        assert(terminals.len >= 2 and on.len == terminals.len);
        const holes = extracted.nets.holes.holesOf(marker);
        const conn = &loaded.deck.deck.connectivity;
        for (try pricedAs(arena, conn, terminals[0])) |a| for (try pricedAs(arena, conn, terminals[1])) |b| {
            try ring.append(arena, marker);
            try ring.appendSlice(arena, holes);
            try layers.appendNTimes(arena, .{ a, b }, 1 + holes.len);
            try nets.appendNTimes(arena, .{ @backingInt(on[0]), @backingInt(on[1]) }, 1 + holes.len);
        };
    }
    return .{ .store = &loaded.store, .ring = ring.items, .layers = layers.items, .nets = nets.items };
}

/// A note when a capacitor joins two of the nets `solved` (ascending): the
/// coupling between those two is the closed forms'.
pub fn notesOf(arena: Allocator, capacitors: Capacitors, solved: []const u32) Allocator.Error![]const []const u8 {
    const joins = for (capacitors.nets) |nets| {
        if (nets[0] != nets[1] and has(solved, nets[0]) and has(solved, nets[1])) break true;
    } else false;
    if (!joins) return &.{};
    return arena.dupe([]const u8, &.{"a recognised capacitor joins two field-solved nets: the coupling between them outside it is the closed forms', since the solve cannot tell it from the device's own capacitance"});
}

/// One note per capacitor marker with a terminal on no net, in marker order,
/// `max_named` at most and the count of the rest: PEX selected alone runs no
/// check that names them, and their plates couple.
pub fn refusedNotes(arena: Allocator, loaded: *const Loaded, extracted: *const Extracted) Allocator.Error![]const []const u8 {
    const devices = &extracted.devices;
    const rows = &loaded.deck.deck.devices;
    var notes: std.ArrayList([]const u8) = .empty;
    var rest: usize = 0;
    for (devices.refused_marker.items, devices.refused_bound.items, devices.refused_listed.items) |marker, bound, listed| {
        const layer = loaded.store.polyLayer(marker);
        const ours = for (rows.kind, rows.marker) |kind, l| {
            if (kind == .capacitor and l == layer) break true;
        } else false;
        if (!ours) continue;
        if (notes.items.len == max_named) {
            rest += 1;
            continue;
        }
        const box = loaded.store.polyBbox(marker);
        const place = try placeName(arena, loaded.grid, "", box.xlo, box.ylo);
        try notes.append(arena, try std.fmt.allocPrint(arena, "the capacitor marker {s} on {s} is no device: {d} of its {d} terminals are on a net, so the network couples its plates", .{ place[1..], layerName(loaded, layer), bound, listed }));
    }
    if (rest > 0) try notes.append(arena, try std.fmt.allocPrint(arena, "{d} more capacitor markers are no device", .{rest}));
    return notes.items;
}

// ---- private ----

/// `layer`, or, when its sheet is unstated, the stated conductors a via joins
/// it to, one row of the deck each; `layer` still where there is none.
fn pricedAs(arena: Allocator, conn: *const Connectivity, layer: LayerId) Allocator.Error![]const LayerId {
    var out: std.ArrayList(LayerId) = .empty;
    if (std.mem.findScalar(LayerId, conn.unstated, layer) != null) for (conn.via_connects) |ends| {
        if (ends[0] != layer and ends[1] != layer) continue;
        const other = if (ends[0] == layer) ends[1] else ends[0];
        if (std.mem.findScalar(LayerId, conn.unstated, other) != null) continue;
        if (std.mem.findScalar(LayerId, out.items, other) == null) try out.append(arena, other);
    };
    if (out.items.len == 0) try out.append(arena, layer);
    return out.items;
}

fn has(ascending: []const u32, net: u32) bool {
    return std.sort.binarySearch(u32, ascending, net, struct {
        fn order(want: u32, at: u32) std.math.Order {
            return std.math.order(want, at);
        }
    }.order) != null;
}
