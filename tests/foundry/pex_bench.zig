//! JKU's PEX bench (iic-jku/open-pdks-regression-tests, `<pdk>/pex_bench/`,
//! pinned in tests/foundry/pdks.tsv as `jku_regression`): metal-only
//! layouts, each isolating one parasitic term, whose expected values are
//! the PDK's Magic extraction deck's arithmetic done by hand. The shipped
//! decks' PEX on each cell → the bench's `deck` values for tables A to E,
//! held row by row to `tests/xcheck/pex_bench.tsv` (values.zig), keyed
//! `<pdk> <table> <key>`, at the bench's own 0.05 %.
//! Ported from tests/foundry/pex_bench.rs. Built only with
//! `-Dcomparison-tests=true`; it fails, never skips, without the checkout.
//!
//! What each table measures (the bench's `analyse.py`):
//! - A, capacitance to substrate: the ground capacitance of the nets
//!   `plate` and `wire` of `capsub_<layer>`;
//! - B, overlap: the coupling between `bot` and `top` of `overlap_<lower>_<upper>`;
//! - C, sidewall: the coupling between `a` and `b` of `sidewall_m1_<s>`;
//! - D, sheet resistance: the resistance of `res_<layer>` between its labels `l` and `r`;
//! - E, n cuts in parallel: `vc_*` (IHP's `vp_*`) between `l` and `u`, less
//!   the one-cut chain's metal: R(n) − R(1) + Rvia. The `n1` rows hold by
//!   construction and are not compared.
//!
//! Contents: tests only.

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const testing = std.testing;
const paths = @import("paths");
const gpurify = @import("gpurify");
const pins = @import("pins.zig");
const values = @import("values.zig");
const Measured = values.Measured;
const Problems = @import("ledger.zig").Problems;
const gpa = testing.allocator;
const io = testing.io;

/// The bench's PDK directory, the shipped deck, and what the deck lacks to
/// read the bench: IHP's LVS deck takes net names from the `.text` purpose
/// (25) only, the bench labels its ports on `.pin` (2).
const pdks = [_]struct { []const u8, []const u8, []const u8 }{
    .{ "sky130A", "sky130", "" },
    .{ "gf180mcuD", "gf180mcu", "" },
    .{
        "ihp-sg13g2", "ihp_sg13g2",
        \\connect label metal1_pin names metal1
        \\layer bench_metal2_pin = gds(10, 2)
        \\connect label bench_metal2_pin names metal2
        \\layer bench_metal3_pin = gds(30, 2)
        \\connect label bench_metal3_pin names metal3
        \\layer bench_metal4_pin = gds(50, 2)
        \\connect label bench_metal4_pin names metal4
        \\layer bench_metal5_pin = gds(67, 2)
        \\connect label bench_metal5_pin names metal5
        \\layer bench_topmetal1_pin = gds(126, 2)
        \\connect label bench_topmetal1_pin names topmetal1
        \\layer bench_topmetal2_pin = gds(134, 2)
        \\connect label bench_topmetal2_pin names topmetal2
        \\
    },
};

/// The bench's tolerance for deck arithmetic, relative (its
/// `check_results.py` `TOL`).
const tolerance = 5e-4;

/// One row of the bench's `expected/results.json`.
const BenchRow = struct { table: []const u8, key: []const u8, source: []const u8, value: f64 };

/// A bench cell's PEX run, or why there is none.
const Cell = union(enum) { ran: gpurify.Run, refused: []const u8 };

/// The bench cells of one PDK, each run once, in the PDK's arena.
const Cells = struct {
    a: Allocator,
    dir: std.Io.Dir,
    layout: []const u8,
    /// Each run's own arena slot: a pointer outlives the map's growth.
    runs: std.StringHashMapUnmanaged(*const Cell) = .empty,
};

/// Ours for one row, or why there is none.
const Got = @FieldType(Measured, "got");

/// Bound on the bench's rows per PDK (sky130A has 156).
const max_rows = 4096;

// ---- private ----

