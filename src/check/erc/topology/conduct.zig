//! Which devices join a net path, as one row states it: the device kinds
//! whose two conducting terminals join their nets (a MOS's source and
//! drain, a bipolar's emitter and collector, a two-pin device's pins; a
//! capacitor listed is a short, unlisted an open), the models whose pin
//! pairs conduct (a subcircuit's pins declared joined), and a width every
//! device on a path must reach. In: the design's devices, one row's
//! `Conduct`. Out: the two-net edges a path may cross. The path kinds
//! (`supply_path`, `gate_path`, `net_type`) read it; with no `through` a
//! row is `default`, the MOS-and-resistor paths of US20100306720A1 [0262]
//! ("the default LVS path pins"). Device property constraints on a path
//! follow the patent's [0263] path definitions.
//!
//! Contents:
//! - `pub const KindSet`, `pub const Conduct = struct { kinds, pin_model, pin_pair, min_width }`, `pub const default: Conduct`
//! - `pub const ConductRows = struct`, `deinit`, `of(rows, row: usize) Conduct`, `push(rows, gpa: Allocator, c: Conduct) Allocator.Error!void`
//! - `pub fn kindByName(name: []const u8) ?DeviceKind`
//! - `pub fn edgesInto(gpa: Allocator, design: Design, count: u32, c: Conduct, out: *std.ArrayList([2]u32)) Allocator.Error!void`
//! - `pub fn lengthOf(params: Params, name: DeviceParam) ?Dbu`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Dbu = geom.Dbu;
const StrId = geom.StrId;
const DeviceKind = @import("ingest").deck.DeviceKind;
const device_ = @import("../../topology/device.zig");
const isEnd = @import("../../topology/ends.zig").isEnd;
const Params = device_.Params;
const DeviceParam = device_.DeviceParam;
const Design = @import("../head.zig").Design;

/// A set of device kinds.
pub const KindSet = std.EnumSet(DeviceKind);

/// One row's conducting devices. `pin_model[i]`'s devices join the nets
/// on their terminals `pin_pair[i]` (positions in the recogniser's
/// order); `pin_model` and `pin_pair` are parallel. A device whose
/// measured width is below `min_width`, or that has none, joins nothing.
pub const Conduct = struct {
    kinds: KindSet,
    pin_model: []const StrId = &.{},
    pin_pair: []const [2]u8 = &.{},
    min_width: ?Dbu = null,
};

/// Paths through MOS source and drain and resistor pins, every width.
pub const default: Conduct = .{ .kinds = .initMany(&.{ .mos, .resistor }) };

/// One `Conduct` per row of a path kind's table, the pin pairs CSR by
/// `pin_start` (one longer than `kinds` once a row is pushed).
pub const ConductRows = struct {
    kinds: std.ArrayList(KindSet) = .empty,
    min_width: std.ArrayList(?Dbu) = .empty,
    pin_start: std.ArrayList(u32) = .empty,
    pin_model: std.ArrayList(StrId) = .empty,
    pin_pair: std.ArrayList([2]u8) = .empty,

    /// Frees every column.
    pub fn deinit(rows: *ConductRows, gpa: Allocator) void {
        rows.kinds.deinit(gpa);
        rows.min_width.deinit(gpa);
        rows.pin_start.deinit(gpa);
        rows.pin_model.deinit(gpa);
        rows.pin_pair.deinit(gpa);
    }

    /// Row `row`'s devices, slices into `rows`. Asserts the row exists.
    pub fn of(rows: *const ConductRows, row: usize) Conduct {
        assert(row < rows.kinds.items.len);
        assert(rows.pin_start.items.len == rows.kinds.items.len + 1);
        const from = rows.pin_start.items[row];
        const to = rows.pin_start.items[row + 1];
        return .{ .kinds = rows.kinds.items[row], .pin_model = rows.pin_model.items[from..to], .pin_pair = rows.pin_pair.items[from..to], .min_width = rows.min_width.items[row] };
    }

    /// Appends `c` as the next row. Asserts its pin lists are parallel.
    pub fn push(rows: *ConductRows, gpa: Allocator, c: Conduct) Allocator.Error!void {
        assert(c.pin_model.len == c.pin_pair.len);
        if (rows.pin_start.items.len == 0) try rows.pin_start.append(gpa, 0);
        try rows.kinds.append(gpa, c.kinds);
        try rows.min_width.append(gpa, c.min_width);
        try rows.pin_model.appendSlice(gpa, c.pin_model);
        try rows.pin_pair.appendSlice(gpa, c.pin_pair);
        assert(rows.pin_model.items.len <= std.math.maxInt(u32));
        try rows.pin_start.append(gpa, @intCast(rows.pin_model.items.len));
        assert(rows.pin_start.items.len == rows.kinds.items.len + 1);
    }
};

