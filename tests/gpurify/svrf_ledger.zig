//! The SVRF front end's equivalence ledger (report F10): the FreePDK45
//! Calibre deck (mflowgen freepdk-45nm), translated by GPurify, against
//! OpenRAM's KLayout deck for the same process (freepdk45.lydrc), rule by
//! rule through `tests/xcheck/svrf_freepdk45.tsv`, in the foundry-ledger
//! harness's row format and statuses (tests/foundry/ledger.zig).
//!
//! Both decks run on OpenRAM's FreePDK45 library cells and on a sheet of
//! width and spacing structures written here, each layout on its own. Per
//! `agrees` or `differs` row and per layout, each side either flags the
//! layout under the row's ids or leaves it clean; where the two disagree
//! that is a difference, `<layout> <our ids> <ours|theirs> flags`. An
//! `agrees` row has none; a `differs` row has some, each one
//! `tests/xcheck/svrf_freepdk45.differences.tsv` records. A row is not
//! compared on a layout where GPurify refused one of its rules (fail
//! closed on an odd polygon); each such pair is a line of
//! `tests/xcheck/svrf_freepdk45.refused.tsv`. Every translated rule has
//! one row, and so has every category the KLayout deck reports (a name
//! with spaces keyed with each space written `_`).
//! Built only with `-Dcomparison-tests=true`; the decks are read from the
//! checkouts `tests/xcheck/svrf_fetch.sh` makes under -Dfoundry-root, and
//! a missing `klayout` fails, never skips.
//!
//! Contents: tests only.

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const testing = std.testing;
const geom = @import("geom");
const ingest = @import("ingest");
const gpurify = @import("gpurify");
const gds = @import("testgen").gds;
const ledger_ = @import("../foundry/ledger.zig");
const Ledger = ledger_.Ledger;
const Problems = ledger_.Problems;
const klayout = @import("../foundry/klayout.zig");
const record = @import("../foundry/record.zig");
const sources = @import("../ingest/foreign/sources.zig");
const io = testing.io;

/// The ledger and its record of differences, under the repository root.
const ledger_path = "tests/xcheck/svrf_freepdk45.tsv";
const differences_path = "tests/xcheck/svrf_freepdk45.differences.tsv";
const refused_path = "tests/xcheck/svrf_freepdk45.refused.tsv";

/// Database units per micrometre of the translation and of every layout:
/// the OpenRAM cells' own (UNITS 0.0005 um).
const dbu_per_um = 2000;

/// One drawn layer's width and spacing limits, as the FreePDK45 Calibre
/// deck's own rule comments state them (Poly.1, Poly.6, Active.1,
/// Active.2, Metal1.1 to Metal10.2), in database units, with the KLayout
/// deck's categories for them: each `_fail` structure must be flagged
/// there and each `_pass` structure left clean.
const Limits = struct { name: []const u8, stream: u16, width: i32, space: i32, checks: [2][]const u8 };

const limits = [_]Limits{
    .{ .name = "poly", .stream = 9, .width = 100, .space = 150, .checks = .{ "POLY.1", "POLY.6" } },
    .{ .name = "active", .stream = 1, .width = 180, .space = 160, .checks = .{ "ACTIVE.1", "ACTIVE.2" } },
    .{ .name = "metal1", .stream = 11, .width = 130, .space = 130, .checks = .{ "METAL1.1", "METAL1.2" } },
    .{ .name = "metal2", .stream = 13, .width = 140, .space = 140, .checks = .{ "METAL2.1", "METAL2.2" } },
    .{ .name = "metal3", .stream = 15, .width = 140, .space = 140, .checks = .{ "METAL3.1", "METAL3.2" } },
    .{ .name = "metal4", .stream = 17, .width = 280, .space = 280, .checks = .{ "METAL4.1", "METAL4.2" } },
    .{ .name = "metal5", .stream = 19, .width = 280, .space = 280, .checks = .{ "METAL5.1", "METAL5.2" } },
    .{ .name = "metal6", .stream = 21, .width = 280, .space = 280, .checks = .{ "METAL6.1", "METAL6.2" } },
    .{ .name = "metal7", .stream = 23, .width = 800, .space = 800, .checks = .{ "METAL7.1", "METAL7.2" } },
    .{ .name = "metal8", .stream = 25, .width = 800, .space = 800, .checks = .{ "METAL8.1", "METAL8.2" } },
    .{ .name = "metal9", .stream = 27, .width = 1600, .space = 1600, .checks = .{ "METAL9.1", "METAL9.2" } },
    .{ .name = "metal10", .stream = 29, .width = 1600, .space = 1600, .checks = .{ "METAL10.1", "METAL10.2" } },
};

