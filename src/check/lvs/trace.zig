//! Properties a deck traces under other names (`lvs trace`, report id L28;
//! Calibre's `TRACE PROPERTY`): the layout measures `wd` where the
//! reference card states `w`. In: the layout graph and the deck's trace
//! rows. Out: the graph with each traced layout parameter renamed to the
//! reference's name, before anything reads parameters by name; a layout
//! parameter already of that name is shadowed by the traced one and goes.
//! The bound the comparison holds the pair to is `controls.bound`'s.
//!
//! Contents:
//! - `pub fn renameTraced(gpa: Allocator, g: *Graph, controls: *const LvsControls) Allocator.Error!void`
//! - private `TraceCtx`: its `rewrite` is `pub` only because `graph.rewriteParams` looks it up at comptime

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const StrId = @import("geom").StrId;
const deck = @import("ingest").deck;
const DeviceKind = deck.DeviceKind;
const LvsControls = deck.LvsControls;
const LvsTrace = deck.LvsTrace;
const graph = @import("graph.zig");
const Graph = graph.Graph;
const Param = graph.Param;

const TraceCtx = struct {
    controls: *const LvsControls,

    pub fn rewrite(c: TraceCtx, gpa: Allocator, g: *const Graph, device: u32, out: *std.ArrayList(Param)) Allocator.Error!void {
        const kind = g.device_kind.items[device];
        const model = g.device_model.items[device];
        const params = g.paramsOf(device);
        const from = out.items.len;
        for (params) |p| {
            // A traced layout name becomes the reference's.
            if (renamed(c.controls, kind, model, p.name)) |row| {
                try out.append(gpa, .{ .name = row.reference, .value = p.value });
                continue;
            }
            // The reference's name, shadowed by a traced layout parameter.
            if (rowFor(c.controls, kind, model, p.name)) |row| {
                if (row.layout != p.name and stated(params, row.layout)) continue;
            }
            try out.append(gpa, p);
        }
        assert(out.items.len - from <= params.len);
    }
};

/// Renames every traced layout parameter of `g` to the reference's name.
/// Nothing changes without an `lvs trace` row.
pub fn renameTraced(gpa: Allocator, g: *Graph, controls: *const LvsControls) Allocator.Error!void {
    if (controls.trace.len == 0) return;
    const devices = g.deviceCount();
    try graph.rewriteParams(gpa, g, TraceCtx{ .controls = controls });
    assert(g.deviceCount() == devices);
}

// ---- private ----

/// The most specific trace row of a device of `kind` and `model` for the
/// reference's `param`.
fn rowFor(controls: *const LvsControls, kind: DeviceKind, model: StrId, param: StrId) ?*const LvsTrace {
    var best: ?*const LvsTrace = null;
    for (controls.trace) |*row| {
        if (row.reference != param or !row.target.covers(kind, model)) continue;
        if (best == null or row.target.rank() > best.?.target.rank()) best = row;
    }
    return best;
}

/// The row that renames layout parameter `name` of the device: one whose
/// layout name it is, the most specific for its reference name.
fn renamed(controls: *const LvsControls, kind: DeviceKind, model: StrId, name: StrId) ?*const LvsTrace {
    for (controls.trace) |row| {
        if (row.layout != name or row.reference == name or !row.target.covers(kind, model)) continue;
        const best = rowFor(controls, kind, model, row.reference).?;
        if (best.layout == name) return best;
    }
    return null;
}

fn stated(params: []const Param, name: StrId) bool {
    for (params) |p| if (p.name == name) return true;
    return false;
}
