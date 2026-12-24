//! Windows of routed wires against FastCap (PEX-003): signal routing of
//! blocks placed and routed for these tests. Each file holds the wires and,
//! for every net longer than 5 um, FastCap's total and couplings. The bounds
//! are the errors measured (docs, PEX-003), so a
//! change that makes totals or crosstalk worse fails here without FastCap.
//!
//! The first two are development windows: the forms were chosen with their
//! errors in view. The third is another process, scored once after the forms
//! were frozen. The width of the fade at the edge of the reach changed since,
//! for a reason outside it (strips.zig, two wires alone), and it was scored
//! again: it is blind no more, and a change of the forms needs a new one.
//!
//! The files' values: FastCap 2.0, order 2, tolerance 1e-3, cuts drawn, a
//! grounded plane at 0 by images, one dielectric, by tools/window_fastcap.py,
//! which solves any of them again.
//!
//! Contents: `Layer`, `Drawn`, `Window`, `Errors`; helper `measure`; the
//! test.

const std = @import("std");
const testing = std.testing;
const geom = @import("geom");
const extract = @import("extract");
const fixture = @import("../fixture.zig");
const gpa = testing.allocator;

/// A conductor of a window and its deck's `pex` line.
const Layer = struct { []const u8, fixture.Row };

/// A file, its stack, and the mean size of the errors it may have, %:
/// totals, then couplings over a tenth of their net's total.
const Drawn = struct { text: []const u8, stack: []const Layer, most: [2]f64 };

/// The shipped sky130 deck's rows (li1's of a local interconnect in 3.9).
const sky130 = [_]Layer{
    .{ "li1", .{ .thickness = 100, .height = 936.1, .sheet = 12.8, .k = 3.9, .area = 36.99, .fringe = 40.7 } },
    .{ "met1", .{ .thickness = 360, .height = 1376.1, .sheet = 0.125, .k = 4.5, .area = 25.78, .fringe = 40.57 } },
    .{ "met2", .{ .thickness = 360, .height = 2006.1, .sheet = 0.125, .k = 4.2, .area = 17.5, .fringe = 37.76 } },
    .{ "met3", .{ .thickness = 845, .height = 2786.1, .sheet = 0.047, .k = 4.1, .area = 12.37, .fringe = 40.99 } },
};
/// The gf180mcu deck's rows of that day.
const gf180mcu = [_]Layer{
    .{ "Metal1", .{ .thickness = 550, .height = 1230, .sheet = 0.09, .k = 4.0, .area = 29.304, .fringe = 39.431 } },
    .{ "Metal2", .{ .thickness = 550, .height = 2380, .sheet = 0.09, .k = 4.0, .area = 15.016, .fringe = 33.298 } },
    .{ "Metal3", .{ .thickness = 550, .height = 3530, .sheet = 0.09, .k = 4.0, .area = 10.094, .fringe = 30.021 } },
    .{ "Metal4", .{ .thickness = 550, .height = 4680, .sheet = 0.09, .k = 4.0, .area = 7.602, .fringe = 28.153 } },
};
const drawn = [_]Drawn{
    .{ .text = @embedFile("window_a.tsv"), .stack = &sky130, .most = .{ 6.4, 23.4 } },
    .{ .text = @embedFile("window_b.tsv"), .stack = &sky130, .most = .{ 6.2, 19.1 } },
    .{ .text = @embedFile("window_c.tsv"), .stack = &gf180mcu, .most = .{ 10.6, 23.2 } },
};

/// One file: the wires, and FastCap's rows.
const Window = struct {
    boxes: std.ArrayList(fixture.Box) = .empty,
    caps: std.ArrayList(struct { net: u32, other: u32, af: f64 }) = .empty,

    /// Leaves out the boxes on no layer of `stack`: the cuts.
    fn read(a: std.mem.Allocator, text: []const u8, stack: []const Layer) !Window {
        var w: Window = .{};
        var lines = std.mem.tokenizeScalar(u8, text, '\n');
        while (lines.next()) |line| {
            var f = std.mem.splitScalar(u8, line, '\t');
            const kind = f.next().?;
            if (kind[0] == '#' or std.mem.eql(u8, kind, "dielectric") or std.mem.eql(u8, kind, "layer")) continue;
            const net = try std.fmt.parseInt(u32, f.next().?, 10);
            if (std.mem.eql(u8, kind, "box")) {
                const name = f.next().?;
                var r: [4]i64 = undefined;
                for (&r) |*v| v.* = try std.fmt.parseInt(i64, f.next().?, 10);
                for (stack, 0..) |l, i| if (std.mem.eql(u8, l[0], name)) try w.boxes.append(a, .{ .layer = @intCast(i), .net = net, .r = r });
            } else if (std.mem.eql(u8, kind, "cap")) {
                const other = try std.fmt.parseInt(u32, f.next().?, 10);
                try w.caps.append(a, .{ .net = net, .other = other, .af = try std.fmt.parseFloat(f64, f.next().?) });
            } else return error.UnknownRow;
            try testing.expectEqual(null, f.next());
        }
        return w;
    }
};

