//! `gpurify serve` end to end (cli/serve/): each check's report against a
//! cold `gpurify drc` or `erc` run on a file holding the same layout, over
//! seeded edit sequences on every shipped deck; one and three threads
//! giving the same answers; a malformed request stream that never stops
//! or leaks the process; each refusal by its code; the net query.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const paths = @import("paths");
const testgen = @import("testgen");
const gds = testgen.gds;
const main = @import("../../main.zig");
const runIn = main.runIn;
const serve = @import("../serve/session.zig");
const Code = @import("../serve/request.zig").Code;
const version = @import("build_info").version;
const Rect = @typeInfo(@FieldType(gds.Structure, "rects")).pointer.child;

// ---- tests ----

test "serve: each check reports what a cold drc or erc run of the same layout does, on every shipped deck" {
    // Oracle: the cold run (`gpurify drc|erc t.gds --deck <d> --format
    // json`, and `drc --area` for a window) of a file the test writes
    // itself, with testgen's GDS writer, from its own list of rectangles
    // edited as the requests edit it (one removed, two appended, per
    // round): stdout byte for byte against each check answer's `report`,
    // and its exit code against `passed`. The serve session never writes
    // the file the cold run reads. Determinism: the whole answer stream
    // at --threads 1 and 3 is the same bytes.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    for (shipped) |deck| {
        var tmp = testing.tmpDir(.{});
        defer tmp.cleanup();
        var rng: testgen.Rng = .init(deck.seed);
        var rects: std.ArrayList(Rect) = .empty;
        for (0..24) |_| try rects.append(arena, rect(&rng, deck.layers));
        try write(arena, tmp.dir, rects.items);
        // The script, and per check the layout it sees and how it checks.
        var script: std.ArrayList(u8) = .empty;
        var checks: std.ArrayList(Expect) = .empty;
        try script.appendSlice(arena, "{\"id\":0,\"op\":\"load\",\"layout\":\"t.gds\"}\n");
        try checks.append(arena, .{ .rects = try arena.dupe(Rect, rects.items), .how = .drc });
        try script.appendSlice(arena, "{\"id\":1,\"op\":\"check\"}\n");
        for (0..4) |round| {
            // The first of equal rectangles: the one the edit removes.
            const pick = rects.items[rng.below(rects.items.len)];
            const first = for (rects.items, 0..) |r, i| (if (std.meta.eql(r, pick)) break i) else unreachable;
            const gone = rects.orderedRemove(first);
            const added = [_]Rect{ rect(&rng, deck.layers), rect(&rng, deck.layers) };
            try rects.appendSlice(arena, &added);
            try script.print(arena, "{{\"id\":\"e{d}\",\"op\":\"edit\",\"cell\":\"TOP\",\"remove\":[{s}],\"add\":[{s},{s}]}}\n", .{ round, try shapeJson(arena, gone), try shapeJson(arena, added[0]), try shapeJson(arena, added[1]) });
            const state = try arena.dupe(Rect, rects.items);
            try checks.append(arena, .{ .rects = state, .how = .drc });
            try script.appendSlice(arena, "{\"op\":\"check\",\"domain\":\"drc\"}\n");
            if (round == 1) {
                try checks.append(arena, .{ .rects = state, .how = .window });
                try script.appendSlice(arena, "{\"op\":\"check\",\"window\":[2000,2000,12000,12000]}\n");
            }
            if (round == 2) {
                try checks.append(arena, .{ .rects = state, .how = .erc });
                try script.appendSlice(arena, "{\"op\":\"check\",\"domain\":\"erc\"}\n");
            }
        }
        try script.appendSlice(arena, "{\"op\":\"shutdown\"}\n");
        const one = try session(arena, tmp.dir, &.{ "--deck", deck.name, "--threads", "1" }, script.items);
        const three = try session(arena, tmp.dir, &.{ "--deck", deck.name, "--threads", "3" }, script.items);
        try testing.expectEqualStrings(one, three);
        // Every answer, then each check's against its cold run.
        var k: usize = 0;
        var reused: u64 = 0;
        var lines = std.mem.splitScalar(u8, std.mem.trimEnd(u8, one, "\n"), '\n');
        while (lines.next()) |line| {
            try expectOk(line);
            if (std.mem.indexOf(u8, line, "\"report\":") == null) continue;
            const want = checks.items[k];
            k += 1;
            try write(arena, tmp.dir, want.rects);
            const cold = try runIn(arena, tmp.dir, switch (want.how) {
                .drc => &.{ "drc", "t.gds", "--deck", deck.name, "--format", "json" },
                .window => &.{ "drc", "t.gds", "--deck", deck.name, "--format", "json", "--area", "2,2,12,12" },
                .erc => &.{ "erc", "t.gds", "--deck", deck.name, "--format", "json" },
            });
            testing.expectEqualStrings(cold[1], reportOf(line)) catch |e| {
                std.debug.print("deck {s}, check {d} ({t})\n", .{ deck.name, k, want.how });
                return e;
            };
            const passed = std.mem.indexOf(u8, line, "\"passed\":true") != null;
            try testing.expectEqual(cold[0] == 0, passed);
            if (want.how == .drc) reused += numberAfter(line, "\"reused\":");
        }
        try testing.expectEqual(checks.items.len, k);
        // The region cache answered part of some check after an edit.
        try testing.expect(reused > 0);
    }
}

