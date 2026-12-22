//! Hierarchical ERC (report ids E43, S02; catalog ERC-I1) against the flat
//! run: the `.cell` kinds checked once per cell master and on the nets
//! traced across cell boundaries must give the flat report byte for byte.
//!
//! Contents:
//! - the differential over seeded random hierarchies (hier_lvs_gen.zig:
//!   arrays, every reflection and quarter turn, nets crossing cells)
//! - the replication relation: N more placements of a leaf add N times
//!   the leaf's own findings and change no other
//! - every ERC fixture with its shipped deck (tests/fixtures/erc,
//!   params.deck), flat against hierarchical, alone and placed in a parent
//!   at every reflection, a quarter turn and an array
//! - determinism over worker counts, the fallback to flat with its reason
//! - without the flat layout (every row `.cell`): the same differentials,
//!   the run leaving out the flat store, or building it with its reason
//! - `pub const rows`: the ERC rows the suites add to the generator's deck
//! - `pub const cell_rows`: the `.cell` kinds' rows alone
//! - `pub const Report = struct`, `pub fn runErc(a: Allocator, gds_bytes: []const u8, deck: []const u8, hierarchical: bool, threads: u16) !Report`

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const geom = @import("geom");
const gpurify = @import("gpurify");
const testgen = @import("testgen");
const gds = testgen.gds;
const paths = @import("paths");
const gen = @import("hier_lvs_gen.zig");
const gpa = testing.allocator;
const io = testing.io;
const Why = gpurify.hier_drc.need.Why;

/// Every `.cell` kind's rows, each measure of `fanout`, and one row the
/// table sends flat (`unconnected_pin`), after the generator's deck.
pub const rows = cell_rows ++ "rule pin unconnected_pin(met1)\n";

/// Every `.cell` kind's rows alone: a deck of them reads no flat layout.
pub const cell_rows =
    \\rule fg floating_gate(; labels_are_ports: false)
    \\rule fg.labels floating_gate(; labels_are_ports: true)
    \\rule fo.count fanout(; max: 1)
    \\rule fo.area fanout(; max_area: 0.2um2)
    \\rule fo.load fanout(; max_load: 1.5, weight_models: ["pmos"], weights: [2])
    \\
;

/// One ERC-only run's JSON report, and what the hierarchical path did.
pub const Report = struct {
    json: []const u8,
    flat_because: ?[]const u8,
    trace: gpurify.hier_erc.Trace,
    /// Load left out the flat store; else why it built it, and why ERC's
    /// rules could not be checked without it.
    flatless: bool,
    need: ?gpurify.hier_drc.need.Why,
    cells_because: ?[]const u8,
    extent: geom.Bbox,
    /// Findings per rule id, in the report's rule order.
    found: []const struct { []const u8, u32 },
};

/// `gds_bytes` checked by `deck`'s ERC rows, flat or hierarchical, on
/// `threads` workers; everything in `a`.
pub fn runErc(a: Allocator, gds_bytes: []const u8, deck: []const u8, hierarchical: bool, threads: u16) !Report {
    return runWith(a, gds_bytes, deck, hierarchical, threads, null);
}

// ---- tests ----

test "hierarchical ERC gives the flat report on seeded random hierarchies" {
    // Oracle: the flat run of the same layout (load flattens it, the flat
    // extraction traces every net), which never sees a cell. Each seed's
    // JSON report must match byte for byte; over the seeds both the cells'
    // own nets and the traced nets must find something, and each routed
    // rule must find something (no vacuous pass).
    var cell_findings: u64 = 0;
    var traced_findings: u64 = 0;
    var any: [5]bool = @splat(false);
    var instances: u64 = 0;
    for (0..12) |seed| {
        var arena_state: std.heap.ArenaAllocator = .init(gpa);
        defer arena_state.deinit();
        const a = arena_state.allocator();
        const design = try gen.generate(a, .{ .seed = seed });
        const bytes = try gen.layout(a, &design);
        const deck = try std.mem.concat(a, u8, &.{ gen.deck, rows });
        const flat = try runErc(a, bytes, deck, false, 1);
        const hier = try runErc(a, bytes, deck, true, 1);
        if (hier.flat_because) |why| std.debug.print("seed {d}: flat because {s}\n", .{ seed, why });
        try testing.expectEqual(null, hier.flat_because);
        try testing.expectEqualStrings(flat.json, hier.json);
        cell_findings += hier.trace.cell_findings;
        traced_findings += hier.trace.traced_findings;
        instances += hier.trace.instances;
        for (hier.found) |f| for ([_][]const u8{ "fg", "fg.labels", "fo.count", "fo.area", "fo.load" }, &any) |name, *seen| {
            if (std.mem.eql(u8, f[0], name) and f[1] > 0) seen.* = true;
        };
    }
    try testing.expect(cell_findings > 0);
    try testing.expect(traced_findings > 0);
    try testing.expect(instances > 12 * 4);
    for (any) |seen| try testing.expect(seen);
}

