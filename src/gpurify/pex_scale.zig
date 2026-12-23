//! The PEX stage's what-if scaling (P38): the deck's `pex_scale` lines
//! applied, in deck order, to every network a run holds, before any net
//! selection or reduction, so a reduction weighs the scaled values. In:
//! the outputs of an extraction (nominal, corners, sensitivity ends), the
//! loaded design and its nets. Out: the networks scaled in place
//! (`extract.scale`), or a refusal naming a net no layout net carries.
//! New.
//!
//! Contents:
//! - `pub fn scaleOutputs(scratch: Allocator, run_arena: Allocator, loaded: *const Loaded, extracted: *const Extracted, out: *Outputs) Allocator.Error!?[]const u8`

const std = @import("std");
const Allocator = std.mem.Allocator;
const extract = @import("extract");
const ParasiticNetwork = extract.network.ParasiticNetwork;
const Loaded = @import("load.zig").Loaded;
const Extracted = @import("extracted.zig").Extracted;
const Outputs = @import("run.zig").Outputs;
const unplaced = @import("unplaced.zig");

/// Scales `out`'s networks by the deck's `pex_scale` lines; null when
/// done, else why the stage is refused.
pub fn scaleOutputs(scratch: Allocator, run_arena: Allocator, loaded: *const Loaded, extracted: *const Extracted, out: *Outputs) Allocator.Error!?[]const u8 {
    const rows = loaded.deck.deck.pex_models.scale.items;
    if (rows.len == 0) return null;
    const flags = try scratch.alloc(bool, extracted.nets.netCount());
    for (rows) |row| {
        @memset(flags, false);
        for (row.nets) |name| {
            // `get`, never `intern`: a name the run never saw is no net.
            const pieces = if (loaded.strings.get(name)) |id| extracted.ports.netsOf(id) else &.{};
            if (pieces.len == 0) return try std.fmt.allocPrint(run_arena, "pex_scale: no extracted net is named {s}{s}", .{ name, try unplaced.clause(run_arena, loaded, name) });
            for (pieces) |n| flags[@backingInt(n)] = true;
        }
        const f: extract.scale.Factors = .{ .resistance = row.factors[0], .capacitance = row.factors[1], .coupling = row.factors[2], .inductance = row.factors[3] };
        const nets: ?[]const bool = if (row.nets.len == 0) null else flags;
        if (out.parasitics) |*n| extract.scale.scale(n, f, nets);
        for (out.corners.items) |*c| extract.scale.scale(&c.network, f, nets);
        for (out.variations.items) |*v| for ([2]*ParasiticNetwork{ &v.plus, &v.minus }) |end| extract.scale.scale(end, f, nets);
    }
    return null;
}
