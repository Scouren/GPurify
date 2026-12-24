//! Fix once: a comparison's discrepancies, each said once in the cell it
//! lies in. In: the discrepancies and the rows each reduced node stands
//! for (`Traced`), the flattened reference's placements and names, and
//! namers for the layout side. Out: `Entries`, one per (class, cell, name
//! in the cell, detail), with how many of the cell's placements show it
//! and which, and `Classes`, each class's count under its listing limit.
//! A discrepancy in every placement of a cell is one entry marked for all
//! of them; one in only some placements is context-dependent, and its
//! entry lists those placements. The layout is compared flat, so a
//! layout-only discrepancy (an unpaired layout device or net, a class
//! imbalance) is its own entry at the top (gap report L32, catalog
//! LVS-081).
//!
//! Contents:
//! - `pub const none: u32`, `pub const Class = enum(u8)`, `pub const max_listed_per_class`, `pub const max_listed_paths`
//! - `pub const Entries = struct`, `Entries.len(e: *const Entries) u32`, `Entries.pathsOf(e: *const Entries, entry: u32) []const StrId`
//! - `pub const Classes = struct`
//! - `pub const Names = struct`
//! - `pub fn innermost(arena: Allocator, placements: []const Placement, device_kind: []const DeviceKind) Allocator.Error![]u32`
//! - `pub fn significant(buf: *[32]u8, v: f64) []const u8`
//! - `pub fn entriesInto(arena: Allocator, scratch: Allocator, names: *const Names, traced: *const lvs.Traced, unpaired: []const lvs.UnpairedInstance, out: *Entries, classes: *Classes) Allocator.Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const StrId = geom.StrId;
const StrTable = geom.StrTable;
const lvs = @import("check").lvs;
const Placement = @import("ingest").netlist.Placement;
const DeviceKind = @import("ingest").deck.DeviceKind;
const Discrepancy = lvs.Discrepancy;
const bent_gate = @import("../export/difference.zig").bent_gate;

/// No placement: an entry at the top.
pub const none: u32 = std.math.maxInt(u32);

/// The kinds of finding the report groups, in the order it lists them;
/// each is the rule `lvs.<name>`.
pub const Class = enum(u8) {
    class_imbalance,
    unpaired_instance,
    unpaired_device,
    unpaired_net,
    terminal_mismatch,
    parameter_mismatch,
    undeclared_param,
    model_mismatch,
};

/// The most entries a class lists; the rest are counted, never dropped
/// silently (Calibre's `LVS REPORT MAXIMUM`).
pub const max_listed_per_class: u32 = 50;

/// The most placement paths an entry lists.
pub const max_listed_paths: u32 = 8;

/// One row per entry, in the order of the first discrepancy it holds.
/// `place` is the representative placement (a row of the flattened
/// reference's `placements`), `none` at the top; `hit` of `of` placements
/// of its cell show it; `count` discrepancies make it.
pub const Entries = struct {
    class: std.ArrayList(Class) = .empty,
    place: std.ArrayList(u32) = .empty,
    /// The cell `place` places; undefined at the top.
    cell: std.ArrayList(StrId) = .empty,
    name: std.ArrayList([]const u8) = .empty,
    detail: std.ArrayList([]const u8) = .empty,
    count: std.ArrayList(u32) = .empty,
    hit: std.ArrayList(u32) = .empty,
    of: std.ArrayList(u32) = .empty,
    /// CSR into `path`: the listed placements' paths, at most
    /// `max_listed_paths`, and how many more show it.
    path_start: std.ArrayList(u32) = .empty,
    path: std.ArrayList(StrId) = .empty,
    paths_beyond: std.ArrayList(u32) = .empty,

    pub fn len(e: *const Entries) u32 {
        return @intCast(e.class.items.len);
    }

    pub fn pathsOf(e: *const Entries, entry: u32) []const StrId {
        return e.path.items[e.path_start.items[entry]..e.path_start.items[entry + 1]];
    }
};

/// Per class: its discrepancies, its entries, and how many entries are
/// listed (`min(entries, max_listed_per_class)`).
pub const Classes = struct {
    found: [std.enums.values(Class).len]u32 = @splat(0),
    entries: [std.enums.values(Class).len]u32 = @splat(0),
    listed: [std.enums.values(Class).len]u32 = @splat(0),
};

/// How each side's rows are named. Reference rows are rows of the
/// reference graph (`device_base` added gives the flattened netlist's
/// row); `layout_device` and `layout_net` name a layout graph row as the
/// comparison was given it.
pub const Names = struct {
    strings: *const StrTable,
    placements: []const Placement,
    device_name: []const StrId,
    /// Every device of the netlist, `device_base` rows before those above.
    device_kind: []const DeviceKind,
    device_base: u32,
    reference_net: []const ?StrId,
    layout_device: []const []const u8,
    layout_net: []const []const u8,
};

