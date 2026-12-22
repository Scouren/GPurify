//! The latch-up mapping tables of docs/src/reference/erc/latchup.md
//! against what they map (report E19, catalog ERC-D5 and ERC-D6): the
//! ESDA TR18.0-02 and Siemens guard-ring checks against the catalog, and
//! the foundry latch-up rules of gf180mcu and ihp_sg13g2 against their
//! cross-check ledgers and the shipped decks, name by name.
//!
//! Contents: tests only.

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const testing = std.testing;
const paths = @import("paths");
const gpa = testing.allocator;

const Row = struct { id: []const u8, sources: []const u8, gpurify: []const u8 };

// ---- private ----

fn read(arena: Allocator, rel: []const u8) ![]const u8 {
    const path = try std.fmt.allocPrint(arena, "{s}/{s}", .{ paths.root, rel });
    return std.Io.Dir.cwd().readFileAlloc(testing.io, path, arena, .unlimited);
}

/// The catalog's rows: id, sources and kinds.
fn catalog(arena: Allocator) ![]const Row {
    const text = try read(arena, "tests/check-catalog.tsv");
    var out: std.ArrayList(Row) = .empty;
    var lines = std.mem.splitScalar(u8, std.mem.trimEnd(u8, text, "\n"), '\n');
    _ = lines.next();
    var bound: usize = 0;
    while (lines.next()) |line| : (bound += 1) {
        assert(bound < 100_000);
        var cells: [9][]const u8 = undefined;
        var it = std.mem.splitScalar(u8, line, '\t');
        for (&cells) |*c| c.* = it.next() orelse return error.TestBadCatalog;
        try out.append(arena, .{ .id = cells[0], .sources = cells[4], .gpurify = cells[5] });
    }
    return out.items;
}

fn rowOf(rows: []const Row, id: []const u8) ?Row {
    for (rows) |r| if (std.mem.eql(u8, r.id, id)) return r;
    return null;
}

/// `kind` is one of a catalog row's comma-separated kinds.
fn listed(gpurify: []const u8, kind: []const u8) bool {
    var it = std.mem.splitScalar(u8, gpurify, ',');
    while (it.next()) |k| if (std.mem.eql(u8, std.mem.trim(u8, k, " "), kind)) return true;
    return false;
}

/// A catalog row's `;`-separated sources hold `source`.
fn cites(sources: []const u8, source: []const u8) bool {
    var it = std.mem.splitScalar(u8, sources, ';');
    while (it.next()) |s| if (std.mem.eql(u8, std.mem.trim(u8, s, " "), source)) return true;
    return false;
}

/// A foundry rule id the latch-up table covers.
fn isLatchup(foundry: []const u8) bool {
    // A row of several foundry checks is a grid or angle rule over every layer.
    if (std.mem.indexOfScalar(u8, foundry, ' ') != null) return false;
    for ([_][]const u8{ "LU.", "IO.", "MDN.17", "MDP.17" }) |prefix| if (std.mem.startsWith(u8, foundry, prefix)) return true;
    return std.mem.indexOf(u8, foundry, "latchup") != null;
}

/// The body rows of the first table after `heading`, each `width` cells
/// trimmed (the header and its rule line dropped).
fn tableAfter(arena: Allocator, text: []const u8, heading: []const u8, comptime width: usize) ![]const [width][]const u8 {
    const at = std.mem.indexOf(u8, text, heading) orelse return error.TestNoTable;
    var lines = std.mem.splitScalar(u8, text[at + heading.len ..], '\n');
    var out: std.ArrayList([width][]const u8) = .empty;
    var in_table = false;
    var header = true;
    while (lines.next()) |line| {
        if (!std.mem.startsWith(u8, line, "|")) {
            if (in_table) break;
            if (std.mem.startsWith(u8, line, "#")) break;
            continue;
        }
        in_table = true;
        if (header or std.mem.startsWith(u8, line, "|---")) {
            header = false;
            continue;
        }
        var row: [width][]const u8 = undefined;
        var it = std.mem.splitScalar(u8, std.mem.trim(u8, line, " |"), '|');
        for (&row) |*c| c.* = std.mem.trim(u8, it.next() orelse return error.TestShortRow, " ");
        if (it.next() != null) return error.TestLongRow;
        try out.append(arena, row);
    }
    return out.items;
}

