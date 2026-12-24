//! The recognised capacitors as `extract` takes them: the devices whose
//! own coupling PEX leaves to their models (extract/capacitors.zig). In:
//! the devices recognised, the deck's `device` rows, the drawn store. Out:
//! one row per marker ring, and what a field-solved run says of them.
//!
//! PEX recognises devices whether or not LVS runs, so what it leaves out
//! does not depend on the checks selected.
//!
//! Contents:
//! - `pub fn capacitorsOf(arena: Allocator, loaded: *const Loaded, extracted: *const Extracted) Allocator.Error!Capacitors`
//! - `pub fn notesOf(arena: Allocator, capacitors: Capacitors, solved: []const u32) Allocator.Error![]const []const u8`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const LayerId = geom.LayerId;
const PolyId = geom.PolyId;
const topology = @import("check").topology;
const Capacitors = @import("extract").capacitors.Capacitors;
const Loaded = @import("load.zig").Loaded;
const Extracted = @import("extracted.zig").Extracted;

/// Every `capacitor` device's marker rings with its first two terminals'
/// layers and nets, in device order; its third, a body, is no plate.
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
        try ring.append(arena, marker);
        try ring.appendSlice(arena, holes);
        try layers.appendNTimes(arena, terminals[0..2].*, 1 + holes.len);
        try nets.appendNTimes(arena, .{ @backingInt(on[0]), @backingInt(on[1]) }, 1 + holes.len);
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

// ---- private ----

fn has(ascending: []const u32, net: u32) bool {
    return std.sort.binarySearch(u32, ascending, net, struct {
        fn order(want: u32, at: u32) std.math.Order {
            return std.math.order(want, at);
        }
    }.order) != null;
}
