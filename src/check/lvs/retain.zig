//! Devices and nets a deck's `lvs` statements take out of the comparison,
//! and nets they join: `lvs ignore`, `lvs ignore_shorted`, `lvs max_res`,
//! `lvs min_caps`, `lvs filter_unused`, `lvs ignore_parameter`, and the
//! must-connect nets of `lvs connect_implicit`/`lvs connect_explicit`. In:
//! a `Graph` and the controls. Out: the graph rewritten in place, and the
//! rows kept. Ported from crates/check/src/lvs/controls.rs (`left_out`,
//! `drop_ignored_devices`, `filter_unused`, `retain_devices`,
//! `must_connect`, `join_must_connect`, `restore_rows`,
//! `drop_ignored_params`).
//!
//! Contents:
//! - `pub fn dropIgnoredDevices(gpa: Allocator, g: *Graph, controls: *const LvsControls, values: [2]?StrId, kept: *std.ArrayList(u32)) Allocator.Error!bool`
//! - `pub fn filterUnused(gpa: Allocator, g: *Graph, controls: *const LvsControls, kept: *std.ArrayList(u32)) Allocator.Error!bool`
//! - `pub fn filterUnusedBy(gpa: Allocator, g: *Graph, controls: *const LvsControls, options: []const UnusedFilter, kept: *std.ArrayList(u32)) Allocator.Error!bool`
//! - `pub fn retainDevices(gpa: Allocator, g: *Graph, kept: []const u32) Allocator.Error!void`
//! - `pub fn mustConnect(name: StrId, strings: *const StrTable, controls: *const LvsControls) bool`
//! - `pub fn quietJoin(name: StrId, controls: *const LvsControls) bool`
//! - `pub fn joinMustConnect(gpa: Allocator, g: *Graph, controls: *const LvsControls, strings: *const StrTable) Allocator.Error!void`
//! - `pub fn keepPorts(g: *Graph, names: []const StrId) void`
//! - `pub fn dropPorts(g: *Graph) void`
//! - `pub fn addGlobalPorts(gpa: Allocator, g: *Graph, globals: []const StrId) Allocator.Error!void`
//! - `pub fn keepOneName(gpa: Allocator, g: *Graph, strings: *const StrTable, controls: *const LvsControls) Allocator.Error!void`
//! - `pub fn restoreRows(rows: []u32, kept: []const u32) void`
//! - `pub fn dropIgnoredParams(gpa: Allocator, g: *Graph, controls: *const LvsControls) Allocator.Error!void`
//! - private `IgnoreCtx`: its `rewrite` is `pub` only because `graph.rewriteParams` looks it up at comptime

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const StrId = geom.StrId;
const StrTable = geom.StrTable;
const ingest = @import("ingest");
const LvsControls = ingest.deck.LvsControls;
const globMatches = ingest.globMatches;
const graph = @import("graph.zig");
const Graph = graph.Graph;
const Param = graph.Param;
const no_net = graph.no_net;
const UnusedFilter = ingest.deck.UnusedFilter;
const filter = @import("filter.zig");

const IgnoreCtx = struct {
    controls: *const LvsControls,

    pub fn rewrite(c: IgnoreCtx, gpa: Allocator, g: *const Graph, device: u32, out: *std.ArrayList(Param)) Allocator.Error!void {
        const model = g.device_model.items[device];
        for (g.paramsOf(device)) |p| {
            const ignored = for (c.controls.ignore_parameter) |row| (if (row.model == model and row.param == p.name) break true) else false;
            if (!ignored) try out.append(gpa, p);
        }
    }
};

/// Drops every device `lvs ignore`, `lvs ignore_shorted`, `lvs max_res` or
/// `lvs min_caps` leaves out (`values` names `r` and `c`) with the nets only
/// they reached, as if never drawn or written. Returns whether anything was
/// dropped; then `kept` holds the given rows kept, ascending.
pub fn dropIgnoredDevices(gpa: Allocator, g: *Graph, controls: *const LvsControls, values: [2]?StrId, kept: *std.ArrayList(u32)) Allocator.Error!bool {
    kept.clearRetainingCapacity();
    if (controls.ignore.len == 0 and controls.ignore_shorted.len == 0 and controls.max_res == null and controls.min_caps == null) return false;
    for (0..g.deviceCount()) |d| {
        if (!leftOut(g, @intCast(d), controls, values)) try kept.append(gpa, @intCast(d));
    }
    if (kept.items.len == g.deviceCount()) return false;
    try retainDevices(gpa, g, kept.items);
    return true;
}

