//! gf180mcu's NAND2 as its shipped deck writes it, run by ngspice on the
//! PDK's own models (`-Dcomparison-tests`, inside `nix develop
//! .#comparison`), as called_models.zig does for sky130. The models and the
//! schematic are checkouts pinned in tests/foundry/pdks.tsv; a missing one
//! fails.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const paths = @import("paths");
const gpurify = @import("gpurify");
const oracle = @import("testgen").oracle;
const pins = @import("../../foundry/pins.zig");
const hier = @import("../hier_pex/root.zig");
const measured = @import("called_models.zig").measured;
const gpa = testing.allocator;
const io = testing.io;

/// Bound on one run of a tool, seconds.
const limit_s = 300;

/// One PDK's NAND2: its two inputs, the swept one first, its output, its
/// supply and how near the two switching points must be, in volts.
const Nand = struct {
    deck: []const u8,
    cell: []const u8,
    layout: []const u8,
    inputs: [2][]const u8,
    output: []const u8,
    volts: f64,
    within: f64,
    /// The checkout and file of the schematic, and the sources that tie the
    /// ports it has and our netlist does not.
    schematic: [2][]const u8,
    bulks: []const u8,
    /// The checkout of the models and the bench lines that load them, the
    /// checkout's path between each two.
    models: []const u8,
    load: []const []const u8,
};

// ---- private ----

/// The swept input that brings the NAND2 `text` to half its supply, the
/// other input high. `text` is written as it is and called on its own pin
/// names; `bulks` are more bench lines.
fn threshold(a: Allocator, dir: std.Io.Dir, n: *const Nand, models: []const u8, file: []const u8, text: []const u8, bulks: []const u8) !f64 {
    try dir.writeFile(io, .{ .sub_path = file, .data = text });
    var bench: std.ArrayList(u8) = .empty;
    try bench.print(a, "* NAND2 bench\n{s}.include \"{s}\"\n", .{ try std.mem.join(a, models, n.load), file });
    const header = try hier.wordsOf(a, text, ".subckt ");
    try bench.print(a, "Xdut {s} {s}\n.options reltol=1e-6\nVvdd VDD 0 {d}\nVvss VSS 0 0\n{s}", .{ try std.mem.join(a, " ", header[1..]), header[0], n.volts, bulks });
    try bench.print(a, "Vhigh {s} 0 {d}\nVin {s} 0 0\n.control\n", .{ n.inputs[1], n.volts, n.inputs[0] });
    try bench.print(a, "dc Vin 0 {d} {d}\nmeas dc threshold when v({s})={d}\n.endc\n.end\n", .{ n.volts, n.volts / 1000, n.output, n.volts / 2 });
    const deck = try a.print("{s}.sp", .{file});
    try dir.writeFile(io, .{ .sub_path = deck, .data = bench.items });
    var diag: oracle.Diagnostic = .{};
    const stdout = oracle.run(a, io, dir, &.{ "ngspice", "-b", deck }, limit_s, &diag) catch |err| {
        std.debug.print("{s}:\n{s}\n{s}\n", .{ file, diag.stdout, diag.stderr });
        return err;
    };
    return measured(stdout, "threshold") orelse {
        std.debug.print("{s}: no threshold:\n{s}\n{s}\n", .{ file, stdout, diag.stderr });
        return error.TestUnexpectedResult;
    };
}

// ---- tests ----

const ex = gpurify.@"export";

const nands = [_]Nand{
    .{
        .deck = gpurify.pdks.gf180mcu,
        .cell = "gf180mcu_fd_sc_mcu7t5v0__nand2_1",
        .layout = "gf180mcu/gf180mcu_fd_sc_mcu7t5v0__nand2_1.gds",
        .inputs = .{ "A1", "A2" },
        .output = "ZN",
        .volts = 5,
        .within = 2e-3,
        .schematic = .{ "gf180mcu_fd_sc_mcu7t5v0", "cells/nand2/gf180mcu_fd_sc_mcu7t5v0__nand2_1.cdl" },
        .bulks = "Vnw VNW 0 5\nVpw VPW 0 0\n",
        .models = "gf180mcu_fd_pr",
        .load = &.{ ".include \"", "/models/ngspice/design.spice\"\n.lib \"", "/models/ngspice/sm141064.spice\" typical\n" },
    },
};

