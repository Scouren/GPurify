//! The netlist and layer-map readers against the tools that read the same
//! files (`-Dcomparison-tests=true`, inside `nix develop .#comparison`):
//! Netgen's per-cell device and net counts for SPICE and structural
//! Verilog, and KLayout's reading of a `.lyp` and a `.lyt`. A missing tool
//! fails, never skips.

const std = @import("std");
const testing = std.testing;
const ingest = @import("ingest");
const geom = @import("geom");
const nl = ingest.netlist;
const lm = ingest.layermap;
const layermap_files = @import("../layermap.zig");
const gpa = testing.allocator;
const io = testing.io;

/// A SPICE top over an included library: `.global`, `.param` with an
/// expression, a parameterised subcircuit placed with an override, `.model`.
const spice_top =
    \\* constructs
    \\.global vdd vss
    \\.param wn=1u wp='2*wn'
    \\.include lib/cells.sp
    \\.subckt top in out
    \\X1 in m inv
    \\X2 m out inv w=wp
    \\R1 out n2 rmod
    \\C1 n2 vss 1p cmod
    \\.ends
    \\
;
const spice_cells =
    \\.model rmod r
    \\.model cmod c
    \\.subckt inv a y w=1u
    \\M0 y a vss vss nfet w=w l=0.15u
    \\M1 y a vdd vdd pfet w='w*2' l=0.15u
    \\.ends
    \\
;

/// A Verilog top over a SPICE cell library: a macro and `ifdef, instance
/// arrays with connections split and given whole, a part select.
const verilog_cells =
    \\.subckt INV A Y VDD VSS
    \\M0 Y A VSS VSS nfet
    \\M1 Y A VDD VDD pfet
    \\.ends
    \\.subckt REG D[1] D[0] Q VDD VSS
    \\M0 Q D[1] VSS VSS nfet
    \\M1 Q D[0] VDD VDD pfet
    \\.ends
    \\
