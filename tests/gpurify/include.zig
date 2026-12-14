//! A run reads a deck split over files (D57 `include`): the request loop in
//! the loader reads each included file under the run's directory, the
//! report is the one-file deck's, and the provenance lists the files read;
//! a deck taking its layers from a `layermap` file (F03) likewise.

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const paths = @import("paths");
const gpurify = @import("gpurify");
const ingest = @import("ingest");
const gpa = testing.allocator;
const io = testing.io;

const params_deck = @embedFile("../fixtures/params.deck");

/// params.deck cut before its first rule: the layers, then the rules.
const cut = std.mem.indexOf(u8, params_deck, "\nrule ").? + 1;

// ---- private ----

/// One DRC run of PEX_COUPLING_C under `deck` in `dir`, as JSON report bytes.
fn report(a: Allocator, dir: std.Io.Dir, deck: []const u8, includes: []const []const u8) ![]const u8 {
    var diag: gpurify.RunDiagnostic = .{};
    const r = try gpurify.run(gpa, a, io, dir, .{ .layout = "top.gds", .deck = deck }, .{ .checks = .{ .drc = true } }, &.{}, &diag);
    try testing.expectEqual(includes.len, r.loaded.provenance.deck_includes.len);
    for (includes, r.loaded.provenance.deck_includes) |want, got| try testing.expectEqualStrings(want, got);
    const header: gpurify.@"export".Header = .{ .tool_version = "test", .deck_path = "deck", .layout_path = "" };
    var out: std.Io.Writer.Allocating = .init(a);
    try gpurify.@"export".json.writeReport(&out.writer, &header, &r.loaded.strings, &r.loaded.deck.deck.layers, r.loaded.grid, &r.outputs.violations, &r.outputs.waived, r.outputs.runs.items, r.outputs.run_domain.items, r.outputs.refusals.items, r.summary);
    return out.written();
}

test "a run of a deck split over files reports what the one file does" {
    // Oracle: metamorphic relation: the same deck cut in two, the rules
    // file including the layers file by a path relative to itself, gives
    // the one-file deck's report bytes; the provenance names the file read.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const gds = try std.Io.Dir.cwd().readFileAlloc(io, paths.root ++ "/tests/fixtures/pex/PEX_COUPLING_C.gds", a, .unlimited);
    try tmp.dir.writeFile(io, .{ .sub_path = "top.gds", .data = gds });
    try tmp.dir.writeFile(io, .{ .sub_path = "params.deck", .data = params_deck });
    try tmp.dir.createDirPath(io, "decks/common");
    try tmp.dir.writeFile(io, .{ .sub_path = "decks/common/layers.deck", .data = params_deck[0..cut] });
    try tmp.dir.writeFile(io, .{ .sub_path = "decks/top.deck", .data = "include \"common/layers.deck\"\n" ++ params_deck[cut..] });
    const one = try report(a, tmp.dir, "params.deck", &.{});
    const split = try report(a, tmp.dir, "decks/top.deck", &.{"decks/common/layers.deck"});
    try testing.expect(std.mem.indexOf(u8, one, "\"rule\"") != null);
    try testing.expectEqualStrings(one, split);
}

test "a run whose deck includes a file it cannot read is refused at that line" {
    // Oracle: spec example (docs/src/reference/deck/include.md): a file
    // that cannot be read is E3201 at the quoted name, in the deck file.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const gds = try std.Io.Dir.cwd().readFileAlloc(io, paths.root ++ "/tests/fixtures/pex/PEX_COUPLING_C.gds", arena.allocator(), .unlimited);
    try tmp.dir.writeFile(io, .{ .sub_path = "top.gds", .data = gds });
    try tmp.dir.writeFile(io, .{ .sub_path = "top.deck", .data = "include \"missing.deck\"\n" ++ params_deck[cut..] });
    var diag: gpurify.RunDiagnostic = .{};
    try testing.expectError(error.Invalid, gpurify.run(gpa, arena.allocator(), io, tmp.dir, .{ .layout = "top.gds", .deck = "top.deck" }, .{ .checks = .{ .drc = true } }, &.{}, &diag));
    const d = diag.load.deck.deck.diagnostics[0];
    try testing.expectEqual(ingest.deck.Code.E3201, d.code);
    try testing.expectEqual(@as(u32, 8), d.start);
    try testing.expectEqualStrings("cannot read missing.deck", d.message);
}

test "a run of a deck taking its layers from a layer map reports what the inline deck does" {
    // Oracle: metamorphic relation: params.deck's `layer <name> = gds(L, D)`
    // lines moved, as written, into a plain layer-map table beside the
    // deck and replaced by one `layermap` line give the inline deck's
    // report bytes; the provenance names the map, relative to the deck.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const gds = try std.Io.Dir.cwd().readFileAlloc(io, paths.root ++ "/tests/fixtures/pex/PEX_COUPLING_C.gds", a, .unlimited);
    try tmp.dir.writeFile(io, .{ .sub_path = "top.gds", .data = gds });
    try tmp.dir.writeFile(io, .{ .sub_path = "params.deck", .data = params_deck });
    var deck: std.ArrayList(u8) = .empty;
    var map: std.ArrayList(u8) = .empty;
    var it = std.mem.splitScalar(u8, params_deck[0 .. params_deck.len - 1], '\n');
    while (it.next()) |line| {
        const at = std.mem.indexOf(u8, line, " = gds(") orelse {
            try deck.print(a, "{s}\n", .{line});
            continue;
        };
        if (!std.mem.startsWith(u8, line, "layer ")) return error.TestUnexpectedResult;
        // The first drawn layer's line becomes the map's line.
        if (map.items.len == 0) try deck.appendSlice(a, "layermap \"maps/params.map\"\n");
        var pair = std.mem.tokenizeAny(u8, line[at + " = gds(".len ..], ", )");
        try map.print(a, "{s} drawing {s} {s}\n", .{ line["layer ".len..at], pair.next().?, pair.next().? });
    }
    try testing.expect(map.items.len > 0);
    try tmp.dir.createDirPath(io, "decks/maps");
    try tmp.dir.writeFile(io, .{ .sub_path = "decks/maps/params.map", .data = map.items });
    try tmp.dir.writeFile(io, .{ .sub_path = "decks/top.deck", .data = deck.items });
    const one = try report(a, tmp.dir, "params.deck", &.{});
    var diag: gpurify.RunDiagnostic = .{};
    const r = try gpurify.run(gpa, a, io, tmp.dir, .{ .layout = "top.gds", .deck = "decks/top.deck" }, .{ .checks = .{ .drc = true } }, &.{}, &diag);
    try testing.expectEqual(1, r.loaded.provenance.deck_layermaps.len);
    try testing.expectEqualStrings("decks/maps/params.map", r.loaded.provenance.deck_layermaps[0]);
    const mapped = try report(a, tmp.dir, "decks/top.deck", &.{});
    try testing.expect(std.mem.indexOf(u8, one, "\"rule\"") != null);
    try testing.expectEqualStrings(one, mapped);
}
