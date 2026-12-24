//! Which rows of a text report say what others said already. Two circuits
//! that are no one design, or one error in an array whose lines carry no
//! name, differ in as many rows as they have devices. In: a report's LVS
//! rows, in its order. Out: whether each is listed, the first
//! `max_listed` of a kind being so, and for each kind how many more there
//! are and where the first of those lies. A kind is the rule, what of the
//! two ends differs, and either end's model. Nothing is left out in JSON.
//!
//! Six questions:
//! 1. In/out: a row's `Difference` → a yes or no, then a row per kind.
//! 2. How many: a handful of kinds, seven rules by a deck's models and
//!    parameters; `max_kinds` of them, and rows of any further kind are
//!    all listed.
//! 3. How wide: 64 bytes a kind, on the writer's stack.
//! 4. Access: a scan for each row.
//! 5. Lifetime: one `writeViolations`.
//! 6. Parallel: none.
//!
//! Contents:
//! - `pub const max_listed: u32`, `pub const max_kinds: usize`
//! - `pub const Alike = struct`, `Alike.lists(a: *Alike, rule: StrId, x: *const Difference, at: ?Point) bool`,
//!   `Alike.writeText(a: *const Alike, w: *std.Io.Writer, strings: *const StrTable, grid: Grid) std.Io.Writer.Error!void`

const std = @import("std");
const Writer = std.Io.Writer;
const geom = @import("geom");
const float = geom.float;
const Grid = geom.Grid;
const Point = geom.Point;
const StrId = geom.StrId;
const StrTable = geom.StrTable;
const Difference = @import("check").report.Difference;

/// Rows of one kind a text report lists.
pub const max_listed: u32 = 20;

pub const max_kinds: usize = 128;

pub const Alike = struct {
    kinds: [max_kinds]Kind = undefined,
    len: usize = 0,

    const Kind = struct {
        rule: StrId,
        what: Difference.What,
        models: [2]?StrId,
        /// Which ends are nets, of no model.
        nets: [2]bool,
        seen: u32 = 0,
        /// The first row left out, when the layout has an end of it.
        at: ?Point = null,
    };

    /// Counts a row that says `x` at `at`, and whether it is listed.
    pub fn lists(a: *Alike, rule: StrId, x: *const Difference, at: ?Point) bool {
        const models = [2]?StrId{ x.layout.model, x.reference.model };
        const nets = [2]bool{ models[0] == null and x.layout.net != .none, models[1] == null and x.reference.net != .none };
        const kind = for (a.kinds[0..a.len]) |*k| {
            if (k.rule == rule and std.meta.eql(k.what, x.what) and std.meta.eql(k.models, models) and std.meta.eql(k.nets, nets)) break k;
        } else kind: {
            if (a.len == max_kinds) return true;
            a.kinds[a.len] = .{ .rule = rule, .what = x.what, .models = models, .nets = nets };
            a.len += 1;
            break :kind &a.kinds[a.len - 1];
        };
        kind.seen += 1;
        if (kind.seen == max_listed + 1) kind.at = at;
        return kind.seen <= max_listed;
    }

    /// A line for each kind with rows left out, under one that says how many
    /// those are; nothing when there is none.
    pub fn writeText(a: *const Alike, w: *Writer, strings: *const StrTable, grid: Grid) Writer.Error!void {
        var left: u64 = 0;
        for (a.kinds[0..a.len]) |*k| left += k.seen -| max_listed;
        if (left == 0) return;
        try w.print("rows left out here, all in the JSON report: {d}\n", .{left});
        for (a.kinds[0..a.len]) |*k| {
            if (k.seen <= max_listed) continue;
            try w.print("  {s}: {d} more", .{ strings.resolve(k.rule), k.seen - max_listed });
            switch (k.what) {
                .node => {},
                .terminal => |role| if (role == .pin) try w.print(", pin {d} of", .{role.pin}) else try w.print(", {t} of", .{role}),
                .param, .unmeasured, .bent_gate => |name| try w.print(", {s} of", .{strings.resolve(name)}),
            }
            var comma = k.what == .node;
            for (k.models, k.nets, [_][]const u8{ "layout", "reference" }) |model, net, side| {
                if (model == null and !net) continue;
                try w.print("{s} {s} {s}", .{ if (comma) "," else "", side, if (model) |m| strings.resolve(m) else "nets" });
                comma = true;
            }
            if (k.at) |at| {
                try w.writeAll(", the first at (");
                try float.display(w, grid.toLength(at.x).raw);
                try w.writeAll(" nm, ");
                try float.display(w, grid.toLength(at.y).raw);
                try w.writeAll(" nm)");
            }
            try w.writeByte('\n');
        }
    }
};