;
const verilog_top =
    \\`define USE_POWER_PINS
    \\module TOP (d, q, w, z,
    \\`ifdef USE_POWER_PINS
    \\  VDD, VSS
    \\`endif
    \\);
    \\  input [1:0] d; output [1:0] q; output [1:0] z; input [3:0] w;
    \\`ifdef USE_POWER_PINS
    \\  inout VDD; inout VSS;
    \\`endif
    \\  wire n;
    \\  INV u [1:0] (.A(d), .Y(q), .VDD(VDD), .VSS(VSS));
    \\  REG r [0:1] (.D(w), .Q(z), .VDD(VDD), .VSS(VSS));
    \\  INV t (.A(d[0]), .Y(n), .VDD(VDD), .VSS(VSS));
    \\endmodule
    \\
;

/// One cell's counts as Netgen's `describe` prints them.
const Counts = struct { name: []const u8, devices: u32, nets: u32 };

/// Prints each leaf of the `.lyp`, then the `.lyt`'s mapped pairs in the
/// order its layer map lists them.
const klayout_script =
    \\import pya
    \\v = pya.LayoutView()
    \\v.load_layer_props(lyp)
    \\it = v.begin_layers()
    \\while not it.at_end():
    \\    n = it.current()
    \\    if not n.has_children():
    \\        print("P %s %d/%d" % (n.name or n.source_name, n.source_layer, n.source_datatype))
    \\    it.next()
    \\t = pya.Technology.create_technology("probe")
    \\t.load(lyt)
    \\o = t.load_layout_options
    \\m = o.layer_map
    \\for line in m.to_string().splitlines():
    \\    l, d = [int(x) for x in line.split(":")[0].strip().split("/")]
    \\    print("T %s %d/%d" % (m.mapping(m.logical(pya.LayerInfo(l, d))).name, l, d))
    \\
;

// ---- private ----

/// Runs Netgen on `script` plus a `describe` of every cell, in `dir`;
/// returns each cell's counts.
fn netgen(a: std.mem.Allocator, dir: std.Io.Dir, script: []const u8) ![]const Counts {
    const tcl = try std.mem.concat(a, u8, &.{ script, "foreach c [cells list $f] { describe \"$f $c\" }\n" });
    try dir.writeFile(io, .{ .sub_path = "count.tcl", .data = tcl });
    const out = try run(a, dir, &.{ "netgen", "-batch", "source", "count.tcl" });
    var cells: std.ArrayList(Counts) = .empty;
    var lines = std.mem.splitScalar(u8, out, '\n');
    while (lines.next()) |line| {
        if (std.mem.startsWith(u8, line, "Circuit: '")) {
            try cells.append(a, .{ .name = line[10 .. line.len - 1], .devices = 0, .nets = 0 });
        } else if (std.mem.indexOf(u8, line, " device instances.")) |end| {
            const start = std.mem.lastIndexOfScalar(u8, line[0..end], ' ').? + 1;
            cells.items[cells.items.len - 1].devices = try std.fmt.parseInt(u32, line[start..end], 10);
        } else if (std.mem.startsWith(u8, line, "Circuit contains ")) {
            const rest = line["Circuit contains ".len..];
            cells.items[cells.items.len - 1].nets = try std.fmt.parseInt(u32, rest[0..std.mem.indexOfScalar(u8, rest, ' ').?], 10);
        }
    }
    return cells.items;
}

fn run(a: std.mem.Allocator, dir: std.Io.Dir, argv: []const []const u8) ![]const u8 {
    const ran = std.process.run(a, io, .{ .argv = argv, .cwd = .{ .dir = dir } }) catch |err| {
        std.debug.print("{s} did not run ({}): the comparison tests need nix develop .#comparison\n", .{ argv[0], err });
        return err;
    };
    if (ran.term != .exited or ran.term.exited != 0) {
        std.debug.print("{s} failed:\n{s}\n{s}\n", .{ argv[0], ran.stdout, ran.stderr });
        return error.ToolFailed;
    }
    return ran.stdout;
}

/// Each of `cells`, by name, has Netgen's counts in every row read for it
/// (a parameterised cell's variants included).
fn expectCounts(n: *const nl.Netlist, strings: *const geom.StrTable, want: []const Counts, cells: []const []const u8) !void {
    for (cells) |cell| {
        const w = for (want) |c| {
            if (std.mem.eql(u8, c.name, cell)) break c;
        } else {
            std.debug.print("Netgen read no cell {s}\n", .{cell});
            return error.TestUnexpectedResult;
        };
        var rows: u32 = 0;
        for (0..n.subcktCount()) |row| {
            if (!std.mem.eql(u8, strings.resolve(n.subckt_name.items[row]), cell)) continue;
            rows += 1;
            const devices = n.subckt_device_start.items[row + 1] - n.subckt_device_start.items[row];
            var instances: u32 = 0;
            for (n.instance_subckt.items) |s| instances += @intFromBool(@backingInt(s) == row);
            var nets: u32 = 0;
            for (n.net_subckt.items) |s| nets += @intFromBool(@backingInt(s) == row);
            if (devices + instances != w.devices or nets != w.nets) {
                std.debug.print("{s} row {d}: {d} devices, {d} nets; Netgen {d}, {d}\n", .{ cell, row, devices + instances, nets, w.devices, w.nets });
                return error.TestUnexpectedResult;
            }
        }
        try testing.expect(rows > 0);
    }
}

test "Netgen counts the devices and nets of each SPICE cell as read" {
    // Oracle: differential against Netgen 1.5.323 `readnet spice` then
    // `describe` on the same files (include, global, params, model): each
    // cell's device-plus-instance count and net count (a global used in a
    // cell is one of its nets in both).
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDirPath(io, "lib");
    try tmp.dir.writeFile(io, .{ .sub_path = "top.sp", .data = spice_top });
    try tmp.dir.writeFile(io, .{ .sub_path = "lib/cells.sp", .data = spice_cells });
    const want = try netgen(a, tmp.dir, "set f [readnet spice top.sp]\n");
    var strings: geom.StrTable = .empty;
    defer strings.deinit(gpa);
    var diag: nl.Diagnostic = .{};
    const files = try nl.gather(a, gpa, io, tmp.dir, .{ .path = "top.sp", .text = spice_top }, .spice, &diag);
    var n = nl.readFiles(gpa, gpa, files, .spice, &strings, &.{}, .{}, &diag) catch |err| {
        std.debug.print("{t}: {s} line {d}: {s}\n", .{ err, diag.path(), diag.line, diag.token() });
        return err;
    };
    defer n.deinit(gpa);
    try expectCounts(&n, &strings, want, &.{ "top", "inv" });
}

test "Netgen counts the devices and nets of a Verilog top over its cells as read" {
    // Oracle: differential against Netgen 1.5.323 `readnet spice` then
    // `readnet verilog` on the same files (`define and `ifdef, instance
    // arrays, part selects) and `describe`. Netgen applies a declaration's
    // range to its first name only (`output [1:0] q, z` gives a scalar z,
    // unlike IEEE 1364-2005 §12.3.3), so each bus is declared on its own.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "cells.sp", .data = verilog_cells });
    try tmp.dir.writeFile(io, .{ .sub_path = "top.v", .data = verilog_top });
    const want = try netgen(a, tmp.dir, "set f [readnet spice cells.sp]\nreadnet verilog top.v $f\n");
    var strings: geom.StrTable = .empty;
    defer strings.deinit(gpa);
    var diag: nl.Diagnostic = .{};
    var n = try nl.readSpice(gpa, verilog_cells, &strings, &.{}, &diag);
    defer n.deinit(gpa);
    _ = try nl.readVerilogInto(gpa, &.{verilog_top}, &strings, &n, .{}, &diag);
    try expectCounts(&n, &strings, want, &.{ "TOP", "INV", "REG" });
}

test "KLayout reads the same rows from a .lyp and a .lyt" {
    // Oracle: differential against KLayout 0.30.12 reading the files of
    // tests/ingest/layermap.zig: each leaf layer's name (else its source's
    // name), layer and datatype (`load_layer_props`), and each pair the
    // technology's GDS layer map names (`LayerMap.mapping`), in order.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "out.lyp", .data = layermap_files.lyp });
    try tmp.dir.writeFile(io, .{ .sub_path = "demo.lyt", .data = layermap_files.lyt });
    try tmp.dir.writeFile(io, .{ .sub_path = "read.py", .data = klayout_script });
    const got = try run(a, tmp.dir, &.{ "klayout", "-b", "-rd", "lyp=out.lyp", "-rd", "lyt=demo.lyt", "-r", "read.py" });
    var diag: lm.Diagnostic = .{};
    var ours: std.ArrayList(u8) = .empty;
    for ([_]struct { []const u8, lm.Format, []const u8 }{ .{ layermap_files.lyp, .lyp, "P" }, .{ layermap_files.lyt, .lyt, "T" } }) |f| {
        var map: lm.Map = .{};
        try lm.readInto(a, f[0], f[1], &map, &diag);
        for (map.name.items, map.layer.items, map.datatype.items) |name, l, d| try ours.print(a, "{s} {s} {d}/{d}\n", .{ f[2], name, l, d });
    }
    try testing.expectEqualStrings(ours.items, got);
}
