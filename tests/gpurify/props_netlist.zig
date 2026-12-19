//! Device property programs (L11) end to end: the fixed measures of a deck
//! re-expressed as programs (tests/props_deck.zig) give the same netlist
//! and the same LVS outcome as the deck itself, and a program's own
//! property reaches the netlist card and the LVS comparison.
//!
//! Oracles: the metamorphic relation (the brief's main oracle) on the LVS
//! corpus under tests/fixtures/params.deck, written as the CLI's
//! `pex --reference --format spice` does, and on the ASAP7 cells under the
//! shipped asap7 deck; and a hand-worked reference card for the named
//! property, against which a changed value must mismatch.

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const paths = @import("paths");
const gpurify = @import("gpurify");
const check = @import("check");
const fixtures = @import("fixtures.zig");
const reExpressed = @import("../props_deck.zig").reExpressed;
const gpa = testing.allocator;
const io = testing.io;
const ex = gpurify.@"export";

const corpus = [_][]const u8{
    "LVS_CLEAN_MATCH",    "LVS_DEVICE_MISMATCH", "LVS_FINGERS_MATCH",    "LVS_FINGERS_MISMATCH",
    "LVS_HVT_MATCH",      "LVS_HVT_MISMATCH",    "LVS_INTENTIONAL_OPEN", "LVS_INTENTIONAL_SHORT",
    "LVS_ISOMORPHIC",     "LVS_LVT_MATCH",       "LVS_PARALLEL_MERGE",   "LVS_PARAM_MATCH",
    "LVS_PARAM_MISMATCH", "LVS_SD_PERMUTE",      "LVS_SERIES_MERGE",     "LVS_TOPO_MISMATCH",
};

const asap7_cells = [_][]const u8{
    "INVx1_ASAP7_75t_R",   "INVx1_ASAP7_75t_L",   "INVx1_ASAP7_75t_SL",  "INVx1_ASAP7_75t_SRAM", "INVx2_ASAP7_75t_R",
    "NAND2x1_ASAP7_75t_R", "AOI21x1_ASAP7_75t_R", "TIEHIx1_ASAP7_75t_R", "BUFx2_ASAP7_75t_R",
};

/// What a run gave: its SPICE text (empty without PEX), its LVS verdict
/// and discrepancies as text, and every device's measures as text.
const Outcome = struct { spice: []const u8, lvs: []const u8, devices: []const u8, widths: []const Width };

/// A device's model and its `w` in metres.
const Width = struct { model: []const u8, w: f64 };

// ---- private ----

/// `layout` (bytes) against `reference` (text) under `deck` (text), from a
/// scratch directory; with `pex`, its netlist written too.
fn outcomeOf(a: Allocator, layout: []const u8, reference: []const u8, deck: []const u8, pex: bool) !Outcome {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "layout.gds", .data = layout });
    try tmp.dir.writeFile(io, .{ .sub_path = "ref.spice", .data = reference });
    try tmp.dir.writeFile(io, .{ .sub_path = "the.deck", .data = deck });
    var diag: gpurify.RunDiagnostic = .{};
    var r = try gpurify.run(gpa, a, io, tmp.dir, .{ .layout = "layout.gds", .deck = "the.deck", .reference = &.{"ref.spice"} }, .{ .checks = .{ .lvs = true, .pex = pex } }, &.{}, &diag);
    var spice: std.Io.Writer.Allocating = .init(a);
    if (pex) {
        var subckt: ex.subckt.Subckt = .{};
        var why: []const u8 = "";
        // A cell LVS does not match writes no netlist: its refusal stands in.
        if (gpurify.subckt_build.buildInto(a, &r.loaded, &r.extracted, &r.outputs, "cells/LVS_INV.gds", &r.outputs.parasitics.?, &subckt, &why)) {
            var d: ex.Diagnostic = .{};
            const header: ex.Header = .{ .tool_version = "0.1.0", .deck_path = "the.deck", .layout_path = "layout.gds", .reference_path = "ref.spice" };
            try ex.netlist.writeSpice(&spice.writer, a, &r.outputs.parasitics.?, &subckt, "nominal", &header, &d);
        } else |err| switch (err) {
            error.Refused => try spice.writer.print("refused: {s}\n", .{why}),
            else => |e| return e,
        }
    }
    var lvs: std.Io.Writer.Allocating = .init(a);
    if (r.outputs.lvs) |t| {
        try lvs.writer.print("{t}\n", .{t.verdict});
        // Names resolved: string ids are each run's own.
        for (t.found.items) |f| switch (f) {
            .parameter_mismatch => |m| try lvs.writer.print("parameter_mismatch {d} {d} {s} {e} {e}\n", .{ m.layout_device, m.ref_device, r.loaded.strings.resolve(m.param), m.layout_value, m.ref_value }),
            .undeclared_param => |m| try lvs.writer.print("undeclared_param {d} {d} {s}\n", .{ m.layout_device, m.ref_device, r.loaded.strings.resolve(m.param) }),
            else => try lvs.writer.print("{t}\n", .{f}),
        };
    }
    var devices: std.Io.Writer.Allocating = .init(a);
    var widths: std.ArrayList(Width) = .empty;
    const table = &r.extracted.devices;
    for (0..table.len()) |d| {
        const id: check.topology.DeviceId = @fromBackingInt(@as(u32, @intCast(d)));
        const p = table.paramsOf(id);
        for (p.names, p.measures) |n, m| try devices.writer.print("{d} {t} {any}\n", .{ d, n, m });
        for (p.names, p.measures) |n, m| if (n == .width) try widths.append(a, .{
            .model = r.loaded.strings.resolve(table.model.items[d]),
            .w = @as(f64, @floatFromInt(m.length)) * 1e-6 / @as(f64, @floatFromInt(r.loaded.grid.dbu_per_um)),
        });
        const named = table.named.of(id);
        for (named.names, named.measures) |n, m| try devices.writer.print("{d} {s} {any}\n", .{ d, n, m });
    }
    return .{ .spice = spice.written(), .lvs = lvs.written(), .devices = devices.written(), .widths = widths.items };
}

