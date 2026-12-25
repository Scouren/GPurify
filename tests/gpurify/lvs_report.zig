//! The structured LVS report (catalog LVS-080, LVS-081; gap reports L31,
//! L32): its counts per model and law, and fix-once grouping of a
//! hierarchical reference's discrepancies by cell. Each fixture is drawn
//! flat by the LVS circuit drawer; the reference is written here, with
//! subcircuits where the test is about cells.
//!
//! Contents:
//! - `pub const three_cell`: the failing three-cell design the reference page shows:
//!   `inv_names`, `pass_names`, `top_names`, `Placed`, `flat`, `layout`, `hierarchical`, `flatReference`
//! - `pub fn runReport(arena, deck, layout, reference, mode) !gpurify.Run`
//! - tests: counts against a walk of the drawn circuit, fix once against
//!   the flat reference's report, the report's sections and bytes, early
//!   LVS's three cases, a comparison without a device

const std = @import("std");
const Allocator = std.mem.Allocator;
const testing = std.testing;
const gpurify = @import("gpurify");
const lvs = @import("check").lvs;
const lvs_result = gpurify.lvs_result;
const places = lvs_result.places;
const harness = @import("harness.zig");
const Layout = harness.Layout;
const circuit = @import("lvs_circuit.zig");
const boxes = @import("lvs_boxes.zig");
const Dev = circuit.Dev;
const Circuit = circuit.Circuit;
const gpa = testing.allocator;
const io = testing.io;

/// The three-cell design: `TOP` places `INV` twice (`X1`, `X2`) and
/// `PASS` once (`X3`). Nets of `TOP`: a, b, c, vss, vdd, en.
pub const three_cell = struct {
    pub const inv_names = [_][]const u8{ "in", "out", "vss", "vdd" };
    pub const pass_names = [_][]const u8{ "en", "a", "b" };
    pub const top_names = [_][]const u8{ "a", "b", "c", "vss", "vdd", "en" };
    /// Each flat device: its placement, its name in its cell, and where
    /// it lands in `TOP` (gate, source, drain).
    pub const Placed = struct { path: []const u8, name: []const u8, dev: Dev };

    /// The flat devices, `inv_w` the reference INV's nmos width and
    /// `x1_p_w` the width drawn for X1's pmos.
    pub fn flat(inv_n_w: i64, x1_p_w: i64) [5]Placed {
        return .{
            .{ .path = "X1", .name = "M0", .dev = Dev.mos(.n, 0, 3, 1).sized(inv_n_w, 150) },
            .{ .path = "X1", .name = "M1", .dev = Dev.mos(.p, 0, 4, 1).sized(x1_p_w, 150) },
            .{ .path = "X2", .name = "M0", .dev = Dev.mos(.n, 1, 3, 2).sized(inv_n_w, 150) },
            .{ .path = "X2", .name = "M1", .dev = Dev.mos(.p, 1, 4, 2) },
            .{ .path = "X3", .name = "M0", .dev = Dev.mos(.n, 5, 2, 0) },
        };
    }

    /// The layout as drawn: every device of `flat(1000, x1_p_w)` but
    /// those `drop` names by placement.
    pub fn layout(arena: Allocator, x1_p_w: i64, drop: ?[]const u8) !Layout {
        var devs: std.ArrayList(Dev) = .empty;
        for (flat(1000, x1_p_w)) |p| if (drop == null or !std.mem.eql(u8, p.path, drop.?)) try devs.append(arena, p.dev);
        var c = try Circuit.init(arena, top_names.len, devs.items);
        for (top_names, 0..) |n, k| c.names[k] = n;
        return circuit.draw(arena, &c);
    }

    /// The hierarchical reference, its INV's nmos `inv_n_w` wide.
    pub fn hierarchical(arena: Allocator, inv_n_w: i64) ![]const u8 {
        var inv = try Circuit.init(arena, inv_names.len, &.{ Dev.mos(.n, 0, 2, 1).sized(inv_n_w, 150), Dev.mos(.p, 0, 3, 1) });
        for (inv_names, 0..) |n, k| inv.names[k] = n;
        var pass = try Circuit.init(arena, pass_names.len, &.{Dev.mos(.n, 0, 1, 2)});
        for (pass_names, 0..) |n, k| pass.names[k] = n;
        var out: std.ArrayList(u8) = .empty;
        try circuit.subcktInto(arena, &out, "INV", &inv, &.{ 0, 1 });
        try out.appendSlice(arena, ".ends\n");
        try circuit.subcktInto(arena, &out, "PASS", &pass, &.{0});
        try out.appendSlice(arena, ".ends\n.subckt TOP a b c vss vdd en\nX1 a b vss vdd INV\nX2 b c vss vdd INV\nX3 en c a PASS\n.ends\n");
        return out.items;
    }

    /// The same reference flat: each device named `M<path>_<name>`.
    pub fn flatReference(arena: Allocator, inv_n_w: i64) ![]const u8 {
        var out: std.ArrayList(u8) = .empty;
        try out.appendSlice(arena, ".subckt TOP a b c vss vdd en\n");
        for (flat(inv_n_w, 1000)) |p| {
            const d = p.dev;
            try out.print(arena, "M{s}_{s} {s} {s} {s} {s} {s} w={d}n l={d}n\n", .{ p.path, p.name, top_names[d.pins[2]], top_names[d.pins[0]], top_names[d.pins[1]], top_names[d.pins[1]], d.model.name(), d.w, d.l });
        }
        try out.appendSlice(arena, ".ends\n");
        return out.items;
    }
};

