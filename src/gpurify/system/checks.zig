//! Several dies placed into one assembly (2.5D, 3D, chiplets on an interposer),
//! checked as one: the system LVS pieces (catalog LVS-073) past the bonds
//! (bonds.zig), and the package- and system-level ESD checks (ERC-C12,
//! ERC-C13). In: each die's LVS graph, the bonded net pairs, the pins.
//! Out: one assembled graph, violation rows (no layer: layer ids belong to
//! one die's deck) and one `RuleRun` per check, in the assembly's
//! coordinates. Ported from crates/check/src/system.rs.
//!
//! System LVS, as Calibre 3DSTACK's public material defines it (Siemens fact
//! sheet 82850-D2, 2022; "HDAP connectivity verification", 2018): the dies'
//! graphs become one flat graph, bonded nets merged (`assemble`), held to
//! the flattened system netlist; names are compared pin by pin
//! (`checkPins`): `system.open`, `system.short`.
//!
//! ESD (ESDA TR18.0-01-25 §6.3–6.7, §4.5.2–4.5.4; JEP196; Industry Council
//! White Papers 2 and 3): a pad's discharge path is a clamp from the pad to
//! a supply, then any chain of clamps between supplies, both a power and a
//! ground reached (`railsReached`); `esdPadsInto` holds a set of pads to
//! it. A pin whose net reaches no device terminal is not examined.
//!
//! Contents:
//! - `pub const rule_ids: [11][]const u8`, `pub fn internRuleIds(gpa: Allocator, strings: *StrTable) Allocator.Error!void`
//! - `pub fn assemble(gpa: Allocator, dies: []const *const Graph, joins: []const [2]u32, out: *Graph, class: *std.ArrayList(u32)) Allocator.Error!void`
//! - `pub const Pin = struct { reference, layout, at }`, `pub fn checkPins(gpa: Allocator, pins: []const Pin, strings: *const StrTable, out: *Violations, runs: *std.ArrayList(RuleRun)) Allocator.Error!void`
//! - `pub const power: u8`, `pub const ground: u8`
//! - `pub fn railsReached(gpa: Allocator, graph: *const Graph, supply: []const u8, clamps: []const StrId, pad: u32, seen: *std.ArrayList(bool), stack: *std.ArrayList(u32)) Allocator.Error!u32`
//! - `pub fn esdPadsInto(gpa: Allocator, rule: StrId, graph: *const Graph, supply: []const u8, clamps: []const StrId, pads: []const Pad, out: *Violations) Allocator.Error!u64`, `pub const Pad`

const std = @import("std");
const Allocator = std.mem.Allocator;
const geom = @import("geom");
const Point = geom.Point;
const StrId = geom.StrId;
const StrTable = geom.StrTable;
const check = @import("check");
const report = check.report;
const Violations = report.Violations;
const RuleRun = report.RuleRun;
const lvs = check.lvs;
const Graph = lvs.Graph;

/// Every rule id a system run reports under, besides the flat comparison's
/// `lvs.*` ids: the bonds' (bonds.zig), the pins', the dies compared alone,
/// then ESD's.
pub const rule_ids = [11][]const u8{
    "system.unbonded_bump", "system.bump_offset", "system.bump_space",        "system.open",         "system.short",        "system.esd_d2d",
    "system.esd_package",   "system.esd_iec",     "system.multi_bonded_bump", "system.bump_overlap", "system.die_mismatch",
};

/// One pin of the system netlist and where the assembly put it:
/// `reference` its system net, `layout` the assembled net of the label
/// naming it (`maxInt` when none does), `at` a bump of its net or `nowhere`.
pub const Pin = struct { reference: u32, layout: u32, at: Point };

/// A supply rail bit: the net is a power rail.
pub const power: u8 = 1;

/// A ground rail bit.
pub const ground: u8 = 2;

/// A pad: a net of the graph and where to report it.
pub const Pad = struct { net: u32, at: Point };

pub fn internRuleIds(gpa: Allocator, strings: *StrTable) Allocator.Error!void {
    for (rule_ids) |name| _ = try strings.intern(gpa, name);
}