/// The corpus cells LVS should match, one name a line in corpus order:
/// `expect_match` in tests/fixtures/expectations.json, inverted for a case
/// an open blocking finding holds back (the known failure, as
/// tests/gpurify/test_all.zig reads it).
fn matchingCells(a: Allocator) ![]const u8 {
    const c = try @import("corpus.zig").corpus(a);
    var open: std.ArrayList([]const u8) = .empty;
    var it = c.object.get("blocking_findings").?.object.iterator();
    while (it.next()) |e| {
        const title = e.value_ptr.object.get("title").?.string;
        if (!std.mem.startsWith(u8, title, "RESOLVED") and !std.mem.startsWith(u8, title, "CLOSED")) try open.append(a, e.key_ptr.*);
    }
    var out: std.ArrayList(u8) = .empty;
    for (corpus) |id| for (c.object.get("lvs").?.object.get("cases").?.array.items) |case| {
        if (!std.mem.eql(u8, case.object.get("id").?.string, id)) continue;
        var held = false;
        for (case.object.get("blocked_by").?.array.items) |b| for (open.items) |o| {
            held = held or std.mem.eql(u8, b.string, o);
        };
        if (case.object.get("expect_match").?.bool != held) try out.print(a, "{s}\n", .{id});
    };
    return out.items;
}

fn read(a: Allocator, path: []const u8) ![]const u8 {
    var root = try std.Io.Dir.cwd().openDir(io, paths.root, .{});
    defer root.close(io);
    return root.readFileAlloc(io, path, a, .unlimited);
}

// ---- tests ----

test "the LVS corpus gives the same netlist and verdict with its measures written as programs" {
    // Oracle: metamorphic, the main oracle: params.deck and params.deck
    // with each recogniser's fixed measures re-expressed as a program
    // write the same SPICE netlist byte for byte (or the same refusal,
    // where LVS does not match), the same LVS verdict and discrepancies,
    // and the same device measures, on all 16 cells; the netlist is
    // written by exactly the cells tests/fixtures/expectations.json
    // expects to match, as its open findings leave them.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    {
        var root = try std.Io.Dir.cwd().openDir(io, paths.root, .{});
        defer root.close(io);
        _ = try fixtures.ensure(gpa, root);
    }
    const deck = try read(a, "tests/fixtures/params.deck");
    const programmed = try reExpressed(a, deck);
    try testing.expectEqual(@as(usize, 2), std.mem.count(u8, programmed, "properties fixed_mos()\n"));
    var written: std.ArrayList(u8) = .empty;
    for (corpus) |id| {
        const layout = try read(a, try std.fmt.allocPrint(a, "tests/fixtures/lvs/{s}.gds", .{id}));
        const reference = try read(a, try std.fmt.allocPrint(a, "tests/fixtures/lvs_refs/{s}.spice", .{id}));
        const fixed = try outcomeOf(a, layout, reference, deck, true);
        const program = try outcomeOf(a, layout, reference, programmed, true);
        try testing.expect(fixed.spice.len > 0 and fixed.devices.len > 0);
        // A netlist is written exactly where LVS matched.
        const wrote = !std.mem.startsWith(u8, fixed.spice, "refused: ");
        try testing.expectEqual(std.mem.startsWith(u8, fixed.lvs, "match\n"), wrote);
        if (wrote) try written.print(a, "{s}\n", .{id});
        for ([_][]const u8{ fixed.spice, fixed.lvs, fixed.devices }, [_][]const u8{ program.spice, program.lvs, program.devices }) |x, y| {
            testing.expectEqualStrings(x, y) catch |err| {
                std.debug.print("{s}\n", .{id});
                return err;
            };
        }
    }
    // Exactly the cells the corpus expects to match wrote a netlist, by
    // name: the byte comparison is not only of refusals.
    try testing.expectEqualStrings(try matchingCells(a), written.items);
}