/// One latch-up ledger row (`ours, foundry, check, status, note`) against
/// its table row (`pdk, foundry rule, foundry deck, GPurify rules, kinds,
/// notes`) and the shipped deck.
fn compareRow(arena: Allocator, bad: *std.ArrayList([]const u8), pdk: []const u8, deck: []const u8, ledger: [5][]const u8, doc: [6][]const u8) !void {
    const name = try std.fmt.allocPrint(arena, "{s} {s}", .{ pdk, ledger[1] });
    const theirs = if (std.mem.eql(u8, ledger[2], "-")) "—" else ledger[2];
    if (!std.mem.eql(u8, doc[2], theirs)) try bad.append(arena, try std.fmt.allocPrint(arena, "{s}: foundry deck {s}, the ledger says {s}", .{ name, doc[2], theirs }));
    if (std.mem.eql(u8, ledger[0], "-")) {
        const refused = std.mem.eql(u8, doc[3], "refused") and std.mem.eql(u8, ledger[3], "ours_missing") and std.mem.startsWith(u8, doc[5], "Refused: ");
        if (!refused) try bad.append(arena, try std.fmt.allocPrint(arena, "{s}: not ours, so refused with a reason", .{name}));
        return;
    }
    var ours = std.mem.tokenizeScalar(u8, ledger[0], ' ');
    var mine = std.mem.tokenizeAny(u8, doc[3], ", ");
    var kinds = std.mem.tokenizeAny(u8, doc[4], "`, ");
    while (ours.next()) |id| {
        const listed_id = mine.next() orelse "";
        const kind = kinds.next() orelse "";
        if (!std.mem.eql(u8, id, listed_id)) try bad.append(arena, try std.fmt.allocPrint(arena, "{s}: rule {s}, the ledger says {s}", .{ name, listed_id, id }));
        const ran = kindOf(deck, id) orelse "no rule";
        if (!std.mem.eql(u8, ran, kind)) try bad.append(arena, try std.fmt.allocPrint(arena, "{s}: {s} runs {s}, the table says {s}", .{ name, id, ran, kind }));
    }
    if (mine.next() != null or kinds.next() != null) try bad.append(arena, try std.fmt.allocPrint(arena, "{s}: more rules or kinds than the ledger's", .{name}));
}

/// The kind a deck's `rule <id>` runs: its first word that opens a
/// bracket, after an optional severity.
fn kindOf(deck: []const u8, id: []const u8) ?[]const u8 {
    var lines = std.mem.splitScalar(u8, deck, '\n');
    while (lines.next()) |line| {
        var words = std.mem.tokenizeScalar(u8, line, ' ');
        if (!std.mem.eql(u8, words.next() orelse continue, "rule")) continue;
        if (!std.mem.eql(u8, words.next() orelse continue, id)) continue;
        for (0..3) |_| {
            const word = words.next() orelse return null;
            if (std.mem.indexOfScalar(u8, word, '(')) |open| return word[0..open];
        }
        return null;
    }
    return null;
}

// ---- tests ----