/// How far a failing structure misses its limit: 5 nm.
const miss = 10;

/// One layout both decks check: a library cell or a written structure,
/// whose KLayout category must flag it (`fail`) or leave it clean.
const Case = struct { name: []const u8, gds: []const u8, check: ?[]const u8 = null, fail: bool = false };

/// One translated rule on one layout: whether it ran, how many it found.
const Got = struct { ran: bool, found: u32 };

/// Per ledger row: layouts compared, and each difference's key.
const Tally = struct { compared: u32 = 0, differences: std.ArrayList([]const u8) = .empty };

// ---- private ----

/// The translated FreePDK45 Calibre deck.
fn translated(a: Allocator) ![]const u8 {
    const t = try sources.translate(a, try sources.named(a, "freepdk45_drc"));
    const text = t.text orelse return error.TestNothingTranslated;
    assert(t.precision.?.integer().? == dbu_per_um);
    return text;
}

/// The offset of the 16 bytes of the first `UNITS` record of `bytes`.
fn unitsAt(bytes: []const u8) !usize {
    var at: usize = 0;
    while (at + 4 <= bytes.len) {
        const len = std.mem.readInt(u16, bytes[at..][0..2], .big);
        if (len < 4) return error.TestMalformedGds;
        if (std.mem.readInt(u16, bytes[at + 2 ..][0..2], .big) == 0x0305 and len == 20) return at + 4;
        at += len;
    }
    return error.TestMalformedGds;
}

/// Writes the width and spacing structures under `dir`, each a layout of
/// one top cell, its `UNITS` record taken from `cell` (an OpenRAM cell).
fn structures(a: Allocator, dir: []const u8, cell: []const u8) ![]const Case {
    const bytes = try std.Io.Dir.cwd().readFileAlloc(io, cell, a, .limited(64 << 20));
    const at = try unitsAt(bytes);
    const units = bytes[at..][0..16];
    var out: std.ArrayList(Case) = .empty;
    for (limits) |l| {
        const long = @max(4000, 10 * l.width);
        const wide = 2 * l.width;
        const cases = [_]struct { []const u8, []const struct { u16, u16, [4]i32 }, u1, bool }{
            .{ "width_fail", &.{.{ l.stream, 0, .{ 0, 0, l.width - miss, long } }}, 0, true },
            .{ "width_pass", &.{.{ l.stream, 0, .{ 0, 0, l.width, long } }}, 0, false },
            .{ "space_fail", &.{ .{ l.stream, 0, .{ 0, 0, wide, long } }, .{ l.stream, 0, .{ wide + l.space - miss, 0, 2 * wide + l.space - miss, long } } }, 1, true },
            .{ "space_pass", &.{ .{ l.stream, 0, .{ 0, 0, wide, long } }, .{ l.stream, 0, .{ wide + l.space, 0, 2 * wide + l.space, long } } }, 1, false },
        };
        for (cases) |c| {
            const name = try std.fmt.allocPrint(a, "{s}_{s}", .{ l.name, c[0] });
            var lib: std.ArrayList(u8) = .empty;
            try gds.writeLibrary(a, &.{.{ .name = "TOP", .rects = c[1] }}, &lib);
            @memcpy(lib.items[try unitsAt(lib.items)..][0..16], units);
            const path = try std.fmt.allocPrint(a, "{s}/{s}.gds", .{ dir, name });
            try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = lib.items });
            try out.append(a, .{ .name = name, .gds = path, .check = l.checks[c[2]], .fail = c[3] });
        }
    }
    return out.items;
}

/// Every OpenRAM FreePDK45 library cell.
fn cells(a: Allocator, lib: []const u8) ![]const Case {
    const names = [_][]const u8{ "cell_1rw", "cell_2rw", "dff", "dummy_cell_1rw", "dummy_cell_2rw", "replica_cell_1rw", "replica_cell_2rw", "sense_amp", "tri_gate", "write_driver" };
    var out: std.ArrayList(Case) = .empty;
    for (names) |n| try out.append(a, .{ .name = n, .gds = try std.fmt.allocPrint(a, "{s}/{s}.gds", .{ lib, n }) });
    return out.items;
}

