//! A flat DRC in groups of rules inside the load (src/gpurify/rule_groups.zig).
//! The oracle throughout is the run in one group: metamorphic, the report's
//! bytes, text and JSON, must not know how many groups there were, where
//! they were cut or how many threads ran them. On committed cells and
//! random layouts of the shipped decks, on random decks cut at every place,
//! with refused rules and layers, waivers by net and device, and memory
//! that runs out in any group.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const Alignment = std.mem.Alignment;
const paths = @import("paths");
const geom = @import("geom");
const check = @import("check");
const ingest = @import("ingest");
const gpurify = @import("gpurify");
const testgen = @import("testgen");
const Plan = gpurify.rule_groups.Plan;
const gpa = testing.allocator;
const io = testing.io;

/// What every random deck states before its own layers and rules: a device
/// marker that is a derived layer, nets with names, and a derived layer no
/// layout with a slanted edge can compute.
const head =
    \\grid 1nm
    \\layer a = gds(1, 0)
    \\layer b = gds(2, 0)
    \\layer c = gds(3, 0)
    \\layer slant = gds(4, 0)
    \\layer a_text = gds(5, 0)
    \\connect conductors [a, b]
    \\connect touch_within_layer
    \\connect via c [a, b]
    \\connect label a_text names a
    \\layer mark = b and c
    \\layer refused = slant.edges().extended(begin: 0nm, end: 0nm, out: 9nm, in: 0nm)
    \\device resistor mark model "res" terminals [a, b]
    \\
;

/// Rules every random deck has, first and last: findings a waiver keys by
/// device and by net, on a marker and a conductor; the kinds that read
/// nets; layers refused in more than one place; an ERC rule.
const first_rules =
    \\rule mark.w width(mark) >= 90nm
    \\rule mark.a area(mark) >= 9000nm2
    \\rule a.w width(a) >= 90nm
    \\waive mark.w device "R*"
    \\waive mark.a device "R9999"
    \\waive a.w net "N1"
    \\waive a.sn net "N2"
    \\rule no.1 width(refused) >= 90nm
    \\rule a.sn space(a; nets: same) >= 60nm
    \\
;
const last_rules =
    \\rule no.2 space(refused, a) >= 90nm
    \\rule a.dn space(a, b; nets: different) >= 60nm
    \\rule b.dn space(b; nets: different) >= 60nm
    \\rule fg floating_gate(; labels_are_ports: true)
    \\rule m.a measure(figures(a), require: area >= 9000nm2)
    \\
;

/// How one run goes besides its plan.
const Way = struct { checks: gpurify.Checks = .{ .drc = true }, threads: u16 = 1, markers: bool = false };

const all_layout: gpurify.Checks = .{ .drc = true, .erc = true, .lvs = true };

/// A shape a finding names: its id, the layer that id is on and its number
/// there, and whether the finding's rule ran in the load.
const Named = struct { id: u32, layer: u32, number: u32, early: bool };

/// A run's text and JSON reports, how many rules ran in the load, and the
/// shapes its findings name, two a finding, in the report's order.
const Ran = struct { text: []const u8, json: []const u8, early: usize, named: []const Named };

/// An allocator that fails past `limit` live bytes, as a run does under a
/// memory limit, and once at allocation `fails`, as one that finds memory
/// again does.
const Limited = struct {
    limit: usize = std.math.maxInt(usize),
    fails: usize = std.math.maxInt(usize),
    asked: usize = 0,
    live: usize = 0,
    peak: usize = 0,

    fn allocator(l: *Limited) Allocator {
        return .{ .ptr = l, .vtable = &.{ .alloc = alloc, .resize = resize, .remap = remap, .free = free } };
    }

    fn takes(l: *Limited, old: usize, new: usize) bool {
        const live = l.live - old + new;
        if (new > old and live > l.limit) return false;
        l.live = live;
        l.peak = @max(l.peak, live);
        return true;
    }

    fn alloc(ctx: *anyopaque, len: usize, alignment: Alignment, ret: usize) ?[*]u8 {
        const l: *Limited = @ptrCast(@alignCast(ctx));
        defer l.asked += 1;
        if (l.asked == l.fails or !l.takes(0, len)) return null;
        return gpa.rawAlloc(len, alignment, ret);
    }

    fn resize(ctx: *anyopaque, memory: []u8, alignment: Alignment, new_len: usize, ret: usize) bool {
        const l: *Limited = @ptrCast(@alignCast(ctx));
        if (new_len > memory.len or !gpa.rawResize(memory, alignment, new_len, ret)) return false;
        return l.takes(memory.len, new_len);
    }

    fn remap(_: *anyopaque, _: []u8, _: Alignment, _: usize, _: usize) ?[*]u8 {
        return null;
    }

    fn free(ctx: *anyopaque, memory: []u8, alignment: Alignment, ret: usize) void {
        const l: *Limited = @ptrCast(@alignCast(ctx));
        l.live -= memory.len;
        gpa.rawFree(memory, alignment, ret);
    }
};

