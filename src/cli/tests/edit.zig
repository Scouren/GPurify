//! `--top` for the commands that write into a layout (`fill`, `enhance`,
//! `--dump-layers`) and for `system`'s dies, end to end: the edit lands in
//! the named top cell and nowhere else, `--cell` is refused, and a die
//! with several top cells is refused saying what to do.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const gpurify = @import("gpurify");
const testgen = @import("testgen");
const gds = testgen.gds;
const main = @import("../../main.zig");
const runIn = main.runIn;

// ---- tests ----

/// Writes `cells` to `name` in `dir` as GDSII, and returns the bytes.
fn writeCells(arena: Allocator, dir: std.Io.Dir, name: []const u8, cells: []const gds.Structure) ![]const u8 {
    var bytes: std.ArrayList(u8) = .empty;
    try gds.writeLibrary(arena, cells, &bytes);
    try dir.writeFile(testing.io, .{ .sub_path = name, .data = bytes.items });
    return bytes.items;
}

/// The report from its `rules:` line on: what was checked, without the
/// lines that name the input.
fn fromRules(report: []const u8) []const u8 {
    return report[std.mem.indexOf(u8, report, "rules:\n").?..];
}

/// `argv` run in `dir`: its exit code and its report from `rules:` on.
fn checked(arena: Allocator, dir: std.Io.Dir, argv: []const []const u8) !struct { u8, []const u8 } {
    const ran = try runIn(arena, dir, argv);
    try testing.expectEqualStrings("", ran[2]);
    return .{ ran[0], fromRules(ran[1]) };
}

/// `edit` (`fill` or `enhance`) of `two` (roots a and b) with `--top b`,
/// against the same edit of `b_alone`: the same note and report, and the
/// written file, probed with `probe` (a deck whose one rule flags every
/// shape of the edited layer), holds b's edit in b and nothing new in a.
fn expectEditInB(arena: Allocator, dir: std.Io.Dir, edit: []const u8, deck: []const u8, probe: []const u8, two: []const u8, b_alone: []const u8, out: []const u8) !void {
    const ext = std.fs.path.extension(out);
    const alone_out = try std.fmt.allocPrint(arena, "alone{s}", .{ext});
    const picked = try runIn(arena, dir, &.{ edit, two, out, "--deck", deck, "--top", "b" });
    const alone = try runIn(arena, dir, &.{ edit, b_alone, alone_out, "--deck", deck });
    try testing.expectEqual(alone[0], picked[0]);
    try testing.expectEqualStrings(fromRules(alone[1]), fromRules(picked[1]));
    const note = alone[2][std.mem.indexOf(u8, alone[2], ": ").?..];
    try testing.expectEqualStrings(try std.fmt.allocPrint(arena, "wrote {s}{s}", .{ out, note }), picked[2]);
    const in_b = try checked(arena, dir, &.{ "drc", out, "--deck", probe, "--top", "b" });
    const b_edited = try checked(arena, dir, &.{ "drc", alone_out, "--deck", probe });
    try testing.expectEqualStrings(b_edited[1], in_b[1]);
    const in_a = try checked(arena, dir, &.{ "drc", out, "--deck", probe, "--top", "a" });
    const a_before = try checked(arena, dir, &.{ "drc", two, "--deck", probe, "--top", "a" });
    try testing.expectEqualStrings(a_before[1], in_a[1]);
    try testing.expect(!std.mem.eql(u8, in_b[1], in_a[1]));
}