/// One flat graph of every die's into `out` (empty on entry), the nets of
/// each `joins` pair merged; die net `n` is joined net `offset + n`,
/// `offset` the nets of the dies before. `class` gets, per joined net, its
/// net in the graph. Classes are numbered by their lowest member and take
/// the name of their lowest named member; a class is a port when any member
/// is. Devices keep their order, die after die.
pub fn assemble(gpa: Allocator, dies: []const *const Graph, joins: []const [2]u32, out: *Graph, class: *std.ArrayList(u32)) Allocator.Error!void {
    var total: u32 = 0;
    for (dies) |d| total += d.netCount();
    const parent = try gpa.alloc(u32, total);
    defer gpa.free(parent);
    for (parent, 0..) |*p, i| p.* = @intCast(i);
    for (joins) |j| {
        const a = root(parent, j[0]);
        const b = root(parent, j[1]);
        // The lower root wins, so every root is its class's lowest member.
        parent[@max(a, b)] = @min(a, b);
    }
    try class.resize(gpa, total);
    @memset(class.items, std.math.maxInt(u32));
    for (0..total) |net| {
        const top = root(parent, @intCast(net));
        if (class.items[top] == std.math.maxInt(u32)) {
            class.items[top] = out.netCount();
            try out.net_name.append(gpa, null);
        }
        class.items[net] = class.items[top];
    }
    try out.device_terminal_start.append(gpa, 0);
    try out.device_param_start.append(gpa, 0);
    var offset: u32 = 0;
    for (dies) |die| {
        try out.device_kind.appendSlice(gpa, die.device_kind.items);
        try out.device_model.appendSlice(gpa, die.device_model.items);
        const terminals: u32 = @intCast(out.terminal_net.items.len);
        for (die.device_terminal_start.items[1..]) |s| try out.device_terminal_start.append(gpa, terminals + s);
        for (die.terminal_net.items) |net| try out.terminal_net.append(gpa, if (net == lvs.graph.no_net) net else class.items[offset + net]);
        try out.terminal_role.appendSlice(gpa, die.terminal_role.items);
        const params: u32 = @intCast(out.param.items.len);
        for (die.device_param_start.items[1..]) |s| try out.device_param_start.append(gpa, params + s);
        try out.param.appendSlice(gpa, die.param.items);
        for (die.net_name.items, 0..) |name, net| {
            const slot = &out.net_name.items[class.items[offset + net]];
            if (slot.* == null) slot.* = name;
        }
        for (die.port_net.items) |net| try out.port_net.append(gpa, class.items[offset + net]);
        offset += die.netCount();
    }
    std.mem.sort(u32, out.port_net.items, {}, std.sort.asc(u32));
    var kept: usize = 0;
    for (out.port_net.items) |p| {
        if (kept > 0 and out.port_net.items[kept - 1] == p) continue;
        out.port_net.items[kept] = p;
        kept += 1;
    }
    out.port_net.shrinkRetainingCapacity(kept);
    try lvs.graph.transposeInto(gpa, out, out.netCount());
}

/// Compares the assembly's connectivity with the system netlist's, pin by
/// pin: `system.open` for a pin no label names (0 against 1) and for a
/// system net whose pins land on several assembled nets (one row per net
/// past the first, at its first pin, 2 against 1); `system.short` for an
/// assembled net holding pins of several system nets (one row per system
/// net past the first). "First" is `pins` order; each run examines every pin.
pub fn checkPins(gpa: Allocator, pins: []const Pin, strings: *const StrTable, out: *Violations, runs: *std.ArrayList(RuleRun)) Allocator.Error!void {
    const examined: u64 = pins.len;
    const order = try gpa.alloc(u32, pins.len);
    defer gpa.free(order);
    for (order, 0..) |*o, i| o.* = @intCast(i);
    var seen: std.ArrayList(u32) = .empty;
    defer seen.deinit(gpa);

    const open = report.ruleId(strings, "system.open");
    var before = out.len();
    std.mem.sort(u32, order, pins, byReference);
    var s: usize = 0;
    while (s < order.len) {
        var e = s;
        while (e < order.len and pins[order[e]].reference == pins[order[s]].reference) e += 1;
        seen.clearRetainingCapacity();
        for (order[s..e]) |i| {
            const pin = pins[i];
            if (pin.layout == std.math.maxInt(u32)) {
                try out.push(gpa, pinRow(open, pin.at, 0));
            } else if (std.mem.findScalar(u32, seen.items, pin.layout) == null) {
                if (seen.items.len != 0) try out.push(gpa, pinRow(open, pin.at, 2));
                try seen.append(gpa, pin.layout);
            }
        }
        s = e;
    }
    try report.recordRun(gpa, runs, out, before, open, .ran, examined);

    const short = report.ruleId(strings, "system.short");
    before = out.len();
    std.mem.sort(u32, order, pins, byLayout);
    s = 0;
    while (s < order.len) {
        var e = s;
        while (e < order.len and pins[order[e]].layout == pins[order[s]].layout) e += 1;
        defer s = e;
        if (pins[order[s]].layout == std.math.maxInt(u32)) continue;
        seen.clearRetainingCapacity();
        for (order[s..e]) |i| {
            const pin = pins[i];
            if (std.mem.findScalar(u32, seen.items, pin.reference) != null) continue;
            if (seen.items.len != 0) try out.push(gpa, pinRow(short, pin.at, 2));
            try seen.append(gpa, pin.reference);
        }
    }
    try report.recordRun(gpa, runs, out, before, short, .ran, examined);
}