/// What a run ended with under a limit: its report, or its error and the
/// stage it was in.
const End = union(enum) { ran: Ran, failed: struct { anyerror, ?gpurify.RunStage } };

// ---- private ----

fn optionsOf(way: Way, plan: Plan) gpurify.RunOptions {
    const device: geom.Device = .{ .backend = .cpu, .min_work = .never, .threads = way.threads };
    return .{ .checks = way.checks, .device = device, .markers = way.markers, .groups = plan };
}

fn reportOf(a: Allocator, r: *const gpurify.Run) !Ran {
    const o = &r.outputs;
    const layers = &r.loaded.deck.deck.layers;
    var text: std.Io.Writer.Allocating = .init(a);
    const w = &text.writer;
    try gpurify.@"export".text.writeRuns(w, &r.loaded.strings, o.runs.items, o.refusals.items, o.spared.items);
    try gpurify.@"export".text.writeViolations(w, &r.loaded.strings, layers, r.loaded.grid, &o.violations, &o.waived);
    try gpurify.@"export".text.writeSummary(w, r.summary);
    try gpurify.@"export".stale.writeText(w, o.stale_waivers.items);
    // Every finding's marker, which the reports leave out.
    for (0..o.violations.len()) |row| if (o.violations.markerOf(@intCast(row))) |m| try w.print("{any}\n", .{m});
    // The waiver file, whose lines name nets and devices by the shapes.
    var keys: gpurify.waiver_keys.Keys = .{ .loaded = &r.loaded, .extracted = &r.extracted };
    const left = try gpurify.waiver_keys.writeLines(w, a, &keys, &o.violations);
    try w.print("{d} without a name, {d} of no rule line\n", .{ left.unnamed, left.unruled });
    for (left.rules) |rule| try w.print("no rule line: {s}\n", .{rule});
    const header: gpurify.@"export".Header = .{ .tool_version = "test", .deck_path = "deck", .layout_path = "layout" };
    var json: std.Io.Writer.Allocating = .init(a);
    try gpurify.@"export".json.writeReport(&json.writer, &header, &r.loaded.strings, layers, r.loaded.grid, &o.violations, &o.waived, o.runs.items, o.run_domain.items, o.refusals.items, r.summary);
    return .{ .text = text.written(), .json = json.written(), .early = if (r.loaded.early) |e| e.rules.len else 0, .named = try namedOf(a, r) };
}

fn namedOf(a: Allocator, r: *const gpurify.Run) ![]const Named {
    var out: std.ArrayList(Named) = .empty;
    const starts = r.loaded.store.layer_start.items;
    for ([_]*const check.report.Violations{ &r.outputs.violations, &r.outputs.waived }) |v| for (v.rule.items, v.shape_a.items, v.shape_b.items) |rule, x, y| for ([_]geom.PolyId{ x, y }) |shape| {
        const id = @backingInt(shape);
        var named: Named = .{ .id = id, .layer = 0, .number = 0, .early = if (r.loaded.early) |*e| e.has(rule) else false };
        if (shape == check.report.no_shape) {
            named.layer = std.math.maxInt(u32);
        } else if (id < starts[starts.len - 1]) {
            while (starts[named.layer + 1] <= id) named.layer += 1;
            named.number = id - starts[named.layer];
        } else {
            const e = &r.loaded.early.?;
            var k = e.first.len - 1;
            while (e.first[k] > id) k -= 1;
            named.layer = @backingInt(e.layer[k]);
            named.number = id - e.first[k];
        }
        try out.append(a, named);
    };
    return out.items;
}

fn runOf(a: Allocator, dir: std.Io.Dir, inputs: gpurify.Inputs, way: Way, plan: Plan) !Ran {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var diag: gpurify.RunDiagnostic = .{};
    const r = try gpurify.run(gpa, arena.allocator(), io, dir, inputs, optionsOf(way, plan), &gpurify.pdks.decks, &diag);
    return reportOf(a, &r);
}

fn expectSame(want: Ran, got: Ran, plan: Plan, way: Way) !void {
    errdefer std.debug.print("{any} under {any}\n", .{ plan, way });
    try testing.expectEqualStrings(want.text, got.text);
    try testing.expectEqualStrings(want.json, got.json);
}

