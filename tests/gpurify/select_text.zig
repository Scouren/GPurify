//! Selections by text read every cell's texts, wherever the cell is placed
//! (`layout select_text_depth all`, the default), and never name a net:
//! that stays with `layout text_depth`. Every way a run reads a layout
//! gives the flat run's report: cell by cell, tiled, on several threads,
//! early, rechecked after an edit, with black boxes, and under a label text
//! policy, which selections do not read. The hierarchical differentials on random hierarchies are
//! hier_text.zig's, KLayout's answer select_text_klayout.zig's, resume
//! checkpoint.zig's and the resident layout's src/cli/tests/serve.zig's.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const geom = @import("geom");
const gpurify = @import("gpurify");
const testgen = @import("testgen");
const gds = testgen.gds;
const common = @import("hier_common.zig");
const hier_text = @import("hier_text.zig");
const early = @import("early/common.zig");
const harness = @import("incremental/harness.zig");
const lvs_gen = @import("hier_lvs_gen.zig");
const gpa = testing.allocator;
const io = testing.io;

/// A device marker `m` recognised by a text on the layer that also labels
/// metal: each `m` with `DEV` is a finding, each without another.
const device_deck =
    \\grid 1nm
    \\layer m = gds(1, 0)
    \\layer t = gds(9, 0)
    \\layer dev = m.with_text(t, "DEV")
    \\layer other = m.without_text(t, "DEV")
    \\layer loose = t.texts_outside(m)
    \\connect conductors [m]
    \\connect label t names m
    \\rule dev.found forbidden(dev)
    \\rule other.found forbidden(other)
    \\rule loose.found forbidden(loose)
    \\
;

/// `D`: a marker holding the device's name and a net name of its own.
const device = gds.Structure{ .name = "D", .rects = &.{.{ 1, 0, .{ 0, 0, 100, 100 } }}, .texts = &.{ .{ 9, 0, 50, 50, "DEV" }, .{ 9, 0, 20, 20, "S" } } };

/// A layer selected by the net labels' texts, which nothing reads.
const picked = "layer picked = met2.with_text(met2_label, \"*\")\n";

// ---- private ----

/// `cells` loaded flat under `deck`: each rule's findings.
fn findings(a: Allocator, cells: []const gds.Structure, deck: []const u8, loaded: *gpurify.Loaded) ![]const u32 {
    loaded.* = try common.loadCells(a, cells, deck);
    const both = try common.runBoth(a, loaded, common.cpu(1));
    try common.expectSame(&loaded.strings, &both);
    const out = try a.alloc(u32, both.flat_runs.len);
    for (both.flat_runs, out) |run, *n| n.* = run.violations;
    return out;
}

/// One DRC run's JSON report as `options` asks for it.
fn report(a: Allocator, cells: []const gds.Structure, deck: []const u8, options: gpurify.RunOptions) ![]const u8 {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var bytes: std.ArrayList(u8) = .empty;
    try gds.writeLibrary(a, cells, &bytes);
    try tmp.dir.writeFile(io, .{ .sub_path = "t.gds", .data = bytes.items });
    try tmp.dir.writeFile(io, .{ .sub_path = "t.deck", .data = deck });
    var run_arena: std.heap.ArenaAllocator = .init(gpa);
    defer run_arena.deinit();
    var diag: gpurify.RunDiagnostic = .{};
    const r = try gpurify.run(gpa, run_arena.allocator(), io, tmp.dir, .{ .layout = "t.gds", .deck = "t.deck" }, options, &.{}, &diag);
    const header: gpurify.@"export".Header = .{ .tool_version = "test", .deck_path = "t.deck", .layout_path = "t.gds" };
    var out: std.Io.Writer.Allocating = .init(a);
    try gpurify.@"export".json.writeReport(&out.writer, &header, &r.loaded.strings, &r.loaded.deck.deck.layers, r.loaded.grid, &r.outputs.violations, &r.outputs.waived, r.outputs.runs.items, r.outputs.run_domain.items, r.outputs.refusals.items, r.summary);
    return out.written();
}

// ---- tests ----

