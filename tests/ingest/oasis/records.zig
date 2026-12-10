//! The OASIS reader on hand-built files, one construct each
//! (`tests/fixtures/oasis/gen.py` spells their bytes from SEMI P39): what
//! it reads matches what KLayout reads from the same bytes, and what it
//! refuses it refuses with the error and record the reader's policy names.
//! Then the writer's `END` against a CRC32 computed bit by bit here.

const std = @import("std");
const testing = std.testing;
const ingest = @import("ingest");
const geom = @import("geom");
const paths = @import("paths");
const flat = @import("flat.zig");
const gds = ingest.gds;
const io = testing.io;

/// Each refused probe, the error and the record id it names.
const refusals = [_]struct { []const u8, gds.Error, u16 }{
    .{ "angle45.oas", error.UnsupportedTransform, 18 },
    .{ "cblock_method.oas", error.UnsupportedRecord, 34 },
    .{ "circle.oas", error.UnsupportedRecord, 27 },
    .{ "crc_bad.oas", error.ChecksumMismatch, 2 },
    .{ "diagonal_path.oas", error.UnsupportedTransform, 22 },
    .{ "far.oas", error.CoordinateOutOfRange, 20 },
    .{ "mag_half.oas", error.UnsupportedTransform, 18 },
    .{ "mixed_refnums.oas", error.UnsupportedRecord, 4 },
    .{ "no_layer.oas", error.UnsupportedRecord, 20 },
    .{ "odd_type0.oas", error.UnsupportedRecord, 21 },
    .{ "outside_cell.oas", error.UnsupportedRecord, 20 },
    .{ "prop_on_placement.oas", error.UnsupportedRecord, 28 },
    .{ "short_end.oas", error.UnsupportedRecord, 2 },
    .{ "sum_bad.oas", error.ChecksumMismatch, 2 },
    .{ "truncated.oas", error.Truncated, 20 },
    .{ "unresolved.oas", error.UnsupportedRecord, 3 },
    .{ "version.oas", error.UnknownFormat, 1 },
    .{ "wide_int.oas", error.ValueOutOfRange, 20 },
    .{ "xelement.oas", error.UnsupportedRecord, 32 },
    .{ "xgeometry.oas", error.UnsupportedRecord, 33 },
};

// ---- private ----

/// The file `sub` under `tests/fixtures/oasis`, in `arena`.
fn fixture(arena: std.mem.Allocator, sub: []const u8) ![]u8 {
    const path = try std.fmt.allocPrint(arena, "{s}/tests/fixtures/oasis/{s}", .{ paths.root, sub });
    return std.Io.Dir.cwd().readFileAlloc(io, path, arena, .unlimited);
}

/// The names of the files in `tests/fixtures/oasis/<sub>` ending `.oas`, sorted.
fn listing(arena: std.mem.Allocator, sub: []const u8) ![][]const u8 {
    const path = try std.fmt.allocPrint(arena, "{s}/tests/fixtures/oasis/{s}", .{ paths.root, sub });
    var dir = try std.Io.Dir.cwd().openDir(io, path, .{ .iterate = true });
    defer dir.close(io);
    var names: std.ArrayList([]const u8) = .empty;
    var it = dir.iterate();
    while (try it.next(io)) |entry| {
        if (std.mem.endsWith(u8, entry.name, ".oas")) try names.append(arena, try arena.dupe(u8, entry.name));
    }
    std.mem.sort([]const u8, names.items, {}, struct {
        fn less(_: void, a: []const u8, b: []const u8) bool {
            return std.mem.lessThan(u8, a, b);
        }
    }.less);
    return names.items;
}

/// CRC-32 (IEEE 802.3, reflected, polynomial 0xEDB88320), one bit at a time.
fn crc32(bytes: []const u8) u32 {
    var crc: u32 = 0xffff_ffff;
    for (bytes) |b| {
        crc ^= b;
        for (0..8) |_| crc = if (crc & 1 != 0) (crc >> 1) ^ 0xedb8_8320 else crc >> 1;
    }
    return ~crc;
}

// ---- tests ----

test "every hand-built record reads as KLayout reads it" {
    // Oracle: KLayout 0.30.12 as an independent implementation. Its reading
    // of every probe in records/ (dump.rb, golden records/klayout.txt) is
    // the same shapes and texts, placed, as GPurify's, ring by ring. The
    // probes cover each record type, point list, extension scheme,
    // repetition, real form, modal rule, name table form and END check.
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    const golden = try fixture(arena, "records/klayout.txt");
    var sections = std.mem.splitSequence(u8, golden, "== ");
    _ = sections.next();
    var seen: std.ArrayList([]const u8) = .empty;
    while (sections.next()) |section| {
        var lines = std.mem.tokenizeScalar(u8, section, '\n');
        const name = lines.next().?;
        try seen.append(arena, name);
        var want: std.ArrayList([]const u8) = .empty;
        while (lines.next()) |line| try want.append(arena, try flat.canonicalLine(arena, line));
        std.mem.sort([]const u8, want.items, {}, struct {
            fn less(_: void, a: []const u8, b: []const u8) bool {
                return std.mem.lessThan(u8, a, b);
            }
        }.less);
        const bytes = try fixture(arena, try std.fmt.allocPrint(arena, "records/{s}", .{name}));
        var strings: geom.StrTable = .empty;
        defer strings.deinit(testing.allocator);
        var diag: gds.Diagnostic = .{};
        var lib = gds.Library.parse(testing.allocator, bytes, &strings, &diag) catch |err| {
            std.debug.print("{s}: {t} at record {d}, offset {d}\n", .{ name, err, diag.record, diag.offset });
            return err;
        };
        defer lib.deinit(testing.allocator);
        try flat.expectSameLines(name, want.items, try flat.linesOf(arena, &lib, &strings));
    }
    // Every probe has KLayout's reading: name lists compared, never counts.
    try testing.expectEqualDeep(try listing(arena, "records"), seen.items);
}

