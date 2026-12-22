//! gf180mcu's fill rules that read the whole die, DCF.1a, DCF.1b and DCF.1d: a die
//! at the limit and one a 5 nm grid step past it, each a layout of its own.
//! gf180_rules.zig holds the rules that read one structure.
//!
//! Contents:
//! - `pub const Die = struct`, `pub const all`
//! - `pub fn write(a: Allocator, d: *const Die, bytes: *std.ArrayList(u8)) !void`: its GDSII

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const testgen = @import("testgen");
const gpurify = @import("gpurify");
const gpa = testing.allocator;
const io = testing.io;

/// One die: the foundry's check, whose id is our rule's too, its verdict,
/// and its shapes, each `x0, y0, x1, y1` in nm on COMP (22/0) or, the
/// second list, on Nwell (21/0).
pub const Die = struct { check: []const u8, fails: bool, comp: []const [4]i32, nwell: []const [4]i32 = &.{} };

/// DCF.1a: a gap in the COMP that covers the die, 20 um square and one grid
/// step more, 20 um inside its edge. DCF.1b and DCF.1d: a die of 10 by 10 um,
/// 25 % COMP and one grid step less, 70 % and one grid step more.
pub const all = [_]Die{
    .{ .check = "DCF.1a", .fails = false, .comp = &frame(40_000) },
    .{ .check = "DCF.1a", .fails = true, .comp = &frame(40_005) },
    .{ .check = "DCF.1b", .fails = false, .comp = &.{.{ 0, 0, 5_000, 5_000 }}, .nwell = &.{.{ 0, 0, 10_000, 10_000 }} },
    .{ .check = "DCF.1b", .fails = true, .comp = &.{.{ 0, 0, 5_000, 4_995 }}, .nwell = &.{.{ 0, 0, 10_000, 10_000 }} },
    .{ .check = "DCF.1d", .fails = false, .comp = &.{.{ 0, 0, 7_000, 10_000 }}, .nwell = &.{.{ 0, 0, 10_000, 10_000 }} },
    .{ .check = "DCF.1d", .fails = true, .comp = &.{.{ 0, 0, 7_005, 10_000 }}, .nwell = &.{.{ 0, 0, 10_000, 10_000 }} },
};

/// The die as one GDSII layout.
pub fn write(a: Allocator, d: *const Die, bytes: *std.ArrayList(u8)) !void {
    const Box = @typeInfo(@FieldType(testgen.gds.Structure, "rects")).pointer.child;
    var boxes: std.ArrayList(Box) = .empty;
    for (d.comp) |b| try boxes.append(a, .{ 22, 0, b });
    for (d.nwell) |b| try boxes.append(a, .{ 21, 0, b });
    try testgen.gds.writeLibrary(a, &.{.{ .name = "TOP", .rects = boxes.items }}, bytes);
}

// ---- private ----

/// A 60 um square of COMP but for the square from 20 um to `end`.
fn frame(comptime end: i32) [4][4]i32 {
    const die = 60_000;
    const gap = 20_000;
    return .{ .{ 0, 0, die, gap }, .{ 0, end, die, die }, .{ 0, 0, gap, die }, .{ end, 0, die, die } };
}

// ---- tests ----

test "gf180mcu's whole-die fill rules flag the die past the limit and pass the one at it" {
    // Oracle: construct-from-answer, the limits of fd_pv's dummy_comp.rb and
    // density.rb: an unfilled gap past 20 um, COMP under 25 % or over 70 % of the die. The
    // comparison harness runs the foundry's KLayout deck on the same dies.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    for (&all) |*d| {
        var bytes: std.ArrayList(u8) = .empty;
        try write(a, d, &bytes);
        var tmp = testing.tmpDir(.{});
        defer tmp.cleanup();
        try tmp.dir.writeFile(io, .{ .sub_path = "top.gds", .data = bytes.items });
        var rdiag: gpurify.RunDiagnostic = .{};
        const r = try gpurify.run(gpa, a, io, tmp.dir, .{ .layout = "top.gds", .deck = "gf180mcu" }, .{ .checks = .{ .drc = true } }, &gpurify.pdks.decks, &rdiag);
        const row = for (r.outputs.runs.items) |x| {
            if (std.mem.eql(u8, r.loaded.strings.resolve(x.rule), d.check)) break x;
        } else return error.TestNoRule;
        try testing.expectEqual(.ran, row.outcome);
        testing.expectEqual(d.fails, row.violations > 0) catch |e| {
            std.debug.print("{s}\n", .{d.check});
            return e;
        };
    }
}