test "the ASAP7 cells give the same LVS outcome with the asap7 deck's measures written as programs" {
    // Oracle: metamorphic, the main oracle on the PDK test layouts: the
    // shipped asap7 deck (fins: `nfin` as `count(FIN)`) and its programs
    // give the same device measures and LVS outcome on every cell, and
    // the reference with one `nfin` changed mismatches under both.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const programmed = try reExpressed(a, gpurify.pdks.asap7);
    try testing.expectEqual(@as(usize, 8), std.mem.count(u8, programmed, "properties fixed_finned(FIN)\n"));
    for (asap7_cells) |cell| {
        const layout = try read(a, try std.fmt.allocPrint(a, "tests/fixtures/asap7/{s}.gds", .{cell}));
        const cdl = try read(a, try std.fmt.allocPrint(a, "tests/fixtures/asap7/{s}.cdl", .{cell}));
        const fixed = try outcomeOf(a, layout, cdl, gpurify.pdks.asap7, false);
        const program = try outcomeOf(a, layout, cdl, programmed, false);
        try testing.expectEqualStrings(fixed.devices, program.devices);
        try testing.expectEqualStrings(fixed.lvs, program.lvs);
        try testing.expect(std.mem.indexOf(u8, fixed.devices, "fins") != null);
    }
    const cdl = try read(a, "tests/fixtures/asap7/INVx2_ASAP7_75t_R.cdl");
    const changed = try std.mem.replaceOwned(u8, a, cdl, "nfin=6", "nfin=4");
    try testing.expect(!std.mem.eql(u8, cdl, changed));
    const layout = try read(a, "tests/fixtures/asap7/INVx2_ASAP7_75t_R.gds");
    const fixed = try outcomeOf(a, layout, changed, gpurify.pdks.asap7, false);
    const program = try outcomeOf(a, layout, changed, programmed, false);
    try testing.expect(std.mem.indexOf(u8, fixed.lvs, "parameter_mismatch") != null);
    try testing.expectEqualStrings(fixed.lvs, program.lvs);
}

test "a program's own property is written on the card and compared by LVS" {
    // Oracle: hand-worked. LVS_CLEAN_MATCH's transistors (LVS_INV) under
    // params.deck with `sab = shared_edge(seed, diff_active)`: each straight
    // gate shares its whole width with each of its two diffusions, so
    // `sab` is twice its `w`. Cards stating `sab` as twice their `w` match;
    // as three times, they mismatch on `sab` under the deck's 2% tolerance.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const deck = try read(a, "tests/fixtures/params.deck");
    var programmed = deck;
    for ([_][]const u8{ "gate_n", "gate_p" }) |marker| {
        const line = try std.fmt.allocPrint(a, "device mos {s} model ", .{marker});
        const at = std.mem.indexOf(u8, programmed, line).?;
        const end = at + std.mem.indexOfScalar(u8, programmed[at..], '\n').?;
        programmed = try std.mem.concat(a, u8, &.{ programmed[0..end], " properties (sab = shared_edge(seed, diff_active))", programmed[end..] });
    }
    const layout = try read(a, "tests/fixtures/lvs/LVS_CLEAN_MATCH.gds");
    const reference = try read(a, "tests/fixtures/lvs_refs/LVS_CLEAN_MATCH.spice");
    // Unstated on the cards, `sab` is not compared: the widths come out.
    const bare = try outcomeOf(a, layout, reference, programmed, false);
    try testing.expectEqual(@as(usize, 2), bare.widths.len);
    const out = try outcomeOf(a, layout, try withSab(a, reference, bare.widths, 2), programmed, true);
    try testing.expect(std.mem.indexOf(u8, out.devices, " sab ") != null);
    try testing.expect(std.mem.indexOf(u8, out.spice, " sab=") != null);
    try testing.expect(std.mem.startsWith(u8, out.lvs, "match"));
    const wrong = try outcomeOf(a, layout, try withSab(a, reference, bare.widths, 3), programmed, false);
    try testing.expect(std.mem.indexOf(u8, wrong.lvs, "parameter_mismatch") != null);
    try testing.expect(std.mem.indexOf(u8, wrong.lvs, "sab") != null);
}

/// `reference` with `sab=<k * w>` on each card, `w` its model's in `widths`.
fn withSab(a: Allocator, reference: []const u8, widths: []const Width, k: f64) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var lines = std.mem.splitScalar(u8, reference, '\n');
    var cards: u32 = 0;
    while (lines.next()) |line| {
        try out.appendSlice(a, line);
        if (line.len > 0 and line[0] == 'M') for (widths) |w| if (std.mem.endsWith(u8, line, w.model)) {
            try out.print(a, " sab={e}", .{k * w.w});
            cards += 1;
            break;
        };
        try out.append(a, '\n');
    }
    try testing.expectEqual(@as(u32, 2), cards);
    return out.items;
}