/// The lines of `text`'s subcircuit `cell`, its `M` cards made `X` cards.
fn schematicOf(a: Allocator, text: []const u8, cell: []const u8) ![]const u8 {
    const at = std.ascii.findIgnoreCase(text, try a.print("\n.subckt {s} ", .{cell})) orelse return error.TestUnexpectedResult;
    const end = std.ascii.findIgnoreCase(text[at..], "\n.ends") orelse return error.TestUnexpectedResult;
    return a.print("* schematic\n.subckt{s}\n.ends\n", .{try std.mem.replaceOwned(u8, a, text[at..][0..end]["\n.subckt".len..], "\nM", "\nXM")});
}

test "the gf180mcu deck's NAND2 netlist simulates as written, as the PDK's schematic does" {
    // Oracle: differential, ngspice on each PDK's typical models, against
    // the cell's schematic from the PDK's library. Our text is not changed;
    // the schematic's `M` cards, if it writes them, are made the `X` cards
    // the models need. At DC a wire carries the cell's current through its
    // extracted ohms alone, so the two switching points agree within
    // `within`, 2 mV of a supply of volts.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    for (&nands) |*n| {
        var tmp = testing.tmpDir(.{});
        defer tmp.cleanup();
        const models = try pins.checkout(a, n.models);
        const library = try pins.need(a, try pins.checkout(a, n.schematic[0]), n.schematic[1]);
        const schematic = try schematicOf(a, try std.Io.Dir.cwd().readFileAlloc(io, library, a, .unlimited), n.cell);

        const layout = try std.Io.Dir.cwd().readFileAlloc(io, try a.print("{s}/tests/fixtures/pdk_cells/{s}", .{ paths.root, n.layout }), a, .unlimited);
        const run = try hier.runPex(a, layout, n.deck, false, 1);
        var s: ex.subckt.Subckt = .{};
        var why: []const u8 = "";
        const network = &run.outputs.parasitics.?;
        try gpurify.subckt_build.buildInto(a, &run.loaded, &run.extracted, &run.outputs, "top.gds", network, &s, &why);
        var text: std.Io.Writer.Allocating = .init(a);
        var diag: ex.Diagnostic = .{};
        const head: ex.Header = .{ .tool_version = "test", .deck_path = "t.deck", .layout_path = "t.gds" };
        try ex.netlist.writeSpice(&text.writer, a, network, &s, "nominal", &head, &diag);
        // Each transistor's bulk that is no port is tied to its rail, by
        // the node its card names, inside the call.
        const ports = (try hier.wordsOf(a, text.written(), ".subckt "))[1..];
        var bulks: std.ArrayList(u8) = .empty;
        var tied: std.StringHashMapUnmanaged(void) = .empty;
        var cards: usize = 0;
        var lines = std.mem.tokenizeScalar(u8, text.written(), '\n');
        while (lines.next()) |line| {
            if (!std.mem.startsWith(u8, line, "XM")) continue;
            cards += 1;
            const card = try hier.wordsOf(a, line, "XM");
            const node = card[4];
            const port = for (ports) |p| {
                if (std.mem.eql(u8, p, node)) break true;
            } else false;
            if (port or (try tied.getOrPut(a, node)).found_existing) continue;
            const p_channel = std.mem.find(u8, card[5], "pfet") != null or std.mem.find(u8, card[5], "pmos") != null;
            try bulks.print(a, "Vb{d} xdut.{s} 0 {d}\n", .{ cards, node, if (p_channel) n.volts else 0 });
        }
        try testing.expectEqual(4, cards);
        const pdk = try threshold(a, tmp.dir, n, models, "pdk.spice", schematic, n.bulks);
        const ours = try threshold(a, tmp.dir, n, models, "ours.spice", text.written(), bulks.items);
        errdefer std.debug.print("{s}: pdk {d} ours {d}\n{s}\n", .{ n.cell, pdk, ours, text.written() });
        try testing.expectApproxEqAbs(pdk, ours, n.within);
    }
}
