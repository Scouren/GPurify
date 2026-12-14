//! The characterised pattern tables against the field solver (P01, P02):
//! each shipped stack's `metal1`, `via1` and `metal2` rows (sky130's
//! stratified, gf180mcu's and IHP's uniform) characterised by
//! `pattern.characterise`, then random routed layouts extracted by the
//! tables and solved by the boundary-element solve at the same mesh
//! settings, net by net. The error statistics per pattern class (mean, 95th
//! percentile, max of the relative error of each net's total capacitance
//! and of each coupling that matters) are gated at their measured values
//! and published in docs/src/reference/pex/capacitance.md. Then the
//! metamorphic laws on the tables, and the characterisation's determinism.
//! Slow: every case is field solves.
//!
//! Contents: `Process`, `processes`, `Class`, `Stats`, `gates`,
//! `covered_gates`, `Errors`; helpers `characterised`, `layoutInto`,
//! `compare`, `checkLaws`; the tests.

const std = @import("std");
const testing = std.testing;
const extract = @import("extract");
const fixture = @import("../fixture.zig");
const matrix = @import("matrix.zig");
const pattern = extract.pattern;
const capacitance = extract.capacitance;
const gpa = testing.allocator;

/// One shipped stack's three rows and its two metals' line width and first
/// spacing (the deck's `width` and `space` rules), nm.
const Process = struct { name: []const u8, rows: fixture.Rows, width: [2]f64, spacing: [2]f64 };

/// pdks/sky130.deck (`met1`, `via`, `met2`), pdks/gf180mcu.deck
/// (`metal1_con`, `via1`, `metal2_con`) and pdks/ihp_sg13g2.deck
/// (`metal1`, `via1`, `metal2`), each with its deck's rules.
const processes = [_]Process{
    .{ .name = "sky130", .rows = .of(
        .{ .thickness = 360, .height = 1376.1, .sheet = 0.125, .k = 4.5, .area = 0, .fringe = 0 },
        .{ .thickness = 270, .height = 1736.1, .sheet = 4.5, .k = 4.5, .area = 0, .fringe = 0 },
        .{ .thickness = 360, .height = 2006.1, .sheet = 0.125, .k = 4.2, .area = 0, .fringe = 0 },
    ), .width = .{ 140, 140 }, .spacing = .{ 140, 140 } },
    .{ .name = "gf180mcu", .rows = .of(
        .{ .thickness = 550, .height = 1230, .sheet = 0.09, .k = 4, .area = 0, .fringe = 0 },
        .{ .thickness = 600, .height = 1780, .sheet = 4.5, .k = 4, .area = 0, .fringe = 0 },
        .{ .thickness = 550, .height = 2380, .sheet = 0.09, .k = 4, .area = 0, .fringe = 0 },
    ), .width = .{ 230, 280 }, .spacing = .{ 230, 280 } },
    .{ .name = "ihp_sg13g2", .rows = .of(
        .{ .thickness = 420, .height = 1040, .sheet = 0.11, .k = 4.1, .area = 0, .fringe = 0 },
        .{ .thickness = 540, .height = 1460, .sheet = 9, .k = 4.1, .area = 0, .fringe = 0 },
        .{ .thickness = 490, .height = 2000, .sheet = 0.088, .k = 4.1, .area = 0, .fringe = 0 },
    ), .width = .{ 160, 200 }, .spacing = .{ 180, 210 } },
};

/// The layouts each process is checked on: parallel lines on one metal at
/// random spacings, metal1 lines crossed by metal2 lines, and random
/// routes on both.
const Class = enum { lateral, crossing, routed };

/// Layouts per class and process.
const cases = 3;

/// A coupling is compared when it is at least this share of both its
/// nets' totals; a smaller one moves no total by more.
const coupling_share = 0.1;