test "serve: edits to asap7's cells, saved, check as the saved file does cold" {
    // Oracle: the cold `drc` of the file `save` wrote after each edit,
    // byte for byte against the check after it; an edit that adds a shape
    // then one that removes it give back the loaded file's bytes (round
    // trip), whose cold run the last check must equal too.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    for ([_][]const u8{ "INVx1_ASAP7_75t_R", "AOI21x1_ASAP7_75t_R" }) |cell| {
        var tmp = testing.tmpDir(.{});
        defer tmp.cleanup();
        const fixture = try std.fmt.allocPrint(arena, "{s}/tests/fixtures/asap7/{s}.gds", .{ paths.root, cell });
        const original = try std.Io.Dir.cwd().readFileAlloc(testing.io, fixture, arena, .unlimited);
        try tmp.dir.writeFile(testing.io, .{ .sub_path = "t.gds", .data = original });
        // M1 and M2 (asap7.deck's gds(19, 0) and gds(20, 0)) on its 4000-per-um grid.
        const l_shape = "{\"layer\":\"M2\",\"points\":[[0,0],[2000,0],[2000,400],[400,400],[400,2000],[0,2000]]}";
        const box = "{\"layer\":[19,0],\"box\":[100,100,500,180]}";
        const script = try std.fmt.allocPrint(arena,
            \\{{"op":"load","layout":"t.gds"}}
            \\{{"op":"edit","cell":"{0s}","add":[{1s},{2s}]}}
            \\{{"op":"save","layout":"s1.gds"}}
            \\{{"op":"check"}}
            \\{{"op":"edit","cell":"{0s}","remove":[{1s}]}}
            \\{{"op":"save","layout":"s2.gds"}}
            \\{{"op":"check"}}
            \\{{"op":"edit","cell":"{0s}","remove":[{2s}]}}
            \\{{"op":"save","layout":"s3.gds"}}
            \\{{"op":"check"}}
            \\
        , .{ cell, l_shape, box });
        const out = try session(arena, tmp.dir, &.{ "--deck", "asap7" }, script);
        var lines = std.mem.splitScalar(u8, std.mem.trimEnd(u8, out, "\n"), '\n');
        var k: u8 = 0;
        while (lines.next()) |line| {
            try expectOk(line);
            if (std.mem.indexOf(u8, line, "\"report\":") == null) continue;
            k += 1;
            const saved = try tmp.dir.readFileAlloc(testing.io, try std.fmt.allocPrint(arena, "s{d}.gds", .{k}), arena, .unlimited);
            try tmp.dir.writeFile(testing.io, .{ .sub_path = "t.gds", .data = saved });
            const cold = try runIn(arena, tmp.dir, &.{ "drc", "t.gds", "--deck", "asap7", "--format", "json" });
            try testing.expectEqualStrings(cold[1], reportOf(line));
        }
        try testing.expectEqual(3, k);
        // Added then removed: the loaded bytes again.
        try testing.expectEqualSlices(u8, original, try tmp.dir.readFileAlloc(testing.io, "s3.gds", arena, .unlimited));
    }
}

