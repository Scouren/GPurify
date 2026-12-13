//! GPurify's per-corner SPEF files against OpenROAD 26Q2's `read_spef`
//! (PEX-006, P21, P23): the nominal file, one file per corner, a named
//! triplet and the sensitivity SPEF, each read by OpenROAD into a design
//! of the same three nets. Per file, whether OpenROAD reads it; per
//! single-corner file, the wire capacitance OpenROAD gives net A against
//! GPurify's total for A in that corner (ground and coupling). Held to the
//! ledger `tests/xcheck/openroad_spef.tsv` (values.zig), keyed `<file>
//! <net | -> <read | wire_cap>`. Built only with `-Dcomparison-tests=true`;
//! a missing `openroad` fails.
//!
//! OpenROAD's numbers: `read_lef` (one routing layer), `read_liberty` (one
//! buffer, unused), `read_verilog` of `top (A, B, C)`, `link_design`,
//! `read_spef`, then `report_net -digits 9 A`'s "Wire capacitance". A
//! file OpenROAD's parser refuses is `read` 0 when its message is the SPEF
//! parser's own (STA-1670); any other failure fails the test.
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
    \\layer met2 = gds(3, 0)
    \\connect conductors [met1, met2]
    \\connect touch_within_layer
    \\connect label met1 names met1
    \\connect label met2 names met2
    \\temperature 25C nominal 25C
    \\pex met1 thickness 100nm height 1000nm sheet 0.1ohm dielectric 3.9 area_cap 30aF/um2 fringe_cap 40aF/um tc1 3e-3/K tc2 1e-6/K2 dielectric_tc -2e-4/K
    \\pex met2 thickness 100nm height 2000nm sheet 0.05ohm dielectric 3.9 area_cap 20aF/um2 fringe_cap 30aF/um tc1 3e-3/K tc2 1e-6/K2
    \\corner hot temperature 125C
    \\corner wide bias met1 40nm
    \\sensitivity met1 width step 20nm
    \\
;

const verilog = "module top (A, B, C);\n  input A;\n  input B;\n  input C;\nendmodule\n";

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

