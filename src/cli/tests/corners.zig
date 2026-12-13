//! Process corners from the command line (PEX-006, P21, P23): `-o FILE`
//! writes each corner alone to `FILE.<corner>`, each read back by the SPEF
//! and DSPF readers and equal, past its header, to a run of the deck and
//! layout that are that corner; `--triplet` names SPEF's three slots; the
//! sensitivities go to `FILE.sensitivity.spef` and `FILE.sensitivity.tsv`.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const gpurify = @import("gpurify");
const gds = @import("testgen").gds;
const main = @import("../../main.zig");

const deck_head =
    \\grid 1nm
    \\extraction rcc coupling_halo 10
    \\layer met1 = gds(1, 0)
    \\layer met2 = gds(3, 0)
    \\connect conductors [met1, met2]
    \\connect touch_within_layer
    \\connect label met1 names met1
    \\connect label met2 names met2
    \\temperature 25C nominal 25C
    \\pex met1 thickness 100nm height 1000nm sheet 0.1ohm dielectric 3.9 area_cap 30aF/um2 fringe_cap 40aF/um tc1 3e-3/K tc2 1e-6/K2 dielectric_tc -2e-4/K
    \\
;

// ---- private ----

/// Two met1 wires A and B 300 apart, `grow` nm wider on each side, and a
/// met2 plate C across them: a `temperature T` statement with `extra` after.
fn written(arena: Allocator, dir: std.Io.Dir, name: []const u8, grow: i32, celsius: u32, extra: []const u8) !void {
    const cells = [_]gds.Structure{.{
        .name = "TOP",
        .rects = &.{ .{ 1, 0, .{ -grow, -grow, 10000 + grow, 200 + grow } }, .{ 1, 0, .{ -grow, 500 - grow, 10000 + grow, 700 + grow } }, .{ 3, 0, .{ 2000, -500, 4000, 1200 } } },
        .texts = &.{ .{ 1, 0, 100, 100, "A" }, .{ 1, 0, 100, 600, "B" }, .{ 3, 0, 3000, 300, "C" } },
    }};
    var bytes: std.ArrayList(u8) = .empty;
    try gds.writeLibrary(arena, &cells, &bytes);
    try dir.writeFile(testing.io, .{ .sub_path = try std.fmt.allocPrint(arena, "{s}.gds", .{name}), .data = bytes.items });
    const pex_met2 = "pex met2 thickness 100nm height 2000nm sheet 0.05ohm dielectric 3.9 area_cap 20aF/um2 fringe_cap 30aF/um tc1 3e-3/K tc2 1e-6/K2\n";
    const head = try std.mem.replaceOwned(u8, arena, deck_head, "temperature 25C", try std.fmt.allocPrint(arena, "temperature {d}C", .{celsius}));
    try dir.writeFile(testing.io, .{ .sub_path = try std.fmt.allocPrint(arena, "{s}.deck", .{name}), .data = try std.mem.concat(arena, u8, &.{ head, pex_met2, extra }) });
}

/// The text from the first `marker` on.
fn from(text: []const u8, marker: []const u8) []const u8 {
    return text[std.mem.indexOf(u8, text, marker) orelse text.len ..];
}

fn read(arena: Allocator, dir: std.Io.Dir, path: []const u8) ![]const u8 {
    return dir.readFileAlloc(testing.io, path, arena, .unlimited);
}

// ---- tests ----

