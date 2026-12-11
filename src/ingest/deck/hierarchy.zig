//! Hierarchy controls (D57): how the deck asks rules and cells to be
//! processed, flat or by hierarchy, and which cells are black or gray
//! boxes. The deck states them and the compiled deck stores them; the run
//! honours the whole-run mode (its DRC per cell, `gpurify.hier_drc`), and
//! refuses a deck whose rule or cell controls ask for more (`refusal`),
//! never ignoring one. This table is all the deck and the engine share.
//! The language: docs/src/reference/deck/hierarchy.md.
//!
//! Contents:
//! - `pub const Mode`, `pub const Treatment`, `pub const max_controls`
//! - `pub const HierarchySource = struct` (names, as written)
//! - `pub const Hierarchy = struct` (compiled: rule ids interned),
//!   `Hierarchy.count(h: *const Hierarchy) usize`
//! - `pub fn lower(arena: Allocator, src: *const HierarchySource, strings: *StrTable, gpa: Allocator) Allocator.Error!Hierarchy`
//! - `pub fn refusal(arena: Allocator, h: *const Hierarchy, strings: *const StrTable) Allocator.Error!?[]const u8`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const StrId = geom.StrId;
const StrTable = geom.StrTable;

/// How rules are processed: over the flattened layout, or cell by cell
/// with each cell's result reused where it is placed.
pub const Mode = enum(u8) { flat, hierarchical };

/// How a cell's contents are read: flattened into their parent, left out
/// (`black_box`: the cell's own shapes are not checked, its placement's
/// surroundings are), or kept at their boundary (`gray_box`: only what
/// lies within the interaction distance of the cell's edge is checked).
pub const Treatment = enum(u8) { flat, black_box, gray_box };

/// The most rule and cell controls one deck states, each list.
pub const max_controls = 1 << 16;

/// The controls as written: the deck-wide mode, then per rule, then per
/// cell pattern, each row once. Lists grow in the parse arena.
pub const HierarchySource = struct {
    mode: ?Mode = null,
    rule: std.ArrayList([]const u8) = .empty,
    rule_mode: std.ArrayList(Mode) = .empty,
    /// Whole-name patterns, `*` any run of characters and `?` one.
    cell: std.ArrayList([]const u8) = .empty,
    cell_treatment: std.ArrayList(Treatment) = .empty,
};

/// The compiled controls, one column per field; `rule` and `rule_mode`
/// are parallel, and `cell` and `cell_treatment`. Empty: the deck states
/// none, and checks run flat as they always have.
pub const Hierarchy = struct {
    mode: ?Mode = null,
    rule: []const StrId = &.{},
    rule_mode: []const Mode = &.{},
    cell: []const []const u8 = &.{},
    cell_treatment: []const Treatment = &.{},

    /// How many controls the deck states.
    pub fn count(h: *const Hierarchy) usize {
        assert(h.rule.len == h.rule_mode.len);
        assert(h.cell.len == h.cell_treatment.len);
        return @intFromBool(h.mode != null) + h.rule.len + h.cell.len;
    }
};

/// `src` with each rule id interned into `strings` (allocating with
/// `gpa`), the columns in `arena`.
pub fn lower(arena: Allocator, src: *const HierarchySource, strings: *StrTable, gpa: Allocator) Allocator.Error!Hierarchy {
    assert(src.rule.items.len == src.rule_mode.items.len and src.rule.items.len <= max_controls);
    assert(src.cell.items.len == src.cell_treatment.items.len and src.cell.items.len <= max_controls);
    const rule = try arena.alloc(StrId, src.rule.items.len);
    for (src.rule.items, rule) |name, *id| id.* = try strings.intern(gpa, name);
    return .{
        .mode = src.mode,
        .rule = rule,
        .rule_mode = try arena.dupe(Mode, src.rule_mode.items),
        .cell = try arena.dupe([]const u8, src.cell.items),
        .cell_treatment = try arena.dupe(Treatment, src.cell_treatment.items),
    };
}

/// Why a run of a deck with `h` must refuse its checks, or null when the
/// engine does what `h` asks (no control, the whole-run mode, or rule and
/// cell controls that are all `flat`). The message names the first
/// control the engine cannot honour.
pub fn refusal(arena: Allocator, h: *const Hierarchy, strings: *const StrTable) Allocator.Error!?[]const u8 {
    assert(h.rule.len == h.rule_mode.len and h.cell.len == h.cell_treatment.len);
    const why = "; this build chooses flat or hierarchical for the whole run only, so it refuses the deck's checks rather than ignore the control";
    for (h.rule, h.rule_mode) |id, mode| if (mode == .hierarchical) {
        return try std.fmt.allocPrint(arena, "the deck states `hierarchy rule {s} hierarchical`{s}", .{ strings.resolve(id), why });
    };
    for (h.cell, h.cell_treatment) |pattern, t| if (t != .flat) {
        return try std.fmt.allocPrint(arena, "the deck states `hierarchy cell \"{s}\" {t}`{s}", .{ pattern, t, why });
    };
    return null;
}

// ---- tests ----

test "only the whole-run mode and flat controls leave nothing to refuse" {
    // Oracle: hand-worked cases of the rule stated in the doc comment: no
    // control, the whole-run mode either way, or only `flat` rule and cell
    // controls, is null; each non-flat rule or cell control is a message
    // naming that statement.
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var strings: StrTable = .empty;
    defer strings.deinit(std.testing.allocator);
    const r1 = try strings.intern(std.testing.allocator, "m1.s");
    try std.testing.expect(try refusal(a, &.{}, &strings) == null);
    try std.testing.expect(try refusal(a, &.{ .mode = .flat, .rule = &.{r1}, .rule_mode = &.{.flat}, .cell = &.{"pad*"}, .cell_treatment = &.{.flat} }, &strings) == null);
    try std.testing.expect(try refusal(a, &.{ .mode = .hierarchical, .rule = &.{r1}, .rule_mode = &.{.flat} }, &strings) == null);
    const by_rule = (try refusal(a, &.{ .rule = &.{r1}, .rule_mode = &.{.hierarchical} }, &strings)).?;
    try std.testing.expect(std.mem.startsWith(u8, by_rule, "the deck states `hierarchy rule m1.s hierarchical`"));
    const by_cell = (try refusal(a, &.{ .cell = &.{"pad*"}, .cell_treatment = &.{.gray_box} }, &strings)).?;
    try std.testing.expect(std.mem.startsWith(u8, by_cell, "the deck states `hierarchy cell \"pad*\" gray_box`"));
    try std.testing.expectEqual(3, (Hierarchy{ .mode = .flat, .rule = &.{r1}, .rule_mode = &.{.flat}, .cell = &.{"x"}, .cell_treatment = &.{.black_box} }).count());
}
