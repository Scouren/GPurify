//! The GF180MCU matching guidelines against the kinds: the map in the
//! ERC-H2 docs entry (docs/src/reference/erc/perc.md) names every rule the
//! catalog row cites, `GF:10.6.2 MP.1-MP.13`, one row each in order; a row
//! names kinds the catalog row lists, or is refused with its reason.

const std = @import("std");
const Allocator = std.mem.Allocator;
const testing = std.testing;
const paths = @import("paths");
const gpa = testing.allocator;

/// One map row: the rule, the kinds (empty when refused), the notes.
const MapRow = struct { rule: []const u8, kinds: []const []const u8, notes: []const u8 };

// ---- private ----

fn read(arena: Allocator, rel: []const u8) ![]const u8 {
    const path = try std.fmt.allocPrint(arena, "{s}/{s}", .{ paths.root, rel });
    return std.Io.Dir.cwd().readFileAlloc(testing.io, path, arena, .unlimited);
}

/// The ERC-H2 catalog row's cells.
fn catalogRow(arena: Allocator) ![9][]const u8 {
    const text = try read(arena, "tests/check-catalog.tsv");
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        if (!std.mem.startsWith(u8, line, "ERC-H2\t")) continue;
        var cells: [9][]const u8 = undefined;
        var it = std.mem.splitScalar(u8, line, '\t');
        for (&cells) |*c| c.* = it.next() orelse return error.TestUnexpectedResult;
        return cells;
    }
    return error.TestUnexpectedResult;
}

/// The rule names a `GF:10.6.2 MP.<first>-MP.<last>` source cites.
fn citedInto(arena: Allocator, sources: []const u8, out: *std.ArrayList([]const u8)) !void {
    const tag = "GF:10.6.2 MP.";
    const at = std.mem.indexOf(u8, sources, tag) orelse return error.TestUnexpectedResult;
    const rest = sources[at + tag.len ..];
    const end = std.mem.indexOfAny(u8, rest, ";") orelse rest.len;
    const range = rest[0..end];
    const dash = std.mem.indexOf(u8, range, "-MP.") orelse return error.TestUnexpectedResult;
    const first = try std.fmt.parseInt(u32, range[0..dash], 10);
    const last = try std.fmt.parseInt(u32, range[dash + 4 ..], 10);
    try testing.expect(first <= last and last < 100);
    for (first..last + 1) |n| try out.append(arena, try std.fmt.allocPrint(arena, "MP.{d}", .{n}));
}

/// The map's rows, from the ERC-H2 entry's `| MP.` table lines.
fn mapInto(arena: Allocator, out: *std.ArrayList(MapRow)) !void {
    const text = try read(arena, "docs/src/reference/erc/perc.md");
    const start = std.mem.indexOf(u8, text, "### ERC-H2:") orelse return error.TestUnexpectedResult;
    const end = std.mem.indexOfPos(u8, text, start + 1, "\n## ") orelse text.len;
    var lines = std.mem.splitScalar(u8, text[start..end], '\n');
    while (lines.next()) |line| {
        if (!std.mem.startsWith(u8, line, "| MP.")) continue;
        var cells = std.mem.splitScalar(u8, std.mem.trim(u8, line, "| "), '|');
        const rule = std.mem.trim(u8, cells.next().?, " ");
        const what = std.mem.trim(u8, cells.next() orelse return error.TestUnexpectedResult, " ");
        const notes = std.mem.trim(u8, cells.next() orelse return error.TestUnexpectedResult, " ");
        var kinds: std.ArrayList([]const u8) = .empty;
        if (!std.mem.eql(u8, what, "Refused")) {
            var names = std.mem.splitSequence(u8, what, ", ");
            while (names.next()) |n| {
                try testing.expect(n.len > 2 and n[0] == '`' and n[n.len - 1] == '`');
                try kinds.append(arena, n[1 .. n.len - 1]);
            }
        }
        try out.append(arena, .{ .rule = rule, .kinds = kinds.items, .notes = notes });
    }
}

// Oracle: the catalog row ERC-H2 (its `sources` citation and its `gpurify`
// kinds), read independently of the docs; the two name lists are compared
// name by name.
test "every GF180MCU matching rule the catalog cites maps to a catalog kind or is refused with a reason" {
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const row = try catalogRow(arena);
    var cited: std.ArrayList([]const u8) = .empty;
    try citedInto(arena, row[4], &cited);
    var map: std.ArrayList(MapRow) = .empty;
    try mapInto(arena, &map);
    var mapped: std.ArrayList([]const u8) = .empty;
    for (map.items) |m| try mapped.append(arena, m.rule);
    try testing.expectEqualDeep(cited.items, mapped.items);
    var listed = std.mem.splitScalar(u8, row[5], ',');
    var kinds: std.ArrayList([]const u8) = .empty;
    while (listed.next()) |k| try kinds.append(arena, std.mem.trim(u8, k, " "));
    for (map.items) |m| {
        if (m.kinds.len == 0) {
            // Refused by name, with its reason.
            try testing.expect(std.mem.indexOf(u8, m.notes, "not available") != null);
            continue;
        }
        for (m.kinds) |k| {
            const known = for (kinds.items) |c| (if (std.mem.eql(u8, c, k)) break true) else false;
            if (!known) std.debug.print("{s}: {s} is not in the catalog row's kinds\n", .{ m.rule, k });
            try testing.expect(known);
        }
    }
}
