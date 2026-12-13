//! The settings a comparison ran under, one row per control: its name,
//! its value as text, and where the value came from (the deck, a command
//! line flag, or the default). In: the deck's `lvs` controls, the compare
//! options, the run's mode. Out: `Settings` rows in a fixed order, every
//! control listed whether set or not, so two reports diff row for row
//! (gap report L31).
//!
//! Contents:
//! - `pub const Source = enum(u8)`, `pub const Settings = struct`, `Settings.len(s: *const Settings) u32`
//! - `pub fn settingsInto(arena: Allocator, controls: *const LvsControls, options: lvs.CompareOptions, early: bool, strings: *const StrTable, out: *Settings) Allocator.Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const Writer = std.Io.Writer;
const geom = @import("geom");
const StrId = geom.StrId;
const StrTable = geom.StrTable;
const float = geom.float;
const LvsControls = @import("ingest").deck.LvsControls;
const lvs = @import("check").lvs;
const places = @import("places.zig");

/// Where a setting's value came from.
pub const Source = enum(u8) { deck, flag, default };

/// One row per control, in `settingsInto`'s order.
pub const Settings = struct {
    name: std.ArrayList([]const u8) = .empty,
    value: std.ArrayList([]const u8) = .empty,
    source: std.ArrayList(Source) = .empty,

    pub fn len(s: *const Settings) u32 {
        return @intCast(s.name.items.len);
    }
};

/// One settings table being filled.
const Rows = struct {
    arena: Allocator,
    strings: *const StrTable,
    out: *Settings,

    fn row(r: *Rows, name: []const u8, value: []const u8, source: Source) Allocator.Error!void {
        try r.out.name.append(r.arena, name);
        try r.out.value.append(r.arena, value);
        try r.out.source.append(r.arena, source);
    }

    fn print(r: *Rows, comptime fmt: []const u8, args: anytype) Allocator.Error![]const u8 {
        return std.fmt.allocPrint(r.arena, fmt, args);
    }

    fn number(r: *Rows, v: f64) Allocator.Error![]const u8 {
        var text: Writer.Allocating = .init(r.arena);
        float.display(&text.writer, v) catch return error.OutOfMemory;
        return text.written();
    }

    fn names(r: *Rows, name: []const u8, ids: []const StrId) Allocator.Error!void {
        var resolved: std.ArrayList([]const u8) = try .initCapacity(r.arena, ids.len);
        for (ids) |id| resolved.appendAssumeCapacity(r.strings.resolve(id));
        try r.texts(name, resolved.items);
    }

    /// A list, comma-separated as stated, `none` when empty.
    fn texts(r: *Rows, name: []const u8, items: []const []const u8) Allocator.Error!void {
        if (items.len == 0) return r.row(name, "none", .default);
        const joined = try std.mem.join(r.arena, ", ", items);
        try r.row(name, joined, .deck);
    }
};

/// Appends every control's row to `out` (empty on entry). A deck list
/// left empty, a switch left off and an absent bound are the default.
pub fn settingsInto(arena: Allocator, controls: *const LvsControls, options: lvs.CompareOptions, early: bool, strings: *const StrTable, out: *Settings) Allocator.Error!void {
    assert(out.len() == 0);
    var r: Rows = .{ .arena = arena, .strings = strings, .out = out };
    try r.row("mode", if (early) "early" else "full", if (early) .flag else .default);
    try r.row("max_rounds", try r.print("{d}", .{options.max_rounds}), .default);
    try r.row("tolerance default", if (controls.default_tolerance) |t| try r.number(t) else "none", if (controls.default_tolerance == null) .default else .deck);
    for (controls.tolerance) |t| {
        const name = try r.print("tolerance {s} {s}", .{ strings.resolve(t.model), strings.resolve(t.param) });
        var text: Writer.Allocating = .init(arena);
        float.display(&text.writer, t.relative) catch return error.OutOfMemory;
        text.writer.writeAll(" relative, ") catch return error.OutOfMemory;
        float.display(&text.writer, t.stated) catch return error.OutOfMemory;
        text.writer.writeAll(" absolute") catch return error.OutOfMemory;
        try r.row(name, text.written(), .deck);
    }
    inline for (.{ "ports_by_name", "relaxed", "split_gates", "recognize_gates" }) |f| {
        const on = @field(controls, f);
        try r.row(f, if (on) "on" else "off", if (on) .deck else .default);
    }
    try r.names("ignore", controls.ignore);
    try r.names("ignore_shorted", controls.ignore_shorted);
    try r.names("asymmetric", controls.asymmetric);
    try r.names("supply", controls.supply);
    // Early boxes every placed cell in place of the deck's list.
    if (early) try r.row("blackbox", "every placed cell", .flag) else try r.texts("blackbox", controls.blackbox);
    try r.texts("connect_implicit", controls.connect_implicit);
    var filters: std.ArrayList([]const u8) = .empty;
    for (controls.filter_unused) |f| try filters.append(arena, f.name());
    try r.texts("filter_unused", filters.items);
    var pairs: std.ArrayList([]const u8) = .empty;
    for (controls.ignore_parameter) |p| try pairs.append(arena, try r.print("{s} {s}", .{ strings.resolve(p.model), strings.resolve(p.param) }));
    try r.texts("ignore_parameter", pairs.items);
    pairs = .empty;
    for (controls.permute) |p| try pairs.append(arena, try r.print("{s} {d} {d}", .{ strings.resolve(p.model), p.a, p.b }));
    try r.texts("permute", pairs.items);
    pairs = .empty;
    for (controls.same_nets) |p| try pairs.append(arena, try r.print("{s} {s}", .{ strings.resolve(p.layout), strings.resolve(p.reference) }));
    try r.texts("same_nets", pairs.items);
    try r.row("connect_explicit", try r.print("{d} groups", .{controls.connect_explicit.len}), if (controls.connect_explicit.len == 0) .default else .deck);
    try r.row("max_res", if (controls.max_res) |v| try r.number(v) else "none", if (controls.max_res == null) .default else .deck);
    try r.row("min_caps", if (controls.min_caps) |v| try r.number(v) else "none", if (controls.min_caps == null) .default else .deck);
    try r.row("report limit per class", try r.print("{d}", .{places.max_listed_per_class}), .default);
    try r.row("report placements per entry", try r.print("{d}", .{places.max_listed_paths}), .default);
    // Rows a deck comparing flat never states, so its report is unchanged.
    if (controls.hierarchical) {
        try r.row("hierarchical", "on", .deck);
        var cells: std.ArrayList([]const u8) = .empty;
        for (controls.same_cells) |c| try cells.append(arena, try r.print("{s} {s}", .{ c.layout, c.reference }));
        try r.texts("same_cells", cells.items);
    }
    assert(out.name.items.len == out.value.items.len and out.value.items.len == out.source.items.len);
}
