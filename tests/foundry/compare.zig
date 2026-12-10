//! The foundry-ledger spine: one shipped deck, its ledger and the layouts
//! both tools check → every way the measurement contradicts the ledger,
//! as named problems. Ported from tests/foundry/main.rs (`cross_check`,
//! `compare`), plus the region-level record of each `differs` row.
//!
//! Per layout: KLayout finds the structures and runs the foundry deck
//! (klayout.zig), GPurify runs the shipped deck (ours.zig). For every
//! `agrees` or `differs` row and every structure the row applies to (a
//! labelled structure of one of its foundry ids, or any cell or whole
//! layout, where the foundry deck ran one of its checks), each side either
//! gives the structure's verdict or is a difference: `<side> <flags|misses>`
//! on `<layout> <kind> <labels> <box>`. Then, by name:
//! - an `agrees` row has no difference, a `differs` row has exactly the
//!   ones `tests/xcheck/<deck>.differences.tsv` records (one that went away
//!   fails until the record goes), and each is compared somewhere;
//! - every rule of the deck has one row, every category the foundry deck
//!   reported has a row, and every id of a compared row is a rule
//!   GPurify's DRC ran.
//!
//! GPurify refuses a layout whose odd polygon feeds a derived layer, and a
//! rule whose layer holds one: those read KLayout's copy without the odd
//! polygons and their structures, and a refused rule is not compared on a
//! structure holding one.
//!
//! Contents:
//! - `pub fn crossCheck(gpa: Allocator, arena: Allocator, deck: []const u8, layouts: []const Layout, problems: *Problems) !void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const testing = std.testing;
const paths = @import("paths");
const ledger_ = @import("ledger.zig");
const Ledger = ledger_.Ledger;
const Problems = ledger_.Problems;
const klayout = @import("klayout.zig");
const Layout = klayout.Layout;
const Region = klayout.Region;
const Foundry = klayout.Foundry;
const ours_ = @import("ours.zig");
const Ours = ours_.Ours;
const io = testing.io;

/// Per ledger row: structures compared, and each difference's key.
const Tally = struct { compared: u32 = 0, differences: std.ArrayList([]const u8) = .empty };

/// Holds `pdks/<deck>.deck` to `tests/xcheck/<deck>.tsv` on `layouts`,
/// appending every contradiction to `problems`. `arena` holds the ledger
/// and the problems; each layout's runs live in an arena of their own.
pub fn crossCheck(gpa: Allocator, arena: Allocator, deck: []const u8, layouts: []const Layout, problems: *Problems) !void {
    assert(layouts.len != 0);
    const deck_text = try read(arena, "pdks/{s}.deck", deck);
    const ledger_path = try std.fmt.allocPrint(arena, "tests/xcheck/{s}.tsv", .{deck});
    const ledger = try ledger_.read(arena, ledger_path, try read(arena, "{s}", ledger_path), problems);
    try ledger_.gapsInto(arena, deck_text, &ledger, problems);
    const tallies = try arena.alloc(Tally, ledger.len);
    @memset(tallies, .{});
    var categories: std.StringArrayHashMapUnmanaged(void) = .empty;
    var ran: std.StringArrayHashMapUnmanaged(void) = .empty;

    for (layouts) |layout_in| {
        var layout_arena: std.heap.ArenaAllocator = .init(gpa);
        defer layout_arena.deinit();
        const a = layout_arena.allocator();
        var tmp = testing.tmpDir(.{});
        defer tmp.cleanup();
        const dir = try tmp.dir.realPathFileAlloc(io, ".", a);
        var layout = layout_in;
        if (layout.style == .cells) layout.gds = try std.fmt.allocPrint(a, "{s}/{s}.gds", .{ dir, layout.name });
        const prepared = try klayout.prepare(a, &layout, dir);
        const kl = try klayout.foundry(a, &layout, dir);
        for (kl.markers.keys()) |c| try categories.put(arena, try arena.dupe(u8, c), {});
        const us = theirsCopy: {
            const manhattan = try std.fmt.allocPrint(a, "{s}/manhattan.gds", .{dir});
            break :theirsCopy ours(gpa, a, deck_text, &layout, prepared.pairs, dir, manhattan) catch |err| {
                try problems.append(arena, try std.fmt.allocPrint(arena, "{s}: GPurify refused the layout and its copy without odd polygons: {t}", .{ layout.name, err }));
                continue;
            };
        };
        for (us.keys()) |id| try ran.put(arena, try arena.dupe(u8, id), {});
        try compare(arena, &ledger, &layout, prepared.regions, &kl, &us, tallies);
    }

    for (categories.keys()) |c| if (!ledgered(&ledger, c)) {
        try problems.append(arena, try std.fmt.allocPrint(arena, "foundry check {s} has no ledger row", .{c}));
    };
    try verdictsInto(arena, deck, &ledger, tallies, &ran, problems);
    try recordedInto(arena, deck, &ledger, tallies, problems);
}

