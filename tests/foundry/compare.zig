//! The foundry-ledger spine: one shipped deck, its ledger and the layouts
//! both tools check → every way the measurement contradicts the ledger or
//! its records, as named problems. Ported from tests/foundry/main.rs
//! (`cross_check`, `compare`), plus three name-list records the Rust
//! lacked (record.zig).
//!
//! Per layout: KLayout finds the structures and runs the foundry deck
//! (klayout.zig), GPurify runs the shipped deck (ours.zig). For every
//! `agrees` or `differs` row and every structure the row applies to (a
//! labelled structure of one of its foundry ids, or any cell or whole
//! layout, where the foundry deck ran one of its checks), each side either
//! gives the structure's verdict or is a difference: `<side> <flags|misses>`
//! on `<layout> <kind> <labels> <box>`. On a structure another check's
//! label names, which has no verdict for the row, the two sides are held to
//! each other, and one that flags alone is a crossing (cross.zig). Then, by
//! name:
//! - an `agrees` row has neither, a `differs` row has exactly the
//!   differences `tests/xcheck/<deck>.differences.tsv` records and the
//!   crossings `tests/xcheck/<deck>.cross.tsv` does, one at least, and each
//!   row is compared on a structure of its own;
//! - every rule of the deck has one row, every category the foundry deck
//!   reported has a row, and every id of a compared row is a rule
//!   GPurify's DRC ran (not skipped);
//! - each `theirs_missing` rule (no foundry check to pair with) leaves every
//!   library cell clean: its flags, and the rules GPurify did not run, are
//!   exactly those `tests/xcheck/<deck>.theirs_missing.tsv` records;
//! - every comparison not made because GPurify refused is one
//!   `tests/xcheck/<deck>.refused.tsv` records.
//! A recorded line that is gone fails like an unrecorded one, until the
//! record follows (`-Dupdate-goldens` rewrites it, and fails).
//!
//! GPurify refuses to load a layout whose odd polygon (an edge off the
//! octilinear axes, a self-crossing boundary) is on a device's channel
//! layers (`error.Geometry` from extraction), and refuses a rule whose
//! layer holds one. Such a layout is read from KLayout's copy without the
//! odd polygons and their structures, every rule marked refused; a refused
//! rule takes its flags from that copy and is not compared on a structure
//! holding an odd polygon. Each is a line of the refused record.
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
const record = @import("record.zig");
const cross = @import("cross.zig");
const io = testing.io;

/// Per ledger row: its own structures compared, each difference's key, and
/// each crossing's on another check's structure.
const Tally = struct { compared: u32 = 0, differences: std.ArrayList([]const u8) = .empty, crossed: std.ArrayList([]const u8) = .empty };

/// The lines of the refused and theirs_missing records, as measured.
const Unmeasured = struct { refused: std.ArrayList([]const u8) = .empty, unpaired: std.ArrayList([]const u8) = .empty };

/// GPurify's rules on one layout; `whole`: the layout as drawn was
/// refused, and every rule read the copy without odd polygons.
const Read = struct { us: Ours, whole: bool };

/// Holds `pdks/<deck>.deck` to `tests/xcheck/<deck>.tsv` and its records
/// on `layouts`, appending every contradiction to `problems`. `arena` holds
/// the ledger and the problems; each layout's runs live in an arena of
/// their own.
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
    var unmeasured: Unmeasured = .{};

    for (layouts) |layout_in| {
        var layout_arena: std.heap.ArenaAllocator = .init(gpa);
        defer layout_arena.deinit();
        const a = layout_arena.allocator();
        var tmp = testing.tmpDir(.{});
        defer tmp.cleanup();
        const dir = try tmp.dir.realPathFileAlloc(io, ".", a);
        var layout = layout_in;
        if (layout.style.written()) layout.gds = try std.fmt.allocPrint(a, "{s}/{s}.gds", .{ dir, layout.name });
        const prepared = try klayout.prepare(a, &layout, dir);
        const kl = try klayout.foundry(a, &layout, dir);
        for (kl.markers.keys()) |c| try categories.put(arena, try arena.dupe(u8, c), {});
        const got = try ours(gpa, a, deck_text, &layout, prepared.pairs, dir);
        if (got.whole) try unmeasured.refused.append(arena, try std.fmt.allocPrint(arena, "*\t{s}\tlayout\t-\t-", .{layout.name}));
        for (got.us.keys(), got.us.values()) |id, r| if (r.outcome != .skipped) try ran.put(arena, try arena.dupe(u8, id), {});
        try compare(arena, &ledger, &layout, prepared.regions, &kl, &got.us, tallies, &unmeasured);
        if (layout.style == .cells) try unpairedInto(arena, &ledger, &layout, prepared.regions, &got.us, &unmeasured);
    }

    for (categories.keys()) |c| if (!ledgered(&ledger, c)) {
        try problems.append(arena, try std.fmt.allocPrint(arena, "foundry check {s} has no ledger row", .{c}));
    };
    try verdictsInto(arena, deck, &ledger, tallies, &ran, problems);
    var differences: std.ArrayList([]const u8) = .empty;
    var crossed: std.ArrayList([]const u8) = .empty;
    for (ledger.items(.status), tallies) |status, t| {
        if (status == .differs) try differences.appendSlice(arena, t.differences.items);
        try crossed.appendSlice(arena, t.crossed.items);
    }
    try cross.heldInto(arena, try std.fmt.allocPrint(arena, "tests/xcheck/{s}.cross.tsv", .{deck}), crossed.items, problems);
    try record.heldInto(arena, try std.fmt.allocPrint(arena, "tests/xcheck/{s}.differences.tsv", .{deck}), "difference", differences.items, problems);
    try record.heldInto(arena, try std.fmt.allocPrint(arena, "tests/xcheck/{s}.theirs_missing.tsv", .{deck}), "theirs_missing line", unmeasured.unpaired.items, problems);
    try record.heldInto(arena, try std.fmt.allocPrint(arena, "tests/xcheck/{s}.refused.tsv", .{deck}), "refusal", unmeasured.refused.items, problems);
}

