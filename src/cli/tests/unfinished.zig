//! A run that cannot finish: out of memory, out of disk, or its standard
//! output gone. Each exits 1, says why on stderr, and leaves nothing a
//! reader could take for a result: no part of a report on standard output,
//! and at each path it was to write, the file that was there before, a
//! whole one, or none.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const testgen = @import("testgen");
const gds = testgen.gds;
const paths = @import("paths");
const main = @import("../../main.zig");
const io = testing.io;

/// The files the `all` run below writes.
const written = [_][]const u8{ "m.lyrdb", "h.json", "r.json", "r.l2n", "r.lvsdb", "w.deck" };

/// Every check on one inverter whose reference has other sizes.
const all = [_][]const u8{ "all", "t.gds", "--deck", "t.deck", "--reference", "r.spice", "--threads", "1", "--rdb", "m.lyrdb", "--heatmap", "h.json", "--lvs-report", "r.json", "--l2n", "r.l2n", "--lvsdb", "r.lvsdb", "--write-waivers", "w.deck" };

// ---- private ----

fn copyFixture(arena: Allocator, dir: std.Io.Dir) !void {
    var root = try std.Io.Dir.cwd().openDir(io, paths.root, .{});
    defer root.close(io);
    const files = [_][2][]const u8{
        .{ "tests/fixtures/lvs/LVS_PARAM_MISMATCH.gds", "t.gds" },
        .{ "tests/fixtures/params.deck", "t.deck" },
        .{ "tests/fixtures/lvs_refs/LVS_PARAM_MISMATCH.spice", "r.spice" },
    };
    for (files) |f| try dir.writeFile(io, .{ .sub_path = f[1], .data = try root.readFileAlloc(io, f[0], arena, .unlimited) });
}

/// What `name` holds, null when it is not there.
fn read(arena: Allocator, dir: std.Io.Dir, name: []const u8) !?[]const u8 {
    return dir.readFileAlloc(io, name, arena, .unlimited) catch |e| switch (e) {
        error.FileNotFound => null,
        else => e,
    };
}

/// How many files `dir` holds.
fn count(dir: std.Io.Dir) !usize {
    var n: usize = 0;
    var it = dir.iterate();
    while (try it.next(io)) |_| n += 1;
    return n;
}

// ---- tests ----

test "a run out of memory exits 1, names its stage and leaves no part of a result" {
    // Oracle: contract (docs/src/reference/cli.md, "Exit codes"). The run
    // that has its memory is the reference: the same run with the k-th
    // allocation and every later one failing prints nothing and says at
    // which stage it stopped, or, when it can do without, prints the
    // reference's bytes; each file it was to write is not there or the
    // reference's. The stages come in the order they run, each seen; load
    // goes on after the layers, with the reference.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try copyFixture(arena, tmp.dir);
    var enough: testing.FailingAllocator = .init(testing.allocator, .{});
    const whole = try main.runWith(enough.allocator(), arena, tmp.dir, &all);
    try testing.expect(whole[1].len > 0);
    var want: [written.len][]const u8 = undefined;
    for (written, &want) |name, *w| w.* = (try read(arena, tmp.dir, name)).?;

    const stages = [_][]const u8{ "", ": load", ": layers", ": nets", ": DRC", ": ERC", ": LVS", ": PEX", ": report" };
    var seen: [stages.len]bool = @splat(false);
    var latest: usize = 0;
    // Every allocation of a run of few, else 500 spread over the run.
    const step = @max(1, enough.allocations / 500);
    var k: usize = 0;
    while (k < enough.allocations) : (k += step) {
        var round_state: std.heap.ArenaAllocator = .init(testing.allocator);
        defer round_state.deinit();
        const round = round_state.allocator();
        errdefer std.debug.print("allocation {d} of {d}\n", .{ k, enough.allocations });
        for (written) |name| tmp.dir.deleteFile(io, name) catch |e| if (e != error.FileNotFound) return e;
        var short: testing.FailingAllocator = .init(testing.allocator, .{ .fail_index = k });
        const got = try main.runWith(short.allocator(), round, tmp.dir, &all);
        try testing.expectEqual(1, got[0]);
        for (written, want) |name, w| if (try read(round, tmp.dir, name)) |bytes| try testing.expectEqualStrings(w, bytes);
        if (got[1].len != 0) {
            try testing.expectEqualStrings(whole[1], got[1]);
            continue;
        }
        const line = got[2][std.mem.indexOf(u8, got[2], "error: ") orelse return error.NothingSaid ..];
        const at = for (stages, 0..) |s, i| {
            if (std.mem.eql(u8, line, try std.fmt.allocPrint(round, "error: out of memory{s}\n", .{s}))) break i;
        } else {
            std.debug.print("{s}\n", .{got[2]});
            return error.OtherReason;
        };
        const order = if (at == 2) 1 else at;
        try testing.expect(order >= latest);
        latest = order;
        seen[at] = true;
    }
    for (stages[1..8], seen[1..8]) |s, was| testing.expect(was) catch |e| {
        std.debug.print("no run stopped at{s}\n", .{s});
        return e;
    };
}