/// How many of the two rail kinds `pad` reaches through devices whose
/// model is in `clamps`: a clamp from the pad to a supply, then any chain
/// of clamps between supplies. A clamp joins all its terminals; another
/// signal net is not a path (ERC-C1's search, on a `Graph`). `supply` holds
/// `power`/`ground` bits per net; `seen` and `stack` are scratch.
pub fn railsReached(gpa: Allocator, graph: *const Graph, supply: []const u8, clamps: []const StrId, pad: u32, seen: *std.ArrayList(bool), stack: *std.ArrayList(u32)) Allocator.Error!u32 {
    // ponytail: O(nets) reset per pad; pads are few next to nets.
    try seen.resize(gpa, graph.netCount());
    @memset(seen.items, false);
    stack.clearRetainingCapacity();
    try stack.append(gpa, pad);
    seen.items[pad] = true;
    var reached: u8 = 0;
    while (stack.pop()) |net| {
        const rails = supply[net];
        reached |= rails;
        if (rails == 0 and net != pad) continue;
        for (graph.terminalsOn(net).devices) |device| {
            if (std.mem.findScalar(StrId, clamps, graph.device_model.items[device]) == null) continue;
            for (graph.terminalsOf(device).nets) |next| {
                if (next == lvs.graph.no_net or seen.items[next]) continue;
                seen.items[next] = true;
                try stack.append(gpa, next);
            }
        }
    }
    return @as(u32, @intFromBool(reached & power != 0)) + @intFromBool(reached & ground != 0);
}

/// Holds every pad to `railsReached` through `clamps`, appending a row under
/// `rule` for each reaching fewer than both kinds: at its first place,
/// measured the kinds reached against 2. A net listed twice is held once; a
/// net no device terminal reaches is not examined. Returns the nets examined.
pub fn esdPadsInto(gpa: Allocator, rule: StrId, graph: *const Graph, supply: []const u8, clamps: []const StrId, pads: []const Pad, out: *Violations) Allocator.Error!u64 {
    var seen: std.ArrayList(bool) = .empty;
    defer seen.deinit(gpa);
    var stack: std.ArrayList(u32) = .empty;
    defer stack.deinit(gpa);
    const held = try gpa.alloc(bool, graph.netCount());
    defer gpa.free(held);
    @memset(held, false);
    var examined: u64 = 0;
    for (pads) |p| {
        if (held[p.net] or graph.terminalsOn(p.net).devices.len == 0) continue;
        held[p.net] = true;
        examined += 1;
        const rails = try railsReached(gpa, graph, supply, clamps, p.net, &seen, &stack);
        if (rails < 2) try out.push(gpa, .{ .rule = rule, .layer = report.no_layer, .severity = .@"error", .at = p.at, .measured = .count(rails), .limit = .count(2), .shape_a = report.no_shape, .shape_b = report.no_shape });
    }
    return examined;
}

// ---- private ----

fn root(parent: []u32, net_in: u32) u32 {
    var net = net_in;
    while (parent[net] != net) {
        const up = parent[parent[net]];
        parent[net] = up;
        net = up;
    }
    return net;
}

fn pinRow(rule: StrId, at: Point, measured: u32) report.Violation {
    return .{ .rule = rule, .layer = report.no_layer, .severity = .@"error", .at = at, .measured = .count(measured), .limit = .count(1), .shape_a = report.no_shape, .shape_b = report.no_shape };
}

fn byReference(pins: []const Pin, a: u32, b: u32) bool {
    return if (pins[a].reference != pins[b].reference) pins[a].reference < pins[b].reference else a < b;
}

fn byLayout(pins: []const Pin, a: u32, b: u32) bool {
    return if (pins[a].layout != pins[b].layout) pins[a].layout < pins[b].layout else a < b;
}
