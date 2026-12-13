//! A `.l2n` or `.lvsdb` file → its tables (gap report L32, catalog
//! LVS-083): what the `--xref` query answers from without re-running. In:
//! the file's text (`sexpr.parse`). Out: a `Db`: the layout circuit's
//! nets with their shapes and its devices with where they sit, the
//! reference circuit's nets and devices, and the pairs of nets, pins and
//! devices with their status. Reads the files `write.zig` writes (one
//! circuit a side); net and device ids are 1-based and dense in the file,
//! a cross-reference's pins 0-based (KLayout's), rows 0-based.
//!
//! Contents:
//! - `pub const XStatus = enum`, `pub const Circuit = struct`, `Circuit.shapesOf(c: *const Circuit, net: u32) [2]u32`
//! - `pub const Pairs = struct`, `pub const Db = struct`
//! - `pub const Error = error{ Malformed, OutOfMemory }`
//! - `pub fn read(arena: Allocator, text: []const u8) Error!Db`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const sexpr = @import("sexpr.zig");
const Tree = sexpr.Tree;

/// A pair's status as KLayout writes it.
pub const XStatus = enum { match, mismatch, nomatch, skipped, warning };

/// One circuit's rows. The shape and device-place columns are the
/// layout's; the reference leaves them empty.
pub const Circuit = struct {
    name: []const u8 = "",
    /// Per net row: its name, empty for none.
    net_name: []const []const u8 = &.{},
    /// CSR per net into the shapes; per shape its layer row and its points.
    shape_start: []const u32 = &.{},
    shape_layer: []const u32 = &.{},
    point_start: []const u32 = &.{},
    x: []const i64 = &.{},
    y: []const i64 = &.{},
    device_name: []const []const u8 = &.{},
    /// Layout: the device's `location`; its terminal shapes' bounding box
    /// moved there, `null` with no shape.
    device_at: []const [2]i64 = &.{},
    device_box: []const ?[4]i64 = &.{},
    pin_net: []const u32 = &.{},

    pub fn shapesOf(c: *const Circuit, net: u32) [2]u32 {
        return .{ c.shape_start[net], c.shape_start[net + 1] };
    }
};

/// One kind of pair: rows of each side (`sexpr.none` for none) and the status.
pub const Pairs = struct {
    layout: []const u32 = &.{},
    reference: []const u32 = &.{},
    status: []const XStatus = &.{},
};

/// A database read back; `reference` and the pairs are empty in an `.l2n`.
pub const Db = struct {
    /// Database units per um.
    dbu_per_um: f64 = 1000,
    layer: []const []const u8 = &.{},
    layout: Circuit = .{},
    reference: Circuit = .{},
    lvsdb: bool = false,
    circuit_status: XStatus = .skipped,
    nets: Pairs = .{},
    pins: Pairs = .{},
    devices: Pairs = .{},
};

/// `Malformed`: not KLayout's notation, a section missing, an id out of
/// order, or a reference to a row or layer the file does not hold.
pub const Error = error{ Malformed, OutOfMemory };

/// One device abstract: its terminal shapes' bounding box.
const Abstract = struct { name: []const u8, box: ?[4]i64 };

/// Reads `text` whole.
pub fn read(arena: Allocator, text: []const u8) Error!Db {
    const t = try sexpr.parse(arena, text);
    var db: Db = .{ .lvsdb = std.mem.startsWith(u8, text, "#%lvsdb-klayout") };
    if (!db.lvsdb and !std.mem.startsWith(u8, text, "#%l2n-klayout")) return error.Malformed;
    var top = t.children(0);
    var layout: ?u32 = if (db.lvsdb) null else 0;
    while (top.next()) |n| {
        if (!t.is_list[n]) return error.Malformed;
        const head = t.text[n];
        if (std.mem.eql(u8, head, "layout")) layout = n;
        if (std.mem.eql(u8, head, "reference")) db.reference = try referenceOf(arena, &t, n);
        if (std.mem.eql(u8, head, "xref")) try xrefInto(arena, &t, n, &db);
    }
    try layoutInto(arena, &t, layout orelse return error.Malformed, &db);
    if (db.lvsdb and db.reference.name.len == 0) return error.Malformed;
    try within(db.nets, db.layout.net_name.len, db.reference.net_name.len);
    try within(db.pins, db.layout.pin_net.len, db.reference.pin_net.len);
    try within(db.devices, db.layout.device_name.len, db.reference.device_name.len);
    assert(db.layout.shape_start.len == db.layout.net_name.len + 1);
    return db;
}

// ---- private ----

