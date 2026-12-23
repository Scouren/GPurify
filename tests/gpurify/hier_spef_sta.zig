//! The hierarchical SPEF read by OpenSTA (catalog PEX-019; `sta` of
//! `nix develop .#comparison`, under `-Dcomparison-tests`; missing, it
//! fails): each cell's file into every instance of it (`read_spef -path`),
//! then the top's, on a hierarchical Verilog of the same circuit, against
//! the flat SPEF of the same run on a flat one.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const gpurify = @import("gpurify");
const oracle = @import("testgen").oracle;
const hier = @import("hier_pex/root.zig");
const openroad_cells = @import("openroad_cells.zig");
const NodeId = gpurify.foreign.NodeId;
const cards_ = gpurify.hier_pex.cards;
const gpa = testing.allocator;
const io = testing.io;
const ex = gpurify.@"export";

/// Bound on one OpenSTA run, seconds.
const limit_s = 600;

/// Four sky130 flip-flops 20 um apart, the left two's VPWR rails joined by a
/// met2 strap along their left ends through a cut in each. A net within
/// met2's reach of the strap, 3.6 um, is extracted in the top; the cell is
/// 7.36 um long, so the nets of its right half are not. No net has a label:
/// the flat file lists a labelled net's port and not its device pins.
const cell = "sky130_fd_sc_hd__dfxtp_1";
const strap: hier.Over = .{
    .rects = &.{ .{ 69, 20, .{ 0, 2500, 400, 22940 } }, .{ 68, 44, .{ 125, 2640, 275, 2790 } }, .{ 68, 44, .{ 125, 22640, 275, 22790 } } },
};

/// One net to compare: its name and its driver and loads' pins in one
/// design. No driver: a net of gates or sources alone, which OpenSTA
/// holds no parasitics for.
const Asked = struct { net: []const u8, driver: ?[]const u8, loads: []const []const u8 };

/// The devices as Verilog instances, `name` and `net` each design's own.
const Verilog = struct {
    w: *std.Io.Writer,
    a: Allocator,
    s: *const ex.subckt.Subckt,

    fn pinOf(v: Verilog, d: u32, k: usize) ![]const u8 {
        var pin: std.Io.Writer.Allocating = .init(v.a);
        try ex.subckt.writePin(&pin.writer, v.s.device_kind.items[d], @intCast(k));
        return pin.written();
    }

    fn device(v: Verilog, d: u32, name: []const u8, nets: []const []const u8) !void {
        try v.w.print("  {s} {s} (", .{ v.s.device_model.items[d], name });
        for (nets, 0..) |n, k| try v.w.print("{s}.{s}({s})", .{ if (k > 0) ", " else "", try v.pinOf(d, k), n });
        try v.w.writeAll(");\n");
    }
};

const head: ex.Header = .{ .tool_version = "test", .deck_path = "sky130", .layout_path = "top.gds" };

// ---- private ----

/// The name of device `j` of its subcircuit.
fn nameOf(a: Allocator, s: *const ex.subckt.Subckt, d: u32, j: usize) ![]const u8 {
    return gpurify.subckt_build.layoutName(a, s.device_kind.items[d], s.device_called.items[d], s.terminalsOf(d).nets.len, j);
}