/// Holds 2 to 4 groups, on 1 and on 4 threads, to one group's report.
/// Returns how many rules ran in the load, over every run.
fn expectEveryCount(a: Allocator, dir: std.Io.Dir, inputs: gpurify.Inputs, checks: gpurify.Checks) !usize {
    const want = try runOf(a, dir, inputs, .{ .checks = checks, .markers = true }, .{ .count = 1 });
    try testing.expectEqual(0, want.early);
    var early: usize = 0;
    for ([_]u16{ 1, 4 }) |threads| for (1..5) |count| {
        const plan: Plan = .{ .count = @intCast(count) };
        const way: Way = .{ .checks = checks, .threads = threads, .markers = true };
        const got = try runOf(a, dir, inputs, way, plan);
        try expectSame(want, got, plan, way);
        try testing.expectEqual(count == 1, got.early == 0);
        early += got.early;
    };
    return early;
}

/// `per_layer` seeded rectangles on each drawn layer of the shipped deck
/// `text`, 20 nm to 2 um a side in a 12 um square.
fn randomLayout(a: Allocator, text: []const u8, seed: u64, per_layer: u32) ![]const u8 {
    var strings: geom.StrTable = .empty;
    var diag: ingest.deck.Diag = .{};
    const d = try ingest.deck.parseDeck(a, a, text, try .init(1000), &strings, &diag);
    var rng: testgen.Rng = .init(seed);
    var rects: std.ArrayList(struct { u16, u16, [4]i32 }) = .empty;
    for (0..d.layers.derived_start) |l| {
        const stream = d.layers.streamOf(@fromBackingInt(@as(u16, @intCast(l))));
        for (0..per_layer) |_| {
            const x: i32 = @intCast(rng.below(12_000));
            const y: i32 = @intCast(rng.below(12_000));
            const w: i32 = @intCast(20 + rng.below(1_980));
            const h: i32 = @intCast(20 + rng.below(1_980));
            try rects.append(a, .{ stream[0], stream[1], .{ x, y, x + w, y + h } });
        }
    }
    var bytes: std.ArrayList(u8) = .empty;
    try testgen.gds.writeLibrary(a, &.{.{ .name = "TOP", .rects = rects.items }}, &bytes);
    return bytes.items;
}

/// A deck of ten seeded derived layers, each over layers before it, and
/// twelve rules over them and the drawn ones, between `first_rules` and
/// `last_rules`.
fn randomDeck(a: Allocator, rng: *testgen.Rng) ![]const u8 {
    var names: std.ArrayList([]const u8) = .empty;
    try names.appendSlice(a, &.{ "a", "b", "c", "slant", "mark", "refused" });
    var deck: std.ArrayList(u8) = .empty;
    try deck.appendSlice(a, head);
    for (0..10) |k| {
        const x = names.items[rng.below(names.items.len)];
        const y = names.items[rng.below(names.items.len)];
        const name = try std.fmt.allocPrint(a, "d{d}", .{k});
        switch (rng.below(8)) {
            0 => try deck.print(a, "layer {s} = {s} and {s}\n", .{ name, x, y }),
            1 => try deck.print(a, "layer {s} = {s} or {s}\n", .{ name, x, y }),
            2 => try deck.print(a, "layer {s} = {s} not {s}\n", .{ name, x, y }),
            3 => try deck.print(a, "layer {s} = {s}.sized(7nm)\n", .{ name, x }),
            4 => try deck.print(a, "layer {s} = {s}.sized(-9nm)\n", .{ name, x }),
            5 => try deck.print(a, "layer {s} = {s}.interacting({s})\n", .{ name, x, y }),
            6 => try deck.print(a, "layer {s} = {s}.holes()\n", .{ name, x }),
            else => try deck.print(a, "layer {s} = {s}.extents()\n", .{ name, x }),
        }
        try names.append(a, name);
    }
    try deck.appendSlice(a, first_rules);
    for (0..12) |k| {
        const x = names.items[rng.below(names.items.len)];
        const y = names.items[rng.below(names.items.len)];
        switch (rng.below(6)) {
            0 => try deck.print(a, "rule r{d} width({s}) >= 60nm\n", .{ k, x }),
            1 => try deck.print(a, "rule r{d} space({s}) >= 60nm\n", .{ k, x }),
            2 => try deck.print(a, "rule r{d} area({s}) >= 6000nm2\n", .{ k, x }),
            3 => try deck.print(a, "rule r{d} space({s}, {s}) >= 40nm\n", .{ k, x, if (std.mem.eql(u8, x, y)) "c" else y }),
            4 => try deck.print(a, "rule r{d} forbidden({s})\n", .{ k, x }),
            else => try deck.print(a, "rule r{d} notch({s}) >= 60nm\n", .{ k, x }),
        }
    }
    try deck.appendSlice(a, last_rules);
    return deck.items;
}

