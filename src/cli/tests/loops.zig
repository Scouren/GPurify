//! `pex --loop` end to end through the command line: the loop's R and L per
//! frequency on the report, its ladder and its Touchstone file, nominal
//! and per process corner, and every refusal a named one with a non-zero
//! exit and no file written.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const testgen = @import("testgen");
const gds = testgen.gds;
const main = @import("../../main.zig");
const runIn = main.runIn;

// ---- tests ----

/// Two stacked plates and a third far away: met1 0.1 ohm/sq, met2 0.05.
const deck =
    \\grid 1nm
    \\extraction rcc coupling_halo 10
    \\layer met1 = gds(1, 0)
    \\layer via1 = gds(2, 0)
    \\layer met2 = gds(3, 0)
    \\connect conductors [met1, met2]
    \\connect via via1 [met1, met2]
    \\connect label met1 names met1
    \\connect label met2 names met2
    \\pex met1 thickness 100nm height 1000nm sheet 0.1ohm dielectric 3.9 area_cap 30aF/um2 fringe_cap 40aF/um
    \\pex via1 thickness 100nm height 1100nm sheet 2ohm dielectric 3.9 area_cap 0aF/um2 fringe_cap 0aF/um
    \\pex met2 thickness 100nm height 1200nm sheet 0.05ohm dielectric 3.9 area_cap 20aF/um2 fringe_cap 30aF/um
    \\
;

/// `sig`: a 20 x 5 um met2 plate; `gnd`: the met1 plate under it; `far`: a
/// met1 plate 500 um off.
fn writeLayout(arena: Allocator, dir: std.Io.Dir) !void {
    const cells = [_]gds.Structure{.{
        .name = "TOP",
        .rects = &.{ .{ 3, 0, .{ 0, 0, 20_000, 5_000 } }, .{ 1, 0, .{ 0, 0, 20_000, 5_000 } }, .{ 1, 0, .{ 520_000, 0, 540_000, 5_000 } } },
        .texts = &.{ .{ 3, 0, 1_000, 2_500, "sig" }, .{ 1, 0, 1_000, 2_500, "gnd" }, .{ 1, 0, 530_000, 2_500, "far" } },
    }};
    var bytes: std.ArrayList(u8) = .empty;
    try gds.writeLibrary(arena, &cells, &bytes);
    try dir.writeFile(testing.io, .{ .sub_path = "t.gds", .data = bytes.items });
    try dir.writeFile(testing.io, .{ .sub_path = "t.deck", .data = deck });
}

/// The value after `key` on the report line that starts with `prefix`.
fn valueAfter(report: []const u8, prefix: []const u8, key: []const u8) !f64 {
    const at = std.mem.indexOf(u8, report, prefix) orelse return error.TestLineMissing;
    const line = report[at..][0..std.mem.indexOfScalar(u8, report[at..], '\n').?];
    const k = std.mem.indexOf(u8, line, key).? + key.len;
    const end = std.mem.indexOfScalarPos(u8, line, k, ' ') orelse line.len;
    return std.fmt.parseFloat(f64, line[k..end]);
}

/// The loop layout with `sig` drawn `grow` nm wider a side, as
/// `<name>.gds`, and the deck at `celsius` with every row's resistor law
/// and `extra` after, as `<name>.deck`.
fn writeCorner(arena: Allocator, dir: std.Io.Dir, name: []const u8, grow: i32, celsius: u32, extra: []const u8) !void {
    const cells = [_]gds.Structure{.{
        .name = "TOP",
        .rects = &.{ .{ 3, 0, .{ -grow, -grow, 20_000 + grow, 5_000 + grow } }, .{ 1, 0, .{ 0, 0, 20_000, 5_000 } }, .{ 1, 0, .{ 520_000, 0, 540_000, 5_000 } } },
        .texts = &.{ .{ 3, 0, 1_000, 2_500, "sig" }, .{ 1, 0, 1_000, 2_500, "gnd" }, .{ 1, 0, 530_000, 2_500, "far" } },
    }};
    var bytes: std.ArrayList(u8) = .empty;
    try gds.writeLibrary(arena, &cells, &bytes);
    try dir.writeFile(testing.io, .{ .sub_path = try std.fmt.allocPrint(arena, "{s}.gds", .{name}), .data = bytes.items });
    const rows = try std.mem.replaceOwned(u8, arena, deck, "aF/um\n", "aF/um tc1 3e-3/K tc2 1e-6/K2\n");
    const text = try std.fmt.allocPrint(arena, "{s}temperature {d}C nominal 25C\n{s}", .{ rows, celsius, extra });
    try dir.writeFile(testing.io, .{ .sub_path = try std.fmt.allocPrint(arena, "{s}.deck", .{name}), .data = text });
}

/// The report's lines under `heading`, up to the next heading or the end.
fn block(report: []const u8, heading: []const u8) ![]const u8 {
    const at = (std.mem.indexOf(u8, report, heading) orelse return error.TestLineMissing) + heading.len;
    const end = std.mem.indexOfPos(u8, report, at, "loops, corner ") orelse report.len;
    return report[at..end];
}