test "every refused probe is refused with its error at its record" {
    // Oracle: the reader's policy, the GDSII reader's (module doc of
    // oasis/read.zig): what the store cannot hold exactly (a circle, an
    // off-quarter angle, a fractional magnification, a diagonal path, a
    // coordinate past 2^40, an integer past 64 bits), what the format
    // forbids (mixed reference-number forms, a name never defined, a record
    // outside a cell, an END of other than 256 bytes, a signature that does
    // not match), and the records whose meaning is not public.
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    var names: std.ArrayList([]const u8) = .empty;
    for (refusals) |r| try names.append(arena, r[0]);
    try testing.expectEqualDeep(try listing(arena, "refused"), names.items);
    for (refusals) |r| {
        const bytes = try fixture(arena, try std.fmt.allocPrint(arena, "refused/{s}", .{r[0]}));
        var strings: geom.StrTable = .empty;
        defer strings.deinit(testing.allocator);
        var diag: gds.Diagnostic = .{};
        const got = gds.Library.parse(testing.allocator, bytes, &strings, &diag);
        if (got) |lib| {
            var l = lib;
            l.deinit(testing.allocator);
            std.debug.print("{s}: read, not refused\n", .{r[0]});
            return error.TestUnexpectedResult;
        } else |err| if (err != r[1] or diag.record != r[2] or diag.format != .oasis) {
            std.debug.print("{s}: {t} at record {d} ({t}), want {t} at {d}\n", .{ r[0], err, diag.record, diag.format, r[1], r[2] });
            return error.TestUnexpectedResult;
        }
    }
}

test "the writer ends with a 256-byte END whose CRC32 covers every byte before it" {
    // Oracle: SEMI P39's END: 256 bytes, validation scheme 1, the CRC32 of
    // every byte from the magic through the scheme byte, least significant
    // byte first; the CRC computed bit by bit here, not by std.hash.
    const gpa = testing.allocator;
    const fixture_lib = ingest.gds_fixture;
    const sq: fixture_lib.Boundary = .{ .layer = 1, .datatype = 0, .xs = &.{ 0, 10, 10, 0 }, .ys = &.{ 0, 0, 10, 10 } };
    const stream = try fixture_lib.library(gpa, &.{.{ .name = "TOP", .boundaries = &.{ sq, sq } }}, 1e-9);
    defer gpa.free(stream);
    var diag: gds.Diagnostic = .{};
    const bytes = try ingest.oasis.fromGds(gpa, stream, &diag);
    defer gpa.free(bytes);
    const end = bytes[bytes.len - 256 ..];
    try testing.expectEqual(@as(u8, 2), end[0]);
    try testing.expectEqual(@as(u8, 1), end[251]);
    try testing.expectEqual(crc32(bytes[0 .. bytes.len - 4]), std.mem.readInt(u32, end[252..256], .little));
    // Flipping any byte is a mismatch, not a reading.
    const bad = try gpa.dupe(u8, bytes);
    defer gpa.free(bad);
    bad[20] ^= 0x40;
    var strings: geom.StrTable = .empty;
    defer strings.deinit(gpa);
    try testing.expectError(error.ChecksumMismatch, gds.Library.parse(gpa, bad[0..], &strings, &diag));
}

test "the writer leaves a repeated layer, size and position to the modal variables" {
    // Oracle: SEMI P39's modal rules, the bytes spelled here: a CELL starts
    // the position at (0, 0) and the layer undefined; a second RECTANGLE on
    // the same layer and datatype at the same lower left states neither
    // (L, D, X, Y clear), so it is four bytes against the first's six.
    const gpa = testing.allocator;
    const fixture_lib = ingest.gds_fixture;
    const a: fixture_lib.Boundary = .{ .layer = 1, .datatype = 0, .xs = &.{ 0, 10, 10, 0 }, .ys = &.{ 0, 0, 20, 20 } };
    const b: fixture_lib.Boundary = .{ .layer = 1, .datatype = 0, .xs = &.{ 0, 30, 30, 0 }, .ys = &.{ 0, 0, 20, 20 } };
    const stream = try fixture_lib.library(gpa, &.{.{ .name = "TOP", .boundaries = &.{ a, b } }}, 1e-9);
    defer gpa.free(stream);
    var diag: gds.Diagnostic = .{};
    const bytes = try ingest.oasis.fromGds(gpa, stream, &diag);
    defer gpa.free(bytes);
    // magic, START (1 "1.0" unit 1000 flag 0, 12 zeros), CELL "TOP".
    const body = bytes[13 + 1 + 4 + 3 + 1 + 12 + 1 + 4 .. bytes.len - 256];
    try testing.expectEqualSlices(u8, &.{ 20, 0x63, 1, 0, 10, 20, 20, 0x60, 30, 20 }, body);
}