/// Drops every layout device the deck's `lvs filter_unused` options match:
/// `filterUnusedBy` with the layout's options.
pub fn filterUnused(gpa: Allocator, g: *Graph, controls: *const LvsControls, kept: *std.ArrayList(u32)) Allocator.Error!bool {
    return filterUnusedBy(gpa, g, controls, controls.filter_unused, kept);
}

/// Drops every device an `lvs filter_unused` option of `options` matches
/// (catalog LVS-048; Calibre's `LVS FILTER UNUSED OPTION`, US 8,751,985 B1
/// col. 7, for `ae af ag c u`; `k p q` GPurify's own, report id L27), with
/// the nets only they reached. Each device is judged on the graph as given;
/// with `q`, again on what is left, until nothing more goes. Returns
/// whether anything was dropped; then `kept` holds the rows kept.
pub fn filterUnusedBy(gpa: Allocator, g: *Graph, controls: *const LvsControls, options: []const UnusedFilter, kept: *std.ArrayList(u32)) Allocator.Error!bool {
    kept.clearRetainingCapacity();
    if (options.len == 0) return false;
    const again = std.mem.indexOfScalar(UnusedFilter, options, .q) != null;
    const given = g.deviceCount();
    // Each current device's row in the graph given.
    var rows: std.ArrayList(u32) = .empty;
    defer rows.deinit(gpa);
    for (0..given) |d| try rows.append(gpa, @intCast(d));
    var survivors: std.ArrayList(u32) = .empty;
    defer survivors.deinit(gpa);
    var dropped = false;
    // Each round that continues drops a device: at most `given` rounds.
    for (0..@as(usize, given) + 1) |_| {
        const nets = g.netCount();
        const is_port = try gpa.alloc(bool, 3 * @as(usize, nets));
        defer gpa.free(is_port);
        @memset(is_port[0..nets], false);
        for (g.port_net.items) |n| is_port[n] = true;
        // `k` and `p` read paths to a pad: a port or a supply net.
        const pad = is_port[nets .. 2 * nets];
        const reach = is_port[2 * nets ..];
        for (pad, 0..) |*r, n| r.* = is_port[n] or supply(g, controls, @intCast(n));
        try filter.padReachInto(gpa, g, pad, reach);
        survivors.clearRetainingCapacity();
        for (0..g.deviceCount()) |d| {
            if (!unused(g, @intCast(d), controls, options, is_port[0..nets], reach)) try survivors.append(gpa, @intCast(d));
        }
        if (survivors.items.len == g.deviceCount()) break;
        try retainDevices(gpa, g, survivors.items);
        for (survivors.items, 0..) |r, at| rows.items[at] = rows.items[r];
        rows.shrinkRetainingCapacity(survivors.items.len);
        dropped = true;
        if (!again) break;
    }
    if (!dropped) return false;
    try kept.appendSlice(gpa, rows.items);
    assert(kept.items.len == g.deviceCount());
    return true;
}

/// Keeps only device rows `kept` (ascending), dropping every net that lost
/// its last terminal with the others and is no port. A net nothing ever
/// held stays. Survivors keep their order.
pub fn retainDevices(gpa: Allocator, g: *Graph, kept: []const u32) Allocator.Error!void {
    const nets = g.netCount();
    const held = try gpa.alloc(bool, nets);
    defer gpa.free(held);
    @memset(held, false);
    for (g.port_net.items) |n| held[n] = true;
    for (kept) |d| for (g.terminalsOf(d).nets) |n| {
        if (n < nets) held[n] = true;
    };
    const new_net = try gpa.alloc(u32, nets);
    defer gpa.free(new_net);
    var next: u32 = 0;
    for (new_net, 0..) |*slot, n| {
        const survives = held[n] or g.terminalsOn(@intCast(n)).devices.len == 0;
        slot.* = if (survives) next else no_net;
        next += @intFromBool(survives);
    }
    var out: Graph = .{};
    errdefer out.deinit(gpa);
    for (g.net_name.items, new_net) |name, slot| if (slot != no_net) try out.net_name.append(gpa, name);
    for (g.net_origin.items, 0..) |origin, n| if (new_net[n] != no_net) try out.net_origin.append(gpa, origin);
    for (g.port_net.items) |n| try out.port_net.append(gpa, new_net[n]);
    try out.device_terminal_start.append(gpa, 0);
    try out.device_param_start.append(gpa, 0);
    for (kept) |d| {
        try out.device_kind.append(gpa, g.device_kind.items[d]);
        try out.device_model.append(gpa, g.device_model.items[d]);
        const t = g.terminalsOf(d);
        for (t.nets) |n| try out.terminal_net.append(gpa, if (n < nets) new_net[n] else no_net);
        try out.terminal_role.appendSlice(gpa, t.roles);
        try out.device_terminal_start.append(gpa, @intCast(out.terminal_net.items.len));
        try out.param.appendSlice(gpa, g.paramsOf(d));
        try out.device_param_start.append(gpa, @intCast(out.param.items.len));
    }
    try graph.transposeInto(gpa, &out, next);
    g.deinit(gpa);
    g.* = out;
}

