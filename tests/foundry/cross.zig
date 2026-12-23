//! Crossings: what a rule does on a structure drawn for another check. A
//! structure's label gives it a verdict for the checks it names alone; on
//! every other check the foundry deck ran there, the foundry deck and
//! GPurify are held to each other. In: a layout's structures, the foundry
//! deck's markers and our findings. Out: who flags a structure, and the
//! crossings held, with their causes, to `tests/xcheck/<deck>.cross.tsv`.
//!
//! Contents:
//! - `pub const Side = enum`
//! - `pub fn side(regions: []const Region, at: usize, kl: *const Foundry, checks: []const []const u8, us: *const Ours, ids: []const []const u8) Side`
//! - `pub fn flagged(us: *const Ours, ids: []const []const u8, box: Rect) bool`
//! - `pub fn seen(regions: []const Region, at: usize) bool`
//! - `pub fn heldInto(arena: Allocator, rel: []const u8, measured: []const []const u8, problems: *Problems) !void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const testing = std.testing;
const paths = @import("paths");
const klayout = @import("klayout.zig");
const Foundry = klayout.Foundry;
const Region = klayout.Region;
const Ours = @import("ours.zig").Ours;
const Problems = @import("ledger.zig").Problems;
const record = @import("record.zig");
const io = testing.io;

/// Who flags a structure: both or neither (`same`), one side alone, or
/// (`several`) the foundry deck alone, by markers that each lie over
/// several structures (a fill, a density: a check that reads the layout).
pub const Side = enum { same, gpurify, foundry, several };

/// Holds the rows' rules `ids` and `checks` to each other on structure
/// `at`. A box of the foundry deck's that touches the structure and holds a
/// finding of ours outside it is the same finding: a unit layout's fail
/// boxes can lie side by side on one drawing, and a finding is one point.
pub fn side(regions: []const Region, at: usize, kl: *const Foundry, checks: []const []const u8, us: *const Ours, ids: []const []const u8) Side {
    assert(at < regions.len and ids.len != 0);
    const mine = flagged(us, ids, regions[at].at);
    var found: Side = if (mine) .gpurify else .same;
    for (checks) |c| {
        const boxes = kl.markers.get(c) orelse continue;
        for (boxes.items) |b| {
            if (!klayout.touches(b, regions[at].at)) continue;
            if (mine or flagged(us, ids, b)) return .same;
            if (found != .foundry) found = if (overSeveral(regions, b)) .several else .foundry;
        }
    }
    return found;
}

/// Whether one of the rules `ids` found something in `box`.
pub fn flagged(us: *const Ours, ids: []const []const u8, box: klayout.Rect) bool {
    for (ids) |id| {
        const r = us.get(id) orelse continue;
        for (r.at.items) |p| if (klayout.holds(box, p)) return true;
    }
    return false;
}

/// Whether an earlier structure has structure `at`'s box: the same place
/// under another of its texts.
pub fn seen(regions: []const Region, at: usize) bool {
    assert(at < regions.len);
    for (regions[0..at]) |r| if (std.mem.eql(i64, &r.at, &regions[at].at)) return true;
    return false;
}

/// Holds the crossings `measured` to the record at `rel`: a crossing with
/// no line, a line with no crossing and a line with no cause each fail. A
/// rewrite (`-Dupdate-goldens`) keeps the causes and gives a new line
/// `untraced`.
pub fn heldInto(arena: Allocator, rel: []const u8, measured: []const []const u8, problems: *Problems) !void {
    const path = try std.fmt.allocPrint(arena, "{s}/{s}", .{ paths.root, rel });
    const text = std.Io.Dir.cwd().readFileAlloc(io, path, arena, .unlimited) catch |err| switch (err) {
        error.FileNotFound => "",
        else => return err,
    };
    var causes = try causesOf(arena, rel, text, problems);
    const lines = try arena.alloc([]const u8, measured.len);
    for (measured, lines) |key, *line| line.* = try std.fmt.allocPrint(arena, "{s}\t{s}", .{ key, causes.get(key) orelse "untraced" });
    try record.heldInto(arena, rel, "crossing", lines, problems);
}

// ---- private ----

/// The record's cause per crossing; a line without one is a problem.
fn causesOf(arena: Allocator, rel: []const u8, text: []const u8, problems: *Problems) Allocator.Error!std.StringHashMapUnmanaged([]const u8) {
    var causes: std.StringHashMapUnmanaged([]const u8) = .empty;
    var lines = std.mem.tokenizeScalar(u8, text, '\n');
    while (lines.next()) |line| {
        if (line[0] == '#') continue;
        const tab = std.mem.findScalarLast(u8, line, '\t') orelse 0;
        if (std.mem.countScalar(u8, line, '\t') != 6 or tab + 1 == line.len) {
            try problems.append(arena, try std.fmt.allocPrint(arena, "{s}: no cause: {s}", .{ rel, line }));
            continue;
        }
        try causes.put(arena, line[0..tab], line[tab + 1 ..]);
    }
    return causes;
}

