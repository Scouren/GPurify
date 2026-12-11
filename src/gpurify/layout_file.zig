//! An edited layout → the bytes of the file it is written to, in the
//! format the file's name asks for: `*.oas` or `*.oasis` (any case) OASIS,
//! any other name GDSII, as the command line tells a DEF by `*.def`. A
//! GDSII edit is converted by `ingest.oasis.fromGds`; an OASIS edit stays
//! OASIS, and naming a GDSII file for it is refused: no GDSII writer reads
//! OASIS records.
//!
//! Contents:
//! - `pub const Error`
//! - `pub fn isOasisPath(path: []const u8) bool`
//! - `pub fn encode(arena: Allocator, layout: []const u8, path: []const u8, diag: *ingest.gds.Diagnostic) Error![]const u8`

const std = @import("std");
const Allocator = std.mem.Allocator;
const ingest = @import("ingest");

/// Why an edited layout cannot be written to its file.
pub const Error = error{
    /// The layout is OASIS and the file's name asks for GDSII.
    OasisAsGds,
} || ingest.gds.Error;

/// Whether `path` names an OASIS file: `*.oas` or `*.oasis`, any case.
pub fn isOasisPath(path: []const u8) bool {
    return std.ascii.endsWithIgnoreCase(path, ".oas") or std.ascii.endsWithIgnoreCase(path, ".oasis");
}

/// `layout` (GDSII or OASIS bytes) as the file `path` asks for: as it is
/// when the formats agree, GDSII converted to OASIS in `arena`, or
/// `OasisAsGds`. A conversion's refusal is the writer's, in `diag`.
pub fn encode(arena: Allocator, layout: []const u8, path: []const u8, diag: *ingest.gds.Diagnostic) Error![]const u8 {
    const oasis_in = ingest.oasis.isOasis(layout);
    const oasis_out = isOasisPath(path);
    if (oasis_in and !oasis_out) return error.OasisAsGds;
    if (oasis_in == oasis_out) return layout;
    const out = try ingest.oasis.fromGds(arena, layout, diag);
    std.debug.assert(ingest.oasis.isOasis(out));
    return out;
}

// ---- tests ----

test "an edit is written in the format its file's name asks for" {
    // Oracle: the rule above, spelled per case: GDSII to `.gds` as is, to
    // `.OAS` converted (the OASIS magic), OASIS to `.oasis` as is, OASIS to
    // `.gds` refused.
    const testing = std.testing;
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    const fixture = ingest.gds_fixture;
    const sq: fixture.Boundary = .{ .layer = 1, .datatype = 0, .xs = &.{ 0, 10, 10, 0 }, .ys = &.{ 0, 0, 10, 10 } };
    const stream = try fixture.library(arena, &.{.{ .name = "TOP", .boundaries = &.{sq} }}, 1e-9);
    var diag: ingest.gds.Diagnostic = .{};
    try testing.expectEqual(stream.ptr, (try encode(arena, stream, "out.gds", &diag)).ptr);
    const oas = try encode(arena, stream, "OUT.OAS", &diag);
    try testing.expect(ingest.oasis.isOasis(oas));
    try testing.expectEqual(oas.ptr, (try encode(arena, oas, "again.oasis", &diag)).ptr);
    try testing.expectError(error.OasisAsGds, encode(arena, oas, "back.gds", &diag));
    try testing.expect(!isOasisPath("a.oas.gds") and isOasisPath("dir.gds/a.Oasis"));
}
