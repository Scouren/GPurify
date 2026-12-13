//! The cross-reference databases KLayout reads (gap report L32, catalog
//! LVS-083): `.l2n`, the extracted layout netlist with its geometry, and
//! `.lvsdb`, that plus the reference netlist and the pairing of nets,
//! pins and devices with each pair's status. In: the loaded and extracted
//! design and the LVS report table (`lvs_result.Report`: the pairing and
//! both graphs as compared). Out: KLayout's text format (`#%l2n-klayout`,
//! `#%lvsdb-klayout`, long keywords), one flat circuit a side, both named
//! after the reference's top.
//!
//! Coordinates are absolute database units. A device's terminal shapes
//! are relative to its `location`, its marker's lower-left corner: per
//! terminal, the first polygon of its net that meets the marker, its
//! bounding box clipped to the marker's. Parameters are KLayout's: lengths
//! in um, areas in um², values in SI; one KLayout's class does not name is
//! not written. Statuses: a pair that agrees `match`, one a discrepancy
//! names `mismatch`, a compared row with no partner `nomatch`, a row never
//! compared (ignored, filtered, inside a black box) `skipped`. A black box
//! (a `cell` device) is in neither netlist; a pin stands as its net does.
//! In the cross-reference, nets and devices are named by their 1-based
//! ids and pins by their 0-based order in the circuit, as KLayout reads
//! them.
//!
//! Contents:
//! - `pub const Input = struct { loaded, extracted, report }`, `pub const Error`
//! - `pub fn writeL2n(w: *std.Io.Writer, scratch: Allocator, in: Input) Error!void`
//! - `pub fn writeLvsdb(w: *std.Io.Writer, scratch: Allocator, in: Input) Error!void`
//! - `pub fn statusName(s: lvs_result.pairs.Status) []const u8`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const Writer = std.Io.Writer;
const geom = @import("geom");
const StrId = geom.StrId;
const StrTable = geom.StrTable;
const PolyId = geom.PolyId;
const Bbox = geom.Bbox;
const check = @import("check");
const NetId = check.topology.net.NetId;
const lvs = check.lvs;
const TerminalRole = check.topology.device.TerminalRole;
const DeviceKind = @import("ingest").deck.DeviceKind;
const Loaded = @import("../load.zig").Loaded;
const Extracted = @import("../extracted.zig").Extracted;
const lvs_result = @import("../lvs_result/root.zig");
const Report = lvs_result.Report;
const Status = lvs_result.pairs.Status;
const none = lvs_result.pairs.none;

/// What both writers read: one run's design and its LVS report table.
pub const Input = struct {
    loaded: *const Loaded,
    extracted: *const Extracted,
    report: *const Report,
};

/// A write failed, or the scratch tables could not be had.
pub const Error = Writer.Error || Allocator.Error;

/// The layout alone: `#%l2n-klayout`.
pub fn writeL2n(w: *Writer, scratch: Allocator, in: Input) Error!void {
    assert(in.report.pairs.layout_device_status.len == in.extracted.devices.len());
    assert(in.report.pairs.layout_net_status.len == in.extracted.nets.netCount());
    try w.writeAll("#%l2n-klayout\n");
    try writeLayout(w, scratch, in, "");
}

/// The layout, the reference and the cross-reference: `#%lvsdb-klayout`.
pub fn writeLvsdb(w: *Writer, scratch: Allocator, in: Input) Error!void {
    const r = in.report;
    assert(r.pairs.layout_device_status.len == in.extracted.devices.len());
    assert(r.reference_device_name.len == r.reference_graph.deviceCount());
    try w.writeAll("#%lvsdb-klayout\nlayout(\n");
    try writeLayout(w, scratch, in, " ");
    try w.writeAll(")\nreference(\n");
    try writeReference(w, scratch, in);
    try w.writeAll(")\nxref(\n");
    try writeXref(w, in);
    try w.writeAll(")\n");
}

/// KLayout's name for `s` in a cross-reference.
pub fn statusName(s: Status) []const u8 {
    return switch (s) {
        .match => "match",
        .mismatch => "mismatch",
        .unpaired => "nomatch",
        .left_out => "skipped",
    };
}

// ---- private ----

