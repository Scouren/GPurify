//! The memory of the ERC stage. Antenna rows hold each layer's figures and
//! each etch stage's nets once between them and give them back, and the
//! supply networks are built where memory is given back, so the stage's peak follows the layout and not the length
//! of the deck. Measured with an allocator that counts bytes, on the synthetic
//! benchmark layout.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const check = @import("check");
const gpurify = @import("gpurify");
const testgen = @import("testgen");
const synth = testgen.synth;
const Counting = testgen.Counting;
const io = testing.io;

/// The benchmark layout's layers, m1 the one conductor.
const bare =
    \\grid 1nm
    \\layer m1 = gds(1, 0)
    \\layer v1 = gds(2, 0)
    \\layer boundary = gds(3, 0)
    \\connect conductors [m1]
    \\connect touch_within_layer
    \\
;

/// `bare` with m1's sheet resistance, so ERC builds the resistor networks.
const head = bare ++ "pex m1 thickness 100nm height 100nm sheet 1ohm area_cap 0aF/um2 fringe_cap 0aF/um\n";

/// The 20,000-shape synthetic layout under `deck`, loaded and extracted.
const Design = struct {
    loaded: gpurify.Loaded,
    extracted: gpurify.Extracted,

    fn of(arena: Allocator, deck: []const u8) !Design {
        const s = try synth.generate(arena, .{ .seed = 1, .shapes = 20_000 });
        var tmp = testing.tmpDir(.{});
        defer tmp.cleanup();
        try tmp.dir.writeFile(io, .{ .sub_path = "synth.deck", .data = deck });
        var bytes: std.ArrayList(u8) = .empty;
        try synth.writeGds(arena, &s, &bytes);
        var d: Design = undefined;
        var diag: gpurify.LoadDiagnostic = .{};
        d.loaded = try gpurify.loadBytes(testing.allocator, arena, io, tmp.dir, .{ .layout = "synth.gds", .deck = "synth.deck" }, bytes.items, &.{}, &diag);
        var ediag: gpurify.ExtractDiagnostic = .none;
        d.extracted = try gpurify.extract(testing.allocator, arena, &d.loaded, &ediag);
        return d;
    }
};

/// What the ERC stage of a run holds: the peak bytes through `runChecks`'s
/// `gpa`, and the layout's polygons.
const Held = struct { peak: usize, polys: usize };

/// What `erc.check` asks of each allocator: the peak and every byte asked
/// in `work`, and every byte asked of `gpa`, which an arena keeps.
const Asked = struct { work_peak: usize, work: usize, kept: usize, polys: usize };

// ---- private ----

/// One antenna row under `id`: v1 as the gate layer, m1 collecting. The
/// limit is out of reach, so a row adds no finding.
fn row(comptime id: []const u8) []const u8 {
    return "rule " ++ id ++ " antenna(v1, m1; max_ratio: 1e9, sidewall: none, diode: none, diode_area: none, diode_min: none)\n";
}

fn ercPeak(deck: []const u8) !Held {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const d: Design = try .of(arena, deck);
    var counting: Counting = .{ .child = testing.allocator };
    var out: gpurify.Outputs = .{};
    const summary = try gpurify.runChecks(counting.allocator(), arena, &d.loaded, &d.extracted, .{ .checks = .{ .erc = true } }, &out);
    try testing.expectEqual(0, counting.live);
    try testing.expectEqual(0, summary.rules_skipped);
    return .{ .peak = counting.peak, .polys = d.loaded.store.polyCount() };
}

fn askedOf(deck: []const u8) !Asked {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const d: Design = try .of(arena_state.allocator(), deck);
    const c = &d.loaded.deck.deck;
    var work: Counting = .{ .child = testing.allocator };
    var kept: Counting = .{ .child = testing.allocator };
    const gpa = kept.allocator();
    var out: check.report.Violations = .{};
    defer out.deinit(gpa);
    var runs: std.ArrayList(check.report.RuleRun) = .empty;
    defer runs.deinit(gpa);
    try check.erc.check(work.allocator(), gpa, &d.loaded.deck.erc, .{
        .design = .{ .store = &d.loaded.store, .nets = &d.extracted.nets, .devices = &d.extracted.devices },
        .ports = &d.extracted.ports,
        .intent = null,
        .process = .{ .grid = d.loaded.grid, .stack = &c.stack, .connectivity = &c.connectivity, .bridged = &.{} },
        .die = .{ .xlo = 0, .ylo = 0, .xhi = 1, .yhi = 1 },
        .temperature = null,
        .strings = &d.loaded.strings,
    }, &out, &runs);
    try testing.expectEqual(0, work.live);
    return .{ .work_peak = work.peak, .work = work.asked, .kept = kept.asked, .polys = d.loaded.store.polyCount() };
}

test "seven more antenna rows do not raise the ERC stage's peak memory" {
    // Oracle: a count of live bytes, not RSS. The same row once and then
    // eight times under eight names: the later runs need nothing the first
    // did not. Each cuts both layers into rectangles, at least one of 32
    // bytes a polygon, so one row's rectangles kept past it already pass the
    // bound of 32 bytes a polygon.
    const once = try ercPeak(head ++ comptime row("a"));
    const eight = try ercPeak(head ++ comptime (row("a") ++ row("b") ++ row("c") ++ row("d") ++ row("e") ++ row("f") ++ row("g") ++ row("h")));
    try testing.expect(once.polys >= 10_000);
    try testing.expect(eight.peak <= once.peak + 32 * once.polys);
}

test "ERC builds the resistor networks where memory is given back" {
    // Oracle: a count of bytes asked, not RSS. Without m1's sheet resistance
    // the networks are refused before any shape is read, and nothing else
    // here reads it: what ERC asks of the allocator that may be an arena is
    // the same whether it builds them or not. The other allocator shows
    // that it did build them, with a word a polygon at the least.
    const rule = "rule fan fanout(; max: 1000)\n";
    const refused = try askedOf(bare ++ rule);
    const built = try askedOf(head ++ rule);
    try testing.expect(built.work_peak >= refused.work_peak + 4 * built.polys);
    try testing.expectEqual(refused.kept, built.kept);
}

test "antenna rows over the same layers merge them and trace their nets once" {
    // Oracle: a count of bytes asked, not time. The first row merges both
    // layers and traces the nets of its etch stage; the same row seven times
    // more has all of that at hand. Were each to do it again, the eight
    // would ask eight times what one does.
    const once = try askedOf(bare ++ comptime row("a"));
    const eight = try askedOf(bare ++ comptime (row("a") ++ row("b") ++ row("c") ++ row("d") ++ row("e") ++ row("f") ++ row("g") ++ row("h")));
    try testing.expect(eight.work < 2 * once.work);
}
