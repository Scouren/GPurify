//! The debug options from the command line (catalog FLOW-016, FLOW-017):
//! `--whatif` reports the run of the layout with its edits drawn in,
//! `--floorplan` refuses a grid rule over a layer with no shapes, and
//! `--write-waivers` writes a waiver file that waives its own run. The
//! rail and strap of tests/gpurify/whatif.zig, here through the parser,
//! the loader and the report writers of the binary.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const gds = @import("testgen").gds;
const main = @import("../../main.zig");

/// `(layer, datatype, [xlo, ylo, xhi, yhi])`, a rectangle of the writer.
const Rect = std.meta.Elem(@FieldType(gds.Structure, "rects"));

/// met1 at 0.125 Ω/sq under a met2 strap layer, resistor loads to poly,
/// and a p2p limit every rail breaks.
const deck =
    \\grid 1nm
    \\layer met1 = gds(1, 0)
    \\layer via1 = gds(2, 0)
    \\layer met2 = gds(3, 0)
    \\layer poly = gds(4, 0)
    \\layer mk   = gds(5, 0)
    \\layer met1_text = gds(11, 0)
    \\connect conductors [met1, met2, poly]
    \\connect touch_within_layer
    \\connect via via1 [met1, met2]
    \\connect label met1_text names met1
    \\device resistor mk model "load" terminals [met1, poly]
    \\pex met1 thickness 100nm height 100nm sheet 0.125ohm dielectric 3.9 area_cap 1aF/um2 fringe_cap 1aF/um
    \\pex via1 thickness 100nm height 200nm sheet 0.0625ohm dielectric 3.9 area_cap 1aF/um2 fringe_cap 1aF/um
    \\pex met2 thickness 100nm height 300nm sheet 0.0625ohm dielectric 3.9 area_cap 1aF/um2 fringe_cap 1aF/um
    \\pex poly thickness 100nm height 50nm sheet 8ohm dielectric 3.9 area_cap 1aF/um2 fringe_cap 1aF/um
    \\rule p2p p2p_resistance(; max: 0.01ohm)
    \\
;

/// The strap of `written(.., true)` as what-if edits.
const strap_edits =
    \\add met2 (6um, 0um) (14um, 1um)
    \\add via1 (6000nm, 400nm) (6200nm, 600nm)
    \\add via1 (13800nm, 400nm) (14um, 0.6um)
    \\
;

// ---- private ----

/// The count on a text report's `violations: N` line.
fn found(report: []const u8) !usize {
    const at = std.mem.indexOf(u8, report, "\nviolations: ") orelse return error.TestNoCount;
    const from = at + "\nviolations: ".len;
    return std.fmt.parseInt(usize, report[from..std.mem.indexOfScalarPos(u8, report, from, '\n').?], 10);
}

/// Writes `deck` as `d.deck` and, as `l.gds`, a 20 µm × 1 µm VDD rail
/// with loads at 4 and 16 µm, and with `strap` a met2 strap over 6..14 µm,
/// one via1 at each end.
fn written(arena: Allocator, dir: std.Io.Dir, strap: bool) !void {
    return writtenAs(arena, dir, strap, "VDD");
}

/// `written`, the rail labelled `name`.
fn writtenAs(arena: Allocator, dir: std.Io.Dir, strap: bool, name: []const u8) !void {
    const rail = [_]Rect{
        .{ 1, 0, .{ 0, 0, 20_000, 1000 } },
        .{ 5, 0, .{ 3900, -100, 4100, 100 } },
        .{ 4, 0, .{ 3900, -400, 4100, -50 } },
        .{ 5, 0, .{ 15_900, -100, 16_100, 100 } },
        .{ 4, 0, .{ 15_900, -400, 16_100, -50 } },
    };
    const straps = [_]Rect{
        .{ 3, 0, .{ 6000, 0, 14_000, 1000 } },
        .{ 2, 0, .{ 6000, 400, 6200, 600 } },
        .{ 2, 0, .{ 13_800, 400, 14_000, 600 } },
    };
    const rects: []const Rect = if (strap) &(rail ++ straps) else &rail;
    const cells = [_]gds.Structure{.{
        .name = "TOP",
        .rects = rects,
        .texts = &.{.{ 11, 0, 10_000, 500, name }},
    }};
    var bytes: std.ArrayList(u8) = .empty;
    try gds.writeLibrary(arena, &cells, &bytes);
    try dir.writeFile(testing.io, .{ .sub_path = "l.gds", .data = bytes.items });
    try dir.writeFile(testing.io, .{ .sub_path = "d.deck", .data = deck });
}

