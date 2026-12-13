//! Colon labels as virtual connects (`lvs virtual_connect colon`, catalog
//! LVS-002, report id L01): each placed label whose text ends in `:`, past
//! a first character, is renamed to the text without that colon before the
//! labels bind, and the names so given are listed for the must-connect
//! joins. In: a `Provenance`'s placed labels and the string table. Out: the
//! labels renamed in place, the names ascending, each once.
//!
//! Contents:
//! - `pub fn stripColons(arena: Allocator, p: *Provenance, strings: *StrTable) Allocator.Error![]const StrId`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const StrId = geom.StrId;
const StrTable = geom.StrTable;
const Provenance = @import("provenance.zig").Provenance;

/// Renames every placed label `NAME:` to `NAME`, interning `NAME` in
/// `strings` (`arena`), and returns the names given, ascending, each once.
/// A label `:` alone, or with no colon at its end, is left as placed. Run
/// before `resolveLabels`.
pub fn stripColons(arena: Allocator, p: *Provenance, strings: *StrTable) Allocator.Error![]const StrId {
    var names: std.ArrayList(StrId) = .empty;
    const placed = p.placed.items(.name);
    for (placed) |*name| {
        const text = strings.resolve(name.*);
        if (text.len < 2 or text[text.len - 1] != ':') continue;
        name.* = try strings.intern(arena, text[0 .. text.len - 1]);
        try names.append(arena, name.*);
    }
    std.mem.sortUnstable(StrId, names.items, {}, lessId);
    var kept: usize = 0;
    for (names.items) |n| {
        if (kept > 0 and names.items[kept - 1] == n) continue;
        names.items[kept] = n;
        kept += 1;
    }
    for (names.items[0..kept]) |n| assert(strings.resolve(n).len > 0);
    assert(kept <= placed.len);
    return names.items[0..kept];
}

// ---- private ----

fn lessId(_: void, a: StrId, b: StrId) bool {
    return @backingInt(a) < @backingInt(b);
}

// ---- tests ----

test "a colon label loses its colon and its name is listed once" {
    // Oracle: the statement's definition, worked by hand: `VDD:` twice and
    // `A:` become `VDD` and `A`; `B`, `:` and `x:y` stay; the list is the
    // two new names, by id.
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var strings: StrTable = .empty;
    var p: Provenance = .{};
    const texts = [_][]const u8{ "VDD:", "B", "A:", ":", "VDD:", "x:y" };
    for (texts) |t| try p.placed.append(arena, .{ .x = 0, .y = 0, .layer = @fromBackingInt(0), .name = try strings.intern(arena, t) });
    const names = try stripColons(arena, &p, &strings);
    const want = [_][]const u8{ "VDD", "B", "A", ":", "VDD", "x:y" };
    for (want, p.placed.items(.name)) |w, got| try std.testing.expectEqualStrings(w, strings.resolve(got));
    try std.testing.expectEqual(2, names.len);
    try std.testing.expectEqualStrings("VDD", strings.resolve(names[0]));
    try std.testing.expectEqualStrings("A", strings.resolve(names[1]));
}
