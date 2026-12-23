//! The PEX stage's net selection (P34): the deck's `pex_select` lines
//! applied to every network a run holds. In: the outputs of an extraction
//! (nominal, corners, sensitivity ends), the loaded design and its nets.
//! Out: each network kept to the selected nets (`extract.select`), or a
//! refusal naming a net no layout net carries. New.
//!
//! `pex_select nets "A" ..` keeps every net a name labels (each piece of
//! an open); `pex_select active` keeps every net a device terminal sits on
//! or a label names, so floating metal and unlabelled dummies leave. Two
//! lines keep the union. The networks are extracted whole and then kept
//! to the selection, so a selected net's values are the full run's and a
//! selection saves output, not extraction time.
//!
//! The nets a run names to solve by boundary elements are found here too.
//!
//! Contents:
//! - `pub fn keptNetsInto(run_arena: Allocator, loaded: *const Loaded, extracted: *const Extracted, keep: []bool) Allocator.Error!?[]const u8`
//! - `pub fn selectOutputs(scratch: Allocator, run_arena: Allocator, loaded: *const Loaded, extracted: *const Extracted, out: *Outputs) Allocator.Error!?[]const u8`
//! - `pub fn namedNets(scratch: Allocator, run_arena: Allocator, loaded: *const Loaded, extracted: *const Extracted, names: []const []const u8, out: *std.ArrayList(u32)) Allocator.Error!?[]const u8`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const extract = @import("extract");
const ParasiticNetwork = extract.network.ParasiticNetwork;
const Loaded = @import("load.zig").Loaded;
const Extracted = @import("extracted.zig").Extracted;
const Outputs = @import("run.zig").Outputs;
const unplaced = @import("unplaced.zig");

/// Sets `keep[net]` (one per layout net) for every net the deck's
/// `pex_select` lines select, every flag set when there is none; null when
/// done, else why the stage is refused.
pub fn keptNetsInto(run_arena: Allocator, loaded: *const Loaded, extracted: *const Extracted, keep: []bool) Allocator.Error!?[]const u8 {
    assert(keep.len == extracted.nets.netCount());
    const select = loaded.deck.deck.pex_models.select;
    @memset(keep, !select.any());
    for (select.nets.items) |name| {
        // `get`, never `intern`: a name the run never saw is no net.
        const pieces = if (loaded.strings.get(name)) |id| extracted.ports.netsOf(id) else &.{};
        if (pieces.len == 0) return try std.fmt.allocPrint(run_arena, "pex_select: no extracted net is named {s}{s}", .{ name, try unplaced.clause(run_arena, loaded, name) });
        for (pieces) |n| keep[@backingInt(n)] = true;
    }
    if (select.active) {
        for (extracted.devices.terminal_net.items) |n| keep[@backingInt(n)] = true;
        for (extracted.ports.net.items) |n| keep[@backingInt(n)] = true;
    }
    return null;
}

/// Keeps `out`'s networks to the deck's `pex_select` nets; null when done
/// (or when the deck selects nothing), else why the stage is refused.
pub fn selectOutputs(scratch: Allocator, run_arena: Allocator, loaded: *const Loaded, extracted: *const Extracted, out: *Outputs) Allocator.Error!?[]const u8 {
    if (!loaded.deck.deck.pex_models.select.any()) return null;
    const keep = try scratch.alloc(bool, extracted.nets.netCount());
    if (try keptNetsInto(run_arena, loaded, extracted, keep)) |why| return why;
    if (out.parasitics) |*n| try keptInPlace(run_arena, n, keep);
    for (out.corners.items) |*corner| try keptInPlace(run_arena, &corner.network, keep);
    for (out.variations.items) |*v| {
        try keptInPlace(run_arena, &v.plus, keep);
        try keptInPlace(run_arena, &v.minus, keep);
    }
    return null;
}

/// The nets `names` label, the `--quasistatic` nets, ascending and each
/// once (a net named twice is one conductor: solved twice, it is a
/// singular system that never converges), appended to `out` in
/// `scratch`; null when done. A name on no net, or on several (an open),
/// returns the refusal, in `run_arena`, before any extraction.
pub fn namedNets(scratch: Allocator, run_arena: Allocator, loaded: *const Loaded, extracted: *const Extracted, names: []const []const u8, out: *std.ArrayList(u32)) Allocator.Error!?[]const u8 {
    assert(out.items.len == 0);
    for (names) |name| {
        // `get`, never `intern`: a name the run never saw is not a net.
        const pieces = if (loaded.strings.get(name)) |id| extracted.ports.netsOf(id) else &.{};
        switch (pieces.len) {
            1 => try out.append(scratch, @backingInt(pieces[0])),
            0 => return try std.fmt.allocPrint(run_arena, "no extracted net is named {s}, so it cannot be field solved{s}", .{ name, try unplaced.clause(run_arena, loaded, name) }),
            else => return try std.fmt.allocPrint(run_arena, "{s} labels {d} disconnected nets, an open, so no one net of that name can be field solved", .{ name, pieces.len }),
        }
    }
    std.mem.sort(u32, out.items, {}, std.sort.asc(u32));
    out.shrinkRetainingCapacity(dedup(out.items).len);
    assert(std.sort.isSorted(u32, out.items, {}, std.sort.asc(u32)));
    return null;
}

// ---- private ----

/// `n` replaced by its kept nets, built in `run_arena`, which owns the
/// run's networks' lists.
fn keptInPlace(run_arena: Allocator, n: *ParasiticNetwork, keep: []const bool) Allocator.Error!void {
    var kept: ParasiticNetwork = .empty;
    try extract.select.keepNetsInto(run_arena, n, keep, &kept);
    n.* = kept;
}

/// `sorted` with each value once, at its front.
fn dedup(sorted: []u32) []u32 {
    if (sorted.len == 0) return sorted;
    var n: usize = 1;
    for (sorted[1..]) |v| if (v != sorted[n - 1]) {
        sorted[n] = v;
        n += 1;
    };
    return sorted[0..n];
}