/// GPurify's translated deck, its DRC and ERC rows, on `gds`, every stream pair `pairs` names
/// that the deck does not declare ignored: per rule id, its outcome and
/// how many violations it found.
fn ours(gpa: Allocator, a: Allocator, deck: []const u8, gds_path: []const u8, pairs: []const [2]u16, dir: []const u8) !std.StringArrayHashMapUnmanaged(Got) {
    var strings: geom.StrTable = .empty;
    var diag: ingest.deck.Diag = .{};
    const parsed = try ingest.deck.parseDeck(a, a, deck, try .init(dbu_per_um), &strings, &diag);
    var text: std.ArrayList(u8) = .empty;
    try text.appendSlice(a, deck);
    for (pairs) |p| if (parsed.layers.ofStream(p[0], p[1]) == null and !parsed.layers.isIgnored(p[0], p[1])) {
        try text.print(a, "ignore gds({d}, {d})\n", .{ p[0], p[1] });
    };
    var cwd = try std.Io.Dir.cwd().openDir(io, dir, .{});
    defer cwd.close(io);
    try cwd.writeFile(io, .{ .sub_path = "ours.deck", .data = text.items });
    var run_diag: gpurify.RunDiagnostic = .{};
    const r = try gpurify.run(gpa, a, io, cwd, .{ .layout = gds_path, .deck = "ours.deck" }, .{ .checks = .{ .drc = true, .erc = true } }, &.{}, &run_diag);
    var found: std.StringArrayHashMapUnmanaged(Got) = .empty;
    for (r.outputs.runs.items) |run| try found.put(a, try a.dupe(u8, r.loaded.strings.resolve(run.rule)), .{ .ran = run.outcome == .ran, .found = 0 });
    for (r.outputs.violations.rule.items) |rule| found.getPtr(r.loaded.strings.resolve(rule)).?.found += 1;
    return found;
}

/// Each rule of `deck` in no row or in several, each row id the deck
/// lacks, each KLayout category in no row or in several, and each row
/// category KLayout never reported, but on an `ours_missing` row (the
/// KLayout deck writes some categories only when they hold a marker).
fn gapsInto(arena: Allocator, deck: []const u8, ledger: *const Ledger, categories: []const []const u8, problems: *Problems) !void {
    var rules: std.StringArrayHashMapUnmanaged(u32) = .empty;
    var lines = std.mem.tokenizeScalar(u8, deck, '\n');
    while (lines.next()) |line| if (std.mem.startsWith(u8, line, "rule ")) {
        var f = std.mem.tokenizeScalar(u8, line, ' ');
        _ = f.next();
        try rules.put(arena, f.next().?, 0);
    };
    var checks: std.StringArrayHashMapUnmanaged(u32) = .empty;
    for (categories) |c| try checks.put(arena, c, 0);
    for (ledger.items(.ours), ledger.items(.checks), ledger.items(.status), ledger.items(.line)) |ids, cs, status, n| {
        for (ids) |id| if (rules.getPtr(id)) |k| {
            k.* += 1;
        } else try problems.append(arena, try std.fmt.allocPrint(arena, "{s}:{d}: the translation has no rule {s}", .{ ledger_path, n, id }));
        for (cs) |c| if (checks.getPtr(c)) |k| {
            k.* += 1;
        } else if (status != .ours_missing) try problems.append(arena, try std.fmt.allocPrint(arena, "{s}:{d}: the KLayout deck reported no category {s}", .{ ledger_path, n, c }));
    }
    for (rules.keys(), rules.values()) |id, k| if (k != 1) try problems.append(arena, try std.fmt.allocPrint(arena, "rule {s} is in {d} ledger rows, not 1", .{ id, k }));
    for (checks.keys(), checks.values()) |c, k| if (k != 1) try problems.append(arena, try std.fmt.allocPrint(arena, "KLayout category {s} is in {d} ledger rows, not 1", .{ c, k }));
}

// ---- tests ----