/// No net: a terminal on none.
const none: u32 = std.math.maxInt(u32);

/// The device kind a `through` entry names; `cell` is no kind a path
/// crosses (its pins are named by `pin_models`).
pub fn kindByName(name: []const u8) ?DeviceKind {
    const k = std.meta.stringToEnum(DeviceKind, name) orelse return null;
    return if (k == .cell) null else k;
}

/// Every two-net pair a path may cross under `c`, into `out` (cleared):
/// per device of a listed kind its two conducting terminals' nets, then
/// per pin pair of its model those two nets, both nets below `count`. A
/// kind's device with other than two conducting terminals joins nothing.
pub fn edgesInto(gpa: Allocator, design: Design, count: u32, c: Conduct, out: *std.ArrayList([2]u32)) Allocator.Error!void {
    assert(c.pin_model.len == c.pin_pair.len);
    out.clearRetainingCapacity();
    const devices = design.devices;
    for (0..devices.len()) |d| {
        const id: device_.DeviceId = @fromBackingInt(@as(u32, @intCast(d)));
        if (c.min_width) |least| {
            const width = lengthOf(devices.paramsOf(id), .width) orelse continue;
            if (width < least) continue;
        }
        const kind = devices.kind.items[d];
        const term = devices.terminalsOf(id);
        if (c.kinds.contains(kind)) {
            var found: [2]u32 = undefined;
            var n: usize = 0;
            for (term.nets, term.roles) |net, role| {
                const conducts = switch (kind) {
                    .mos => role == .source or role == .drain,
                    .bjt => role == .emitter or role == .collector,
                    .resistor, .capacitor, .diode, .inductor => isEnd(kind, role),
                    .cell => false,
                };
                if (!conducts) continue;
                if (n < 2) found[n] = @backingInt(net);
                n += 1;
            }
            if (n == 2) try pushEdge(gpa, found, count, out);
        }
        const model = devices.model.items[d];
        for (c.pin_model, c.pin_pair) |m, pair| {
            if (m != model or pair[0] >= term.nets.len or pair[1] >= term.nets.len) continue;
            try pushEdge(gpa, .{ @backingInt(term.nets[pair[0]]), @backingInt(term.nets[pair[1]]) }, count, out);
        }
    }
    for (out.items) |e| assert(e[0] < count and e[1] < count);
}

/// A device's measured length parameter `name` (`w`, `l`), or null when
/// it has none or measures it otherwise.
pub fn lengthOf(params: Params, name: DeviceParam) ?Dbu {
    for (params.names, params.measures) |n, m| if (n == name) switch (m) {
        .length => |v| return v,
        .area, .count, .area_share, .length_share, .length_ratio => return null,
    };
    return null;
}

// ---- private ----

fn pushEdge(gpa: Allocator, e: [2]u32, count: u32, out: *std.ArrayList([2]u32)) Allocator.Error!void {
    if (e[0] == none or e[1] == none or e[0] >= count or e[1] >= count) return;
    try out.append(gpa, e);
}

// ---- tests ----

test "a kind's name reads back and cell is no path kind" {
    // Oracle: the DeviceKind spellings of the deck's `device` statement.
    try std.testing.expectEqual(DeviceKind.diode, kindByName("diode").?);
    try std.testing.expect(kindByName("cell") == null);
    try std.testing.expect(kindByName("fuse") == null);
    try std.testing.expect(default.kinds.contains(.mos) and default.kinds.contains(.resistor) and !default.kinds.contains(.diode));
}