test "serve: each refusal names its code, changes nothing, and the next request is answered" {
    // Oracle: spec example (docs/src/reference/serve.md, Codes): each
    // malformed or impossible request below answers the code the page
    // gives its case, in order, compared as a list of names; the check
    // after them reports what the cold run of the file as loaded does.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const rects = [_]Rect{ .{ 68, 20, .{ 0, 0, 1000, 1000 } }, .{ 68, 20, .{ 1100, 0, 1200, 1000 } } };
    try write(arena, tmp.dir, &rects);
    const cases = [_]struct { []const u8, ?Code }{
        .{ "{\"op\":", .E4801 },
        .{ "[1,2]", .E4802 },
        .{ "{\"id\":1}", .E4802 },
        .{ "{\"op\":\"frobnicate\"}", .E4802 },
        .{ "{\"op\":\"check\"}", .E4804 },
        .{ "{\"op\":\"results\"}", .E4810 },
        .{ "{\"op\":\"load\",\"layout\":7}", .E4803 },
        .{ "{\"op\":\"load\",\"layout\":\"missing.gds\"}", .E4805 },
        .{ "{\"op\":\"load\",\"layout\":\"t.gds\",\"extra\":1}", .E4803 },
        .{ "{\"op\":\"load\",\"layout\":\"t.gds\"}", null },
        .{ "{\"op\":\"check\",\"domain\":\"lvs\"}", .E4803 },
        .{ "{\"op\":\"check\",\"window\":[0,0,1]}", .E4803 },
        .{ "{\"op\":\"check\",\"domain\":\"erc\",\"window\":[0,0,5,5]}", .E4803 },
        .{ "{\"id\":[],\"op\":\"check\"}", .E4803 },
        .{ "{\"op\":\"edit\",\"cell\":\"TOP\",\"add\":[{\"layer\":[68,20],\"box\":[10,0,5,5]}]}", .E4803 },
        .{ "{\"op\":\"edit\",\"cell\":\"TOP\",\"add\":[{\"layer\":[68,20],\"points\":[[0,0],[5,5]]}]}", .E4803 },
        .{ "{\"op\":\"edit\",\"cell\":\"NOPE\",\"add\":[{\"layer\":[68,20],\"box\":[0,0,5,5]}]}", .E4806 },
        .{ "{\"op\":\"edit\",\"cell\":\"TOP\",\"remove\":[{\"layer\":[68,20],\"box\":[0,0,1000,1000]},{\"layer\":[68,20],\"box\":[1,1,2,2]}]}", .E4806 },
        .{ "{\"op\":\"edit\",\"cell\":\"TOP\",\"add\":[{\"layer\":\"nolayer\",\"box\":[0,0,5,5]}]}", .E4806 },
        .{ "{\"op\":\"edit\",\"cell\":\"TOP\",\"add\":[{\"layer\":[999,0],\"box\":[0,0,5,5]}]}", .E4806 },
        .{ "{\"op\":\"net\",\"layer\":\"nolayer\",\"at\":[0,0]}", .E4808 },
        .{ "{\"op\":\"save\",\"layout\":\"no/such/dir/x.gds\"}", .E4809 },
        .{ "", .E4801 }, // a line longer than serve reads, made below
        .{ "{\"op\":\"check\"}", null },
        .{ "{\"op\":\"results\"}", null },
    };
    var script: std.ArrayList(u8) = .empty;
    for (cases) |c| {
        if (c[0].len == 0) try script.appendNTimes(arena, 'x', serve.max_line + 1) else try script.appendSlice(arena, c[0]);
        try script.append(arena, '\n');
    }
    const out = try session(arena, tmp.dir, &.{ "--deck", "sky130" }, script.items);
    var lines = std.mem.splitScalar(u8, std.mem.trimEnd(u8, out, "\n"), '\n');
    _ = lines.next(); // ready
    var got: std.ArrayList([]const u8) = .empty;
    var want: std.ArrayList([]const u8) = .empty;
    var report: []const u8 = "";
    for (cases) |c| {
        const line = lines.next() orelse return error.TooFewAnswers;
        try want.append(arena, if (c[1]) |code| @tagName(code) else "ok");
        try got.append(arena, codeOf(line));
        if (std.mem.indexOf(u8, line, "\"report\":") != null) report = reportOf(line);
    }
    try testing.expectEqual(null, lines.next());
    for (want.items, got.items) |w, g| try testing.expectEqualStrings(w, g);
    // The failed remove left both squares: the file as written.
    const cold = try runIn(arena, tmp.dir, &.{ "drc", "t.gds", "--deck", "sky130", "--format", "json" });
    try testing.expectEqualStrings(cold[1], report);
}