/// Whether a layout net labelled `name` is a must-connect net: its label
/// matches an `lvs connect_implicit` pattern, is in an `lvs
/// connect_explicit` group, or is a name a colon label gave under `lvs
/// virtual_connect colon`.
pub fn mustConnect(name: StrId, strings: *const StrTable, controls: *const LvsControls) bool {
    return explicitGroup(controls, name) != null or implicit(controls, strings, name);
}

/// Whether the open of a layout net labelled `name` goes unreported: a
/// name a colon label gave, under `lvs virtual_connect colon` without
/// `lvs virtual_connect report` (catalog LVS-002).
pub fn quietJoin(name: StrId, controls: *const LvsControls) bool {
    if (controls.virtual_report) return false;
    return colonName(controls, name);
}

/// Joins the layout's must-connect nets in place, as KLayout's
/// `connect_implicit`/`connect_explicit` join them for LVS (catalog
/// LVS-002): the nets of one label an implicit pattern matches are one net,
/// and so are the nets labelled with one explicit group's names (an explicit
/// group first). The joined net is the lowest of its nets, with its label;
/// the other rows go, survivors keep their order. Devices are unchanged.
/// The open stays an open on the layout: `checkLayout` reports it.
pub fn joinMustConnect(gpa: Allocator, g: *Graph, controls: *const LvsControls, strings: *const StrTable) Allocator.Error!void {
    if (controls.connect_implicit.len == 0 and controls.connect_explicit.len == 0 and controls.colon_names.len == 0) return;
    // Joined before a comparison numbers origins, so none to keep here.
    std.debug.assert(g.net_origin.items.len == 0);
    // Each must-connect net's key: `(0, group)` explicit, `(1, label)`
    // implicit; the first net of a key stays.
    var first: std.ArrayList(struct { key: [2]u32, row: u32 }) = .empty;
    defer first.deinit(gpa);
    const new_net = try gpa.alloc(u32, g.netCount());
    defer gpa.free(new_net);
    var kept: u32 = 0;
    for (g.net_name.items, new_net, 0..) |name, *slot, n| {
        const key: ?[2]u32 = if (name) |nm| keyOf(controls, strings, nm) else null;
        if (key) |k| {
            const joined = for (first.items) |f| (if (f.key[0] == k[0] and f.key[1] == k[1]) break f.row) else null;
            if (joined) |row| {
                slot.* = row;
                continue;
            }
            try first.append(gpa, .{ .key = k, .row = kept });
        }
        slot.* = kept;
        g.net_name.items[kept] = g.net_name.items[n];
        kept += 1;
    }
    g.net_name.shrinkRetainingCapacity(kept);
    for (g.terminal_net.items) |*n| {
        if (n.* < new_net.len) n.* = new_net[n.*];
    }
    for (g.port_net.items) |*n| n.* = new_net[n.*];
    std.mem.sortUnstable(u32, g.port_net.items, {}, std.sort.asc(u32));
    var ports: usize = 0;
    for (g.port_net.items) |n| {
        if (ports > 0 and g.port_net.items[ports - 1] == n) continue;
        g.port_net.items[ports] = n;
        ports += 1;
    }
    g.port_net.shrinkRetainingCapacity(ports);
    try graph.transposeInto(gpa, g, kept);
}

