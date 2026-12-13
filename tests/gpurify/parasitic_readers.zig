//! GPurify's parasitic files read by other tools, each from the nets'
//! ports: SPEF by OpenROAD 26Q2's `read_spef` and SPICE and DSPF by
//! ngspice 45. Both reduce a net from where it is driven, so a total that
//! equals GPurify's says every element hangs off the port node.
//!
//! OpenROAD (PEX-006, P21, P23): the nominal file, one file per corner, a named triplet, the
//! envelope and the sensitivity SPEF, each read by OpenROAD into a design
//! of the same nets: a straight wire `A`, its neighbour `B`, a plate `C`
//! across both, a branching net `T` and a net `P` labelled at both ends on
//! two layers. Per file, whether OpenROAD reads it; per file it reads and
//! net, the wire capacitance OpenROAD's `report_net` gives against
//! GPurify's total for the net (ground and coupling; for a triplet, its
//! first slot, the one OpenROAD's `read_spef` keeps). Held to the ledger `tests/xcheck/openroad_spef.tsv`
//! (values.zig), keyed `<file> <net | -> <read | wire_cap>`. Built only
//! with `-Dcomparison-tests=true`; a missing `openroad` fails.
//!
//! OpenROAD's numbers: `read_lef` (one routing layer), `read_liberty` (one
//! buffer, unused), `read_verilog` of `top` with one input per net,
//! `link_design`, `read_spef`, then `report_net -digits 9` per net. It
//! reduces each net from its driver pin, the port, so a wire capacitance
//! equal to the net's total says every element is reached from the port
//! node. A file OpenROAD's parser refuses is `read` 0 when its message is
//! the SPEF parser's own (STA-1670); any other failure fails the test.
//!
//! ngspice (PEX-017): the netlist the CLI writes with `--format spice` and
//! with `--format dspf`, each net driven at its port by an AC source
//! (1 V at 1 kHz on the net measured, 0 V on the others); the imaginary
//! part of that source's current over 2π·1 kHz is the net's capacitance,
//! the resistances (tens of ohms against hundreds of gigaohms) moving it
//! by far less than the files' six decimals.
//!
//! Contents: tests only.

const std = @import("std");
const Allocator = std.mem.Allocator;
const testing = std.testing;
const paths = @import("paths");
const extract = @import("extract");
const ParasiticNetwork = extract.network.ParasiticNetwork;
const gpurify = @import("gpurify");
const oracle = @import("testgen").oracle;
const harness = @import("harness.zig");
const values = @import("../foundry/values.zig");
const Problems = @import("../foundry/ledger.zig").Problems;
const gpa = testing.allocator;
const io = testing.io;
const ex = gpurify.@"export";

const deck =
    \\grid 1nm
    \\extraction rcc coupling_halo 10
    \\layer met1 = gds(1, 0)
    \\layer via1 = gds(2, 0)
    \\layer met2 = gds(3, 0)
    \\connect conductors [met1, met2]
    \\connect touch_within_layer
    \\connect via via1 [met1, met2]
    \\connect label met1 names met1
    \\connect label met2 names met2
    \\temperature 25C nominal 25C
    \\pex met1 thickness 100nm height 1000nm sheet 0.1ohm dielectric 3.9 area_cap 30aF/um2 fringe_cap 40aF/um tc1 3e-3/K tc2 1e-6/K2 dielectric_tc -2e-4/K
    \\pex via1 thickness 100nm height 1100nm sheet 2ohm dielectric 3.9 area_cap 0aF/um2 fringe_cap 0aF/um tc1 0/K tc2 0/K2
    \\pex met2 thickness 100nm height 2000nm sheet 0.05ohm dielectric 3.9 area_cap 20aF/um2 fringe_cap 30aF/um tc1 3e-3/K tc2 1e-6/K2
    \\corner hot temperature 125C
    \\corner wide bias met1 40nm
    \\sensitivity met1 width step 20nm
    \\
;

/// The nets, each a port of `top`.
const nets = [_][]const u8{ "A", "B", "C", "T", "P" };