/// Runs LVS on `layout` against `reference` with the report table built.
pub fn runReport(arena: Allocator, deck: []const u8, layout: *const Layout, reference: []const u8, mode: lvs_result.Mode) !gpurify.Run {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "fixture.deck", .data = deck });
    try tmp.dir.writeFile(io, .{ .sub_path = "fixture.gds", .data = try harness.written(arena, deck, layout) });
    try tmp.dir.writeFile(io, .{ .sub_path = "ref.spice", .data = reference });
    const refs: []const []const u8 = &.{"ref.spice"};
    const inputs: gpurify.Inputs = .{ .layout = "fixture.gds", .deck = "fixture.deck", .reference = refs };
    var diag: gpurify.RunDiagnostic = .{};
    return gpurify.run(gpa, arena, io, tmp.dir, inputs, .{ .checks = .{ .lvs = true }, .lvs_report = true, .lvs_mode = mode }, &.{}, &diag);
}

// ---- tests ----

/// `class|name|detail` per discrepancy instance: a hierarchical entry
/// expanded over the placements that show it, named as the flat
/// reference names that device.
fn expandedInto(arena: Allocator, run: *const gpurify.Run, out: *std.ArrayList([]const u8)) !void {
    const r = &run.outputs.lvs_report.?;
    const e = &r.entries;
    const strings = &run.loaded.strings;
    for (0..e.len()) |k| {
        const class = @tagName(e.class.items[k]);
        if (e.place.items[k] == places.none) {
            try out.append(arena, try std.fmt.allocPrint(arena, "{s}|{s}|{s}", .{ class, e.name.items[k], e.detail.items[k] }));
            continue;
        }
        try testing.expectEqual(@as(u32, 0), e.paths_beyond.items[k]);
        for (e.pathsOf(@intCast(k))) |path| {
            try out.append(arena, try std.fmt.allocPrint(arena, "{s}|M{s}_{s}|{s}", .{ class, strings.resolve(path), e.name.items[k], e.detail.items[k] }));
        }
    }
    std.mem.sortUnstable([]const u8, out.items, {}, lessText);
}

fn lessText(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.lessThan(u8, a, b);
}