test "every ESDA and Siemens latch-up check maps to a catalog row's kinds or a named refusal" {
    // Oracle: the catalog (tests/check-catalog.tsv) and the public
    // Siemens description's five categories. Each mapped row names a
    // catalog row whose kinds hold every kind it lists and whose sources
    // cite its TR18-02 section; each refusal names no row and says why;
    // every TR18-02 section a catalog row cites is mapped; each Siemens
    // category (existence, width, spacing, connectivity, unprotected
    // victims) is named exactly once.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const table = try tableAfter(arena, try read(arena, "docs/src/reference/erc/latchup.md"), "## Mapping onto the ESDA and Siemens latch-up checks", 4);
    const rows = try catalog(arena);
    try testing.expect(table.len > 0);
    var bad: std.ArrayList([]const u8) = .empty;
    for (table) |t| {
        const check_name = t[0];
        const source = t[1];
        const kinds = t[2];
        const id = t[3];
        if (std.mem.startsWith(u8, kinds, "refused:")) {
            if (!std.mem.eql(u8, id, "—") or std.mem.trim(u8, kinds["refused:".len..], " ").len == 0) try bad.append(arena, check_name);
            continue;
        }
        const row = rowOf(rows, id) orelse {
            try bad.append(arena, try std.fmt.allocPrint(arena, "{s}: no catalog row {s}", .{ check_name, id }));
            continue;
        };
        var it = std.mem.tokenizeAny(u8, kinds, "`, ");
        var n: usize = 0;
        while (it.next()) |kind| : (n += 1) {
            if (!listed(row.gpurify, kind)) try bad.append(arena, try std.fmt.allocPrint(arena, "{s}: {s} does not list {s}", .{ check_name, id, kind }));
        }
        if (n == 0) try bad.append(arena, try std.fmt.allocPrint(arena, "{s}: no kind", .{check_name}));
        if (std.mem.startsWith(u8, source, "TR18-02:") and !cites(row.sources, source)) try bad.append(arena, try std.fmt.allocPrint(arena, "{s}: {s} does not cite {s}", .{ check_name, id, source }));
    }
    for (rows) |r| {
        var it = std.mem.splitScalar(u8, r.sources, ';');
        while (it.next()) |raw| {
            const source = std.mem.trim(u8, raw, " ");
            if (!std.mem.startsWith(u8, source, "TR18-02:")) continue;
            const mapped = for (table) |t| {
                if (std.mem.eql(u8, t[1], source) and std.mem.eql(u8, t[3], r.id)) break true;
            } else false;
            if (!mapped) try bad.append(arena, try std.fmt.allocPrint(arena, "{s} cites {s}; the table does not map it", .{ r.id, source }));
        }
    }
    for ([_][]const u8{ "existence", "width", "spacing", "connectivity", "unprotected victims" }) |category| {
        const needle = try std.fmt.allocPrint(arena, "(Siemens: {s})", .{category});
        var n: usize = 0;
        for (table) |t| n += @intFromBool(std.mem.indexOf(u8, t[0], needle) != null);
        if (n != 1) try bad.append(arena, try std.fmt.allocPrint(arena, "Siemens category {s}: named {d} times, want 1", .{ category, n }));
    }
    for (bad.items) |b| std.debug.print("{s}\n", .{b});
    try testing.expectEqual(@as(usize, 0), bad.items.len);
}

test "every foundry latch-up rule of gf180mcu and ihp_sg13g2 checks or is refused by name" {
    // Oracle: the cross-check ledgers (tests/xcheck/<pdk>.tsv) and the
    // shipped decks (pdks/<pdk>.deck). The table's rules for a PDK are, name
    // by name, the ledger's latch-up rules (a foundry id under LU., IO.,
    // MDN.17 or MDP.17, or one on the latch-up marker layer); each row's
    // foundry check and our rule ids are the ledger's; a rule we have runs
    // the kind the table names in the shipped deck; one we lack is
    // `ours_missing` in the ledger and refused in the table with its reason.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const table = try tableAfter(arena, try read(arena, "docs/src/reference/erc/latchup.md"), "## Foundry latch-up rules", 6);
    var bad: std.ArrayList([]const u8) = .empty;
    var seen: usize = 0;
    for ([_][]const u8{ "gf180mcu", "ihp_sg13g2" }) |pdk| {
        const ledger = try read(arena, try std.fmt.allocPrint(arena, "tests/xcheck/{s}.tsv", .{pdk}));
        const deck = try read(arena, try std.fmt.allocPrint(arena, "pdks/{s}.deck", .{pdk}));
        var lines = std.mem.splitScalar(u8, ledger, '\n');
        while (lines.next()) |line| {
            if (line.len == 0 or line[0] == '#' or std.mem.startsWith(u8, line, "ours\t")) continue;
            var cells: [5][]const u8 = undefined;
            var it = std.mem.splitScalar(u8, line, '\t');
            for (&cells) |*c| c.* = it.next() orelse return error.TestBadLedger;
            if (!isLatchup(cells[1])) continue;
            seen += 1;
            const doc = for (table) |t| {
                if (std.mem.eql(u8, t[0], pdk) and std.mem.eql(u8, t[1], cells[1])) break t;
            } else {
                try bad.append(arena, try std.fmt.allocPrint(arena, "{s} {s}: in the ledger, not in the table", .{ pdk, cells[1] }));
                continue;
            };
            try compareRow(arena, &bad, pdk, deck, cells, doc);
        }
    }
    if (seen != table.len) for (table) |t| {
        if (!isLatchup(t[1])) try bad.append(arena, try std.fmt.allocPrint(arena, "{s} {s}: in the table, not a latch-up rule", .{ t[0], t[1] }));
    };
    try testing.expect(seen > 0);
    for (bad.items) |b| std.debug.print("{s}\n", .{b});
    try testing.expectEqual(@as(usize, 0), bad.items.len);
    try testing.expectEqual(seen, table.len);
}
