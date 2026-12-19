//! A matched group as the matching kinds read it: the designer's group
//! polygon, its units (the MOS transistors whose marker centre lies inside
//! it, a clockwise ring being a hole and no group), and its devices (units
//! with the same model and gate, channel-end (either order) and bulk nets).
//! In: the store, devices, one group polygon. Out: the units, ascending by
//! device row, and each unit's device numbered by its first unit.
//!
//! Contents:
//! - `pub const Unit = struct { device, marker, model, nets, width, length }`
//! - `pub fn unitsInto(gpa: Allocator, design: Design, group: PolyId, out: *std.ArrayList(Unit)) Allocator.Error!bool`
//! - `pub fn devicesInto(gpa: Allocator, units: []const Unit, out: *std.ArrayList(u32)) Allocator.Error!u32`
//! - `pub fn alongX(store: *const GeometryStore, u: Unit) ?bool`
//! - `pub fn centre2(store: *const GeometryStore, marker: PolyId) [2]i64`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Dbu = geom.Dbu;
const PolyId = geom.PolyId;
const StrId = geom.StrId;
const GeometryStore = geom.GeometryStore;
const NetId = @import("../../topology/net.zig").NetId;
const device_ = @import("../../topology/device.zig");
const DeviceId = device_.DeviceId;
const pointInRegion = @import("../../topology/taps.zig").pointInRegion;
const Design = @import("../head.zig").Design;

/// One unit: its device row, marker, model, nets and drawn size.
pub const Unit = struct {
    device: u32,
    marker: PolyId,
    model: StrId,
    /// Gate, the two channel ends ascending, bulk; `.none` where absent.
    nets: [4]NetId,
    width: ?Dbu,
    length: ?Dbu,
};

/// The units of group polygon `group` into `out` (cleared), ascending by
/// device row; false, `out` empty, when `group` is a clockwise ring (a
/// hole, no group).
pub fn unitsInto(gpa: Allocator, design: Design, group: PolyId, out: *std.ArrayList(Unit)) Allocator.Error!bool {
    out.clearRetainingCapacity();
    const store = design.store;
    const devices = design.devices;
    const ring = store.polyVerts(group);
    if (geom.ops.windingOf(ring.xs, ring.ys) == .cw) return false;
    // ponytail: every device per group polygon, groups x devices; index the
    // markers by box if designs carry many groups.
    for (0..devices.len()) |d| {
        if (devices.kind.items[d] != .mos) continue;
        const marker = devices.marker.items[d];
        if (!pointInRegion(ring.xs, ring.ys, geom.ops.centre(store.polyBbox(marker)))) continue;
        const id: DeviceId = @fromBackingInt(@as(u32, @intCast(d)));
        const term = devices.terminalsOf(id);
        var nets = [4]NetId{ .none, .none, .none, .none };
        var ends: [2]NetId = .{ .none, .none };
        var n_ends: usize = 0;
        for (term.nets, term.roles) |n, role| switch (role) {
            .gate => nets[0] = n,
            .source, .drain => {
                if (n_ends < 2) ends[n_ends] = n;
                n_ends += 1;
            },
            .bulk => nets[3] = n,
            .base, .emitter, .collector, .pin => {},
        };
        if (n_ends == 2 and @backingInt(ends[1]) < @backingInt(ends[0])) std.mem.swap(NetId, &ends[0], &ends[1]);
        nets[1] = ends[0];
        nets[2] = ends[1];
        const params = devices.paramsOf(id);
        try out.append(gpa, .{ .device = @intCast(d), .marker = marker, .model = devices.model.items[d], .nets = nets, .width = lengthParam(params, .width), .length = lengthParam(params, .length) });
    }
    assert(out.items.len <= devices.len());
    return true;
}

/// Each unit's device into `out` (cleared, one per unit): units with the
/// same model and nets share one, numbered in order of their first unit.
/// Returns the device count.
pub fn devicesInto(gpa: Allocator, units: []const Unit, out: *std.ArrayList(u32)) Allocator.Error!u32 {
    out.clearRetainingCapacity();
    try out.ensureTotalCapacity(gpa, units.len);
    var count: u32 = 0;
    for (units, 0..) |u, i| {
        const at = for (units[0..i], out.items[0..i]) |v, dev| {
            if (v.model == u.model and std.mem.eql(NetId, &v.nets, &u.nets)) break dev;
        } else blk: {
            count += 1;
            break :blk count - 1;
        };
        out.appendAssumeCapacity(at);
    }
    assert(out.items.len == units.len and count <= units.len);
    return count;
}

/// True when a unit's channel runs along x (its marker box's x extent is
/// its length), false along y, null when the box does not say (no length,
/// or a square box).
pub fn alongX(store: *const GeometryStore, u: Unit) ?bool {
    const length = u.length orelse return null;
    const b = store.polyBbox(u.marker);
    const w = b.width() == length;
    const h = b.height() == length;
    return if (w and !h) true else if (h and !w) false else null;
}

/// The centre of `marker`'s box, doubled so it is exact: `(xlo + xhi,
/// ylo + yhi)`.
pub fn centre2(store: *const GeometryStore, marker: PolyId) [2]i64 {
    const b = store.polyBbox(marker);
    return .{ b.xlo + b.xhi, b.ylo + b.yhi };
}

// ---- private ----

fn lengthParam(params: device_.Params, want: device_.DeviceParam) ?Dbu {
    for (params.names, params.measures) |name, m| if (name == want) switch (m) {
        .length => |l| return l,
        .area, .count, .area_share, .length_share, .length_ratio => {},
    };
    return null;
}
