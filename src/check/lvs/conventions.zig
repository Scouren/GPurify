//! The reference netlist read the way the deck's `lvs` conventions say its
//! writer wrote it, and the pins a deck leaves out of the comparison
//! (report id L17, catalog LVS-078). In: a projected graph and the deck's `lvs` controls.
//! Out: the same graph rewritten in place: a card's count gathered into `m`,
//! a transistor's `w` and `l` traded, its unstated diffusions implied, the
//! ignored pins gone.
//! Cites: the switches are named by Calibre (`LVS REVERSE WL`, `LVS SPICE
//! MULTIPLIER NAME`, `LVS SPICE IMPLIED MOS AREA`, in the OpenSERDES sky130
//! report) and by IC Validator (`spice_multiplier_names`, `optional_pins`
//! with `pin_compared`, in FreePDK3's runset); their manuals are not public,
//! so each rule is stated in full here and in docs/src/reference/deck/lvs-controls.md.
//! The implied diffusion is BSIM4's `perMod = 1` perimeter of a rectangle,
//! the measure the layout side takes of a drawn one (catalog LVS-060).
//!
//! Contents:
//! - `pub fn readsConventions(controls: *const LvsControls) bool`
//! - `pub fn applyConventions(gpa: Allocator, g: *Graph, controls: *const LvsControls, names: ParamNames) Allocator.Error!void`
//! - `pub fn dropIgnoredPins(gpa: Allocator, g: *Graph, controls: *const LvsControls) Allocator.Error!void`
//! - private `ConventionCtx`: its `rewrite` is `pub` only because `graph.rewriteParams` looks it up at comptime

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const StrId = geom.StrId;
const LvsControls = @import("ingest").deck.LvsControls;
const roleAt = @import("../topology/device.zig").roleAt;
const graph = @import("graph.zig");
const Graph = graph.Graph;
const Param = graph.Param;
const ParamNames = @import("reduce/root.zig").ParamNames;

const ConventionCtx = struct {
    controls: *const LvsControls,
    names: ParamNames,

    pub fn rewrite(c: ConventionCtx, gpa: Allocator, g: *const Graph, device: u32, out: *std.ArrayList(Param)) Allocator.Error!void {
        const params = g.paramsOf(device);
        const first = out.items.len;
        // The card's count: `m` times each multiplier name it states.
        var count: f64 = 1.0;
        var counted = false;
        for (params) |p| if (std.mem.indexOfScalar(StrId, c.controls.multiplier_name, p.name) != null) {
            count *= p.value;
            counted = true;
        };
        for (params) |p| {
            if (std.mem.indexOfScalar(StrId, c.controls.multiplier_name, p.name) != null) continue;
            try out.append(gpa, p);
        }
        if (counted) {
            const m = c.names.multiplier.?;
            const at = for (out.items[first..], first..) |p, k| {
                if (p.name == m) break k;
            } else null;
            if (at) |k| out.items[k].value *= count else try out.append(gpa, .{ .name = m, .value = count });
        }
        if (g.device_kind.items[device] != .mos) return;
        const mine = out.items[first..];
        if (c.controls.reverse_wl) for (mine) |*p| {
            if (p.name == c.names.width.?) p.name = c.names.length.? else if (p.name == c.names.length.?) p.name = c.names.width.?;
        };
        const nm = c.controls.implied_diffusion_nm orelse return;
        const w = for (mine) |p| {
            if (p.name == c.names.width.?) break p.value;
        } else return;
        const len = nm * 1e-9;
        // `as`, `ad`, `ps`, `pd`: a rectangle `w` by `len`, its whole edge.
        const implied = [4]f64{ w * len, w * len, 2.0 * (w + len), 2.0 * (w + len) };
        for (c.names.diffusion, implied) |name, value| {
            const stated = for (out.items[first..]) |p| {
                if (p.name == name.?) break true;
            } else false;
            if (!stated) try out.append(gpa, .{ .name = name.?, .value = value });
        }
    }
};

/// Whether the deck states a convention `applyConventions` reads.
pub fn readsConventions(controls: *const LvsControls) bool {
    return controls.multiplier_name.len > 0 or controls.reverse_wl or controls.implied_diffusion_nm != null;
}

/// Rewrites the reference graph `g` by the deck's conventions, each card
/// on its own:
/// - every `lvs multiplier_name` parameter it states is gone, and its `m`
///   is the product of `m` (1 when unstated) and each of them, written
///   where `m` was or last;
/// - under `lvs reverse_wl`, a transistor's `w` is its `l` and back;
/// - under `lvs implied_mos_area len`, a transistor stating `w` and not
///   `as` (`ad`) has `w·len`, and not `ps` (`pd`) has `2·(w + len)`, after
///   the trade.
/// Asserts that every name a stated convention writes is interned (the
/// deck's lowering interns them).
pub fn applyConventions(gpa: Allocator, g: *Graph, controls: *const LvsControls, names: ParamNames) Allocator.Error!void {
    if (controls.multiplier_name.len > 0) assert(names.multiplier != null);
    if (controls.reverse_wl) assert(names.width != null and names.length != null);
    if (controls.implied_diffusion_nm != null) for (names.diffusion) |d| assert(d != null);
    const devices = g.deviceCount();
    try graph.rewriteParams(gpa, g, ConventionCtx{ .controls = controls, .names = names });
    assert(g.deviceCount() == devices);
}

/// Drops every terminal an `lvs ignore_pin` row names from the model's
/// devices of `g`; the nets stay. Run on both sides before roles are
/// assigned, so a pin's role is still the one its position gives.
pub fn dropIgnoredPins(gpa: Allocator, g: *Graph, controls: *const LvsControls) Allocator.Error!void {
    if (controls.ignore_pin.len == 0) return;
    const terminals = g.terminal_net.items.len;
    var kept: usize = 0;
    var from: u32 = 0;
    // In place: kept terminals only move left.
    for (0..g.deviceCount()) |device| {
        const to = g.device_terminal_start.items[device + 1];
        const kind = g.device_kind.items[device];
        for (from..to) |slot| {
            const role = g.terminal_role.items[slot];
            const ignored = for (controls.ignore_pin) |row| {
                if (row.model == g.device_model.items[device] and graph.roleEql(roleAt(kind, row.position), role)) break true;
            } else false;
            if (ignored) continue;
            g.terminal_net.items[kept] = g.terminal_net.items[slot];
            g.terminal_role.items[kept] = role;
            kept += 1;
        }
        from = to;
        g.device_terminal_start.items[device + 1] = @intCast(kept);
    }
    assert(kept <= terminals);
    g.terminal_net.shrinkRetainingCapacity(kept);
    g.terminal_role.shrinkRetainingCapacity(kept);
    try graph.transposeInto(gpa, g, g.netCount());
}