test "a file the disk has no room for is not started: the one before stays" {
    // Oracle: the kernel. A limit of 8 bytes a file (RLIMIT_FSIZE) cuts
    // every write of more, as a full disk does: the run exits 1 naming the
    // file, the path still holds the bytes put there before it, and no
    // other file is left. Every option that writes a file is a row.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    try copyFixture(arena, tmp.dir);
    const plates = [_]gds.Structure{.{
        .name = "TOP",
        .rects = &.{ .{ 1, 0, .{ 0, 0, 20000, 1000 } }, .{ 2, 0, .{ 0, 0, 20000, 1000 } }, .{ 3, 0, .{ 0, -5000, 20000, 5000 } } },
        .texts = &.{ .{ 1, 0, 100, 500, "sig" }, .{ 2, 0, 100, 500, "gnd" } },
    }};
    var bytes: std.ArrayList(u8) = .empty;
    try gds.writeLibrary(arena, &plates, &bytes);
    try tmp.dir.writeFile(io, .{ .sub_path = "p.gds", .data = bytes.items });
    try tmp.dir.writeFile(io, .{ .sub_path = "p.deck", .data =
        \\grid 1nm
        \\layer met1 = gds(1, 0)
        \\layer met2 = gds(2, 0)
        \\layer die = gds(3, 0)
        \\layer fill1 = gds(4, 0)
        \\layer m1all = met1 or fill1
        \\connect conductors [met1, met2]
        \\connect label met1 names met1
        \\connect label met2 names met2
        \\pex met1 thickness 100nm height 1000nm sheet 0.1ohm dielectric 3.9 area_cap 30aF/um2 fringe_cap 40aF/um
        \\pex met2 thickness 100nm height 2000nm sheet 0.1ohm dielectric 3.9 area_cap 30aF/um2 fringe_cap 40aF/um
        \\extraction rcc coupling_halo 10
        \\corner wide bias met1 40nm
        \\rule pd.min density(m1all, die; window: 10um, step: 10um) >= 0.3
        \\fill fill1 for m1all size 1um space 1um keep 1um avoid [met1]
        \\
    });
    const lvs = [_][]const u8{ "lvs", "t.gds", "--deck", "t.deck", "--reference", "r.spice" };
    const drc = [_][]const u8{ "drc", "t.gds", "--deck", "t.deck" };
    const pex = [_][]const u8{ "pex", "p.gds", "--deck", "p.deck" };
    const loop = pex ++ [_][]const u8{ "--loop", "sig", "--return", "gnd" };
    const rows = [_]struct { []const []const u8, []const u8 }{
        .{ &(drc ++ .{ "--rdb", "f" }), "f" },
        .{ &(drc ++ .{ "--heatmap", "f" }), "f" },
        .{ &(drc ++ .{ "--dump-layers", "f" }), "f" },
        .{ &.{ "erc", "t.gds", "--deck", "t.deck", "--write-waivers", "f" }, "f" }, // a waiver keys a net
        .{ &(lvs ++ .{ "--lvs-report", "f" }), "f" },
        .{ &(lvs ++ .{ "--l2n", "f" }), "f" },
        .{ &(lvs ++ .{ "--lvsdb", "f" }), "f" },
        .{ &(pex ++ .{ "--format", "spef", "-o", "f" }), "f.wide" },
        .{ &(loop ++ .{ "--ladder", "f" }), "f" },
        .{ &(loop ++ .{ "--touchstone", "f" }), "f" },
        .{ &.{ "fill", "p.gds", "f", "--deck", "p.deck" }, "f" },
    };
    const posix = std.posix;
    var before: posix.Sigaction = undefined;
    posix.sigaction(.XFSZ, &.{ .handler = .{ .handler = posix.SIG.IGN }, .mask = posix.sigemptyset(), .flags = 0 }, &before);
    defer posix.sigaction(.XFSZ, &before, null);
    const room = try posix.getrlimit(.FSIZE);
    for (rows) |row| {
        errdefer std.debug.print("{s} {s}\n", .{ row[0][0], row[0][row[0].len - 2] });
        try tmp.dir.writeFile(io, .{ .sub_path = row[1], .data = "before\n" });
        const had = try count(tmp.dir);
        const got = got: {
            try posix.setrlimit(.FSIZE, .{ .cur = 8, .max = room.max });
            defer posix.setrlimit(.FSIZE, room) catch unreachable; // the limit it had
            break :got try main.runIn(arena, tmp.dir, row[0]);
        };
        try testing.expectEqual(1, got[0]);
        try testing.expect(std.mem.indexOf(u8, got[2], row[1]) != null and std.mem.indexOf(u8, got[2], "error: ") != null);
        try testing.expectEqualStrings("before\n", (try read(arena, tmp.dir, row[1])).?);
        try testing.expectEqual(had, try count(tmp.dir));
        // With room the same command writes the file.
        _ = try main.runIn(arena, tmp.dir, row[0]);
        try testing.expect((try read(arena, tmp.dir, row[1])).?.len > 8);
        try tmp.dir.deleteFile(io, row[1]);
    }
}

