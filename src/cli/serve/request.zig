//! `gpurify serve`'s requests: one line of JSON → one `Request`, or the
//! coded reason it is refused (docs/src/reference/serve.md). The line is
//! the trust boundary: every field is checked here, once, for presence,
//! type and range, and a field the operation does not take is refused, so
//! the session behind it (session.zig) reads only well-formed requests.
//!
//! Coordinates are whole database units of the loaded layout, within
//! GDSII's 32-bit range; a window is also within the run's coordinate
//! domain (`geom.max_abs_dbu`).
//!
//! Contents:
//! - `pub const Code = enum`, `Code.what(c: Code) []const u8`
//! - `pub const Id = union(enum) { none, number, text }`
//! - `pub const Request = struct { id, op }`, `pub const Op = union(enum)`
//! - `pub const ShapeIn = struct { layer, xs, ys }`, `pub const Edit`, `pub const Check`, `pub const Domain = enum { drc, erc }`, `pub const NetQuery`
//! - `pub const Rejection = struct { code, message, id }`
//! - `pub fn parse(arena: Allocator, line: []const u8, why: *Rejection) Error!Request`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const Value = std.json.Value;
const gpurify = @import("gpurify");
const geom = @import("geom");
const Bbox = geom.Bbox;
const Point = geom.Point;
const max_points = gpurify.serve.edit.max_points;

/// Why a request was refused. E4801-E4803 are the request's own form;
/// the rest are what the session could not do with a well-formed one.
pub const Code = enum {
    /// The line is not JSON, or is longer than the session reads.
    E4801,
    /// Not a JSON object, or its `op` is missing or names no operation.
    E4802,
    /// A field is missing, of the wrong type, out of range, or not one the
    /// operation takes.
    E4803,
    /// The operation needs a layout and none is loaded.
    E4804,
    /// The layout cannot be read, or the deck does not compile on its grid.
    E4805,
    /// The edit cannot be made: no such cell, a shape to remove matches
    /// nothing, a layer the deck does not map, or an OASIS layout.
    E4806,
    /// The check refused: the run's own refusal, or a report JSON cannot hold.
    E4807,
    /// The net query names a layer the deck does not have.
    E4808,
    /// The layout cannot be written where `save` says.
    E4809,
    /// `results` before any check.
    E4810,

    /// One line of what the code means.
    pub fn what(c: Code) []const u8 {
        return switch (c) {
            .E4801 => "not a line of JSON",
            .E4802 => "no operation",
            .E4803 => "a malformed field",
            .E4804 => "no layout loaded",
            .E4805 => "the layout cannot be loaded",
            .E4806 => "the edit cannot be made",
            .E4807 => "the check refused",
            .E4808 => "an unknown layer",
            .E4809 => "the layout cannot be saved",
            .E4810 => "no check yet",
        };
    }
};

/// The request's `id`, echoed in its answer: absent, a whole number or text.
pub const Id = union(enum) { none, number: i64, text: []const u8 };

/// One well-formed request.
pub const Request = struct { id: Id, op: Op };

/// What a request asks, and the fields each operation takes.
pub const Op = union(enum) {
    /// `{"op": "load", "layout": "<path>"}`
    load: []const u8,
    /// `{"op": "edit", "cell": "<name>", "add": [...], "remove": [...]}`
    edit: Edit,
    /// `{"op": "check", "domain": "drc" | "erc", "window": [x0, y0, x1, y1]}`
    check: Check,
    /// `{"op": "results"}`
    results,
    /// `{"op": "net", "layer": ..., "at": [x, y]}`
    net: NetQuery,
    /// `{"op": "save", "layout": "<path>"}`
    save: []const u8,
    /// `{"op": "shutdown"}`
    shutdown,
};

/// A shape of an edit: `{"layer": "met1" | [68, 20], "box": [x0, y0, x1, y1]}`
/// or `{"layer": ..., "points": [[x, y], ...]}`, its ring without the
/// closing point.
pub const ShapeIn = struct { layer: gpurify.serve.Layer, xs: []const i32, ys: []const i32 };

/// The shapes to add to and remove from one cell.
pub const Edit = struct { cell: []const u8, add: []const ShapeIn, remove: []const ShapeIn };

/// Which checks, and the window a DRC check reports within (null: all).
pub const Check = struct { domain: Domain, window: ?Bbox };

/// The command a check stands for.
pub const Domain = enum { drc, erc };

/// The net under `at` on `layer`.
pub const NetQuery = struct { layer: gpurify.serve.Layer, at: Point };

/// A refusal: its code, what is wrong (in the arena), and the id when the
/// line had a readable one.
pub const Rejection = struct { code: Code, message: []const u8, id: Id = .none };

/// `Rejected`: `why` says why.
pub const Error = error{ Rejected, OutOfMemory };

