//! SPEF's reduced nets (P32, PEX-010) end to end: the corpus inverter
//! (tests/fixtures/lvs/LVS_CLEAN_MATCH.gds, cell LVS_INV) extracted with
//! tests/fixtures/params.deck switched to `extraction rc` and
//! `pex_reduce pi`, its nets written as `*R_NET` as the CLI's
//! `pex --format spef` does, then read back (extract.spef.rnet).
//!
//! Contents:
//! - `pub const Written = struct`, `pub fn writtenOf(arena: Allocator) !Written`:
//!   the run and its files, for parasitic_readers.zig's OpenROAD case

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const paths = @import("paths");
const gpurify = @import("gpurify");
const extract = @import("extract");
const ParasiticNetwork = extract.network.ParasiticNetwork;
const NodeId = extract.network.NodeId;
const fixtures = @import("fixtures.zig");
const gpa = testing.allocator;
const io = testing.io;
const ex = @import("gpurify").@"export";

/// One run, its circuit, its reduced nets and the SPEF and DSPF written.
pub const Written = struct {
    run: gpurify.Run,
    subckt: ex.subckt.Subckt,
    pins: []NodeId,
    table: ex.rnet.Reduced,
    spef: []const u8,
    dspf: []const u8,
};

/// The inverter run, every allocation in `arena`.
pub fn writtenOf(arena: Allocator) !Written {
    const header: ex.Header = .{ .tool_version = "0.1.0", .deck_path = "params.deck", .layout_path = "LVS_INV" };
    var root = try std.Io.Dir.cwd().openDir(io, paths.root, .{});
    defer root.close(io);
    _ = try fixtures.ensure(gpa, root);
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "layout.gds", .data = try root.readFileAlloc(io, "tests/fixtures/lvs/LVS_CLEAN_MATCH.gds", arena, .unlimited) });
    const deck = try root.readFileAlloc(io, "tests/fixtures/params.deck", arena, .unlimited);
    const rc = try std.mem.replaceOwned(u8, arena, deck, "extraction rcc coupling_halo 10", "extraction rc coupling_halo 10\npex_reduce pi");
    try testing.expect(!std.mem.eql(u8, rc, deck));
    try tmp.dir.writeFile(io, .{ .sub_path = "params.deck", .data = rc });
    var diag: gpurify.RunDiagnostic = .{};
    var out: Written = undefined;
    out.run = try gpurify.run(gpa, arena, io, tmp.dir, .{ .layout = "layout.gds", .deck = "params.deck" }, .{ .checks = .{ .pex = true } }, &.{}, &diag);
    try testing.expect(out.run.summary.pex == .ran);
    const network = &out.run.outputs.parasitics.?;
    out.subckt = .{};
    var why: []const u8 = "";
    try gpurify.subckt_build.buildInto(arena, &out.run.loaded, &out.run.extracted, &out.run.outputs, "LVS_INV", network, &out.subckt, &why);
    out.pins = try arena.alloc(NodeId, out.run.extracted.nets.netCount());
    try gpurify.subckt_build.pinNodesInto(arena, &out.run.loaded, &out.run.extracted, &out.run.outputs, network, out.pins);
    out.table = .{};
    try ex.rnet.reducedInto(arena, network, out.pins, &out.subckt, &out.table);
    var wdiag: ex.Diagnostic = .{};
    var spef: std.Io.Writer.Allocating = .init(arena);
    try ex.spef.writeSpefReduced(&spef.writer, arena, network, .{ .table = &out.table, .subckt = &out.subckt }, .{ .ports = &out.run.extracted.ports, .strings = &out.run.loaded.strings, .pin_node = out.pins, .subckt = &out.subckt }, &header, &wdiag);
    out.spef = spef.written();
    _ = try @import("spef_sections.zig").expectSections(out.spef);
    var dspf: std.Io.Writer.Allocating = .init(arena);
    try ex.dspf.writeDspfSubckt(&dspf.writer, arena, network, &out.subckt, &header, &wdiag);
    out.dspf = dspf.written();
    return out;
}

// ---- private ----