test "fix once: a hierarchical report expanded over its placements is the flat report" {
    // Oracle: the same layout compared against the reference written flat
    // (each device named by its path), whose report lists every
    // discrepancy at the top; the hierarchical one, expanded over the
    // placements each entry names, must list the same, as name lists.
    // And a spec example: INV's nmos differs in both placements (one
    // entry, 2 of 2), X1's pmos in one (one entry, 1 of 2, context-dependent).
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const layout = try three_cell.layout(arena, 2000, null);
    var hier = try runReport(arena, circuit.mos_deck, &layout, try three_cell.hierarchical(arena, 3000), .full);
    var flat = try runReport(arena, circuit.mos_deck, &layout, try three_cell.flatReference(arena, 3000), .full);
    _ = &hier;
    _ = &flat;
    var a: std.ArrayList([]const u8) = .empty;
    var b: std.ArrayList([]const u8) = .empty;
    try expandedInto(arena, &hier, &a);
    try expandedInto(arena, &flat, &b);
    try testing.expectEqual(lvs.Verdict.mismatch, std.meta.activeTag(hier.outputs.lvs.?.verdict));
    try testing.expectEqualDeep(b.items, a.items);
    try testing.expect(a.items.len == 3);

    const e = &hier.outputs.lvs_report.?.entries;
    try testing.expectEqual(@as(u32, 2), e.len());
    var every: u32 = 0;
    var some: u32 = 0;
    for (0..e.len()) |k| {
        try testing.expectEqualStrings("INV", hier.loaded.strings.resolve(e.cell.items[k]));
        try testing.expectEqual(@as(u32, 2), e.of.items[k]);
        if (e.hit.items[k] == 2) every += 1;
        if (e.hit.items[k] == 1) {
            some += 1;
            try testing.expectEqualStrings("X1", hier.loaded.strings.resolve(e.pathsOf(@intCast(k))[0]));
            try testing.expectEqualStrings("M1", e.name.items[k]);
        }
    }
    try testing.expectEqual(@as(u32, 1), every);
    try testing.expectEqual(@as(u32, 1), some);
}

test "counts: given, merged and compared per model match a walk of the drawn circuit" {
    // Oracle: a separate walk of the test's own circuit: devices per
    // model, and parallel groups (one model, gate on one net, the same
    // two diffusion nets) counted here, not by the reducer. The report's
    // given less parallel removed must be its compared, per model.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const devs = [_]Dev{ Dev.mos(.n, 0, 1, 2), Dev.mos(.n, 0, 1, 2), Dev.mos(.n, 0, 2, 1), Dev.mos(.p, 0, 3, 2), Dev.mos(.p, 4, 3, 2) };
    const c = try Circuit.init(arena, 5, &devs);
    const layout = try circuit.draw(arena, &c);
    var run = try runReport(arena, circuit.mos_deck, &layout, try circuit.spice(arena, &c), .full);
    _ = &run;
    const r = &run.outputs.lvs_report.?;
    try testing.expectEqual(lvs.Verdict.match, std.meta.activeTag(run.outputs.lvs.?.verdict));

    // The walk: per model, devices and distinct (gate, {source, drain}).
    const models = [_]circuit.Model{ .n, .p };
    for ([_]lvs.Side{ .layout, .reference }) |side| for (models) |model| {
        var given: u32 = 0;
        var groups: std.ArrayList([3]usize) = .empty;
        for (devs) |d| {
            if (d.model != model) continue;
            given += 1;
            const key = [3]usize{ d.pins[0], @min(d.pins[1], d.pins[2]), @max(d.pins[1], d.pins[2]) };
            const seen = for (groups.items) |g| (if (std.mem.eql(usize, &g, &key)) break true) else false;
            if (!seen) try groups.append(arena, key);
        }
        const row = rowOf(&run, side, model.name());
        try testing.expectEqual(given, r.models.given.items[row]);
        try testing.expectEqual(given - @as(u32, @intCast(groups.items.len)), r.models.parallel_removed.items[row]);
        try testing.expectEqual(@as(u32, @intCast(groups.items.len)), r.models.compared.items[row]);
        try testing.expectEqual(r.models.given.items[row] - r.models.parallel_removed.items[row] - r.models.series_removed.items[row] - r.models.ignored.items[row] - r.models.filtered.items[row], r.models.compared.items[row]);
    };
    try testing.expectEqual(@as(u32, devs.len), r.layout.devices);
    try testing.expectEqual(@as(u32, devs.len), r.reference.devices);
}

