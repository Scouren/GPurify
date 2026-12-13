//! The cross-probe without a GUI (gap report L32, catalog LVS-083): what
//! a cross-reference database says about a name, without re-running. In:
//! a `Db` (read.zig) and the names asked. Out: per layout net, its
//! schematic partner and status; per schematic device, its layout
//! partner's place and box in um and the status; per layout net, its
//! shapes by layer in um. Text or JSON. A layout net is asked by its
//! label or as `$k`, its id in the file; a schematic device by its name
//! with its placement's path (`X1.M0`).
//!
//! Contents:
//! - `pub const Asked = struct { nets, devices, shapes }`
//! - `pub fn layoutNets(db: *const Db, name: []const u8, out: []u32) []u32`
//! - `pub fn netPair(db: *const Db, layout_net: u32) struct { u32, XStatus }`
//! - `pub fn devicePair(db: *const Db, reference_device: u32) struct { u32, XStatus }`
//! - `pub fn referenceDevice(db: *const Db, name: []const u8) ?u32`
//! - `pub fn writeText(w: *std.Io.Writer, db: *const Db, asked: Asked) std.Io.Writer.Error!u32`
//! - `pub fn writeJson(w: *std.Io.Writer, db: *const Db, asked: Asked) std.Io.Writer.Error!u32`

const std = @import("std");
const assert = std.debug.assert;
const Writer = std.Io.Writer;
const float = @import("geom").float;
const writeString = @import("../export/json.zig").writeString;
const read = @import("read.zig");
const Db = read.Db;
const XStatus = read.XStatus;
const none = @import("sexpr.zig").none;

/// The names a query asks about, each answered in this order.
pub const Asked = struct {
    /// Layout nets: what each is in the schematic.
    nets: []const []const u8 = &.{},
    /// Schematic devices: where each is in the layout.
    devices: []const []const u8 = &.{},
    /// Layout nets: the shapes each is drawn with.
    shapes: []const []const u8 = &.{},
};

/// The most layout nets one name answers with (an open names several).
const max_named = 64;

/// The layout net rows `name` names, into `out`: a label names every net
/// that carries it; `$k` names net `k`.
pub fn layoutNets(db: *const Db, name: []const u8, out: []u32) []u32 {
    assert(out.len > 0);
    var n: usize = 0;
    if (name.len > 1 and name[0] == '$') {
        const id = std.fmt.parseInt(u32, name[1..], 10) catch 0;
        if (id >= 1 and id <= db.layout.net_name.len) {
            out[0] = id - 1;
            return out[0..1];
        }
    }
    for (db.layout.net_name, 0..) |label, row| {
        if (n == out.len) break;
        if (!std.mem.eql(u8, label, name)) continue;
        out[n] = @intCast(row);
        n += 1;
    }
    return out[0..n];
}

/// Layout net `layout_net`'s schematic partner (`none` for none) and status.
pub fn netPair(db: *const Db, layout_net: u32) struct { u32, XStatus } {
    assert(layout_net < db.layout.net_name.len);
    for (db.nets.layout, db.nets.reference, db.nets.status) |a, b, s| if (a == layout_net) return .{ b, s };
    return .{ none, .nomatch };
}

/// Schematic device `reference_device`'s layout partner and status.
pub fn devicePair(db: *const Db, reference_device: u32) struct { u32, XStatus } {
    assert(reference_device < db.reference.device_name.len);
    for (db.devices.layout, db.devices.reference, db.devices.status) |a, b, s| if (b == reference_device) return .{ a, s };
    return .{ none, .nomatch };
}

/// The schematic device row named `name`.
pub fn referenceDevice(db: *const Db, name: []const u8) ?u32 {
    for (db.reference.device_name, 0..) |own, row| if (std.mem.eql(u8, own, name)) return @intCast(row);
    return null;
}

/// The answers as lines; returns how many names the database does not hold.
pub fn writeText(w: *Writer, db: *const Db, asked: Asked) Writer.Error!u32 {
    var missing: u32 = 0;
    var rows: [max_named]u32 = undefined;
    for (asked.nets) |name| {
        const nets = layoutNets(db, name, &rows);
        if (nets.len == 0) missing += 1;
        if (nets.len == 0) try w.print("net {s}: no layout net of that name\n", .{name});
        for (nets) |n| {
            const mate, const status = netPair(db, n);
            try w.writeAll("net ");
            try netName(w, db.layout.net_name, n);
            if (mate == none) try w.writeAll(": no schematic net") else {
                try w.writeAll(": schematic net ");
                try netName(w, db.reference.net_name, mate);
            }
            try w.print(" ({t})\n", .{status});
        }
    }
    for (asked.devices) |name| {
        const device = referenceDevice(db, name) orelse {
            missing += 1;
            try w.print("device {s}: no schematic device of that name\n", .{name});
            continue;
        };
        const mate, const status = devicePair(db, device);
        try w.print("device {s}: ", .{name});
        if (mate == none) try w.writeAll("no layout device") else {
            const at = db.layout.device_at[mate];
            try w.print("layout device ${d} at ", .{mate + 1});
            try point(w, db, at[0], at[1]);
            if (db.layout.device_box[mate]) |b| {
                try w.writeAll(", box ");
                try point(w, db, b[0], b[1]);
                try w.writeAll(" to ");
                try point(w, db, b[2], b[3]);
            }
            try w.writeAll(" um");
        }
        try w.print(" ({t})\n", .{status});
    }
    for (asked.shapes) |name| {
        const nets = layoutNets(db, name, &rows);
        if (nets.len == 0) missing += 1;
        if (nets.len == 0) try w.print("shapes of {s}: no layout net of that name\n", .{name});
        for (nets) |n| {
            const range = db.layout.shapesOf(n);
            try w.writeAll("shapes of net ");
            try netName(w, db.layout.net_name, n);
            try w.print(": {d}, in um\n", .{range[1] - range[0]});
            for (range[0]..range[1]) |s| {
                try w.print("  {s}:", .{db.layer[db.layout.shape_layer[s]]});
                for (db.layout.point_start[s]..db.layout.point_start[s + 1]) |p| {
                    try w.writeByte(' ');
                    try point(w, db, db.layout.x[p], db.layout.y[p]);
                }
                try w.writeByte('\n');
            }
        }
    }
    return missing;
}