// ---- private ----

fn read(arena: Allocator, comptime fmt: []const u8, arg: []const u8) ![]const u8 {
    const rel = try std.fmt.allocPrint(arena, fmt, .{arg});
    const path = try std.fmt.allocPrint(arena, "{s}/{s}", .{ paths.root, rel });
    return std.Io.Dir.cwd().readFileAlloc(io, path, arena, .unlimited);
}

/// GPurify on the layout; a refused layout is read from `manhattan` with
/// every rule marked refused, and a refused rule's flags come from it.
fn ours(gpa: Allocator, a: Allocator, deck: []const u8, layout: *const Layout, pairs: []const [2]u16, dir: []const u8, manhattan: []const u8) !Ours {
    var us = ours_.ours(gpa, a, deck, layout.gds, pairs, dir) catch {
        var again = try ours_.ours(gpa, a, deck, manhattan, pairs, dir);
        for (again.values()) |*r| r.outcome = .refused;
        return again;
    };
    const refused = for (us.values()) |r| (if (r.outcome == .refused) break true) else false;
    if (!refused) return us;
    const again = try ours_.ours(gpa, a, deck, manhattan, pairs, dir);
    for (us.keys(), us.values()) |id, *r| if (r.outcome == .refused) {
        const other = again.get(id) orelse continue;
        r.at = other.at;
    };
    assert(us.count() != 0);
    return us;
}

/// Each structure against each comparable row it applies to.
fn compare(arena: Allocator, ledger: *const Ledger, layout: *const Layout, regions: []const Region, kl: *const Foundry, us: *const Ours, tallies: []Tally) !void {
    assert(tallies.len == ledger.len);
    const rows = ledger.slice();
    for (regions) |region| {
        const labelled = region.kind == .pass or region.kind == .fail;
        for (rows.items(.status), rows.items(.ours), rows.items(.foundry), rows.items(.checks), tallies) |status, ids, foundry_ids, checks, *tally| {
            if (status != .agrees and status != .differs) continue;
            if (labelled and !anyIn(foundry_ids, region.labels)) continue;
            // Only where the foundry deck ran the check: a unit run holds
            // one table, and a sheet of cells is no die for density.
            if (!anyIn(checks, kl.markers.keys())) continue;
            const refused = for (ids) |id| (if (us.get(id)) |r| (if (r.outcome == .refused) break true)) else false;
            if (refused and region.odd) continue;
            const theirs = theirsAt: for (checks) |c| {
                const boxes = kl.markers.get(c) orelse continue;
                for (boxes.items) |b| if (klayout.touches(b, region.at)) break :theirsAt true;
            } else false;
            const mine = mineAt: for (ids) |id| {
                const r = us.get(id) orelse continue;
                for (r.at.items) |p| if (klayout.holds(region.at, p)) break :mineAt true;
            } else false;
            const expected = switch (region.kind) {
                .fail => true,
                .pass, .cell => false,
                .foundry => theirs,
            };
            tally.compared += 1;
            if (theirs != expected) try tally.differences.append(arena, try key(arena, ids[0], "foundry", theirs, layout.name, &region));
            if (mine != expected) try tally.differences.append(arena, try key(arena, ids[0], "gpurify", mine, layout.name, &region));
        }
    }
}

/// Whether any of `wanted` is in `have`.
fn anyIn(wanted: []const []const u8, have: []const []const u8) bool {
    for (wanted) |w| for (have) |h| if (std.mem.eql(u8, w, h)) return true;
    return false;
}

/// A difference's name: rule, side, verdict, layout, structure.
fn key(arena: Allocator, rule: []const u8, side: []const u8, flagged: bool, layout: []const u8, region: *const Region) ![]const u8 {
    const labels = try std.mem.join(arena, "/", region.labels);
    const verdict = if (flagged) "flags" else "misses";
    const b = region.at;
    return std.fmt.allocPrint(arena, "{s}\t{s}\t{s}\t{s}\t{t}\t{s}\t{d} {d} {d} {d}", .{ rule, side, verdict, layout, region.kind, labels, b[0], b[1], b[2], b[3] });
}

fn ledgered(ledger: *const Ledger, category: []const u8) bool {
    for (ledger.items(.checks)) |checks| for (checks) |c| if (std.mem.eql(u8, c, category)) return true;
    return false;
}