test "-o writes each corner alone, read back, equal to a run of the deck and layout it is" {
    // Oracle: metamorphic and round trip. Corner `hot` (125C) and corner
    // `wide` (a 40 nm met1 bias) of one deck, each written alone, equal past
    // their headers the nominal file of a deck at 125C and of the layout
    // drawn 20 nm wider a side; the header names the corner and its
    // temperature; both formats' readers read every file back.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try written(arena, tmp.dir, "t", 0, 25, "corner hot temperature 125C\ncorner wide bias met1 40nm\n");
    try written(arena, tmp.dir, "hot", 0, 125, "");
    try written(arena, tmp.dir, "wide", 20, 25, "");
    for ([_][]const u8{ "spef", "dspf" }, [_][]const u8{ "*D_NET", "*|NET" }) |format, body| {
        const out = try std.fmt.allocPrint(arena, "out.{s}", .{format});
        const all = try main.runIn(arena, tmp.dir, &.{ "pex", "t.gds", "--deck", "t.deck", "--format", format, "-o", out });
        try testing.expectEqual(0, all[0]);
        const wrote = try std.fmt.allocPrint(arena, "wrote {s}.hot: corner hot\nwrote {s}.wide: corner wide\n", .{ out, out });
        try testing.expect(std.mem.indexOf(u8, all[2], wrote) != null);
        for ([_][]const u8{ "hot", "wide" }, [_][]const u8{ "temperature 398.15 K", "temperature 298.15 K" }) |corner, temperature| {
            const file = try read(arena, tmp.dir, try std.fmt.allocPrint(arena, "{s}.{s}", .{ out, corner }));
            const alone = try main.runIn(arena, tmp.dir, &.{ "pex", try std.fmt.allocPrint(arena, "{s}.gds", .{corner}), "--deck", try std.fmt.allocPrint(arena, "{s}.deck", .{corner}), "--format", format });
            try testing.expectEqual(0, alone[0]);
            try testing.expectEqualStrings(from(alone[1], body), from(file, body));
            try testing.expect(std.mem.indexOf(u8, file, try std.fmt.allocPrint(arena, "corner {s}\n", .{corner})) != null);
            try testing.expect(std.mem.indexOf(u8, file, temperature) != null);
            var back: gpurify.foreign.Read = .empty;
            var diag: gpurify.foreign.Diagnostic = .{};
            if (std.mem.eql(u8, format, "spef")) try gpurify.foreign.readSpefInto(arena, file, &back, &diag) else try gpurify.foreign.readDspfInto(arena, file, &back, &diag);
            try testing.expect(back.network.elementCount() > 0);
        }
    }
}

test "--triplet writes three named corners, and the sensitivities go to their own files" {
    // Oracle: spec example (docs/src/reference/cli.md, pex/output.md): the
    // triplet line names the slots in order, and each slot's value is that
    // corner's own; the sensitivity SPEF declares `met1_width` with its step
    // and carries `*SC 1:` on its values, under a 1481-2009 header, the
    // plain files under 1481-1999's (IEEE 1481-1999 clause 9 has no
    // variation section); the table's header is its columns.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try written(arena, tmp.dir, "t", 0, 25, "corner hot temperature 125C\ncorner wide bias met1 40nm\nsensitivity met1 width step 20nm\n");
    const tri = try main.runIn(arena, tmp.dir, &.{ "pex", "t.gds", "--deck", "t.deck", "--format", "spef", "--triplet", "wide,nominal,hot", "-o", "o.spef" });
    try testing.expectEqual(0, tri[0]);
    try testing.expect(std.mem.indexOf(u8, tri[1], "// triplet wide nominal hot\n") != null);
    const slot = [3][]const u8{ try read(arena, tmp.dir, "o.spef.wide"), "", try read(arena, tmp.dir, "o.spef.hot") };
    // A's total capacitance: the three slots are the three files' own.
    const line = from(tri[1], "*D_NET A ");
    const totals = line["*D_NET A ".len..std.mem.indexOfScalar(u8, line, '\n').?];
    var parts = std.mem.splitScalar(u8, totals, ':');
    for (slot) |file| {
        const part = parts.next().?;
        if (file.len == 0) continue;
        const own = from(file, "*D_NET A ");
        try testing.expectEqualStrings(own["*D_NET A ".len..std.mem.indexOfScalar(u8, own, '\n').?], part);
    }
    const spef = try read(arena, tmp.dir, "o.spef.sensitivity.spef");
    try testing.expect(std.mem.indexOf(u8, spef, "*VARIATION_PARAMETERS\n1 met1_width INTERCONNECT 0 20\n") != null);
    try testing.expect(std.mem.indexOf(u8, spef, " *SC 1:") != null);
    // Each file names the edition it follows: the variation extension is
    // 2009's, the plain triplet and corner files 1999's.
    try testing.expect(std.mem.startsWith(u8, spef, "*SPEF \"IEEE 1481-2009\"\n"));
    for ([_][]const u8{ tri[1], slot[0], slot[2] }) |plain| try testing.expect(std.mem.startsWith(u8, plain, "*SPEF \"IEEE 1481-1999\"\n"));
    const table = try read(arena, tmp.dir, "o.spef.sensitivity.tsv");
    try testing.expect(std.mem.startsWith(u8, table, "parameter\tstep\tkind\tnode\tfar\tnominal\tderivative\nmet1_width\t20\t"));
    try testing.expect(std.mem.indexOf(u8, tri[2], "wrote o.spef.sensitivity.spef: sensitivity SPEF\nwrote o.spef.sensitivity.tsv: sensitivity table\n") != null);
}
