//! One LVS difference in words and as JSON keys, for every writer that
//! lists findings (text.zig, json.zig, rdb/). In: a finding's row whose
//! `Violations.differences` entry names both ends. Out: a sentence, or the
//! row's `box`, `differs`, `layout` and `reference` keys
//! (docs/src/reference/report.md, "A difference LVS found").
//!
//! The layout's devices have no name, so a sentence calls one by its model
//! and the row's place says which; a reference device goes by its
//! placement path and card, `X1.X2.M0`.
//!
//! Contents:
//! - `pub const bent_gate: []const u8`
//! - `pub fn writeText(w: *std.Io.Writer, strings: *const StrTable, x: *const Difference, measured: Measurement, limit: Measurement) std.Io.Writer.Error!void`
//! - `pub fn writeJson(w: *std.Io.Writer, strings: *const StrTable, grid: Grid, x: *const Difference, box: ?[2]Point) std.Io.Writer.Error!void`

const std = @import("std");
const Writer = std.Io.Writer;
const assert = std.debug.assert;
const geom = @import("geom");
const float = geom.float;
const Grid = geom.Grid;
const Point = geom.Point;
const StrId = geom.StrId;
const StrTable = geom.StrTable;
const report = @import("check").report;
const Difference = report.Difference;
const End = report.End;
const Measurement = report.Measurement;
const significant = @import("../lvs_result/places.zig").significant;
const json = @import("json.zig");
const writeString = json.writeString;
const writeChars = json.writeChars;

/// Why a layout transistor has no `w` and `l`, and the way out
/// (`Difference.What.bent_gate`).
pub const bent_gate = "its gate is not a rectangle between its source and drain, so its box gives no w or l; put `measure edges` on its `device` line";

/// The parts sentences are made of.
const Speaker = struct {
    w: *Writer,
    strings: *const StrTable,

    /// The device or net itself: no partner, or another model.
    fn node(s: Speaker, x: *const Difference, measured: Measurement, limit: Measurement) Writer.Error!void {
        const l = x.layout.model != null;
        const r = x.reference.model != null;
        if (l and r) {
            try s.both("", x, " is paired with ");
            return s.w.writeAll(", another model");
        }
        if (r and x.reference.name == null and x.reference.path != null) {
            const n = measured.exact();
            if (n == 1) try s.w.writeAll("the one device of reference ") else try s.w.print("none of the {d} devices of reference ", .{n});
            return s.w.print("{s} ({s}) has {s} partner", .{ s.strings.resolve(x.reference.path.?), s.strings.resolve(x.reference.model.?), if (n == 1) "no" else "a" });
        }
        const end, const side = if (l or x.layout.net != .none) .{ &x.layout, "layout" } else if (r or x.reference.net != .none) .{ &x.reference, "reference" } else {
            return s.w.print("a class holds {d} layout nodes against {d} reference nodes", .{ measured.exact(), limit.exact() });
        };
        const unnamed = end.model == null and end.net == .unnamed;
        try s.w.print("{s}{s} ", .{ if (unnamed) "an unnamed " else "", side });
        if (end.model != null) try s.device(end) else {
            if (unnamed) try s.w.writeAll("net") else try s.net(end.net);
            try s.cell(end);
        }
        try s.w.writeAll(" has no partner");
    }

    fn both(s: Speaker, before: []const u8, x: *const Difference, between: []const u8) Writer.Error!void {
        try s.w.print("{s}layout ", .{before});
        try s.device(&x.layout);
        try s.w.print("{s}reference ", .{between});
        try s.device(&x.reference);
    }

    /// `nfet`, `X1.M0 (nfet)`, `X1.M0 (nfet, 2 more merged)`, `nfet in cell inv`.
    fn device(s: Speaker, end: *const End) Writer.Error!void {
        const model = s.strings.resolve(end.model.?);
        const named = end.path != null or end.name != null;
        if (named) try s.name(end);
        try s.w.print("{s}{s}", .{ if (named) " (" else "", model });
        if (end.more != 0) try s.w.print("{s}{d} more merged", .{ if (named) ", " else " (", end.more });
        if (named or end.more != 0) try s.w.writeByte(')');
        try s.cell(end);
    }

    /// `X1.X2.M0`, or `X1.X2` for a placement kept whole.
    fn name(s: Speaker, end: *const End) Writer.Error!void {
        const own = if (end.name) |n| s.strings.resolve(n) else "";
        if (end.path) |p| try s.w.writeAll(s.strings.resolve(p));
        if (end.path != null and own.len != 0) try s.w.writeByte('.');
        try s.w.writeAll(own);
    }

    fn cell(s: Speaker, end: *const End) Writer.Error!void {
        if (end.cell) |c| try s.w.print(" in cell {s}", .{s.strings.resolve(c)});
    }

    fn net(s: Speaker, n: End.Net) Writer.Error!void {
        switch (n) {
            .none => unreachable, // the callers name only nets there are
            .unnamed => try s.w.writeAll("an unnamed net"),
            .named => |id| try s.w.print("net {s}", .{s.strings.resolve(id)}),
        }
    }

    fn role(s: Speaker, r: @FieldType(Difference.What, "terminal")) Writer.Error!void {
        switch (r) {
            .pin => |k| try s.w.print("pin {d}", .{k}),
            else => try s.w.writeAll(@tagName(r)),
        }
    }
};