test "serve: a malformed request stream never stops or leaks the process; every refusal is coded" {
    // Oracle: the protocol's law (module doc of cli/serve/session.zig):
    // one answer line per request line, each `"ok":true` or a refusal
    // carrying one of request.zig's code names; testing.allocator's leak
    // check over the whole session; a well-formed load and check after
    // the stream still answer. Lines: random bytes, valid requests with
    // bytes flipped, inserted or cut, and fields of the wrong type.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try write(arena, tmp.dir, &.{.{ 68, 20, .{ 0, 0, 1000, 1000 } }});
    const templates = [_][]const u8{
        "{\"id\":3,\"op\":\"load\",\"layout\":\"nofile.gds\"}",
        "{\"op\":\"edit\",\"cell\":\"TOP\",\"add\":[{\"layer\":[68,20],\"box\":[0,0,500,500]}],\"remove\":[]}",
        "{\"op\":\"edit\",\"cell\":\"TOP\",\"add\":[{\"layer\":\"met1\",\"points\":[[0,0],[9,0],[9,9]]}]}",
        "{\"op\":\"check\",\"domain\":\"drc\",\"window\":[0,0,100,100]}",
        "{\"id\":\"q\",\"op\":\"net\",\"layer\":[68,20],\"at\":[5,5]}",
        "{\"op\":\"results\"}",
    };
    var rng: testgen.Rng = .init(99);
    var script: std.ArrayList(u8) = .empty;
    var sent: usize = 0;
    for (0..600) |_| {
        var line: std.ArrayList(u8) = .empty;
        switch (rng.below(4)) {
            0 => for (0..rng.below(80)) |_| try line.append(arena, @intCast(rng.below(256))),
            else => {
                try line.appendSlice(arena, templates[rng.below(templates.len)]);
                for (0..1 + rng.below(4)) |_| {
                    if (line.items.len == 0) break;
                    const at = rng.below(line.items.len);
                    switch (rng.below(3)) {
                        0 => line.items[at] = @intCast(rng.below(256)),
                        1 => try line.insert(arena, at, "{}[]\":,0-e\\"[rng.below(11)]),
                        else => line.shrinkRetainingCapacity(at),
                    }
                }
            },
        }
        // A newline ends a request: none inside one.
        for (line.items) |*b| if (b.* == '\n') {
            b.* = ' ';
        };
        if (std.mem.trim(u8, line.items, " \t\r").len == 0) continue;
        try script.appendSlice(arena, line.items);
        try script.append(arena, '\n');
        sent += 1;
    }
    try script.appendSlice(arena, "{\"id\":\"end\",\"op\":\"load\",\"layout\":\"t.gds\"}\n{\"id\":\"last\",\"op\":\"check\"}\n");
    const out = try session(arena, tmp.dir, &.{ "--deck", "sky130", "--threads", "1" }, script.items);
    var lines = std.mem.splitScalar(u8, std.mem.trimEnd(u8, out, "\n"), '\n');
    _ = lines.next(); // ready
    var answered: usize = 0;
    var last: []const u8 = "";
    while (lines.next()) |line| : (answered += 1) {
        const code = codeOf(line);
        if (!std.mem.eql(u8, code, "ok")) try testing.expect(std.meta.stringToEnum(Code, code) != null);
        last = line;
    }
    try testing.expectEqual(sent + 2, answered);
    try testing.expectStringStartsWith(last, "{\"id\":\"last\",\"ok\":true,\"op\":\"check\"");
}

