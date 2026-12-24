//! One spelling per net name where case does not count (`--case
//! insensitive`): the names a layout's labels write and the names the deck's
//! `lvs` statements state → each name in two cases as one `StrId`, so every
//! later comparison of names by id reads them alike. The first spelling met
//! is kept, the labels' before the deck's; the netlist readers take the
//! kept ones (`netlist.Options.layout_names`). Only ASCII letters fold, as
//! the netlist readers fold them.
//!
//! Contents:
//! - `const AnyCase = struct`, `hash`, `eql` (the map's context)
//! - `pub const NetNames = struct`, `NetNames.read(arena: Allocator, strings: *const StrTable, written: []const StrId, lvs: *LvsControls) Allocator.Error!NetNames`,
//!   `NetNames.of(n: *const NetNames, strings: *const StrTable, name: StrId) StrId`, `NetNames.keptInto(n: *const NetNames, arena: Allocator) Allocator.Error![]const StrId`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const StrId = geom.StrId;
const StrTable = geom.StrTable;
const tables = @import("deck/tables.zig");
const LvsControls = tables.LvsControls;

/// The kept spelling of each net name. Empty (`.{}`) when case counts: every
/// name is then its own spelling.
pub const NetNames = struct {
    /// A name, found by its text without case → its kept spelling.
    kept: std.HashMapUnmanaged(StrId, StrId, AnyCase, std.hash_map.default_max_load_percentage) = .empty,

    /// Keeps a spelling for each of `written`, the layout's label texts in
    /// the order placed, then for each net and pin name `lvs` states, and
    /// respells `lvs`'s own lists (in `arena`). `lvs.any_case` then has its
    /// name patterns match without case too.
    pub fn read(arena: Allocator, strings: *const StrTable, written: []const StrId, lvs: *LvsControls) Allocator.Error!NetNames {
        assert(!lvs.any_case);
        var n: NetNames = .{};
        for (written) |name| _ = try n.keep(arena, strings, name);
        for ([_]*[]const StrId{ &lvs.supply, &lvs.power, &lvs.ground, &lvs.colon_names }) |list| list.* = try n.keepAll(arena, strings, list.*);
        lvs.colon_names = ascending(@constCast(lvs.colon_names));
        const groups = try arena.dupe([]const StrId, lvs.connect_explicit);
        for (groups) |*group| group.* = try n.keepAll(arena, strings, group.*);
        lvs.connect_explicit = groups;
        const same = try arena.dupe(tables.SameNets, lvs.same_nets);
        for (same) |*row| row.* = .{ .layout = try n.keep(arena, strings, row.layout), .reference = try n.keep(arena, strings, row.reference) };
        lvs.same_nets = same;
        const swappable = try arena.dupe(tables.Swappable, lvs.swappable);
        for (swappable) |*row| row.pins = try n.keepAll(arena, strings, row.pins);
        lvs.swappable = swappable;
        lvs.any_case = true;
        return n;
    }

    /// The spelling kept for `name`, itself when none is.
    pub fn of(n: *const NetNames, strings: *const StrTable, name: StrId) StrId {
        return n.kept.getContext(name, .{ .strings = strings }) orelse name;
    }

    /// Every kept spelling, in no order.
    pub fn keptInto(n: *const NetNames, arena: Allocator) Allocator.Error![]const StrId {
        const out = try arena.alloc(StrId, n.kept.count());
        var each = n.kept.valueIterator();
        for (out) |*name| name.* = each.next().?.*;
        assert(each.next() == null);
        return out;
    }

    fn keep(n: *NetNames, arena: Allocator, strings: *const StrTable, name: StrId) Allocator.Error!StrId {
        const got = try n.kept.getOrPutContext(arena, name, .{ .strings = strings });
        if (!got.found_existing) got.value_ptr.* = name;
        return got.value_ptr.*;
    }

    fn keepAll(n: *NetNames, arena: Allocator, strings: *const StrTable, names: []const StrId) Allocator.Error![]const StrId {
        const out = try arena.alloc(StrId, names.len);
        for (names, out) |name, *o| o.* = try n.keep(arena, strings, name);
        return out;
    }
};

/// Hashes and compares names by their text, ASCII letters without case.
const AnyCase = struct {
    strings: *const StrTable,

    pub fn hash(c: AnyCase, name: StrId) u64 {
        var h: std.hash.Wyhash = .init(0);
        for (c.strings.resolve(name)) |byte| h.update(&.{std.ascii.toLower(byte)});
        return h.final();
    }

    pub fn eql(c: AnyCase, a: StrId, b: StrId) bool {
        return a == b or std.ascii.eqlIgnoreCase(c.strings.resolve(a), c.strings.resolve(b));
    }
};

// ---- private ----

/// `names` ascending by id, each once, in place.
fn ascending(names: []StrId) []const StrId {
    std.mem.sortUnstable(StrId, names, {}, struct {
        fn less(_: void, a: StrId, b: StrId) bool {
            return @backingInt(a) < @backingInt(b);
        }
    }.less);
    var kept: usize = 0;
    for (names) |name| {
        if (kept > 0 and names[kept - 1] == name) continue;
        names[kept] = name;
        kept += 1;
    }
    return names[0..kept];
}

// ---- tests ----

test "names in two cases are one, spelled as the first label writes them" {
    // Oracle: hand-derived from the rule. Labels `vdd`, `VDD`, `A` and the
    // deck's `Vdd`, `a`, `VSS`: three names, spelled `vdd`, `A` and `VSS`,
    // and a colon name given in two cases is listed once.
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var strings: StrTable = .empty;
    var ids: [7]StrId = undefined;
    for ([_][]const u8{ "vdd", "VDD", "A", "Vdd", "a", "VSS", "stray" }, &ids) |text, *id| id.* = try strings.intern(arena, text);
    const vdd, const upper, const a, const mixed, const lower, const vss, const stray = ids;
    var lvs: LvsControls = .{ .supply = &.{ mixed, vss }, .connect_explicit = &.{&.{ upper, lower }}, .same_nets = &.{.{ .layout = lower, .reference = upper }}, .colon_names = &.{ vdd, upper } };
    const names: NetNames = try .read(arena, &strings, &.{ vdd, upper, a }, &lvs);
    try std.testing.expectEqualSlices(StrId, &.{ vdd, vss }, lvs.supply);
    try std.testing.expectEqualSlices(StrId, &.{ vdd, a }, lvs.connect_explicit[0]);
    try std.testing.expectEqual(tables.SameNets{ .layout = a, .reference = vdd }, lvs.same_nets[0]);
    try std.testing.expectEqualSlices(StrId, &.{vdd}, lvs.colon_names);
    try std.testing.expectEqual(vdd, names.of(&strings, mixed));
    try std.testing.expectEqual(stray, names.of(&strings, stray));
    try std.testing.expectEqual(3, (try names.keptInto(arena)).len);
}
