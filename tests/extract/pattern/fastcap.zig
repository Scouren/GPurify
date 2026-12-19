//! The characterised pattern tables against FastCap 2.0 (P02's external
//! reference): `fixture.coarse`'s `m1` and `m2` characterised at a 500 nm
//! width and first spacing, then the FastCap suite's wire, coupled-wire,
//! crossing-bus and plate structures (../fastcap.zig, sizes 1, 2 and 4)
//! extracted by the tables and solved by FastCap, its value extrapolated
//! over three panel edges. Every Maxwell entry that matters (at least 5 %
//! of the smaller of its two diagonals) is held to its class's `gates`,
//! the largest relative difference measured, rounded up; the statistics are printed
//! and published in docs/src/reference/pex/capacitance.md. Built only with
//! `-Dcomparison-tests=true`; a missing `fastcap` fails.
//!
//! Contents: `gates`, `negligible`; the test.

const std = @import("std");
const testing = std.testing;
const extract = @import("extract");
const fixture = @import("../fixture.zig");
const fastcap = @import("../fastcap.zig");
const matrix = @import("matrix.zig");
const pattern = extract.pattern;
const gpa = testing.allocator;

/// The largest relative difference of an entry per class, tables against
/// FastCap: the measured max, rounded up to the next hundredth (the
/// crossing's over-read of short crossing wires is the tables' open limit,
/// docs/src/reference/pex/capacitance.md).
const gates = std.enums.EnumArray(fastcap.Class, f64).init(.{
    .plates = 0.36,
    .wire = 0.01,
    .coupled = 0.04,
    .crossing = 1.24,
    .comb = 0,
});

/// An entry under this share of the smaller of its two diagonals is not
/// compared, as ../fastcap.zig compares.
const negligible = 0.05;

test "fastcap: pattern C from the characterised tables against FastCap's matrices" {
    // Oracle: FastCap 2.0 on the same boxes (its grounded-plane matrix by
    // the method of images, Richardson-extrapolated over three panel
    // edges: ../fastcap.zig), a solver that shares no code with the
    // characteriser's boundary-element solve nor with the table lookup.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var tables: pattern.characterise.Tables = .{};
    defer tables.deinit(gpa);
    var diag: extract.capacitance.Diagnostic = .{};
    try pattern.characterise.characteriseInto(gpa, fixture.device, fixture.coarse.stack(), fixture.grid, &.{ @fromBackingInt(0), @fromBackingInt(2) }, .{ .width_nm = &.{ 500, 500 }, .spacing_nm = &.{ 500, 500 } }, &tables, &diag);
    std.debug.print("coarse: error bound {d:.4}\n", .{tables.error_bound});
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var failed = false;
    for ([_]fastcap.Class{ .wire, .coupled, .crossing, .plates }) |class| {
        var errors: std.ArrayList(f64) = .empty;
        for ([_]i64{ 1, 2, 4 }) |s| {
            const boxes = try fastcap.boxesOf(a, class, s);
            var nets: u32 = 0;
            for (boxes) |b| nets = @max(nets, b.net + 1);
            const theirs, _ = try fastcap.fastcap(a, tmp.dir, boxes, nets);
            var c = try fixture.Case.init(boxes, &.{}, 3);
            defer c.deinit();
            const ours = try matrix.tablesFf(a, &fixture.coarse, tables.table(), &c, nets);
            for (0..nets) |i| for (i..nets) |j| {
                const want = theirs[i * nets + j];
                if (@abs(want) < negligible * @min(theirs[i * nets + i], theirs[j * nets + j])) continue;
                const e = @abs(ours[i * nets + j] - want) / @abs(want);
                std.debug.print("{t:<9} s{d} C{d}{d}  fastcap {d:>10.4}  tables {d:>10.4}  {d:>7.2} %\n", .{ class, s, i, j, want, ours[i * nets + j], (ours[i * nets + j] - want) / @abs(want) * 100 });
                try errors.append(a, e);
            };
        }
        var sum: f64 = 0;
        var max: f64 = 0;
        for (errors.items) |e| {
            sum += e;
            max = @max(max, e);
        }
        std.debug.print("{t}: n {d} mean {d:.4} max {d:.4}\n", .{ class, errors.items.len, sum / @as(f64, @floatFromInt(errors.items.len)), max });
        if (max > gates.get(class)) failed = true;
    }
    try testing.expect(!failed);
}
