//! The command line's selection against a loaded layout (gap report S12).
//! In: the `--rule` and `--skip-rule` names, the `--area` window in um, the
//! loaded deck and grid, and after the run its outputs. Out: the deck rule
//! ids the run is not to run (`RunOptions.deselected`), the window on the
//! grid, and the outputs with every finding that does not touch the window
//! withdrawn (the rule records keep the whole run's counts). A name the deck does not define, or one
//! the command checks no domain of, and a window off the grid are refused
//! before any check runs.
//!
//! A finding touches the window when its marker's bounding box (every
//! point of its edges, polygon or box) meets the closed window, or, for a
//! finding whose marker is its location, when that point lies in it. Every
//! rule runs on the whole layout first, so a finding at the window's edge
//! is the finding the whole run reports.
//!
//! Contents:
//! - `pub const Error = error{ Refused, OutOfMemory }`
//! - `pub fn deselectedOf(arena: Allocator, loaded: *const gpurify.Loaded, checks: gpurify.Checks, selection: args.Selection, why: *[]const u8) Error![]const StrId`
//! - `pub fn checkRecipe(arena: Allocator, loaded: *const gpurify.Loaded, recipe: ?[]const u8, rules: []const []const u8, why: *[]const u8) Error!void`
//! - `pub fn windowOf(arena: Allocator, grid: Grid, area_um: [4]f64, why: *[]const u8) Error!Bbox`
//! - `pub fn keepWindow(arena: Allocator, out: *gpurify.Outputs, window: Bbox) Allocator.Error!u32`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const gpurify = @import("gpurify");
const geom = @import("geom");
const StrId = geom.StrId;
const Grid = geom.Grid;
const Bbox = geom.Bbox;
const args = @import("args.zig");

/// `Refused`: `why` (in the arena) says which name or corner and why.
pub const Error = error{ Refused, OutOfMemory };

/// How far from a grid point, in grid units, a corner read from decimal um
/// may land: some ulps of reading and scaling it, far below one unit even
/// at `max_abs_dbu`.
const grid_slack = .{ .absolute = 1e-6, .relative = 1e-14 };

/// The deck rules and `unwritten` lines the run does not select, ascending:
/// with `--rule`, every one of the deck's not named; and every `--skip-rule`. Empty when neither
/// is given. A name no rule of the deck has, or a rule of a domain
/// `checks` does not run (an ERC rule under `drc`), is refused.
pub fn deselectedOf(arena: Allocator, loaded: *const gpurify.Loaded, checks: gpurify.Checks, selection: args.Selection, why: *[]const u8) Error![]const StrId {
    if (selection.rules.len == 0 and selection.skip_rules.len == 0) return &.{};
    const deck = &loaded.deck;
    var named: std.ArrayList(StrId) = .empty;
    var skipped: std.ArrayList(StrId) = .empty;
    for ([_][]const []const u8{ selection.rules, selection.skip_rules }, [_]*std.ArrayList(StrId){ &named, &skipped }, [_][]const u8{ "--rule", "--skip-rule" }) |names, ids, flag| {
        for (names) |name| {
            const id = loaded.strings.get(name) orelse return refuse(arena, why, "{s} {s}: the deck has no rule of that name", .{ flag, name });
            if (unwrittenOf(deck, id)) |what| {
                const runs = switch (what) {
                    .rules => checks.drc,
                    .devices => checks.erc or checks.lvs or checks.pex,
                };
                if (!runs) return refuse(arena, why, "{s} {s}: names {t} the deck leaves unwritten, and this command reads none", .{ flag, name, what });
                try ids.append(arena, id);
                continue;
            }
            const known = for (deck.provenance.items) |p| (if (p.id == id) break true) else false;
            if (!known) return refuse(arena, why, "{s} {s}: the deck has no rule of that name", .{ flag, name });
            const drc = isDrc(deck, id);
            if (drc and !checks.drc) return refuse(arena, why, "{s} {s}: a DRC rule, and this command runs no DRC", .{ flag, name });
            if (!drc and !checks.erc) return refuse(arena, why, "{s} {s}: an ERC rule, and this command runs no ERC", .{ flag, name });
            try ids.append(arena, id);
        }
    }
    var out: std.ArrayList(StrId) = .empty;
    for (deck.provenance.items) |p| {
        const unasked = named.items.len > 0 and std.mem.findScalar(StrId, named.items, p.id) == null;
        if (unasked or std.mem.findScalar(StrId, skipped.items, p.id) != null) try out.append(arena, p.id);
    }
    for (deck.deck.unwritten) |u| {
        const unasked = named.items.len > 0 and std.mem.findScalar(StrId, named.items, u.id) == null;
        if (unasked or std.mem.findScalar(StrId, skipped.items, u.id) != null) try out.append(arena, u.id);
    }
    std.mem.sortUnstable(StrId, out.items, {}, idLess);
    assert(out.items.len <= deck.provenance.items.len + deck.deck.unwritten.len);
    return out.items;
}