/// Each node's Elmore delay (fs) and second moment from `port`, held at
/// 0, over the nodes of its net: `G·x = c` and `G·m2 = C·x` by Gaussian
/// elimination with partial pivoting, the port's row and column removed.
fn denseMoments(arena: Allocator, n: *const ParasiticNetwork, port: u32) !struct { first: u32, x: []f64, m2: []f64, c: []f64 } {
    const id = n.node_net.items[port];
    const first = @backingInt(n.firstNode(id).?);
    var last = first;
    while (last < n.nodeCount() and n.node_net.items[last] == id) last += 1;
    const m = last - first;
    const g = try arena.alloc(f64, m * m);
    @memset(g, 0);
    const c = try arena.alloc(f64, m);
    @memset(c, 0);
    for (n.from.items, n.to.items, n.kind.items, n.value.items) |from, to, kind, v| {
        const a = @backingInt(from);
        if (a < first or a >= last) continue;
        switch (kind) {
            .ground_cap => c[a - first] += v,
            .resistance => {
                const b = @backingInt(to) - first;
                const i = a - first;
                g[i * m + i] += 1 / v;
                g[b * m + b] += 1 / v;
                g[i * m + b] -= 1 / v;
                g[b * m + i] -= 1 / v;
            },
            else => return error.TestUnexpectedResult, // `extraction rc`
        }
    }
    const p = port - first;
    // The port held at 0: its row and column become the identity.
    for (0..m) |k| {
        g[p * m + k] = 0;
        g[k * m + p] = 0;
    }
    g[p * m + p] = 1;
    const x = try solve(arena, g, m, c, p);
    const cx = try arena.alloc(f64, m);
    for (cx, c, x) |*o, ci, xi| o.* = ci * xi;
    const m2 = try solve(arena, g, m, cx, p);
    return .{ .first = first, .x = x, .m2 = m2, .c = c };
}

/// `g⁻¹·b` with `b[p]` taken as 0.
fn solve(arena: Allocator, g0: []const f64, m: usize, b0: []const f64, p: usize) ![]f64 {
    const g = try arena.dupe(f64, g0);
    const b = try arena.dupe(f64, b0);
    b[p] = 0;
    for (0..m) |col| {
        var pivot = col;
        for (col + 1..m) |r| if (@abs(g[r * m + col]) > @abs(g[pivot * m + col])) {
            pivot = r;
        };
        if (pivot != col) {
            for (0..m) |k| std.mem.swap(f64, &g[col * m + k], &g[pivot * m + k]);
            std.mem.swap(f64, &b[col], &b[pivot]);
        }
        for (col + 1..m) |r| {
            const f = g[r * m + col] / g[col * m + col];
            for (col..m) |k| g[r * m + k] -= f * g[col * m + k];
            b[r] -= f * b[col];
        }
    }
    var i = m;
    while (i > 0) {
        i -= 1;
        var s = b[i];
        for (i + 1..m) |k| s -= g[i * m + k] * b[k];
        b[i] = s / g[i * m + i];
    }
    return b;
}

/// The `inst:pin` of every `*|I` line under each `*|NET`, by net name.
fn dspfLoadsInto(arena: Allocator, dspf: []const u8, out: *std.StringArrayHashMapUnmanaged(std.ArrayList([]const u8))) !void {
    var lines = std.mem.splitScalar(u8, dspf, '\n');
    var current: ?*std.ArrayList([]const u8) = null;
    while (lines.next()) |line| {
        var words = std.mem.tokenizeAny(u8, line, " ()");
        const head = words.next() orelse continue;
        if (std.mem.eql(u8, head, "*|NET")) {
            const got = try out.getOrPut(arena, words.next().?);
            got.value_ptr.* = .empty;
            current = got.value_ptr;
        } else if (std.mem.eql(u8, head, "*|I")) {
            _ = words.next(); // the node
            const inst = words.next().?;
            const pin = words.next().?;
            try current.?.append(arena, try std.fmt.allocPrint(arena, "{s}:{s}", .{ inst, pin }));
        }
    }
}

fn lessThan(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.lessThan(u8, a, b);
}

// ---- tests ----