/// Keeps as ports only the nets labelled with one of `names` (ascending),
/// as `lvs port_text` makes the nets its layers' labels name the ports
/// (catalog LVS-022). The other nets keep their names.
pub fn keepPorts(g: *Graph, names: []const StrId) void {
    var kept: usize = 0;
    for (g.port_net.items) |n| {
        const name = g.net_name.items[n] orelse continue;
        const at = std.sort.lowerBound(StrId, names, name, orderId);
        if (at == names.len or names[at] != name) continue;
        g.port_net.items[kept] = n;
        kept += 1;
    }
    std.debug.assert(kept <= g.port_net.items.len);
    g.port_net.shrinkRetainingCapacity(kept);
}

/// Leaves `g` no port, as `lvs ignore_ports` does (catalog LVS-022): no
/// net then stops a series merge or is reported as a pin.
pub fn dropPorts(g: *Graph) void {
    g.port_net.clearRetainingCapacity();
    std.debug.assert(g.port_net.items.len == 0);
}

/// Makes each net of `g` named one of `globals` (ascending by id) a port,
/// once, after the ports it has, as `lvs globals_are_ports` makes a
/// reference's `.global` nets ports of its top (catalog LVS-022).
pub fn addGlobalPorts(gpa: Allocator, g: *Graph, globals: []const StrId) Allocator.Error!void {
    if (globals.len == 0) return;
    const before = g.port_net.items.len;
    for (g.net_name.items, 0..) |maybe, n| {
        const name = maybe orelse continue;
        const at = std.sort.lowerBound(StrId, globals, name, orderId);
        if (at == globals.len or globals[at] != name) continue;
        if (std.mem.indexOfScalar(u32, g.port_net.items[0..before], @intCast(n)) != null) continue;
        try g.port_net.append(gpa, @intCast(n));
    }
    std.debug.assert(g.port_net.items.len >= before);
}

/// Leaves each name the layout's nets share on the lowest net alone, as
/// `lvs open_names keep_one` does (catalog LVS-001): net rows ascend by
/// their lowest shape, so the piece of an open holding the lowest-numbered
/// shape keeps the label and the other pieces compare unnamed, and are no
/// ports. A must-connect name keeps every piece, which the join makes one.
pub fn keepOneName(gpa: Allocator, g: *Graph, strings: *const StrTable, controls: *const LvsControls) Allocator.Error!void {
    var seen: std.AutoHashMapUnmanaged(StrId, void) = .empty;
    defer seen.deinit(gpa);
    for (g.net_name.items) |*slot| {
        const name = slot.* orelse continue;
        if (mustConnect(name, strings, controls)) continue;
        const got = try seen.getOrPut(gpa, name);
        if (got.found_existing) slot.* = null;
    }
    const before = g.port_net.items.len;
    var kept: usize = 0;
    for (g.port_net.items) |n| {
        if (g.net_name.items[n] == null) continue;
        g.port_net.items[kept] = n;
        kept += 1;
    }
    g.port_net.shrinkRetainingCapacity(kept);
    assert(kept <= before);
}

/// Rewrites rows of a graph a drop filtered as rows of the graph it was
/// given (`kept[row]`).
pub fn restoreRows(rows: []u32, kept: []const u32) void {
    for (rows) |*row| row.* = kept[row.*];
}

/// Drops every parameter `lvs ignore_parameter` names for its device's
/// model: as if no card stated it and the layout measured none.
pub fn dropIgnoredParams(gpa: Allocator, g: *Graph, controls: *const LvsControls) Allocator.Error!void {
    if (controls.ignore_parameter.len == 0) return;
    try graph.rewriteParams(gpa, g, IgnoreCtx{ .controls = controls });
}

// ---- private ----

/// Whether `device` is left out: its model ignored; a resistor stating an
/// `r` above `max_res` or a capacitor a `c` below `min_caps` (aF), KLayout's
/// thresholds; or ignored when shorted with every terminal on one net.
fn leftOut(g: *const Graph, device: u32, controls: *const LvsControls, values: [2]?StrId) bool {
    const model = g.device_model.items[device];
    if (std.mem.indexOfScalar(StrId, controls.ignore, model) != null) return true;
    const params = g.paramsOf(device);
    const open = switch (g.device_kind.items[device]) {
        .resistor => if (controls.max_res) |limit| (if (stated(params, values[0])) |r| r > limit else false) else false,
        .capacitor => if (controls.min_caps) |limit| (if (stated(params, values[1])) |c| c < limit * 1e-18 else false) else false,
        .mos, .bjt, .diode, .inductor, .cell => false,
    };
    if (open) return true;
    if (std.mem.indexOfScalar(StrId, controls.ignore_shorted, model) == null) return false;
    const nets = g.terminalsOf(device).nets;
    if (nets.len == 0 or nets[0] == no_net) return false;
    for (nets) |n| if (n != nets[0]) return false;
    return true;
}

