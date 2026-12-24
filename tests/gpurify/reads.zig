//! A run derives the layers it reads and no other (`reads.zig`), and keeps
//! those a check reads: which ones, by hand, for each selection; and a run that reads a layer its
//! load left out is refused by the layer's name. That the reports do not
//! change is what every golden and shipped-deck suite compares; that a
//! reader nothing foresaw stops is tests/left_out.zig.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const gpurify = @import("gpurify");
const gds = @import("testgen").gds;
const gpa = testing.allocator;
const io = testing.io;

/// Each derived layer is read by what its name says, or by nothing:
/// `by_name` by a statement that keeps the layer's name, `by_param` by a
/// rule's parameter alone.
const deck =
    \\grid 1nm
    \\layer a = gds(1, 0)
    \\layer b = gds(2, 0)
    \\layer t = gds(3, 0)
    \\layer by_drc = a and b
    \\layer under_other = b not a
    \\layer by_other = under_other or a
    \\layer by_erc = a or b
    \\layer by_net = a not b
    \\layer by_device = a.interacting(b)
    \\layer by_name = b.sized(5nm)
    \\layer by_param = a.sized(3nm)
    \\layer by_nothing = a.sized(5nm)
    \\connect conductors [by_net, b]
    \\connect touch_within_layer
    \\connect label t names by_net
    \\device resistor by_device model "r" terminals [b, b] sheet 1ohm
    \\lvs port_text t
    \\lvs port_polygon by_name
    \\rule drc.w width(by_drc) >= 1nm
    \\rule other.w width(by_other) >= 1nm
    \\rule under.w width(under_other) >= 1nm
    \\rule erc.pin floating_well(by_erc, b)
    \\rule erc.hv hv_domain(; max_delta: 1V, isolation: by_param)
    \\
;

/// Every derived layer, in the deck's order.
const names = [_][]const u8{ "by_drc", "under_other", "by_other", "by_erc", "by_net", "by_device", "by_name", "by_param", "by_nothing" };

const Case = struct {
    checks: gpurify.Checks,
    /// `--rule`; every rule when empty.
    rules: []const []const u8 = &.{},
    /// The layers no part of the run reads.
    left_out: []const []const u8,
    /// Those only a layer it reads is made from.
    freed: []const []const u8 = &.{},
};

const cases = [_]Case{
    .{ .checks = .{ .drc = true }, .left_out = &.{ "by_erc", "by_param", "by_nothing" } },
    .{ .checks = .{ .drc = true }, .rules = &.{"drc.w"}, .left_out = &.{ "under_other", "by_other", "by_erc", "by_param", "by_nothing" } },
    .{ .checks = .{ .drc = true }, .rules = &.{"other.w"}, .left_out = &.{ "by_drc", "by_erc", "by_param", "by_nothing" }, .freed = &.{"under_other"} },
    // ERC runs every row of its tables and withdraws those not asked for.
    .{ .checks = .{ .erc = true }, .left_out = &.{ "by_drc", "under_other", "by_other", "by_nothing" } },
    .{ .checks = .{ .lvs = true }, .left_out = &.{ "by_drc", "under_other", "by_other", "by_erc", "by_param", "by_nothing" } },
    .{ .checks = .{ .pex = true }, .left_out = &.{ "by_drc", "under_other", "by_other", "by_erc", "by_param", "by_nothing" } },
    .{ .checks = .all, .left_out = &.{"by_nothing"} },
};

/// Two crossing bars.
const crossing = [_]gds.Structure{.{ .name = "TOP", .rects = &.{ .{ 1, 0, .{ 0, 0, 1000, 100 } }, .{ 2, 0, .{ 400, -400, 500, 500 } } } }};

/// Each operation that copies stored rows, its result read by one other
/// layer alone; and `under`, read by `nets_touching` alone. The parser holds
/// the rest of what they read to drawn layers and to conductors, which a run
/// always keeps.
const copied_deck =
    \\grid 1nm
    \\layer a = gds(1, 0)
    \\layer b = gds(2, 0)
    \\layer t = gds(3, 0)
    \\layer metal = a or b
    \\layer under = b not a
    \\layer cells = a.in_cells("IN")
    \\layer boxes = placements("IN")
    \\layer whole = extent()
    \\layer named = metal.nets("A*")
    \\layer touched = metal.nets_touching(under)
    \\layer supply = metal.supply_nets()
    \\layer of_cells = cells.sized(5nm)
    \\layer of_boxes = boxes and b
    \\layer of_whole = whole not metal
    \\layer of_named = named.sized(5nm)
    \\layer of_touched = touched.sized(5nm)
    \\layer of_supply = supply.sized(5nm)
    \\connect conductors [metal]
    \\connect touch_within_layer
    \\connect label t names metal
    \\lvs supply "VDD"
    \\rule cells forbidden(of_cells)
    \\rule boxes forbidden(of_boxes)
    \\rule whole forbidden(of_whole)
    \\rule named forbidden(of_named)
    \\rule touched forbidden(of_touched)
    \\rule supply forbidden(of_supply)
    \\