/// Ours for one bench row: fF for A to C, Ω for D and E; `rvia` is the
/// bench's one-cut value for an E row's level.
fn ours(cells: *Cells, table: u8, key: []const u8, rvia: f64) !Got {
    const a = cells.a;
    switch (table) {
        'A' => {
            const cut = std.mem.lastIndexOfScalar(u8, key, '_') orelse return error.TestBenchKey;
            const run = switch ((try cellOf(cells, try a.print("capsub_{s}", .{key[0..cut]}))).*) {
                .ran => |*r| r,
                .refused => |why| return .{ .refused = why },
            };
            return groundFf(a, run, key[cut + 1 ..]);
        },
        'B' => {
            const over = std.mem.indexOf(u8, key, "_over_") orelse return error.TestBenchKey;
            return coupling(cells, try a.print("overlap_{s}_{s}", .{ key[over + "_over_".len ..], key[0..over] }), "bot", "top");
        },
        'C' => return coupling(cells, try a.print("sidewall_m1_{s}", .{key}), "a", "b"),
        'D' => return ohms(cells, try a.print("res_{s}", .{key}), "l", "r"),
        'E' => {
            const cut = std.mem.lastIndexOf(u8, key, "_n") orelse return error.TestBenchKey;
            const level = key[0..cut];
            const family = family: {
                std.Io.Dir.cwd().access(io, try a.print("{s}/vp_{s}_n1.gds", .{ cells.layout, level }), .{}) catch break :family "vc";
                break :family "vp";
            };
            const one = switch (try ohms(cells, try a.print("{s}_{s}_n1", .{ family, level }), "l", "u")) {
                .value => |v| v,
                .refused => |why| return .{ .refused = why },
            };
            return switch (try ohms(cells, try a.print("{s}_{s}", .{ family, key }), "l", "u")) {
                .value => |n| .{ .value = n - one + rvia },
                .refused => |why| .{ .refused = why },
            };
        },
        else => return error.TestBenchTable,
    }
}

/// The ground capacitance in fF of the one net `name` labels.
fn groundFf(a: Allocator, run: *const gpurify.Run, name: []const u8) !Got {
    const net = switch (try netOf(a, run, name)) {
        .net => |n| n,
        .refused => |why| return .{ .refused = why },
    };
    const n = &run.outputs.parasitics.?;
    var total: f64 = 0;
    for (n.from.items, n.to.items, n.kind.items, n.value.items) |from, to, kind, v| {
        if (kind != .ground_cap) continue;
        assert(to == .ground);
        if (n.node_net.items[@backingInt(from)] == net) total += v;
    }
    return .{ .value = total };
}

/// The one net `name` labels, as p2p.zig finds it.
fn netOf(a: Allocator, run: *const gpurify.Run, name: []const u8) !union(enum) { net: u32, refused: []const u8 } {
    const pieces = if (run.loaded.strings.get(name)) |id| run.extracted.ports.netsOf(id) else &.{};
    if (pieces.len != 1) return .{ .refused = try a.print("{s} names {d} nets", .{ name, pieces.len }) };
    return .{ .net = @backingInt(pieces[0]) };
}

/// The coupling in fF between the nets `x` and `y` of cell `name`.
fn coupling(cells: *Cells, name: []const u8, x: []const u8, y: []const u8) !Got {
    const run = switch ((try cellOf(cells, name)).*) {
        .ran => |*r| r,
        .refused => |why| return .{ .refused = why },
    };
    var why: []const u8 = "";
    const ff = gpurify.p2p.coupling(cells.a, &run.loaded, &run.extracted, &run.outputs.parasitics.?, x, y, &why) catch |err| switch (err) {
        error.Refused => return .{ .refused = try cells.a.print("{s}: {s}", .{ name, why }) },
        else => |e| return e,
    };
    return .{ .value = ff };
}

/// The resistance in Ω between the labels `x` and `y` of cell `name`,
/// which name one net.
fn ohms(cells: *Cells, name: []const u8, x: []const u8, y: []const u8) !Got {
    const a = cells.a;
    const run = switch ((try cellOf(cells, name)).*) {
        .ran => |*r| r,
        .refused => |why| return .{ .refused = why },
    };
    var at: [2][2]i64 = undefined;
    for ([_][]const u8{ x, y }, &at) |label, *p| {
        const id = run.loaded.strings.get(label);
        const placed = run.loaded.provenance.placed.slice();
        const i = for (placed.items(.name), 0..) |n, i| {
            if (id != null and n == id.?) break i;
        } else return .{ .refused = try a.print("{s}: no label {s}", .{ name, label }) };
        p.* = .{ placed.items(.x)[i], placed.items(.y)[i] };
    }
    var pairs: std.ArrayList(gpurify.p2p.Pair) = .empty;
    var why: []const u8 = "";
    gpurify.p2p.resistanceInto(a, a, &run.loaded, &run.extracted, x, &at, &pairs, &why) catch |err| switch (err) {
        error.Refused => return .{ .refused = try a.print("{s}: {s}", .{ name, why }) },
        else => |e| return e,
    };
    if (pairs.items.len == 0) return .{ .refused = try a.print("{s}: {s} and {s} are not joined", .{ name, x, y }) };
    return .{ .value = pairs.items[0].ohms };
}

