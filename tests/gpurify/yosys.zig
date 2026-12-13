//! GPurify's structural-Verilog reader against Yosys 0.69 (report F29): the
//! Verilog tops of the LVS-075 fixtures (tests/gpurify/lvs_verilog.zig:
//! a chain of two `BLK` cells placed by name and in order, through a bus
//! and an `assign`, with an input moved and an output left open), each
//! read by both; per module, its instance count and its net count held to
//! the ledger `tests/xcheck/yosys.tsv` (values.zig), keyed `<case> <module>
//! <cells|nets>`. Built only with `-Dcomparison-tests=true`; a missing
//! `yosys` fails.
//!
//! Yosys's counts: `read_verilog; hierarchy -top TOP; opt_clean;
//! write_json`, then per module its cells, and its nets as the distinct
//! signal bits its net names and cell connections carry (`opt_clean` has
//! merged the bits an `assign` joins). GPurify's: `ingest.netlist.
//! readVerilogInto` into an empty netlist, per module row its instances
//! and its net rows.
//!
//! Contents: tests only.

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const testing = std.testing;
const paths = @import("paths");
const geom = @import("geom");
const ingest = @import("ingest");
const oracle = @import("testgen").oracle;
const values = @import("../foundry/values.zig");
const Problems = @import("../foundry/ledger.zig").Problems;
const gpa = testing.allocator;
const io = testing.io;

/// The cell both read: four ports, no body.
const blk = "module BLK (n0, n1, n2, n3);\n  inout n0, n1, n2, n3;\nendmodule\n";

/// lvs_verilog.zig's four tops, as its `module` writes them.
const cases = [_]struct { []const u8, []const u8 }{
    .{ "by_name_and_in_order", "  wire m;\n  BLK u0 (.n1(m), .n0(n0), .n2(n2), .n3(n3));\n  BLK u1 (m, n1, n2, n3);\n" },
    .{ "bus_and_assign", "  wire [1:0] w;\n  assign w[0] = n0;\n  BLK u0 (.n0(w[0]), .n1(w[1]), .n2(n2), .n3(n3));\n  BLK u1 ({w[1]}, n1, n2, n3);\n" },
    .{ "second_input_moved", "  wire m;\n  BLK u0 (.n0(n0), .n1(m), .n2(n2), .n3(n3));\n  BLK u1 (n0, n1, n2, n3);\n" },
    .{ "first_output_open", "  wire m;\n  BLK u0 (.n0(n0), .n1(), .n2(n2), .n3(n3));\n  BLK u1 (.n0(m), .n1(n1), .n2(n2), .n3(n3));\n" },
};

// ---- private ----

/// Per module name: `.{ cells, nets }` as Yosys counts them.
fn yosysCounts(a: Allocator, json: []const u8) !std.StringArrayHashMapUnmanaged([2]u32) {
    const root = try std.json.parseFromSliceLeaky(std.json.Value, a, json, .{});
    var out: std.StringArrayHashMapUnmanaged([2]u32) = .empty;
    var modules = root.object.get("modules").?.object.iterator();
    while (modules.next()) |m| {
        var bits: std.AutoArrayHashMapUnmanaged(i64, void) = .empty;
        var names = m.value_ptr.object.get("netnames").?.object.iterator();
        while (names.next()) |n| for (n.value_ptr.object.get("bits").?.array.items) |b| if (b == .integer) try bits.put(a, b.integer, {});
        const cells = m.value_ptr.object.get("cells").?.object;
        var it = cells.iterator();
        while (it.next()) |c| {
            var conns = c.value_ptr.object.get("connections").?.object.iterator();
            while (conns.next()) |p| for (p.value_ptr.array.items) |b| if (b == .integer) try bits.put(a, b.integer, {});
        }
        try out.put(a, m.key_ptr.*, .{ @intCast(cells.count()), @intCast(bits.count()) });
    }
    return out;
}

test "yosys: every Verilog top's cells and nets per module against Yosys's" {
    // Oracle: Yosys reading the same Verilog (the module doc), module by
    // module of tests/xcheck/yosys.tsv.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const rel = "tests/xcheck/yosys.tsv";
    var problems: Problems = .empty;
    const rows = try values.read(a, rel, try std.Io.Dir.cwd().readFileAlloc(io, try a.print("{s}/{s}", .{ paths.root, rel }), a, .unlimited), &problems);
    var measured: std.ArrayList(values.Measured) = .empty;
    var report: std.Io.Writer.Allocating = .init(a);
    const log = &report.writer;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    for (cases) |case| {
        const top = try a.print("module TOP (n0, n1, n2, n3);\n  inout n0, n1, n2, n3;\n{s}endmodule\n", .{case[1]});
        try tmp.dir.writeFile(io, .{ .sub_path = "top.v", .data = try a.print("{s}{s}", .{ blk, top }) });
        var diag: oracle.Diagnostic = .{};
        _ = try oracle.run(a, io, tmp.dir, &.{ "yosys", "-q", "-p", "read_verilog top.v; hierarchy -top TOP; opt_clean; write_json out.json" }, 600, &diag);
        const theirs = try yosysCounts(a, try tmp.dir.readFileAlloc(io, "out.json", a, .unlimited));

        var strings: geom.StrTable = .empty;
        var n: ingest.netlist.Netlist = .{};
        var vdiag: ingest.netlist.Diagnostic = .{};
        const span = try ingest.netlist.readVerilogInto(a, &.{ blk, top }, &strings, &n, .{}, &vdiag);
        assert(span[0] <= span[1]);
        for (span[0]..span[1]) |row| {
            const name = strings.resolve(n.subckt_name.items[row]);
            var ours: [2]u32 = .{ 0, 0 };
            for (n.instance_subckt.items) |s| ours[0] += @intFromBool(@backingInt(s) == row);
            for (n.net_subckt.items) |s| ours[1] += @intFromBool(@backingInt(s) == row);
            const want = theirs.get(name) orelse {
                try problems.append(a, try a.print("{s}: Yosys has no module {s}", .{ case[0], name }));
                continue;
            };
            for ([_][]const u8{ "cells", "nets" }, ours, want) |what, g, w| {
                try log.print("{s:<22} {s:<4} {s:<5} yosys {d:>3} ours {d:>3}\n", .{ case[0], name, what, w, g });
                try measured.append(a, .{ .key = try a.print("{s} {s} {s}", .{ case[0], name, what }), .want = @floatFromInt(w), .tolerance = 1e-9, .got = .{ .value = @floatFromInt(g) } });
            }
        }
    }
    try values.judgeInto(a, rel, rows, measured.items, &problems);
    if (problems.items.len != 0) std.debug.print("{s}", .{report.written()});
    for (problems.items) |p| std.debug.print("{s}\n", .{p});
    try testing.expectEqualDeep(@as([]const []const u8, &.{}), problems.items);
}