/// One discrepancy, named: its class, the placement it lies in (`none` at
/// the top), its name there, the text that tells it from its neighbours.
const Subject = struct { class: Class, place: u32, name: []const u8, detail: []const u8, cell: ?StrId };

const Grouper = struct {
    names: *const Names,
    /// Per reference graph row, its innermost placement or `none`.
    row_place: []u32,
    /// Placement path text → placement.
    by_path: std.StringHashMapUnmanaged(u32) = .empty,
    /// Cell → how many placements it has.
    per_cell: std.AutoHashMapUnmanaged(StrId, u32) = .empty,
    by_key: std.StringHashMapUnmanaged(u32) = .empty,
    subjects: std.ArrayList(Subject) = .empty,
    /// `(entry, placement)` per discrepancy added.
    seen: std.ArrayList([2]u32) = .empty,
    found: [std.enums.values(Class).len]u32 = @splat(0),

    fn init(scratch: Allocator, names: *const Names) Allocator.Error!Grouper {
        const row_place = try innermost(scratch, names.placements, names.device_kind);
        var g: Grouper = .{ .names = names, .row_place = row_place };
        for (names.placements, 0..) |p, at| {
            try g.by_path.put(scratch, names.strings.resolve(p.path), @intCast(at));
            const slot = try g.per_cell.getOrPut(scratch, p.cell);
            slot.value_ptr.* = if (slot.found_existing) slot.value_ptr.* + 1 else 1;
        }
        return g;
    }

    /// The innermost placement holding every row of `rows` (graph rows).
    fn placeOfRows(g: *const Grouper, rows: []const u32) u32 {
        var place = g.row_place[g.names.device_base + rows[0]];
        for (rows[1..]) |r| {
            const row = g.names.device_base + r;
            var bound: u32 = 0;
            while (place != none and !contains(g.names.placements[place], row)) : (bound += 1) {
                assert(bound < g.names.placements.len);
                place = parentOf(g.names.placements, place);
            }
        }
        return place;
    }

    fn subjectOf(g: *const Grouper, arena: Allocator, traced: *const lvs.Traced, d: Discrepancy) Allocator.Error!Subject {
        const n = g.names;
        return switch (d) {
            .unpaired_device => |u| switch (u.side) {
                .layout => .{ .class = .unpaired_device, .place = none, .name = n.layout_device[traced.layoutRowsOf(u.device)[0]], .detail = try std.fmt.allocPrint(arena, "layout {s}", .{n.strings.resolve(u.model)}), .cell = null },
                .reference => try g.refDevice(arena, traced, .unpaired_device, u.device, try std.fmt.allocPrint(arena, "reference {s}", .{n.strings.resolve(u.model)})),
            },
            .unpaired_net => |u| switch (u.side) {
                .layout => .{ .class = .unpaired_net, .place = none, .name = n.layout_net[traced.layout_net_origin.items[u.net]], .detail = "layout", .cell = null },
                .reference => g.refNet(.unpaired_net, traced.reference_net_origin.items[u.net], "reference"),
            },
            .terminal_mismatch => |t| try g.refDevice(arena, traced, .terminal_mismatch, t.ref_device, try roleText(arena, t.role)),
            .parameter_mismatch => |p| try g.refDevice(arena, traced, .parameter_mismatch, p.ref_device, try paramText(arena, n.strings.resolve(p.param), p.layout_value, p.ref_value)),
            .undeclared_param => |p| try g.refDevice(arena, traced, .undeclared_param, p.ref_device, try std.fmt.allocPrint(arena, "{s} stated, not measured{s}", .{ n.strings.resolve(p.param), if (p.bent_gate) ": " ++ bent_gate else "" })),
            .model_mismatch => |m| try g.refDevice(arena, traced, .model_mismatch, m.ref_device, try std.fmt.allocPrint(arena, "layout {s}, reference {s}", .{ n.strings.resolve(m.layout_model), n.strings.resolve(m.ref_model) })),
            .class_imbalance => |c| .{ .class = .class_imbalance, .place = none, .name = "", .detail = try std.fmt.allocPrint(arena, "layout {d} nodes, reference {d}", .{ c.layout_nodes, c.ref_nodes }), .cell = null },
        };
    }

    /// A reduced reference device's subject: in the innermost placement
    /// holding all its rows, named by its first row there, `+k merged`
    /// when it stands for more.
    fn refDevice(g: *const Grouper, arena: Allocator, traced: *const lvs.Traced, class: Class, device: u32, detail: []const u8) Allocator.Error!Subject {
        const rows = traced.referenceRowsOf(device);
        const place = g.placeOfRows(rows);
        const full = try g.fullDeviceName(arena, rows[0]);
        const local = if (place == none) full else full[g.names.strings.resolve(g.names.placements[place].path).len + 1 ..];
        const name = if (rows.len == 1) local else try std.fmt.allocPrint(arena, "{s} (+{d} merged)", .{ local, rows.len - 1 });
        return .{ .class = class, .place = place, .name = name, .detail = detail, .cell = if (place == none) null else g.names.placements[place].cell };
    }

    /// A reference net's subject: in the placement its name's path names.
    fn refNet(g: *const Grouper, class: Class, row: u32, detail: []const u8) Subject {
        const full = if (g.names.reference_net[row]) |s| g.names.strings.resolve(s) else "unnamed";
        const dot = std.mem.lastIndexOfScalar(u8, full, '.');
        const place = if (dot) |at| g.by_path.get(full[0..at]) orelse none else none;
        const local = if (place == none) full else full[dot.? + 1 ..];
        return .{ .class = class, .place = place, .name = local, .detail = detail, .cell = if (place == none) null else g.names.placements[place].cell };
    }

    /// `path.name`; the name alone at the top.
    fn fullDeviceName(g: *const Grouper, arena: Allocator, row: u32) Allocator.Error![]const u8 {
        const n = g.names;
        const own = n.strings.resolve(n.device_name[row]);
        const place = g.row_place[n.device_base + row];
        if (place == none) return own;
        return std.fmt.allocPrint(arena, "{s}.{s}", .{ n.strings.resolve(n.placements[place].path), own });
    }

    fn add(g: *Grouper, scratch: Allocator, s: Subject) Allocator.Error!void {
        const cell: u32 = if (s.cell) |c| @backingInt(c) else none;
        const key = try std.fmt.allocPrint(scratch, "{d}\x00{d}\x00{s}\x00{s}", .{ @backingInt(s.class), cell, s.name, s.detail });
        const slot = try g.by_key.getOrPut(scratch, key);
        if (!slot.found_existing) {
            slot.value_ptr.* = @intCast(g.subjects.items.len);
            try g.subjects.append(scratch, s);
        }
        g.found[@backingInt(s.class)] += 1;
        try g.seen.append(scratch, .{ slot.value_ptr.*, s.place });
    }

    fn finish(g: *Grouper, arena: Allocator, out: *Entries, classes: *Classes) Allocator.Error!void {
        const seen = g.seen.items;
        std.mem.sort([2]u32, seen, {}, lessPair);
        var k: usize = 0;
        try out.path_start.append(arena, 0);
        for (g.subjects.items, 0..) |s, entry| {
            var count: u32 = 0;
            var hit: u32 = 0;
            var listed: u32 = 0;
            while (k < seen.len and seen[k][0] == entry) : (k += 1) {
                count += 1;
                if (k > 0 and seen[k - 1][0] == entry and seen[k - 1][1] == seen[k][1]) continue;
                hit += 1;
                if (s.place == none or listed == max_listed_paths) continue;
                try out.path.append(arena, g.names.placements[seen[k][1]].path);
                listed += 1;
            }
            assert(count > 0);
            try out.class.append(arena, s.class);
            try out.place.append(arena, s.place);
            try out.cell.append(arena, s.cell orelse undefined);
            try out.name.append(arena, s.name);
            try out.detail.append(arena, s.detail);
            try out.count.append(arena, count);
            try out.hit.append(arena, hit);
            try out.of.append(arena, if (s.cell) |c| g.per_cell.get(c).? else 1);
            try out.path_start.append(arena, @intCast(out.path.items.len));
            try out.paths_beyond.append(arena, if (s.place == none) 0 else hit - listed);
            classes.entries[@backingInt(s.class)] += 1;
        }
        assert(k == seen.len);
        classes.found = g.found;
        for (&classes.listed, classes.entries) |*l, e| l.* = @min(e, max_listed_per_class);
    }
};