test "serve: the net under a point is the traced net, with its label's name" {
    // Oracle: hand-worked: two sky130 met1 rectangles that abut (one net,
    // labelled VDD on met1_label), and a third apart (its own net): the
    // query inside either of the first two gives 2 shapes in the box
    // (0, 0)-(2000, 1000) named VDD; one off every shape finds none.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var bytes: std.ArrayList(u8) = .empty;
    try gds.writeLibrary(arena, &.{.{
        .name = "TOP",
        .rects = &.{ .{ 68, 20, .{ 0, 0, 1000, 1000 } }, .{ 68, 20, .{ 1000, 0, 2000, 500 } }, .{ 68, 20, .{ 5000, 5000, 6000, 6000 } } },
        .texts = &.{.{ 68, 5, 500, 500, "VDD" }},
    }}, &bytes);
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "t.gds", .data = bytes.items });
    const script =
        \\{"op":"load","layout":"t.gds"}
        \\{"op":"net","layer":"met1","at":[1500,250]}
        \\{"op":"net","layer":[68,20],"at":[5500,5500]}
        \\{"op":"net","layer":"met1","at":[3000,3000]}
        \\
    ;
    const out = try session(arena, tmp.dir, &.{ "--deck", "sky130" }, script);
    var lines = std.mem.splitScalar(u8, out, '\n');
    _ = lines.next();
    _ = lines.next();
    try testing.expectEqualStrings("{\"ok\":true,\"op\":\"net\",\"found\":true,\"net\":0,\"names\":[\"VDD\"],\"shapes\":2,\"box\":[0,0,2000,1000]}", lines.next().?);
    try testing.expectEqualStrings("{\"ok\":true,\"op\":\"net\",\"found\":true,\"net\":1,\"names\":[],\"shapes\":1,\"box\":[5000,5000,6000,6000]}", lines.next().?);
    try testing.expectEqualStrings("{\"ok\":true,\"op\":\"net\",\"found\":false}", lines.next().?);
}

test "serve: a window with unequal x and y bounds reports what drc --area of that window does" {
    // Oracle: the cold run `gpurify drc t.gds --deck sky130 --format json
    // --area 0,3,2,9` (um; sky130 layouts here are 1000 dbu per um) of the
    // same file, byte for byte, and its exit code against `passed`. Three
    // 100 nm met1 bars, each a width finding: one inside the window, one
    // inside its transpose [3000,0,9000,2000] only, one outside both, so a
    // window read with x and y swapped keeps different findings.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try write(arena, tmp.dir, &.{
        .{ 68, 20, .{ 500, 5000, 600, 6000 } },
        .{ 68, 20, .{ 5000, 500, 6000, 600 } },
        .{ 68, 20, .{ 12000, 12000, 12100, 13000 } },
    });
    const out = try session(arena, tmp.dir, &.{ "--deck", "sky130" },
        \\{"op":"load","layout":"t.gds"}
        \\{"op":"check","window":[0,3000,2000,9000]}
        \\
    );
    var lines = std.mem.splitScalar(u8, out, '\n');
    _ = lines.next();
    _ = lines.next();
    const line = lines.next().?;
    try expectOk(line);
    const cold = try runIn(arena, tmp.dir, &.{ "drc", "t.gds", "--deck", "sky130", "--format", "json", "--area", "0,3,2,9" });
    try testing.expectEqualStrings(cold[1], reportOf(line));
    try testing.expectEqual(cold[0] == 0, std.mem.indexOf(u8, line, "\"passed\":true") != null);
}

