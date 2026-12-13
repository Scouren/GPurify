//! The device graph the pattern matcher searches: devices in parallel (one
//! kind, one model, the same nets, a MOS's source and drain or a two-pin
//! device's pins either way round) merged into one group, so fingers drawn
//! apart are one part. Per group its canonical nets, members, and summed
//! width, finger count and area (null when a member lacks one), and its
//! least and greatest length; per net the groups on it, a body aside,
//! whose count is the net's degree. In: the recognised devices, or plain
//! rows (a test's). Out: the group and incidence columns.
//!
//! Contents:
//! - `pub const Device = struct`, `pub const none`
//! - `pub const Netlist = struct`, `deinit`, `len(nl) u32`, `termsOf(nl, group) []const u32`, `membersOf(nl, group) []const u32`,
//!   `groupsOn(nl, net: u32) []const u32`, `degree(nl, net: u32) u32`
//! - `pub fn buildInto(gpa: Allocator, devices: []const Device, net_count: u32, out: *Netlist) Allocator.Error!void`
//! - `pub fn fromDesignInto(gpa: Allocator, design: Design, out: *Netlist) Allocator.Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Dbu = geom.Dbu;
const DbuArea = geom.DbuArea;
const StrId = geom.StrId;
const DeviceKind = @import("ingest").deck.DeviceKind;
const pat = @import("ingest").deck.pattern;
const device_ = @import("../../topology/device.zig");
const Design = @import("../head.zig").Design;

/// No net: a terminal on none, which joins nothing.
pub const none: u32 = std.math.maxInt(u32);

/// One device as the graph reads it: its nets in role order (a MOS gate,
/// source, drain, then bulk if any; a bipolar base, emitter, collector; a
/// two-pin device its pins, a resistor's or capacitor's body last if any;
/// a cell its pins) and its measures.
pub const Device = struct {
    kind: DeviceKind,
    model: StrId,
    nets: []const u32,
    w: ?Dbu = null,
    l: ?Dbu = null,
    nf: ?u32 = null,
    area: ?DbuArea = null,
};

/// The merged groups and each net's groups. Groups are ordered by their
/// canonical key (kind, model, nets); members ascend.
pub const Netlist = struct {
    kind: std.ArrayList(DeviceKind) = .empty,
    model: std.ArrayList(StrId) = .empty,
    term_start: std.ArrayList(u32) = .empty,
    term: std.ArrayList(u32) = .empty,
    member_start: std.ArrayList(u32) = .empty,
    member: std.ArrayList(u32) = .empty,
    w: std.ArrayList(?Dbu) = .empty,
    l_min: std.ArrayList(?Dbu) = .empty,
    l_max: std.ArrayList(?Dbu) = .empty,
    nf: std.ArrayList(?u32) = .empty,
    area: std.ArrayList(?DbuArea) = .empty,
    /// Per net, CSR: the groups with a terminal on it (once per terminal,
    /// a body aside).
    on_start: std.ArrayList(u32) = .empty,
    on: std.ArrayList(u32) = .empty,

    /// Frees every column.
    pub fn deinit(nl: *Netlist, gpa: Allocator) void {
        inline for (@typeInfo(Netlist).@"struct".field_names) |f| @field(nl, f).deinit(gpa);
    }

    /// How many groups.
    pub fn len(nl: *const Netlist) u32 {
        return @intCast(nl.kind.items.len);
    }

    /// Group `group`'s canonical nets.
    pub fn termsOf(nl: *const Netlist, group: u32) []const u32 {
        return nl.term.items[nl.term_start.items[group]..nl.term_start.items[group + 1]];
    }

    /// Group `group`'s devices, ascending.
    pub fn membersOf(nl: *const Netlist, group: u32) []const u32 {
        return nl.member.items[nl.member_start.items[group]..nl.member_start.items[group + 1]];
    }

    /// The groups on net `net`, once per terminal there (a body aside).
    pub fn groupsOn(nl: *const Netlist, net: u32) []const u32 {
        if (net + 1 >= nl.on_start.items.len) return &.{};
        return nl.on.items[nl.on_start.items[net]..nl.on_start.items[net + 1]];
    }

    /// Net `net`'s degree: its terminals over every group, bodies aside.
    pub fn degree(nl: *const Netlist, net: u32) u32 {
        return @intCast(nl.groupsOn(net).len);
    }
};