const verilog = "module top (A, B, C, T, P);\n  input A;\n  input B;\n  input C;\n  input T;\n  input P;\nendmodule\n";

const lef =
    \\VERSION 5.8 ;
    \\UNITS
    \\  DATABASE MICRONS 1000 ;
    \\END UNITS
    \\LAYER met1
    \\  TYPE ROUTING ;
    \\  DIRECTION HORIZONTAL ;
    \\  PITCH 0.34 ;
    \\  WIDTH 0.14 ;
    \\END met1
    \\END LIBRARY
    \\
;

const liberty =
    \\library (min) {
    \\  delay_model : table_lookup;
    \\  time_unit : "1ns";
    \\  voltage_unit : "1V";
    \\  current_unit : "1mA";
    \\  pulling_resistance_unit : "1kohm";
    \\  leakage_power_unit : "1nW";
    \\  capacitive_load_unit (1,ff);
    \\  cell (BUF) {
    \\    area : 1;
    \\    pin (A) { direction : input; capacitance : 1; }
    \\    pin (Y) { direction : output; function : "A"; }
    \\  }
    \\}
    \\
;

// ---- private ----

/// Met1 wires A and B 300 apart under a met2 plate C; T, a met1 bar with
/// a stem off its middle; P, a met1 wire up a via to a met2 wire, labelled
/// on both.
fn layout(arena: Allocator) !harness.Layout {
    var l: harness.Layout = .{};
    try l.rect(arena, "met1", 0, 0, 10000, 200);
    try l.rect(arena, "met1", 0, 500, 10000, 700);
    try l.rect(arena, "met2", 2000, -500, 4000, 1200);
    try l.rect(arena, "met1", 0, 2000, 6000, 2200);
    try l.rect(arena, "met1", 2900, 2200, 3100, 5000);
    try l.rect(arena, "met1", 0, 6000, 8000, 6200);
    try l.rect(arena, "via1", 7800, 6000, 8000, 6200);
    try l.rect(arena, "met2", 7800, 6000, 8000, 9000);
    try l.label(arena, "met1", 100, 100, "A");
    try l.label(arena, "met1", 100, 600, "B");
    try l.label(arena, "met2", 3000, 300, "C");
    try l.label(arena, "met1", 100, 2100, "T");
    try l.label(arena, "met1", 100, 6100, "P");
    try l.label(arena, "met2", 7900, 8900, "P");
    return l;
}

/// Every capacitance with an end on net `name`: its `*D_NET` total.
fn totalCap(r: *const gpurify.Run, n: *const ParasiticNetwork, name: []const u8) f64 {
    const net = @backingInt(r.extracted.ports.netOf(r.loaded.strings.get(name).?).?);
    var total: f64 = 0;
    for (n.from.items, n.to.items, n.kind.items, n.value.items) |from, to, k, v| {
        if (k != .ground_cap and k != .coupling_cap) continue;
        const p = n.node_net.items[@backingInt(from)];
        const q: ?u32 = if (to == .ground) null else n.node_net.items[@backingInt(to)];
        if (p == net or q == net) total += v;
    }
    return total;
}

