//! GPurify's netlists as written, run by ngspice on the PDK's own models
//! (catalog PEX-017, PEX-019; `-Dcomparison-tests`, inside `nix develop
//! .#comparison`): the transistors are subcircuits there, and the shipped decks
//! call them so (`subckt`). The models and the cells' schematics are the
//! checkouts `<pdk>_fd_pr` and `<pdk>_fd_sc_*` pinned in
//! tests/foundry/pdks.tsv, under `-Dfoundry-root`; a missing one fails.
//! gf180mcu and IHP: shipped_cells.zig.
//!
//! Contents:
//! - `pub fn measured(stdout: []const u8, key: []const u8) ?f64`: shared with shipped_cells.zig

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const gpurify = @import("gpurify");
const oracle = @import("testgen").oracle;
const pins = @import("../../foundry/pins.zig");
const called = @import("../called_models.zig");
const hier = @import("../hier_pex/root.zig");
const gpa = testing.allocator;
const io = testing.io;
const ex = gpurify.@"export";

const cell = "sky130_fd_sc_hd__nand2_1";

/// Bound on one ngspice run, seconds.
const limit_s = 900;

/// The bench, one X card whose nodes are the subcircuit's own pin names:
/// B high, A swept for the switching point, then pulsed for the output's
/// two delays into 2 fF, and the leakage-free levels.
const bench =
    \\* NAND2 bench
    \\.lib "{s}/combined_models/sky130.lib.spice" tt
    \\.include "{s}"
    \\Xdut {s}
    \\.options reltol=1e-6
    \\Vpwr VPWR 0 1.8
    \\Vpb VPB 0 1.8
    \\Vgnd VGND 0 0
    \\Vsub {s} 0 0
    \\Vb B 0 1.8
    \\Va A 0 dc 0 pulse(0 1.8 0.1n 20p 20p 0.5n 2n)
    \\Cl Y 0 2f
    \\.control
    \\dc Va 0 1.8 0.005
    \\meas dc threshold when v(Y)=0.9
    \\tran 1p 1.2n
    \\meas tran fall when v(Y)=0.9 fall=1
    \\meas tran rise when v(Y)=0.9 rise=1
    \\.endc
    \\.end
    \\
;

const Result = struct { threshold: f64, fall: f64, rise: f64 };

/// `key = value` in a `.meas` report.
pub fn measured(stdout: []const u8, key: []const u8) ?f64 {
    var lines = std.mem.splitScalar(u8, stdout, '\n');
    while (lines.next()) |line| {
        var words = std.mem.tokenizeAny(u8, line, " \t=");
        if (!std.mem.eql(u8, words.next() orelse continue, key)) continue;
        return std.fmt.parseFloat(f64, words.next() orelse return null) catch null;
    }
    return null;
}

// ---- private ----

/// `text` as it is, under the bench, `subcircuit` called on its own pin
/// names and the substrate `bulk` grounded.
fn simulate(a: Allocator, dir: std.Io.Dir, models: []const u8, file: []const u8, text: []const u8, subcircuit: []const u8, bulk: []const u8) !Result {
    try dir.writeFile(io, .{ .sub_path = file, .data = text });
    const ports = try hier.wordsOf(a, text, try a.print(".subckt {s} ", .{subcircuit}));
    const call = try a.print("{s} {s}", .{ try std.mem.join(a, " ", ports), subcircuit });
    const deck = try a.print("{s}.sp", .{file});
    try dir.writeFile(io, .{ .sub_path = deck, .data = try a.print(bench, .{ models, file, call, bulk }) });
    var diag: oracle.Diagnostic = .{};
    const stdout = oracle.run(a, io, dir, &.{ "ngspice", "-b", deck }, limit_s, &diag) catch |err| {
        std.debug.print("{s}:\n{s}\n{s}\n", .{ file, diag.stdout, diag.stderr });
        return err;
    };
    var out: Result = undefined;
    inline for (@typeInfo(Result).@"struct".field_names) |key| @field(out, key) = measured(stdout, key) orelse {
        std.debug.print("{s}: no {s}:\n{s}\n{s}\n", .{ file, key, stdout, diag.stderr });
        return error.TestUnexpectedResult;
    };
    return out;
}