/// Each compared row's status against what was measured, and a summary.
fn verdictsInto(arena: Allocator, deck: []const u8, ledger: *const Ledger, tallies: []const Tally, ran: *const std.StringArrayHashMapUnmanaged(void), problems: *Problems) !void {
    var measured = [2]u32{ 0, 0 };
    var listed = std.enums.EnumArray(ledger_.Status, u32).initFill(0);
    for (ledger.items(.status), ledger.items(.ours), ledger.items(.line), tallies) |status, ids, line, t| {
        listed.getPtr(status).* += 1;
        if (status != .agrees and status != .differs) continue;
        const name = try std.fmt.allocPrint(arena, "tests/xcheck/{s}.tsv:{d} {s}", .{ deck, line, try std.mem.join(arena, " ", ids) });
        for (ids) |id| if (!ran.contains(id)) {
            try problems.append(arena, try std.fmt.allocPrint(arena, "{s}: {s} is no rule GPurify's DRC ran", .{ name, id }));
        };
        measured[@intFromBool(t.differences.items.len != 0)] += 1;
        if (t.compared == 0) {
            try problems.append(arena, try std.fmt.allocPrint(arena, "{s}: compared nowhere", .{name}));
        } else if (status == .agrees and t.differences.items.len != 0) {
            try problems.append(arena, try std.fmt.allocPrint(arena, "{s}: marked agrees, differs on {d} structures, first {s}", .{ name, t.differences.items.len, t.differences.items[0] }));
        } else if (status == .differs and t.differences.items.len == 0) {
            try problems.append(arena, try std.fmt.allocPrint(arena, "{s}: marked differs, agrees on all {d} structures compared", .{ name, t.compared }));
        }
    }
    std.debug.print("{s}: ledger agrees {d}, differs {d}, ours_missing {d}, theirs_missing {d}, not_comparable {d}; measured agreeing {d}, differing {d}\n", .{
        deck,                        listed.get(.agrees),         listed.get(.differs), listed.get(.ours_missing),
        listed.get(.theirs_missing), listed.get(.not_comparable), measured[0],          measured[1],
    });
}

/// The differences of every `differs` row against the record, by name; with
/// `-Dupdate-goldens` the record is rewritten (and the run fails).
fn recordedInto(arena: Allocator, deck: []const u8, ledger: *const Ledger, tallies: []const Tally, problems: *Problems) !void {
    var measured: std.ArrayList([]const u8) = .empty;
    for (ledger.items(.status), tallies) |status, t| if (status == .differs) try measured.appendSlice(arena, t.differences.items);
    std.mem.sort([]const u8, measured.items, {}, lessText);
    const rel = try std.fmt.allocPrint(arena, "tests/xcheck/{s}.differences.tsv", .{deck});
    const text = read(arena, "{s}", rel) catch |err| switch (err) {
        error.FileNotFound => "",
        else => return err,
    };
    var recorded: std.ArrayList([]const u8) = .empty;
    var header: std.ArrayList(u8) = .empty;
    var lines = std.mem.tokenizeScalar(u8, text, '\n');
    while (lines.next()) |line| if (line[0] == '#') {
        try header.print(arena, "{s}\n", .{line});
    } else try recorded.append(arena, line);
    std.mem.sort([]const u8, recorded.items, {}, lessText);
    if (paths.update_goldens) {
        for (measured.items) |line| try header.print(arena, "{s}\n", .{line});
        const out = try std.fmt.allocPrint(arena, "{s}/{s}", .{ paths.root, rel });
        try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = out, .data = header.items });
        try problems.append(arena, try std.fmt.allocPrint(arena, "{s}: rewritten (-Dupdate-goldens); review it", .{rel}));
        return;
    }
    var i: usize = 0;
    var j: usize = 0;
    while (i < measured.items.len or j < recorded.items.len) {
        const order: std.math.Order = if (i == measured.items.len) .gt else if (j == recorded.items.len) .lt else std.mem.order(u8, measured.items[i], recorded.items[j]);
        switch (order) {
            .eq => {
                i += 1;
                j += 1;
            },
            .lt => {
                try problems.append(arena, try std.fmt.allocPrint(arena, "{s}: unrecorded difference: {s}", .{ rel, measured.items[i] }));
                i += 1;
            },
            .gt => {
                try problems.append(arena, try std.fmt.allocPrint(arena, "{s}: recorded difference gone: {s}", .{ rel, recorded.items[j] }));
                j += 1;
            },
        }
    }
}

fn lessText(_: void, x: []const u8, y: []const u8) bool {
    return std.mem.order(u8, x, y) == .lt;
}