fn layoutInto(arena: Allocator, t: *const Tree, at: u32, db: *Db) Error!void {
    var layers: std.ArrayList([]const u8) = .empty;
    var abstracts: std.ArrayList(Abstract) = .empty;
    var circuit: ?u32 = null;
    var items = t.children(at);
    while (items.next()) |n| {
        if (!t.is_list[n]) continue;
        const head = t.text[n];
        if (std.mem.eql(u8, head, "unit")) db.dbu_per_um = @round(1.0 / try number(f64, t, try arg(t, n, 0)));
        if (std.mem.eql(u8, head, "layer")) try layers.append(arena, t.text[try arg(t, n, 0)]);
        if (std.mem.eql(u8, head, "circuit")) circuit = n;
        if (std.mem.eql(u8, head, "device")) try abstracts.append(arena, try abstractOf(t, n));
    }
    if (!(db.dbu_per_um > 0)) return error.Malformed;
    db.layer = layers.items;
    db.layout = try circuitOf(arena, t, circuit orelse return error.Malformed, true, layers.items, abstracts.items);
}

fn referenceOf(arena: Allocator, t: *const Tree, at: u32) Error!Circuit {
    var items = t.children(at);
    while (items.next()) |n| {
        if (t.is_list[n] and std.mem.eql(u8, t.text[n], "circuit")) return circuitOf(arena, t, n, false, &.{}, &.{});
    }
    return error.Malformed;
}

/// A circuit's nets, pins and devices; `layers` and `abstracts` the
/// layout's (empty for the reference, whose devices name a class).
fn circuitOf(arena: Allocator, t: *const Tree, at: u32, layout: bool, layers: []const []const u8, abstracts: []const Abstract) Error!Circuit {
    var net_name: std.ArrayList([]const u8) = .empty;
    var shape_start: std.ArrayList(u32) = .empty;
    var shape_layer: std.ArrayList(u32) = .empty;
    var point_start: std.ArrayList(u32) = .empty;
    var x: std.ArrayList(i64) = .empty;
    var y: std.ArrayList(i64) = .empty;
    var device_name: std.ArrayList([]const u8) = .empty;
    var device_at: std.ArrayList([2]i64) = .empty;
    var device_box: std.ArrayList(?[4]i64) = .empty;
    var pin_net: std.ArrayList(u32) = .empty;
    try shape_start.append(arena, 0);
    try point_start.append(arena, 0);
    var items = t.children(at);
    const name = items.next() orelse return error.Malformed;
    while (items.next()) |n| {
        if (!t.is_list[n]) return error.Malformed;
        const head = t.text[n];
        if (std.mem.eql(u8, head, "net")) {
            if (try number(u32, t, try arg(t, n, 0)) != net_name.items.len + 1) return error.Malformed;
            try net_name.append(arena, "");
            var parts = t.children(n);
            _ = parts.next();
            while (parts.next()) |p| {
                if (!t.is_list[p]) return error.Malformed;
                if (std.mem.eql(u8, t.text[p], "name")) net_name.items[net_name.items.len - 1] = t.text[try arg(t, p, 0)];
                const shape = std.mem.eql(u8, t.text[p], "polygon") or std.mem.eql(u8, t.text[p], "rect");
                if (!shape) continue;
                try shape_layer.append(arena, try layerOf(t, try arg(t, p, 0), layers));
                try pointsInto(arena, t, p, &x, &y);
                try point_start.append(arena, @intCast(x.items.len));
            }
            try shape_start.append(arena, @intCast(shape_layer.items.len));
        } else if (std.mem.eql(u8, head, "pin")) {
            try pin_net.append(arena, try idOf(t, try arg(t, n, 0), 1));
        } else if (std.mem.eql(u8, head, "device")) {
            if (try number(u32, t, try arg(t, n, 0)) != device_name.items.len + 1) return error.Malformed;
            const kind = t.text[try arg(t, n, 1)];
            var where: [2]i64 = .{ 0, 0 };
            var own: []const u8 = "";
            var parts = t.children(n);
            while (parts.next()) |p| {
                if (!t.is_list[p]) continue;
                if (std.mem.eql(u8, t.text[p], "name")) own = t.text[try arg(t, p, 0)];
                if (std.mem.eql(u8, t.text[p], "location")) where = .{ try number(i64, t, try arg(t, p, 0)), try number(i64, t, try arg(t, p, 1)) };
            }
            try device_name.append(arena, own);
            if (layout) {
                const abstract = for (abstracts) |a| (if (std.mem.eql(u8, a.name, kind)) break a) else return error.Malformed;
                try device_at.append(arena, where);
                try device_box.append(arena, if (abstract.box) |b| .{ b[0] + where[0], b[1] + where[1], b[2] + where[0], b[3] + where[1] } else null);
            }
        }
    }
    for (pin_net.items) |p| if (p >= net_name.items.len) return error.Malformed;
    return .{
        .name = t.text[name],
        .net_name = net_name.items,
        .shape_start = shape_start.items,
        .shape_layer = shape_layer.items,
        .point_start = point_start.items,
        .x = x.items,
        .y = y.items,
        .device_name = device_name.items,
        .device_at = device_at.items,
        .device_box = device_box.items,
        .pin_net = pin_net.items,
    };
}

