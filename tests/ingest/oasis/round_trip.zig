//! GDSII and OASIS against each other on the fixture corpus: every GDSII
//! fixture written as OASIS by GPurify reads back to the library the GDSII
//! reader reads; the fixtures KLayout wrote as OASIS (four save modes,
//! `tests/fixtures/oasis/convert.rb`) draw what their GDSII sources draw;
//! an edit adds the same boxes to either format.

const std = @import("std");
const Allocator = std.mem.Allocator;
const testing = std.testing;
const ingest = @import("ingest");
const geom = @import("geom");
const paths = @import("paths");
const flat = @import("flat.zig");
const gds = ingest.gds;
const io = testing.io;

/// The GDSII source of each KLayout-written fixture, by stem.
const sources = [_][2][]const u8{
    .{ "conformance", "_source/conformance.gds" },
    .{ "NAND2x1_ASAP7_75t_R", "asap7/NAND2x1_ASAP7_75t_R.gds" },
    .{ "diffpair", "pex_spice/diffpair.gds" },
};

/// One read: the library and the strings it interned.
const Read = struct {
    lib: gds.Library,
    strings: geom.StrTable = .empty,

    fn deinit(r: *Read) void {
        r.lib.deinit(testing.allocator);
        r.strings.deinit(testing.allocator);
    }
};

// ---- private ----

fn read(bytes: []const u8, diag: *gds.Diagnostic) gds.Error!Read {
    var strings: geom.StrTable = .empty;
    errdefer strings.deinit(testing.allocator);
    const lib = try gds.Library.parse(testing.allocator, bytes, &strings, diag);
    return .{ .lib = lib, .strings = strings };
}

/// Every file under `tests/fixtures` ending in `suffix`, as paths relative
/// to it, sorted.
fn fixturesEnding(arena: Allocator, suffix: []const u8) ![][]const u8 {
    const root = try std.fmt.allocPrint(arena, "{s}/tests/fixtures", .{paths.root});
    var dir = try std.Io.Dir.cwd().openDir(io, root, .{ .iterate = true });
    defer dir.close(io);
    var walker = try dir.walk(arena);
    defer walker.deinit();
    var out: std.ArrayList([]const u8) = .empty;
    while (try walker.next(io)) |entry| {
        if (entry.kind == .file and std.mem.endsWith(u8, entry.path, suffix)) try out.append(arena, try arena.dupe(u8, entry.path));
    }
    std.mem.sort([]const u8, out.items, {}, struct {
        fn less(_: void, a: []const u8, b: []const u8) bool {
            return std.mem.lessThan(u8, a, b);
        }
    }.less);
    return out.items;
}

fn fixture(arena: Allocator, sub: []const u8) ![]u8 {
    const path = try std.fmt.allocPrint(arena, "{s}/tests/fixtures/{s}", .{ paths.root, sub });
    return std.Io.Dir.cwd().readFileAlloc(io, path, arena, .unlimited);
}

/// Fails unless `b` is `a` in meaning: the grid, the strings in interning
/// order (so every id is the same), the cell, shape, text and coordinate
/// tables column for column, and each placement's elements in order (an
/// array's encoding may differ, never its elements).
fn expectSameLibrary(a: *const Read, b: *const Read) !void {
    var diag: gds.Diagnostic = .{};
    try testing.expectEqual(a.lib.grid(&diag), b.lib.grid(&diag));
    try testing.expectEqualSlices(u8, a.strings.bytes.items, b.strings.bytes.items);
    try testing.expectEqualSlices(u32, a.strings.ends.items, b.strings.ends.items);
    inline for (.{ "cells", "elems", "texts" }) |table| {
        const x = @field(a.lib, table);
        const y = @field(b.lib, table);
        try testing.expectEqual(x.len, y.len);
        const info = @typeInfo(@TypeOf(x.get(0))).@"struct";
        inline for (info.field_names, info.field_types) |name, T| {
            const field = @field(std.meta.FieldEnum(@TypeOf(x.get(0))), name);
            try testing.expectEqualSlices(T, x.items(field), y.items(field));
        }
    }
    try testing.expectEqualSlices(i64, a.lib.xs.items, b.lib.xs.items);
    try testing.expectEqualSlices(i64, a.lib.ys.items, b.lib.ys.items);
    try testing.expectEqual(a.lib.refs.len, b.lib.refs.len);
    for (0..a.lib.refs.len) |i| {
        const x = a.lib.refs.get(i);
        const y = b.lib.refs.get(i);
        try testing.expectEqual(x.cell, y.cell);
        try testing.expectEqual(x.child, y.child);
        try testing.expectEqual(@as(u64, x.cols) * x.rows, @as(u64, y.cols) * y.rows);
        var k: u64 = 0;
        // Row by row, as the flattener walks an array.
        while (k < @as(u64, x.cols) * x.rows) : (k += 1) {
            const ex = x.element(@intCast(k / x.cols), @intCast(k % x.cols));
            const ey = y.element(@intCast(k / y.cols), @intCast(k % y.cols));
            try testing.expectEqual(ex, ey);
        }
    }
}

