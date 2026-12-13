//! The LVS report and the cross-reference databases through the binary
//! (catalog LVS-080, LVS-083; gap reports L31, L32): `--lvs-report`,
//! `--l2n` and `--lvsdb` written beside a run of the inverter whose
//! drawn widths differ from its schematic's, and the `--xref` query
//! answered from that `.lvsdb` on its own command line.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const paths = @import("paths");
const main = @import("../../main.zig");

// ---- private ----

/// Copies the fixture's layout, deck and schematic into `dir` and runs
/// `lvs` on them with `extra` after the inputs.
fn runFixture(arena: Allocator, dir: std.Io.Dir, extra: []const []const u8) !struct { u8, []const u8, []const u8 } {
    var root = try std.Io.Dir.cwd().openDir(testing.io, paths.root, .{});
    defer root.close(testing.io);
    const files = [_][2][]const u8{
        .{ "tests/fixtures/lvs/LVS_PARAM_MISMATCH.gds", "t.gds" },
        .{ "tests/fixtures/params.deck", "t.deck" },
        .{ "tests/fixtures/lvs_refs/LVS_PARAM_MISMATCH.spice", "r.spice" },
    };
    for (files) |f| try dir.writeFile(testing.io, .{ .sub_path = f[1], .data = try root.readFileAlloc(testing.io, f[0], arena, .unlimited) });
    var argv: std.ArrayList([]const u8) = .empty;
    try argv.appendSlice(arena, &.{ "lvs", "t.gds", "--deck", "t.deck", "--reference", "r.spice" });
    try argv.appendSlice(arena, extra);
    return main.runIn(arena, dir, argv.items);
}

fn field(v: std.json.Value, name: []const u8) std.json.Value {
    return v.object.get(name) orelse std.debug.panic("no field {s}", .{name});
}

// ---- tests ----

test "--lvs-report, --l2n and --lvsdb are written beside a run, the report's counts the fixture's" {
    // Oracle: the Netgen ledger (tests/xcheck/netgen.tsv: LVS_PARAM_MISMATCH's
    // verdict and its device and net counts agree with Netgen: 2 devices
    // and 4 nets a side, a mismatch) and the stdout golden
    // (tests/golden/lvs/LVS_PARAM_MISMATCH.lvs: two lvs.parameter_mismatch
    // rows, exit 1). The databases open with KLayout's format lines.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const ran = try runFixture(arena, tmp.dir, &.{ "--lvs-report", "r.json", "--l2n", "r.l2n", "--lvsdb", "r.lvsdb" });
    try testing.expectEqual(1, ran[0]);
    try testing.expectEqualStrings("wrote r.l2n\nwrote r.lvsdb\nwrote r.json\n", ran[2]);
    const text = try tmp.dir.readFileAlloc(testing.io, "r.json", arena, .unlimited);
    const report = try std.json.parseFromSliceLeaky(std.json.Value, arena, text, .{});
    try testing.expectEqualStrings("mismatch", field(report, "verdict").string);
    try testing.expectEqualStrings("t.gds", field(report, "layout_file").string);
    for ([_][]const u8{ "layout", "reference" }) |side| {
        const counts = field(report, side);
        try testing.expectEqual(2, field(counts, "devices").integer);
        try testing.expectEqual(4, field(counts, "nets").integer);
    }
    const classes = field(report, "discrepancies").array.items;
    try testing.expectEqual(1, classes.len);
    try testing.expectEqualStrings("lvs.parameter_mismatch", field(classes[0], "class").string);
    try testing.expectEqual(2, field(classes[0], "found").integer);
    const l2n = try tmp.dir.readFileAlloc(testing.io, "r.l2n", arena, .unlimited);
    const lvsdb = try tmp.dir.readFileAlloc(testing.io, "r.lvsdb", arena, .unlimited);
    try testing.expect(std.mem.startsWith(u8, l2n, "#%l2n-klayout\n"));
    try testing.expect(std.mem.startsWith(u8, lvsdb, "#%lvsdb-klayout\n"));
}

