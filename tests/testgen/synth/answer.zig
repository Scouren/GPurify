//! The answer side of a synthetic layout: the rule kinds it injects, the
//! deck's limits, and the comparison of a checker's findings against the
//! injected markers as two sorted name lists. In: markers (kind and box per
//! row) and findings (rule id and point per row). Out: one name per row,
//! `<rule> in [xlo,ylo xhi,yhi]` for a finding inside a marker of its rule
//! and `<rule> stray at (x,y)` for one outside every marker, so a missed,
//! doubled or stray finding shows as a difference between the lists.
//!
//! Contents:
//! - `pub const Kind = enum`, `Kind.rule(k: Kind) []const u8`, `Kind.fromRule(rule: []const u8) ?Kind`
//! - `pub const limit_width`, `pub const limit_space`, `pub const limit_enclosure`, `pub const limit_area`,
//!   `pub const density_min`, `pub const density_max`
//! - `pub const Found = struct { rule, at }`
//! - `pub const Markers = struct { kind, box }`
//! - `pub fn localOnly(arena: Allocator, kind: []const Kind, box: []const Bbox) Allocator.Error!Markers`
//! - `pub fn markerOf(kind: []const Kind, box: []const Bbox, rule: []const u8, x: i64, y: i64) ?u32`
//! - `pub fn expectedNames(arena: Allocator, kind: []const Kind, box: []const Bbox) Allocator.Error![]const []const u8`
//! - `pub fn foundNames(arena: Allocator, kind: []const Kind, box: []const Bbox, found: Found) Allocator.Error![]const []const u8`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const Bbox = @import("geom").Bbox;

/// The rule kinds a defect injects, one deck rule each.
pub const Kind = enum(u8) {
    width,
    space,
    enclosure,
    area,
    density_low,
    density_high,

    /// The deck's rule id, which is also KLayout's category.
    pub fn rule(k: Kind) []const u8 {
        return rule_ids[@backingInt(k)];
    }

    /// The kind whose rule id is `rule`; null for any other id.
    pub fn fromRule(rule_id: []const u8) ?Kind {
        for (rule_ids, 0..) |id, k| if (std.mem.eql(u8, id, rule_id)) return @fromBackingInt(@intCast(k));
        return null;
    }
};

/// The deck's limits, in nm, nm² and fractions: the background clears each
/// with margin and every defect breaks one.
pub const limit_width: i32 = 100;
pub const limit_space: i32 = 100;
pub const limit_enclosure: i32 = 20;
pub const limit_area: i64 = 40_000;
pub const density_min: f64 = 0.08;
pub const density_max: f64 = 0.5;

/// A checker's findings, one row each: the rule id and the report point,
/// in nm. Both slices have one length.
pub const Found = struct { rule: []const []const u8, at: []const [2]i64 };

/// A list of markers: one kind and one box each.
pub const Markers = struct { kind: []const Kind, box: []const Bbox };

const rule_ids = [_][]const u8{ "m1.width", "m1.space", "v1.m1.enclosure", "m1.area", "m1.density.min", "m1.density.max" };

/// The markers of the four local rules (`scripts.localDeckText`'s): the
/// density markers dropped, the rest in order.
pub fn localOnly(arena: Allocator, kind: []const Kind, box: []const Bbox) Allocator.Error!Markers {
    assert(kind.len == box.len);
    var k: std.ArrayList(Kind) = .empty;
    var b: std.ArrayList(Bbox) = .empty;
    for (kind, box) |mk, mb| if (mk != .density_low and mk != .density_high) {
        try k.append(arena, mk);
        try b.append(arena, mb);
    };
    assert(k.items.len <= kind.len);
    return .{ .kind = k.items, .box = b.items };
}

/// The first marker of rule `rule` whose box holds `(x, y)`, bounds
/// included; null when none does.
pub fn markerOf(kind: []const Kind, box: []const Bbox, rule: []const u8, x: i64, y: i64) ?u32 {
    assert(kind.len == box.len);
    const k = Kind.fromRule(rule) orelse return null;
    for (kind, box, 0..) |mk, b, i| {
        if (mk == k and b.xlo <= x and x <= b.xhi and b.ylo <= y and y <= b.yhi) return @intCast(i);
    }
    return null;
}

/// One name per marker, sorted.
pub fn expectedNames(arena: Allocator, kind: []const Kind, box: []const Bbox) Allocator.Error![]const []const u8 {
    assert(kind.len == box.len);
    const names = try arena.alloc([]const u8, kind.len);
    for (names, kind, box) |*n, k, b| n.* = try markerName(arena, k, b);
    std.mem.sort([]const u8, names, {}, lessThan);
    return names;
}

/// One name per finding, sorted: its marker's name when it lies in one of
/// its rule's markers, else a stray name carrying its point.
pub fn foundNames(arena: Allocator, kind: []const Kind, box: []const Bbox, found: Found) Allocator.Error![]const []const u8 {
    assert(found.rule.len == found.at.len);
    const names = try arena.alloc([]const u8, found.rule.len);
    for (names, found.rule, found.at) |*n, rule, at| {
        n.* = if (markerOf(kind, box, rule, at[0], at[1])) |m|
            try markerName(arena, kind[m], box[m])
        else
            try std.fmt.allocPrint(arena, "{s} stray at ({d},{d})", .{ rule, at[0], at[1] });
    }
    std.mem.sort([]const u8, names, {}, lessThan);
    return names;
}

// ---- private ----

fn markerName(arena: Allocator, k: Kind, b: Bbox) Allocator.Error![]const u8 {
    return std.fmt.allocPrint(arena, "{s} in [{d},{d} {d},{d}]", .{ k.rule(), b.xlo, b.ylo, b.xhi, b.yhi });
}

fn lessThan(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.order(u8, a, b) == .lt;
}