fn rowOf(run: *const gpurify.Run, side: lvs.Side, model: []const u8) u32 {
    const m = &run.outputs.lvs_report.?.models;
    for (0..m.len()) |k| {
        if (m.side.items[k] == side and std.mem.eql(u8, run.loaded.strings.resolve(m.model.items[k]), model)) return @intCast(k);
    }
    unreachable;
}

test "the report's text and JSON: fixed sections, the same bytes run to run" {
    // Oracle: a spec example (the section order the reference page
    // states, each heading once and in order) and determinism (two runs
    // of one design give the same bytes).
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const layout = try three_cell.layout(arena, 2000, null);
    const reference = try three_cell.hierarchical(arena, 3000);
    var texts: [2][]const u8 = undefined;
    var jsons: [2][]const u8 = undefined;
    for (&texts, &jsons) |*text, *json| {
        var run = try runReport(arena, circuit.mos_deck, &layout, reference, .full);
        _ = &run;
        const header: gpurify.@"export".lvs_report.Header = .{ .layout = "three_cell.gds", .reference = "three_cell.spice" };
        var t: std.Io.Writer.Allocating = .init(arena);
        try gpurify.@"export".lvs_report.writeText(&t.writer, header, &run.outputs.lvs_report.?, &run.loaded.strings);
        text.* = t.written();
        var j: std.Io.Writer.Allocating = .init(arena);
        try gpurify.@"export".lvs_report.writeJson(&j.writer, header, &run.outputs.lvs_report.?, &run.loaded.strings);
        json.* = j.written();
    }
    try testing.expectEqualStrings(texts[0], texts[1]);
    try testing.expectEqualStrings(jsons[0], jsons[1]);
    var at: usize = 0;
    for ([_][]const u8{ "verdict: mismatch\n", "\nsettings:\n", "\ncounts:\n", "\ncells (reference", "\nmatching:\n", "\nshorts and opens:\n", "\ndiscrepancies:\n" }) |heading| {
        const found = std.mem.find(u8, texts[0][at..], heading) orelse {
            return error.TestSectionMissing;
        };
        at += found + heading.len;
    }
    try testing.expect(std.mem.find(u8, texts[0], "context-dependent (X1)") != null);
    try testing.expect(std.mem.find(u8, texts[0], "all 2 placements (X1, X2)") != null);
    const parsed = try std.json.parseFromSliceLeaky(std.json.Value, arena, jsons[0], .{});
    try testing.expectEqualStrings("mismatch", parsed.object.get("verdict").?.string);
}