;

/// `A1` on `a`, `VDD` on `b`, and `IN`'s two bars, crossing.
const copied_cells = [_]gds.Structure{
    .{ .name = "IN", .rects = &.{ .{ 1, 0, .{ 0, 0, 400, 100 } }, .{ 2, 0, .{ 100, -100, 200, 200 } } } },
    .{
        .name = "TOP",
        .rects = &.{ .{ 1, 0, .{ 0, 0, 1000, 100 } }, .{ 2, 0, .{ 0, 300, 700, 400 } } },
        .refs = &.{.{ .cell = "IN", .at = .{ 2000, 1000 } }},
        .texts = &.{ .{ 3, 0, 50, 50, "A1" }, .{ 3, 0, 50, 350, "VDD" } },
    },
};

// ---- private ----

/// `text` over `cells`, loaded for a run of `options`.
fn loadFor(a: Allocator, dir: std.Io.Dir, text: []const u8, cells: []const gds.Structure, options: gpurify.RunOptions, rules: []const []const u8) !gpurify.Loaded {
    return loadBeside(a, dir, text, cells, options, rules, .{ .layout = "t.gds", .deck = "t.deck" });
}

/// `loadFor` with the files beside the layout that `beside` names.
fn loadBeside(a: Allocator, dir: std.Io.Dir, text: []const u8, cells: []const gds.Structure, options: gpurify.RunOptions, rules: []const []const u8, beside: gpurify.Inputs) !gpurify.Loaded {
    var bytes: std.ArrayList(u8) = .empty;
    try gds.writeLibrary(a, cells, &bytes);
    try dir.writeFile(io, .{ .sub_path = "t.gds", .data = bytes.items });
    try dir.writeFile(io, .{ .sub_path = "t.deck", .data = text });
    var inputs = beside;
    inputs.request = gpurify.requestOf(options);
    if (inputs.request.?.select) |*sel| sel.rules = rules else std.debug.assert(rules.len == 0);
    var diag: gpurify.LoadDiagnostic = .{};
    return gpurify.load(gpa, a, io, dir, inputs, &.{}, &diag);
}

fn holds(list: []const []const u8, name: []const u8) bool {
    return for (list) |n| (if (std.mem.eql(u8, n, name)) break true) else false;
}

test "a run derives the layers its checks read, and those they are made from" {
    // Oracle: construct-from-answer. Each layer is named for its one
    // reader, and `under_other` is what `by_other` is made of.
    for (cases) |case| {
        errdefer std.debug.print("{any} {any}\n", .{ case.checks, case.rules });
        var state: std.heap.ArenaAllocator = .init(gpa);
        defer state.deinit();
        var tmp = testing.tmpDir(.{});
        defer tmp.cleanup();
        const loaded = try loadFor(state.allocator(), tmp.dir, deck, &crossing, .{ .checks = case.checks }, case.rules);
        try testing.expect(loaded.hierarchy == null);
        for (names) |name| {
            errdefer std.debug.print("{s}\n", .{name});
            const layer = loaded.deck.deck.layers.id(&loaded.strings, name).?;
            const use = loaded.deck.deck.layers.useOf(layer);
            try testing.expectEqual(holds(case.left_out, name), use == .none);
            try testing.expectEqual(holds(case.freed, name), use == .operand);
            try testing.expectEqual(use != .check, loaded.store.isSkipped(layer));
            if (use == .check) try testing.expect(loaded.store.polysOnLayer(layer).len() != 0);
        }
    }
}

