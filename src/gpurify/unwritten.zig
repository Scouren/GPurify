//! What a shipped deck knows it leaves out, made visible (gap F30). In: the
//! deck's `unwritten` lines (docs/src/reference/deck/layers.md) and the
//! loaded layout. Out: one refused run per line whose layer the layout
//! draws, with the foundry rules or devices it names as the reason, so a
//! run over a drawn eFuse, SRAM or LDMOS never reads as clean. A line
//! whose layers hold nothing adds nothing. Read once per line, never per
//! shape.
//!
//! Contents:
//! - `pub const Request = struct`
//! - `pub fn refuseInto(run_arena: Allocator, loaded: *const Loaded, request: Request, out: *Outputs) Allocator.Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const LayerId = geom.LayerId;
const StrId = geom.StrId;
const ingest = @import("ingest");
const What = ingest.deck.unwritten.What;
const check = @import("check");
const SkipReason = check.report.SkipReason;
const Loaded = @import("load.zig").Loaded;
const Outputs = @import("run.zig").Outputs;

/// Which lines a stage reports: its half of them, the ids the run did not
/// select, and why none was, for a recipe or the early subset (each holds
/// deck rules alone).
pub const Request = struct { what: What, deselected: []const StrId, all_off: ?SkipReason };

/// One row, examined 0, per line of `request.what` with a layer the layout
/// draws, in deck order: refused, its reason in `out.refusals`, or skipped
/// as a deselected rule is. The same rows whether load built the flat store
/// or kept the hierarchy.
pub fn refuseInto(run_arena: Allocator, loaded: *const Loaded, request: Request, out: *Outputs) Allocator.Error!void {
    const before = out.runs.items.len;
    const lines = loaded.deck.deck.unwritten;
    for (lines) |line| {
        assert(line.layers.len > 0 and line.names.len > 0);
        if (line.what != request.what) continue;
        var drawn: std.ArrayList([]const u8) = .empty;
        for (line.layers) |l| if (isDrawn(loaded, l)) try drawn.append(run_arena, loaded.strings.resolve(loaded.deck.deck.layers.name(l)));
        if (drawn.items.len == 0) continue;
        const off = request.all_off orelse if (std.mem.findScalar(StrId, request.deselected, line.id) != null) SkipReason.not_selected else null;
        if (off) |reason| {
            try out.runs.append(run_arena, .{ .rule = line.id, .outcome = .{ .skipped = reason }, .examined = 0, .violations = 0 });
            continue;
        }
        const verb = switch (line.what) {
            .rules => "checks none of",
            .devices => "recognises none of",
        };
        const why = try std.fmt.allocPrint(run_arena, "the layout draws {s}, and the deck {s} {s}", .{ try std.mem.join(run_arena, " and ", drawn.items), verb, try std.mem.join(run_arena, ", ", line.names) });
        try out.runs.append(run_arena, .{ .rule = line.id, .outcome = .refused, .examined = 0, .violations = 0 });
        try out.refusals.append(run_arena, .{ .rule = line.id, .why = why });
    }
    assert(out.runs.items.len - before <= lines.len);
}

// ---- private ----

/// Whether any shape of the checked cells is on `layer`. A run that keeps
/// the hierarchy derives none, and load keeps it only when it need not
/// (`hier_drc.need`, `lvs_by_cell`).
fn isDrawn(loaded: *const Loaded, layer: LayerId) bool {
    if (loaded.netlist_only) return false;
    if (loaded.hierarchy) |*hs| {
        assert(@backingInt(layer) < loaded.deck.deck.layers.derived_start);
        return std.mem.findScalar(LayerId, hs.ring_layer.items, layer) != null;
    }
    return loaded.store.polysOnLayer(layer).len() > 0;
}