// ---- tests ----

test "every GDSII fixture written as OASIS reads back to the same library" {
    // Oracle: round trip through the GDSII reader, an independent reader of
    // the same layout: GDSII → GPurify's OASIS writer → GPurify's OASIS
    // reader gives the very library the GDSII reader gives (ids, rings
    // vertex for vertex, placements element for element), and a fixture
    // the GDSII reader refuses the writer refuses with the same error.
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    const names = try fixturesEnding(arena, ".gds");
    try testing.expect(names.len >= 170);
    for (names) |name| {
        errdefer std.debug.print("fixture {s}\n", .{name});
        const stream = try fixture(arena, name);
        var diag: gds.Diagnostic = .{};
        var a = read(stream, &diag) catch |err| {
            try testing.expectError(err, ingest.oasis.fromGds(testing.allocator, stream, &diag));
            continue;
        };
        defer a.deinit();
        const bytes = try ingest.oasis.fromGds(testing.allocator, stream, &diag);
        defer testing.allocator.free(bytes);
        try testing.expect(ingest.oasis.isOasis(bytes));
        var b = try read(bytes, &diag);
        defer b.deinit();
        try expectSameLibrary(&a, &b);
    }
}

test "KLayout's OASIS of a fixture draws what the GDSII fixture draws" {
    // Oracle: KLayout 0.30.12 as an independent writer (convert.rb: no
    // compression, strict name tables with offsets in END, CBLOCKs at
    // compression 10, standard properties and bounding boxes): GPurify reads
    // from each the shapes and texts, placed, it reads from the GDSII
    // source, ring for ring up to where a ring starts and its winding.
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    const names = try fixturesEnding(arena, ".oas");
    var converted: std.ArrayList([]const u8) = .empty;
    for (names) |name| if (std.mem.startsWith(u8, name, "oasis/klayout/")) try converted.append(arena, name);
    try testing.expectEqual(sources.len * 4, converted.items.len);
    for (converted.items) |name| {
        const base = std.fs.path.basename(name);
        const stem = base[0..std.mem.indexOfScalar(u8, base, '.').?];
        const source = for (sources) |s| (if (std.mem.eql(u8, s[0], stem)) break s[1]) else return error.NoSource;
        var diag: gds.Diagnostic = .{};
        var a = try read(try fixture(arena, source), &diag);
        defer a.deinit();
        var b = read(try fixture(arena, name), &diag) catch |err| {
            std.debug.print("{s}: {t} at record {d}, offset {d}\n", .{ name, err, diag.record, diag.offset });
            return err;
        };
        defer b.deinit();
        try testing.expectEqual(a.lib.grid(&diag), b.lib.grid(&diag));
        try flat.expectSameLines(name, try flat.linesOf(arena, &a.lib, &a.strings), try flat.linesOf(arena, &b.lib, &b.strings));
    }
}

test "an edit adds the same boxes to an OASIS file as to its GDSII source" {
    // Oracle: the GDSII edit (gds_edit.withBoxes) as the reference: every
    // root is placed at the origin, so the boxes drawn after either edit are
    // the same lines; the OASIS edit of a file whose root ends inside a
    // CBLOCK (KLayout's packed mode) and of one without CBLOCKs alike.
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    const gpa = testing.allocator;
    const boxes = [_]ingest.layout.StreamBox{
        .{ .stream = .{ 7, 1 }, .box = .{ .xlo = -50, .ylo = 10, .xhi = 20, .yhi = 30 } },
        .{ .stream = .{ 7, 1 }, .box = .{ .xlo = 100, .ylo = 100, .xhi = 120, .yhi = 101 } },
        .{ .stream = .{ 8, 0 }, .box = .{ .xlo = 0, .ylo = 0, .xhi = 5, .yhi = 5 } },
    };
    for (sources) |s| for ([_][]const u8{ "plain", "packed" }) |mode| {
        var diag: gds.Diagnostic = .{};
        const stream = try ingest.layout.withBoxes(arena, try fixture(arena, s[1]), &boxes, &diag);
        var a = try read(stream, &diag);
        defer a.deinit();
        const name = try std.fmt.allocPrint(arena, "oasis/klayout/{s}.{s}.oas", .{ s[0], mode });
        const edited = try ingest.layout.withBoxes(gpa, try fixture(arena, name), &boxes, &diag);
        defer gpa.free(edited);
        var b = try read(edited, &diag);
        defer b.deinit();
        try flat.expectSameLines(name, try flat.linesOf(arena, &a.lib, &a.strings), try flat.linesOf(arena, &b.lib, &b.strings));
    };
}