/// Refills `out` from `devices` over nets `0..net_count`: canonical nets
/// (a MOS's source and drain, a resistor's, capacitor's or inductor's
/// pins, ascending), devices of one key merged.
pub fn buildInto(gpa: Allocator, devices: []const Device, net_count: u32, out: *Netlist) Allocator.Error!void {
    out.deinit(gpa);
    out.* = .{};
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const keys = try arena.alloc([]const u32, devices.len);
    for (devices, keys) |d, *k| k.* = try canonical(arena, d);
    const order = try arena.alloc(u32, devices.len);
    for (order, 0..) |*o, i| o.* = @intCast(i);
    const Ctx = struct {
        devices: []const Device,
        keys: []const []const u32,
        fn less(c: @This(), a: u32, b: u32) bool {
            return switch (compare(c.devices[a], c.keys[a], c.devices[b], c.keys[b])) {
                .lt => true,
                .gt => false,
                .eq => a < b,
            };
        }
    };
    std.mem.sort(u32, order, Ctx{ .devices = devices, .keys = keys }, Ctx.less);
    try out.term_start.append(gpa, 0);
    try out.member_start.append(gpa, 0);
    var at: usize = 0;
    while (at < order.len) {
        const first = order[at];
        var end = at + 1;
        while (end < order.len and compare(devices[first], keys[first], devices[order[end]], keys[order[end]]) == .eq) end += 1;
        try appendGroup(gpa, devices, order[at..end], keys[first], out);
        at = end;
    }
    // Incidence, CSR by net.
    try out.on_start.appendNTimes(gpa, 0, net_count + 1);
    for (0..out.len()) |g| for (out.termsOf(@intCast(g)), 0..) |net, pos| {
        if (pat.isBody(out.kind.items[g], pos) or net >= net_count) continue;
        out.on_start.items[net + 1] += 1;
    };
    for (0..net_count) |n| out.on_start.items[n + 1] += out.on_start.items[n];
    try out.on.resize(gpa, out.on_start.items[net_count]);
    const fill = try arena.dupe(u32, out.on_start.items);
    for (0..out.len()) |g| for (out.termsOf(@intCast(g)), 0..) |net, pos| {
        if (pat.isBody(out.kind.items[g], pos) or net >= net_count) continue;
        out.on.items[fill[net]] = @intCast(g);
        fill[net] += 1;
    };
    assert(out.term_start.items.len == out.len() + 1 and out.member_start.items.len == out.len() + 1);
}

/// Refills `out` from the design's recognised devices.
pub fn fromDesignInto(gpa: Allocator, design: Design, out: *Netlist) Allocator.Error!void {
    const t = design.devices;
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const rows = try arena.alloc(Device, t.len());
    for (rows, 0..) |*row, d| {
        const id: device_.DeviceId = @fromBackingInt(@as(u32, @intCast(d)));
        const term = t.terminalsOf(id);
        const kind = t.kind.items[d];
        const nets = try arena.alloc(u32, term.nets.len);
        var n: usize = 0;
        if (kind == .mos or kind == .bjt) {
            const roles: []const device_.TerminalRole = if (kind == .mos) &.{ .gate, .source, .drain, .bulk } else &.{ .base, .emitter, .collector };
            for (roles) |want| for (term.nets, term.roles) |net, role| if (std.meta.activeTag(role) == std.meta.activeTag(want)) {
                nets[n] = @backingInt(net);
                n += 1;
                break;
            };
        } else for (term.nets) |net| {
            nets[n] = @backingInt(net);
            n += 1;
        }
        const params = t.paramsOf(id);
        row.* = .{ .kind = kind, .model = t.model.items[d], .nets = nets[0..n], .w = lengthOf(params, .width), .l = lengthOf(params, .length), .nf = countOf(params, .fingers), .area = areaOf(params, .area) };
    }
    try buildInto(gpa, rows, design.nets.netCount(), out);
}

// ---- private ----

/// `d`'s nets in canonical order.
fn canonical(arena: Allocator, d: Device) Allocator.Error![]const u32 {
    const nets = try arena.dupe(u32, d.nets);
    switch (d.kind) {
        .mos => if (nets.len >= 3 and nets[1] > nets[2]) std.mem.swap(u32, &nets[1], &nets[2]),
        .resistor, .capacitor, .inductor => if (nets.len >= 2 and nets[0] > nets[1]) std.mem.swap(u32, &nets[0], &nets[1]),
        .diode, .bjt, .cell => {},
    }
    return nets;
}

fn compare(a: Device, ka: []const u32, b: Device, kb: []const u32) std.math.Order {
    if (a.kind != b.kind) return std.math.order(@backingInt(a.kind), @backingInt(b.kind));
    if (a.model != b.model) return std.math.order(@backingInt(a.model), @backingInt(b.model));
    return std.mem.order(u32, ka, kb);
}