test "N more placements of a leaf add N times its own findings and change no other" {
    // Oracle: a metamorphic relation, independent of either path. A leaf
    // placed alone, far from everything and wired to nothing, holds every
    // net it draws; an array of N more such placements in the top adds N
    // times the findings the leaf alone has, rule by rule, and every finding
    // of the design without them stays at its place. Held on both paths.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const deck = try std.mem.concat(a, u8, &.{ gen.deck, rows });
    var design = try gen.generate(a, .{ .seed = 3 });
    const leaf = &design.cells[0];
    var alone: std.ArrayList(u8) = .empty;
    try gds.writeLibrary(a, &.{.{ .name = leaf.name, .rects = leaf.rects.items }}, &alone);
    const leaf_only = try runErc(a, alone.items, deck, false, 1);
    const base = try runErc(a, try gen.layout(a, &design), deck, false, 1);
    const n = 5;
    const top = &design.cells[design.cells.len - 1];
    try top.refs.append(a, .{ .cell = leaf.name, .at = .{ @intCast(top.box[2] + 10_000), 0 }, .array = .{ .cols = n, .rows = 1, .col_step = .{ 20_000, 0 }, .row_step = .{ 0, 20_000 } } });
    const bytes = try gen.layout(a, &design);
    // The leaf's findings of the `.cell` kinds: every one is on a net the
    // leaf closes, so the added placements' are cell findings.
    var leaf_cells: u32 = 0;
    for (leaf_only.found) |l| leaf_cells += if (std.mem.eql(u8, l[0], "pin")) 0 else l[1];
    for ([_]bool{ false, true }) |hierarchical| {
        const more = try runErc(a, bytes, deck, hierarchical, 1);
        try testing.expectEqual(null, more.flat_because);
        try testing.expectEqual(base.found.len, more.found.len);
        for (base.found, more.found, leaf_only.found) |b, m, l| {
            try testing.expectEqualStrings(b[0], m[0]);
            try testing.expectEqualStrings(b[0], l[0]);
            try testing.expectEqual(b[1] + n * l[1], m[1]);
        }
        if (hierarchical) try testing.expect(more.trace.cell_findings >= n * leaf_cells);
    }
    // Not vacuous: the leaf alone finds something of the `.cell` kinds.
    try testing.expect(leaf_cells > 0);
}

test "hierarchical ERC gives the same bytes on one worker and on four" {
    // Oracle: determinism; the walk and every table are in placement order,
    // so the worker count cannot reach the report.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const design = try gen.generate(a, .{ .seed = 7 });
    const bytes = try gen.layout(a, &design);
    const deck = try std.mem.concat(a, u8, &.{ gen.deck, rows });
    const one = try runErc(a, bytes, deck, true, 1);
    const four = try runErc(a, bytes, deck, true, 4);
    try testing.expectEqualStrings(one.json, four.json);
}