test "a placed cell's text selects its device and names no net" {
    // Oracle: hand-worked. `D` holds its marker, `DEV` and a net name `S`
    // on the same layer; TOP places it three times, turned and mirrored,
    // beside a marker with no text, and labels that marker `N`. Three
    // devices, one other, and no text off a marker. The only label is
    // TOP's own `N`: neither `DEV` nor `S` names a net.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const cells = [_]gds.Structure{ device, .{
        .name = "TOP",
        .rects = &.{.{ 1, 0, .{ 5000, 0, 5100, 100 } }},
        .refs = &.{ .{ .cell = "D", .at = .{ 0, 0 } }, .{ .cell = "D", .at = .{ 1000, 0 }, .quarter_turns = 1 }, .{ .cell = "D", .at = .{ 2000, 0 }, .reflect = true } },
        .texts = &.{.{ 9, 0, 5050, 50, "N" }},
    } };
    var loaded: gpurify.Loaded = undefined;
    try testing.expectEqualSlices(u32, &.{ 3, 1, 0 }, try findings(a, &cells, device_deck, &loaded));
    const labels = loaded.provenance.labels();
    try testing.expectEqual(1, labels.len);
    try testing.expectEqualStrings("N", loaded.strings.resolve(labels[0].name));
    try testing.expectEqual(1, loaded.provenance.placed.len);

    // Restricted to the top cell, the three devices are unnamed markers.
    const top = try std.mem.concat(a, u8, &.{ device_deck, "layout select_text_depth top\n" });
    try testing.expectEqualSlices(u32, &.{ 0, 4, 0 }, try findings(a, &cells, top, &loaded));
    try testing.expectEqual(1, loaded.provenance.labels().len);
}

test "an array of a cell holding a text alone selects at every element" {
    // Oracle: hand-worked. `T` draws no shape, only `DEV`; TOP places a 3
    // by 2 array of it over a 3 by 2 array of plain markers, and one more
    // off every marker: six devices, no other, one loose text.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const step: gds.Array = .{ .cols = 3, .rows = 2, .col_step = .{ 500, 0 }, .row_step = .{ 0, 500 } };
    const cells = [_]gds.Structure{
        .{ .name = "T", .texts = &.{.{ 9, 0, 50, 50, "DEV" }} },
        .{ .name = "M", .rects = device.rects },
        .{ .name = "TOP", .refs = &.{ .{ .cell = "M", .at = .{ 0, 0 }, .array = step }, .{ .cell = "T", .at = .{ 0, 0 }, .array = step }, .{ .cell = "T", .at = .{ 9000, 0 } } } },
    };
    var loaded: gpurify.Loaded = undefined;
    try testing.expectEqualSlices(u32, &.{ 6, 0, 1 }, try findings(a, &cells, device_deck, &loaded));
    try testing.expectEqual(0, loaded.provenance.placed.len);
}

test "every way a run reads the layout reports what the flat run does" {
    // Oracle: differential against the flat run's report bytes, on 8
    // random hierarchies with texts in every cell. Each deck line added
    // speaks of nets alone, so the findings stay the flat run's; the text
    // policy would drop every `VDD`, `vdd` and `GND` were it read here.
    for (0..8) |seed| {
        var arena_state: std.heap.ArenaAllocator = .init(gpa);
        defer arena_state.deinit();
        const a = arena_state.allocator();
        const cells = try hier_text.texted(a, 9800 + seed, if (seed % 2 == 0) 4 else 20);
        const flat: gpurify.RunOptions = .{ .checks = .{ .drc = true }, .device = common.cpu(1), .drc_mode = .flat };
        const want = try report(a, cells, hier_text.random_deck, flat);
        var other = flat;
        other.device = common.cpu(4);
        try testing.expectEqualStrings(want, try report(a, cells, hier_text.random_deck, other));
        for ([_]gpurify.hier_drc.Mode{ .hierarchical, .tiled }) |mode| {
            other = flat;
            other.drc_mode = mode;
            try testing.expectEqualStrings(want, try report(a, cells, hier_text.random_deck, other));
        }
        for ([_][]const u8{ "lvs blackbox \"C1\"\nlvs blackbox \"C3\"\n", "layout text_cut \"VvG\"\n", "layout text_replace \"VvDd\" \"_\"\n" }) |line| {
            const deck = try std.mem.concat(a, u8, &.{ hier_text.random_deck, line });
            for ([_]gpurify.hier_drc.Mode{ .flat, .hierarchical }) |mode| {
                other = flat;
                other.drc_mode = mode;
                try testing.expectEqualStrings(want, try report(a, cells, deck, other));
            }
        }
    }
}