/// Appends one group of the devices `members` share key `key` with.
fn appendGroup(gpa: Allocator, devices: []const Device, members: []const u32, key: []const u32, out: *Netlist) Allocator.Error!void {
    assert(members.len > 0);
    const first = devices[members[0]];
    var w: ?Dbu = 0;
    var nf: ?u32 = 0;
    var area: ?DbuArea = 0;
    var l_min: ?Dbu = null;
    var l_max: ?Dbu = null;
    var l_all = true;
    for (members) |m| {
        const d = devices[m];
        w = if (w != null and d.w != null) w.? +| d.w.? else null;
        nf = if (nf != null and d.nf != null) nf.? +| d.nf.? else null;
        area = if (area != null and d.area != null) area.? +| d.area.? else null;
        if (d.l) |l| {
            l_min = if (l_min) |x| @min(x, l) else l;
            l_max = if (l_max) |x| @max(x, l) else l;
        } else l_all = false;
    }
    try out.kind.append(gpa, first.kind);
    try out.model.append(gpa, first.model);
    try out.term.appendSlice(gpa, key);
    try out.term_start.append(gpa, @intCast(out.term.items.len));
    try out.member.appendSlice(gpa, members);
    std.mem.sort(u32, out.member.items[out.member.items.len - members.len ..], {}, std.sort.asc(u32));
    try out.member_start.append(gpa, @intCast(out.member.items.len));
    try out.w.append(gpa, w);
    try out.nf.append(gpa, nf);
    try out.area.append(gpa, area);
    try out.l_min.append(gpa, if (l_all) l_min else null);
    try out.l_max.append(gpa, if (l_all) l_max else null);
}

fn lengthOf(params: device_.Params, name: device_.DeviceParam) ?Dbu {
    for (params.names, params.measures) |n, m| if (n == name) switch (m) {
        .length => |v| return v,
        else => return null,
    };
    return null;
}

fn countOf(params: device_.Params, name: device_.DeviceParam) ?u32 {
    for (params.names, params.measures) |n, m| if (n == name) switch (m) {
        .count => |v| return v,
        else => return null,
    };
    return null;
}

fn areaOf(params: device_.Params, name: device_.DeviceParam) ?DbuArea {
    for (params.names, params.measures) |n, m| if (n == name) switch (m) {
        .area => |v| return v,
        else => return null,
    };
    return null;
}

// ---- tests ----

test "fingers in parallel are one group, their widths summed" {
    // Oracle: hand-worked: two nfets with source and drain swapped are
    // parallel; a third on another drain is not; a resistor written either
    // way round is one group.
    const gpa = std.testing.allocator;
    const nfet: StrId = @fromBackingInt(1);
    const res: StrId = @fromBackingInt(2);
    var nl: Netlist = .{};
    defer nl.deinit(gpa);
    try buildInto(gpa, &.{
        .{ .kind = .mos, .model = nfet, .nets = &.{ 0, 1, 2 }, .w = 100, .l = 20, .nf = 1 },
        .{ .kind = .mos, .model = nfet, .nets = &.{ 0, 2, 1 }, .w = 150, .l = 30, .nf = 1 },
        .{ .kind = .mos, .model = nfet, .nets = &.{ 0, 1, 3 }, .w = 100, .l = 20, .nf = 1 },
        .{ .kind = .resistor, .model = res, .nets = &.{ 3, 2 } },
        .{ .kind = .resistor, .model = res, .nets = &.{ 2, 3 } },
    }, 4, &nl);
    try std.testing.expectEqual(3, nl.len());
    try std.testing.expectEqualSlices(u32, &.{ 0, 1 }, nl.membersOf(0));
    try std.testing.expectEqual(@as(?Dbu, 250), nl.w.items[0]);
    try std.testing.expectEqual(@as(?u32, 2), nl.nf.items[0]);
    try std.testing.expectEqual(@as(?Dbu, 20), nl.l_min.items[0]);
    try std.testing.expectEqual(@as(?Dbu, 30), nl.l_max.items[0]);
    try std.testing.expectEqualSlices(u32, &.{ 3, 4 }, nl.membersOf(2));
    // Net 0: two gates; net 2: a drain and a pin; net 3 likewise.
    try std.testing.expectEqual(2, nl.degree(0));
    try std.testing.expectEqual(2, nl.degree(2));
    try std.testing.expectEqual(2, nl.degree(3));
}