test "a deck whose nets cross every cell runs ERC flat, saying why, with the flat bytes" {
    // Oracle: hier_lvs.flatReason, the extraction's own list: a global
    // layer is one net across every cell, so no cell's net is closed; the
    // run says so and is the flat run.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const design = try gen.generate(a, .{ .seed = 1 });
    const bytes = try gen.layout(a, &design);
    const with_sub = try std.mem.replaceOwned(u8, a, gen.deck, "layer met2_label = gds(12, 5)\n", "layer met2_label = gds(12, 5)\nlayer sub = gds(60, 0)\n");
    const global = try std.mem.replaceOwned(u8, a, with_sub, "connect touch_within_layer\n", "connect touch_within_layer\nconnect global sub\n");
    const deck = try std.mem.concat(a, u8, &.{ global, rows });
    const flat = try runErc(a, bytes, deck, false, 1);
    const hier = try runErc(a, bytes, deck, true, 1);
    try testing.expectEqualStrings("the deck states a global layer, one net across every cell", hier.flat_because.?);
    try testing.expectEqualStrings(flat.json, hier.json);
    try testing.expectEqual(0, hier.trace.cells);
}

test "every ERC fixture gives the flat report hierarchically under its deck" {
    // Oracle: the flat run of each fixture of tests/fixtures/erc under
    // tests/fixtures/params.deck, the deck their goldens run. Byte-equal
    // JSON; not vacuous: the floating-gate fixture's finding comes from the
    // hierarchical path, and no fixture falls back to flat.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var root = try std.Io.Dir.cwd().openDir(io, paths.root, .{});
    defer root.close(io);
    const deck = try root.readFileAlloc(io, "tests/fixtures/params.deck", a, .limited(1 << 20));
    var dir = try root.openDir(io, "tests/fixtures/erc", .{ .iterate = true });
    defer dir.close(io);
    var names: std.ArrayList([]const u8) = .empty;
    var it = dir.iterate();
    while (try it.next(io)) |entry| if (std.mem.endsWith(u8, entry.name, ".gds")) try names.append(a, try a.dupe(u8, entry.name));
    std.mem.sort([]const u8, names.items, {}, lessName);
    try testing.expect(names.items.len >= 30);
    var float_gate_alone: u64 = 0;
    var float_gate_placed: u64 = 0;
    for (names.items) |name| {
        const alone = try dir.readFileAlloc(io, name, a, .limited(1 << 24));
        for ([_][]const u8{ alone, try placedFour(a, alone) }, 0..) |bytes, wrapped| {
            const flat = try runErc(a, bytes, deck, false, 1);
            const hier = try runErc(a, bytes, deck, true, 1);
            if (hier.flat_because) |why| std.debug.print("{s} (placed: {d}): flat because {s}\n", .{ name, wrapped, why });
            try testing.expectEqual(null, hier.flat_because);
            testing.expectEqualStrings(flat.json, hier.json) catch |err| {
                std.debug.print("fixture {s} (placed: {d})\n", .{ name, wrapped });
                return err;
            };
            if (!std.mem.eql(u8, name, "ERC_FLOAT_GATE.gds")) continue;
            if (wrapped == 0) float_gate_alone = hier.trace.cell_findings + hier.trace.traced_findings;
            if (wrapped == 1) float_gate_placed = hier.trace.cell_findings;
        }
    }
    // The fixture's one floating gate, then once per placement (seven:
    // three single placements and a 2 x 2 array), all from the cell.
    try testing.expectEqual(1, float_gate_alone);
    try testing.expectEqual(7, float_gate_placed);
}