test "pex --loop reports R and L per frequency and writes the ladder and the Touchstone file" {
    // Oracle: closed form and spec example. At 1 kHz `ωL/R` is ~1e-7, so
    // each plate carries uniform current and the loop's R is the two in
    // series, 0.05 * 20/5 + 0.1 * 20/5 = 0.6 ohm, to 1e-6. The frequencies
    // print ascending, --sweep's and --frequency's merged; L falls and R
    // rises from 1 kHz to 10 GHz (skin and proximity effect). The ladder
    // file holds `.subckt sig a b`; the Touchstone file names port 1 `sig`
    // and has the option line `# Hz S RI R 5e1` and one record a frequency.
    // A run without --ladder reports the 1 MHz default and fits nothing.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try writeLayout(arena, tmp.dir);
    const r = try runIn(arena, tmp.dir, &.{ "pex", "t.gds", "--deck", "t.deck", "--loop", "sig", "--return", "gnd", "--sweep", "1e3:1e5:1", "--frequency=1e10", "--ladder", "l.sp", "--touchstone", "t.s1p" });
    if (r[0] != 0) std.debug.print("{s}\n{s}\n", .{ r[1], r[2] });
    try testing.expectEqual(0, r[0]);
    try testing.expectEqualStrings("wrote l.sp\nwrote t.s1p\n", r[2]);
    const at = std.mem.indexOf(u8, r[1], "loops:\n").?;
    var lines = std.mem.splitScalar(u8, r[1][at + "loops:\n".len ..], '\n');
    for ([_][]const u8{ "1e3", "1e4", "1e5", "1e10" }) |f| try testing.expect(std.mem.startsWith(u8, lines.next().?, try std.fmt.allocPrint(arena, "  sig at {s} Hz: R ", .{f})));
    const r_low = try valueAfter(r[1], "  sig at 1e3 Hz", "R ");
    try testing.expect(@abs(r_low - 0.6) / 0.6 < 1e-6);
    try testing.expect(try valueAfter(r[1], "  sig at 1e10 Hz", "R ") > r_low);
    try testing.expect(try valueAfter(r[1], "  sig at 1e10 Hz", "L ") < try valueAfter(r[1], "  sig at 1e3 Hz", "L "));
    const ladder = try tmp.dir.readFileAlloc(testing.io, "l.sp", arena, .unlimited);
    try testing.expect(std.mem.indexOf(u8, ladder, "\n.subckt sig a b\n") != null);
    try testing.expect(std.mem.endsWith(u8, ladder, ".ends\n"));
    const touchstone = try tmp.dir.readFileAlloc(testing.io, "t.s1p", arena, .unlimited);
    try testing.expect(std.mem.indexOf(u8, touchstone, "! port 1: sig\n# Hz S RI R 5e1\n") != null);
    var records: usize = 0;
    var rows = std.mem.splitScalar(u8, touchstone, '\n');
    while (rows.next()) |row| if (row.len > 0 and row[0] != '!' and row[0] != '#') {
        records += 1;
    };
    try testing.expectEqual(4, records);
    // Without --ladder no ladder is fitted, and the solve still reports.
    const bare = try runIn(arena, tmp.dir, &.{ "pex", "t.gds", "--deck", "t.deck", "--loop", "sig", "--return", "gnd" });
    try testing.expectEqual(0, bare[0]);
    try testing.expect(std.mem.indexOf(u8, bare[1], "loops:\n  sig at 1e6 Hz: R ") != null);
}

test "a loop the run cannot solve is refused by name, exits 1 and writes no file" {
    // Oracle: spec example (the brief's rule): a name on no net, a return
    // named as a signal and a signal with no return within 100 um each
    // refuse the PEX stage with a line naming the net, exit 1, and leave no
    // ladder or Touchstone file: nothing falls back to the 1 MHz partial
    // value. A command line missing its --return or its --loop is refused
    // before any run.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try writeLayout(arena, tmp.dir);
    const head = [_][]const u8{ "pex", "t.gds", "--deck", "t.deck", "--ladder", "l.sp", "--touchstone", "t.s1p" };
    const Case = struct { []const []const u8, []const u8 };
    const cases = [_]Case{
        .{ &.{ "--loop", "nosuch", "--return", "gnd" }, "  pex: refused, --loop nosuch: no extracted net is named nosuch\n" },
        .{ &.{ "--loop", "sig", "--return", "missing" }, "  pex: refused, --return missing: no extracted net is named missing\n" },
        .{ &.{ "--loop", "sig", "--return", "sig" }, "  pex: refused, sig is named both as a --loop signal and as its --return\n" },
        .{ &.{ "--loop", "sig", "--return", "far" }, "  pex: refused, loop sig: the nearest return is " },
    };
    for (cases) |c| {
        const r = try runIn(arena, tmp.dir, try std.mem.concat(arena, []const u8, &.{ &head, c[0] }));
        try testing.expectEqual(1, r[0]);
        if (std.mem.indexOf(u8, r[1], c[1]) == null) {
            std.debug.print("want {s}\ngot:\n{s}\n{s}\n", .{ c[1], r[1], r[2] });
            return error.TestRefusalMissing;
        }
        try testing.expect(std.mem.indexOf(u8, r[1], "loops:") == null);
        for ([_][]const u8{ "l.sp", "t.s1p" }) |file| try testing.expectError(error.FileNotFound, tmp.dir.access(testing.io, file, .{}));
    }
    const usage = [_]Case{
        .{ &.{ "--loop", "sig" }, "error: --loop needs a --return net for its current to return on\n" },
        .{ &.{ "--return", "gnd" }, "error: --return, --frequency, --sweep, --ladder and --touchstone belong to the --loop solve, and no --loop net was named\n" },
        .{ &.{ "--loop", "sig", "--return", "gnd", "--frequency", "0" }, "error: --frequency wants a positive frequency in Hz, got 0\n" },
    };
    for (usage) |c| {
        const r = try runIn(arena, tmp.dir, try std.mem.concat(arena, []const u8, &.{ &head, c[0] }));
        try testing.expectEqual(1, r[0]);
        try testing.expect(std.mem.startsWith(u8, r[2], c[1]));
    }
}