comptime {
    std.debug.assert(@sizeOf(Alike.Kind) <= 64);
}

// ---- tests ----

test "the first rows of a kind are listed and the rest counted, with the place of the first of those" {
    // Oracle: by hand. Rows of two kinds in turn, one kind `max_listed` long
    // and the other three longer, at x = 0, 1000, ... : the 21st of the
    // second lies at 41000 dbu, which is 41000 nm on a 1 nm grid. A size
    // that differs is another kind than a missing device of the model, and
    // past `max_kinds` kinds every row is listed.
    const gpa = std.testing.allocator;
    var strings: StrTable = .empty;
    defer strings.deinit(gpa);
    const rule = try strings.intern(gpa, "lvs.unpaired_device");
    const nch = try strings.intern(gpa, "nch");
    const pch = try strings.intern(gpa, "pch");
    var alike: Alike = .{};
    for (0..2 * (max_listed + 3)) |i| {
        const second = i % 2 == 1;
        if (!second and i / 2 >= max_listed) continue;
        const x: Difference = .{ .layout = .{ .model = if (second) pch else nch }, .reference = .{ .model = if (second) nch else null } };
        const at: Point = .{ .x = @intCast(i * 1000), .y = 0 };
        try std.testing.expectEqual(i / 2 < max_listed, alike.lists(rule, &x, at));
    }
    try std.testing.expect(alike.lists(rule, &.{ .what = .{ .param = nch }, .layout = .{ .model = pch }, .reference = .{ .model = nch } }, null));
    try std.testing.expectEqual(@as(usize, 3), alike.len);
    var out: Writer.Allocating = .init(gpa);
    defer out.deinit();
    try alike.writeText(&out.writer, &strings, try Grid.init(1000));
    try std.testing.expectEqualStrings(
        \\rows left out here, all in the JSON report: 3
        \\  lvs.unpaired_device: 3 more, layout pch, reference nch, the first at (41000 nm, 0 nm)
        \\
    , out.written());

    // Nets go by side, a size and a terminal by name, with no place where
    // the layout has no end.
    var others: Alike = .{};
    for (0..max_listed + 1) |_| {
        _ = others.lists(rule, &.{ .reference = .{ .net = .unnamed } }, null);
        _ = others.lists(rule, &.{ .layout = .{ .net = .{ .named = nch } } }, .{ .x = 5, .y = -5 });
        _ = others.lists(rule, &.{ .what = .{ .param = pch }, .layout = .{ .model = nch }, .reference = .{ .model = nch } }, .{ .x = 0, .y = 0 });
        _ = others.lists(rule, &.{ .what = .{ .terminal = .gate }, .layout = .{ .model = nch, .net = .unnamed }, .reference = .{ .model = nch } }, .{ .x = 0, .y = 0 });
    }
    out.clearRetainingCapacity();
    try others.writeText(&out.writer, &strings, try Grid.init(1000));
    try std.testing.expectEqualStrings(
        \\rows left out here, all in the JSON report: 4
        \\  lvs.unpaired_device: 1 more, reference nets
        \\  lvs.unpaired_device: 1 more, layout nets, the first at (5 nm, -5 nm)
        \\  lvs.unpaired_device: 1 more, pch of layout nch, reference nch, the first at (0 nm, 0 nm)
        \\  lvs.unpaired_device: 1 more, gate of layout nch, reference nch, the first at (0 nm, 0 nm)
        \\
    , out.written());

    var few: Alike = .{};
    for (0..max_kinds) |i| try std.testing.expect(few.lists(@fromBackingInt(@intCast(i)), &.{}, null));
    for (0..2 * max_listed) |_| try std.testing.expect(few.lists(@fromBackingInt(max_kinds), &.{}, null));
    out.clearRetainingCapacity();
    try few.writeText(&out.writer, &strings, try Grid.init(1000));
    try std.testing.expectEqualStrings("", out.written());
}
