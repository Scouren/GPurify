//! Named check recipes (D56): `recipe <name> { <rule id or glob> ... }`, a
//! set of the deck's rules a run may select by name. In: the recipes as
//! written (`RecipeSource`) and the deck's rule ids. Out: the lowered table,
//! each recipe's rules expanded in deck order (`Recipes`), which a run reads
//! to record every other rule as not selected. The language:
//! docs/src/reference/deck/recipes.md.
//!
//! Contents:
//! - `pub const RecipeSource = struct`, `pub const max_recipes`, `pub const max_patterns`
//! - `pub const Recipes = struct`, `Recipes.find(r: *const Recipes, strings: *const StrTable, name: []const u8) ?[]const StrId`,
//!   `Recipes.len(r: *const Recipes) u32`
//! - `pub fn expand(arena: Allocator, gpa: Allocator, recipes: []const RecipeSource, rule_ids: []const StrId, strings: *StrTable) Error!Recipes`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const StrId = geom.StrId;
const StrTable = geom.StrTable;
const globMatches = @import("../glob.zig").globMatches;

/// Recipes one deck states.
pub const max_recipes = 256;

/// Ids and globs one recipe lists.
pub const max_patterns = 4096;

/// One `recipe` statement as written: its name and its rule ids and globs
/// (`*` any run of characters, `?` one), in the order written.
pub const RecipeSource = struct {
    name: []const u8,
    patterns: []const []const u8,
};

/// The deck's recipes, lowered: recipe `k` is `name[k]`, its rules
/// `rules[start[k]..start[k + 1]]` in deck order, each once.
pub const Recipes = struct {
    name: []const StrId = &.{},
    start: []const u32 = &.{0},
    rules: []const StrId = &.{},

    pub fn len(r: *const Recipes) u32 {
        assert(r.start.len == r.name.len + 1);
        return @intCast(r.name.len);
    }

    /// The rules of the recipe named `name`, or null when the deck states
    /// none by that name.
    pub fn find(r: *const Recipes, strings: *const StrTable, name: []const u8) ?[]const StrId {
        assert(r.start.len == r.name.len + 1);
        const id = strings.get(name) orelse return null;
        for (r.name, 0..) |n, k| if (n == id) return r.rules[r.start[k]..r.start[k + 1]];
        return null;
    }
};

/// What lowering a recipe refuses: a name stated twice, or a pattern that
/// matches no rule (the parser reports both with a code; a source built in
/// code reaches them here).
pub const Error = Allocator.Error || error{ RecipeTwice, NoRule };

/// Each recipe's patterns matched against `rule_ids` (the deck's rules, in
/// deck order), names and rules interned in `strings`.
pub fn expand(arena: Allocator, gpa: Allocator, recipes: []const RecipeSource, rule_ids: []const StrId, strings: *StrTable) Error!Recipes {
    assert(recipes.len <= max_recipes);
    const names = try arena.alloc(StrId, recipes.len);
    const start = try arena.alloc(u32, recipes.len + 1);
    var rules: std.ArrayList(StrId) = .empty;
    start[0] = 0;
    for (recipes, names, 0..) |r, *name, k| {
        assert(r.patterns.len <= max_patterns);
        name.* = try strings.intern(gpa, r.name);
        for (names[0..k]) |before| if (before == name.*) return error.RecipeTwice;
        const first = rules.items.len;
        for (r.patterns) |pattern| {
            var matched = false;
            for (rule_ids) |id| {
                if (!globMatches(pattern, strings.resolve(id))) continue;
                matched = true;
                if (std.mem.indexOfScalar(StrId, rules.items[first..], id) == null) try rules.append(arena, id);
            }
            if (!matched) return error.NoRule;
        }
        // Deck order, whatever order the patterns matched in.
        const mine = rules.items[first..];
        std.mem.sortUnstable(StrId, mine, rule_ids, deckOrder);
        start[k + 1] = @intCast(rules.items.len);
    }
    return .{ .name = names, .start = start, .rules = rules.items };
}

// ---- private ----

fn deckOrder(ids: []const StrId, a: StrId, b: StrId) bool {
    return std.mem.indexOfScalar(StrId, ids, a).? < std.mem.indexOfScalar(StrId, ids, b).?;
}