/// OpenROAD reading `spef` (written to `dir` as `<file>.spef`): null when
/// its SPEF parser refuses the file, else each of `nets`' wire capacitance
/// in fF.
fn openroadRead(a: Allocator, dir: std.Io.Dir, file: []const u8, spef: []const u8) !?[nets.len]f64 {
    const spef_path = try a.print("{s}.spef", .{file});
    try dir.writeFile(io, .{ .sub_path = spef_path, .data = spef });
    var script: std.Io.Writer.Allocating = .init(a);
    try script.writer.print("read_lef min.lef\nread_liberty min.lib\nread_verilog top.v\nlink_design top\nread_spef {s}\n", .{spef_path});
    for (nets) |n| try script.writer.print("report_net -digits 9 {s}\n", .{n});
    try script.writer.writeAll("exit\n");
    try dir.writeFile(io, .{ .sub_path = "run.tcl", .data = script.written() });
    var diag: oracle.Diagnostic = .{};
    const out = oracle.run(a, io, dir, &.{ "openroad", "-no_splash", "-exit", "run.tcl" }, 600, &diag) catch |err| switch (err) {
        error.Failed => {
            const said = try std.mem.concat(a, u8, &.{ try dir.readFileAlloc(io, "stdout.txt", a, .unlimited), try dir.readFileAlloc(io, "stderr.txt", a, .unlimited) });
            if (std.mem.indexOf(u8, said, "STA-1670") != null) return null;
            return err;
        },
        else => return err,
    };
    var caps: [nets.len]f64 = undefined;
    var rest = out;
    for (nets, &caps) |n, *cap| {
        const at = std.mem.indexOf(u8, rest, try a.print("Net {s}\n", .{n})) orelse return missing(file, n, out);
        rest = rest[at..];
        const label = "Wire capacitance:";
        const v = std.mem.indexOf(u8, rest, label) orelse return missing(file, n, out);
        const tail = std.mem.trimStart(u8, rest[v + label.len ..], " ");
        cap.* = try std.fmt.parseFloat(f64, tail[0 .. std.mem.findAny(u8, tail, " \n") orelse tail.len]);
    }
    return caps;
}

fn missing(file: []const u8, n: []const u8, out: []const u8) error{TestUnexpectedResult} {
    std.debug.print("{s}: no wire capacitance for net {s} in OpenROAD's report:\n{s}\n", .{ file, n, out });
    return error.TestUnexpectedResult;
}

/// ngspice's capacitance at each of `nets`' ports, in fF: `netlist`
/// written to `file` and included, `instance` (a call of its `.subckt`,
/// or nothing for bare cards) placed, every port driven (module doc).
fn ngspiceCaps(a: Allocator, dir: std.Io.Dir, file: []const u8, netlist: []const u8, instance: []const u8) ![nets.len]f64 {
    try dir.writeFile(io, .{ .sub_path = file, .data = netlist });
    var caps: [nets.len]f64 = undefined;
    for (nets, &caps) |n, *cap| {
        var bench: std.Io.Writer.Allocating = .init(a);
        try bench.writer.print("* {s} at {s}\n.include {s}\n.option rshunt=1e12\n{s}", .{ file, n, file, instance });
        for (nets) |m| try bench.writer.print("V{s} {s} 0 dc 0 ac {d}\n", .{ m, m, @intFromBool(std.mem.eql(u8, m, n)) });
        try bench.writer.print(".control\nset numdgt=12\nac lin 1 1e3 1e3\nlet cap = -imag(i(V{s}))/(2*pi*1e3)*1e15\nprint cap\n.endc\n.end\n", .{n});
        try dir.writeFile(io, .{ .sub_path = "bench.sp", .data = bench.written() });
        var diag: oracle.Diagnostic = .{};
        const out = try oracle.run(a, io, dir, &.{ "ngspice", "-b", "bench.sp" }, 600, &diag);
        const at = std.mem.indexOf(u8, out, "cap = ") orelse return missing(file, n, out);
        const tail = out[at + "cap = ".len ..];
        cap.* = try std.fmt.parseFloat(f64, std.mem.trimEnd(u8, tail[0 .. std.mem.findScalar(u8, tail, '\n') orelse tail.len], " \r"));
    }
    return caps;
}

/// The capacitances with an end on net `name`: rounding each to the
/// file's six decimals of fF moves their sum by at most half a unit each.
fn roundingBound(r: *const gpurify.Run, n: *const ParasiticNetwork, name: []const u8) f64 {
    const net = @backingInt(r.extracted.ports.netOf(r.loaded.strings.get(name).?).?);
    var count: f64 = 0;
    for (n.from.items, n.to.items, n.kind.items) |from, to, k| {
        if (k != .ground_cap and k != .coupling_cap) continue;
        const p = n.node_net.items[@backingInt(from)];
        const q: ?u32 = if (to == .ground) null else n.node_net.items[@backingInt(to)];
        if (p == net or q == net) count += 1;
    }
    return count * 0.5e-6;
}