fn writeLayout(w: *Writer, scratch: Allocator, in: Input, at: []const u8) Error!void {
    const loaded = in.loaded;
    const store = &loaded.store;
    const nets = &in.extracted.nets;
    const devices = &in.extracted.devices;
    const strings = &loaded.strings;
    const r = in.report;
    const top = strings.resolve(r.reference_top);
    try w.print("{s}top(", .{at});
    try quoted(w, top);
    try w.print(")\n{s}unit({d})\n", .{ at, 1.0 / @as(f64, @floatFromInt(loaded.grid.dbu_per_um)) });
    // The layers the nets are drawn on, by id.
    const used = try scratch.alloc(bool, loaded.deck.deck.layers.len());
    @memset(used, false);
    for (0..nets.netCount()) |n| for (nets.polysOf(@fromBackingInt(@as(u32, @intCast(n))))) |p| {
        used[@backingInt(store.polyLayer(p))] = true;
    };
    for (used, 0..) |u, l| if (u) {
        try w.print("{s}layer(", .{at});
        try layerName(w, in, @intCast(l));
        try w.writeAll(")\n");
    };
    var seen: std.ArrayList(StrId) = .empty;
    for (0..devices.len()) |d| {
        const model = devices.model.items[d];
        const kind = devices.kind.items[d];
        if (kind == .cell or std.mem.indexOfScalar(StrId, seen.items, model) != null) continue;
        try seen.append(scratch, model);
        try classLine(w, at, strings.resolve(model), kind, devices.terminalsOf(@fromBackingInt(@as(u32, @intCast(d)))).roles);
    }
    // One abstract per device: its terminals' shapes from its marker's corner.
    for (0..devices.len()) |d| {
        const kind = devices.kind.items[d];
        if (kind == .cell) continue;
        const marker = store.polyBbox(devices.marker.items[d]);
        try w.print("{s}device(D${d} ", .{ at, d + 1 });
        try quoted(w, strings.resolve(devices.model.items[d]));
        const t = devices.terminalsOf(@fromBackingInt(@as(u32, @intCast(d))));
        for (t.nets, t.roles) |net, role| {
            if (net == NetId.none) continue;
            try w.print(" terminal({s}", .{terminalName(kind, role)});
            for (nets.polysOf(net)) |p| {
                const b = store.polyBbox(p);
                if (!meets(b, marker)) continue;
                try w.writeAll(" rect(");
                try layerName(w, in, @backingInt(store.polyLayer(p)));
                const lo_x = @max(b.xlo, marker.xlo) - marker.xlo;
                const lo_y = @max(b.ylo, marker.ylo) - marker.ylo;
                const hi_x = @min(b.xhi, marker.xhi) - marker.xlo;
                const hi_y = @min(b.yhi, marker.yhi) - marker.ylo;
                try w.print(" {d} {d} {d} {d})", .{ lo_x, lo_y, hi_x, hi_y });
                break;
            }
            try w.writeAll(")");
        }
        try w.writeAll(")\n");
    }
    // Each kept device's row in the layout graph, for its parameters.
    const row_of = try scratch.alloc(u32, devices.len());
    @memset(row_of, none);
    for (r.origin.device, 0..) |d, row| if (d != none) {
        row_of[d] = @intCast(row);
    };
    try w.print("{s}circuit(", .{at});
    try quoted(w, top);
    try w.writeAll("\n");
    for (0..nets.netCount()) |n| {
        const net: NetId = @fromBackingInt(@as(u32, @intCast(n)));
        try w.print("{s} net({d}", .{ at, n + 1 });
        if (in.extracted.ports.nameOf(net)) |name| {
            try w.writeAll(" name(");
            try quoted(w, strings.resolve(name));
            try w.writeAll(")");
        }
        for (nets.polysOf(net)) |p| try polygon(w, in, p);
        try w.writeAll(")\n");
    }
    const ports = &in.extracted.ports;
    for (ports.by_name.items, ports.by_name_net.items) |name, net| {
        try w.print("{s} pin({d} name(", .{ at, @backingInt(net) + 1 });
        try quoted(w, strings.resolve(name));
        try w.writeAll("))\n");
    }
    for (0..devices.len()) |d| {
        const kind = devices.kind.items[d];
        if (kind == .cell) continue;
        const marker = store.polyBbox(devices.marker.items[d]);
        try w.print("{s} device({d} D${d} location({d} {d})", .{ at, d + 1, d + 1, marker.xlo, marker.ylo });
        if (row_of[d] != none) try params(w, kind, r.layout_graph.paramsOf(row_of[d]), strings);
        const t = devices.terminalsOf(@fromBackingInt(@as(u32, @intCast(d))));
        for (t.nets, t.roles) |net, role| {
            if (net == NetId.none) continue;
            try w.print(" terminal({s} {d})", .{ terminalName(kind, role), @backingInt(net) + 1 });
        }
        try w.writeAll(")\n");
    }
    try w.print("{s})\n", .{at});
}