/// Two met1 wires A and B 300 apart and a met2 plate C across them.
fn layout(arena: Allocator) !harness.Layout {
    var l: harness.Layout = .{};
    try l.rect(arena, "met1", 0, 0, 10000, 200);
    try l.rect(arena, "met1", 0, 500, 10000, 700);
    try l.rect(arena, "met2", 2000, -500, 4000, 1200);
    try l.label(arena, "met1", 100, 100, "A");
    try l.label(arena, "met1", 100, 600, "B");
    try l.label(arena, "met2", 3000, 300, "C");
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
/// its SPEF parser refuses the file, else net A's wire capacitance in fF.
fn openroadRead(a: Allocator, dir: std.Io.Dir, file: []const u8, spef: []const u8) !?f64 {
    const spef_path = try a.print("{s}.spef", .{file});
    try dir.writeFile(io, .{ .sub_path = spef_path, .data = spef });
    const script = try a.print("read_lef min.lef\nread_liberty min.lib\nread_verilog top.v\nlink_design top\nread_spef {s}\nreport_net -digits 9 A\nexit\n", .{spef_path});
    try dir.writeFile(io, .{ .sub_path = "run.tcl", .data = script });
    var diag: oracle.Diagnostic = .{};
    const out = oracle.run(a, io, dir, &.{ "openroad", "-no_splash", "-exit", "run.tcl" }, 600, &diag) catch |err| switch (err) {
        error.Failed => {
            const said = try std.mem.concat(a, u8, &.{ try dir.readFileAlloc(io, "stdout.txt", a, .unlimited), try dir.readFileAlloc(io, "stderr.txt", a, .unlimited) });
            if (std.mem.indexOf(u8, said, "STA-1670") != null) return null;
            return err;
        },
        else => return err,
    };
    const label = "Wire capacitance:";
    const at = std.mem.indexOf(u8, out, label) orelse {
        std.debug.print("{s}: no wire capacitance in OpenROAD's report:\n{s}\n", .{ file, out });
        return error.TestUnexpectedResult;
    };
    const rest = std.mem.trimStart(u8, out[at + label.len ..], " ");
    return try std.fmt.parseFloat(f64, rest[0 .. std.mem.findAny(u8, rest, " \n") orelse rest.len]);
}

// ---- tests ----

test "openroad: read_spef reads every per-corner file, and its wire capacitance per corner" {
    // Oracle: OpenROAD's SPEF reader on the files GPurify writes (the
    // module doc), file by file of tests/xcheck/openroad_spef.tsv; ours
    // for `read` is 1, the claim that each file is SPEF.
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

    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "top.v", .data = verilog });
    try tmp.dir.writeFile(io, .{ .sub_path = "min.lef", .data = lef });
    try tmp.dir.writeFile(io, .{ .sub_path = "min.lib", .data = liberty });

    const strings = &r.loaded.strings;
    const ports = &r.extracted.ports;
    var measured: std.ArrayList(values.Measured) = .empty;
    var report: std.Io.Writer.Allocating = .init(a);
    var diag: ex.Diagnostic = .{};
    const singles = [_]struct { []const u8, *const ParasiticNetwork }{ .{ "nominal", nominal }, .{ "hot", &corners[0].network }, .{ "wide", &corners[1].network } };
    for (singles, 0..) |s, i| {
        const head: ex.Header = .{ .tool_version = "test", .deck_path = "t.deck", .layout_path = "top", .corner = if (i == 0) null else s[0] };
        var bytes: std.Io.Writer.Allocating = .init(a);
        try ex.spef.writeSpef(&bytes.writer, a, s[1], ports, strings, &head, &diag);
        const theirs = try openroadRead(a, tmp.dir, s[0], bytes.written());
        const ours = totalCap(&r, s[1], "A");
        try report.writer.print("{s:<8} read {any} wire_cap openroad {?d} ours {d}\n", .{ s[0], theirs != null, theirs, ours });
        try measured.append(a, .{ .key = try a.print("{s} - read", .{s[0]}), .want = @floatFromInt(@intFromBool(theirs != null)), .tolerance = 1e-9, .got = .{ .value = 1 } });
        if (theirs) |w| try measured.append(a, .{ .key = try a.print("{s} A wire_cap", .{s[0]}), .want = w, .tolerance = 1e-5, .got = .{ .value = ours } });
    }

    const head: ex.Header = .{ .tool_version = "test", .deck_path = "t.deck", .layout_path = "top" };
    var triplet: std.Io.Writer.Allocating = .init(a);
    try ex.spef.writeSpefTriplet(&triplet.writer, a, .{ &corners[1].network, nominal, &corners[0].network }, .{ "wide", "nominal", "hot" }, ports, strings, &head, &diag);
    var sensitivity: std.Io.Writer.Allocating = .init(a);
    const v = &r.outputs.variations.items[0];
    try ex.spef.writeSpefSensitivity(&sensitivity.writer, a, nominal, &.{.{ .name = "met1_width", .step = v.sensitivity.step }}, &.{.{ &v.plus, &v.minus }}, ports, strings, &head, &diag);
    for ([_]struct { []const u8, []const u8 }{ .{ "triplet", triplet.written() }, .{ "sensitivity", sensitivity.written() } }) |s| {
        const theirs = try openroadRead(a, tmp.dir, s[0], s[1]);
        try report.writer.print("{s:<8} read {any}\n", .{ s[0], theirs != null });
        try measured.append(a, .{ .key = try a.print("{s} - read", .{s[0]}), .want = @floatFromInt(@intFromBool(theirs != null)), .tolerance = 1e-9, .got = .{ .value = 1 } });
    }

    try values.judgeInto(a, rel, rows, measured.items, &problems);
    if (problems.items.len != 0) std.debug.print("{s}", .{report.written()});
    for (problems.items) |p| std.debug.print("{s}\n", .{p});
    try testing.expectEqualDeep(@as([]const []const u8, &.{}), problems.items);
}