test "serve: a point in an L-shaped net's bounding box but off its shape is not on that net" {
    // Oracle: hand-worked: a met1 L (labelled A) whose notch holds a met1
    // square (labelled B), 500 nm from the L. A point in the square is on
    // B, alone; a point in the notch beside the square is on no shape,
    // though it lies inside the L's bounding box.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var bytes: std.ArrayList(u8) = .empty;
    try gds.writeLibrary(arena, &.{.{
        .name = "TOP",
        .polys = &.{
            .{ 68, 20, &.{ .{ 0, 0 }, .{ 2000, 0 }, .{ 2000, 500 }, .{ 500, 500 }, .{ 500, 2000 }, .{ 0, 2000 } } },
            .{ 68, 20, &.{ .{ 1000, 1000 }, .{ 1500, 1000 }, .{ 1500, 1500 }, .{ 1000, 1500 } } },
        },
        .texts = &.{ .{ 68, 5, 250, 250, "A" }, .{ 68, 5, 1250, 1250, "B" } },
    }}, &bytes);
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "t.gds", .data = bytes.items });
    const out = try session(arena, tmp.dir, &.{ "--deck", "sky130" },
        \\{"op":"load","layout":"t.gds"}
        \\{"op":"net","layer":"met1","at":[1200,1200]}
        \\{"op":"net","layer":"met1","at":[1700,1700]}
        \\{"op":"net","layer":"met1","at":[250,1800]}
        \\
    );
    var lines = std.mem.splitScalar(u8, out, '\n');
    _ = lines.next();
    _ = lines.next();
    try testing.expectEqualStrings("{\"ok\":true,\"op\":\"net\",\"found\":true,\"net\":1,\"names\":[\"B\"],\"shapes\":1,\"box\":[1000,1000,1500,1500]}", lines.next().?);
    try testing.expectEqualStrings("{\"ok\":true,\"op\":\"net\",\"found\":false}", lines.next().?);
    try testing.expectEqualStrings("{\"ok\":true,\"op\":\"net\",\"found\":true,\"net\":0,\"names\":[\"A\"],\"shapes\":1,\"box\":[0,0,2000,2000]}", lines.next().?);
}

/// Each shipped deck, the drawn layers the edits draw on (a metal, its
/// via, the metal above) and a seed.
const Shipped = struct { name: []const u8, layers: [3][2]u16, seed: u64 };

const shipped = [_]Shipped{
    .{ .name = "sky130", .layers = .{ .{ 68, 20 }, .{ 68, 44 }, .{ 69, 20 } }, .seed = 1 },
    .{ .name = "gf180mcu", .layers = .{ .{ 34, 0 }, .{ 35, 0 }, .{ 36, 0 } }, .seed = 2 },
    .{ .name = "ihp_sg13g2", .layers = .{ .{ 8, 0 }, .{ 19, 0 }, .{ 10, 0 } }, .seed = 3 },
    .{ .name = "asap7", .layers = .{ .{ 19, 0 }, .{ 21, 0 }, .{ 20, 0 } }, .seed = 4 },
};

/// A check the cold run repeats: the layout it saw and how it checked.
const Expect = struct { rects: []const Rect, how: enum { drc, window, erc } };

test "serve: a device named by a text in its own cell checks as a cold drc does, before and after an edit" {
    // Oracle: the cold `drc` of the same file, then of the file `save`
    // wrote after the edit, byte for byte. `D` holds its marker and the
    // text `DEV`; TOP places it twice, one turned, beside a bare marker:
    // two findings, then three with a marker added over TOP's own `DEV`.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var bytes: std.ArrayList(u8) = .empty;
    try gds.writeLibrary(arena, &.{
        .{ .name = "D", .rects = &.{.{ 1, 0, .{ 0, 0, 100, 100 } }}, .texts = &.{.{ 9, 0, 50, 50, "DEV" }} },
        .{ .name = "TOP", .rects = &.{.{ 1, 0, .{ 5000, 0, 5100, 100 } }}, .refs = &.{ .{ .cell = "D", .at = .{ 0, 0 } }, .{ .cell = "D", .at = .{ 1000, 0 }, .quarter_turns = 1 } }, .texts = &.{.{ 9, 0, 8050, 50, "DEV" }} },
    }, &bytes);
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "t.gds", .data = bytes.items });
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "t.deck", .data = "grid 1nm\nlayer m = gds(1, 0)\nlayer t = gds(9, 0)\nlayer dev = m.with_text(t, \"DEV\")\nrule dev.found forbidden(dev)\n" });

    const out = try session(arena, tmp.dir, &.{ "--deck", "t.deck" },
        \\{"op":"load","layout":"t.gds"}
        \\{"op":"check"}
        \\{"op":"edit","cell":"TOP","add":[{"layer":[1,0],"box":[8000,0,8100,100]}]}
        \\{"op":"save","layout":"s.gds"}
        \\{"op":"check"}
        \\
    );
    var lines = std.mem.splitScalar(u8, std.mem.trimEnd(u8, out, "\n"), '\n');
    var k: u32 = 0;
    while (lines.next()) |line| {
        try expectOk(line);
        if (std.mem.indexOf(u8, line, "\"report\":") == null) continue;
        if (k == 1) try tmp.dir.writeFile(testing.io, .{ .sub_path = "t.gds", .data = try tmp.dir.readFileAlloc(testing.io, "s.gds", arena, .unlimited) });
        const want = try runIn(arena, tmp.dir, &.{ "drc", "t.gds", "--deck", "t.deck", "--format", "json" });
        try testing.expectEqualStrings(want[1], reportOf(line));
        k += 1;
        try testing.expectEqual(k + 1, std.mem.count(u8, reportOf(line), "\"rule\":\"dev.found\",\"layer\""));
    }
    try testing.expectEqual(2, k);
}

