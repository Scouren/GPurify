//! The synthetic benchmark layouts (testgen/synth) at small sizes: GPurify's
//! DRC report against the injected violation list, which the generator
//! knows by construction, as name lists; and the same layouts moved,
//! mirrored and turned. `zig build bench-e2e` runs the same comparison at
//! every size of its sweep.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const gpurify = @import("gpurify");
const ingest = @import("ingest");
const testgen = @import("testgen");
const synth = testgen.synth;
const answer = synth.answer;
const gpa = testing.allocator;
const io = testing.io;

/// The seeds every test sweeps: each draws other defect counts, sizes,
/// magnitudes and block slots.
const seeds = [_]u64{ 1, 2, 3, 0xBE7C4 };

/// One run's findings, and whether every rule of the deck ran.
const Report = struct { found: answer.Found, all_ran: bool };

// ---- private ----

/// GPurify's DRC on `s`, through the loader a run uses: the GDSII bytes
/// and the generated deck, written to a scratch directory.
fn drc(arena: Allocator, s: *const synth.Synth) !Report {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var deck: std.Io.Writer.Allocating = .init(arena);
    try synth.scripts.deckText(&deck.writer, s.window);
    try tmp.dir.writeFile(io, .{ .sub_path = "synth.deck", .data = deck.written() });
    var bytes: std.ArrayList(u8) = .empty;
    try synth.writeGds(arena, s, &bytes);
    var diag: gpurify.LoadDiagnostic = .{};
    const loaded = try gpurify.loadBytes(gpa, arena, io, tmp.dir, .{ .layout = "synth.gds", .deck = "synth.deck" }, bytes.items, &.{}, &diag);
    var ediag: gpurify.ExtractDiagnostic = .none;
    const extracted = try gpurify.extract(gpa, arena, &loaded, &ediag);
    var out: gpurify.Outputs = .{};
    _ = try gpurify.runChecks(gpa, arena, &loaded, &extracted, .{ .checks = .{ .drc = true } }, &out);
    const v = &out.violations;
    const rules = try arena.alloc([]const u8, v.len());
    const at = try arena.alloc([2]i64, v.len());
    for (rules, at, v.rule.items, v.at.items) |*r, *a, id, p| {
        r.* = loaded.strings.resolve(id);
        a.* = .{ p.x, p.y };
    }
    var ran: u32 = 0;
    for (out.runs.items) |run| ran += @intFromBool(run.outcome == .ran);
    return .{ .found = .{ .rule = rules, .at = at }, .all_ran = ran == std.enums.values(answer.Kind).len and out.runs.items.len == ran };
}

/// Fails, printing both lists, unless they are equal.
fn expectSameNames(expected: []const []const u8, got: []const []const u8) !void {
    const same = expected.len == got.len and for (expected, got) |e, g| {
        if (!std.mem.eql(u8, e, g)) break false;
    } else true;
    if (same) return;
    std.debug.print("expected (injected):\n", .{});
    for (expected) |e| std.debug.print("  {s}\n", .{e});
    std.debug.print("got (reported):\n", .{});
    for (got) |g| std.debug.print("  {s}\n", .{g});
    return error.TestReportDiffers;
}

test "synthetic layouts: the DRC report is exactly the injected list, by rule and place" {
    // Oracle: construction: the generator drew each defect, and only those
    // break a rule (the background clears every limit with margin), so the
    // report must name each injected marker once and nothing else. The
    // dense block is drawn both ways (a tile array; one wide square).
    for (seeds) |seed| for ([_]u64{ 2_000, 20_000 }, [_]bool{ false, true }) |shapes, wide_fill| {
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        const a = arena.allocator();
        const s = try synth.generate(a, .{ .seed = seed, .shapes = shapes, .wide_fill = wide_fill });
        const r = try drc(a, &s);
        try testing.expect(r.all_ran);
        try expectSameNames(try answer.expectedNames(a, s.kind, s.box), try answer.foundNames(a, s.kind, s.box, r.found));
    };
}