/// Fails, printing the run, unless `text` holds `want`.
fn expectHas(r: struct { u8, []const u8, []const u8 }, text: []const u8, want: []const u8) !void {
    if (std.mem.indexOf(u8, text, want) != null) return;
    std.debug.print("exit {d}\nstdout:\n{s}\nstderr:\n{s}\nwanted: {s}\n", .{ r[0], r[1], r[2], want });
    return error.TestUnexpectedResult;
}

// ---- tests ----

test "--whatif reports the run of the layout with the edits drawn in, then each changed rule" {
    // Oracle: drawn equivalence: the bare rail with the strap as edits
    // reports what the rail with the strap drawn reports, byte for byte,
    // and then the p2p rule's line, its worst before the bare rail's
    // 12 squares × 0.125 Ω.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const bare = try tmp.dir.createDirPathOpen(testing.io, "bare", .{});
    defer bare.close(testing.io);
    const drawn = try tmp.dir.createDirPathOpen(testing.io, "drawn", .{});
    defer drawn.close(testing.io);
    try written(arena, bare, false);
    try written(arena, drawn, true);
    try bare.writeFile(testing.io, .{ .sub_path = "e.txt", .data = strap_edits });
    const want = try main.runIn(arena, drawn, &.{ "erc", "l.gds", "--deck", "d.deck" });
    const got = try main.runIn(arena, bare, &.{ "erc", "l.gds", "--deck", "d.deck", "--whatif", "e.txt" });
    try testing.expectEqual(want[0], got[0]);
    try testing.expectEqualStrings(want[2], got[2]);
    try testing.expect(want[1].len > 0 and std.mem.startsWith(u8, got[1], want[1]));
    const tail = got[1][want[1].len..];
    try testing.expect(std.mem.startsWith(u8, tail, "whatif p2p: 1 -> 1 violations, worst 1.4999999999999998 ohm -> "));
    try testing.expectEqual(1, std.mem.count(u8, tail, "\n"));

    const json = try main.runIn(arena, bare, &.{ "erc", "l.gds", "--deck", "d.deck", "--whatif", "e.txt", "--format", "json" });
    try testing.expect(std.mem.indexOf(u8, json[1], ",\"whatif\":[{\"rule\":\"p2p\",\"before\":1,\"after\":1,\"worst_before\":") != null);
}

test "--whatif refuses an edit it cannot make and a selection by name" {
    // Oracle: spec example: the refusals name the layer and the options.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try written(arena, tmp.dir, false);
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "e.txt", .data = "add nope (0um, 0um) (1um, 1um)\n" });
    const bad = try main.runIn(arena, tmp.dir, &.{ "erc", "l.gds", "--deck", "d.deck", "--whatif", "e.txt" });
    try testing.expectEqual(0, bad[1].len);
    try expectHas(bad, bad[2], "error: --whatif e.txt: what-if: the deck has no layer nope\n");
    const picked = try main.runIn(arena, tmp.dir, &.{ "erc", "l.gds", "--deck", "d.deck", "--whatif", "e.txt", "--rule", "p2p" });
    try expectHas(picked, picked[2], "--whatif runs every rule the deck or --recipe selects");
}

test "--floorplan refuses the p2p rule over the undrawn met2 and via1, and only erc and all take it" {
    // Oracle: spec example (FLOW-017): a grid rule over a layer with no
    // shapes is refused, naming the layers, not read as clean.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try written(arena, tmp.dir, false);
    const refusal = "p2p: refused (floorplan: no shape on met2, via1 yet, so the rule is not clean)";
    const plain = try main.runIn(arena, tmp.dir, &.{ "erc", "l.gds", "--deck", "d.deck" });
    try testing.expect(std.mem.indexOf(u8, plain[1], refusal) == null);
    const early = try main.runIn(arena, tmp.dir, &.{ "erc", "l.gds", "--deck", "d.deck", "--floorplan" });
    try testing.expect(early[0] != 0);
    try expectHas(early, early[1], refusal);
    const drc = try main.runIn(arena, tmp.dir, &.{ "drc", "l.gds", "--deck", "d.deck", "--floorplan" });
    try expectHas(drc, drc[2], "drc takes no --floorplan");
}