/// The cells as modules, a port per terminal on a net of the top's
/// (`t<j>_<k>`, as the SPICE subcircuit has them), and the top.
fn hierVerilog(a: Allocator, hp: *const gpurify.hier_pex.HierPex, cards: *const cards_.Cards, names: []const ?[]const u8) ![]const u8 {
    var out: std.Io.Writer.Allocating = .init(a);
    const s = &cards.flat;
    const v: Verilog = .{ .w = &out.writer, .a = a, .s = s };
    for (hp.masters, cards.master) |*m, devices| {
        var ports: std.ArrayList(u8) = .empty;
        var body: std.Io.Writer.Allocating = .init(a);
        const inner: Verilog = .{ .w = &body.writer, .a = a, .s = s };
        for (devices, 0..) |d, j| {
            const from = s.terminal_start.items[d];
            const nets = try a.alloc([]const u8, s.terminalsOf(d).nets.len);
            for (nets, cards.terminal[from..][0..nets.len], 0..) |*n, t, k| switch (t) {
                .inner => |in| n.* = try a.print("n{d}", .{in.class}),
                .pin => {
                    n.* = try a.print("t{d}_{d}", .{ j, k });
                    try ports.print(a, "{s}{s}", .{ if (ports.items.len > 0) ", " else "", n.* });
                },
            };
            try inner.device(d, try nameOf(a, s, d, j), nets);
        }
        try out.writer.print("module {s} ({s});\n", .{ m.name, ports.items });
        if (ports.items.len > 0) try out.writer.print("  inout {s};\n", .{ports.items});
        try out.writer.print("{s}endmodule\n", .{body.written()});
    }
    try out.writer.writeAll("module top ();\n");
    for (hp.inst_master, cards.inst, 0..) |m, devices, i| {
        try out.writer.print("  {s} X{d} (", .{ hp.masters[m].name, i });
        var any = false;
        for (devices.items, 0..) |d, j| {
            const from = s.terminal_start.items[d];
            for (s.terminalsOf(d).nets, 0..) |n, k| if (cards.terminal[from + k] == .pin) {
                try out.writer.print("{s}.t{d}_{d}({s})", .{ if (any) ", " else "", j, k, names[n].? });
                any = true;
            };
        }
        try out.writer.writeAll(");\n");
    }
    for (cards.top, 0..) |d, j| {
        const nets = try a.alloc([]const u8, s.terminalsOf(d).nets.len);
        for (nets, s.terminalsOf(d).nets) |*n, id| n.* = names[id].?;
        try v.device(d, try nameOf(a, s, d, j), nets);
    }
    try out.writer.writeAll("endmodule\n");
    return out.written();
}

/// OpenSTA's report on `asked` after `reads`.
fn report(a: Allocator, dir: std.Io.Dir, verilog: []const u8, reads: []const u8, asked: []const Asked) ![]const u8 {
    var script: std.Io.Writer.Allocating = .init(a);
    const w = &script.writer;
    try w.print("read_liberty cells.lib\nread_verilog {s}\nlink_design top\n{s}report_parasitic_annotation -report_unannotated\n", .{ verilog, reads });
    for (asked, 0..) |net, k| {
        try w.print("puts \"cap{d}\"\nreport_net -digits 9 {{{s}}}\n", .{ k, net.net });
        const driver = net.driver orelse continue;
        try w.print("set drv [get_pins {{{s}}}]\nputs \"pi{d} [sta::find_pi_elmore $drv rise max]\"\n", .{ driver, k });
        for (net.loads, 0..) |load, l| try w.print("puts \"elmore{d}_{d} [sta::find_elmore $drv [get_pins {{{s}}}] rise max]\"\n", .{ k, l, load });
    }
    try w.writeAll("exit\n");
    try dir.writeFile(io, .{ .sub_path = "run.tcl", .data = script.written() });
    var diag: oracle.Diagnostic = .{};
    return oracle.run(a, io, dir, &.{ "sta", "-no_splash", "-no_init", "-exit", "run.tcl" }, limit_s, &diag) catch |err| {
        std.debug.print("{t}\n{s}\n{s}\n{s}\n", .{ err, script.written(), diag.stdout, diag.stderr });
        return err;
    };
}

/// The `count` numbers after `prefix`, on the first line it opens past
/// `after`.
fn numbers(out: []const u8, after: []const u8, prefix: []const u8, comptime count: usize) ![count]f64 {
    const from = std.mem.find(u8, out, after) orelse return missing(out, after);
    const at = std.mem.findPos(u8, out, from, prefix) orelse return missing(out, prefix);
    var words = std.mem.tokenizeAny(u8, out[at + prefix.len ..], " \n");
    var got: [count]f64 = undefined;
    for (&got) |*g| g.* = std.fmt.parseFloat(f64, words.next() orelse return missing(out, prefix)) catch return missing(out, prefix);
    return got;
}