fn stated(params: []const Param, name: ?StrId) ?f64 {
    const n = name orelse return null;
    for (params) |p| if (p.name == n) return p.value;
    return null;
}

/// Whether an option of `options` matches `device`. `reach`: per net,
/// whether it reaches a pad through conducting devices.
fn unused(g: *const Graph, device: u32, controls: *const LvsControls, options: []const UnusedFilter, is_port: []const bool, reach: []const bool) bool {
    const t = g.terminalsOf(device);
    // `k`: no terminal reaches a pad, a device of any kind but a black box.
    const stranded = for (t.nets) |n| (if (n != no_net and reach[n]) break false) else true;
    if (g.device_kind.items[device] != .mos) {
        const cell = g.device_kind.items[device] == .cell;
        return !cell and stranded and std.mem.indexOfScalar(UnusedFilter, options, .k) != null;
    }
    const ends = graph.channelEnds(g, device);
    var gate: ?u32 = null;
    for (t.nets, t.roles) |n, role| if (role == .gate and gate == null) {
        gate = n;
    };
    const source = ends[0];
    const drain = ends[1];
    for (options) |option| {
        const hit = switch (option) {
            .ae => floats(g, is_port, gate) and floats(g, is_port, source) and floats(g, is_port, drain),
            .af => source != null and drain != null and source.? == drain.?,
            .ag => for (t.nets) |n| (if (n != t.nets[0]) break false) else true,
            .c => supply(g, controls, gate) and (floats(g, is_port, source) or floats(g, is_port, drain)),
            .u => floats(g, is_port, source) and floats(g, is_port, drain),
            .k => stranded,
            .p => if (gate) |n| n == no_net or !reach[n] else false,
            .q => false,
        };
        if (hit) return true;
    }
    return false;
}

/// A terminal on no net, or on a net no port and touched by nothing else.
fn floats(g: *const Graph, is_port: []const bool, net: ?u32) bool {
    const n = net orelse return false;
    return n == no_net or (!is_port[n] and g.terminalsOn(n).devices.len == 1);
}

fn supply(g: *const Graph, controls: *const LvsControls, net: ?u32) bool {
    if (controls.supply.len == 0) return false;
    const n = net orelse return false;
    if (n >= g.netCount()) return false;
    const name = g.net_name.items[n] orelse return false;
    for ([_][]const StrId{ controls.supply, controls.power, controls.ground }) |list| {
        if (std.mem.indexOfScalar(StrId, list, name) != null) return true;
    }
    return false;
}

fn explicitGroup(controls: *const LvsControls, name: StrId) ?u32 {
    for (controls.connect_explicit, 0..) |group, at| {
        if (std.mem.indexOfScalar(StrId, group, name) != null) return @intCast(at);
    }
    return null;
}

fn implicit(controls: *const LvsControls, strings: *const StrTable, name: StrId) bool {
    if (colonName(controls, name)) return true;
    const text = strings.resolve(name);
    for (controls.connect_implicit) |pattern| {
        if (if (controls.any_case) ingest.globMatchesAnyCase(pattern, text) else globMatches(pattern, text)) return true;
    }
    return false;
}

/// Whether a colon label gave `name` (`controls.colon_names`, ascending).
fn colonName(controls: *const LvsControls, name: StrId) bool {
    const at = std.sort.lowerBound(StrId, controls.colon_names, name, orderId);
    return at < controls.colon_names.len and controls.colon_names[at] == name;
}

fn orderId(a: StrId, b: StrId) std.math.Order {
    return std.math.order(@backingInt(a), @backingInt(b));
}

fn keyOf(controls: *const LvsControls, strings: *const StrTable, name: StrId) ?[2]u32 {
    if (explicitGroup(controls, name)) |group| return .{ 0, group };
    if (implicit(controls, strings, name)) return .{ 1, @backingInt(name) };
    return null;
}
