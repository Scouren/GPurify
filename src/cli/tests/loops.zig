//! `pex --loop` end to end through the command line: the loop's R and L per
//! frequency on the report, its ladder and its Touchstone file, and every
//! refusal a named one with a non-zero exit and no file written.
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

test "pex --loop reports R and L per frequency and writes the ladder and the Touchstone file" {
    // Oracle: closed form and spec example. At 1 kHz `ωL/R` is ~1e-7, so
    // each plate carries uniform current and the loop's R is the two in
    // series, 0.05 * 20/5 + 0.1 * 20/5 = 0.6 ohm, to 1e-6. The frequencies
    // print ascending, --sweep's and --frequency's merged; L falls and R
    // rises from 1 kHz to 10 GHz (skin and proximity effect). The ladder
    // file holds `.subckt sig a b`; the Touchstone file names port 1 `sig`
    // and has the option line `# Hz S RI R 5e1` and one record a frequency.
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