test "the translated FreePDK45 Calibre deck and OpenRAM's KLayout deck agree rule by rule as the ledger says" {
    // Oracle: a second implementation. OpenRAM's KLayout deck is written
    // by other people from the same FreePDK45 rules and run by another
    // engine; neither side's verdict is computed from the other. Each
    // difference is a ledger row with its cause.
    const gpa = testing.allocator;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var problems: Problems = .empty;
    const deck = try translated(a);
    const openram = try sources.checkout(a, "openram");
    const script = try std.fmt.allocPrint(a, "{s}/technology/freepdk45/tech/freepdk45.lydrc", .{openram});
    const lib = try std.fmt.allocPrint(a, "{s}/technology/freepdk45/gds_lib", .{openram});
    const text = try std.Io.Dir.cwd().readFileAlloc(io, try std.fmt.allocPrint(a, "{s}/{s}", .{ @import("paths").root, ledger_path }), a, .unlimited);
    const ledger = try ledger_.read(a, ledger_path, text, &problems);
    try ledger_.statusesDefinedInto(a, ledger_path, text, &problems);

    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try tmp.dir.realPathFileAlloc(io, ".", a);
    const cases = try std.mem.concat(a, Case, &.{ try cells(a, lib), try structures(a, dir, try std.fmt.allocPrint(a, "{s}/cell_1rw.gds", .{lib})) });
    const tallies = try a.alloc(Tally, ledger.len);
    @memset(tallies, .{});
    var categories: std.StringArrayHashMapUnmanaged(void) = .empty;
    var refusals: std.ArrayList([]const u8) = .empty;
    for (cases) |c| {
        var case_arena: std.heap.ArenaAllocator = .init(gpa);
        defer case_arena.deinit();
        const ca = case_arena.allocator();
        const sub = try std.fmt.allocPrint(ca, "{s}/{s}", .{ dir, c.name });
        try std.Io.Dir.cwd().createDirPath(io, sub);
        const report = try std.fmt.allocPrint(ca, "{s}/foundry0.lyrdb", .{sub});
        const switches = [_][2][]const u8{.{ "output", report }};
        const layout: klayout.Layout = .{ .name = c.name, .gds = c.gds, .style = .whole, .runs = &.{.{ .script = script, .switches = &switches }} };
        const prepared = try klayout.prepare(ca, &layout, sub);
        const kl = try klayout.foundry(ca, &layout, sub);
        var marked: std.StringArrayHashMapUnmanaged(usize) = .empty;
        for (kl.markers.keys(), kl.markers.values()) |k, m| {
            const key = try std.mem.replaceOwned(u8, a, k, " ", "_");
            try categories.put(a, key, {});
            try marked.put(ca, key, m.items.len);
        }
        if (c.check) |k| if (((marked.get(k) orelse 0) != 0) != c.fail) {
            try problems.append(a, try std.fmt.allocPrint(a, "{s}: KLayout's {s} {s}", .{ c.name, k, if (c.fail) "does not flag it" else "flags it" }));
        };
        const us = try ours(gpa, ca, deck, c.gds, prepared.pairs, sub);
        for (ledger.items(.ours), ledger.items(.checks), ledger.items(.status), tallies) |ids, cs, status, *t| {
            if (status != .agrees and status != .differs) continue;
            var flagged = false;
            var refused = false;
            for (ids) |id| {
                const got = us.get(id) orelse return error.TestRuleNotRun;
                if (!got.ran) try refusals.append(a, try std.fmt.allocPrint(a, "{s}\t{s}", .{ c.name, id }));
                refused = refused or !got.ran;
                flagged = flagged or got.found != 0;
            }
            if (refused) continue;
            const theirs = for (cs) |k| {
                if ((marked.get(k) orelse 0) != 0) break true;
            } else false;
            t.compared += 1;
            if (flagged == theirs) continue;
            const ours_ids = try std.mem.join(a, " ", ids);
            try t.differences.append(a, try std.fmt.allocPrint(a, "{s}\t{s}\t{s} flags", .{ c.name, ours_ids, if (flagged) "ours" else "theirs" }));
        }
    }

    try gapsInto(a, deck, &ledger, categories.keys(), &problems);
    var differences: std.ArrayList([]const u8) = .empty;
    for (ledger.items(.status), ledger.items(.line), tallies) |status, n, t| switch (status) {
        .agrees => for (t.differences.items) |d| try problems.append(a, try std.fmt.allocPrint(a, "{s}:{d} agrees, but: {s}", .{ ledger_path, n, d })),
        .differs => {
            if (t.differences.items.len == 0) try problems.append(a, try std.fmt.allocPrint(a, "{s}:{d} differs, but no layout shows it", .{ ledger_path, n }));
            try differences.appendSlice(a, t.differences.items);
        },
        else => {},
    };
    try record.heldInto(a, differences_path, "difference", differences.items, &problems);
    try record.heldInto(a, refused_path, "refusal", refusals.items, &problems);
    for (problems.items) |p| std.debug.print("{s}\n", .{p});
    try testing.expectEqual(@as(usize, 0), problems.items.len);
}