test "a layer made by copying stored rows, or read by it, is held as long as it is read" {
    // Oracle: metamorphic, against the run that computes and keeps every
    // layer: the same report. By hand, the shapes each rule is to report:
    // one of `IN`'s bars; `b` in its box; the extent's rest, whose corner
    // `IN`'s cross cuts off; the net `A1`; the nets holding `b`, `VDD` and `IN`'s; `VDD`.
    const want = [_]struct { []const u8, u32 }{ .{ "cells", 1 }, .{ "boxes", 1 }, .{ "whole", 2 }, .{ "named", 1 }, .{ "touched", 2 }, .{ "supply", 1 } };
    var state: std.heap.ArenaAllocator = .init(gpa);
    defer state.deinit();
    const a = state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var reports: [2][]const u8 = undefined;
    for (&reports, [_]bool{ false, true }) |*report, keeps_all| {
        const options: gpurify.RunOptions = .{ .checks = .{ .drc = true }, .reads_layout = keeps_all };
        var loaded = try loadFor(a, tmp.dir, copied_deck, &copied_cells, options, &.{});
        const layers = &loaded.deck.deck.layers;
        for ([_][]const u8{ "under", "cells", "boxes", "whole", "named", "touched", "supply" }) |name| {
            errdefer std.debug.print("{s}\n", .{name});
            try testing.expectEqual(!keeps_all, layers.useOf(layers.id(&loaded.strings, name).?) == .operand);
        }
        var why: gpurify.ExtractDiagnostic = .none;
        var extracted = try gpurify.extract(gpa, a, &loaded, &why);
        try gpurify.deriveByNet(a, &loaded, &extracted);
        var out: gpurify.Outputs = .{};
        _ = try gpurify.runChecks(gpa, a, &loaded, &extracted, options, &out);
        try testing.expectEqual(want.len, out.runs.items.len);
        for (want, out.runs.items) |w, run| {
            errdefer std.debug.print("{s}\n", .{w[0]});
            try testing.expectEqualStrings(w[0], loaded.strings.resolve(run.rule));
            try testing.expect(run.outcome == .ran);
            try testing.expectEqual(w[1], run.violations);
        }
        var text: std.Io.Writer.Allocating = .init(a);
        try gpurify.@"export".text.writeViolations(&text.writer, &loaded.strings, layers, loaded.grid, &out.violations, &out.waived);
        report.* = text.written();
    }
    try testing.expectEqualStrings(reports[1], reports[0]);
}

test "a run that reads a layer its load left out is refused by the layer's name" {
    // Oracle: construct-from-answer: the first layer in the deck's order
    // that DRC reads and the load for LVS, or for fewer rules, did not keep.
    const loads = [_]struct { checks: gpurify.Checks, rules: []const []const u8, layer: []const u8 }{
        .{ .checks = .{ .lvs = true }, .rules = &.{}, .layer = "by_drc" },
        .{ .checks = .{ .drc = true }, .rules = &.{"drc.w"}, .layer = "under_other" },
        // Made for `by_other` alone, and freed.
        .{ .checks = .{ .drc = true }, .rules = &.{ "drc.w", "other.w" }, .layer = "under_other" },
    };
    for (loads) |l| {
        var state: std.heap.ArenaAllocator = .init(gpa);
        defer state.deinit();
        const a = state.allocator();
        var tmp = testing.tmpDir(.{});
        defer tmp.cleanup();
        const loaded = try loadFor(a, tmp.dir, deck, &crossing, .{ .checks = l.checks }, l.rules);
        var why: gpurify.ExtractDiagnostic = .none;
        const extracted = try gpurify.extract(gpa, a, &loaded, &why);
        var out: gpurify.Outputs = .{};
        const summary = try gpurify.runChecks(gpa, a, &loaded, &extracted, .{ .checks = .{ .drc = true } }, &out);
        try testing.expectEqualStrings(
            try std.fmt.allocPrint(a, "the layout was loaded for other checks: derived layer `{s}`, which this run reads, was left out", .{l.layer}),
            summary.drc.refused,
        );
        try testing.expect(!summary.passed() and out.runs.items.len == 0);
    }
}

test "a well-antenna rule reads the finished nets past a layer the run left out" {
    // Oracle: by hand, the base layout of tests/check/erc/antenna_wells.zig:
    // a 1 um2 gate in one well, strapped to a junction in a well of 25 um2,
    // so the imbalance is 25: over a limit of 24 and under one of 26.
    // `spare`, on every net's poly and read by nothing, is not computed.
    const text =
        \\grid 1nm
        \\layer poly = gds(1, 0)
        \\layer diff = gds(2, 0)
        \\layer well = gds(3, 0)
        \\layer cont = gds(5, 0)
        \\layer met1 = gds(6, 0)
        \\layer gate = gds(7, 0)
        \\layer spare = poly.sized(5nm)
        \\connect conductors [diff, well, poly, met1]
        \\connect touch_within_layer
        \\connect via cont [diff, met1]
        \\connect via cont [poly, met1]
        \\device mos gate model "nfet" terminals [poly, diff, diff]
        \\rule over antenna_well(gate, well, diff; measure: imbalance, max_ratio: 24)
        \\rule under antenna_well(gate, well, diff; measure: imbalance, max_ratio: 26)
        \\
    ;
    var state: std.heap.ArenaAllocator = .init(gpa);
    defer state.deinit();
    const a = state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const cells = [_]gds.Structure{.{ .name = "TOP", .rects = &.{
        .{ 1, 0, .{ 0, 0, 1000, 3000 } },
        .{ 7, 0, .{ 0, 0, 1000, 1000 } },
        .{ 5, 0, .{ 400, 2500, 600, 2700 } },
        .{ 6, 0, .{ 300, 2400, 12500, 2800 } },
        .{ 3, 0, .{ 10000, 0, 15000, 5000 } },
        .{ 2, 0, .{ 11000, 2000, 13000, 3000 } },
        .{ 5, 0, .{ 11900, 2500, 12100, 2700 } },
        .{ 3, 0, .{ -1500, -1500, 2500, 3500 } },
    } }};
    const options: gpurify.RunOptions = .{ .checks = .{ .erc = true } };
    const loaded = try loadFor(a, tmp.dir, text, &cells, options, &.{});
    try testing.expect(loaded.store.isSkipped(loaded.deck.deck.layers.id(&loaded.strings, "spare").?));
    var why: gpurify.ExtractDiagnostic = .none;
    const extracted = try gpurify.extract(gpa, a, &loaded, &why);
    var out: gpurify.Outputs = .{};
    _ = try gpurify.runChecks(gpa, a, &loaded, &extracted, options, &out);
    var over: usize = 0;
    for (out.violations.rule.items) |rule| {
        const name = loaded.strings.resolve(rule);
        try testing.expect(!std.mem.eql(u8, name, "under"));
        over += @intFromBool(std.mem.eql(u8, name, "over"));
    }
    try testing.expectEqual(1, over);
}