/// Per device of the flattened netlist, of the kinds `device_kind`, the
/// innermost of `placements` that holds it, `none` for one the top states.
/// A placement kept whole is a device of the cell that places it.
pub fn innermost(arena: Allocator, placements: []const Placement, device_kind: []const DeviceKind) Allocator.Error![]u32 {
    const out = try arena.alloc(u32, device_kind.len);
    @memset(out, none);
    // Placements nest in pre-order: a later placement inside an earlier one
    // overwrites it on the rows they share.
    for (placements, 0..) |p, at| {
        const row = p.devices[0];
        const last = at + 1 == placements.len or placements[at + 1].devices[0] > row;
        if (last and p.devices[1] == row + 1 and device_kind[row] == .cell) continue;
        @memset(out[row..p.devices[1]], @intCast(at));
    }
    return out;
}

/// `v` to six significant digits, as every LVS difference prints a value.
pub fn significant(buf: *[32]u8, v: f64) []const u8 {
    const text = std.fmt.bufPrint(buf, "{e:.5}", .{v}) catch unreachable; // 32 bytes hold any f64 so
    const e = std.mem.indexOfScalar(u8, text, 'e') orelse return text; // nan, inf
    var end = e;
    while (end > 0 and text[end - 1] == '0') end -= 1;
    if (end > 0 and text[end - 1] == '.') end -= 1;
    const exponent = text[e..];
    std.mem.copyForwards(u8, buf[end..], exponent);
    const out = buf[0 .. end + exponent.len];
    if (std.mem.endsWith(u8, out, "e0")) return out[0 .. out.len - 2];
    return out;
}