test "synthetic layouts: moved, mirrored and turned, the report moves with the layout" {
    // Oracle: metamorphic: a rigid motion of the whole die moves every
    // finding with it. The transformed run must match the transformed
    // markers, and each finding must land within one grid unit of where
    // the motion takes the untransformed run's finding for the same
    // marker (midpoints round down, so a mirror may shift one by a unit).
    const motions = [_]synth.Transform{
        .{ .offset = .{ -123_457, 98_765 } },
        .{ .reflect = true },
        .{ .quarter_turns = 1, .offset = .{ 5_000, -7_000 } },
        .{ .quarter_turns = 2 },
        .{ .reflect = true, .quarter_turns = 3, .offset = .{ 1, 1 } },
    };
    for (seeds[0..2]) |seed| {
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        const a = arena.allocator();
        const s = try synth.generate(a, .{ .seed = seed, .shapes = 2_000 });
        const base = (try drc(a, &s)).found;
        for (motions) |t| {
            const moved = try synth.transformed(a, &s, t);
            const r = try drc(a, &moved);
            try testing.expect(r.all_ran);
            try expectSameNames(try answer.expectedNames(a, moved.kind, moved.box), try answer.foundNames(a, moved.kind, moved.box, r.found));
            for (base.rule, base.at) |rule, at| {
                const m = answer.markerOf(s.kind, s.box, rule, at[0], at[1]).?;
                const want = t.point(at[0], at[1]);
                const got = for (r.found.rule, r.found.at) |rr, ra| {
                    if (answer.markerOf(moved.kind, moved.box, rr, ra[0], ra[1])) |k| if (k == m) break ra;
                } else return error.TestMarkerLost;
                try testing.expect(@abs(got[0] - want[0]) <= 1 and @abs(got[1] - want[1]) <= 1);
            }
        }
    }
}

test "synthetic layouts: the flat shape count by construction is the reader's count" {
    // Oracle: two counts: the generator adds up what it placed, the GDSII
    // reader multiplies its parsed hierarchy out (flat_count.zig); the
    // sweep's sizes are quoted from the first, so they must agree.
    for (seeds) |seed| for ([_]u64{ 2_000, 1_000_000, 300_000_000 }) |shapes| for ([_]bool{ false, true }) |wide_fill| {
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        const a = arena.allocator();
        const s = try synth.generate(a, .{ .seed = seed, .shapes = shapes, .wide_fill = wide_fill });
        var bytes: std.ArrayList(u8) = .empty;
        try synth.writeGds(a, &s, &bytes);
        var strings: @import("geom").StrTable = .empty;
        var diag: ingest.gds.Diagnostic = .{};
        const lib = try ingest.gds.Library.parse(a, bytes.items, &strings, &diag);
        // Every root's polygons are counted: an unplaced cell would show.
        try testing.expectEqual(s.flat_shapes, try ingest.layout.flatPolygons(a, &lib, &diag));
        // From 10^6 shapes the target is met within 15% (below it, the
        // density defects empty or fill a large share of the few blocks),
        // and the file stays hierarchical.
        if (shapes >= 1_000_000) try testing.expect(@abs(@as(f64, @floatFromInt(s.flat_shapes)) / @as(f64, @floatFromInt(shapes)) - 1.0) < 0.15);
        try testing.expect(bytes.items.len < 64 * 1024);
    };
}

test "synthetic layouts: one seed, one file; another seed, another file" {
    // Oracle: determinism by construction (no clock, no address in the
    // output): two builds of a seed give equal bytes, two seeds do not.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var files: [3]std.ArrayList(u8) = @splat(.empty);
    for (&files, [_]u64{ 7, 7, 8 }) |*f, seed| try synth.writeGds(a, &(try synth.generate(a, .{ .seed = seed, .shapes = 20_000 })), f);
    try testing.expectEqualSlices(u8, files[0].items, files[1].items);
    try testing.expect(!std.mem.eql(u8, files[0].items, files[2].items));
}