/// The PEX run of bench cell `name`, run on first use.
fn cellOf(cells: *Cells, name: []const u8) !*const Cell {
    if (cells.runs.get(name)) |c| return c;
    const gds = try cells.a.print("{s}/{s}.gds", .{ cells.layout, name });
    var diag: gpurify.RunDiagnostic = .{};
    const out = try cells.a.create(Cell);
    out.* = if (gpurify.run(gpa, cells.a, io, cells.dir, .{ .layout = gds, .deck = "bench.deck" }, .{ .checks = .{ .pex = true } }, &.{}, &diag)) |run| switch (run.summary.pex) {
        .ran => .{ .ran = run },
        else => |s| .{ .refused = try cells.a.print("{s}: PEX {any}", .{ name, s }) },
    } else |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => .{ .refused = try cells.a.print("{s}: {t}", .{ name, err }) },
    };
    try cells.runs.put(cells.a, name, out);
    return out;
}

fn lessRow(_: void, x: BenchRow, y: BenchRow) bool {
    return switch (std.mem.order(u8, x.table, y.table)) {
        .lt => true,
        .gt => false,
        .eq => std.mem.order(u8, x.key, y.key) == .lt,
    };
}

test "pex bench: the shipped decks' PEX holds to JKU's bench row by row" {
    // Oracle: JKU's PEX bench, its hand-computed `deck` values for tables A
    // to E (the module doc), at the bench's own 0.05 %; the ledger
    // tests/xcheck/pex_bench.tsv names each row where the shipped deck's
    // coefficients part from the bench's Magic tech file, with our value.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const bench = try pins.checkout(a, "jku_regression");
    const rel = "tests/xcheck/pex_bench.tsv";
    var problems: Problems = .empty;
    const text = try std.Io.Dir.cwd().readFileAlloc(io, try a.print("{s}/{s}", .{ paths.root, rel }), a, .unlimited);
    const rows = try values.read(a, rel, text, &problems);
    var measured: std.ArrayList(Measured) = .empty;
    var report: std.Io.Writer.Allocating = .init(a);
    const log = &report.writer;
    for (pdks) |pdk| {
        const dir = try a.print("{s}/{s}/pex_bench", .{ bench, pdk[0] });
        const json = try std.Io.Dir.cwd().readFileAlloc(io, try pins.need(a, dir, "expected/results.json"), a, .unlimited);
        const all = try std.json.parseFromSliceLeaky([]const BenchRow, a, json, .{});
        assert(all.len <= max_rows);
        var want: std.ArrayList(BenchRow) = .empty;
        for (all) |r| if (std.mem.eql(u8, r.source, "deck") and r.table.len == 1 and std.mem.indexOfScalar(u8, "ABCDE", r.table[0]) != null)
            try want.append(a, r);
        if (want.items.len == 0) return error.TestNoDeckRows;
        std.mem.sort(BenchRow, want.items, {}, lessRow);

        var tmp = testing.tmpDir(.{});
        defer tmp.cleanup();
        const deck = try std.Io.Dir.cwd().readFileAlloc(io, try a.print("{s}/pdks/{s}.deck", .{ paths.root, pdk[1] }), a, .unlimited);
        try tmp.dir.writeFile(io, .{ .sub_path = "bench.deck", .data = try a.print("{s}\n{s}", .{ deck, pdk[2] }) });
        var cells: Cells = .{ .a = a, .dir = tmp.dir, .layout = try pins.need(a, dir, "layout") };
        try log.print("{s}:\n", .{pdk[0]});
        for (want.items) |w| {
            if (w.table[0] == 'E' and std.mem.endsWith(u8, w.key, "_n1")) continue;
            const rvia = if (w.table[0] == 'E') one: {
                const level = w.key[0..std.mem.lastIndexOf(u8, w.key, "_n").?];
                for (want.items) |o| if (o.table[0] == 'E' and std.mem.startsWith(u8, o.key, level) and std.mem.eql(u8, o.key[level.len..], "_n1")) break :one o.value;
                return error.TestNoOneCutRow;
            } else 0;
            const got = try ours(&cells, w.table[0], w.key, rvia);
            switch (got) {
                .value => |g| try log.print("  {s} {s:<16} want {d:>12.4} ours {d:>12.6} {d:>8.2}%\n", .{ w.table, w.key, w.value, g, (g - w.value) / w.value * 100 }),
                .refused => |why| try log.print("  {s} {s:<16} want {d:>12.4} ours -- {s}\n", .{ w.table, w.key, w.value, why }),
            }
            try measured.append(a, .{ .key = try a.print("{s} {s} {s}", .{ pdk[0], w.table, w.key }), .want = w.value, .tolerance = tolerance, .got = got });
        }
    }
    try values.judgeInto(a, rel, rows, measured.items, &problems);
    if (problems.items.len != 0) std.debug.print("{s}", .{report.written()});
    for (problems.items) |p| std.debug.print("{s}\n", .{p});
    try testing.expectEqualDeep(@as([]const []const u8, &.{}), problems.items);
}