/// Groups `traced.found` and the unpaired instances into `out` and
/// `classes` (both empty on entry). Asserts that every row a discrepancy
/// names is in range.
pub fn entriesInto(arena: Allocator, scratch: Allocator, names: *const Names, traced: *const lvs.Traced, unpaired: []const lvs.UnpairedInstance, out: *Entries, classes: *Classes) Allocator.Error!void {
    assert(out.len() == 0);
    var g: Grouper = try .init(scratch, names);
    for (traced.found.items) |d| {
        const subject = try g.subjectOf(arena, traced, d);
        try g.add(scratch, subject);
    }
    for (unpaired) |u| {
        const p = names.placements[u.placement];
        try g.add(scratch, .{ .class = .unpaired_instance, .place = u.placement, .name = "", .detail = try std.fmt.allocPrint(arena, "{d} device{s}, none paired", .{ u.devices, if (u.devices == 1) "" else "s" }), .cell = p.cell });
    }
    try g.finish(arena, out, classes);
}

// ---- private ----

fn contains(p: Placement, row: u32) bool {
    return p.devices[0] <= row and row < p.devices[1];
}

/// The nearest earlier placement holding `at`'s rows, `none` for one
/// placed by the top.
fn parentOf(placements: []const Placement, at: u32) u32 {
    const p = placements[at];
    var k = at;
    while (k > 0) {
        k -= 1;
        const q = placements[k];
        if (q.devices[0] <= p.devices[0] and p.devices[1] <= q.devices[1] and !(q.devices[0] == p.devices[0] and q.devices[1] == p.devices[1] and q.path == p.path)) return k;
    }
    return none;
}

/// `param: layout <v>, reference <v>`, each to six significant digits
/// (`1e-6`, `2.5e-7`), so the noise of a unit conversion does not show.
fn paramText(arena: Allocator, param: []const u8, layout: f64, reference: f64) Allocator.Error![]const u8 {
    var a: [32]u8 = undefined;
    var b: [32]u8 = undefined;
    return std.fmt.allocPrint(arena, "{s}: layout {s}, reference {s}", .{ param, significant(&a, layout), significant(&b, reference) });
}

fn roleText(arena: Allocator, role: @FieldType(@FieldType(Discrepancy, "terminal_mismatch"), "role")) Allocator.Error![]const u8 {
    return switch (role) {
        .pin => |k| std.fmt.allocPrint(arena, "pin {d} on another net than its layout partner's", .{k}),
        else => std.fmt.allocPrint(arena, "{t} on another net than its layout partner's", .{role}),
    };
}

fn lessPair(_: void, a: [2]u32, b: [2]u32) bool {
    return a[0] < b[0] or (a[0] == b[0] and a[1] < b[1]);
}

// ---- tests ----

test "a placement kept whole lies in the cell that places it" {
    // Oracle: by hand. `X1` holds only the kept `X1.X2`, `X3` two
    // transistors; `X4` is kept at the top, before a transistor there.
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const cell: StrId = @fromBackingInt(9);
    var placements: [4]Placement = undefined;
    for (&placements, 0..) |*p, k| p.* = .{ .path = @fromBackingInt(@as(u32, @intCast(k))), .cell = cell, .devices = ([4][2]u32{ .{ 0, 1 }, .{ 0, 1 }, .{ 1, 3 }, .{ 3, 4 } })[k] };
    const got = try innermost(arena.allocator(), &placements, &.{ .cell, .mos, .mos, .cell, .mos });
    try std.testing.expectEqualSlices(u32, &.{ 0, 2, 2, none, none }, got);
}