test "fill and enhance with --top write their edit into that top cell and leave the other as it was" {
    // Oracle: the layout writer (testgen/gds.zig) writes b alone: `fill` or
    // `enhance` of the two-root file with `--top b` reports what the edit
    // of the file holding b alone reports and notes as many additions; in
    // the written file, read back through the real reader with a probe
    // deck that flags every fill square (every cut), b holds what the
    // edit of b alone holds and a what it held before. In GDSII and OASIS.
    // Without `--top` the file names no one design and is refused; `--cell`
    // names a cell that may be placed many times, and is refused.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var diag: gpurify.@"export".rdb.GdsDiagnostic = .{};
    // fill: a 10 um die (3/0) with a 2 um met1 strip (1/0) in each root,
    // b's 20 um to the right.
    const fa: gds.Structure = .{ .name = "a", .rects = &.{ .{ 3, 0, .{ 0, 0, 10_000, 10_000 } }, .{ 1, 0, .{ 0, 0, 2_000, 10_000 } } } };
    const fb: gds.Structure = .{ .name = "b", .rects = &.{ .{ 3, 0, .{ 20_000, 0, 30_000, 10_000 } }, .{ 1, 0, .{ 20_000, 0, 22_000, 10_000 } } } };
    const fill_two = try writeCells(arena, tmp.dir, "f.gds", &.{ fa, fb });
    _ = try writeCells(arena, tmp.dir, "fb.gds", &.{fb});
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "f.oas", .data = try gpurify.layout_file.encode(arena, fill_two, "f.oas", &diag) });
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "f.deck", .data = "grid 1nm\nlayer met1 = gds(1, 0)\nlayer fill1 = gds(1, 1)\nlayer die = gds(3, 0)\nlayer m1all = met1 or fill1\nrule pd.min density(m1all, die; window: 10um, step: 10um) >= 0.3\nfill fill1 for m1all size 1um space 1um keep 1um avoid [met1]\n" });
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "fp.deck", .data = "grid 1nm\nlayer met1 = gds(1, 0)\nlayer fill1 = gds(1, 1)\nlayer die = gds(3, 0)\nrule f.w width(fill1) >= 2um\n" });
    // enhance: a 100 nm cut (2/0) on 500 x 100 nm met1 (1/0) and met2
    // (3/0) plates, with room for a second cut, in each root.
    const ea: gds.Structure = .{ .name = "a", .rects = &.{ .{ 1, 0, .{ 0, 0, 500, 100 } }, .{ 3, 0, .{ 0, 0, 500, 100 } }, .{ 2, 0, .{ 0, 0, 100, 100 } } } };
    const eb: gds.Structure = .{ .name = "b", .rects = &.{ .{ 1, 0, .{ 10_000, 0, 10_500, 100 } }, .{ 3, 0, .{ 10_000, 0, 10_500, 100 } }, .{ 2, 0, .{ 10_000, 0, 10_100, 100 } } } };
    const enhance_two = try writeCells(arena, tmp.dir, "e.gds", &.{ ea, eb });
    _ = try writeCells(arena, tmp.dir, "eb.gds", &.{eb});
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "e.oas", .data = try gpurify.layout_file.encode(arena, enhance_two, "e.oas", &diag) });
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "e.deck", .data = "grid 1nm\nlayer met1 = gds(1, 0)\nlayer via1 = gds(2, 0)\nlayer met2 = gds(3, 0)\nconnect conductors [met1, met2]\nconnect via via1 [met1, met2]\nrule v.r via_redundancy(via1, met1, met2; pitch: 200nm, space: 100nm) >= 1\nrule v.s space(via1) >= 100nm\n" });
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "ep.deck", .data = "grid 1nm\nlayer met1 = gds(1, 0)\nlayer via1 = gds(2, 0)\nlayer met2 = gds(3, 0)\nrule v.w width(via1) >= 1um\n" });
    for ([_][]const u8{ "f.gds", "f.oas" }, [_][]const u8{ "fo.gds", "fo.oas" }) |two, out| try expectEditInB(arena, tmp.dir, "fill", "f.deck", "fp.deck", two, "fb.gds", out);
    for ([_][]const u8{ "e.gds", "e.oas" }, [_][]const u8{ "eo.gds", "eo.oas" }) |two, out| try expectEditInB(arena, tmp.dir, "enhance", "e.deck", "ep.deck", two, "eb.gds", out);
    // The probe saw the edits: two cuts in b after `enhance`, one before.
    try testing.expect(std.mem.indexOf(u8, (try checked(arena, tmp.dir, &.{ "drc", "eo.gds", "--deck", "ep.deck", "--top", "b" }))[1], "violations: 2\n") != null);
    try testing.expect(std.mem.indexOf(u8, (try checked(arena, tmp.dir, &.{ "drc", "eo.gds", "--deck", "ep.deck", "--top", "a" }))[1], "violations: 1\n") != null);
    const refusals = [_]struct { []const []const u8, []const u8 }{
        .{ &.{ "fill", "f.gds", "x.gds", "--deck", "f.deck" }, "error: layout f.gds has 2 top cells (a, b); name the one to check with --top <cell>\n" },
        .{ &.{ "enhance", "e.gds", "x.gds", "--deck", "e.deck" }, "error: layout e.gds has 2 top cells (a, b); name the one to check with --top <cell>\n" },
        .{ &.{ "fill", "f.gds", "x.gds", "--deck", "f.deck", "--cell", "b" }, "error: fill writes its edit into a top cell of the file, and a cell --cell names may be placed many times, each placement taking the edit: name a top cell with --top\n" },
        .{ &.{ "enhance", "e.gds", "x.gds", "--deck", "e.deck", "--cell", "b" }, "error: enhance writes its edit into a top cell of the file, and a cell --cell names may be placed many times, each placement taking the edit: name a top cell with --top\n" },
    };
    for (refusals) |r| {
        const refused = try runIn(arena, tmp.dir, r[0]);
        try testing.expectEqual(1, refused[0]);
        try testing.expectEqualStrings("", refused[1]);
        try testing.expectEqualStrings(r[1], refused[2]);
        try testing.expectError(error.FileNotFound, tmp.dir.access(testing.io, "x.gds", .{}));
    }
}