/// Fourteen seeded shapes a layer, some of `slant`'s with a slanted edge,
/// and labels on `a`.
fn randomShapes(a: Allocator, rng: *testgen.Rng) ![]const u8 {
    var rects: std.ArrayList(struct { u16, u16, [4]i32 }) = .empty;
    var texts: std.ArrayList(struct { u16, u16, i32, i32, []const u8 }) = .empty;
    for (1..5) |l| for (0..14) |k| {
        const x: i32 = @intCast(10 * rng.below(60));
        const y: i32 = @intCast(10 * rng.below(60));
        const w: i32 = @intCast(10 * (2 + rng.below(20)));
        const h: i32 = @intCast(10 * (2 + rng.below(20)));
        try rects.append(a, .{ @intCast(l), 0, .{ x, y, x + w, y + h } });
        if (l == 1 and k < 6) try texts.append(a, .{ 5, 0, x + 5, y + 5, if (k % 2 == 0) "N1" else "N2" });
    };
    const x: i32 = @intCast(10 * rng.below(60));
    const wedge = [_][2]i32{ .{ x, 0 }, .{ x + 90, 0 }, .{ x + 130, 40 }, .{ x + 40, 40 } };
    var bytes: std.ArrayList(u8) = .empty;
    try testgen.gds.writeLibrary(a, &.{.{ .name = "TOP", .rects = rects.items, .polys = &.{.{ 4, 0, &wedge }}, .texts = texts.items }}, &bytes);
    return bytes.items;
}

fn endOf(a: Allocator, dir: std.Io.Dir, limited: *Limited, plan: Plan) !End {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var diag: gpurify.RunDiagnostic = .{};
    const r = gpurify.run(limited.allocator(), arena.allocator(), io, dir, .{ .layout = "t.gds", .deck = "t.deck" }, optionsOf(.{}, plan), &.{}, &diag);
    try testing.expectEqual(0, limited.live);
    return if (r) |ok| .{ .ran = try reportOf(a, &ok) } else |e| .{ .failed = .{ e, diag.at } };
}

/// The first and last rules and one written in code.
fn buildCustom(g: Allocator, arena: Allocator, grid: geom.Grid, strings: *geom.StrTable, diag: *check.deck.compile.Diag) check.deck.compile.Error!check.deck.CompiledDeck {
    const base = try check.deck.compile.compile(g, arena, head ++ first_rules ++ last_rules, grid, strings, diag);
    var b = try check.deck.DeckBuilder.fromDeck(arena, &base, strings);
    try b.custom("code", &.{"mark"}, .@"error", struct {
        fn flagAll(ctx: *const check.deck.custom.CustomCtx, out: *check.deck.custom.Findings) Allocator.Error!void {
            const rows = ctx.shapes(ctx.input(0));
            for (rows.start..rows.end) |r| try out.flag(ctx, @fromBackingInt(@as(u32, @intCast(r))), .count(1));
        }
    }.flagAll);
    return b.finish(g, diag);
}

/// What a run keeps for a later one, asked for `count` groups: a checkpoint
/// (`stop` units of it) or an incremental state's bytes.
fn checkpointed(a: Allocator, dir: std.Io.Dir, inputs: gpurify.Inputs, count: u8, path: []const u8, mode: gpurify.checkpoint.Mode, stop: ?u32) !struct { Ran, u32 } {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const ra = arena.allocator();
    var options = optionsOf(.{}, .{ .count = count });
    var first: gpurify.LoadDiagnostic = .{};
    const loaded = try gpurify.load(gpa, ra, io, dir, inputs, &.{}, &first);
    var refusal: gpurify.checkpoint.Refusal = undefined;
    var session = try gpurify.checkpoint.begin(ra, io, dir, path, mode, "t", inputs, &.{}, &loaded, &options, &refusal);
    defer session.close();
    session.stop_after = stop;
    options.checkpoint = &session;
    var diag: gpurify.RunDiagnostic = .{};
    const r = try gpurify.run(gpa, ra, io, dir, inputs, options, &.{}, &diag);
    return .{ try reportOf(a, &r), session.writtenCount() };
}

fn incrementally(a: Allocator, dir: std.Io.Dir, inputs: gpurify.Inputs, count: u8, previous: ?[]const u8) !struct { Ran, []const u8 } {
    const state = gpurify.incremental.state;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const ra = arena.allocator();
    const before: ?gpurify.incremental.State = if (previous) |bytes| (try state.decode(ra, bytes, "t")).ok else null;
    var session: gpurify.incremental.Session = .init(ra, if (before) |*b| b else null, .{});
    var options = optionsOf(.{}, .{ .count = count });
    options.incremental = &session;
    var diag: gpurify.RunDiagnostic = .{};
    const r = try gpurify.run(gpa, ra, io, dir, inputs, options, &.{}, &diag);
    return .{ try reportOf(a, &r), try a.dupe(u8, try state.encode(ra, &session.next, "t")) };
}