// ---- private ----

fn read(arena: Allocator, comptime fmt: []const u8, arg: []const u8) ![]const u8 {
    const rel = try std.fmt.allocPrint(arena, fmt, .{arg});
    const path = try std.fmt.allocPrint(arena, "{s}/{s}", .{ paths.root, rel });
    return std.Io.Dir.cwd().readFileAlloc(io, path, arena, .unlimited);
}

/// GPurify on the layout. A layout it refuses to load for an odd polygon
/// (`error.Geometry`) is read from `<dir>/manhattan.gds`, every rule
/// marked refused; a rule refused on the layout as drawn takes its flags
/// from that copy. Every other error is the caller's.
fn ours(gpa: Allocator, a: Allocator, deck: []const u8, layout: *const Layout, pairs: []const [2]u16, dir: []const u8) !Read {
    const manhattan = try std.fmt.allocPrint(a, "{s}/manhattan.gds", .{dir});
    var us = ours_.ours(gpa, a, deck, layout.gds, pairs, dir) catch |err| switch (err) {
        error.Geometry => {
            var again = try ours_.ours(gpa, a, deck, manhattan, pairs, dir);
            for (again.values()) |*r| r.outcome = .refused;
            return .{ .us = again, .whole = true };
        },
        else => return err,
    };
    const refused = for (us.values()) |r| (if (r.outcome == .refused) break true) else false;
    if (!refused) return .{ .us = us, .whole = false };
    const again = try ours_.ours(gpa, a, deck, manhattan, pairs, dir);
    for (us.keys(), us.values()) |id, *r| if (r.outcome == .refused) {
        const other = again.get(id) orelse continue;
        r.at = other.at;
    };
    assert(us.count() != 0);
    return .{ .us = us, .whole = false };
}