/// Whether `box` touches two structures with boxes of their own.
fn overSeveral(regions: []const Region, box: klayout.Rect) bool {
    var place: ?klayout.Rect = null;
    for (regions) |r| {
        if (!klayout.touches(box, r.at)) continue;
        if (place) |p| if (!std.mem.eql(i64, &p, &r.at)) return true;
        place = r.at;
    }
    return false;
}

// ---- tests ----

test "a crossing is a structure one side alone flags, and one finding at two points is none" {
    // Oracle: by hand. Boxes 0..10, 20..30 and 40..50 along x, the second
    // twice (it holds two rule texts: two structures, one place). A marks
    // the second; B the second and third at once; C from the second into
    // the gap; D nothing.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const second: klayout.Rect = .{ 20, 0, 30, 10 };
    const regions = [_]Region{
        .{ .kind = .pass, .labels = &.{"A"}, .at = .{ 0, 0, 10, 10 }, .odd = false },
        .{ .kind = .fail, .labels = &.{"A"}, .at = second, .odd = false },
        .{ .kind = .fail, .labels = &.{"B"}, .at = second, .odd = false },
        .{ .kind = .fail, .labels = &.{"B"}, .at = .{ 40, 0, 50, 10 }, .odd = false },
    };
    try testing.expectEqual([3]bool{ false, false, true }, .{ seen(&regions, 0), seen(&regions, 1), seen(&regions, 2) });
    var kl: Foundry = .{};
    for ([_]struct { []const u8, []const klayout.Rect }{ .{ "A", &.{.{ 22, 2, 24, 4 }} }, .{ "B", &.{.{ 25, 2, 45, 4 }} }, .{ "C", &.{.{ 28, 2, 36, 4 }} }, .{ "D", &.{} } }) |c| {
        const slot = try kl.markers.getOrPutValue(arena, c[0], .empty);
        try slot.value_ptr.appendSlice(arena, c[1]);
    }
    var us: Ours = .empty;
    for ([_]struct { []const u8, []const [2]i64 }{ .{ "none", &.{} }, .{ "first", &.{.{ 5, 5 }} }, .{ "second", &.{.{ 21, 9 }} }, .{ "gap", &.{.{ 35, 3 }} } }) |r| {
        const slot = try us.getOrPutValue(arena, r[0], .{ .outcome = .ran });
        try slot.value_ptr.at.appendSlice(arena, r[1]);
    }
    for ([_]struct { usize, []const u8, []const u8, Side }{
        .{ 0, "D", "none", .same },   .{ 0, "A", "first", .gpurify }, .{ 1, "A", "none", .foundry },
        .{ 1, "A", "second", .same }, .{ 1, "A", "gap", .foundry },   .{ 1, "B", "none", .several },
        .{ 1, "B", "second", .same }, .{ 3, "B", "none", .several },  .{ 3, "B", "gap", .same },
        .{ 1, "C", "gap", .same },    .{ 1, "C", "none", .foundry },  .{ 3, "C", "gap", .same },
    }) |c| try testing.expectEqual(c[3], side(&regions, c[0], &kl, &.{c[1]}, &us, &.{c[2]}));
    try testing.expectEqual(Side.foundry, side(&regions, 1, &kl, &.{ "B", "A" }, &us, &.{"none"}));
}

test "a crossing's cause is its line's last column, and a line without one is a named problem" {
    // Oracle: hand-written lines against the record's seven columns.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var problems: Problems = .empty;
    const text = "# header\n" ++
        "a.1\tgpurify\tt\tpass\tb.1\t0 0 1 1\tthe cause\n" ++
        "a.2\tgpurify\tt\tpass\tb.1\t0 0 1 1\n" ++
        "a.3\tgpurify\tt\tpass\tb.1\t0 0 1 1\t\n";
    const causes = try causesOf(arena, "t.tsv", text, &problems);
    try testing.expectEqual(1, causes.count());
    try testing.expectEqualStrings("the cause", causes.get("a.1\tgpurify\tt\tpass\tb.1\t0 0 1 1").?);
    try testing.expectEqualDeep(@as([]const []const u8, &.{
        "t.tsv: no cause: a.2\tgpurify\tt\tpass\tb.1\t0 0 1 1",
        "t.tsv: no cause: a.3\tgpurify\tt\tpass\tb.1\t0 0 1 1\t",
    }), problems.items);
}
