//! The cross-reference databases read by KLayout (catalog LVS-083, gap
//! report L32): `RBA::LayoutVsSchematic#read` on the `.lvsdb` and
//! `RBA::LayoutToNetlist#read` on the `.l2n` of the three-cell design
//! report the circuits, nets, devices and pins, every net, device and pin
//! pair with its status, and every net's shapes, as the run holds them.
//! Built only with `-Dcomparison-tests=true`, inside
//! `nix develop .#comparison`; it fails, never skips, when `klayout` is
//! not on `PATH`.
//!
//! Contents: tests only.

const std = @import("std");
const Allocator = std.mem.Allocator;
const testing = std.testing;
const gpurify = @import("gpurify");
const Status = gpurify.lvs_result.pairs.Status;
const none = gpurify.lvs_result.pairs.none;
const xref = @import("read_back.zig");
const report = @import("../lvs_report.zig");
const circuit = @import("../lvs_circuit.zig");

/// Prints what KLayout read, one fact a line.
const script =
    \\lvs = RBA::LayoutVsSchematic.new
    \\lvs.read($f)
    \\[[lvs.netlist, "L"], [lvs.reference, "R"]].each { |nl, side|
    \\  nl.each_circuit { |c| puts "#{side} circuit=#{c.name} nets=#{c.each_net.count} devices=#{c.each_device.count} pins=#{c.pin_count}" }
    \\}
    \\xr = lvs.xref
    \\nm = lambda { |o| o ? o.expanded_name : "-" }
    \\xr.each_circuit_pair { |cp|
    \\  puts "circuit #{cp.status}"
    \\  xr.each_net_pair(cp) { |p| puts "net #{nm.call(p.first)} #{nm.call(p.second)} #{p.status}" }
    \\  xr.each_device_pair(cp) { |p| puts "device #{nm.call(p.first)} #{nm.call(p.second)} #{p.status}" }
    \\  xr.each_pin_pair(cp) { |p| puts "pin #{nm.call(p.first)} #{nm.call(p.second)} #{p.status}" }
    \\}
    \\l2n = RBA::LayoutToNetlist.new
    \\l2n.read($g)
    \\l2n.netlist.each_circuit { |c|
    \\  c.each_net { |n|
    \\    k = 0
    \\    l2n.layer_names.each { |ln| k += l2n.shapes_of_net(n, l2n.layer_by_name(ln), false).count }
    \\    puts "shapes #{n.expanded_name} #{k}"
    \\  }
    \\}
    \\
;

// ---- private ----

/// KLayout's spelling of a status.
fn statusName(s: Status) []const u8 {
    return switch (s) {
        .match => "Match",
        .mismatch => "Mismatch",
        .unpaired => "NoMatch",
        .left_out => "Skipped",
    };
}

/// A layout net's name as KLayout expands it: its label, else `$id`.
fn layoutNet(arena: Allocator, run: *const gpurify.Run, e: u32) ![]const u8 {
    const label = run.extracted.ports.nameOf(@fromBackingInt(e)) orelse return std.fmt.allocPrint(arena, "${d}", .{e + 1});
    return run.loaded.strings.resolve(label);
}