/// The files of directory `path`, by name, each name then its bytes.
fn filesOf(a: Allocator, dir: std.Io.Dir, path: []const u8) ![]const u8 {
    var d = try dir.openDir(io, path, .{ .iterate = true });
    defer d.close(io);
    var names: std.ArrayList([]const u8) = .empty;
    var it = d.iterate();
    while (try it.next(io)) |e| try names.append(a, try a.dupe(u8, e.name));
    std.mem.sort([]const u8, names.items, {}, struct {
        fn less(_: void, x: []const u8, y: []const u8) bool {
            return std.mem.lessThan(u8, x, y);
        }
    }.less);
    var all: std.ArrayList(u8) = .empty;
    for (names.items) |n| {
        try all.print(a, "{s}\n", .{n});
        try all.appendSlice(a, try d.readFileAlloc(io, n, a, .unlimited));
    }
    return all.items;
}

test "a shipped deck in groups reports what it reports in one" {
    // Oracle: metamorphic (module doc). A committed cell of each PDK with
    // devices, nets and labels, then a random layout over every drawn layer.
    var root = try std.Io.Dir.cwd().openDir(io, paths.root, .{});
    defer root.close(io);
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    for ([_][3][]const u8{
        .{ "sky130", gpurify.pdks.sky130, "sky130/sky130_fd_sc_hd__dfxtp_1.gds" },
        .{ "gf180mcu", gpurify.pdks.gf180mcu, "gf180mcu/gf180mcu_fd_sc_mcu7t5v0__nand2_1.gds" },
        .{ "ihp_sg13g2", gpurify.pdks.ihp_sg13g2, "ihp_sg13g2/sg13g2_nand2_1.gds" },
    }, 1..) |c, seed| {
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        const a = arena.allocator();
        const name, const text, const cell = c;
        errdefer std.debug.print("{s}\n", .{name});
        const layout = try std.fmt.allocPrint(a, "{s}/tests/fixtures/pdk_cells/{s}", .{ paths.root, cell });
        const early = try expectEveryCount(a, root, .{ .layout = layout, .deck = name }, all_layout);
        try testing.expect(early > 100);
        try tmp.dir.writeFile(io, .{ .sub_path = "random.gds", .data = try randomLayout(a, text, seed, 6) });
        _ = try expectEveryCount(a, tmp.dir, .{ .layout = "random.gds", .deck = name }, .{ .drc = true });
    }
}

test "a random deck cut at every place reports what it reports in one group" {
    // Oracle: metamorphic (module doc), over every single cut, then over
    // random sets of cuts on four threads. The decks hold rules on a layer
    // that cannot be computed, waivers that name a net and a device by an
    // early group's findings, rules on nets, a measure and an ERC rule.
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    // The decks whose waiver by device, and by net, covers a finding: one
    // that covers none is listed as stale.
    var by_device: usize = 0;
    var by_net: usize = 0;
    var refused: usize = 0;
    var found: usize = 0;
    for (0..12) |seed| {
        errdefer std.debug.print("seed {d}\n", .{seed});
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        const a = arena.allocator();
        var rng: testgen.Rng = .init(seed);
        try tmp.dir.writeFile(io, .{ .sub_path = "t.deck", .data = try randomDeck(a, &rng) });
        try tmp.dir.writeFile(io, .{ .sub_path = "t.gds", .data = try randomShapes(a, &rng) });
        const inputs: gpurify.Inputs = .{ .layout = "t.gds", .deck = "t.deck" };
        const way: Way = .{ .checks = all_layout, .markers = true };
        const want = try runOf(a, tmp.dir, inputs, way, .{ .count = 1 });
        by_device += @intFromBool(std.mem.indexOf(u8, want.text, "mark.w device \"R*\"") == null);
        by_net += @intFromBool(std.mem.indexOf(u8, want.text, "a.w net \"N1\"") == null);
        refused += std.mem.count(u8, want.text, "refused");
        found += std.mem.count(u8, want.json, "\"shapes\":");
        // Seventeen of the rules read no net: 3 + 1 first, 12, 1 last.
        for (0..18) |at| {
            const plan: Plan = .{ .cuts = &.{@intCast(at)} };
            const got = try runOf(a, tmp.dir, inputs, way, plan);
            try expectSame(want, got, plan, way);
            try testing.expectEqual(at, got.early);
        }
        for (0..4) |_| {
            var cuts: [4]u32 = undefined;
            for (&cuts) |*c| c.* = @intCast(rng.below(18));
            std.mem.sort(u32, &cuts, {}, std.sort.asc(u32));
            const plan: Plan = .{ .cuts = &cuts };
            const four: Way = .{ .checks = all_layout, .markers = true, .threads = 4 };
            const got = try runOf(a, tmp.dir, inputs, four, plan);
            try expectSame(want, got, plan, four);
            try testing.expectEqual(cuts[3], got.early);
        }
    }
    errdefer std.debug.print("{d} waived by device, {d} by net, {d} refused, {d} found\n", .{ by_device, by_net, refused, found });
    try testing.expect(by_device >= 6 and by_net >= 4);
    try testing.expect(refused >= 24);
    try testing.expect(found > 200);
}