/// The request `line` holds, or `Rejected` with `why` set.
pub fn parse(arena: Allocator, line: []const u8, why: *Rejection) Error!Request {
    why.* = .{ .code = .E4801, .message = "" };
    const root = std.json.parseFromSliceLeaky(Value, arena, line, .{}) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return reject(arena, why, .E4801, "not JSON: {t}", .{e}),
    };
    const obj = switch (root) {
        .object => |o| o,
        else => return reject(arena, why, .E4802, "a request is a JSON object", .{}),
    };
    if (obj.get("id")) |id| why.id = switch (id) {
        .integer => |n| .{ .number = n },
        .string => |s| .{ .text = s },
        else => return reject(arena, why, .E4803, "id: a whole number or a string", .{}),
    };
    const op_value = obj.get("op") orelse return reject(arena, why, .E4802, "op: missing; one of load, edit, check, results, net, save, shutdown", .{});
    const op_name = switch (op_value) {
        .string => |s| s,
        else => return reject(arena, why, .E4802, "op: a string", .{}),
    };
    const tag = std.meta.stringToEnum(std.meta.Tag(Op), op_name) orelse
        return reject(arena, why, .E4802, "op: unknown operation \"{s}\"; one of load, edit, check, results, net, save, shutdown", .{op_name});
    const op: Op = switch (tag) {
        .load => .{ .load = try text(arena, &obj, "layout", why) },
        .save => .{ .save = try text(arena, &obj, "layout", why) },
        .edit => .{ .edit = .{ .cell = try text(arena, &obj, "cell", why), .add = try shapes(arena, &obj, "add", why), .remove = try shapes(arena, &obj, "remove", why) } },
        .check => .{ .check = try checkOf(arena, &obj, why) },
        .net => .{ .net = .{ .layer = try layerOf(arena, obj.get("layer"), "layer", why), .at = try pointOf(arena, obj.get("at"), "at", why) } },
        .results => .results,
        .shutdown => .shutdown,
    };
    try onlyFields(arena, &obj, tag, why);
    return .{ .id = why.id, .op = op };
}

// ---- private ----

/// The fields each operation takes, besides `id` and `op`.
fn takes(tag: std.meta.Tag(Op)) []const []const u8 {
    return switch (tag) {
        .load, .save => &.{"layout"},
        .edit => &.{ "cell", "add", "remove" },
        .check => &.{ "domain", "window" },
        .net => &.{ "layer", "at" },
        .results, .shutdown => &.{},
    };
}

fn onlyFields(arena: Allocator, obj: *const std.json.ObjectMap, tag: std.meta.Tag(Op), why: *Rejection) Error!void {
    for (obj.keys()) |key| {
        if (std.mem.eql(u8, key, "id") or std.mem.eql(u8, key, "op")) continue;
        const known = for (takes(tag)) |t| (if (std.mem.eql(u8, t, key)) break true) else false;
        if (!known) return reject(arena, why, .E4803, "{s}: not a field of {t}", .{ key, tag });
    }
}

fn text(arena: Allocator, obj: *const std.json.ObjectMap, name: []const u8, why: *Rejection) Error![]const u8 {
    const v = obj.get(name) orelse return reject(arena, why, .E4803, "{s}: missing", .{name});
    return switch (v) {
        .string => |s| if (s.len == 0) reject(arena, why, .E4803, "{s}: empty", .{name}) else s,
        else => reject(arena, why, .E4803, "{s}: a string", .{name}),
    };
}

fn checkOf(arena: Allocator, obj: *const std.json.ObjectMap, why: *Rejection) Error!Check {
    var out: Check = .{ .domain = .drc, .window = null };
    if (obj.get("domain")) |v| {
        const name = switch (v) {
            .string => |s| s,
            else => return reject(arena, why, .E4803, "domain: \"drc\" or \"erc\"", .{}),
        };
        out.domain = std.meta.stringToEnum(Domain, name) orelse return reject(arena, why, .E4803, "domain: \"drc\" or \"erc\", got \"{s}\"", .{name});
    }
    const w = obj.get("window") orelse return out;
    if (out.domain != .drc) return reject(arena, why, .E4803, "window: a DRC check's only, as --area is drc's", .{});
    var c: [4]i64 = undefined;
    try ints(arena, w, "window", &c, why);
    for (c) |v| if (@abs(v) > geom.max_abs_dbu) return reject(arena, why, .E4803, "window: {d} is out of the coordinate range", .{v});
    if (!(c[0] < c[2] and c[1] < c[3])) return reject(arena, why, .E4803, "window: x0 < x1 and y0 < y1", .{});
    out.window = .{ .xlo = c[0], .ylo = c[1], .xhi = c[2], .yhi = c[3] };
    return out;
}

