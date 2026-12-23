//! The hierarchical SPICE netlist against the flat one of the same layout,
//! both read by ngspice (catalog PEX-019; `-Dcomparison-tests`, inside
//! `nix develop .#comparison`), on parasitics alone: cells with internal
//! nets, a port each on the top's rail, one cell turned. The netlists with
//! devices are called_models.zig's.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const gpurify = @import("gpurify");
const oracle = @import("testgen").oracle;
const hier = @import("../hier_pex/root.zig");
const gpa = testing.allocator;
const io = testing.io;
const ex = gpurify.@"export";

/// Bound on one ngspice run, seconds.
const limit_s = 300;

// ---- private ----

/// The number after `key` where it opens a line of `out`.
fn valueOf(a: std.mem.Allocator, out: []const u8, key: []const u8) !f64 {
    const at = std.mem.find(u8, out, try a.print("\n{s}", .{key})) orelse return error.TestUnexpectedResult;
    var words = std.mem.tokenizeAny(u8, out[at + 1 + key.len ..], " \r\n\t");
    return std.fmt.parseFloat(f64, words.next() orelse return error.TestUnexpectedResult);
}

/// The voltages of the `count` nets inside `bytes`' cells, by the flat and
/// the hierarchical netlist of one run on `deck`.
fn expectSameVoltages(a: std.mem.Allocator, bytes: []const u8, deck: []const u8, count: usize) !void {
    const run = try hier.runPex(a, bytes, deck, true, 1);
    const hp = &run.outputs.pex_hier.?;
    const network = &run.outputs.parasitics.?;
    var cards: gpurify.hier_pex.cards.Cards = .{};
    var s: ex.subckt.Subckt = .{};
    var why: []const u8 = "";
    try gpurify.hier_pex.cards.cardsInto(a, &run.loaded, &run.extracted, &run.outputs, &cards, &why);
    try gpurify.subckt_build.buildInto(a, &run.loaded, &run.extracted, &run.outputs, "top.gds", network, &s, &why);
    var flat: std.Io.Writer.Allocating = .init(a);
    var diag: ex.Diagnostic = .{};
    const head: ex.Header = .{ .tool_version = "test", .deck_path = "t.deck", .layout_path = "t.gds" };
    try ex.netlist.writeSpice(&flat.writer, a, network, &s, "nominal", &head, &diag);

    var bench: std.Io.Writer.Allocating = .init(a);
    try bench.writer.writeAll("* one rail, two netlists\n.option rshunt=1e15 reltol=1e-9\nV1 in 0 dc 0 ac 1\n");
    for ([_][]const u8{ "flat", "hier" }, [_][]const u8{ flat.written(), try hier.spiceOf(a, &run) }) |name, text| {
        // Each file's subcircuits under names of its own.
        const own = try std.mem.replaceOwned(u8, a, text, "leaf", try a.print("{s}_leaf", .{name}));
        const ports = try std.mem.join(a, " ", try hier.wordsOf(a, own, ".subckt top "));
        try testing.expect(std.mem.find(u8, ports, "VDD") != null);
        const nodes = try std.mem.replaceOwned(u8, a, ports, "VDD", try a.print("vdd_{s}", .{name}));
        const placed = try std.mem.replaceOwned(u8, a, nodes, "SIG", try a.print("sig_{s}", .{name}));
        try bench.writer.print("{s}\nR{s} in vdd_{s} 1k\nX{s} {s} top_{s}\n", .{ try std.mem.replaceOwned(u8, a, try std.mem.replaceOwned(u8, a, own, ".subckt top ", try a.print(".subckt top_{s} ", .{name})), ".ends top\n", try a.print(".ends top_{s}\n", .{name})), name, name, name, placed, name });
    }
    try bench.writer.writeAll(".control\nset numdgt=12\nac lin 1 1e10 1e10\n");
    var nets: usize = 0;
    for (hp.inst_master, 0..) |m, i| for (hp.masters[m].role, 0..) |r, c| {
        if (r != .keep) continue;
        const n = hp.class_net[hp.inst_first[i] + c];
        try testing.expectEqual(@as(u32, @intCast(i)), cards.net_owner[n]);
        try bench.writer.print("let f{d} = mag(v(xflat.{s}#0))\nlet h{d} = mag(v(xhier.x{d}.n{d}#0))\nprint f{d} h{d}\n", .{ nets, s.net_name.items[n].?, nets, i, c, nets, nets });
        nets += 1;
    };
    try bench.writer.writeAll(".endc\n.end\n");
    try testing.expectEqual(count, nets);

    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "bench.sp", .data = bench.written() });
    var tool: oracle.Diagnostic = .{};
    const out = oracle.run(a, io, tmp.dir, &.{ "ngspice", "-b", "bench.sp" }, limit_s, &tool) catch |err| {
        std.debug.print("{s}\n{s}\n{s}\n", .{ bench.written(), tool.stdout, tool.stderr });
        return err;
    };
    errdefer std.debug.print("{s}\n{s}\n{s}\n", .{ bench.written(), out, tool.stderr });
    var moved: usize = 0;
    for (0..nets) |k| {
        const f = try valueOf(a, out, try a.print("f{d} = ", .{k}));
        const h = try valueOf(a, out, try a.print("h{d} = ", .{k}));
        try testing.expectApproxEqRel(f, h, 1e-4);
        moved += @intFromBool(f > 1e-3);
    }
    // The rail reaches the wires it couples to, one a joined cell at least.
    try testing.expect(moved >= 4);
}

// ---- tests ----

test "ngspice gives every net inside a cell the voltage the flat netlist gives it" {
    // Oracle: differential, ngspice on the two files of one layout, cut
    // two ways, for each cell of hier_pex/root.zig. The rail is driven at
    // 10 GHz through 1 kohm; each internal net floats, so its voltage is
    // what its couplings divide out of the rail's and its neighbours', and
    // a coupling on another node, or of another value, moves it. Each
    // capacitance is printed to 1e-6 fF and none here is under 0.01 fF:
    // 1e-4 relative. The second cell's wire on the rail is a region of its
    // own at each placement, and its deck puts 100 kohm between those
    // regions, near a wire's own impedance: a port on another placement's
    // region moves the voltage inside by a tenth or more.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const via = try std.mem.replaceOwned(u8, a, hier.deck, "height 1100nm sheet 2ohm", "height 1100nm sheet 200000ohm");
    const far = try std.mem.replaceOwned(u8, a, via, "height 1000nm sheet 0.1ohm", "height 1000nm sheet 10000ohm");
    try testing.expectEqual(hier.deck.len + 5 + 2, far.len);
    try expectSameVoltages(a, try hier.leaves(a, .{}), hier.deck, 4 * 3 + 4);
    try expectSameVoltages(a, try hier.leaves(a, .{ .cell = hier.fed }), far, 4 * 1 + 2);
}