test "every finding names the shape one group's names, and the ids keep its order" {
    // Oracle: metamorphic (module doc), read from the ids and not from the
    // report: each id's layer and number are the single run's, and over the
    // findings of the groups in the load, and over the rest, two ids stand
    // as the single run's two do.
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    // The most derived layers the findings of the load named, over the runs.
    var most: usize = 0;
    for (0..12) |seed| {
        errdefer std.debug.print("seed {d}\n", .{seed});
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        const a = arena.allocator();
        var rng: testgen.Rng = .init(seed);
        try tmp.dir.writeFile(io, .{ .sub_path = "t.deck", .data = try randomDeck(a, &rng) });
        try tmp.dir.writeFile(io, .{ .sub_path = "t.gds", .data = try randomShapes(a, &rng) });
        const inputs: gpurify.Inputs = .{ .layout = "t.gds", .deck = "t.deck" };
        const want = (try runOf(a, tmp.dir, inputs, .{ .checks = all_layout }, .{ .count = 1 })).named;
        for ([_][]const u32{ &.{9}, &.{16}, &.{ 4, 9, 16 } }) |cuts| {
            errdefer std.debug.print("cuts {any}\n", .{cuts});
            const got = (try runOf(a, tmp.dir, inputs, .{ .checks = all_layout }, .{ .cuts = cuts })).named;
            try testing.expectEqual(want.len, got.len);
            var on: std.AutoHashMapUnmanaged(u32, void) = .empty;
            for (want, got) |w, g| {
                try testing.expectEqual([2]u32{ w.layer, w.number }, [2]u32{ g.layer, g.number });
                // The deck draws five layers.
                if (g.early and w.layer >= 5 and w.layer != std.math.maxInt(u32)) try on.put(a, w.layer, {});
            }
            most = @max(most, on.count());
            for (want, got, 0..) |w, g, k| for (want[0..k], got[0..k]) |w0, g0| if (g.early == g0.early) {
                try testing.expectEqual(std.math.order(w0.id, w.id), std.math.order(g0.id, g.id));
            };
        }
    }
    try testing.expect(most >= 3);
}

test "memory that runs out in any group ends the run as it ends in one group" {
    // Oracle: the run in one group under the same limit, at sixty limits
    // from nothing to its own peak: where it ends, the run in groups ends
    // with its report; where it fails, the run in groups fails with its
    // error in its stage, or needed less and ends with the whole report.
    // Then one allocation that fails, at two hundred places: the run ends
    // with the whole report when a group asked for it, for it goes on in one.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var rng: testgen.Rng = .init(5);
    try tmp.dir.writeFile(io, .{ .sub_path = "t.deck", .data = try randomDeck(a, &rng) });
    try tmp.dir.writeFile(io, .{ .sub_path = "t.gds", .data = try randomShapes(a, &rng) });
    var free: Limited = .{};
    const whole = try endOf(a, tmp.dir, &free, .{ .count = 1 });
    try testing.expect(whole == .ran);
    for (0..61) |k| {
        const limit = free.peak * k / 60;
        var one: Limited = .{ .limit = limit };
        const want = try endOf(a, tmp.dir, &one, .{ .count = 1 });
        for ([_]Plan{ .{ .count = 3 }, .{ .cuts = &.{ 4, 9, 16 } } }) |plan| {
            errdefer std.debug.print("limit {d}, {any}\n", .{ limit, plan });
            var some: Limited = .{ .limit = limit };
            const got = try endOf(a, tmp.dir, &some, plan);
            switch (got) {
                .ran => |r| try testing.expectEqualStrings(whole.ran.text, r.text),
                .failed => |f| try testing.expectEqual(want.failed, f),
            }
        }
    }
    var counted: Limited = .{};
    const groups: Plan = .{ .cuts = &.{ 4, 9, 16 } };
    const grouped = try endOf(a, tmp.dir, &counted, groups);
    try testing.expect(grouped == .ran and grouped.ran.early == 16);
    var fell_back: usize = 0;
    for (0..200) |k| {
        errdefer std.debug.print("allocation {d} of {d}\n", .{ counted.asked * k / 200, counted.asked });
        var once: Limited = .{ .fails = counted.asked * k / 200 };
        switch (try endOf(a, tmp.dir, &once, groups)) {
            .ran => |r| {
                try testing.expectEqualStrings(whole.ran.text, r.text);
                try testing.expect(r.early == 16 or r.early == 0);
                fell_back += @intFromBool(r.early == 0);
            },
            .failed => |f| try testing.expectEqual(error.OutOfMemory, f[0]),
        }
    }
    try testing.expect(fell_back > 40);
}

