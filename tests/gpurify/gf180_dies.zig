//! gf180mcu's fill rules that read the whole die, DCF.1a, DCF.1b, DCF.1d and
//! the least densities of Poly2 and the metals: a die at the limit and one a
//! 5 nm grid step past it, each a layout of its own. DF.2b, the widest COMP,
//! stands here too: it refuses a layout with a 45 degree COMP on it, and the
//! sheet of gf180_rules.zig has some.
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

/// One die: the foundry's check, whose id is our rule's too, its verdict and
/// its shapes.
pub const Die = struct { check: []const u8, fails: bool, shapes: []const Box };

/// DCF.1a: a gap in the COMP that covers the die, 20 um square and one grid
/// step more, 20 um inside its edge; the larger gap again with dummy COMP or
/// each layer that keeps dummy COMP out drawn over it. The densities, each a
/// die of 10 by 10 um: the limit and one grid step past it, half of it drawn
/// and half dummy fill, so neither layer reaches it alone.
pub const all = gaps ++ [_]Die{
    share("DCF.1b", false, 22, 1_250, 1_250),
    share("DCF.1b", true, 22, 1_250, 1_245),
    share("DCF.1d", false, 22, 3_500, 3_500),
    share("DCF.1d", true, 22, 3_500, 3_505),
} ++ least("PL.8", 30, 1_400) ++ least("M1.4", 34, 3_000) ++ least("M2.4", 36, 3_000) ++
    least("M3.4", 42, 3_000) ++ least("M4.4", 46, 3_000) ++ least("M5.4", 81, 3_000) ++ least("MT.3", 53, 3_000) ++ wide;

/// One rectangle: GDS layer and datatype, then `x0, y0, x1, y1` in nm.
const Box = @typeInfo(@FieldType(testgen.gds.Structure, "rects")).pointer.child;

const gaps = [_]Die{
    .{ .check = "DCF.1a", .fails = false, .shapes = &frame(40_000) },
    .{ .check = "DCF.1a", .fails = true, .shapes = &frame(40_005) },
    kept(22, 4), // comp_dummy
    kept(111, 5), // ndmy
    kept(110, 5), // res_mk
    kept(37, 0), // pad
    kept(151, 5), // ind_mk
    kept(21, 0), // nwell, whose rim keeps fill out
    kept(12, 0), // dnwell
    kept(204, 0), // lvpwell
    kept(55, 0), // dualgate
};

/// DF.2b: a COMP 100 um wide less 5 nm and one 5 nm wider than that; the
/// wider one inside MOS_CAP_MK, and with 5 nm of it past the marker.
const wide = [_]Die{
    .{ .check = "DF.2b", .fails = false, .shapes = &.{.{ 22, 0, .{ 0, 0, 99_995, 99_995 } }} },
    .{ .check = "DF.2b", .fails = true, .shapes = &.{.{ 22, 0, .{ 0, 0, 100_005, 100_005 } }} },
    .{ .check = "DF.2b", .fails = false, .shapes = &.{ .{ 22, 0, .{ 5, 5, 100_010, 100_010 } }, .{ 166, 5, .{ 0, 0, 100_015, 100_015 } } } },
    .{ .check = "DF.2b", .fails = false, .shapes = &.{ .{ 22, 0, .{ 0, 0, 100_005, 100_005 } }, .{ 166, 5, .{ 0, 0, 100_000, 100_005 } } } },
};

/// The die as one GDSII layout.
pub fn write(a: Allocator, d: *const Die, bytes: *std.ArrayList(u8)) !void {
    try testgen.gds.writeLibrary(a, &.{.{ .name = "TOP", .rects = d.shapes }}, bytes);
}

// ---- private ----

/// A 60 um square of COMP but for the square from 20 um to `end`.
fn frame(comptime end: i32) [4]Box {
    const die = 60_000;
    const gap = 20_000;
    return .{ .{ 22, 0, .{ 0, 0, die, gap } }, .{ 22, 0, .{ 0, end, die, die } }, .{ 22, 0, .{ 0, 0, gap, die } }, .{ 22, 0, .{ end, 0, die, die } } };
}

/// The gap too large, with a box of another layer across its middle: its
/// edges, and the rim along them, leave no 20 um square free.
fn kept(comptime layer: i16, comptime datatype: i16) Die {
    const across: Box = .{ layer, datatype, .{ 20_000, 28_000, 40_005, 32_000 } };
    return .{ .check = "DCF.1a", .fails = false, .shapes = &(frame(40_005) ++ [1]Box{across}) };
}

/// A die, 10 um square by its Nwell, `drawn` nm of its width under the layer and `dummy` nm under its
/// dummy fill, datatype 4.
fn share(comptime check: []const u8, comptime fails: bool, comptime layer: i16, comptime drawn: i32, comptime dummy: i32) Die {
    return .{ .check = check, .fails = fails, .shapes = &.{
        .{ 21, 0, .{ 0, 0, 10_000, 10_000 } },
        .{ layer, 0, .{ 0, 0, drawn, 10_000 } },
        .{ layer, 4, .{ 5_000, 0, 5_000 + dummy, 10_000 } },
    } };
}

/// A least density: the die at the limit and one grid step under it.
fn least(comptime check: []const u8, comptime layer: i16, comptime width: i32) [2]Die {
    return .{ share(check, false, layer, width / 2, width / 2), share(check, true, layer, width / 2, width / 2 - 5) };
}

// ---- tests ----

test "gf180mcu's whole-die rules flag the die past the limit and pass the one at it" {
    // Oracle: construct-from-answer, the limits of fd_pv's dummy_comp.rb and
    // density.rb: an unfilled gap past 20 um; COMP under 25 % or over 70 % of
    // the die, Poly2 under 14 %, a metal under 30 %, dummy fill counted in; and
    // of comp.rb: COMP over 100 um wide past MOS_CAP_MK. The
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