/// Relative errors: how many, their mean size, their mean, and the largest.
const Errors = struct {
    count: f64 = 0,
    size: f64 = 0,
    bias: f64 = 0,
    square: f64 = 0,
    worst: f64 = 0,

    fn add(e: *Errors, relative: f64) void {
        e.count += 1;
        e.size += @abs(relative);
        e.bias += relative;
        e.square += relative * relative;
        if (@abs(relative) > @abs(e.worst)) e.worst = relative;
    }

    /// `{ mean size, mean, spread, worst }`, %.
    fn percent(e: Errors) [4]f64 {
        const mean = e.bias / e.count;
        return .{ 100 * e.size / e.count, 100 * mean, 100 * @sqrt(e.square / e.count - mean * mean), 100 * e.worst };
    }
};

// ---- private ----

/// The errors of the analytical extraction of `w` against its rows: every
/// net's total, and every coupling over 10 % of its net's total.
fn measure(a: std.mem.Allocator, w: Window, layers: []const Layer) ![2]Errors {
    var c = try fixture.Case.init(w.boxes.items, &.{}, @intCast(layers.len));
    defer c.deinit();
    var n: extract.network.ParasiticNetwork = .empty;
    defer n.deinit(gpa);
    const conductors = try a.alloc(geom.LayerId, layers.len);
    const by = try a.alloc(f64, 6 * layers.len);
    for (layers, conductors, 0..) |l, *id, i| {
        id.* = @fromBackingInt(@as(u16, @intCast(i)));
        for ([_]f64{ l[1].thickness, l[1].height, l[1].sheet, l[1].area, l[1].fringe, l[1].k }, 0..) |v, column| by[column * layers.len + i] = v;
    }
    const m = layers.len;
    const stack: extract.Stack = .{ .thickness_nm = by[0..m], .height_nm = by[m..][0..m], .sheet_res_ohm_sq = by[2 * m ..][0..m], .area_cap_af_um2 = by[3 * m ..][0..m], .fringe_cap_af_um = by[4 * m ..][0..m], .dielectric_k = by[5 * m ..][0..m] };
    var refusal: extract.analytical.Refusal = .{};
    try extract.analytical.extractInto(gpa, .{ .store = &c.store, .nets = &c.nets, .conductors = conductors, .global = &.{}, .vias = .{ .cut = &.{}, .connects = &.{} }, .stack = stack, .halo = 10.0, .grid = fixture.grid }, &n, &refusal);
    const nets = c.nets.start.items.len - 1;
    const ours = try a.alloc(f64, nets * nets);
    @memset(ours, 0.0);
    for (n.from.items, n.to.items, n.kind.items, n.value.items) |from, to, kind, v| {
        if (kind == .resistance) continue;
        const p = n.node_net.items[@backingInt(from)];
        ours[p * nets + p] += v * 1e3;
        if (kind != .coupling_cap) continue;
        const q = n.node_net.items[@backingInt(to)];
        ours[q * nets + q] += v * 1e3;
        ours[p * nets + q] += v * 1e3;
        ours[q * nets + p] += v * 1e3;
    }
    var out: [2]Errors = @splat(.{});
    var total: f64 = 0.0;
    for (w.caps.items) |row| {
        // A net's total is its first row.
        if (row.net == row.other) total = row.af else if (row.af <= 0.1 * total) continue;
        out[@intFromBool(row.net != row.other)].add(ours[row.net * nets + row.other] / row.af - 1.0);
    }
    return out;
}

test "routed wires' totals and couplings stay as near FastCap as measured" {
    // Oracle: FastCap 2.0's values recorded in the files, solved by the
    // settings above.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    for (drawn, 1..) |d, k| {
        const e = try measure(a, try .read(a, d.text, d.stack), d.stack);
        for (e, [_][]const u8{ "totals", "couplings" }, d.most) |one, what, most| {
            const p = one.percent();
            errdefer std.debug.print("window {d}, {d} {s}: mean size {d:.1} %, bias {d:.1} %, spread {d:.1} %, worst {d:.1} %\n", .{ k, one.count, what, p[0], p[1], p[2], p[3] });
            try testing.expect(one.count > 40);
            try testing.expect(p[0] < most);
        }
    }
}