test "a run that may read any layer has every one derived" {
    // Oracle: the options' own docs. Writing the layout out, keeping results
    // for the next run and weighing each rule by its layers' rows read
    // layers no selected rule names, `by_nothing` among them.
    const all: gpurify.RunOptions = .{ .checks = .{ .drc = true }, .reads_layout = true };
    const early: gpurify.RunOptions = .{ .checks = .{ .drc = true }, .early = .{ .budget = 1 } };
    for ([_]gpurify.RunOptions{ all, early }) |options| {
        var state: std.heap.ArenaAllocator = .init(gpa);
        defer state.deinit();
        var tmp = testing.tmpDir(.{});
        defer tmp.cleanup();
        const loaded = try loadFor(state.allocator(), tmp.dir, deck, &crossing, options, &.{});
        for (names) |name| try testing.expect(!loaded.store.isSkipped(loaded.deck.deck.layers.id(&loaded.strings, name).?));
    }
}

test "a file beside the layout names no layer, so the run leaves out what it does without it" {
    // Oracle: metamorphic: the same load without the file. Every input that
    // may be a file's path is a row, taken from `Inputs` itself, so one
    // added there does not compile here until its text is written, and
    // whether that text can name a layer the deck does not read is the
    // question to answer then (reads.zig walks the deck alone). A temporary
    // label names a conductor, `by_net` here: every run reads those.
    const texts = .{
        .intent = "{\"domains\":{\"core\":{\"voltage_mv\":1800}},\"supplies\":[{\"net\":\"by_nothing\",\"domain\":\"core\",\"role\":\"power\"}]}",
        .currents = "instance terminal avg em_avg rms peak\nby_nothing d 1e-6 1e-6 1e-6 1e-6\n",
        .power = "instance power\nby_nothing 1e-3\n",
        .vcd = "$timescale 1ns $end\n$enddefinitions $end\n",
        .windows = "instance start end\nby_nothing 0 1e-9\n",
        .short_labels = "by_nothing by_net 0.1 0.05\n",
    };
    const options: gpurify.RunOptions = .{ .checks = .{ .erc = true } };
    comptime var files = 0;
    inline for (@typeInfo(gpurify.Inputs).@"struct".field_names) |field| {
        if (@FieldType(gpurify.Inputs, field) != ?[]const u8) continue;
        files += 1;
        errdefer std.debug.print("{s}\n", .{field});
        var state: std.heap.ArenaAllocator = .init(gpa);
        defer state.deinit();
        const a = state.allocator();
        var tmp = testing.tmpDir(.{});
        defer tmp.cleanup();
        try tmp.dir.writeFile(io, .{ .sub_path = "beside", .data = @field(texts, field) });
        var beside: gpurify.Inputs = .{ .layout = "t.gds", .deck = "t.deck" };
        const without = try loadBeside(a, tmp.dir, deck, &crossing, options, &.{}, beside);
        @field(beside, field) = "beside";
        const with = try loadBeside(a, tmp.dir, deck, &crossing, options, &.{}, beside);
        for (names) |name| {
            const layer = with.deck.deck.layers.id(&with.strings, name).?;
            try testing.expectEqual(without.store.isSkipped(layer), with.store.isSkipped(layer));
        }
        try testing.expect(with.store.isSkipped(with.deck.deck.layers.id(&with.strings, "by_nothing").?));
    }
    comptime std.debug.assert(files == @typeInfo(@TypeOf(texts)).@"struct".field_names.len);
}
