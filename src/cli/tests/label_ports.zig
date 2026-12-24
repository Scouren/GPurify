//! The nets `labels_are_ports: true` spares, named alike however the ERC
//! ran: cold, restored from a checkpoint, beside an incremental state,
//! hierarchical without the flat layout, and in the resident server.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const testgen = @import("testgen");
const main = @import("../../main.zig");
const runIn = main.runIn;
const serve = @import("../serve/session.zig");
const version = @import("build_info").version;
const io = testing.io;

const deck =
    \\grid 1nm
    \\layer diff = gds(1, 0)
    \\layer poly = gds(2, 0)
    \\layer text = gds(2, 1)
    \\layer gate = poly and diff
    \\layer sd = diff not poly
    \\connect conductors [sd, poly]
    \\connect touch_within_layer
    \\connect label text names poly
    \\device mos gate model "nfet" terminals [poly, sd, sd]
    \\rule fg floating_gate(; labels_are_ports: true)
    \\rule strict floating_gate(; labels_are_ports: false)
    \\
;

// ---- tests ----

test "the nets taken as ports are the same cold, resumed, incremental, hierarchical and served" {
    // Oracle: the layout, one undriven gate labelled A in the top cell and
    // one in a placed cell with no label there, so `fg` names A and finds
    // one, and `strict` names none and finds two; and the cold run's own
    // bytes for every other way to run.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var bytes: std.ArrayList(u8) = .empty;
    try testgen.gds.writeLibrary(arena, &.{
        .{ .name = "CELL", .rects = &.{ .{ 1, 0, .{ 0, 0, 500, 200 } }, .{ 2, 0, .{ 200, -100, 300, 300 } } } },
        .{ .name = "TOP", .rects = &.{ .{ 1, 0, .{ 0, 0, 500, 200 } }, .{ 2, 0, .{ 200, -100, 300, 300 } } }, .texts = &.{.{ 2, 1, 250, 250, "A" }}, .refs = &.{.{ .cell = "CELL", .at = .{ 0, 5000 } }} },
    }, &bytes);
    try tmp.dir.writeFile(io, .{ .sub_path = "t.gds", .data = bytes.items });
    try tmp.dir.writeFile(io, .{ .sub_path = "t.deck", .data = deck });

    const lines = [_][2][]const u8{
        .{ "text", "  fg: ran, examined 2 shapes, found 1 violations, 1 gate net nothing drives taken as a port by label alone: A\n  strict: ran, examined 2 shapes, found 2 violations\n" },
        .{ "json", "{\"rule\":\"fg\",\"domain\":\"erc\",\"outcome\":\"ran\",\"examined\":2,\"violations\":1,\"ports\":{\"count\":1,\"names\":[\"A\"]}},{\"rule\":\"strict\",\"domain\":\"erc\",\"outcome\":\"ran\",\"examined\":2,\"violations\":2}" },
    };
    for (lines) |l| {
        const format, const line = l;
        const args = [_][]const u8{ "erc", "t.gds", "--deck", "t.deck", "--format", format };
        const cold = try runIn(arena, tmp.dir, &args);
        errdefer std.debug.print("cold:\n{s}\n", .{cold[1]});
        try testing.expect(std.mem.indexOf(u8, cold[1], line) != null);
        const ck = try std.fmt.allocPrint(arena, "ck-{s}", .{format});
        const state = try std.fmt.allocPrint(arena, "inc-{s}", .{format});
        // The second of each pair reads what the first left.
        const ways = [_][2][]const u8{
            .{ "--checkpoint", ck },            .{ "--resume", ck },
            .{ "--incremental", state },        .{ "--incremental", state },
            .{ "--hierarchy", "hierarchical" },
        };
        for (ways) |way| {
            errdefer std.debug.print("{s} {s}\n", .{ way[0], format });
            const got = try runIn(arena, tmp.dir, try std.mem.concat(arena, []const u8, &.{ &args, &way }));
            try testing.expectEqualStrings(cold[1], got[1]);
            try testing.expectEqual(cold[0], got[0]);
        }
        if (!std.mem.eql(u8, format, "json")) continue;
        var in: std.Io.Reader = .fixed("{\"op\":\"load\",\"layout\":\"t.gds\"}\n{\"op\":\"check\",\"domain\":\"erc\"}\n");
        var out: std.Io.Writer.Allocating = .init(arena);
        var err: std.Io.Writer.Allocating = .init(arena);
        try testing.expectEqual(0, try serve.run(testing.allocator, io, tmp.dir, &.{ "--deck", "t.deck" }, &in, &out.writer, &err.writer, version));
        try testing.expect(std.mem.indexOf(u8, out.written(), std.mem.trimEnd(u8, cold[1], "\n")) != null);
    }
}