fn writeReference(w: *Writer, scratch: Allocator, in: Input) Error!void {
    const strings = &in.loaded.strings;
    const g = &in.report.reference_graph;
    var seen: std.ArrayList(StrId) = .empty;
    for (0..g.deviceCount()) |d| {
        const model = g.device_model.items[d];
        const kind = g.device_kind.items[d];
        if (kind == .cell or std.mem.indexOfScalar(StrId, seen.items, model) != null) continue;
        try seen.append(scratch, model);
        try classLine(w, " ", strings.resolve(model), kind, g.terminalsOf(@intCast(d)).roles);
    }
    try w.writeAll(" circuit(");
    try quoted(w, strings.resolve(in.report.reference_top));
    try w.writeAll("\n");
    for (g.net_name.items, 0..) |name, n| {
        try w.print("  net({d}", .{n + 1});
        if (name) |s| {
            try w.writeAll(" name(");
            try quoted(w, strings.resolve(s));
            try w.writeAll(")");
        }
        try w.writeAll(")\n");
    }
    for (g.port_net.items) |net| {
        try w.print("  pin({d}", .{net + 1});
        if (g.net_name.items[net]) |s| {
            try w.writeAll(" name(");
            try quoted(w, strings.resolve(s));
            try w.writeAll(")");
        }
        try w.writeAll(")\n");
    }
    for (0..g.deviceCount()) |d| {
        const kind = g.device_kind.items[d];
        if (kind == .cell) continue;
        try w.print("  device({d} ", .{d + 1});
        try quoted(w, strings.resolve(g.device_model.items[d]));
        try w.writeAll(" name(");
        try quoted(w, in.report.reference_device_name[d]);
        try w.writeAll(")");
        try params(w, kind, g.paramsOf(@intCast(d)), strings);
        const t = g.terminalsOf(@intCast(d));
        for (t.nets, t.roles) |net, role| {
            if (net == lvs.graph.no_net) continue;
            try w.print(" terminal({s} {d})", .{ terminalName(kind, role), net + 1 });
        }
        try w.writeAll(")\n");
    }
    try w.writeAll(" )\n");
}

/// Every layout row first, with its partner; then each reference row no
/// layout row named. A pin is listed with its net's partner's pin.
fn writeXref(w: *Writer, in: Input) Writer.Error!void {
    const r = in.report;
    const p = &r.pairs;
    const devices = &in.extracted.devices;
    const g = &r.reference_graph;
    try w.writeAll(" circuit(");
    try quoted(w, in.loaded.strings.resolve(r.reference_top));
    try w.writeAll(" ");
    try quoted(w, in.loaded.strings.resolve(r.reference_top));
    try w.print(" {s}\n  xref(\n", .{if (r.verdict == .match) "match" else "nomatch"});
    for (p.layout_net_mate, p.layout_net_status, 0..) |mate, status, e| try entry(w, "net", @intCast(e), mate, status);
    for (p.reference_net_mate, p.reference_net_status, 0..) |mate, status, n| {
        if (mate != none and p.layout_net_mate[mate] == n) continue; // listed above
        try entry(w, "net", none, @intCast(n), status);
    }
    // Pins by net: a layout pin's partner is the reference pin on its net's partner.
    const ports = &in.extracted.ports;
    for (ports.by_name_net.items, 0..) |net, k| {
        const mate = p.layout_net_mate[@backingInt(net)];
        const pin = if (mate == none) none else pinOn(g.port_net.items, mate);
        try entry(w, "pin", @intCast(k), pin, if (pin == none) .unpaired else p.layout_net_status[@backingInt(net)]);
    }
    for (g.port_net.items, 0..) |net, k| {
        const mate = p.reference_net_mate[net];
        const listed = mate != none and std.mem.indexOfScalar(NetId, ports.by_name_net.items, @fromBackingInt(mate)) != null and
            p.layout_net_mate[mate] == net;
        if (!listed) try entry(w, "pin", none, @intCast(k), .unpaired);
    }
    for (p.layout_device_mate, p.layout_device_status, 0..) |mate, status, d| {
        if (devices.kind.items[d] == .cell) continue;
        const theirs = if (mate != none and g.device_kind.items[mate] == .cell) none else mate;
        try entry(w, "device", @intCast(d), theirs, status);
    }
    for (p.reference_device_mate, p.reference_device_status, 0..) |mate, status, d| {
        if (g.device_kind.items[d] == .cell) continue;
        if (mate != none and p.layout_device_mate[mate] == d) continue; // listed above
        try entry(w, "device", none, @intCast(d), status);
    }
    try w.writeAll("  )\n )\n");
}

/// The pin on reference net `net`, by its index; `none` for an inner net.
fn pinOn(port_net: []const u32, net: u32) u32 {
    const at = std.mem.indexOfScalar(u32, port_net, net) orelse return none;
    return @intCast(at);
}