/// Refuses a `--recipe` the deck does not state (E3404) and a `--rule`
/// its recipe does not hold: the recipe's rules run, and `--rule` and
/// `--skip-rule` narrow them, never widen them (`RunOptions.recipe`).
/// Call after `deselectedOf`, which refuses a name the deck has no rule of.
pub fn checkRecipe(arena: Allocator, loaded: *const gpurify.Loaded, recipe: ?[]const u8, rules: []const []const u8, why: *[]const u8) Error!void {
    const name = recipe orelse return;
    const held = loaded.deck.deck.recipes.find(&loaded.strings, name) orelse
        return refuse(arena, why, "--recipe {s}: E3404: the deck states no recipe `{s}`", .{ name, name });
    for (rules) |rule| {
        const id = loaded.strings.get(rule) orelse unreachable; // deselectedOf refused it
        if (std.mem.findScalar(StrId, held, id) == null)
            return refuse(arena, why, "--rule {s}: the recipe `{s}` does not hold it, and --rule narrows a recipe", .{ rule, name });
    }
    assert(held.len > 0 or rules.len == 0);
}

/// The `--area` corners on `grid`, or refused naming the corner that is
/// off it or out of range. A corner is on the grid when it lies within
/// `grid_slack` of a grid point: a decimal in um is read into a binary
/// float, so `1.001` um is 1000.9999999999999 grid units on a 1 nm grid,
/// and exactness would refuse what the user typed exactly.
pub fn windowOf(arena: Allocator, grid: Grid, area_um: [4]f64, why: *[]const u8) Error!Bbox {
    assert(area_um[0] < area_um[2] and area_um[1] < area_um[3]);
    assert(grid.dbu_per_um > 0);
    const per_um: f64 = @floatFromInt(grid.dbu_per_um);
    var corners: [4]geom.Dbu = undefined;
    for (area_um, &corners) |um, *c| {
        const units = um * per_um;
        if (!(@abs(units) <= @as(f64, @floatFromInt(geom.max_abs_dbu))))
            return refuse(arena, why, "--area: {d} um is out of the layout's coordinate range", .{um});
        const nearest = @round(units);
        if (@abs(units - nearest) > grid_slack.absolute + @abs(units) * grid_slack.relative)
            return refuse(arena, why, "--area: {d} um is not on the layout's {d}-per-um grid", .{ um, grid.dbu_per_um });
        c.* = @intFromFloat(nearest);
    }
    const window: Bbox = .{ .xlo = corners[0], .ylo = corners[1], .xhi = corners[2], .yhi = corners[3] };
    assert(!window.isEmpty());
    return window;
}

/// Withdraws from `out.violations` and `out.waived` every finding that does
/// not touch `window` (module doc) and returns how many violations it
/// withdrew. The rule records keep the whole run's counts (each rule ran on
/// the whole layout, so one whose findings all lie outside is not clean);
/// the rows keep their canonical order; the caller summarizes again.
pub fn keepWindow(arena: Allocator, out: *gpurify.Outputs, window: Bbox) Allocator.Error!u32 {
    assert(!window.isEmpty());
    const before = out.violations.len();
    for ([_]*@TypeOf(out.violations){ &out.violations, &out.waived }) |table| {
        var kept: @TypeOf(out.violations) = .{};
        for (0..table.len()) |r| {
            const row: u32 = @intCast(r);
            if (touches(table, row, window)) try kept.pushRow(arena, table, row);
        }
        assert(kept.len() <= table.len());
        table.* = kept;
    }
    assert(out.violations.len() <= before);
    return before - out.violations.len();
}

// ---- private ----

fn isDrc(deck: anytype, id: StrId) bool {
    if (std.mem.findScalar(StrId, deck.drc.id.items, id) != null) return true;
    for (deck.custom.items) |rule| if (rule.id == id) return true;
    for (deck.measures.items) |rule| if (rule.id == id) return true;
    return false;
}

/// What the deck's `unwritten` line of id `id` leaves out, if it has one.
fn unwrittenOf(deck: anytype, id: StrId) ?@FieldType(std.meta.Elem(@TypeOf(deck.deck.unwritten)), "what") {
    for (deck.deck.unwritten) |u| if (u.id == id) return u.what;
    return null;
}

fn idLess(_: void, a: StrId, b: StrId) bool {
    return @backingInt(a) < @backingInt(b);
}

fn touches(table: anytype, row: u32, window: Bbox) bool {
    const marker = table.markerOf(row) orelse {
        const at = table.at.items[row];
        return window.overlaps(.point(at.x, at.y));
    };
    assert(marker.points.len > 0);
    var box = Bbox.empty;
    for (marker.points) |p| box = box.include(p.x, p.y);
    return window.overlaps(box);
}

fn refuse(arena: Allocator, why: *[]const u8, comptime fmt: []const u8, a: anytype) Error {
    why.* = try std.fmt.allocPrint(arena, fmt, a);
    return error.Refused;
}
