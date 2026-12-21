//! Floorplan-stage runs of the grid and ESD checks (report E42): early in
//! a design the supply grid and the ESD network are not drawn yet, and a
//! grid or ESD rule over layers with no shapes finds nothing, which reads
//! as clean. Under `RunOptions.floorplan` each such rule that ran is
//! refused instead, naming the layers it reads that hold no shape. In: the
//! loaded deck and store and the run's records. Out: `Outputs.runs` and
//! `Outputs.refusals`.
//!
//! The layers a rule reads: its own layer arguments when it states any
//! (`em_current_density(met1, via1; ..)`), else every conductor and via cut
//! of the deck's connectivity, which its network is built from. A rule's
//! findings stay listed: a partial grid's numbers are not signoff, and the
//! refusal says why.
//!
//! Contents:
//! - `pub fn isGridOrEsd(kind: []const u8) bool`
//! - `pub fn refuseMissingInto(run_arena: Allocator, loaded: *const Loaded, out: *Outputs) Allocator.Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const LayerId = geom.LayerId;
const Loaded = @import("load.zig").Loaded;
const Outputs = @import("run.zig").Outputs;

/// The kinds a floorplan run holds to their layers: the supply grid's
/// (IR drop, electromigration, point-to-point resistance) and every ESD
/// kind.
const grid_kinds = [_][]const u8{ "ir_drop", "dynamic_ir_drop", "p2p_resistance", "electromigration", "em_current_density", "em_rms", "em_peak", "em_thermal", "rail_clamp" };

/// Whether rules of engine kind `kind` are grid or ESD rules.
pub fn isGridOrEsd(kind: []const u8) bool {
    if (std.mem.startsWith(u8, kind, "esd_")) return true;
    for (grid_kinds) |k| if (std.mem.eql(u8, k, kind)) return true;
    return false;
}

/// Refuses each grid or ESD rule that ran over a layer with no shape,
/// naming those layers in its refusal, in deck order.
pub fn refuseMissingInto(run_arena: Allocator, loaded: *const Loaded, out: *Outputs) Allocator.Error!void {
    const d = &loaded.deck.deck;
    const conn = d.connectivity;
    var network: std.ArrayList(LayerId) = .empty;
    try network.appendSlice(run_arena, conn.conductors);
    try network.appendSlice(run_arena, conn.via_cut);
    assert(network.items.len == conn.conductors.len + conn.via_cut.len);
    var missing: std.ArrayList(u8) = .empty;
    for (d.rules.spec) |spec| {
        if (!isGridOrEsd(loaded.strings.resolve(spec.kind))) continue;
        const run = for (out.runs.items) |*r| {
            if (r.rule == spec.id) break r;
        } else continue;
        if (run.outcome != .ran) continue;
        const own = d.rules.layersOf(spec);
        const layers = if (own.len > 0) own else network.items;
        missing.clearRetainingCapacity();
        for (layers) |l| {
            if (!empty(loaded, l)) continue;
            if (missing.items.len > 0) try missing.appendSlice(run_arena, ", ");
            try missing.appendSlice(run_arena, loaded.strings.resolve(d.layers.name(l)));
        }
        if (missing.items.len == 0) continue;
        run.outcome = .refused;
        const why = try std.fmt.allocPrint(run_arena, "floorplan: no shape on {s} yet, so the rule is not clean", .{missing.items});
        try out.refusals.append(run_arena, .{ .rule = spec.id, .why = why });
    }
}

// ---- private ----

fn empty(loaded: *const Loaded, layer: LayerId) bool {
    const store = &loaded.store;
    if (@backingInt(layer) >= store.layerCount()) return true;
    const rows = store.polysOnLayer(layer);
    return rows.start == rows.end;
}