test "--dump-layers with --top writes the derived layers into that top cell, and --cell is refused" {
    // Oracle: hand-built. Each root holds a met1 strip under a met2 square,
    // so the derived `met1 and met2` is its strip: a's at x 0 to 100 nm,
    // b's at x 5000 to 5100 nm. Dumped with `--top b` and read back on the
    // pair the map names, b fails the width rule at its own strip (5050 nm,
    // 500 nm) and a reads as it did before the dump. With `--cell` the derived
    // layers would repeat at every placement: one error line, no file.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const a: gds.Structure = .{ .name = "a", .rects = &.{ .{ 68, 20, .{ 0, 0, 100, 1000 } }, .{ 69, 20, .{ 0, 0, 1000, 1000 } } } };
    const b: gds.Structure = .{ .name = "b", .rects = &.{ .{ 68, 20, .{ 5000, 0, 5100, 1000 } }, .{ 69, 20, .{ 5000, 0, 6000, 1000 } } } };
    _ = try writeCells(arena, tmp.dir, "two.gds", &.{ a, b });
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "t.deck", .data = "grid 1nm\nlayer met1 = gds(68, 20)\nlayer met2 = gds(69, 20)\nlayer both = met1 and met2\nrule m1.w width(met1) >= 140nm\n" });
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "d.deck", .data = "grid 1nm\nlayer met1 = gds(68, 20)\nlayer met2 = gds(69, 20)\nlayer both = gds(70, 0)\nrule b.w width(both) >= 140nm\n" });
    const ran = try runIn(arena, tmp.dir, &.{ "drc", "two.gds", "--deck", "t.deck", "--top", "b", "--dump-layers", "d.gds" });
    try testing.expectEqual(1, ran[0]);
    try testing.expectEqualStrings("70/0 : both\n", try tmp.dir.readFileAlloc(testing.io, "d.gds.map", arena, .unlimited));
    const in_b = try checked(arena, tmp.dir, &.{ "drc", "d.gds", "--deck", "d.deck", "--top", "b" });
    try testing.expect(std.mem.indexOf(u8, in_b[1], "violations: 1\n  b.w error layer both at (5050 nm, 500 nm) measured 100 nm against limit 140 nm") != null);
    const in_a = try checked(arena, tmp.dir, &.{ "drc", "d.gds", "--deck", "d.deck", "--top", "a" });
    try testing.expectEqualStrings((try checked(arena, tmp.dir, &.{ "drc", "two.gds", "--deck", "d.deck", "--top", "a" }))[1], in_a[1]);
    const refused = try runIn(arena, tmp.dir, &.{ "drc", "two.gds", "--deck", "t.deck", "--cell", "b", "--dump-layers", "c.gds" });
    try testing.expectEqual(1, refused[0]);
    try testing.expectEqualStrings("", refused[1]);
    try testing.expectEqualStrings("error: --dump-layers adds the derived layers to a top cell of the file, and a cell --cell names may be placed many times, each placement taking them: name a top cell with --top\n", refused[2]);
    try testing.expectError(error.FileNotFound, tmp.dir.access(testing.io, "c.gds", .{}));
}

test "a system die whose layout has several top cells is refused, saying what to do" {
    // Oracle: docs/src/reference/cli.md (Top cell): a die is one design and
    // the system file names a layout, not a cell, so a die layout with two
    // top cells is refused naming the die and both cells; the same die
    // written with one top cell gets past the die and on to the system
    // netlist (missing here).
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const a: gds.Structure = .{ .name = "a", .rects = &.{.{ 68, 20, .{ 0, 0, 1000, 1000 } }} };
    const b: gds.Structure = .{ .name = "b", .rects = &.{.{ 68, 20, .{ 5000, 0, 6000, 1000 } }} };
    _ = try writeCells(arena, tmp.dir, "two.gds", &.{ a, b });
    _ = try writeCells(arena, tmp.dir, "one.gds", &.{a});
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "t.deck", .data = "grid 1nm\nlayer met1 = gds(68, 20)\n" });
    for ([_][]const u8{ "two.gds", "one.gds" }, [_][]const u8{
        "error: system: d0: its layout has 2 top cells (a, b); a die is one design and the system file names no cell, so give the die a layout file with one top cell\n",
        "error: system: the system netlist\n",
    }) |layout, want| {
        try tmp.dir.writeFile(testing.io, .{ .sub_path = "s.json", .data = try std.fmt.allocPrint(arena, "{{ \"dies\": [{{ \"name\": \"d0\", \"layout\": \"{s}\", \"deck\": \"t.deck\", \"origin_nm\": [0, 0], \"rotate\": 0, \"mirror\": false }}], \"bonds\": [] }}", .{layout}) });
        const refused = try runIn(arena, tmp.dir, &.{ "system", "s.json", "--reference", "r.spice" });
        try testing.expectEqual(1, refused[0]);
        try testing.expectEqualStrings("", refused[1]);
        try testing.expect(std.mem.startsWith(u8, refused[2], want));
    }
}