/// `x` as one sentence with no full stop; `measured` and `limit` are the
/// row's.
pub fn writeText(w: *Writer, strings: *const StrTable, x: *const Difference, measured: Measurement, limit: Measurement) Writer.Error!void {
    const s: Speaker = .{ .w = w, .strings = strings };
    switch (x.what) {
        .node => return s.node(x, measured, limit),
        .terminal => |role| {
            try w.writeAll("the ");
            try s.role(role);
            const l = x.layout.net != .none;
            const r = x.reference.net != .none;
            if (!l and !r) {
                try s.both(" of ", x, " and of ");
                return w.writeAll(" are on different nets");
            }
            const ends = [2]*const End{ if (l) &x.layout else &x.reference, if (l) &x.reference else &x.layout };
            const sides = if (l) [2][]const u8{ "layout", "reference" } else [2][]const u8{ "reference", "layout" };
            try w.print(" of {s} ", .{sides[0]});
            try s.device(ends[0]);
            try w.writeAll(" is on ");
            try s.net(ends[0].net);
            try w.print(", {s} {s} ", .{ if (l and r) "of" else "where", sides[1] });
            try s.device(ends[1]);
            if (!l or !r) return w.writeAll(" has none");
            try w.writeAll(" on ");
            try s.net(ends[1].net);
        },
        .param => |name| {
            try w.writeAll(strings.resolve(name));
            if (measured.kind != .ratio) {
                // A value that is no finite number is not on the row.
                try s.both(" of ", x, " and of ");
                return w.writeAll(" do not compare: one is no finite number");
            }
            var a: [32]u8 = undefined;
            var b: [32]u8 = undefined;
            try w.print(" is {s} on layout ", .{significant(&a, measured.float())});
            try s.device(&x.layout);
            try w.print(", {s} on reference ", .{significant(&b, limit.float())});
            try s.device(&x.reference);
        },
        .unmeasured, .bent_gate => |name| {
            try w.writeAll("reference ");
            try s.device(&x.reference);
            try w.print(" states {s}, which layout ", .{strings.resolve(name)});
            try s.device(&x.layout);
            try w.writeAll(" does not measure");
            if (x.what == .bent_gate) try w.writeAll(": " ++ bent_gate);
        },
    }
}

/// The row's keys after its shapes, each with a leading comma. `box` is
/// `null` for a difference the layout has no end of.
pub fn writeJson(w: *Writer, strings: *const StrTable, grid: Grid, x: *const Difference, box: ?[2]Point) Writer.Error!void {
    if (box) |b| {
        try w.writeAll(",\"box\":{\"unit\":\"nm\"");
        for ([_][]const u8{ "x0", "y0", "x1", "y1" }, [_]geom.Dbu{ b[0].x, b[0].y, b[1].x, b[1].y }) |key, v| {
            try w.print(",\"{s}\":", .{key});
            try float.fixed6(w, grid.toLength(v).raw);
        }
        try w.writeByte('}');
    } else try w.writeAll(",\"box\":null");
    switch (x.what) {
        .node => {},
        .terminal => |role| {
            try w.writeAll(",\"terminal\":\"");
            try (Speaker{ .w = w, .strings = strings }).role(role);
            try w.writeByte('"');
        },
        .param, .unmeasured, .bent_gate => |name| {
            try w.writeAll(",\"parameter\":");
            try writeString(w, strings.resolve(name));
            if (x.what != .param) try w.writeAll(",\"measured_by_layout\":false");
        },
    }
    for ([_]*const End{ &x.layout, &x.reference }, [_][]const u8{ "layout", "reference" }) |end, key| {
        if (std.meta.eql(end.*, .{})) continue;
        try w.print(",\"{s}\":{{", .{key});
        try endJson(w, strings, end);
        try w.writeByte('}');
    }
}

// ---- private ----

/// `"device":"X1.M0","placement":"X1","model":"nfet","merged":2,"cell":"inv","net":"a"`,
/// each only where the end has one; an unnamed net is `null`.
fn endJson(w: *Writer, strings: *const StrTable, end: *const End) Writer.Error!void {
    var first = true;
    const own = if (end.name) |n| strings.resolve(n) else "";
    if (own.len != 0 or end.path != null) {
        try field(w, &first, "device");
        try w.writeByte('"');
        if (end.path) |p| try writeChars(w, strings.resolve(p));
        if (end.path != null and own.len != 0) try w.writeByte('.');
        try writeChars(w, own);
        try w.writeByte('"');
    }
    for ([_]?StrId{ end.path, end.model, end.cell }, [_][]const u8{ "placement", "model", "cell" }) |id, name| if (id) |v| {
        try field(w, &first, name);
        try writeString(w, strings.resolve(v));
    };
    if (end.more != 0) {
        try field(w, &first, "merged");
        try w.print("{d}", .{end.more});
    }
    switch (end.net) {
        .none => {},
        .unnamed => {
            try field(w, &first, "net");
            try w.writeAll("null");
        },
        .named => |id| {
            try field(w, &first, "net");
            try writeString(w, strings.resolve(id));
        },
    }
    assert(!first);
}

fn field(w: *Writer, first: *bool, name: []const u8) Writer.Error!void {
    if (!first.*) try w.writeByte(',');
    first.* = false;
    try w.print("\"{s}\":", .{name});
}