test "early: blocks by name and pins, top-level parameters left out, swapped ports fail" {
    // Oracle: the definition (gap report L33; catalog LVS-082). Early
    // compares each placed cell by its name and its pins and the top's
    // own devices without parameters or bulk: a block whose body differs
    // matches, a top device whose width differs matches and the report
    // says parameters were left out, and a second placement whose first
    // two pins are swapped mismatches. The full comparison of the first
    // two disagrees, which shows the early verdict is not the full one.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const top = try Circuit.init(arena, 4, &.{ Dev.mos(.n, 3, 0, 1), Dev.mos(.p, 3, 1, 2) });
    var wide_top = try top.clone(arena);
    wide_top.devs[0] = wide_top.devs[0].sized(2000, 150);
    const ports = try arena.alloc(bool, 3);
    @memset(ports, true);
    const names = try arena.dupe([]const u8, &.{ "P", "Q", "R" });
    const drawn: Circuit = .{ .devs = try arena.dupe(Dev, &.{Dev.mos(.n, 0, 1, 2)}), .names = names, .ports = ports };
    const written: Circuit = .{ .devs = try arena.dupe(Dev, &.{Dev.mos(.p, 1, 0, 1)}), .names = names, .ports = ports };
    const layout = try boxes.boxedLayout(arena, &top, "BLK", &drawn, 2, false);
    const both: []const []const usize = &.{ &.{ 0, 1, 2 }, &.{ 0, 1, 2 } };
    const swapped: []const []const usize = &.{ &.{ 0, 1, 2 }, &.{ 1, 0, 2 } };
    const cases = [_]struct { []const u8, []const u8, bool, bool }{
        .{ "body differs", try boxes.boxedSpice(arena, &top, "BLK", &written, both), true, false },
        .{ "top width differs", try boxes.boxedSpice(arena, &wide_top, "BLK", &drawn, both), true, false },
        .{ "ports swapped", try boxes.boxedSpice(arena, &top, "BLK", &written, swapped), false, false },
    };
    for (cases) |case| {
        var early = try runReport(arena, circuit.mos_deck, &layout, case[1], .early);
        _ = &early;
        var full = try runReport(arena, circuit.mos_deck, &layout, case[1], .full);
        _ = &full;
        errdefer std.debug.print("case: {s}\n", .{case[0]});
        try testing.expectEqual(case[2], early.outputs.lvs.?.verdict == .match);
        try testing.expectEqual(case[3], full.outputs.lvs.?.verdict == .match);
        var text: std.Io.Writer.Allocating = .init(arena);
        const header: gpurify.@"export".lvs_report.Header = .{ .layout = "early.gds", .reference = "early.spice" };
        try gpurify.@"export".lvs_report.writeText(&text.writer, header, &early.outputs.lvs_report.?, &early.loaded.strings);
        try testing.expect(std.mem.find(u8, text.written(), "(early: blocks and top-level connectivity only)") != null);
        for (lvs_result.early_left_out) |what| try testing.expect(std.mem.find(u8, text.written(), what) != null);
        var stdout: std.Io.Writer.Allocating = .init(arena);
        try gpurify.@"export".text.writeVerdict(&stdout.writer, &early.loaded.strings, early.outputs.lvs.?.verdict, early.outputs.lvs.?.found.items.len, &.{}, true);
        try testing.expect(std.mem.startsWith(u8, stdout.written(), "lvs (early): "));
        try testing.expect(std.mem.find(u8, stdout.written(), "device parameters") != null);
    }
}

test "a comparison with no device on either side says so, and which reference ports no net is labelled as" {
    // Oracle: by hand, a fill cell as gf180mcu's: two rails labelled VDD
    // and VSS, a subcircuit with the ports VDD, VNW, VPW and VSS and
    // nothing in it. Of the four, VNW and VPW are on no label; with the
    // two dropped from the subcircuit none is missing; with a transistor
    // on either side there is no note. The same flat and cell by cell.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var rails: Layout = .{};
    for ([_][]const u8{ "VSS", "vdd" }, 0..) |name, k| {
        const y: i64 = 2000 * @as(i64, @intCast(k));
        try rails.rect(arena, "met2", 0, y, 3000, y + 200);
        try rails.label(arena, "met2_label", 100, y + 100, name);
    }
    const alone = "neither the layout nor the reference has a device to compare, so nothing but the ports was compared";
    const missing = "no net of the layout is labelled as these reference ports: VNW, VPW";
    const one = try Circuit.init(arena, 3, &.{Dev.mos(.n, 0, 1, 2)});
    const drawn = try circuit.draw(arena, &one);
    const fill = ".subckt TOP VDD VNW VPW VSS\n.ends\n";
    const Case = struct { layout: *const Layout, reference: []const u8, notes: []const []const u8 };
    const cases = [_]Case{
        .{ .layout = &rails, .reference = fill, .notes = &.{ alone, missing } },
        .{ .layout = &rails, .reference = ".subckt TOP VDD VSS\n.ends\n", .notes = &.{alone} },
        .{ .layout = &rails, .reference = try circuit.spice(arena, &one), .notes = &.{} },
        .{ .layout = &drawn, .reference = fill, .notes = &.{} },
    };
    for ([_][]const u8{ "", "lvs hierarchical\n" }) |how| for (cases) |case| {
        const r = try runReport(arena, try std.mem.concat(arena, u8, &.{ circuit.full_deck, how }), case.layout, case.reference, .full);
        try testing.expectEqual(how.len != 0, r.outputs.lvs_cells != null);
        try testing.expectEqualDeep(case.notes, r.outputs.lvs_notes);
        var text: std.Io.Writer.Allocating = .init(arena);
        var json: std.Io.Writer.Allocating = .init(arena);
        const header: gpurify.@"export".lvs_report.Header = .{ .layout = "a.gds", .reference = "a.spice" };
        try gpurify.@"export".lvs_report.writeText(&text.writer, header, &r.outputs.lvs_report.?, &r.loaded.strings);
        try gpurify.@"export".lvs_report.writeJson(&json.writer, header, &r.outputs.lvs_report.?, &r.loaded.strings);
        for (case.notes) |note| {
            try testing.expect(std.mem.find(u8, text.written(), try std.fmt.allocPrint(arena, "\nlvs note: {s}\n", .{note})) != null);
            try testing.expect(std.mem.find(u8, json.written(), note) != null);
        }
        try testing.expectEqual(case.notes.len != 0, std.mem.find(u8, json.written(), "],\"lvs_notes\":[\"neither") != null);
        _ = try std.json.parseFromSliceLeaky(std.json.Value, arena, json.written(), .{});
    };
}