test "the --xref query answers from the .lvsdb alone, as text and as JSON" {
    // Oracle: the fixture itself. Its layout labels its nets LVS_INV_n0..n5;
    // LVS_INV_n4 is the one net both drains share, which the schematic
    // (tests/fixtures/lvs_refs/LVS_PARAM_MISMATCH.spice) names Y (M0's and
    // M1's drain). Both MOS differ in width (the stdout golden's two
    // parameter_mismatch rows), so M0 pairs and mismatches; its gate is
    // the drawn 50 by 200 nm poly over the channel at (200, 0). The layout and
    // schematic are deleted before the query: it reads the database alone.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    _ = try runFixture(arena, tmp.dir, &.{ "--lvsdb", "r.lvsdb", "--l2n", "r.l2n" });
    for ([_][]const u8{ "t.gds", "t.deck", "r.spice" }) |f| try tmp.dir.deleteFile(testing.io, f);
    const text = try main.runIn(arena, tmp.dir, &.{ "lvs", "--xref", "r.lvsdb", "--xref-net", "LVS_INV_n4", "--xref-device", "M0" });
    try testing.expectEqual(0, text[0]);
    try testing.expectEqualStrings("", text[2]);
    try testing.expectEqualStrings("net LVS_INV_n4: schematic net Y (match)\ndevice M0: layout device $1 at (0.2, 0), box (0.2, 0) to (0.25, 0.2) um (mismatch)\n", text[1]);
    const json = try main.runIn(arena, tmp.dir, &.{ "lvs", "--xref=r.lvsdb", "--xref-net=LVS_INV_n4", "--xref-device=M0", "--xref-shapes=LVS_INV_n5", "--format=json" });
    try testing.expectEqual(0, json[0]);
    const v = try std.json.parseFromSliceLeaky(std.json.Value, arena, json[1], .{});
    const net = field(v, "nets").array.items[0];
    try testing.expectEqualStrings("Y", field(net, "schematic").string);
    try testing.expectEqualStrings("match", field(net, "status").string);
    const device = field(v, "devices").array.items[0];
    try testing.expectEqualStrings("mismatch", field(device, "status").string);
    try testing.expectEqual(4, field(device, "box").array.items.len);
    const gate = field(field(v, "shapes").array.items[0], "shapes").array.items;
    try testing.expectEqual(1, gate.len);
    try testing.expectEqualStrings("poly", field(gate[0], "layer").string);
    try testing.expectEqual(0, field(v, "missing").array.items.len);

    // A name the database does not hold: answered, and exit 1.
    const lost = try main.runIn(arena, tmp.dir, &.{ "lvs", "--xref", "r.lvsdb", "--xref-net", "nope" });
    try testing.expectEqual(1, lost[0]);
    try testing.expectEqualStrings("net nope: no layout net of that name\n", lost[1]);
    // An .l2n holds no pairs: it answers shapes and refuses the rest.
    const shapes = try main.runIn(arena, tmp.dir, &.{ "lvs", "--xref", "r.l2n", "--xref-shapes", "LVS_INV_n5" });
    try testing.expectEqual(0, shapes[0]);
    const pairs = try main.runIn(arena, tmp.dir, &.{ "lvs", "--xref", "r.l2n", "--xref-net", "LVS_INV_n5" });
    try testing.expectEqual(1, pairs[0]);
    try testing.expect(std.mem.startsWith(u8, pairs[2], "error: r.l2n is an .l2n"));
}

test "the --xref query takes only its own options, and a run takes none of them" {
    // Oracle: docs/src/reference/cli.md (Options: --xref): the query runs
    // nothing, so a run's option is refused, as is a query asking nothing
    // and an --xref-* question on a run's command line.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const cases = [_]struct { []const []const u8, []const u8 }{
        .{ &.{ "lvs", "--xref", "r.lvsdb", "--deck", "d" }, "error: the --xref query reads the database alone and takes only --xref-net, --xref-device, --xref-shapes and --format; --deck is about a run\n" },
        .{ &.{ "lvs", "--xref", "r.lvsdb" }, "error: --xref r.lvsdb: ask it something: --xref-net <net>, --xref-device <name> or --xref-shapes <net>\n" },
        .{ &.{ "lvs", "--xref", "r.lvsdb", "--xref-net", "a", "--format", "spef" }, "error: the --xref query writes --format text or json, not spef\n" },
        .{ &.{ "lvs", "t.gds", "--deck", "d", "--reference", "r.sp", "--xref-net", "a" }, "error: --xref-net belongs to the cross-reference query, which runs nothing: gpurify lvs --xref <file.lvsdb> --xref-net <net>\n" },
        .{ &.{ "drc", "t.gds", "--deck", "d", "--lvsdb", "r.lvsdb" }, "error: drc takes no --lvsdb\n" },
        .{ &.{ "lvs", "--xref", "absent.lvsdb", "--xref-net", "a" }, "error: absent.lvsdb: FileNotFound\n" },
    };
    for (cases) |c| {
        const ran = try main.runIn(arena, tmp.dir, c[0]);
        try testing.expectEqual(1, ran[0]);
        try testing.expectEqualStrings("", ran[1]);
        try testing.expectEqualStrings(c[1], ran[2]);
    }
    // Not a database: refused by name.
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "x.lvsdb", .data = "net(1\n" });
    const bad = try main.runIn(arena, tmp.dir, &.{ "lvs", "--xref", "x.lvsdb", "--xref-net", "a" });
    try testing.expectEqualStrings("error: x.lvsdb is not a KLayout .lvsdb or .l2n database as gpurify writes them\n", bad[2]);
}