/// `text` without the diffusion sizes on its cards, which the PDK's
/// schematic does not state.
fn withoutDiffusion(a: Allocator, text: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var lines = std.mem.tokenizeScalar(u8, text, '\n');
    while (lines.next()) |line| {
        var words = std.mem.tokenizeScalar(u8, line, ' ');
        while (words.next()) |word| {
            const diffusion = for ([_][]const u8{ "as=", "ad=", "ps=", "pd=" }) |key| {
                if (std.mem.startsWith(u8, word, key)) break true;
            } else false;
            if (diffusion) continue;
            try out.append(a, ' ');
            try out.appendSlice(a, word);
        }
        try out.append(a, '\n');
    }
    // No line opens with the blank its first word was given.
    return std.mem.trimStart(u8, try std.mem.replaceOwned(u8, a, out.items, "\n ", "\n"), " ");
}

test "sky130 NAND2 netlists simulate as written, flat and hierarchical, as the PDK's schematic does" {
    // Oracle: differential, ngspice on sky130_fd_pr's tt models, against
    // the cell's schematic from sky130_fd_sc_hd. Four cells 20 um apart,
    // the first one's pins labelled in the top.
    // - As written, no text changed: at DC a wire carries the cell's
    //   current through its extracted ohms alone, so the input that brings
    //   the output to 0.9 V is the schematic's within 5 mV.
    // - Hierarchical against flat, one circuit cut two ways: the switching
    //   point and both delays agree to the solver's tolerance.
    // - The parasitics and the diffusion sizes taken out of our text, the
    //   cards are the schematic's: models, sizes, unit and terminals.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const models = try pins.checkout(a, "sky130_fd_pr");
    _ = try pins.need(a, models, "combined_models/sky130.lib.spice");
    const library = try pins.checkout(a, "sky130_fd_sc_hd");
    const schematic = try std.Io.Dir.cwd().readFileAlloc(io, try pins.need(a, library, "cells/nand2/" ++ cell ++ ".spice"), a, .unlimited);

    const bytes = try hier.arrayOf(a, "sky130/" ++ cell ++ ".gds", cell, .{ 20000, 20000 }, .{ .texts = &.{
        .{ 67, 5, 225, 1190, "B" },
        .{ 67, 5, 1145, 1190, "A" },
        .{ 67, 5, 685, 1190, "Y" },
        .{ 64, 5, 225, 2720, "VPB" },
        .{ 68, 5, 230, 0, "VGND" },
        .{ 68, 5, 225, 2720, "VPWR" },
    } });
    const deck = gpurify.pdks.sky130;
    const flat = try hier.runPex(a, bytes, deck, false, 4);
    const placed = try hier.runPex(a, bytes, deck, true, 4);
    var s: ex.subckt.Subckt = .{};
    var why: []const u8 = "";
    const network = &flat.outputs.parasitics.?;
    try gpurify.subckt_build.buildInto(a, &flat.loaded, &flat.extracted, &flat.outputs, "top.gds", network, &s, &why);
    var text: std.Io.Writer.Allocating = .init(a);
    var diag: ex.Diagnostic = .{};
    const head: ex.Header = .{ .tool_version = "test", .deck_path = "t.deck", .layout_path = "t.gds" };
    try ex.netlist.writeSpice(&text.writer, a, network, &s, "nominal", &head, &diag);
    // The substrate has no label: its number is the same in both files.
    const nfet = for (s.device_model.items, 0..) |model, d| {
        if (std.mem.endsWith(u8, model, "nfet_01v8")) break d;
    } else return error.TestUnexpectedResult;
    const bulk = try a.print("xdut.{s}", .{s.net_name.items[s.terminalsOf(nfet).nets[3]].?});
    const bare = try withoutDiffusion(a, try called.bareCircuit(a, text.written()));

    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const pdk = try simulate(a, tmp.dir, models, "pdk.spice", schematic, cell, "VNB");
    const one = try simulate(a, tmp.dir, models, "flat.spice", text.written(), "top", bulk);
    const two = try simulate(a, tmp.dir, models, "hier.spice", try hier.spiceOf(a, &placed), "top", bulk);
    const cards = try simulate(a, tmp.dir, models, "bare.spice", bare, "top", bulk);
    errdefer std.debug.print("pdk {any}\nflat {any}\nhierarchical {any}\ncards {any}\n", .{ pdk, one, two, cards });
    try testing.expectApproxEqAbs(pdk.threshold, one.threshold, 5e-3);
    try testing.expect(one.fall > pdk.fall and one.rise > pdk.rise);
    inline for (@typeInfo(Result).@"struct".field_names) |key| {
        try testing.expectApproxEqRel(@field(one, key), @field(two, key), 1e-5);
        try testing.expectApproxEqRel(@field(pdk, key), @field(cards, key), 1e-5);
    }
}
