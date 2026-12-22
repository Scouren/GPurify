//! Each master's nets: its representative's read polygons grouped into
//! classes that are one flat net at every instance, and which classes a
//! master extracts whole. In: the flat store's nets, the owners
//! (owners.zig), each net's home (homes.zig). Out: `Classes`.
//!
//! Two polygons of a master are one class when, at every instance, the
//! flat layout puts them on one net: the representative's nets refined
//! by each other instance's, so a net a placement joins through the top
//! splits into the pieces every instance agrees on. A class is internal
//! when, at every instance, it is a whole flat net homed at that instance
//! (homes.zig): the master's extraction of it is then the flat run's at
//! every placement. Every other class is a boundary piece of a net the
//! context extracts; one the internal elements touch is a port.
//!
//! Six questions:
//! 1. In/out: flat nets per polygon, owners, homes → per master polygon
//!    its class; per class internal or not; per instance and class the
//!    flat net.
//! 2. How many: master polygons as many as the masters' representatives
//!    draw; instance entries the sum over instances of their masters'
//!    classes (bounded by the read polygons).
//! 3. How wide: `u32` throughout (flat ids and their counts).
//! 4. Access: by master, then class; by instance, then class.
//! 5. Lifetime: one PEX stage, its scratch arena.
//! 6. Parallel: none.
//!
//! Contents:
//! - `pub const Error = error{ Overflow, Unnetted } || Allocator.Error`, `pub const no_class: u32`
//! - `pub const Classes = struct`, `Classes.classCount(c: *const Classes, m: u32) u32`,
//!   `Classes.polyClasses(c: *const Classes, m: u32) []const u32`, `Classes.netsOf(c: *const Classes, i: u32) []const u32`
//! - `pub fn classesInto(arena: Allocator, scratch: Allocator, store: *const GeometryStore, o: *const Owners, poly_net: []const u32, homes: []const u32, out: *Classes) Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const GeometryStore = geom.GeometryStore;
const Owners = @import("owners.zig").Owners;

/// A master polygon on no net (a cut): no class. The same value as
/// `extract.none`, so a master's store reads it as no net.
pub const no_class: u32 = std.math.maxInt(u32);

/// `Overflow`: the instances' class entries pass `u32`. `Unnetted`: a
/// master polygon is on a net at one instance and on none at another.
pub const Error = error{ Overflow, Unnetted } || Allocator.Error;

/// The classes of every master (module doc), in the arena `classesInto`
/// was given.
pub const Classes = struct {
    /// Per master its first class, as a global class row; one more entry
    /// at the end.
    first: []u32 = &.{},
    /// Per master its first entry in `poly_class`; one more at the end.
    poly_first: []u32 = &.{},
    /// Per master polygon (the representative's rows, read layer by read
    /// layer, as `Owners.rowsOf` gives them): its class, local to the
    /// master.
    poly_class: []u32 = &.{},
    /// Per global class row: every instance holds the whole net, homed there.
    internal: []bool = &.{},
    /// Per instance its first entry in `net`; one more at the end.
    inst_first: []u32 = &.{},
    /// Per instance and class of its master: the flat net.
    net: []u32 = &.{},

    pub fn classCount(c: *const Classes, m: u32) u32 {
        return c.first[m + 1] - c.first[m];
    }

    pub fn polyClasses(c: *const Classes, m: u32) []const u32 {
        return c.poly_class[c.poly_first[m]..c.poly_first[m + 1]];
    }

    /// Instance `i`'s flat net per class of its master.
    pub fn netsOf(c: *const Classes, i: u32) []const u32 {
        return c.net[c.inst_first[i]..c.inst_first[i + 1]];
    }
};

const no_net: u32 = std.math.maxInt(u32);