test "an early run and a recheck report a placed cell's text as the full run does" {
    // Oracle: differential. An early run's rows for each rule it ran are
    // the full run's; every rule here is local. A recheck of an edit that
    // renames the text inside the placed cell, which moves no shape, gives
    // the full run's bytes: the device is one no longer, wherever placed.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "t.deck", .data = device_deck });
    var state: ?[]const u8 = null;
    for ([_][]const u8{ "DEV", "GONE", "DEV" }, [_]u32{ 2, 0, 2 }) |name, want| {
        var d = device;
        d.texts = &.{.{ 9, 0, 50, 50, name }};
        var bytes: std.ArrayList(u8) = .empty;
        try gds.writeLibrary(a, &.{ d, .{ .name = "TOP", .refs = &.{ .{ .cell = "D", .at = .{ 0, 0 } }, .{ .cell = "D", .at = .{ 1000, 0 }, .quarter_turns = 1 } } } }, &bytes);
        try tmp.dir.writeFile(io, .{ .sub_path = "t.gds", .data = bytes.items });
        const full = try early.runDrc(a, tmp.dir, "t.gds", "t.deck", .{});
        const some = try early.runDrc(a, tmp.dir, "t.gds", "t.deck", .{ .early = .{} });
        try testing.expectEqual(3, (try early.names(a, &some, true)).len);
        for (try early.names(a, &full, true)) |rule| {
            try testing.expectEqualStrings(try early.ruleBytes(a, &full, full.loaded.strings.get(rule).?), try early.ruleBytes(a, &some, some.loaded.strings.get(rule).?));
        }
        try testing.expectEqual(want, std.mem.count(geom.StrId, full.outputs.violations.rule.items, &.{full.loaded.strings.get("dev.found").?}));
        const inputs: gpurify.Inputs = .{ .layout = "t.gds", .deck = "t.deck" };
        const cold = try harness.runOnce(a, tmp.dir, inputs, &.{}, .{});
        const again = try harness.runOnce(a, tmp.dir, inputs, &.{}, .{ .session = true, .previous = state });
        try testing.expectEqualStrings(cold.report, again.report);
        state = again.state;
    }
}

test "a selection by text changes no LVS verdict, by cell or flat" {
    // Oracle: metamorphic. The layer `picked` feeds no device and no
    // connection, so a random hierarchy compared with it states what it
    // states without it, whether the cells' texts select or the top's.
    // Its presence makes a by-cell comparison flat, and the run says so.
    for (0..3) |seed| {
        var arena_state: std.heap.ArenaAllocator = .init(gpa);
        defer arena_state.deinit();
        const a = arena_state.allocator();
        const d = try lvs_gen.generate(a, .{ .seed = seed });
        const bytes = try lvs_gen.layout(a, &d);
        const spice = try lvs_gen.spice(a, &d);
        var want: ?gpurify.Run = null;
        for ([_][]const u8{ "", picked, picked ++ "layout select_text_depth top\n" }) |extra| for ([_]bool{ false, true }) |by_cell| {
            var tmp = testing.tmpDir(.{});
            defer tmp.cleanup();
            try tmp.dir.writeFile(io, .{ .sub_path = "t.gds", .data = bytes });
            try tmp.dir.writeFile(io, .{ .sub_path = "t.spice", .data = spice });
            try tmp.dir.writeFile(io, .{ .sub_path = "t.deck", .data = try std.mem.concat(a, u8, &.{ lvs_gen.deck, "lvs hierarchical\n", extra }) });
            var diag: gpurify.RunDiagnostic = .{};
            const r = try gpurify.run(gpa, a, io, tmp.dir, .{ .layout = "t.gds", .deck = "t.deck", .reference = &.{"t.spice"}, .lvs_by_cell = by_cell }, .{ .checks = .{ .lvs = true } }, &.{}, &diag);
            if (extra.len != 0 and by_cell) try testing.expect(std.mem.indexOf(u8, r.loaded.by_cell_because.?, "reads texts") != null);
            if (want) |w| {
                try testing.expectEqual(std.meta.activeTag(w.outputs.lvs.?.verdict), std.meta.activeTag(r.outputs.lvs.?.verdict));
                if (!by_cell) try testing.expectEqual(w.loaded.provenance.labels().len, r.loaded.provenance.labels().len);
            } else want = r;
        };
    }
}