fn missing(out: []const u8, what: []const u8) error{TestUnexpectedResult} {
    std.debug.print("no `{s}` in OpenSTA's report:\n{s}\n", .{ what, out });
    return error.TestUnexpectedResult;
}

test "opensta reads a hierarchical SPEF as it reads the flat one: every net's capacitance, every pin's Elmore delay" {
    // Oracle: differential, OpenSTA on the run's two SPEFs, each on the
    // Verilog of its own cut. Per net: the wire capacitance, the reduced
    // pi model at its driver, a transistor's drain, and the Elmore delay to
    // each other pin, inside a cell and across the strap from one cell to
    // another. Values are printed to 1e-6 fF and ohm, and OpenSTA holds
    // single precision: 1e-4 relative. And no pin of the hierarchical
    // design is left without its wire.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const bytes = try hier.arrayOf(a, "sky130/" ++ cell ++ ".gds", cell, .{ 20000, 20000 }, strap);
    const run = try hier.runPex(a, bytes, "sky130", true, 4);
    const hp = &run.outputs.pex_hier.?;
    const network = &run.outputs.parasitics.?;
    var plan: ex.hier_spef.Plan = .{};
    var cards: cards_.Cards = .{};
    var why: []const u8 = "";
    var diag: ex.Diagnostic = .{};
    try gpurify.hier_pex.planInto(a, &run.loaded, &run.extracted, &run.outputs, &plan);
    try cards_.cardsInto(a, &run.loaded, &run.extracted, &run.outputs, &cards, &why);
    const s = &cards.flat;
    // The nets of the output's half stay in each cell; the strap takes the
    // rest.
    try testing.expect(run.outputs.pex_trace.internal_nets >= 4 * 3);

    // The flat files: the writer lists a net's device pins when it has no
    // port, so none has.
    var flat: std.Io.Writer.Allocating = .init(a);
    const no_port = try a.alloc(NodeId, s.pin_node.items.len);
    @memset(no_port, .ground);
    try ex.spef.writeSpef(&flat.writer, a, network, .{ .ports = &run.extracted.ports, .strings = &run.loaded.strings, .pin_node = no_port, .subckt = s }, &head, &diag);
    const files = try openroad_cells.filesOf(a, s, "top", &.{}, "input", .every_net);
    const drains = try std.mem.replaceOwned(u8, a, files.lib, "pin (d) { direction : input", "pin (d) { direction : output");
    try testing.expect(!std.mem.eql(u8, drains, files.lib));

    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var reads: std.ArrayList(u8) = .empty;
    for (hp.masters, 0..) |*m, k| {
        var doc: std.Io.Writer.Allocating = .init(a);
        try ex.hier_spef.writeMasterSpef(&doc.writer, a, hp, &plan, &cards, k, &head, &diag);
        try tmp.dir.writeFile(io, .{ .sub_path = try a.print("{s}.spef", .{m.name}), .data = doc.written() });
    }
    for (hp.inst_master, 0..) |m, i| try reads.print(a, "read_spef -reduce -path X{d} {s}.spef\n", .{ i, hp.masters[m].name });
    try reads.appendSlice(a, "read_spef -reduce top.spef\n");
    var top: std.Io.Writer.Allocating = .init(a);
    try ex.hier_spef.writeTopSpef(&top.writer, a, hp, &.{network.*}, &plan, &cards, &run.extracted.ports, &head, &diag);
    for ([_][2][]const u8{ .{ "flat.spef", flat.written() }, .{ "flat.v", files.verilog }, .{ "cells.lib", drains }, .{ "top.spef", top.written() }, .{ "hier.v", try hierVerilog(a, hp, &cards, plan.top.net_name) } }) |f|
        try tmp.dir.writeFile(io, .{ .sub_path = f[0], .data = f[1] });

    // Where each flat device is written: its name by path.
    const path = try a.alloc([]const u8, s.deviceCount());
    for (cards.inst, 0..) |devices, i| for (devices.items, 0..) |d, j| {
        path[d] = try a.print("X{d}/{s}", .{ i, try nameOf(a, s, d, j) });
    };
    for (cards.top, 0..) |d, j| path[d] = try nameOf(a, s, d, j);
    var on: std.ArrayList(ex.subckt.Terminal) = .empty;
    try ex.subckt.terminalsByNetInto(a, s, &on);
    var asked: [2]std.ArrayList(Asked) = @splat(.empty);
    const verilog: Verilog = .{ .w = undefined, .a = a, .s = s };
    var across: usize = 0;
    for (s.net_name.items, 0..) |name, n| {
        const pins = ex.subckt.terminalsOn(on.items, @intCast(n));
        if (network.firstNode(@intCast(n)) == null or pins.len == 0) continue;
        const inner = cards.net_owner[n] != cards_.none;
        across += @intFromBool(!inner);
        const hier_name = if (inner) try a.print("X{d}/n{d}", .{ cards.net_owner[n], cards.net_class[n] }) else plan.top.net_name[n].?;
        for (&asked, [_][]const []const u8{ s.device_name.items, path }, [_][]const u8{ name.?, hier_name }) |*list, device, net| {
            var driver: ?[]const u8 = null;
            var loads: std.ArrayList([]const u8) = .empty;
            for (pins) |t| {
                const kind = try verilog.pinOf(t.device, t.position);
                const pin = try a.print("{s}/{s}", .{ device[t.device], kind });
                if (driver == null and std.mem.eql(u8, kind, "d")) driver = pin else try loads.append(a, pin);
            }
            try list.append(a, .{ .net = net, .driver = driver, .loads = loads.items });
        }
    }
    // The strapped rail, and what the strap's reach takes from every cell.
    try testing.expect(across >= 3);

    const one = try report(a, tmp.dir, "flat.v", "read_spef -reduce flat.spef\n", asked[0].items);
    const two = try report(a, tmp.dir, "hier.v", reads.items, asked[1].items);
    errdefer std.debug.print("flat:\n{s}\nhierarchical:\n{s}\n", .{ one, two });
    try testing.expect(std.mem.find(u8, two, "Found 0 partially unannotated drivers.") != null);
    var elmores: usize = 0;
    var driven: usize = 0;
    var longest: f64 = 0;
    for (asked[0].items, asked[1].items, 0..) |x, y, k| {
        errdefer std.debug.print("net {s}, {s}\n", .{ x.net, y.net });
        try testing.expectEqual(x.driver == null, y.driver == null);
        // OpenSTA has a net's parasitics from its driver on.
        if (x.driver == null) continue;
        const cap = try a.print("cap{d}\n", .{k});
        const c1 = try numbers(one, cap, "Wire capacitance:", 1);
        const c2 = try numbers(two, cap, "Wire capacitance:", 1);
        try testing.expect(c1[0] > 0);
        try testing.expectApproxEqRel(c1[0], c2[0], 1e-4);
        driven += 1;
        const pi = try a.print("pi{d} ", .{k});
        for (try numbers(one, pi, pi, 3), try numbers(two, pi, pi, 3)) |p, q| try testing.expectApproxEqRel(p, q, 1e-4);
        for (0..x.loads.len) |l| {
            const key = try a.print("elmore{d}_{d} ", .{ k, l });
            const e1 = try numbers(one, key, key, 1);
            const e2 = try numbers(two, key, key, 1);
            try testing.expectApproxEqRel(e1[0], e2[0], 1e-4);
            elmores += @intFromBool(e1[0] > 0);
            longest = @max(longest, e1[0]);
        }
    }
    // A reader that annotated nothing would agree at zero.
    try testing.expect(driven >= 8 and elmores >= 8 and longest > 0);
}
