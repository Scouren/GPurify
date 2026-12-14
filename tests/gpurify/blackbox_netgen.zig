//! GPurify's black boxes and swappable cell pins against Netgen 1.5's
//! (report ids L29, L26; catalog LVS-033, LVS-030) on the black-box
//! fixtures of lvs_boxes.zig and lvs_box_cells.zig. GPurify runs the
//! fixture; Netgen compares the same reference with a layout netlist
//! GPurify writes hierarchically: the devices its comparison kept as `M`
//! cards of `TOP`, and each boxed placement an `X` call of an empty
//! subcircuit of the cell's name whose pins are the cell's own labels, on
//! the nets they sit on. Netgen's setup states each `lvs blackbox` side as
//! `model {<file> <cell>} blackbox` and each `lvs swappable` row as
//! `permute` of its pins on both circuits. Netgen reads a netlist, so which
//! devices a box holds is GPurify's (membership is not compared here); its
//! pins are the labels, so a pin GPurify finds unlabelled is one Netgen has
//! not. Per case, held to the ledger `tests/xcheck/netgen_boxes.tsv`, keyed
//! `<fixture> verdict -`: 1 match, 2 mismatch, Netgen's a match when its
//! top cell's netlists match. Built only with `-Dcomparison-tests=true`; a
//! missing `netgen` fails.
//!
//! Contents: tests only.

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const testing = std.testing;
const paths = @import("paths");
const gpurify = @import("gpurify");
const oracle = @import("testgen").oracle;
const values = @import("../foundry/values.zig");
const Problems = @import("../foundry/ledger.zig").Problems;
const harness = @import("harness.zig");
const Fixture = harness.Fixture;
const netgen = @import("netgen.zig");
const box_cells = @import("lvs_box_cells.zig");
const lvs_boxes = @import("lvs_boxes.zig");
const gpa = testing.allocator;
const io = testing.io;

/// Netgen's setup before the boxes: S/D permutation, `w` and `l` at 2 %.
const setup =
    \\permute default
    \\property default
    \\foreach model {nmos pmos} {
    \\  foreach side {-circuit1 -circuit2} {
    \\    catch {property "$side $model" tolerance {w 0.02} {l 0.02}}
    \\  }
    \\}
    \\
;

/// Bound on the fixtures read (there are about 30).
const max_cases = 64;

// ---- private ----

/// One run of a fixture with its LVS report.
fn runReport(arena: Allocator, f: *const Fixture) !gpurify.Run {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "fixture.deck", .data = f.deck });
    try tmp.dir.writeFile(io, .{ .sub_path = "fixture.gds", .data = try harness.written(arena, f.deck, &f.layout) });
    try tmp.dir.writeFile(io, .{ .sub_path = "ref.spice", .data = f.reference.? });
    const inputs: gpurify.Inputs = .{ .layout = "fixture.gds", .deck = "fixture.deck", .reference = &.{"ref.spice"} };
    var diag: gpurify.RunDiagnostic = .{};
    return gpurify.run(gpa, arena, io, tmp.dir, inputs, .{ .checks = .{ .lvs = true }, .lvs_report = true }, &.{}, &diag);
}

/// The layout as Netgen reads it (the module doc): nets by their first
/// label, else `n<id>`; each kept MOS `M<k> d g s bulk model w l`; each box
/// `X<b>` of its cell, the cell an empty subcircuit of its label names.
fn layoutSpice(a: Allocator, run: *const gpurify.Run) ![]const u8 {
    var out: std.Io.Writer.Allocating = .init(a);
    const w = &out.writer;
    const strings = &run.loaded.strings;
    const p = &run.loaded.provenance;
    const nets = run.extracted.nets.netCount();
    const names = try a.alloc([]const u8, nets);
    for (names, 0..) |*n, i| {
        const id: @import("check").topology.NetId = @fromBackingInt(@intCast(i));
        n.* = if (run.extracted.ports.nameOf(id)) |s| strings.resolve(s) else try a.print("n{d}", .{i});
    }
    // Each boxed cell once, its pins its first placement's label names.
    var calls: std.Io.Writer.Allocating = .init(a);
    var defined: std.ArrayList(@import("geom").StrId) = .empty;
    for (p.box_cell.items, 0..) |cell, b| {
        var pins: std.ArrayList([]const u8) = .empty;
        var on: std.ArrayList([]const u8) = .empty;
        for (p.box_pins.items) |pin| {
            if (pin.box != b) continue;
            const name = strings.resolve(pin.name);
            if (for (pins.items) |seen| (if (std.mem.eql(u8, seen, name)) break true) else false) continue;
            try pins.append(a, name);
            try on.append(a, names[@backingInt(run.extracted.nets.netOf(pin.poly))]);
        }
        if (std.mem.indexOfScalar(@import("geom").StrId, defined.items, cell) == null) {
            try defined.append(a, cell);
            try w.print(".subckt {s} {s}\n.ends\n", .{ strings.resolve(cell), try std.mem.join(a, " ", pins.items) });
        }
        try calls.writer.print("X{d} {s} {s}\n", .{ b, try std.mem.join(a, " ", on.items), strings.resolve(cell) });
    }
    try w.writeAll(".subckt TOP\n");
    const d = &run.extracted.devices;
    const per_um: f64 = @floatFromInt(run.loaded.grid.dbu_per_um);
    const origin = &run.outputs.lvs_report.?.origin;
    for (origin.device) |k| {
        if (k == gpurify.lvs_result.pairs.none) continue;
        const id: @import("check").topology.DeviceId = @fromBackingInt(k);
        const t = d.terminalsOf(id);
        var role: [3][]const u8 = undefined;
        for (t.nets, t.roles) |net, r| switch (r) {
            .drain => role[0] = names[@backingInt(net)],
            .gate => role[1] = names[@backingInt(net)],
            .source => role[2] = names[@backingInt(net)],
            else => return error.TestUnsupportedDevice,
        };
        try w.print("M{d} {s} {s} {s} {s} {s}", .{ k, role[0], role[1], role[2], netgen.bulk, strings.resolve(d.model.items[k]) });
        const m = d.paramsOf(id);
        for (m.names, m.measures) |name, v| switch (name) {
            .width, .length => try w.print(" {s}={d}u", .{ if (name == .width) "w" else "l", @as(f64, @floatFromInt(v.length)) / per_um }),
            else => {},
        };
        try w.writeByte('\n');
    }
    try w.print("{s}.ends TOP\n", .{calls.written()});
    return out.written();
}