test "pex --loop solves each corner, equal to a run of the deck and layout that corner is" {
    // Oracle: metamorphic and closed form. Corner `hot` (125C) and corner
    // `wide` (a 200 nm met2 bias) of one deck: each corner's report lines,
    // ladder and Touchstone file equal, byte for byte, the nominal ones of
    // the deck at 125C and of the layout with `sig` drawn 100 nm wider a
    // side. At 1 kHz the hot loop's R is the two plates in series under the
    // resistor law, 0.6 * (1 + 3e-3 * 100 + 1e-6 * 100^2) = 0.786 ohm, to
    // 1e-6. A corner's files take the corner's name before the extension.
    // A corner whose return is shifted 300 um refuses PEX under the
    // corner's name, the return 280 to 320 um from an end (the plate's
    // span from the ends, its cells' offsets under 1 um).
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try writeCorner(arena, tmp.dir, "t", 0, 25, "corner hot temperature 125C\ncorner wide bias met2 200nm\n");
    try writeCorner(arena, tmp.dir, "hot", 0, 125, "");
    try writeCorner(arena, tmp.dir, "wide", 100, 25, "");
    const solve = [_][]const u8{ "--loop", "sig", "--return", "gnd", "--sweep", "1e3:1e5:1", "--frequency=1e10" };
    const all = try runIn(arena, tmp.dir, try std.mem.concat(arena, []const u8, &.{ &.{ "pex", "t.gds", "--deck", "t.deck", "--ladder", "l.sp", "--touchstone", "t.s1p" }, &solve }));
    if (all[0] != 0) std.debug.print("{s}\n{s}\n", .{ all[1], all[2] });
    try testing.expectEqual(0, all[0]);
    try testing.expectEqualStrings("wrote l.sp\nwrote t.s1p\nwrote l.hot.sp\nwrote t.hot.s1p\nwrote l.wide.sp\nwrote t.wide.s1p\n", all[2]);
    for ([_][]const u8{ "hot", "wide" }) |corner| {
        const alone = try runIn(arena, tmp.dir, try std.mem.concat(arena, []const u8, &.{ &.{ "pex", try std.fmt.allocPrint(arena, "{s}.gds", .{corner}), "--deck", try std.fmt.allocPrint(arena, "{s}.deck", .{corner}), "--ladder", "alone.sp", "--touchstone", "alone.s1p" }, &solve }));
        try testing.expectEqual(0, alone[0]);
        try testing.expectEqualStrings(try block(alone[1], "loops:\n"), try block(all[1], try std.fmt.allocPrint(arena, "loops, corner {s}:\n", .{corner})));
        for ([_][]const u8{ "l", "t" }, [_][]const u8{ "sp", "s1p" }) |stem, ext| {
            const got = try tmp.dir.readFileAlloc(testing.io, try std.fmt.allocPrint(arena, "{s}.{s}.{s}", .{ stem, corner, ext }), arena, .unlimited);
            const want = try std.fmt.allocPrint(arena, "alone.{s}", .{ext});
            try testing.expectEqualStrings(try tmp.dir.readFileAlloc(testing.io, want, arena, .unlimited), got);
        }
    }
    const r_hot = try valueAfter(try block(all[1], "loops, corner hot:\n"), "  sig at 1e3 Hz", "R ");
    try testing.expect(@abs(r_hot - 0.786) / 0.786 < 1e-6);

    try writeCorner(arena, tmp.dir, "off", 0, 25, "corner off shift met1 300um 0nm\n");
    const off = try runIn(arena, tmp.dir, try std.mem.concat(arena, []const u8, &.{ &.{ "pex", "off.gds", "--deck", "off.deck" }, &solve }));
    try testing.expectEqual(1, off[0]);
    const d = try valueAfter(off[1], "  pex: refused, corner off: loop sig: ", "the nearest return is ");
    try testing.expect(280.0 <= d and d <= 321.0);
    try testing.expect(std.mem.indexOf(u8, off[1], " um from an end, past the 100.000 um a return may be\n") != null);
}