/// Each structure against each comparable row whose check the foundry deck
/// ran: its verdict where the row's label names it, else the two sides'
/// flags against each other.
fn compare(arena: Allocator, ledger: *const Ledger, layout: *const Layout, regions: []const Region, kl: *const Foundry, us: *const Ours, tallies: []Tally, unmeasured: *Unmeasured) !void {
    assert(tallies.len == ledger.len);
    const rows = ledger.slice();
    for (regions, 0..) |region, at| {
        const labelled = region.kind == .pass or region.kind == .fail;
        for (rows.items(.status), rows.items(.ours), rows.items(.foundry), rows.items(.checks), tallies) |status, ids, foundry_ids, checks, *tally| {
            if (status != .agrees and status != .differs) continue;
            const own = !labelled or anyIn(foundry_ids, region.labels);
            // Only where the foundry deck ran the check: a unit run holds
            // one table, and a sheet of cells is no die for density.
            if (!anyIn(checks, kl.markers.keys())) continue;
            var refused: std.ArrayList([]const u8) = .empty;
            if (region.odd and try refusedInto(arena, ids, us, layout.name, &region, &refused)) {
                if (own) try unmeasured.refused.appendSlice(arena, refused.items);
                continue;
            }
            if (!own) {
                if (!cross.seen(regions, at)) try crossedInto(arena, tally, ids[0], cross.side(regions, at, kl, checks, us, ids), layout.name, &region);
                continue;
            }
            const theirs = theirsAt: for (checks) |c| {
                const boxes = kl.markers.get(c) orelse continue;
                for (boxes.items) |b| if (klayout.touches(b, region.at)) break :theirsAt true;
            } else false;
            const mine = cross.flagged(us, ids, region.at);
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

/// A crossing's line, if `side` is one; markers over several structures get
/// one line per row and layout.
fn crossedInto(arena: Allocator, tally: *Tally, rule: []const u8, side: cross.Side, layout: []const u8, region: *const Region) !void {
    const line = switch (side) {
        .same => return,
        .gpurify, .foundry => try std.fmt.allocPrint(arena, "{s}\t{t}\t{s}", .{ rule, side, try place(arena, layout, region) }),
        .several => try std.fmt.allocPrint(arena, "{s}\tfoundry\t{s}\tseveral\t-\t-", .{ rule, layout }),
    };
    if (side == .several) for (tally.crossed.items) |l| if (std.mem.eql(u8, l, line)) return;
    try tally.crossed.append(arena, line);
}

/// Whether any of `wanted` is in `have`.
fn anyIn(wanted: []const []const u8, have: []const []const u8) bool {
    for (wanted) |w| for (have) |h| if (std.mem.eql(u8, w, h)) return true;
    return false;
}

/// Appends a refused-record line per id of `ids` GPurify refused, on a
/// structure holding an odd polygon; whether it appended any.
fn refusedInto(arena: Allocator, ids: []const []const u8, us: *const Ours, layout: []const u8, region: *const Region, out: *std.ArrayList([]const u8)) !bool {
    assert(region.odd);
    const before = out.items.len;
    for (ids) |id| {
        const r = us.get(id) orelse continue;
        if (r.outcome != .refused) continue;
        try out.append(arena, try std.fmt.allocPrint(arena, "{s}\t{s}", .{ id, try place(arena, layout, region) }));
    }
    return out.items.len != before;
}

/// A structure's name: layout, kind, labels, box.
fn place(arena: Allocator, layout: []const u8, region: *const Region) ![]const u8 {
    const labels = try std.mem.join(arena, "/", region.labels);
    const b = region.at;
    return std.fmt.allocPrint(arena, "{s}\t{t}\t{s}\t{d} {d} {d} {d}", .{ layout, region.kind, labels, b[0], b[1], b[2], b[3] });
}

/// A difference's name: rule, side, verdict, structure.
fn key(arena: Allocator, rule: []const u8, side: []const u8, flagged: bool, layout: []const u8, region: *const Region) ![]const u8 {
    const verdict = if (flagged) "flags" else "misses";
    return std.fmt.allocPrint(arena, "{s}\t{s}\t{s}\t{s}", .{ rule, side, verdict, try place(arena, layout, region) });
}

/// Each `theirs_missing` rule on each library cell of a sheet: a flag, or
/// (once per layout) a rule GPurify did not run or skipped, is a line of
/// the theirs_missing record; a refusal on an odd cell, of the refused one.
fn unpairedInto(arena: Allocator, ledger: *const Ledger, layout: *const Layout, regions: []const Region, us: *const Ours, unmeasured: *Unmeasured) !void {
    assert(layout.style == .cells);
    for (ledger.items(.status), ledger.items(.ours)) |status, ids| {
        if (status != .theirs_missing) continue;
        for (ids) |id| {
            const r = us.get(id) orelse {
                try unmeasured.unpaired.append(arena, try std.fmt.allocPrint(arena, "{s}\tnot_run\t{s}\t-\t-", .{ id, layout.name }));
                continue;
            };
            if (r.outcome == .skipped) {
                try unmeasured.unpaired.append(arena, try std.fmt.allocPrint(arena, "{s}\tskipped\t{s}\t-\t-", .{ id, layout.name }));
                continue;
            }
            for (regions) |*region| {
                assert(region.kind == .cell);
                if (region.odd and try refusedInto(arena, &.{id}, us, layout.name, region, &unmeasured.refused)) continue;
                const flagged = for (r.at.items) |p| (if (klayout.holds(region.at, p)) break true) else false;
                if (!flagged) continue;
                const b = region.at;
                try unmeasured.unpaired.append(arena, try std.fmt.allocPrint(arena, "{s}\tflags\t{s}\t{s}\t{d} {d} {d} {d}", .{ id, layout.name, region.labels[0], b[0], b[1], b[2], b[3] }));
            }
        }
    }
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
        const differs = t.differences.items.len + t.crossed.items.len;
        measured[@intFromBool(differs != 0)] += 1;
        if (t.compared == 0) {
            try problems.append(arena, try std.fmt.allocPrint(arena, "{s}: compared nowhere", .{name}));
        } else if (status == .agrees and differs != 0) {
            try problems.append(arena, try std.fmt.allocPrint(arena, "{s}: marked agrees, differs on {d} structures, first {s}", .{ name, differs, if (t.differences.items.len != 0) t.differences.items[0] else t.crossed.items[0] }));
        } else if (status == .differs and differs == 0) {
            try problems.append(arena, try std.fmt.allocPrint(arena, "{s}: marked differs, agrees on every structure compared", .{name}));
        }
    }
    std.debug.print("{s}: ledger agrees {d}, differs {d}, ours_missing {d}, theirs_missing {d}, not_comparable {d}; measured agreeing {d}, differing {d}\n", .{
        deck,                        listed.get(.agrees),         listed.get(.differs), listed.get(.ours_missing),
        listed.get(.theirs_missing), listed.get(.not_comparable), measured[0],          measured[1],
    });
}