/// The setup's black-box and permute lines from the fixture's deck.
fn boxLines(a: Allocator, deck: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var lines = std.mem.splitScalar(u8, deck, '\n');
    var budget: u32 = 1 << 16;
    while (lines.next()) |line| : (budget -= 1) {
        assert(budget > 0);
        var words = std.mem.tokenizeScalar(u8, line, ' ');
        if (!std.mem.eql(u8, words.next() orelse continue, "lvs")) continue;
        const what = words.next() orelse continue;
        const cell = std.mem.trim(u8, words.next() orelse continue, "\"");
        if (std.mem.eql(u8, what, "blackbox")) {
            const side = words.next() orelse "both";
            if (!std.mem.eql(u8, side, "reference")) try out.print(a, "model {{lay.spice {s}}} blackbox\n", .{cell});
            if (!std.mem.eql(u8, side, "layout")) try out.print(a, "model {{ref.spice {s}}} blackbox\n", .{cell});
        } else if (std.mem.eql(u8, what, "swappable")) {
            const first = words.next() orelse return error.TestBadSwappable;
            while (words.next()) |pin| for ([_][]const u8{ "-circuit1", "-circuit2" }) |side| {
                try out.print(a, "permute \"{s} {s}\" {s} {s}\n", .{ side, cell, first, pin });
            };
        }
    }
    return out.items;
}

test "netgen: every black-box fixture's verdict against Netgen's" {
    // Oracle: Netgen 1.5 comparing the hierarchical layout netlist GPurify
    // writes with the same reference under the deck's boxes and swappable
    // pins (the module doc), case by case of tests/xcheck/netgen_boxes.tsv.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var root = try std.Io.Dir.cwd().openDir(io, paths.root, .{});
    defer root.close(io);
    const rel = "tests/xcheck/netgen_boxes.tsv";
    var problems: Problems = .empty;
    const rows = try values.read(a, rel, try root.readFileAlloc(io, rel, a, .unlimited), &problems);
    var fixtures: std.ArrayList(Fixture) = .empty;
    try lvs_boxes.fixturesInto(a, .merge, &fixtures);
    try box_cells.fixturesInto(a, &fixtures);
    assert(fixtures.items.len <= max_cases);
    var measured: std.ArrayList(values.Measured) = .empty;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    for (fixtures.items) |*f| {
        // The black-box cases only; each one GPurify compares.
        if (std.mem.indexOf(u8, f.name, "lvs/blackbox/") == null) continue;
        const run = try runReport(a, f);
        const ours = if (run.outputs.lvs) |t| t.verdict == .match else return error.TestNotCompared;
        try tmp.dir.writeFile(io, .{ .sub_path = "lay.spice", .data = try layoutSpice(a, &run) });
        try tmp.dir.writeFile(io, .{ .sub_path = "ref.spice", .data = try netgen.bulkTied(a, f.reference.?) });
        try tmp.dir.writeFile(io, .{ .sub_path = "setup.tcl", .data = try a.print("{s}{s}", .{ setup, try boxLines(a, f.deck) }) });
        var odiag: oracle.Diagnostic = .{};
        _ = try oracle.run(a, io, tmp.dir, &.{ "netgen", "-batch", "lvs", "lay.spice TOP", "ref.spice TOP", "setup.tcl", "out.txt" }, 600, &odiag);
        const summary = try tmp.dir.readFileAlloc(io, "out.txt", a, .unlimited);
        const theirs = netgen.matchOf(summary) catch |err| {
            std.debug.print("{s}: Netgen's comparison has no verdict:\n{s}\n", .{ f.name, summary });
            return err;
        };
        const key = try a.print("{s} verdict -", .{f.name["lvs/blackbox/".len..]});
        std.debug.print("{s:<40} netgen {d} ours {d}\n", .{ key, @as(u8, if (theirs) 1 else 2), @as(u8, if (ours) 1 else 2) });
        try measured.append(a, .{ .key = key, .want = if (theirs) 1 else 2, .tolerance = 1e-9, .got = .{ .value = if (ours) 1 else 2 } });
    }
    try values.judgeInto(a, rel, rows, measured.items, &problems);
    for (problems.items) |p| std.debug.print("{s}\n", .{p});
    try testing.expectEqualDeep(@as([]const []const u8, &.{}), problems.items);
}