test "a report standard output cannot take whole fails the run and says so" {
    // Oracle: the kernel: every write to /dev/full fails for want of room.
    // `--version` runs nothing and would exit 0; its text fits the buffer,
    // so only the last flush fails. A buffer of 16 bytes fails inside the
    // report instead.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try copyFixture(arena, tmp.dir);
    var full = try std.Io.Dir.openFileAbsolute(io, "/dev/full", .{ .mode = .write_only });
    defer full.close(io);
    inline for (.{ 4096, 16, 16 }, .{ &.{"--version"}, &.{ "drc", "t.gds", "--deck", "t.deck" }, &.{ "pex", "t.gds", "--deck", "t.deck", "--format", "spef" } }) |size, argv| {
        var buffer: [size]u8 = undefined;
        var out = full.writer(io, &buffer);
        var err: std.Io.Writer.Allocating = .init(arena);
        try testing.expectEqual(1, main.runInto(testing.allocator, arena, tmp.dir, argv, &out.interface, &err.writer));
        try testing.expectEqualStrings("error: standard output cannot be written: the report is not whole\n", err.written());
    }
}

test "a netlist refused at its last net has no byte out and leaves the file there" {
    // Oracle: export/network.zig: no netlist can hold a name with a blank.
    // The wire of that name is the last net, so a writer has the header and
    // the first net behind it when it refuses. Named `b` instead, the same
    // run writes both.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "t.deck", .data =
        \\grid 1nm
        \\layer met1 = gds(1, 0)
        \\connect conductors [met1]
        \\connect label met1 names met1
        \\pex met1 thickness 100nm height 1000nm sheet 0.1ohm dielectric 3.9 area_cap 30aF/um2 fringe_cap 40aF/um
        \\extraction rcc coupling_halo 10
        \\corner wide bias met1 40nm
        \\
    });
    for ([_][]const u8{ "b", "b d" }) |last| {
        const wires = [_]gds.Structure{.{
            .name = "TOP",
            .rects = &.{ .{ 1, 0, .{ 0, 0, 1000, 200 } }, .{ 1, 0, .{ 0, 500, 1000, 700 } } },
            .texts = &.{ .{ 1, 0, 100, 100, "a" }, .{ 1, 0, 100, 600, last } },
        }};
        var bytes: std.ArrayList(u8) = .empty;
        try gds.writeLibrary(arena, &wires, &bytes);
        try tmp.dir.writeFile(io, .{ .sub_path = "t.gds", .data = bytes.items });
        for ([_][]const u8{ "spef", "dspf", "spice" }) |format| {
            errdefer std.debug.print("{s} {s}\n", .{ last, format });
            const plain = try main.runIn(arena, tmp.dir, &.{ "pex", "t.gds", "--deck", "t.deck", "--format", format });
            try testing.expectEqual(@intFromBool(last.len > 1), plain[0]);
            try testing.expectEqual(last.len == 1, plain[1].len > 0);
            try tmp.dir.writeFile(io, .{ .sub_path = "f.wide", .data = "before\n" });
            const had = try count(tmp.dir);
            const got = try main.runIn(arena, tmp.dir, &.{ "pex", "t.gds", "--deck", "t.deck", "--format", format, "-o", "f" });
            const file = (try read(arena, tmp.dir, "f.wide")).?;
            try testing.expectEqual(had, try count(tmp.dir));
            if (last.len == 1) {
                try testing.expectEqual(0, got[0]);
                try testing.expect(got[1].len > 0 and file.len > "before\n".len);
                continue;
            }
            try testing.expectEqual(1, got[0]);
            try testing.expectEqualStrings("", got[1]);
            try testing.expectEqualStrings("before\n", file);
            try testing.expect(std.mem.indexOf(u8, got[2], "error: ") != null);
        }
    }
}