test "without the flat layout, hierarchical ERC gives the flat report on seeded random hierarchies" {
    // Oracle: the flat run of the same layout, as above, byte for byte. A
    // deck of `.cell` rows alone, its top labels bound to no net: load
    // leaves out the flat store, or builds it saying why where the cells
    // cannot give flat ids without it (placements the extraction expands).
    // Not vacuous: both happen over the seeds, each rule finds something
    // without the flat store, and the hierarchy's die is the flat store's.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const unlabelled = try std.mem.replaceOwned(u8, a, gen.deck, "connect label met2_label names met2\n", "");
    const deck = try std.mem.concat(a, u8, &.{ unlabelled, cell_rows });
    var flatless: u32 = 0;
    var built: u32 = 0;
    var any: [5]bool = @splat(false);
    for (0..12) |seed| {
        // A third of the seeds overlap placements, which the extraction
        // expands: those build the store.
        const design = try gen.generate(a, .{ .seed = seed, .overlaps = seed % 3 == 0 });
        const bytes = try gen.layout(a, &design);
        const flat = try runErc(a, bytes, deck, false, 1);
        const hier = try runErc(a, bytes, deck, true, 1);
        try testing.expect(!flat.flatless);
        try testing.expectEqualStrings(flat.json, hier.json);
        try testing.expectEqual(null, hier.flat_because);
        if (hier.flatless) {
            flatless += 1;
            try testing.expectEqual(flat.extent, hier.extent);
            for (hier.found) |f| for ([_][]const u8{ "fg", "fg.labels", "fo.count", "fo.area", "fo.load" }, &any) |name, *seen| {
                if (std.mem.eql(u8, f[0], name) and f[1] > 0) seen.* = true;
            };
        } else {
            built += 1;
            if (hier.need.? != .erc_cells) std.debug.print("seed {d}: flat store built: {any}\n", .{ seed, hier.need });
            try testing.expectEqual(Why.erc_cells, hier.need.?);
            try testing.expect(hier.cells_because != null);
        }
    }
    try testing.expect(flatless > 0);
    try testing.expect(built > 0);
    for (any) |seen| try testing.expect(seen);
}

test "without the flat layout, every ERC fixture gives the flat report under its deck's cell rows" {
    // Oracle: the flat run of each fixture of tests/fixtures/erc under
    // tests/fixtures/params.deck's layers and connectivity with its
    // `floating_gate` row and a `fanout` row, byte for byte, alone and
    // placed four ways. Not vacuous: the placed fixtures leave out the flat
    // store (their labels sit below the top), the floating gate is found
    // at each of its seven placements, and the die is the flat store's.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var root = try std.Io.Dir.cwd().openDir(io, paths.root, .{});
    defer root.close(io);
    const params = try root.readFileAlloc(io, "tests/fixtures/params.deck", a, .limited(1 << 20));
    var deck: std.ArrayList(u8) = .empty;
    var lines = std.mem.splitScalar(u8, params, '\n');
    while (lines.next()) |line| if (!std.mem.startsWith(u8, line, "rule ") or std.mem.indexOf(u8, line, "floating_gate(") != null) {
        try deck.appendSlice(a, line);
        try deck.append(a, '\n');
    };
    try deck.appendSlice(a, "rule fo.count fanout(; max: 1)\n");
    var dir = try root.openDir(io, "tests/fixtures/erc", .{ .iterate = true });
    defer dir.close(io);
    var names: std.ArrayList([]const u8) = .empty;
    var it = dir.iterate();
    while (try it.next(io)) |entry| if (std.mem.endsWith(u8, entry.name, ".gds")) try names.append(a, try a.dupe(u8, entry.name));
    std.mem.sort([]const u8, names.items, {}, lessName);
    try testing.expect(names.items.len >= 30);
    var placed_flatless: u32 = 0;
    var float_gate_placed: u64 = 0;
    for (names.items) |name| {
        const alone = try dir.readFileAlloc(io, name, a, .limited(1 << 24));
        for ([_][]const u8{ alone, try placedFour(a, alone) }, 0..) |bytes, wrapped| {
            const flat = try runErc(a, bytes, deck.items, false, 1);
            const hier = try runErc(a, bytes, deck.items, true, 1);
            testing.expectEqualStrings(flat.json, hier.json) catch |err| {
                std.debug.print("fixture {s} (placed: {d})\n", .{ name, wrapped });
                return err;
            };
            if (hier.flatless) try testing.expectEqual(flat.extent, hier.extent);
            if (wrapped == 1 and hier.flatless) placed_flatless += 1;
            if (wrapped == 1 and !hier.flatless) std.debug.print("{s} placed: flat store built: {any} {?s}\n", .{ name, hier.need, hier.cells_because });
            if (wrapped == 1 and std.mem.eql(u8, name, "ERC_FLOAT_GATE.gds")) {
                try testing.expect(hier.flatless);
                float_gate_placed = hier.trace.cell_findings;
            }
        }
    }
    try testing.expectEqual(names.items.len, placed_flatless);
    try testing.expectEqual(7, float_gate_placed);
}