/// Relative errors of one class: count, mean, 95th percentile, max.
const Stats = struct {
    n: usize,
    mean: f64,
    p95: f64,
    max: f64,

    fn of(errors: []f64) Stats {
        std.mem.sort(f64, errors, {}, std.sort.asc(f64));
        var sum: f64 = 0;
        for (errors) |e| sum += e;
        const at = @min(errors.len - 1, (errors.len * 95 + 99) / 100 - 1);
        return .{ .n = errors.len, .mean = sum / @as(f64, @floatFromInt(errors.len)), .p95 = errors[at], .max = errors[errors.len - 1] };
    }
};

/// The gate per class, total C then coupling, over every net: the
/// measured max of all three processes, rounded up to the next hundredth
/// (docs/src/reference/pex/capacitance.md). A coupling error of 1 is a
/// coupling the tables miss outright.
const gates = std.enums.EnumArray(Class, [2]f64).init(.{
    .lateral = .{ 0.05, 0.51 },
    .crossing = .{ 0.12, 1.08 },
    .routed = .{ 0.13, 1.29 },
});

/// The same over the nets the tables cover (no coverage flag): those a
/// deck with `pex_field uncovered` leaves to them.
const covered_gates = std.enums.EnumArray(Class, [2]f64).init(.{
    .lateral = .{ 0.05, 0.51 },
    .crossing = .{ 0.12, 1.08 },
    .routed = .{ 0.10, 1.01 },
});

/// Relative errors appended per net total and per coupling that
/// matters; `[0]` every net, `[1]` the nets the tables cover (no flag).
const Errors = struct {
    totals: std.ArrayList(f64) = .empty,
    couplings: std.ArrayList(f64) = .empty,

    fn deinit(e: *Errors) void {
        e.totals.deinit(gpa);
        e.couplings.deinit(gpa);
    }

    /// Prints the statistics as `label`; whether they are within `gate`.
    fn report(e: *Errors, label: []const u8, gate: [2]f64) bool {
        if (e.totals.items.len == 0) {
            std.debug.print("{s}: no net\n", .{label});
            return true;
        }
        const total = Stats.of(e.totals.items);
        std.debug.print("{s}: total C n {d} mean {d:.4} p95 {d:.4} max {d:.4}", .{ label, total.n, total.mean, total.p95, total.max });
        var ok = total.max <= gate[0];
        if (e.couplings.items.len > 0) {
            const coupling = Stats.of(e.couplings.items);
            std.debug.print("; coupling n {d} mean {d:.4} p95 {d:.4} max {d:.4}", .{ coupling.n, coupling.mean, coupling.p95, coupling.max });
            ok = ok and coupling.max <= gate[1];
        }
        std.debug.print("\n", .{});
        return ok;
    }
};

// ---- private ----

/// `process`'s two metals characterised on `threads` threads.
fn characterised(process: *const Process, threads: u16, spacings: u8, check: bool, out: *pattern.characterise.Tables) !void {
    var diag: capacitance.Diagnostic = .{};
    const device: @TypeOf(fixture.device) = .{ .backend = .cpu, .min_work = .never, .threads = threads };
    try pattern.characterise.characteriseInto(gpa, device, process.rows.stack(), fixture.grid, &.{ @fromBackingInt(0), @fromBackingInt(2) }, .{ .width_nm = &process.width, .spacing_nm = &process.spacing, .spacings = spacings, .check = check }, out, &diag);
}