/// The classes of `o`'s masters into `out` (module doc): `poly_net` the
/// flat store's net per polygon, `homes` each flat net's home. Asserts
/// `o` came from `store`.
pub fn classesInto(arena: Allocator, scratch: Allocator, store: *const GeometryStore, o: *const Owners, poly_net: []const u32, homes: []const u32, out: *Classes) Error!void {
    assert(poly_net.len == store.polyCount());
    const masters = o.masterCount();
    const instances = o.instanceCount();
    out.* = .{};
    out.poly_first = try arena.alloc(u32, masters + 1);
    var total: u32 = 0;
    for (0..masters) |m| {
        out.poly_first[m] = total;
        const rep = o.master_rep[m];
        for (0..o.layers.len) |k| total += o.rowsOf(rep, k).len;
    }
    out.poly_first[masters] = total;
    out.poly_class = try arena.alloc(u32, total);
    const counts = try scratch.alloc(u32, masters);
    // The representative's nets, then each other instance's refining them.
    var map: std.AutoHashMapUnmanaged(u64, u32) = .empty;
    for (0..masters) |m_| {
        const m: u32 = @intCast(m_);
        counts[m] = try refine(scratch, &map, store, o, poly_net, o.master_rep[m], out.poly_class[out.poly_first[m]..out.poly_first[m + 1]], null);
    }
    for (0..instances) |i_| {
        const i: u32 = @intCast(i_);
        const m = o.inst_master[i];
        if (o.master_rep[m] == i) continue;
        const cls = out.poly_class[out.poly_first[m]..out.poly_first[m + 1]];
        counts[m] = try refine(scratch, &map, store, o, poly_net, i, cls, cls);
    }
    out.first = try arena.alloc(u32, masters + 1);
    var classes: u32 = 0;
    for (counts, 0..) |n, m| {
        out.first[m] = classes;
        classes = std.math.add(u32, classes, n) catch return error.Overflow;
    }
    out.first[masters] = classes;
    try netsInto(arena, o, poly_net, out);
    try internalInto(arena, scratch, store, o, poly_net, homes, out);
}

// ---- private ----

/// Instance `i`'s flat net at each master polygon, refining `prev` (the
/// classes so far; null for the representative, whose nets start them)
/// into `cls`, numbered by first polygon. Returns the class count.
fn refine(scratch: Allocator, map: *std.AutoHashMapUnmanaged(u64, u32), store: *const GeometryStore, o: *const Owners, poly_net: []const u32, i: u32, cls: []u32, prev: ?[]const u32) Error!u32 {
    map.clearRetainingCapacity();
    var j: usize = 0;
    for (0..o.layers.len) |k| {
        const rows = o.rowsOf(i, k);
        for (0..rows.len) |row| {
            const p = rows.at(row);
            const net = poly_net[p];
            const was: u32 = if (prev) |c| c[j] else if (net == no_net) no_class else 0;
            // A cut is on no net at every placement, or the run goes flat.
            if ((net == no_net) != (was == no_class)) return error.Unnetted;
            if (net == no_net) {
                cls[j] = no_class;
                j += 1;
                continue;
            }
            const before: u64 = was;
            const got = try map.getOrPut(scratch, before << 32 | net);
            if (!got.found_existing) got.value_ptr.* = @intCast(map.count() - 1);
            cls[j] = got.value_ptr.*;
            j += 1;
        }
    }
    assert(j == cls.len);
    assert(store.polyCount() >= cls.len);
    return map.count();
}

/// Each instance's flat net per class of its master.
fn netsInto(arena: Allocator, o: *const Owners, poly_net: []const u32, out: *Classes) Error!void {
    const instances = o.instanceCount();
    out.inst_first = try arena.alloc(u32, instances + 1);
    var at: u32 = 0;
    for (0..instances) |i| {
        out.inst_first[i] = at;
        at = std.math.add(u32, at, out.classCount(o.inst_master[i])) catch return error.Overflow;
    }
    out.inst_first[instances] = at;
    out.net = try arena.alloc(u32, at);
    for (0..instances) |i_| {
        const i: u32 = @intCast(i_);
        const m = o.inst_master[i];
        const cls = out.polyClasses(m);
        const nets = out.net[out.inst_first[i]..out.inst_first[i + 1]];
        var j: usize = 0;
        for (0..o.layers.len) |k| {
            const rows = o.rowsOf(i, k);
            for (0..rows.len) |row| {
                const p = rows.at(row);
                if (cls[j] != no_class) nets[cls[j]] = poly_net[p];
                j += 1;
            }
        }
        assert(j == cls.len);
    }
    assert(out.net.len == at);
    assert(out.inst_first[instances] == at);
}