test "a layout of the least vertices runs in groups, one vertex short of them in one" {
    // Oracle: the layout by construction: fourteen rectangles on each of
    // four layers and one wedge, of four vertices each, 228 in all. Exactly
    // that many run as four groups asked for do; at one more there is one.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var rng: testgen.Rng = .init(11);
    try tmp.dir.writeFile(io, .{ .sub_path = "t.deck", .data = try randomDeck(a, &rng) });
    try tmp.dir.writeFile(io, .{ .sub_path = "t.gds", .data = try randomShapes(a, &rng) });
    const inputs: gpurify.Inputs = .{ .layout = "t.gds", .deck = "t.deck" };
    const way: Way = .{ .checks = all_layout, .markers = true };
    const four = try runOf(a, tmp.dir, inputs, way, .{ .count = gpurify.rule_groups.large_groups });
    try testing.expect(four.early > 1);
    for ([_]Plan{ .{ .least = 228 }, .{ .least = 229 } }, [_]usize{ four.early, 0 }) |plan, early| {
        const got = try runOf(a, tmp.dir, inputs, way, plan);
        try expectSame(four, got, plan, way);
        try testing.expectEqual(early, got.early);
    }
}

test "the runs that keep one group keep it when asked for four, and report the same" {
    // Oracle: the module doc of rule_groups.zig: each run it lists, with
    // four groups asked for, runs no rule in the load and writes the report
    // of the run asked for one. The plain run, first, does run some there.
    const text = head ++ first_rules ++ last_rules;
    const staged = head ++ "stage one\n" ++ first_rules ++ "stage two\n" ++ last_rules;
    const Kind = enum { plain, small, hierarchical, tiled, early, incremental, checkpoint, staged, custom, path };
    const decks = [_]gpurify.NamedDeck{.{ .name = "custom", .build = buildCustom }};
    for (std.enums.values(Kind)) |kind| {
        errdefer std.debug.print("{t}\n", .{kind});
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        const a = arena.allocator();
        var tmp = testing.tmpDir(.{});
        defer tmp.cleanup();
        var rng: testgen.Rng = .init(3);
        try tmp.dir.writeFile(io, .{ .sub_path = "t.gds", .data = try randomShapes(a, &rng) });
        try tmp.dir.writeFile(io, .{ .sub_path = "t.deck", .data = switch (kind) {
            .staged => staged,
            .path => text ++ "waive a.w path (10nm, 10nm) (10nm, 10nm)\n",
            else => text,
        } });
        const inputs: gpurify.Inputs = .{ .layout = "t.gds", .deck = if (kind == .custom) "custom" else "t.deck" };
        var reports: [2]Ran = undefined;
        for (&reports, [_]u8{ 1, 4 }) |*report, count| {
            // `small`: nothing asked for, so the layout's size decides.
            var options = optionsOf(.{}, .{ .count = if (kind == .small) 0 else count });
            var cache: gpurify.incremental.Session = .init(a, null, .{});
            switch (kind) {
                .hierarchical => options.drc_mode = .hierarchical,
                .tiled => options.drc_mode = .tiled,
                .early => options.early = .{ .budget = 1_000_000 },
                .incremental => options.incremental = &cache,
                else => {},
            }
            var session: ?gpurify.checkpoint.Session = null;
            defer if (session) |*s| s.close();
            if (kind == .checkpoint) {
                var first: gpurify.LoadDiagnostic = .{};
                var loaded = try gpurify.load(gpa, a, io, tmp.dir, inputs, &decks, &first);
                var refusal: gpurify.checkpoint.Refusal = undefined;
                session = try gpurify.checkpoint.begin(a, io, tmp.dir, if (count == 1) "ck1" else "ck4", .fresh, "t", inputs, &decks, &loaded, &options, &refusal);
                options.checkpoint = &session.?;
                try testing.expect(gpurify.groupsOf(options) == null);
            }
            var diag: gpurify.RunDiagnostic = .{};
            const r = try gpurify.run(gpa, a, io, tmp.dir, inputs, options, &decks, &diag);
            report.* = try reportOf(a, &r);
            try testing.expectEqual(kind == .plain and count == 4, report.early != 0);
            try testing.expect(r.outputs.violations.len() != 0);
        }
        try testing.expectEqualStrings(reports[0].text, reports[1].text);
        try testing.expectEqualStrings(reports[0].json, reports[1].json);
    }
}