/// `device(D$k class terminal(T rect(layer l b r t)) ..)`: the union of its rects.
fn abstractOf(t: *const Tree, at: u32) Error!Abstract {
    var box: ?[4]i64 = null;
    var parts = t.children(at);
    const name = parts.next() orelse return error.Malformed;
    while (parts.next()) |p| {
        if (!t.is_list[p] or !std.mem.eql(u8, t.text[p], "terminal")) continue;
        var shapes = t.children(p);
        while (shapes.next()) |s| {
            if (!t.is_list[s] or !std.mem.eql(u8, t.text[s], "rect")) continue;
            var r: [4]i64 = undefined;
            for (&r, 0..) |*v, k| v.* = try number(i64, t, try arg(t, s, @intCast(k + 1)));
            box = if (box) |b| .{ @min(b[0], r[0]), @min(b[1], r[1]), @max(b[2], r[2]), @max(b[3], r[3]) } else r;
        }
    }
    return .{ .name = t.text[name], .box = box };
}

/// `xref(circuit(a b status xref(net(a b s) pin(..) device(..))))`.
fn xrefInto(arena: Allocator, t: *const Tree, at: u32, db: *Db) Error!void {
    var circuits = t.children(at);
    const circuit = circuits.next() orelse return error.Malformed;
    db.circuit_status = try statusOf(t, try arg(t, circuit, 2));
    const list = try arg(t, circuit, 3);
    var sides: [3][2]std.ArrayList(u32) = @splat(.{ .empty, .empty });
    var statuses: [3]std.ArrayList(XStatus) = @splat(.empty);
    var entries = t.children(list);
    while (entries.next()) |e| {
        const what: usize = for ([_][]const u8{ "net", "pin", "device" }, 0..) |w, k| {
            if (std.mem.eql(u8, t.text[e], w)) break k;
        } else continue;
        // Pins are 0-based in the file, nets and devices 1-based.
        const base: u32 = if (what == 1) 0 else 1;
        for (0..2) |side| {
            const v = try arg(t, e, @intCast(side));
            try sides[what][side].append(arena, if (t.is_list[v]) sexpr.none else try idOf(t, v, base));
        }
        try statuses[what].append(arena, try statusOf(t, try arg(t, e, 2)));
    }
    inline for (.{ "nets", "pins", "devices" }, 0..) |field, k| {
        @field(db, field) = .{ .layout = sides[k][0].items, .reference = sides[k][1].items, .status = statuses[k].items };
    }
}

/// Every row of `pairs` names a row its side holds, or none.
fn within(pairs: Pairs, layout_rows: usize, reference_rows: usize) Error!void {
    for (pairs.layout, pairs.reference) |a, b| {
        if (a != sexpr.none and a >= layout_rows) return error.Malformed;
        if (b != sexpr.none and b >= reference_rows) return error.Malformed;
        if (a == sexpr.none and b == sexpr.none) return error.Malformed;
    }
}

/// The row an id numbered from `base` names.
fn idOf(t: *const Tree, node: u32, base: u32) Error!u32 {
    const id = try number(u32, t, node);
    if (id < base or id - base == sexpr.none) return error.Malformed;
    return id - base;
}

/// `node`'s `k`-th argument.
fn arg(t: *const Tree, node: u32, k: u32) Error!u32 {
    if (!t.is_list[node]) return error.Malformed;
    var kids = t.children(node);
    var at: u32 = 0;
    while (kids.next()) |c| : (at += 1) if (at == k) return c;
    return error.Malformed;
}

fn number(comptime T: type, t: *const Tree, node: u32) Error!T {
    if (t.is_list[node]) return error.Malformed;
    const text = t.text[node];
    if (T == f64) return std.fmt.parseFloat(f64, text) catch error.Malformed;
    return std.fmt.parseInt(T, text, 10) catch error.Malformed;
}

fn statusOf(t: *const Tree, node: u32) Error!XStatus {
    if (t.is_list[node]) return error.Malformed;
    return std.meta.stringToEnum(XStatus, t.text[node]) orelse error.Malformed;
}

fn layerOf(t: *const Tree, node: u32, layers: []const []const u8) Error!u32 {
    for (layers, 0..) |l, k| if (std.mem.eql(u8, l, t.text[node])) return @intCast(k);
    return error.Malformed;
}

/// A `polygon(layer x y ..)`'s points, or a `rect(layer l b r t)`'s corners.
fn pointsInto(arena: Allocator, t: *const Tree, shape: u32, x: *std.ArrayList(i64), y: *std.ArrayList(i64)) Error!void {
    var values: std.ArrayList(i64) = .empty;
    var parts = t.children(shape);
    _ = parts.next();
    while (parts.next()) |p| try values.append(arena, try number(i64, t, p));
    const v = values.items;
    if (std.mem.eql(u8, t.text[shape], "rect")) {
        if (v.len != 4) return error.Malformed;
        try x.appendSlice(arena, &.{ v[0], v[0], v[2], v[2] });
        try y.appendSlice(arena, &.{ v[1], v[3], v[3], v[1] });
        return;
    }
    if (v.len < 6 or v.len % 2 != 0) return error.Malformed;
    for (0..v.len / 2) |k| {
        try x.append(arena, v[2 * k]);
        try y.append(arena, v[2 * k + 1]);
    }
}