/// The answers as one JSON object, `missing` listing the names the
/// database does not hold; returns how many those are.
pub fn writeJson(w: *Writer, db: *const Db, asked: Asked) Writer.Error!u32 {
    var lost: u32 = 0;
    var rows: [max_named]u32 = undefined;
    try w.writeAll("{\"nets\":[");
    var first = true;
    for (asked.nets) |name| for (layoutNets(db, name, &rows)) |n| {
        const mate, const status = netPair(db, n);
        try comma(w, &first);
        try w.writeAll("{\"name\":");
        try writeString(w, name);
        try w.print(",\"layout\":{d},\"schematic\":", .{n + 1});
        if (mate == none) try w.writeAll("null") else {
            var text: [16]u8 = undefined;
            const own = db.reference.net_name[mate];
            try writeString(w, if (own.len > 0) own else std.fmt.bufPrint(&text, "${d}", .{mate + 1}) catch unreachable);
        }
        try w.print(",\"status\":\"{t}\"}}", .{status});
    };
    try w.writeAll("],\"devices\":[");
    first = true;
    for (asked.devices) |name| {
        const device = referenceDevice(db, name) orelse continue;
        const mate, const status = devicePair(db, device);
        try comma(w, &first);
        try w.writeAll("{\"name\":");
        try writeString(w, name);
        if (mate == none) try w.writeAll(",\"layout\":null,\"at\":null,\"box\":null") else {
            const at = db.layout.device_at[mate];
            try w.print(",\"layout\":{d},\"at\":", .{mate + 1});
            try numbers(w, db, &at);
            try w.writeAll(",\"box\":");
            if (db.layout.device_box[mate]) |b| try numbers(w, db, &b) else try w.writeAll("null");
        }
        try w.print(",\"status\":\"{t}\"}}", .{status});
    }
    try w.writeAll("],\"shapes\":[");
    first = true;
    for (asked.shapes) |name| for (layoutNets(db, name, &rows)) |n| {
        try comma(w, &first);
        try w.writeAll("{\"name\":");
        try writeString(w, name);
        try w.print(",\"layout\":{d},\"shapes\":[", .{n + 1});
        const range = db.layout.shapesOf(n);
        for (range[0]..range[1]) |s| {
            if (s > range[0]) try w.writeByte(',');
            try w.writeAll("{\"layer\":");
            try writeString(w, db.layer[db.layout.shape_layer[s]]);
            try w.writeAll(",\"points\":[");
            for (db.layout.point_start[s]..db.layout.point_start[s + 1]) |p| {
                if (p > db.layout.point_start[s]) try w.writeByte(',');
                try numbers(w, db, &.{ db.layout.x[p], db.layout.y[p] });
            }
            try w.writeAll("]}");
        }
        try w.writeAll("]}");
    };
    try w.writeAll("],\"missing\":[");
    first = true;
    inline for (.{ "nets", "devices", "shapes" }) |field| for (@field(asked, field)) |name| {
        const held = if (comptime std.mem.eql(u8, field, "devices")) referenceDevice(db, name) != null else layoutNets(db, name, &rows).len > 0;
        if (held) continue;
        lost += 1;
        try comma(w, &first);
        try writeString(w, name);
    };
    try w.writeAll("]}\n");
    return lost;
}

// ---- private ----

fn comma(w: *Writer, first: *bool) Writer.Error!void {
    if (!first.*) try w.writeByte(',');
    first.* = false;
}

/// A net's label, or `$k` for an unlabelled one.
fn netName(w: *Writer, names: []const []const u8, row: u32) Writer.Error!void {
    if (names[row].len > 0) try w.writeAll(names[row]) else try w.print("${d}", .{row + 1});
}

/// `(x, y)` in um.
fn point(w: *Writer, db: *const Db, x: i64, y: i64) Writer.Error!void {
    try w.writeByte('(');
    try float.display(w, @as(f64, @floatFromInt(x)) / db.dbu_per_um);
    try w.writeAll(", ");
    try float.display(w, @as(f64, @floatFromInt(y)) / db.dbu_per_um);
    try w.writeByte(')');
}

/// `[a,b,..]` in um.
fn numbers(w: *Writer, db: *const Db, values: []const i64) Writer.Error!void {
    try w.writeByte('[');
    for (values, 0..) |v, k| {
        if (k > 0) try w.writeByte(',');
        try float.display(w, @as(f64, @floatFromInt(v)) / db.dbu_per_um);
    }
    try w.writeByte(']');
}