test "body pins the deck does not extract are said to be left out, by model, flat and cell by cell" {
    // Oracle: by hand. The deck's `nmos` and `pmos` list no bulk and its
    // `nmosb` does; a card states one in each. The top has an `nmos`, a
    // `pmos` and an `nmosb`, and places a cell of two `nmos` twice: 5 and 1.
    // With the `pmos` written as an `nmos_hvt`, which the layout has none
    // of, there is no pin left out but the `nmos`'s, and a mismatch.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const top = try Circuit.init(arena, 5, &.{ Dev.mos(.n, 3, 0, 1), Dev.mos(.p, 3, 1, 2), Dev.mos(.b, 3, 0, 2).bulk(4) });
    const inner = try Circuit.init(arena, 3, &.{ Dev.mos(.n, 0, 1, 2), Dev.mos(.n, 1, 0, 2) });
    const drawn = try boxes.boxedLayout(arena, &top, "BLK", &inner, 2, false);
    const right = try boxes.boxedSpice(arena, &top, "BLK", &inner, &.{ &.{ 0, 1, 2 }, &.{ 0, 1, 2 } });
    const wrong = try std.mem.replaceOwned(u8, arena, right, " pmos ", " nmos_hvt ");
    const five = "nmos: the deck extracts no body, so 5 devices' body pins are not compared";
    const one = "pmos: the deck extracts no body, so 1 device's body pin is not compared";
    for ([_][]const u8{ "", "lvs hierarchical\n" }) |how| for ([_][]const u8{ right, wrong }, [_][]const []const u8{ &.{ five, one }, &.{five} }) |reference, notes| {
        const r = try runReport(arena, try std.mem.concat(arena, u8, &.{ circuit.full_deck, how }), &drawn, reference, .full);
        try testing.expectEqual(how.len != 0, r.outputs.lvs_cells != null);
        try testing.expectEqual(notes.len == 2, r.outputs.lvs.?.verdict == .match);
        try testing.expectEqualDeep(notes, r.outputs.lvs_notes);
        try testing.expectEqualDeep(notes, r.outputs.lvs_report.?.notes);
    };
}

