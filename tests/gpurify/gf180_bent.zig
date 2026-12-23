//! The shipped gf180mcu deck sizes a bent gate by its edges, as KLayout's MOS
//! extractor does: one L-shaped gate per polarity, read from GDS through
//! extraction. mos_bent.zig holds the measure itself, against KLayout.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const geom = @import("geom");
const gpurify = @import("gpurify");
const testgen = @import("testgen");
const gpa = testing.allocator;
const io = testing.io;

// ---- tests ----

test "gf180mcu's deck gives an L-shaped gate of each polarity its edges' w and l" {
    // Oracle: by hand. A gate 280 wide turns once in a 4 um square of COMP:
    // its outer side is 2500 + 2500 long, its inner one 2220 + 2220, so w is
    // their mean, 4720; its area is 280 x (2500 + 2220), so l is 280.
    const Rect = std.meta.Child(@FieldType(testgen.gds.Structure, "rects"));
    const arms = [_]Rect{ .{ 22, 0, .{ -1000, -1000, 3000, 3000 } }, .{ 30, 0, .{ 500, 500, 780, 3300 } }, .{ 30, 0, .{ 500, 500, 3300, 780 } } };
    const around = [4]i32{ -2000, -2000, 4000, 4000 };
    for ([2][]const Rect{ &.{.{ 32, 0, around }}, &.{ .{ 31, 0, around }, .{ 21, 0, around } } }, [2][]const u8{ "nfet_03v3", "pfet_03v3" }) |implant, model| {
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        const a = arena.allocator();
        var bytes: std.ArrayList(u8) = .empty;
        try testgen.gds.writeLibrary(a, &.{.{ .name = "TOP", .rects = try std.mem.concat(a, Rect, &.{ &arms, implant }) }}, &bytes);
        var tmp = testing.tmpDir(.{});
        defer tmp.cleanup();
        try tmp.dir.writeFile(io, .{ .sub_path = "bent.gds", .data = bytes.items });
        try tmp.dir.writeFile(io, .{ .sub_path = "gf180mcu.deck", .data = gpurify.pdks.gf180mcu });
        var strings: geom.StrTable = .empty;
        var ldiag: gpurify.LoadDiagnostic = .{};
        const die = try gpurify.loadDie(gpa, a, io, tmp.dir, "bent.gds", "gf180mcu.deck", &strings, &ldiag);
        var ediag: gpurify.ExtractDiagnostic = .none;
        const extracted = try gpurify.extractLayout(gpa, a, &die.store, &die.deck.deck, &die.provenance, &ediag);
        const d = &extracted.devices;
        try testing.expectEqual(1, d.len());
        try testing.expectEqualStrings(model, strings.resolve(d.model.items[0]));
        var sizes = [2]f64{ 0, 0 };
        const p = d.paramsOf(@fromBackingInt(0));
        for (p.names, p.measures) |name, m| {
            const size = switch (name) {
                .width => &sizes[0],
                .length => &sizes[1],
                else => continue,
            };
            size.* = switch (m) {
                .length => |x| @floatFromInt(x),
                .length_ratio => |r| @as(f64, @floatFromInt(r.num)) / @as(f64, @floatFromInt(r.den)),
                .area, .count, .area_share, .length_share => return error.TestMeasureKind,
            };
        }
        try testing.expectEqual([2]f64{ 4720, 280 }, sizes);
    }
}