/// One random layout of `class` into `boxes` (cleared): lines on grid
/// nanometres, spacings at least the first table spacing.
fn layoutInto(rng: std.Random, process: *const Process, class: Class, boxes: *std.ArrayList(fixture.Box)) !void {
    boxes.clearRetainingCapacity();
    const w0: i64 = @intFromFloat(process.width[0]);
    const w2: i64 = @intFromFloat(process.width[1]);
    const s0: i64 = @intFromFloat(process.spacing[0]);
    switch (class) {
        .lateral => {
            var y: i64 = 0;
            for (0..3) |n| {
                const w = w0 + rng.intRangeAtMost(i64, 0, w0);
                const len = rng.intRangeAtMost(i64, 3_000, 6_000);
                const x = rng.intRangeAtMost(i64, 0, 1_000);
                try boxes.append(gpa, .{ .layer = 0, .net = @intCast(n), .r = .{ x, y, x + len, y + w } });
                y += w + s0 + rng.intRangeAtMost(i64, 0, 5 * s0);
            }
        },
        .crossing => {
            var y: i64 = 0;
            for (0..2) |n| {
                const w = w0 + rng.intRangeAtMost(i64, 0, w0);
                try boxes.append(gpa, .{ .layer = 0, .net = @intCast(n), .r = .{ 0, y, 5_000, y + w } });
                y += w + s0 + rng.intRangeAtMost(i64, 0, 3 * s0);
            }
            for (0..2) |k| {
                const w = w2 + rng.intRangeAtMost(i64, 0, w2);
                const x = 500 + @as(i64, @intCast(k)) * 2_000 + rng.intRangeAtMost(i64, 0, 1_000);
                try boxes.append(gpa, .{ .layer = 2, .net = @intCast(2 + k), .r = .{ x, -1_500, x + w, y + 1_500 } });
            }
        },
        .routed => {
            var placed: usize = 0;
            var tries: usize = 0;
            while (placed < 5 and tries < 200) : (tries += 1) {
                const on_m2 = rng.boolean();
                const w = if (on_m2) w2 else w0;
                const len = rng.intRangeAtMost(i64, 1_500, 5_000);
                const a = rng.intRangeAtMost(i64, 0, 5_000);
                const b = rng.intRangeAtMost(i64, 0, 5_000);
                const r: [4]i64 = if (on_m2) .{ b, a, b + w, a + len } else .{ a, b, a + len, b + w };
                const layer: u16 = if (on_m2) 2 else 0;
                // Same-layer neighbours keep the first spacing.
                const room = for (boxes.items) |o| {
                    if (o.layer != layer) continue;
                    if (r[0] < o.r[2] + s0 and o.r[0] < r[2] + s0 and r[1] < o.r[3] + s0 and o.r[1] < r[3] + s0) break false;
                } else true;
                if (!room) continue;
                try boxes.append(gpa, .{ .layer = layer, .net = @intCast(placed), .r = r });
                placed += 1;
            }
        },
    }
}

/// The relative errors of `boxes`' nets' totals and of their couplings
/// that matter, the tables' against the field solve's, appended to
/// `errors[0]`, and for the nets the tables cover to `errors[1]`.
fn compare(process: *const Process, t: pattern.Table, boxes: []const fixture.Box, errors: *[2]Errors) !void {
    var c = try fixture.Case.init(boxes, &.{}, 3);
    defer c.deinit();
    const nets: u32 = @intCast(boxes.len);
    const ours = try matrix.tablesFf(gpa, &process.rows, t, &c, nets);
    defer gpa.free(ours);
    const theirs = try matrix.solvedFf(gpa, &process.rows, &c, nets);
    defer gpa.free(theirs);
    const covered = try matrix.coveredInto(gpa, &process.rows, t, &c, nets);
    defer gpa.free(covered);
    for (0..nets) |i| {
        const want = theirs[i * nets + i];
        const e = @abs(ours[i * nets + i] - want) / want;
        try errors[0].totals.append(gpa, e);
        if (covered[i]) try errors[1].totals.append(gpa, e);
        for (i + 1..nets) |j| {
            const cw = -0.5 * (theirs[i * nets + j] + theirs[j * nets + i]);
            if (cw < coupling_share * @min(want, theirs[j * nets + j])) continue;
            const ec = @abs(-ours[i * nets + j] - cw) / cw;
            try errors[0].couplings.append(gpa, ec);
            if (covered[i] and covered[j]) try errors[1].couplings.append(gpa, ec);
        }
    }
}