test "a search for what is near the error that is given up says so, flat and cell by cell" {
    // Oracle: by hand. A chain of transistors, each with its gate and source
    // on the last one's drain, and each sized as its partner is not: a wrong
    // size pairs only beside a pair, so the search takes a step a transistor
    // from either end. Sixty are within its bound, and there is no note; six
    // hundred need more steps than it has, and one note states the bound. A
    // mismatch every time.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const bound = try std.fmt.allocPrint(arena, "gone through {d} times without an end", .{lvs.locate.max_sweeps});
    for ([_]u32{ 60, 600 }) |stages| {
        var sides: [2]Circuit = undefined;
        for (&sides, [_][2]i64{ .{ 1500, 1000 }, .{ 1000, 1500 } }) |*side, widths| {
            const devs = try arena.alloc(Dev, stages);
            for (devs, 0..) |*dev, i| dev.* = Dev.mos(.n, i, i, i + 1).sized(widths[@intFromBool(i % 3 == 0)], 150);
            side.* = try Circuit.init(arena, stages + 1, devs);
            @memset(side.ports, false);
        }
        const drawn = try circuit.draw(arena, &sides[1]);
        for ([_][]const u8{ "", "lvs hierarchical\n" }) |how| {
            const r = try runReport(arena, try std.mem.concat(arena, u8, &.{ circuit.full_deck, how }), &drawn, try circuit.spice(arena, &sides[0]), .full);
            try testing.expectEqual(how.len != 0, r.outputs.lvs_cells != null);
            try testing.expectEqual(.mismatch, @as(std.meta.Tag(lvs.Verdict), r.outputs.lvs.?.verdict));
            var gave_up: usize = 0;
            for (r.outputs.lvs_notes) |note| gave_up += @intFromBool(std.mem.find(u8, note, bound) != null);
            try testing.expectEqual(@as(usize, @intFromBool(stages == 600)), gave_up);
            // The other note is of the bodies the deck does not extract.
            try testing.expectEqual(gave_up + 1, r.outputs.lvs_notes.len);
        }
    }
}

test "a mismatch that is not proven says so, flat and cell by cell" {
    // Oracle: by hand. Two rings of resistors with a resistor from each net
    // to the same place in the other ring, against one ring of twice the
    // length with one from each net to the net opposite. Every net is on
    // three resistors, in one piece, in both, and they are two circuits:
    // the shortest odd way round takes five of four a ring in the second
    // and none in the first, and of five a ring it is the other way about.
    // The eight nets of the small one are each tried, which proves the
    // mismatch; the ten of the other are more than are tried, and the note
    // says so. One resistor less anyone can count.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    for ([_]usize{ 4, 5 }) |n| for ([_]bool{ false, true }) |short| {
        var sides: [2]Circuit = undefined;
        for (&sides, 0..) |*side, joined| {
            const devs = try arena.alloc(Dev, 3 * n - @intFromBool(short and joined == 1));
            for (devs, 0..) |*dev, i| {
                const at = i % n;
                const to = (at + 1) % n;
                const cross = joined == 1 and to == 0;
                const ends: [2]usize = switch (i / n) {
                    0 => .{ at, if (cross) n else to },
                    1 => .{ n + at, if (cross) 0 else n + to },
                    else => .{ at, n + at },
                };
                dev.* = Dev.onPins(.r, &ends);
            }
            side.* = try Circuit.init(arena, 2 * n, devs);
            @memset(side.ports, false);
        }
        const drawn = try circuit.draw(arena, &sides[1]);
        for ([_][]const u8{ "", "lvs hierarchical\n" }) |how| {
            const r = try runReport(arena, try std.mem.concat(arena, u8, &.{ circuit.full_deck, how }), &drawn, try circuit.spice(arena, &sides[0]), .full);
            try testing.expectEqual(how.len != 0, r.outputs.lvs_cells != null);
            try testing.expectEqual(.mismatch, @as(std.meta.Tag(lvs.Verdict), r.outputs.lvs.?.verdict));
            try testing.expectEqual(@as(usize, @intFromBool(!short and n == 5)), r.outputs.lvs_notes.len);
            for (r.outputs.lvs_notes) |note| try testing.expectEqualStrings(lvs_result.notes.unproven_note, note);
        }
    };
}
