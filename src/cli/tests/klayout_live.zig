//! The KLayout macro (tools/klayout/gpurify_live.py, catalog FLOW-005)
//! driven headless against the built binary's `serve`: edits made in
//! KLayout reach serve as edit requests, and the last check answers what
//! a cold `gpurify drc` of the file KLayout writes answers. Runs only
//! with -Dcomparison-tests=true; a missing `klayout` fails.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const paths = @import("paths");
const bin = @import("bin");

const io = testing.io;

/// Loads the macro as a module, checks the fixture, adds a thin M1 box
/// and an M2 L-shape, checks, removes the box and a LISD shape, checks,
/// then writes KLayout's layout, the last report and the markers.
const driver =
    \\import importlib.util, json
    \\import pya
    \\spec = importlib.util.spec_from_file_location("gpurify_live", macro)
    \\m = importlib.util.module_from_spec(spec)
    \\spec.loader.exec_module(m)
    \\ly = pya.Layout()
    \\ly.read(layout)
    \\serve = m.Serve(gpurify, deck)
    \\live = m.Live(ly, serve, work + "/live.gds")
    \\live.check()
    \\top = ly.top_cell()
    \\m1 = top.shapes(ly.layer(19, 0))
    \\thin = m1.insert(pya.Box(0, 0, 18, 400))
    \\l_shape = [pya.Point(0, 0), pya.Point(0, 300), pya.Point(60, 300), pya.Point(60, 100), pya.Point(200, 100), pya.Point(200, 0)]
    \\top.shapes(ly.layer(20, 0)).insert(pya.Polygon(l_shape))
    \\_, first = live.check()
    \\m1.erase(thin)
    \\lisd = top.shapes(ly.layer(17, 0))
    \\lisd.erase(next(s for s in lisd.each() if s.is_box() or s.is_polygon()))
    \\live.sync()
    \\answer = serve.ask("check", domain="drc")
    \\open(work + "/check.line", "w").write(serve.last)
    \\findings = serve.ask("results")["findings"]
    \\ly.write(work + "/klayout.gds")
    \\rdb = pya.ReportDatabase("GPurify")
    \\m.mark(rdb, findings, ly.dbu, top.name)
    \\rdb.save(work + "/live.lyrdb")
    \\back = pya.ReportDatabase("")
    \\back.load(work + "/live.lyrdb")
    \\serve.close()
    \\print(json.dumps({"syncs": live.syncs, "first": len(first), "findings": len(findings), "markers": back.num_items(), "reused": answer["reused"]}))
    \\
;

// ---- tests ----

test "the KLayout macro's edits leave serve where a cold run of KLayout's file is" {
    // Oracle: a cold `gpurify drc` of the layout KLayout itself writes
    // after the edits, report for report (the layout path and the shape
    // numbers aside: KLayout writes its own file, in its own element
    // order); the syncs were one load and two edits, not reloads; the
    // thin box's findings came and went; the marker database KLayout
    // reads back holds one item per finding.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const work = try tmp.dir.realPathFileAlloc(io, ".", arena);
    try tmp.dir.writeFile(io, .{ .sub_path = "drive.py", .data = driver });
    const ran = try std.process.run(arena, io, .{ .argv = &.{
        "klayout",
        "-b",
        "-rd",
        try std.fmt.allocPrint(arena, "macro={s}/tools/klayout/gpurify_live.py", .{paths.root}),
        "-rd",
        try std.fmt.allocPrint(arena, "gpurify={s}", .{try exe(arena)}),
        "-rd",
        "deck=asap7",
        "-rd",
        try std.fmt.allocPrint(arena, "layout={s}/tests/fixtures/asap7/INVx1_ASAP7_75t_R.gds", .{paths.root}),
        "-rd",
        try std.fmt.allocPrint(arena, "work={s}", .{work}),
        "-r",
        "drive.py",
    }, .cwd = .{ .dir = tmp.dir } });
    try expectExited(ran);
    const summary = try std.json.parseFromSliceLeaky(std.json.Value, arena, std.mem.trim(u8, ran.stdout, "\n"), .{});
    const o = summary.object;
    const syncs = o.get("syncs").?.array.items;
    try testing.expectEqual(3, syncs.len);
    for (syncs, [_][]const u8{ "load", "edit", "edit" }) |s, want| try testing.expectEqualStrings(want, s.string);
    try testing.expect(o.get("first").?.integer > o.get("findings").?.integer);
    try testing.expectEqual(o.get("findings").?.integer, o.get("markers").?.integer);
    try testing.expect(o.get("reused").?.integer > 0);

    const line = try tmp.dir.readFileAlloc(io, "check.line", arena, .limited(64 << 20));
    const at = (std.mem.indexOf(u8, line, ",\"report\":") orelse return error.TestNoReport) + ",\"report\":".len;
    const whole = std.mem.trimEnd(u8, line, "\n");
    const served = whole[at .. whole.len - 1];
    const cold = try std.process.run(arena, io, .{ .argv = &.{ try exe(arena), "drc", "klayout.gds", "--deck", "asap7", "--format", "json" }, .cwd = .{ .dir = tmp.dir } });
    try testing.expectEqualStrings(try normalised(arena, cold.stdout), try normalised(arena, served));
}

test "the KLayout macro in batch mode finds what a cold run finds" {
    // Oracle: the cold run of the same fixture: INVx1 passes, so the
    // macro's batch mode reports no findings.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const ran = try std.process.run(arena, io, .{ .argv = &.{
        "klayout",
        "-b",
        "-rd",
        try std.fmt.allocPrint(arena, "gpurify={s}", .{try exe(arena)}),
        "-rd",
        "deck=asap7",
        "-rd",
        try std.fmt.allocPrint(arena, "layout={s}/tests/fixtures/asap7/INVx1_ASAP7_75t_R.gds", .{paths.root}),
        "-rd",
        "out=b.lyrdb",
        "-r",
        try std.fmt.allocPrint(arena, "{s}/tools/klayout/gpurify_live.py", .{paths.root}),
    }, .cwd = .{ .dir = tmp.dir } });
    try expectExited(ran);
    try testing.expectEqualStrings("{\"findings\": 0, \"out\": \"b.lyrdb\"}\n", ran.stdout);
    _ = try tmp.dir.statFile(io, "b.lyrdb", .{});
}

fn expectExited(ran: std.process.RunResult) !void {
    if (ran.term != .exited or ran.term.exited != 0) {
        std.debug.print("klayout:\n{s}\n{s}\n", .{ ran.stdout, ran.stderr });
        return error.TestKLayoutFailed;
    }
}

/// A JSON report with its layout path and every violation's shape
/// numbers taken out, written again.
fn normalised(arena: Allocator, report: []const u8) ![]const u8 {
    var v = try std.json.parseFromSliceLeaky(std.json.Value, arena, report, .{});
    _ = v.object.getPtr("header").?.object.orderedRemove("layout_path");
    for (v.object.get("violations").?.array.items) |*violation| _ = violation.object.orderedRemove("shapes");
    return std.json.Stringify.valueAlloc(arena, v, .{});
}

/// The built binary's absolute path: KLayout runs in the test's own
/// directory, and the build names the binary from its root.
fn exe(arena: Allocator) ![]const u8 {
    return std.Io.Dir.cwd().realPathFileAlloc(io, bin.gpurify, arena);
}