/// What KLayout should print, from the run's own tables.
fn expected(arena: Allocator, run: *const gpurify.Run) ![]const []const u8 {
    const r = &run.outputs.lvs_report.?;
    const p = &r.pairs;
    const g = &r.reference_graph;
    const ex = &run.extracted;
    const strings = &run.loaded.strings;
    var lines: std.ArrayList([]const u8) = .empty;
    const top = strings.resolve(r.reference_top);
    try lines.append(arena, try std.fmt.allocPrint(arena, "L circuit={s} nets={d} devices={d} pins={d}", .{ top, ex.nets.netCount(), ex.devices.len(), ex.ports.by_name.items.len }));
    try lines.append(arena, try std.fmt.allocPrint(arena, "R circuit={s} nets={d} devices={d} pins={d}", .{ top, g.netCount(), g.deviceCount(), g.port_net.items.len }));
    try lines.append(arena, "circuit NoMatch");
    for (p.layout_net_mate, p.layout_net_status, 0..) |mate, status, e| {
        const theirs = if (mate == none) "-" else strings.resolve(g.net_name.items[mate].?);
        try lines.append(arena, try std.fmt.allocPrint(arena, "net {s} {s} {s}", .{ try layoutNet(arena, run, @intCast(e)), theirs, statusName(status) }));
        try lines.append(arena, try std.fmt.allocPrint(arena, "shapes {s} {d}", .{ try layoutNet(arena, run, @intCast(e)), ex.nets.polysOf(@fromBackingInt(@as(u32, @intCast(e)))).len }));
    }
    for (p.reference_net_mate, p.reference_net_status, 0..) |mate, status, n| if (mate == none) {
        try lines.append(arena, try std.fmt.allocPrint(arena, "net - {s} {s}", .{ strings.resolve(g.net_name.items[n].?), statusName(status) }));
    };
    for (p.layout_device_mate, p.layout_device_status, 0..) |mate, status, d| {
        const theirs = if (mate == none) "-" else r.reference_device_name[mate];
        try lines.append(arena, try std.fmt.allocPrint(arena, "device ${d} {s} {s}", .{ d + 1, theirs, statusName(status) }));
    }
    for (ex.ports.by_name.items, ex.ports.by_name_net.items) |name, net| {
        const mate = p.layout_net_mate[@backingInt(net)];
        const own = strings.resolve(name);
        try lines.append(arena, try std.fmt.allocPrint(arena, "pin {s} {s} {s}", .{ own, strings.resolve(g.net_name.items[mate].?), statusName(p.layout_net_status[@backingInt(net)]) }));
    }
    std.mem.sortUnstable([]const u8, lines.items, {}, lessText);
    return lines.items;
}

fn lessText(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.lessThan(u8, a, b);
}

// ---- tests ----

test "KLayout reads the .lvsdb and .l2n as the run holds them" {
    // Oracle: KLayout 0.30's own readers (RBA::LayoutVsSchematic,
    // RBA::LayoutToNetlist) against the run's in-memory tables: the
    // extraction's nets, labels, polygons and devices, the reference
    // graph, and the pairing (`Pairs`) with KLayout's status names. Every
    // net and pin of the three-cell design pairs; X1's pmos mismatches.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const layout = try report.three_cell.layout(arena, 2000, null);
    var run = try report.runReport(arena, circuit.mos_deck, &layout, try report.three_cell.hierarchical(arena, 1000), .full);
    _ = &run;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const lvsdb = try xref.written(arena, &run, true);
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "r.lvsdb", .data = lvsdb });
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "r.l2n", .data = try xref.written(arena, &run, false) });
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "read.rb", .data = script });
    const ran = try std.process.run(arena, testing.io, .{ .argv = &.{ "klayout", "-b", "-rd", "f=r.lvsdb", "-rd", "g=r.l2n", "-r", "read.rb" }, .cwd = .{ .dir = tmp.dir } });
    if (ran.term != .exited or ran.term.exited != 0) {
        std.debug.print("klayout:\n{s}\nr.lvsdb:\n{s}\n", .{ ran.stderr, lvsdb });
        return error.TestKLayoutFailed;
    }
    var got: std.ArrayList([]const u8) = .empty;
    var it = std.mem.tokenizeScalar(u8, ran.stdout, '\n');
    while (it.next()) |line| try got.append(arena, line);
    std.mem.sortUnstable([]const u8, got.items, {}, lessText);
    const want = try expected(arena, &run);
    try testing.expectEqual(@as(usize, 1), std.mem.count(u8, ran.stdout, " Mismatch\n"));
    const same = want.len == got.items.len and for (want, got.items) |a, b| {
        if (!std.mem.eql(u8, a, b)) break false;
    } else true;
    if (!same) {
        for (want) |l| std.debug.print("want: {s}\n", .{l});
        for (got.items) |l| std.debug.print("got:  {s}\n", .{l});
        return error.TestKLayoutDiffers;
    }
}