test "without the flat layout, a channel that conducts in a cell fails the run as the flat run does" {
    // Oracle: the flat extraction's guard (check/topology/channel.zig): a
    // MOS marker over its source/drain conductor refuses the flat run. The
    // hierarchical run, which would leave out the flat store, must refuse
    // it the same way, and both refuse nothing once the conductor is
    // derived with the channel taken out.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var bytes: std.ArrayList(u8) = .empty;
    try gds.writeLibrary(a, &.{
        .{ .name = "LEAF", .rects = &.{ .{ 1, 0, .{ 0, 0, 300, 100 } }, .{ 2, 0, .{ 100, -50, 200, 150 } } } },
        .{ .name = "TOP", .refs = &.{ .{ .cell = "LEAF" }, .{ .cell = "LEAF", .at = .{ 1000, 0 } } } },
    }, &bytes);
    const head =
        \\grid 1nm
        \\layer diff = gds(1, 0)
        \\layer poly = gds(2, 0)
        \\layer gate = poly and diff
        \\layer sd = diff not poly
        \\
    ;
    const rules = "rule fg floating_gate(; labels_are_ports: false)\nrule fo fanout(; max: 1)\n";
    const conducts = head ++ "connect conductors [diff, poly]\ndevice mos gate model \"n\" terminals [poly, diff, diff]\n" ++ rules;
    try testing.expectError(error.ConductingChannel, runErc(a, bytes.items, conducts, false, 1));
    try testing.expectError(error.ConductingChannel, runErc(a, bytes.items, conducts, true, 1));
    const derived = head ++ "connect conductors [sd, poly]\ndevice mos gate model \"n\" terminals [poly, sd, sd]\n" ++ rules;
    const flat = try runErc(a, bytes.items, derived, false, 1);
    const hier = try runErc(a, bytes.items, derived, true, 1);
    try testing.expect(hier.flatless);
    try testing.expectEqualStrings(flat.json, hier.json);
}

test "a design-intent file makes hierarchical ERC build the flat layout, with the flat findings" {
    // Oracle: hier_drc/need.zig's condition: intent binds to the flat
    // layout's nets (its supplies, a short between labelled nets), so a
    // hierarchical run given one builds the flat layout for `erc_inputs`,
    // where the same run without it leaves it out; both report the flat
    // run's bytes.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const unlabelled = try std.mem.replaceOwned(u8, a, gen.deck, "connect label met2_label names met2\n", "");
    const deck = try std.mem.concat(a, u8, &.{ unlabelled, cell_rows });
    const design = try gen.generate(a, .{ .seed = 1, .overlaps = false });
    const bytes = try gen.layout(a, &design);
    const intent =
        \\{"domains":{"d":{"voltage_mv":1800}},
        \\ "supplies":[{"net":"VDD","domain":"d","role":"power"},{"net":"VSS","domain":"d","role":"ground"}]}
    ;
    const without = try runWith(a, bytes, deck, true, 1, null);
    try testing.expect(without.flatless);
    const flat = try runWith(a, bytes, deck, false, 1, intent);
    const hier = try runWith(a, bytes, deck, true, 1, intent);
    try testing.expect(!hier.flatless);
    try testing.expectEqual(Why.erc_inputs, hier.need.?);
    try testing.expectEqualStrings(flat.json, hier.json);
}