// ---- tests ----

test "openroad: read_spef reads every per-corner file, each net's wire capacitance its total" {
    // Oracle: OpenROAD's SPEF reader on the files GPurify writes (the
    // module doc), file by file and net by net of
    // tests/xcheck/openroad_spef.tsv; ours for `read` is 1, the claim that
    // each file is SPEF.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const rel = "tests/xcheck/openroad_spef.tsv";
    var problems: Problems = .empty;
    const rows = try values.read(a, rel, try std.Io.Dir.cwd().readFileAlloc(io, try a.print("{s}/{s}", .{ paths.root, rel }), a, .unlimited), &problems);

    var f: harness.Fixture = .init("openroad_spef", &.{"PEX-006"}, deck, .{ .pex = true });
    f.layout = try layout(a);
    const r = try harness.run(a, &f);
    try testing.expect(r.summary.pex == .ran);
    const nominal = &r.outputs.parasitics.?;
    const corners = r.outputs.corners.items;
    try testing.expectEqual(2, corners.len);
    try testing.expectEqual(1, r.outputs.variations.items.len);
    const pins = try a.alloc(gpurify.foreign.NodeId, r.extracted.nets.netCount());
    try gpurify.subckt_build.pinNodesInto(a, &r.loaded, &r.extracted, &r.outputs, nominal, pins);

    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "top.v", .data = verilog });
    try tmp.dir.writeFile(io, .{ .sub_path = "min.lef", .data = lef });
    try tmp.dir.writeFile(io, .{ .sub_path = "min.lib", .data = liberty });

    const strings = &r.loaded.strings;
    const ports = &r.extracted.ports;
    var diag: ex.Diagnostic = .{};
    const head: ex.Header = .{ .tool_version = "test", .deck_path = "t.deck", .layout_path = "top" };
    // Each file, and the network whose totals OpenROAD should read from it
    // (for a triplet, its first slot, the one `read_spef` keeps); null for
    // the sensitivity SPEF.
    const Case = struct { name: []const u8, text: []const u8, want: ?*const ParasiticNetwork };
    var cases: std.ArrayList(Case) = .empty;
    const singles = [_]struct { []const u8, *const ParasiticNetwork }{ .{ "nominal", nominal }, .{ "hot", &corners[0].network }, .{ "wide", &corners[1].network } };
    for (singles, 0..) |s, i| {
        var state = head;
        state.corner = if (i == 0) null else s[0];
        var bytes: std.Io.Writer.Allocating = .init(a);
        try ex.spef.writeSpef(&bytes.writer, a, s[1], ports, strings, pins, &state, &diag);
        try cases.append(a, .{ .name = s[0], .text = bytes.written(), .want = s[1] });
    }
    var triplet: std.Io.Writer.Allocating = .init(a);
    try ex.spef.writeSpefTriplet(&triplet.writer, a, .{ &corners[1].network, nominal, &corners[0].network }, .{ "wide", "nominal", "hot" }, ports, strings, pins, &head, &diag);
    try cases.append(a, .{ .name = "triplet", .text = triplet.written(), .want = &corners[1].network });
    var envelope: std.Io.Writer.Allocating = .init(a);
    try ex.spef.writeSpefCorners(&envelope.writer, a, nominal, &.{ &corners[0].network, &corners[1].network }, ports, strings, pins, &head, &diag);
    var three: [3]ParasiticNetwork = @splat(.empty);
    try ex.envelope.envelopeInto(a, nominal, &.{ &corners[0].network, &corners[1].network }, &three, &diag);
    try cases.append(a, .{ .name = "envelope", .text = envelope.written(), .want = &three[0] });
    var sensitivity: std.Io.Writer.Allocating = .init(a);
    const v = &r.outputs.variations.items[0];
    try ex.spef.writeSpefSensitivity(&sensitivity.writer, a, nominal, &.{.{ .name = "met1_width", .step = v.sensitivity.step }}, &.{.{ &v.plus, &v.minus }}, ports, strings, pins, &head, &diag);
    try cases.append(a, .{ .name = "sensitivity", .text = sensitivity.written(), .want = null });

    var measured: std.ArrayList(values.Measured) = .empty;
    var report: std.Io.Writer.Allocating = .init(a);
    for (cases.items) |c| {
        const theirs = try openroadRead(a, tmp.dir, c.name, c.text);
        try report.writer.print("{s:<11} read {any}\n", .{ c.name, theirs != null });
        try measured.append(a, .{ .key = try a.print("{s} - read", .{c.name}), .want = @floatFromInt(@intFromBool(theirs != null)), .tolerance = 1e-9, .got = .{ .value = 1 } });
        const caps = theirs orelse continue;
        const want = c.want orelse continue;
        for (nets, caps) |n, cap| {
            const ours = totalCap(&r, want, n);
            try report.writer.print("  {s} openroad {d} ours {d}\n", .{ n, cap, ours });
            try measured.append(a, .{ .key = try a.print("{s} {s} wire_cap", .{ c.name, n }), .want = cap, .tolerance = 1e-5, .got = .{ .value = ours } });
        }
    }

    try values.judgeInto(a, rel, rows, measured.items, &problems);
    if (problems.items.len != 0) std.debug.print("{s}", .{report.written()});
    for (problems.items) |p| std.debug.print("{s}\n", .{p});
    try testing.expectEqualDeep(@as([]const []const u8, &.{}), problems.items);
}