fn layerOf(arena: Allocator, maybe: ?Value, name: []const u8, why: *Rejection) Error!gpurify.serve.Layer {
    const v = maybe orelse return reject(arena, why, .E4803, "{s}: missing", .{name});
    switch (v) {
        .string => |s| return if (s.len == 0) reject(arena, why, .E4803, "{s}: empty", .{name}) else gpurify.serve.Layer{ .name = s },
        .array => {
            var pair: [2]i64 = undefined;
            try ints(arena, v, name, &pair, why);
            for (pair) |p| if (p < 0 or p > std.math.maxInt(u16)) return reject(arena, why, .E4803, "{s}: a GDS layer and datatype, 0 to 65535", .{name});
            return .{ .stream = .{ @intCast(pair[0]), @intCast(pair[1]) } };
        },
        else => return reject(arena, why, .E4803, "{s}: a deck layer's name or [layer, datatype]", .{name}),
    }
}

fn pointOf(arena: Allocator, maybe: ?Value, name: []const u8, why: *Rejection) Error!Point {
    const v = maybe orelse return reject(arena, why, .E4803, "{s}: missing", .{name});
    var p: [2]i64 = undefined;
    try ints(arena, v, name, &p, why);
    for (p) |c| if (c < std.math.minInt(i32) or c > std.math.maxInt(i32)) return reject(arena, why, .E4803, "{s}: {d} is past 32 bits", .{ name, c });
    return .{ .x = p[0], .y = p[1] };
}

/// `v` as exactly `out.len` whole numbers.
fn ints(arena: Allocator, v: Value, name: []const u8, out: []i64, why: *Rejection) Error!void {
    const items = switch (v) {
        .array => |a| a.items,
        else => return reject(arena, why, .E4803, "{s}: an array of {d} whole numbers", .{ name, out.len }),
    };
    if (items.len != out.len) return reject(arena, why, .E4803, "{s}: {d} whole numbers, got {d}", .{ name, out.len, items.len });
    for (items, out) |item, *o| o.* = switch (item) {
        .integer => |n| n,
        else => return reject(arena, why, .E4803, "{s}: whole numbers of database units", .{name}),
    };
}

/// The shapes under `name`, an optional array.
fn shapes(arena: Allocator, obj: *const std.json.ObjectMap, name: []const u8, why: *Rejection) Error![]const ShapeIn {
    const v = obj.get(name) orelse return &.{};
    const items = switch (v) {
        .array => |a| a.items,
        else => return reject(arena, why, .E4803, "{s}: an array of shapes", .{name}),
    };
    const out = try arena.alloc(ShapeIn, items.len);
    for (items, out, 0..) |item, *s, k| s.* = try shapeOf(arena, item, try std.fmt.allocPrint(arena, "{s}[{d}]", .{ name, k }), why);
    return out;
}

fn shapeOf(arena: Allocator, v: Value, name: []const u8, why: *Rejection) Error!ShapeIn {
    const obj = switch (v) {
        .object => |o| o,
        else => return reject(arena, why, .E4803, "{s}: an object with layer and box or points", .{name}),
    };
    for (obj.keys()) |key| if (!(std.mem.eql(u8, key, "layer") or std.mem.eql(u8, key, "box") or std.mem.eql(u8, key, "points")))
        return reject(arena, why, .E4803, "{s}.{s}: not a field of a shape", .{ name, key });
    const layer = try layerOf(arena, obj.get("layer"), name, why);
    const box = obj.get("box");
    const points = obj.get("points");
    if ((box == null) == (points == null)) return reject(arena, why, .E4803, "{s}: a box or points, one of the two", .{name});
    if (box) |b| {
        var c: [4]i64 = undefined;
        try ints(arena, b, name, &c, why);
        for (c) |x| if (x < std.math.minInt(i32) or x > std.math.maxInt(i32)) return reject(arena, why, .E4803, "{s}: {d} is past 32 bits", .{ name, x });
        if (!(c[0] < c[2] and c[1] < c[3])) return reject(arena, why, .E4803, "{s}: box x0 < x1 and y0 < y1", .{name});
        const xs = try arena.dupe(i32, &.{ @intCast(c[0]), @intCast(c[2]), @intCast(c[2]), @intCast(c[0]) });
        const ys = try arena.dupe(i32, &.{ @intCast(c[1]), @intCast(c[1]), @intCast(c[3]), @intCast(c[3]) });
        return .{ .layer = layer, .xs = xs, .ys = ys };
    }
    const items = switch (points.?) {
        .array => |a| a.items,
        else => return reject(arena, why, .E4803, "{s}: points, an array of [x, y]", .{name}),
    };
    if (items.len < 3 or items.len > max_points) return reject(arena, why, .E4803, "{s}: 3 to {d} points, got {d}", .{ name, max_points, items.len });
    const xs = try arena.alloc(i32, items.len);
    const ys = try arena.alloc(i32, items.len);
    for (items, xs, ys) |item, *x, *y| {
        const p = try pointOf(arena, item, name, why);
        x.* = @intCast(p.x);
        y.* = @intCast(p.y);
    }
    assert(xs.len == ys.len);
    return .{ .layer = layer, .xs = xs, .ys = ys };
}

fn reject(arena: Allocator, why: *Rejection, code: Code, comptime fmt: []const u8, a: anytype) Error {
    why.code = code;
    why.message = try std.fmt.allocPrint(arena, fmt, a);
    return error.Rejected;
}