/// A rectangle on one of `layers`: a via square, or a metal bar, on a
/// 10 nm grid within 14 um.
fn rect(rng: *testgen.Rng, layers: [3][2]u16) Rect {
    const k = rng.below(3);
    const x: i32 = @intCast(rng.range(0, 1200) * 10);
    const y: i32 = @intCast(rng.range(0, 1200) * 10);
    const w: i32 = if (k == 1) 200 else @intCast(rng.range(10, 200) * 10);
    const h: i32 = if (k == 1) 200 else @intCast(rng.range(10, 60) * 10);
    return .{ layers[k][0], layers[k][1], .{ x, y, x + w, y + h } };
}

fn write(arena: Allocator, dir: std.Io.Dir, rects: []const Rect) !void {
    var bytes: std.ArrayList(u8) = .empty;
    try gds.writeLibrary(arena, &.{.{ .name = "TOP", .rects = rects }}, &bytes);
    try dir.writeFile(testing.io, .{ .sub_path = "t.gds", .data = bytes.items });
}

/// A rectangle as a request's shape.
fn shapeJson(arena: Allocator, r: Rect) ![]const u8 {
    const layer, const datatype, const b = r;
    return std.fmt.allocPrint(arena, "{{\"layer\":[{d},{d}],\"box\":[{d},{d},{d},{d}]}}", .{ layer, datatype, b[0], b[1], b[2], b[3] });
}

/// Runs a session over `script`; its answers. Exit 0 expected.
fn session(arena: Allocator, dir: std.Io.Dir, argv: []const []const u8, script: []const u8) ![]const u8 {
    var in: std.Io.Reader = .fixed(script);
    var out: Writer.Allocating = .init(arena);
    var err: Writer.Allocating = .init(arena);
    const code = try serve.run(testing.allocator, testing.io, dir, argv, &in, &out.writer, &err.writer, version);
    testing.expectEqual(0, code) catch |e| {
        std.debug.print("serve stderr: {s}\n", .{err.written()});
        return e;
    };
    return out.written();
}

/// A check answer's report: what follows `"report":`, less the closing brace.
fn reportOf(line: []const u8) []const u8 {
    const at = std.mem.indexOf(u8, line, ",\"report\":").? + ",\"report\":".len;
    return line[at .. line.len - 1];
}

/// "ok", or the code a refusal names.
fn codeOf(line: []const u8) []const u8 {
    if (std.mem.indexOf(u8, line, "\"ok\":true") != null) return "ok";
    const at = (std.mem.indexOf(u8, line, "\"code\":\"") orelse return "no code") + "\"code\":\"".len;
    return line[at .. at + 5];
}

fn expectOk(line: []const u8) !void {
    testing.expect(std.mem.indexOf(u8, line, "\"ok\":true") != null) catch |e| {
        std.debug.print("answer: {s}\n", .{line[0..@min(line.len, 400)]});
        return e;
    };
}

fn numberAfter(line: []const u8, key: []const u8) u64 {
    const at = std.mem.indexOf(u8, line, key).? + key.len;
    var end = at;
    while (end < line.len and std.ascii.isDigit(line[end])) end += 1;
    return std.fmt.parseInt(u64, line[at..end], 10) catch unreachable;
}