/// `what(a b status)`, `()` for none. Rows are 0-based; the file's ids
/// are 1-based for nets and devices and 0-based for pins (KLayout's own).
fn entry(w: *Writer, what: []const u8, a: u32, b: u32, status: Status) Writer.Error!void {
    assert(a != none or b != none);
    const base: u32 = if (std.mem.eql(u8, what, "pin")) 0 else 1;
    try w.print("   {s}(", .{what});
    if (a == none) try w.writeAll("()") else try w.print("{d}", .{a + base});
    if (b == none) try w.writeAll(" ()") else try w.print(" {d}", .{b + base});
    try w.print(" {s})\n", .{statusName(status)});
}

/// `class(model TEMPLATE)`: the template by kind and the terminals stated.
fn classLine(w: *Writer, at: []const u8, model: []const u8, kind: DeviceKind, roles: []const TerminalRole) Writer.Error!void {
    assert(kind != .cell);
    var bulk = false;
    for (roles) |role| bulk = bulk or role == .bulk;
    const template: []const u8 = switch (kind) {
        .mos => if (bulk) "MOS4" else "MOS3",
        .bjt => if (roles.len > 3) "BJT4" else "BJT3",
        .resistor => if (roles.len > 2) "RES3" else "RES",
        .capacitor => if (roles.len > 2) "CAP3" else "CAP",
        .diode => "DIODE",
        .inductor => "IND",
        .cell => unreachable, // a black box is no device class
    };
    try w.print("{s}class(", .{at});
    try quoted(w, model);
    try w.print(" {s})\n", .{template});
}

/// KLayout's terminal name for `role` on a device of `kind`.
fn terminalName(kind: DeviceKind, role: TerminalRole) []const u8 {
    return switch (role) {
        .gate => "G",
        .source => "S",
        .drain => "D",
        .bulk => "B",
        .base => "B",
        .emitter => "E",
        .collector => "C",
        .pin => |k| switch (kind) {
            .diode => if (k == 0) "A" else "C",
            .bjt => "S",
            else => switch (k) {
                0 => "A",
                1 => "B",
                else => "W",
            },
        },
    };
}

/// The parameters KLayout's class for `kind` names, in its units; a
/// length or area to 1e-9 of its unit, so a unit conversion's noise does
/// not show.
fn params(w: *Writer, kind: DeviceKind, list: []const lvs.Param, strings: *const StrTable) Writer.Error!void {
    const Map = struct { []const u8, []const u8, f64 };
    const um = 1e6;
    const um2 = 1e12;
    const table: []const Map = switch (kind) {
        .mos => &.{ .{ "l", "L", um }, .{ "w", "W", um }, .{ "as", "AS", um2 }, .{ "ad", "AD", um2 }, .{ "ps", "PS", um }, .{ "pd", "PD", um } },
        .resistor => &.{ .{ "r", "R", 1 }, .{ "l", "L", um }, .{ "w", "W", um } },
        .capacitor => &.{ .{ "c", "C", 1 }, .{ "area", "A", um2 }, .{ "perim", "P", um } },
        .diode => &.{ .{ "area", "A", um2 }, .{ "perim", "P", um } },
        .bjt => &.{ .{ "ae", "AE", um2 }, .{ "pe", "PE", um } },
        .inductor => &.{.{ "ind", "L", 1 }},
        .cell => &.{},
    };
    for (table) |m| for (list) |p| {
        if (!std.ascii.eqlIgnoreCase(strings.resolve(p.name), m[0])) continue;
        const v = if (m[2] == 1) p.value else @round(p.value * m[2] * 1e9) / 1e9;
        try w.print(" param({s} {d})", .{ m[1], v });
        break;
    };
}

fn polygon(w: *Writer, in: Input, p: PolyId) Writer.Error!void {
    const store = &in.loaded.store;
    const ring = store.polyVerts(p);
    assert(ring.xs.len == ring.ys.len and ring.xs.len >= 3);
    try w.writeAll(" polygon(");
    try layerName(w, in, @backingInt(store.polyLayer(p)));
    for (ring.xs, ring.ys) |x, y| try w.print(" {d} {d}", .{ x, y });
    try w.writeAll(")");
}

fn layerName(w: *Writer, in: Input, layer: u32) Writer.Error!void {
    const layers = &in.loaded.deck.deck.layers;
    try quoted(w, in.loaded.strings.resolve(layers.name(@fromBackingInt(@as(u16, @intCast(layer))))));
}

/// `'text'`, `'` and `\` escaped.
fn quoted(w: *Writer, text: []const u8) Writer.Error!void {
    try w.writeByte('\'');
    for (text) |c| {
        if (c == '\'' or c == '\\') try w.writeByte('\\');
        try w.writeByte(c);
    }
    try w.writeByte('\'');
}

/// Overlapping or touching, edges included.
fn meets(a: Bbox, b: Bbox) bool {
    return a.xlo <= b.xhi and b.xlo <= a.xhi and a.ylo <= b.yhi and b.ylo <= a.yhi;
}