/// A class is internal when each instance's net is homed there and the
/// class is all of it: its read polygons as many as the net's.
fn internalInto(arena: Allocator, scratch: Allocator, store: *const GeometryStore, o: *const Owners, poly_net: []const u32, homes: []const u32, out: *Classes) Error!void {
    const net_polys = try scratch.alloc(u32, homes.len);
    @memset(net_polys, 0);
    for (o.layers) |layer| {
        const rows = store.polysOnLayer(layer);
        for (rows.start..rows.end) |p| if (poly_net[p] != no_net) {
            net_polys[poly_net[p]] += 1;
        };
    }
    const masters = o.masterCount();
    out.internal = try arena.alloc(bool, out.first[masters]);
    @memset(out.internal, true);
    const class_polys = try scratch.alloc(u32, out.first[masters]);
    @memset(class_polys, 0);
    for (0..masters) |m| for (out.polyClasses(@intCast(m))) |c| if (c != no_class) {
        class_polys[out.first[m] + c] += 1;
    };
    for (0..o.instanceCount()) |i_| {
        const i: u32 = @intCast(i_);
        const base = out.first[o.inst_master[i]];
        for (out.netsOf(i), 0..) |net, c| {
            const whole = net_polys[net] == class_polys[base + c];
            if (homes[net] != i or !whole) out.internal[base + c] = false;
        }
    }
    assert(out.internal.len == class_polys.len);
}

// ---- tests ----

test "classes split a master net that placements join differently, and only whole homed nets are internal" {
    // Oracle: hand count. One cell placed twice, two squares each. In
    // instance 0 both squares are net 0; in instance 1 they are nets 1
    // and 2 (cut apart outside). The classes must be the two squares,
    // the only grouping both agree on; instance 0 holds net 0 by halves,
    // so neither class is a whole net everywhere: none is internal.
    const gpa = std.testing.allocator;
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var b: geom.GeometryStoreBuilder = .empty;
    defer b.deinit(gpa);
    const l0: geom.LayerId = @fromBackingInt(0);
    const sq = [_]geom.Dbu{ 0, 10, 10, 0 };
    const sy = [_]geom.Dbu{ 0, 0, 10, 10 };
    for ([_]geom.Dbu{ 0, 20, 100, 120 }) |x| {
        const xs = [_]geom.Dbu{ sq[0] + x, sq[1] + x, sq[2] + x, sq[3] + x };
        _ = try b.push(gpa, l0, &xs, &sy);
    }
    var store: GeometryStore = .empty;
    defer store.deinit(gpa);
    var perm: std.ArrayList(u32) = .empty;
    defer perm.deinit(gpa);
    try b.finish(gpa, 1, &store, &perm);
    var first = [_]u32{ 0, 2 };
    var master = [_]u32{ 0, 0 };
    var dx = [_]i64{ 0, 100 };
    var dy = [_]i64{ 0, 0 };
    var rep = [_]u32{0};
    const o: Owners = .{ .layers = &.{l0}, .own_end = @constCast(&[_]u32{0}), .ref_start = @constCast(&[_]u32{0}), .ref_each = @constCast(&[_]u32{2}), .ref_first = &first, .inst_master = &master, .inst_dx = &dx, .inst_dy = &dy, .master_rep = &rep };
    var c: Classes = .{};
    try classesInto(arena, arena, &store, &o, &.{ 0, 0, 1, 2 }, &.{ 0, 1, 1 }, &c);
    try std.testing.expectEqual(@as(u32, 2), c.classCount(0));
    try std.testing.expectEqualSlices(u32, &.{ 0, 1 }, c.polyClasses(0));
    try std.testing.expectEqualSlices(u32, &.{ 0, 0 }, c.netsOf(0));
    try std.testing.expectEqualSlices(u32, &.{ 1, 2 }, c.netsOf(1));
    try std.testing.expectEqualSlices(bool, &.{ false, false }, c.internal);
    // Oracle: the same layout with instance 1's squares one net too (net
    // 1): one class per master, internal, since each instance holds its
    // net whole and at home.
    try classesInto(arena, arena, &store, &o, &.{ 0, 0, 1, 1 }, &.{ 0, 1 }, &c);
    try std.testing.expectEqual(@as(u32, 1), c.classCount(0));
    try std.testing.expectEqualSlices(u32, &.{1}, c.netsOf(1));
    try std.testing.expectEqualSlices(bool, &.{true}, c.internal);
}