test "what a run asked for four groups keeps, one asked for one goes on from, and the reverse" {
    // Oracle: metamorphic: the report of a fresh run of the same layout, in
    // one group and keeping nothing. A checkpoint stopped at half its
    // units and resumed, an incremental state read back for the layout and
    // for it with one shape more, and the resident server's first check and
    // its second, after that shape; the two runs of each asked for 4 and 1
    // groups, or 1 and 4. What they keep is also the same bytes: shape ids
    // in it name the one store.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var early: usize = 0;
    for (0..4) |seed| {
        errdefer std.debug.print("seed {d}\n", .{seed});
        var tmp = testing.tmpDir(.{});
        defer tmp.cleanup();
        var rng: testgen.Rng = .init(seed);
        try tmp.dir.writeFile(io, .{ .sub_path = "t.gds", .data = try randomShapes(a, &rng) });
        try tmp.dir.writeFile(io, .{ .sub_path = "t.deck", .data = try randomDeck(a, &rng) });
        const inputs: gpurify.Inputs = .{ .layout = "t.gds", .deck = "t.deck" };
        const edited: gpurify.Inputs = .{ .layout = "e.gds", .deck = "t.deck" };
        const none: Plan = .{ .count = 1 };
        const want = try runOf(a, tmp.dir, inputs, .{}, none);
        early += (try runOf(a, tmp.dir, inputs, .{}, .{ .count = 4 })).early;
        var kept: [2][2][]const u8 = undefined;
        for ([_][2]u8{ .{ 4, 1 }, .{ 1, 4 } }, &kept, 0..) |counts, *k, n| {
            errdefer std.debug.print("{any}\n", .{counts});
            const whole = try std.fmt.allocPrint(a, "whole{d}", .{n});
            const half = try std.fmt.allocPrint(a, "half{d}", .{n});
            const all = try checkpointed(a, tmp.dir, inputs, counts[0], whole, .fresh, null);
            try expectSame(want, all[0], none, .{});
            _ = try checkpointed(a, tmp.dir, inputs, counts[0], half, .fresh, all[1] / 2);
            const resumed = try checkpointed(a, tmp.dir, inputs, counts[1], half, .@"resume", null);
            try expectSame(want, resumed[0], none, .{});
            try testing.expectEqual(all[1] - all[1] / 2, resumed[1]);
            k[0] = try filesOf(a, tmp.dir, whole);
            try testing.expectEqualStrings(k[0], try filesOf(a, tmp.dir, half));

            var ldiag: gpurify.LoadDiagnostic = .{};
            var resident: gpurify.serve.Resident = try .open(gpa, io, tmp.dir, "t.deck", &.{}, &ldiag);
            defer resident.deinit(gpa);
            _ = try resident.load(gpa, io, tmp.dir, "t.gds", &ldiag);
            var diag: gpurify.RunDiagnostic = .{};
            const first = try resident.check(gpa, a, io, tmp.dir, optionsOf(.{}, .{ .count = counts[0] }), &diag);
            try expectSame(want, try reportOf(a, &first.run), none, .{});
            var ediag: gpurify.serve.EditDiagnostic = .{};
            const more: gpurify.serve.Shape = .{ .stream = .{ 1, 0 }, .xs = &.{ 300, 340, 340, 300 }, .ys = &.{ 300, 300, 420, 420 } };
            try resident.edit(gpa, "TOP", &.{more}, &.{}, &ediag);
            try tmp.dir.writeFile(io, .{ .sub_path = "e.gds", .data = resident.bytes() });
            const want_edited = try runOf(a, tmp.dir, edited, .{}, none);
            const second = try resident.check(gpa, a, io, tmp.dir, optionsOf(.{}, .{ .count = counts[1] }), &diag);
            try expectSame(want_edited, try reportOf(a, &second.run), none, .{});

            const state = try incrementally(a, tmp.dir, inputs, counts[0], null);
            try expectSame(want, state[0], none, .{});
            k[1] = state[1];
            try expectSame(want, (try incrementally(a, tmp.dir, inputs, counts[1], state[1]))[0], none, .{});
            try expectSame(want_edited, (try incrementally(a, tmp.dir, edited, counts[1], state[1]))[0], none, .{});
        }
        try testing.expectEqualStrings(kept[0][0], kept[1][0]);
        try testing.expectEqualSlices(u8, kept[0][1], kept[1][1]);
    }
    // Keeping nothing, the runs asked for four did run in groups.
    try testing.expect(early > 0);
}
