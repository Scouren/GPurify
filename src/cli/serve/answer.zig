//! `gpurify serve`'s answers: one JSON object per line, `"ok": true` with
//! what the operation gives, or `"ok": false` with a code and what is
//! wrong (docs/src/reference/serve.md). Every answer opens with the
//! request's `id`, when it had one, and its `op`.
//!
//! Contents:
//! - `pub const Finding = struct { rule, layer, severity, at, box }`
//! - `pub fn open(w: *std.Io.Writer, id: request.Id, op: []const u8) std.Io.Writer.Error!void`
//! - `pub fn refusal(w: *std.Io.Writer, id: request.Id, code: request.Code, message: []const u8) std.Io.Writer.Error!void`
//! - `pub fn report(w: *std.Io.Writer, version: []const u8, deck: []const u8, layout: []const u8, run: *const gpurify.Run) std.Io.Writer.Error!void`
//! - `pub fn findingsOf(arena: Allocator, run: *const gpurify.Run) Allocator.Error![]const Finding`
//! - `pub fn findings(w: *std.Io.Writer, found: []const Finding) std.Io.Writer.Error!void`
//! - `pub fn net(w: *std.Io.Writer, found: ?gpurify.serve.Net) std.Io.Writer.Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const assert = std.debug.assert;
const gpurify = @import("gpurify");
const geom = @import("geom");
const json = @import("gpurify").@"export".json;
const request = @import("request.zig");

/// One finding of a check, for an editor to mark: its rule, layer and
/// severity, where the report places it and the box of the shapes it
/// names with that point, in database units.
pub const Finding = struct { rule: []const u8, layer: []const u8, severity: []const u8, at: geom.Point, box: geom.Bbox };

/// `{"id": ..., "ok": true, "op": "<op>"` with no closing brace: the
/// operation's fields follow.
pub fn open(w: *Writer, id: request.Id, op: []const u8) Writer.Error!void {
    assert(op.len > 0);
    try w.writeAll("{");
    try writeId(w, id);
    try w.writeAll("\"ok\":true,\"op\":");
    try json.writeString(w, op);
}

/// The refusal line: `{"id": ..., "ok": false, "code": "E48..", "error": "..."}`.
pub fn refusal(w: *Writer, id: request.Id, code: request.Code, message: []const u8) Writer.Error!void {
    assert(message.len > 0);
    try w.writeAll("{");
    try writeId(w, id);
    try w.print("\"ok\":false,\"code\":\"{t}\",\"error\":", .{code});
    try json.writeString(w, message);
    try w.writeAll("}\n");
}

/// The JSON report a cold `gpurify drc|erc --format json` writes for
/// `run`, its header naming `deck` and `layout`. Asserts it is
/// representable (the caller checked `json.representable`).
pub fn report(w: *Writer, version: []const u8, deck: []const u8, layout: []const u8, run: *const gpurify.Run) Writer.Error!void {
    const header: gpurify.@"export".Header = .{ .tool_version = version, .deck_path = deck, .layout_path = layout };
    const o = &run.outputs;
    const l = &run.loaded;
    json.writeReportExtra(w, &header, &l.strings, &l.deck.deck.layers, l.grid, &o.violations, &o.waived, o.runs.items, o.run_domain.items, o.refusals.items, run.summary, .{ .spared = o.spared.items, .thermal = &o.thermal, .dynamic = &o.dynamic, .pex_notes = o.left_out, .lvs_notes = o.lvs_notes }) catch |e| switch (e) {
        error.Unrepresentable => unreachable, // the caller checked
        error.WriteFailed => return error.WriteFailed,
    };
}

/// Every violation of `run` as a `Finding`, its names copied into `arena`.
pub fn findingsOf(arena: Allocator, run: *const gpurify.Run) Allocator.Error![]const Finding {
    const v = &run.outputs.violations;
    const l = &run.loaded;
    const layers = &l.deck.deck.layers;
    const out = try arena.alloc(Finding, v.len());
    for (out, 0..) |*f, row| {
        const at = v.at.items[row];
        const layer = v.layer.items[row];
        var bounds: geom.Bbox = .point(at.x, at.y);
        for ([_]geom.PolyId{ v.shape_a.items[row], v.shape_b.items[row] }) |p| {
            if (@backingInt(p) < l.store.polyCount()) bounds = bounds.merge(l.store.polyBbox(p));
        }
        f.* = .{
            .rule = try arena.dupe(u8, l.strings.resolve(v.rule.items[row])),
            .layer = if (@backingInt(layer) < layers.len()) try arena.dupe(u8, l.strings.resolve(layers.name(layer))) else "",
            .severity = @tagName(v.severity.items[row]),
            .at = at,
            .box = bounds,
        };
    }
    assert(out.len == v.len());
    return out;
}

/// `[{"rule": ..., "layer": ..., "severity": ..., "at": [x, y], "box": [x0, y0, x1, y1]}, ...]`.
pub fn findings(w: *Writer, found: []const Finding) Writer.Error!void {
    try w.writeAll("[");
    for (found, 0..) |f, k| {
        if (k > 0) try w.writeAll(",");
        try w.writeAll("{\"rule\":");
        try json.writeString(w, f.rule);
        try w.writeAll(",\"layer\":");
        try json.writeString(w, f.layer);
        try w.print(",\"severity\":\"{s}\",\"at\":[{d},{d}],\"box\":", .{ f.severity, f.at.x, f.at.y });
        try box(w, f.box);
        try w.writeAll("}");
    }
    try w.writeAll("]");
}

/// `"found": false`, or the net: its rank (null on no net), names, shape
/// count and box.
pub fn net(w: *Writer, found: ?gpurify.serve.Net) Writer.Error!void {
    const n = found orelse return w.writeAll(",\"found\":false");
    try w.writeAll(",\"found\":true,\"net\":");
    if (n.net) |id| try w.print("{d}", .{id}) else try w.writeAll("null");
    try w.writeAll(",\"names\":[");
    for (n.names, 0..) |name, k| {
        if (k > 0) try w.writeAll(",");
        try json.writeString(w, name);
    }
    try w.print("],\"shapes\":{d},\"box\":", .{n.shapes});
    try box(w, n.box);
}

// ---- private ----

fn writeId(w: *Writer, id: request.Id) Writer.Error!void {
    switch (id) {
        .none => {},
        .number => |n| try w.print("\"id\":{d},", .{n}),
        .text => |t| {
            try w.writeAll("\"id\":");
            try json.writeString(w, t);
            try w.writeAll(",");
        },
    }
}

fn box(w: *Writer, b: geom.Bbox) Writer.Error!void {
    try w.print("[{d},{d},{d},{d}]", .{ b.xlo, b.ylo, b.xhi, b.yhi });
}
