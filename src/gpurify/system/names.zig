//! Names the die of every device and net a system comparison's rows are
//! about (gap report L10, catalog LVS-073). In: the discrepancy rows
//! `lvs.records.recordDiscrepancies` just appended, one per `Discrepancy`
//! in order, and where each die's devices and nets landed in the assembled
//! graph. Out: each row's subject (`Violations.setSubject`): a layout device
//! as `<die>: <model> at (x, y) um`, its marker's corner on the die's own
//! grid; a layout net by its label, `<die>.<label>`, or as `<die>: net at
//! (x, y) um`, its first shape's corner; a reference device by its
//! placement path, `<die instance>.<device>`; a reference net by its
//! flattened name. A device or a terminal pairing two dies' devices names
//! the layout side, which carries the die.
//!
//! Contents:
//! - `pub const DieView = struct { name, grid, store, extracted, devices }`, `pub const Input = struct`
//! - `pub fn nameRows(arena: Allocator, in: Input, first: u32, strings: *StrTable, out: *Violations) Allocator.Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Grid = geom.Grid;
const GeometryStore = geom.GeometryStore;
const StrTable = geom.StrTable;
const ingest = @import("ingest");
const Netlist = ingest.netlist.Netlist;
const check = @import("check");
const lvs = check.lvs;
const Graph = lvs.Graph;
const report = check.report;
const Violations = report.Violations;
const Subject = report.Subject;
const Extracted = @import("../extracted.zig").Extracted;
const placeName = @import("../lvs_result/root.zig").placeName;

/// One die as its rows name it: its name, grid, store and extraction, and
/// how many devices its graph holds.
pub const DieView = struct { name: []const u8, grid: Grid, store: *const GeometryStore, extracted: *const Extracted, devices: u32 };

/// The comparison the rows came from: the dies in assembly order, the
/// assembled graph with each die net's class and each die's first net
/// (`checks.assemble`'s), the schematic graph the flattened netlist gave,
/// and the comparison.
pub const Input = struct {
    dies: []const DieView,
    layout: *const Graph,
    class: []const u32,
    offset: []const u32,
    schematic: *const Graph,
    flat: *const Netlist,
    traced: *const lvs.Traced,
};

/// Names the subject of rows `first..` of `out`, which are the comparison's
/// discrepancies in order; a class imbalance has none. Asserts one row per
/// discrepancy, and that `class` covers every die's nets.
pub fn nameRows(arena: Allocator, in: Input, first: u32, strings: *StrTable, out: *Violations) Allocator.Error!void {
    const found = in.traced.found.items;
    assert(out.len() - first == found.len);
    assert(in.offset.len == in.dies.len);
    // Each assembled net's lowest member, which names it.
    const lowest = try arena.alloc(u32, in.layout.netCount());
    @memset(lowest, std.math.maxInt(u32));
    for (in.class, 0..) |net, member| if (lowest[net] == std.math.maxInt(u32)) {
        lowest[net] = @intCast(member);
    };
    const t = in.traced;
    for (found, first..) |d, row| {
        const subject: Subject = switch (d) {
            .unpaired_device => |u| switch (u.side) {
                .layout => try layoutDevice(arena, in, t.layoutRowsOf(u.device), strings) orelse continue,
                .reference => try referenceDevice(arena, in, t.referenceRowsOf(u.device), strings) orelse continue,
            },
            .unpaired_net => |u| switch (u.side) {
                .layout => try layoutNet(arena, in, lowest, t.layout_net_origin.items[u.net], strings),
                .reference => .{ .what = .net, .name = in.schematic.net_name.items[t.reference_net_origin.items[u.net]] orelse try strings.intern(arena, "unnamed") },
            },
            .terminal_mismatch => |x| try layoutDevice(arena, in, t.layoutRowsOf(x.layout_device), strings) orelse continue,
            .parameter_mismatch => |x| try layoutDevice(arena, in, t.layoutRowsOf(x.layout_device), strings) orelse continue,
            .undeclared_param => |x| try layoutDevice(arena, in, t.layoutRowsOf(x.layout_device), strings) orelse continue,
            .model_mismatch => |x| try layoutDevice(arena, in, t.layoutRowsOf(x.layout_device), strings) orelse continue,
            .class_imbalance => continue,
        };
        try out.setSubject(arena, @intCast(row), subject);
    }
}

// ---- private ----

/// A layout device by its first row: its die, model and marker corner.
fn layoutDevice(arena: Allocator, in: Input, rows: []const u32, strings: *StrTable) Allocator.Error!?Subject {
    if (rows.len == 0) return null;
    var local = rows[0];
    const die = for (in.dies) |v| {
        if (local < v.devices) break v;
        local -= v.devices;
    } else unreachable; // every assembled device is some die's
    const model = strings.resolve(in.layout.device_model.items[rows[0]]);
    const extent = die.store.polyBbox(die.extracted.devices.marker.items[local]);
    const text = try placeName(arena, die.grid, try std.fmt.allocPrint(arena, "{s}: {s}", .{ die.name, model }), extent.xlo, extent.ylo);
    return .{ .what = .device, .name = try strings.intern(arena, text) };
}

/// A layout net by its label, already `<die>.<label>`, or by the die and
/// first shape of its lowest member.
fn layoutNet(arena: Allocator, in: Input, lowest: []const u32, net: u32, strings: *StrTable) Allocator.Error!Subject {
    if (in.layout.net_name.items[net]) |name| return .{ .what = .net, .name = name };
    const member = lowest[net];
    var k: usize = in.offset.len - 1;
    while (in.offset[k] > member) k -= 1;
    const die = in.dies[k];
    const local = member - in.offset[k];
    const polys = die.extracted.nets.polysOf(@fromBackingInt(local));
    const text = if (polys.len == 0)
        try std.fmt.allocPrint(arena, "{s}: net {d}", .{ die.name, local })
    else blk: {
        const extent = die.store.polyBbox(polys[0]);
        break :blk try placeName(arena, die.grid, try std.fmt.allocPrint(arena, "{s}: net", .{die.name}), extent.xlo, extent.ylo);
    };
    return .{ .what = .net, .name = try strings.intern(arena, text) };
}

/// A reference device by its first row: `path.name` by the innermost
/// placement holding it, which begins with its die's instance.
fn referenceDevice(arena: Allocator, in: Input, rows: []const u32, strings: *StrTable) Allocator.Error!?Subject {
    if (rows.len == 0) return null;
    const flat = in.flat;
    const row = flat.devicesOf(@fromBackingInt(0))[0] + rows[0];
    var path: ?geom.StrId = null;
    // Placements come parent first, so the last holding the row is innermost.
    for (flat.placements.items) |p| if (p.devices[0] <= row and row < p.devices[1]) {
        path = p.path;
    };
    const own = strings.resolve(flat.device_name.items[row]);
    const text = if (path) |at| try std.fmt.allocPrint(arena, "{s}.{s}", .{ strings.resolve(at), own }) else own;
    return .{ .what = .device, .name = try strings.intern(arena, text) };
}
