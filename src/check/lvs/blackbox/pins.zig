//! A black box's pins found by connectivity (report id L29, catalog
//! LVS-033). A box's boundary nets hold a conductor shape drawn under the
//! box and one drawn outside it, by its parent or another box; a boundary
//! net no pin label of the box names is an unlabelled pin, paired with the
//! reference port no label names when that pairing is the only one. In:
//! the design's nets, the rows each box drew. Out: per box, its boundary
//! nets; per unlabelled pin, a port position.
//! Limits: only drawn conductor shapes say where a net runs, so a box
//! joined to its parent through a derived conductor alone (a diffusion the
//! two draw apart) shows no pin there.
//!
//! Contents:
//! - `pub const Boundary = struct`, `Boundary.netsOf(b: *const Boundary, box: u32) []const u32`, `deinit`
//! - `pub fn boundaryInto(gpa: Allocator, design: Design, layers: *const LayerTable, p: *const Provenance, out: *Boundary) Allocator.Error!void`
//! - `pub fn pairUnlabelled(unlabelled: []const u32, free_ports: []const u32, swappable: bool, past: usize, out: []u32) bool`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const ingest = @import("ingest");
const LayerTable = ingest.deck.LayerTable;
const Provenance = ingest.provenance.Provenance;
const no_box = ingest.provenance.no_box;
const Design = @import("../project.zig").Design;

/// Per box, its boundary nets ascending: CSR, `start` one row per box plus
/// a terminator.
pub const Boundary = struct {
    start: std.ArrayList(u32) = .empty,
    nets: std.ArrayList(u32) = .empty,

    pub fn deinit(b: *Boundary, gpa: Allocator) void {
        b.start.deinit(gpa);
        b.nets.deinit(gpa);
    }

    /// Box `box`'s boundary nets, ascending.
    pub fn netsOf(b: *const Boundary, box: u32) []const u32 {
        return b.nets.items[b.start.items[box]..b.start.items[box + 1]];
    }
};

/// Every box's boundary nets into `out` (cleared and refilled): a net,
/// not the substrate's alone, whose drawn shapes lie under two owners or
/// more, the box one of them (an owner a box, or no box).
pub fn boundaryInto(gpa: Allocator, design: Design, layers: *const LayerTable, p: *const Provenance, out: *Boundary) Allocator.Error!void {
    const nets = design.nets;
    out.start.clearRetainingCapacity();
    out.nets.clearRetainingCapacity();
    var pairs: std.ArrayList([2]u32) = .empty;
    defer pairs.deinit(gpa);
    var owners: std.ArrayList(u32) = .empty;
    defer owners.deinit(gpa);
    for (0..nets.netCount()) |n| {
        if (nets.global_only.items[n]) continue;
        owners.clearRetainingCapacity();
        for (nets.polys.items[nets.net_start.items[n]..nets.net_start.items[n + 1]]) |poly| {
            if (layers.isDerived(design.store.polyLayer(poly))) continue;
            try owners.append(gpa, p.boxOfRow(@backingInt(poly)) orelse no_box);
        }
        std.mem.sortUnstable(u32, owners.items, {}, std.sort.asc(u32));
        const distinct = uniqueInPlace(owners.items);
        if (distinct.len < 2) continue;
        for (distinct) |owner| if (owner != no_box) try pairs.append(gpa, .{ owner, @intCast(n) });
    }
    std.mem.sortUnstable([2]u32, pairs.items, {}, lessPair);
    const count = p.blackBoxCount();
    try out.start.ensureTotalCapacity(gpa, count + 1);
    try out.nets.ensureTotalCapacity(gpa, pairs.items.len);
    var at: usize = 0;
    for (0..count) |box| {
        out.start.appendAssumeCapacity(@intCast(out.nets.items.len));
        while (at < pairs.items.len and pairs.items[at][0] == box) : (at += 1) out.nets.appendAssumeCapacity(pairs.items[at][1]);
    }
    out.start.appendAssumeCapacity(@intCast(out.nets.items.len));
    assert(at == pairs.items.len);
    assert(out.start.items.len == count + 1);
}

/// Port positions for a box's unlabelled pins (`unlabelled`, its boundary
/// nets no label names) into `out`, one per pin; `free_ports` are the
/// positions of the reference ports no label of it names. One pin and one
/// port pair; as many pins as ports pair in order when `swappable` (every
/// free port of one `lvs swappable` class, so any order is the same); with
/// no free port, each pin takes a position from `past` on, which no
/// reference terminal holds. Returns false where the pairing is ambiguous.
pub fn pairUnlabelled(unlabelled: []const u32, free_ports: []const u32, swappable: bool, past: usize, out: []u32) bool {
    assert(out.len == unlabelled.len);
    assert(free_ports.len == 0 or free_ports[free_ports.len - 1] < past);
    if (unlabelled.len == 0) return true;
    if (free_ports.len == 0) {
        for (out, 0..) |*o, i| o.* = @intCast(past + i);
        return true;
    }
    const single = unlabelled.len == 1 and free_ports.len == 1;
    if (!single and !(swappable and unlabelled.len == free_ports.len)) return false;
    @memcpy(out, free_ports);
    return true;
}

// ---- private ----

fn uniqueInPlace(sorted: []u32) []u32 {
    var unique: usize = 0;
    for (sorted) |v| {
        if (unique > 0 and sorted[unique - 1] == v) continue;
        sorted[unique] = v;
        unique += 1;
    }
    return sorted[0..unique];
}

fn lessPair(_: void, a: [2]u32, b: [2]u32) bool {
    return if (a[0] != b[0]) a[0] < b[0] else a[1] < b[1];
}
