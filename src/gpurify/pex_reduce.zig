//! The PEX stage's network reduction (P33): the deck's `pex_reduce` lines
//! applied to every network a run holds. In: the outputs of an extraction
//! (nominal, corners, sensitivity ends), the loaded design and its nets.
//! Out: the same networks reduced in place, or a refusal. New.
//!
//! The nominal network decides: its port nodes and device-terminal nodes
//! are kept (`subckt_build.anchorsInto`), the policies eliminate on its
//! values, and every other network replays the same eliminations in the
//! same order (`extract.elimination.replay`), so the corners and the
//! sensitivity ends keep the nominal's nodes and resistor topology and the
//! envelope, triplet and sensitivity writers still align them. Couplings
//! are grounded by the ratio on each network's own totals.
//!
//! Contents:
//! - `pub fn reduceOutputs(scratch: Allocator, run_arena: Allocator, loaded: *const Loaded, extracted: *const Extracted, out: *Outputs) Allocator.Error!?[]const u8`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const extract = @import("extract");
const ParasiticNetwork = extract.network.ParasiticNetwork;
const Loaded = @import("load.zig").Loaded;
const Extracted = @import("extracted.zig").Extracted;
const Outputs = @import("run.zig").Outputs;
const subckt_build = @import("subckt_build.zig");

/// Reduces `out`'s networks by the deck's `pex_reduce` lines; null when
/// done (or when no line changes a network), else why the stage is
/// refused, naming the network that could not follow the nominal's order.
pub fn reduceOutputs(scratch: Allocator, run_arena: Allocator, loaded: *const Loaded, extracted: *const Extracted, out: *Outputs) Allocator.Error!?[]const u8 {
    const reduction = loaded.deck.deck.pex_models.reduction;
    if (reduction.pi) return "pex_reduce pi: no writer emits reduced (`*R_NET`) nets yet, so the pi models would go nowhere";
    if (!reduction.changesNetwork()) return null;
    const nominal = if (out.parasitics) |*n| n else return null;
    const keep = try scratch.alloc(bool, nominal.nodeCount());
    subckt_build.anchorsInto(scratch, loaded, extracted, out, nominal, keep) catch |err| switch (err) {
        error.Refused => return "pex_reduce: a label's or a device terminal's layer is not valid geometry, so the nodes to keep cannot be placed",
        error.OutOfMemory => return error.OutOfMemory,
    };
    // Reduced in scratch, each written back into the run arena whole: the
    // run's networks' lists are the run arena's.
    var order: std.ArrayList(u32) = .empty;
    var work = try copyOf(scratch, nominal);
    try extract.elimination.reduce(scratch, &work, keep, reduction, &order);
    nominal.* = try copyOf(run_arena, &work);
    for (out.corners.items) |*corner| {
        assert(corner.network.nodeCount() == keep.len);
        work = try copyOf(scratch, &corner.network);
        extract.elimination.replay(scratch, &work, keep, reduction, order.items) catch |err| switch (err) {
            error.NotEliminable => return try notFollowed(run_arena, try std.fmt.allocPrint(run_arena, "of corner {s}", .{loaded.strings.resolve(corner.name)})),
            error.OutOfMemory => return error.OutOfMemory,
        };
        corner.network = try copyOf(run_arena, &work);
    }
    for (out.variations.items) |*v| {
        for ([2]*ParasiticNetwork{ &v.plus, &v.minus }) |end| {
            work = try copyOf(scratch, end);
            extract.elimination.replay(scratch, &work, keep, reduction, order.items) catch |err| switch (err) {
                error.NotEliminable => return try notFollowed(run_arena, "of a sensitivity"),
                error.OutOfMemory => return error.OutOfMemory,
            };
            end.* = try copyOf(run_arena, &work);
        }
    }
    return null;
}

// ---- private ----

/// The refusal when a network could not be reduced as the nominal was.
fn notFollowed(run_arena: Allocator, which: []const u8) Allocator.Error![]const u8 {
    return std.fmt.allocPrint(run_arena, "pex_reduce: the network {s} cannot eliminate a node the nominal network eliminated (it is pinned there, or has no conductance), so its reduction would not align with the nominal's", .{which});
}

/// `n`'s columns copied into `arena`.
fn copyOf(arena: Allocator, n: *const ParasiticNetwork) Allocator.Error!ParasiticNetwork {
    var out: ParasiticNetwork = .empty;
    inline for (@typeInfo(ParasiticNetwork).@"struct".field_names) |f| try @field(out, f).appendSlice(arena, @field(n, f).items);
    return out;
}