test "--write-waivers writes a file that, included, waives every finding of its run" {
    // Oracle: round trip: the run with the written file included waives
    // what the run that wrote it found, and passes.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try written(arena, tmp.dir, false);
    const first = try main.runIn(arena, tmp.dir, &.{ "erc", "l.gds", "--deck", "d.deck", "--write-waivers", "w.deck" });
    try testing.expect(first[0] != 0);
    try expectHas(first, first[2], "wrote w.deck\n");
    const lines = try tmp.dir.readFileAlloc(testing.io, "w.deck", arena, .limited(1 << 16));
    try testing.expect(std.mem.startsWith(u8, lines, "waive p2p "));
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "w2.deck", .data = try std.mem.concat(arena, u8, &.{ deck, "include \"w.deck\"\n" }) });
    const second = try main.runIn(arena, tmp.dir, &.{ "erc", "l.gds", "--deck", "w2.deck" });
    try testing.expectEqual(0, second[0]);
    try expectHas(second, second[1], "waived: 1\n");
}

test "the file --write-waivers writes loads, whatever the findings are of and however their nets are named" {
    // Oracle: round trip over `all`: the rail's p2p finding, by the net's
    // name, and an LVS mismatch, whose `lvs.` rules no deck may waive. With
    // the file included the deck loads, the p2p finding is waived where a
    // pattern can state the name, and the rest stay; the note counts them.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const names = [_]struct { []const u8, bool }{ .{ "VDD", true }, .{ "a\"b", true }, .{ "a\\b", true }, .{ "a\\", true }, .{ "a b", true }, .{ "a*", false }, .{ "a?b", false } };
    for (names) |case| {
        const name, const stated = case;
        errdefer std.debug.print("net {s}\n", .{name});
        var tmp = testing.tmpDir(.{});
        defer tmp.cleanup();
        try writtenAs(arena, tmp.dir, false, name);
        const with_lvs = deck ++ "lvs tolerance default relative 2%\n";
        try tmp.dir.writeFile(testing.io, .{ .sub_path = "d.deck", .data = with_lvs });
        try tmp.dir.writeFile(testing.io, .{ .sub_path = "r.spice", .data = ".subckt top a b\nR1 a b 100 load\n.ends\n" });
        const first = try main.runIn(arena, tmp.dir, &.{ "all", "l.gds", "--deck", "d.deck", "--reference", "r.spice", "--write-waivers", "w.deck" });
        try expectHas(first, first[1], "lvs: mismatch");
        const lines = try tmp.dir.readFileAlloc(testing.io, "w.deck", arena, .limited(1 << 16));
        try testing.expectEqual(@as(usize, @intFromBool(stated)), std.mem.count(u8, lines, "waive "));
        try testing.expectEqual(@as(usize, @intFromBool(stated)), std.mem.count(u8, lines, "waive p2p net "));
        // Every finding but the p2p one is of an `lvs.` rule.
        const kept = try found(first[1]);
        try expectHas(first, first[2], try std.fmt.allocPrint(arena, "note: --write-waivers: {d} findings are of rules no `rule` line of the deck states, which it cannot waive, and are left out: lvs.", .{kept - 1}));
        try testing.expectEqual(!stated, std.mem.indexOf(u8, first[2], "1 findings name no net or device") != null);
        try tmp.dir.writeFile(testing.io, .{ .sub_path = "w2.deck", .data = try std.mem.concat(arena, u8, &.{ with_lvs, "include \"w.deck\"\n" }) });
        const second = try main.runIn(arena, tmp.dir, &.{ "all", "l.gds", "--deck", "w2.deck", "--reference", "r.spice" });
        try testing.expectEqual(kept - @intFromBool(stated), try found(second[1]));
        try testing.expectEqual(stated, std.mem.indexOf(u8, second[1], "waived: 1\n") != null);
        try testing.expect(std.mem.indexOf(u8, second[1], "stale waiver") == null);
    }
}