test "ngspice: each net's capacitance from its port in the spice and dspf netlists" {
    // Oracle: ngspice 45 reading the SPICE `.subckt` and the DSPF cards
    // the CLI writes (the module doc), at the nominal stack and corner
    // `hot`: each net's AC capacitance at its port equals GPurify's total
    // for the net within the files' rounding.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var f: harness.Fixture = .init("parasitic_readers", &.{"PEX-017"}, deck, .{ .pex = true });
    f.layout = try layout(a);
    const r = try harness.run(a, &f);
    try testing.expect(r.summary.pex == .ran);
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const head: ex.Header = .{ .tool_version = "test", .deck_path = "t.deck", .layout_path = "top.gds" };
    var failed = false;
    for ([_]struct { []const u8, *const ParasiticNetwork }{ .{ "nominal", &r.outputs.parasitics.? }, .{ "hot", &r.outputs.corners.items[0].network } }) |state| {
        var s: ex.subckt.Subckt = .{};
        var why: []const u8 = "";
        try gpurify.subckt_build.buildInto(a, &r.loaded, &r.extracted, &r.outputs, "top.gds", state[1], &s, &why);
        var diag: ex.Diagnostic = .{};
        var spice: std.Io.Writer.Allocating = .init(a);
        try ex.netlist.writeSpice(&spice.writer, a, state[1], &s, state[0], &head, &diag);
        var dspf: std.Io.Writer.Allocating = .init(a);
        try ex.dspf.writeDspfSubckt(&dspf.writer, a, state[1], &s, &head, &diag);
        var call: std.Io.Writer.Allocating = .init(a);
        try call.writer.writeAll("X1");
        for (s.pin_net.items) |n| try call.writer.print(" {s}", .{s.net_name.items[n].?});
        try call.writer.print(" {s}\n", .{s.name});
        for ([_]struct { []const u8, []const u8, []const u8 }{ .{ "spice", spice.written(), call.written() }, .{ "dspf", dspf.written(), "" } }) |format| {
            const caps = try ngspiceCaps(a, tmp.dir, try a.print("{s}.{s}", .{ state[0], format[0] }), format[1], format[2]);
            for (nets, caps) |n, cap| {
                const ours = totalCap(&r, state[1], n);
                const bound = roundingBound(&r, state[1], n) + 1e-9 * ours;
                if (@abs(cap - ours) <= bound) continue;
                std.debug.print("{s} {s} net {s}: ngspice {d} fF, ours {d} fF, allowed {e}\n", .{ state[0], format[0], n, cap, ours, bound });
                failed = true;
            }
        }
    }
    try testing.expect(!failed);
}