test "every net with a device terminal is an R_NET whose pi model and delays are its network's" {
    // Oracle: a dense nodal solve of each net from its port, held at 0
    // (independent of the elimination pi_model.zig does): the Elmore delay
    // at a node is `x = G⁻¹·c`, the second moment `G⁻¹·(c∘x)`, so
    // y1 = Σc, y2 = −Σ c·x, y3 = Σ c·m2 and the pi model C1 = y2²/y3,
    // R1 = −y3²/y2³, C2 = y1 − C1 (O'Brien and Savarino), to 1e-9, or
    // C2 = y1 alone on a net with no resistance from its port; the
    // total as `*D_NET` states it (`capacitancePerNetInto`); the loads
    // exactly the `*|I` pins the DSPF writer lists on that net. Planted
    // faults: writing the pi model's capacitances in the other order;
    // taking every load's delay at the port node.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const w = try writtenOf(arena);
    const network = &w.run.outputs.parasitics.?;
    var totals: std.ArrayList(f64) = .empty;
    try network.capacitancePerNetInto(arena, &totals);
    var dspf_loads: std.StringArrayHashMapUnmanaged(std.ArrayList([]const u8)) = .empty;
    try dspfLoadsInto(arena, w.dspf, &dspf_loads);
    var read: extract.spef.rnet.ReducedRead = .{};
    defer read.deinit(gpa);
    var rdiag: extract.foreign.Diagnostic = .{};
    try extract.spef.rnet.readReducedInto(gpa, w.spef, &read, &rdiag);
    // Every net DSPF lists a terminal on reduces (no coupling in `rc`).
    var with_loads: usize = 0;
    for (dspf_loads.values()) |l| with_loads += @intFromBool(l.items.len > 0);
    try testing.expect(with_loads >= 2);
    try testing.expectEqual(with_loads, read.net_name.items.len);
    try testing.expectEqual(with_loads, w.table.net.items.len);
    for (w.table.net.items, 0..) |id, row| {
        const name = read.text(read.net_name.items[row]);
        try testing.expectEqualStrings(w.subckt.net_name.items[id].?, name);
        try testing.expectEqualStrings(name, read.text(read.driver.items[row]));
        try testing.expectApproxEqAbs(totals.items[id], read.total_ff.items[row], 5e-7);
        // Loads: the DSPF's pins on this net, as sets.
        const loads = read.loadsOf(row);
        const got = try arena.alloc([]const u8, loads.pin.len);
        for (got, loads.pin) |*g, span| g.* = read.text(span);
        std.mem.sortUnstable([]const u8, got, {}, lessThan);
        const want = dspf_loads.get(name).?.items;
        std.mem.sortUnstable([]const u8, want, {}, lessThan);
        try testing.expectEqual(want.len, got.len);
        for (want, got) |a, b| try testing.expectEqualStrings(a, b);
        // The pi model and the delays against the dense solve.
        const port = @backingInt(w.pins[id]);
        const d = try denseMoments(arena, network, port);
        var y: [3]f64 = .{ 0, 0, 0 };
        for (d.c, d.x, d.m2) |ci, xi, mi| {
            y[0] += ci;
            y[1] -= ci * xi;
            y[2] += ci * mi;
        }
        const pi = read.pi.items[row];
        // A net with no resistance from its port is its capacitance alone.
        if (y[1] == 0) {
            try testing.expectEqual([3]f64{ y[0], 0, 0 }, .{ y[0], pi[1], pi[2] });
            try testing.expectApproxEqRel(y[0], pi[0], 1e-9);
            continue;
        }
        const c1 = y[1] * y[1] / y[2];
        try testing.expectApproxEqRel(y[0] - c1, pi[0], 1e-9);
        try testing.expectApproxEqRel(-(y[2] * y[2]) / (y[1] * y[1] * y[1]), pi[1], 1e-9);
        try testing.expectApproxEqRel(c1, pi[2], 1e-9);
        const table_loads = w.table.loadsOf(row);
        for (table_loads.device, table_loads.position, loads.elmore_fs) |dev, position, fs| {
            const node = @backingInt(w.subckt.terminalsOf(dev).nodes[position]);
            try testing.expectApproxEqRel(d.x[node - d.first], fs, 1e-9);
        }
    }
}

test "an R_NET reads back as written" {
    // Oracle: round trip. The reader (extract/spef/rnet.zig) gives back
    // the table the writer was handed: names, every pi value bit for bit
    // (written in the shortest digits that read back), every delay to the
    // ns-to-fs scaling's rounding. Planted fault: writing the pi model's
    // capacitances in the other order.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const w = try writtenOf(arena);
    var read: extract.spef.rnet.ReducedRead = .{};
    defer read.deinit(gpa);
    var rdiag: extract.foreign.Diagnostic = .{};
    try extract.spef.rnet.readReducedInto(gpa, w.spef, &read, &rdiag);
    try testing.expectEqual(w.table.net.items.len, read.net_name.items.len);
    for (w.table.pi.items, read.pi.items, 0..) |want, got, row| {
        try testing.expectEqual([3]f64{ want.near_ff, want.res_ohm, want.far_ff }, got);
        const a = w.table.loadsOf(row);
        const b = read.loadsOf(row);
        try testing.expectEqual(a.elmore_fs.len, b.elmore_fs.len);
        for (a.elmore_fs, b.elmore_fs) |x, y| try testing.expectApproxEqRel(x, y, 1e-15);
    }
}