/// The laws a neighbour obeys on tables `t`, each within `tol`: beside a
/// grounded neighbour a line's fringe to the substrate never rises over
/// the isolated line's (shielding), its fringe and coupling together never
/// fall under it (the Maxwell diagonal grows with every conductor added),
/// and the coupling never rises as the neighbour moves away.
fn checkLaws(t: pattern.Table, tol: f64) !void {
    for (0..t.layer.len) |r| {
        const row: u16 = @intCast(r);
        const isolated = t.fringe_af_um[row];
        var last = std.math.inf(f64);
        var s: f64 = t.spacing_nm[t.spacing_start[row]];
        while (s < 2.0 * pattern.table.reachNm(t, row)) : (s *= 1.05) {
            const l = pattern.table.lateral(t, row, s);
            try testing.expect(l.fringe_af_um <= isolated * (1.0 + tol));
            try testing.expect(l.fringe_af_um + l.coupling_af_um >= isolated * (1.0 - tol));
            try testing.expect(l.coupling_af_um <= last * (1.0 + 1e-12));
            last = l.coupling_af_um;
        }
    }
}

// ---- tests ----

test "pattern C per net against the field solve, per class on each shipped stack, within the measured error" {
    // Oracle: the boundary-element field solve (an independent computation
    // of the same physics on the whole layout, not a sum of patterns) at
    // the mesh settings the tables were characterised with; its own
    // discretisation error is each table's `error_bound`, reported apart.
    // And law (metamorphic, `checkLaws`) on each process's tables.
    var prng: std.Random.DefaultPrng = .init(0x5EED_CA9);
    const rng = prng.random();
    var boxes: std.ArrayList(fixture.Box) = .empty;
    defer boxes.deinit(gpa);
    var failed = false;
    for (&processes) |*process| {
        var tables: pattern.characterise.Tables = .{};
        defer tables.deinit(gpa);
        try characterised(process, fixture.device.threads, 5, true, &tables);
        var buf: [96]u8 = undefined;
        std.debug.print("{s}: error bound {d:.4}, mesh {s}\n", .{ process.name, tables.error_bound, tables.mesh(&buf) });
        try checkLaws(tables.table(), tables.error_bound);
        for (std.enums.values(Class)) |class| {
            var errors: [2]Errors = .{ .{}, .{} };
            defer for (&errors) |*e| e.deinit();
            for (0..cases) |_| {
                try layoutInto(rng, process, class, &boxes);
                try compare(process, tables.table(), boxes.items, &errors);
            }
            var label: [64]u8 = undefined;
            if (!errors[0].report(try std.fmt.bufPrint(&label, "{s} {t} every net", .{ process.name, class }), gates.get(class))) failed = true;
            if (!errors[1].report(try std.fmt.bufPrint(&label, "{s} {t} covered", .{ process.name, class }), covered_gates.get(class))) failed = true;
        }
    }
    try testing.expect(!failed);
}

test "characterisation gives the same bytes on one thread and on eight" {
    // Oracle: determinism (a fixed solve and fold order): the deck text of
    // the tables characterised twice, on 1 thread and on 8, compared byte
    // for byte.
    var texts: [2]std.Io.Writer.Allocating = .{ .init(gpa), .init(gpa) };
    defer for (&texts) |*t| t.deinit();
    for ([_]u16{ 1, 8 }, &texts) |threads, *text| {
        var tables: pattern.characterise.Tables = .{};
        defer tables.deinit(gpa);
        try characterised(&processes[0], threads, 2, false, &tables);
        var buf: [96]u8 = undefined;
        try pattern.table.write(&text.writer, tables.table(), &.{ "met1", "met2" }, .{ .stack = pattern.table.stackHash(processes[0].rows.stack()), .solver = "bem", .mesh = tables.mesh(&buf), .error_bound = tables.error_bound });
    }
    try testing.expectEqualStrings(texts[0].written(), texts[1].written());
}