/// `runErc`, with a design-intent file's text when given (`i.json`).
fn runWith(a: Allocator, gds_bytes: []const u8, deck: []const u8, hierarchical: bool, threads: u16, intent: ?[]const u8) !Report {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "t.gds", .data = gds_bytes });
    try tmp.dir.writeFile(io, .{ .sub_path = "t.deck", .data = deck });
    var inputs: gpurify.Inputs = .{ .layout = "t.gds", .deck = "t.deck" };
    if (intent) |text| {
        try tmp.dir.writeFile(io, .{ .sub_path = "i.json", .data = text });
        inputs.intent = "i.json";
    }
    var diag: gpurify.RunDiagnostic = .{};
    const options: gpurify.RunOptions = .{ .checks = .{ .erc = true }, .erc_mode = if (hierarchical) .hierarchical else .flat, .device = .{ .backend = .cpu, .min_work = .never, .threads = threads } };
    const r = try gpurify.run(gpa, a, io, tmp.dir, inputs, options, &.{}, &diag);
    if (r.loaded.hierarchy != null) try testing.expectEqual(0, r.loaded.store.polyCount());
    const header: gpurify.@"export".Header = .{ .tool_version = "0.1.0", .deck_path = "t.deck", .layout_path = "t.gds" };
    var out: std.Io.Writer.Allocating = .init(a);
    try gpurify.@"export".json.writeReport(&out.writer, &header, &r.loaded.strings, &r.loaded.deck.deck.layers, r.loaded.grid, &r.outputs.violations, &r.outputs.waived, r.outputs.runs.items, r.outputs.run_domain.items, r.outputs.refusals.items, r.summary);
    var found: std.ArrayList(struct { []const u8, u32 }) = .empty;
    for (r.outputs.runs.items) |run| try found.append(a, .{ r.loaded.strings.resolve(run.rule), run.violations });
    return .{
        .json = out.written(),
        .flat_because = r.outputs.erc_flat_because,
        .trace = r.outputs.erc_trace,
        .flatless = r.loaded.hierarchy != null,
        .need = if (r.loaded.flat_need) |n| n.why else null,
        .cells_because = r.loaded.erc_cells_because,
        .extent = gpurify.designExtent(&r.loaded),
        .found = found.items,
    };
}

/// `gds` (one top cell) with a parent placing that cell three times (as
/// drawn, reflected, a quarter turn) and as a 2 x 2 array, far enough
/// apart that no two placements interact.
fn placedFour(a: Allocator, bytes: []const u8) ![]const u8 {
    // The records up to ENDLIB, the cell's name and its farthest
    // coordinate from the origin, which bounds it under every turn.
    var end: usize = 0;
    var name: []const u8 = "";
    var reach: i64 = 0;
    while (end + 4 <= bytes.len) {
        const len = std.mem.readInt(u16, bytes[end..][0..2], .big);
        const tag = std.mem.readInt(u16, bytes[end + 2 ..][0..2], .big);
        if (tag == 0x0400) break;
        try testing.expect(len >= 4);
        if (tag == 0x0606 and name.len == 0) name = std.mem.trimEnd(u8, bytes[end + 4 .. end + len], "\x00");
        if (tag == 0x1003) {
            var at = end + 4;
            while (at + 4 <= end + len) : (at += 4) reach = @max(reach, @abs(std.mem.readInt(i32, bytes[at..][0..4], .big)));
        }
        end += len;
    }
    try testing.expect(name.len > 0 and reach > 0);
    // Apart by twice that and a margin: no two placements interact.
    const step: i32 = @intCast(2 * reach + 2000);
    var top: std.ArrayList(u8) = .empty;
    try gds.writeLibrary(a, &.{.{ .name = "WRAP", .refs = &.{
        .{ .cell = name },
        .{ .cell = name, .reflect = true, .at = .{ step, 0 } },
        .{ .cell = name, .quarter_turns = 1, .at = .{ 2 * step, 0 } },
        .{ .cell = name, .at = .{ 0, step }, .array = .{ .cols = 2, .rows = 2, .col_step = .{ step, 0 }, .row_step = .{ 0, step } } },
    } }}, &top);
    // The parent's structure: from its BGNSTR on, ENDLIB included.
    var at: usize = 0;
    while (std.mem.readInt(u16, top.items[at + 2 ..][0..2], .big) != 0x0502) at += std.mem.readInt(u16, top.items[at..][0..2], .big);
    return std.mem.concat(a, u8, &.{ bytes[0..end], top.items[at..] });
}

fn lessName(_: void, x: []const u8, y: []const u8) bool {
    return std.mem.order(u8, x, y) == .lt;
}
