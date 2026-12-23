//! Process corners as physical states (PEX-006: P19, P20, P21, P22, P23):
//! each corner against a single-corner run of a deck whose nominal stack
//! and drawn shapes are that corner's, the closed forms of a wire and a
//! plate under each change, the refusals of an edit that would change
//! connectivity, the sensitivities against their closed-form derivatives
//! and a smaller step, the linear model against a corner, and the
//! envelope's bounds. New.
//!
//! The layout: met1 wires A (0..10000 × 0..200) and B (0..10000 ×
//! 500..700), 300 apart, and a met2 plate C (2000..4000 × -500..1200)
//! across both, 900 above met1's top. A grid of 1 nm.

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const extract = @import("extract");
const ParasiticNetwork = extract.network.ParasiticNetwork;
const Kind = extract.network.Kind;
const gpurify = @import("gpurify");
const harness = @import("harness.zig");
const gpa = testing.allocator;
const ex = gpurify.@"export";

/// One layer's `pex` row, at the nominal temperature 25C.
const Row = struct {
    layer: []const u8,
    thickness: f64,
    height: f64,
    sheet: f64,
    dielectric: f64,
    area: f64,
    fringe: f64,
    tc1: f64 = 3e-3,
    tc2: f64 = 1e-6,
    dielectric_tc: ?f64 = -2e-4,
};

const rows = [_]Row{
    .{ .layer = "met1", .thickness = 100, .height = 1000, .sheet = 0.1, .dielectric = 3.9, .area = 30, .fringe = 40 },
    .{ .layer = "via1", .thickness = 100, .height = 1100, .sheet = 2, .dielectric = 3.9, .area = 0, .fringe = 0, .dielectric_tc = null },
    .{ .layer = "met2", .thickness = 100, .height = 2000, .sheet = 0.05, .dielectric = 3.9, .area = 20, .fringe = 30 },
};

/// A value a corner states in place of a row's.
const Override = struct { layer: []const u8, key: enum { thickness, height, sheet, dielectric }, value: f64 };

/// A corner as data: the deck text that states it and the deck and
/// layout that are it are both written from this.
const Spec = struct {
    name: []const u8,
    celsius: ?f64 = null,
    overrides: []const Override = &.{},
    /// met1's total width change, nm.
    bias: i64 = 0,
    /// met2's displacement, nm.
    shift: [2]i64 = .{ 0, 0 },
};

/// The PDK author's five corners at two temperatures, and a mask shift.
const specs = blk: {
    const five = [_]Spec{
        .{ .name = "typical" },
        .{ .name = "cworst", .overrides = &.{ .{ .layer = "met1", .key = .thickness, .value = 110 }, .{ .layer = "met1", .key = .dielectric, .value = 4.2 } }, .bias = 20 },
        .{ .name = "cbest", .overrides = &.{ .{ .layer = "met1", .key = .thickness, .value = 90 }, .{ .layer = "met1", .key = .dielectric, .value = 3.6 } }, .bias = -20 },
        .{ .name = "rcworst", .overrides = &.{ .{ .layer = "met1", .key = .sheet, .value = 0.12 }, .{ .layer = "met2", .key = .height, .value = 1950 } }, .bias = -20 },
        .{ .name = "rcbest", .overrides = &.{ .{ .layer = "met1", .key = .sheet, .value = 0.08 }, .{ .layer = "met2", .key = .height, .value = 2050 } }, .bias = 20 },
    };
    var out: [11]Spec = undefined;
    for (five, 0..) |s, i| {
        out[2 * i] = s;
        out[2 * i].name = s.name ++ "_25c";
        out[2 * i].celsius = 25;
        out[2 * i + 1] = s;
        out[2 * i + 1].name = s.name ++ "_125c";
        out[2 * i + 1].celsius = 125;
    }
    out[10] = .{ .name = "shifted", .shift = .{ 50, -30 } };
    break :blk out;
};

const head =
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
    \\
;

// ---- private ----

/// The deck: rows with a spec's overrides in place, at `operating` C, and
/// `extra` after them.
fn deckText(arena: Allocator, overrides: []const Override, operating: f64, extra: []const u8) ![]const u8 {
    var w: std.Io.Writer.Allocating = .init(arena);
    try w.writer.print("{s}temperature {d}C nominal 25C\n", .{ head, operating });
    for (rows) |r| {
        var row = r;
        for (overrides) |o| if (std.mem.eql(u8, o.layer, r.layer)) switch (o.key) {
            .thickness => row.thickness = o.value,
            .height => row.height = o.value,
            .sheet => row.sheet = o.value,
            .dielectric => row.dielectric = o.value,
        };
        try w.writer.print("pex {s} thickness {d}nm height {d}nm sheet {d}ohm dielectric {d} area_cap {d}aF/um2 fringe_cap {d}aF/um tc1 {e}/K tc2 {e}/K2", .{ row.layer, row.thickness, row.height, row.sheet, row.dielectric, row.area, row.fringe, row.tc1, row.tc2 });
        if (row.dielectric_tc) |d| try w.writer.print(" dielectric_tc {e}/K", .{d});
        try w.writer.writeByte('\n');
    }
    try w.writer.writeAll(extra);
    return w.written();
}

/// `deckText` with every `fringe_cap` 0: the closed forms below are of an
/// area, two facing walls and an overlap, which no neighbour changes.
fn platesText(arena: Allocator, operating: f64, extra: []const u8) ![]const u8 {
    var text = try deckText(arena, &.{}, operating, extra);
    for ([_][]const u8{ "fringe_cap 40aF", "fringe_cap 30aF" }) |stated| text = try std.mem.replaceOwned(u8, arena, text, stated, "fringe_cap 0aF");
    return text;
}

/// The `corner` lines that state `s`.
fn cornerLines(arena: Allocator, s: Spec) ![]const u8 {
    var w: std.Io.Writer.Allocating = .init(arena);
    for (rows) |r| {
        var first = true;
        for (s.overrides) |o| if (std.mem.eql(u8, o.layer, r.layer)) {
            if (first) try w.writer.print("corner {s} {s}", .{ s.name, r.layer });
            first = false;
            try w.writer.print(" {t} {d}{s}", .{ o.key, o.value, switch (o.key) {
                .thickness, .height => "nm",
                .sheet => "ohm",
                .dielectric => "",
            } });
        };
        if (!first) try w.writer.writeByte('\n');
    }
    if (s.celsius) |c| try w.writer.print("corner {s} temperature {d}C\n", .{ s.name, c });
    if (s.bias != 0) try w.writer.print("corner {s} bias met1 {d}nm\n", .{ s.name, s.bias });
    if (s.shift[0] != 0 or s.shift[1] != 0) try w.writer.print("corner {s} shift met2 {d}nm {d}nm\n", .{ s.name, s.shift[0], s.shift[1] });
    return w.written();
}

/// The layout, met1 grown by `bias / 2` a side and met2 moved by `shift`.
fn layout(arena: Allocator, bias: i64, shift: [2]i64) !harness.Layout {
    var l: harness.Layout = .{};
    const b = @divExact(bias, 2);
    try l.rect(arena, "met1", -b, -b, 10000 + b, 200 + b);
    try l.rect(arena, "met1", -b, 500 - b, 10000 + b, 700 + b);
    try l.rect(arena, "met2", 2000 + shift[0], -500 + shift[1], 4000 + shift[0], 1200 + shift[1]);
    try l.label(arena, "met1", 100, 100, "A");
    try l.label(arena, "met1", 100, 600, "B");
    try l.label(arena, "met2", 3000, 300, "C");
    return l;
}

fn runOf(arena: Allocator, name: []const u8, deck: []const u8, l: harness.Layout) !gpurify.Run {
    var f: harness.Fixture = .init(name, &.{"PEX-006"}, deck, .{ .pex = true });
    f.layout = l;
    const r = try harness.run(arena, &f);
    switch (r.summary.pex) {
        .ran => {},
        .refused => |why| {
            std.debug.print("{s}: pex refused: {s}\n", .{ name, why });
            return error.TestUnexpectedResult;
        },
        else => return error.TestUnexpectedResult,
    }
    return r;
}

/// Every column of `a` and `b` byte for byte; the first difference printed.
fn expectSameBytes(what: []const u8, a: *const ParasiticNetwork, b: *const ParasiticNetwork) !void {
    inline for (@typeInfo(ParasiticNetwork).@"struct".field_names) |f| {
        const x = std.mem.sliceAsBytes(@field(a, f).items);
        const y = std.mem.sliceAsBytes(@field(b, f).items);
        if (!std.mem.eql(u8, x, y)) {
            std.debug.print("{s}: column {s} differs ({d} and {d} bytes)\n", .{ what, f, x.len, y.len });
            if (comptime std.mem.eql(u8, f, "value")) for (a.value.items, b.value.items, 0..) |u, v, i| if (u != v) std.debug.print("  row {d}: {e} and {e}\n", .{ i, u, v });
            return error.TestExpectedEqual;
        }
    }
}

/// A net's id by its label.
fn netId(r: *const gpurify.Run, name: []const u8) u32 {
    return @backingInt(r.extracted.ports.netOf(r.loaded.strings.get(name).?).?);
}

/// The sum of `kind` between nets `a` and `b` (ground for null).
fn between(r: *const gpurify.Run, n: *const ParasiticNetwork, kind: Kind, a: []const u8, b: ?[]const u8) f64 {
    const x = netId(r, a);
    const y: ?u32 = if (b) |name| netId(r, name) else null;
    var total: f64 = 0;
    for (n.from.items, n.to.items, n.kind.items, n.value.items) |from, to, k, v| {
        if (k != kind) continue;
        const p = n.node_net.items[@backingInt(from)];
        const q: ?u32 = if (to == .ground) null else n.node_net.items[@backingInt(to)];
        const same = if (y) |yy| (q != null and ((p == x and q.? == yy) or (p == yy and q.? == x))) else (p == x and (q == null or q.? == x));
        if (same) total += v;
    }
    return total;
}

fn expectClose(want: f64, got: f64, rel: f64) !void {
    if (@abs(got - want) <= rel * @abs(want)) return;
    std.debug.print("want {e}, got {e} (relative {e}, allowed {e})\n", .{ want, got, (got - want) / want, rel });
    return error.TestExpectedApproxEqRel;
}

/// The derivatives of `r`'s sensitivities, aligned with `out[0]`, the nominal.
fn derivatives(a: Allocator, r: *const gpurify.Run) ![]ParasiticNetwork {
    const v = r.outputs.variations.items;
    const ends = try a.alloc([2]*const ParasiticNetwork, v.len);
    const steps = try a.alloc(f64, v.len);
    for (v, ends, steps) |*x, *e, *h| {
        e.* = .{ &x.plus, &x.minus };
        h.* = x.sensitivity.step;
    }
    const out = try a.alloc(ParasiticNetwork, v.len + 1);
    @memset(out, .empty);
    var diag: ex.Diagnostic = .{};
    try ex.envelope.derivativesInto(a, &r.outputs.parasitics.?, ends, steps, out, &diag);
    return out;
}

// ---- tests ----

test "every corner is a run of the deck and layout that are that corner, byte for byte" {
    // Oracle: metamorphic (the brief's defining relation). Corner `X` of
    // the eleven-corner deck equals the nominal network of a deck whose
    // rows hold X's values at `temperature T nominal 25C`, over a layout
    // drawn with met1 already grown by X's bias and met2 already moved by
    // its shift: written from one data row, never through the corner code.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var lines: std.ArrayList(u8) = .empty;
    for (specs) |s| try lines.appendSlice(a, try cornerLines(a, s));
    const all = try runOf(a, "corners/all", try deckText(a, &.{}, 25, lines.items), try layout(a, 0, .{ 0, 0 }));
    try testing.expectEqual(specs.len, all.outputs.corners.items.len);
    for (specs, all.outputs.corners.items) |s, *c| {
        try testing.expectEqualStrings(s.name, all.loaded.strings.resolve(c.name));
        const alone = try runOf(a, s.name, try deckText(a, s.overrides, s.celsius orelse 25, ""), try layout(a, s.bias, s.shift));
        try expectSameBytes(s.name, &alone.outputs.parasitics.?, &c.network);
        try testing.expectEqual(273.15 + (s.celsius orelse 25), c.temperature_k.?);
    }
}

test "a wire and a plate move by their closed forms" {
    // Oracle: closed forms, from the row values alone. At 125C (ΔT = 100 K)
    // wire A, L × W = (10000 + Δw) × (200 + Δw) nm, is
    // R = 0.1·(1 + 3e-3·ΔT + 1e-6·ΔT²)·L/W Ω and
    // C = 30·L·W/1e6·(1 − 2e-4·ΔT)/1e3 fF on rows without fringe; plate C over
    // A couples ε0·3.9·(1 − 2e-4·ΔT)·(2000 × W)/1e6 / 0.9 aF across met1's
    // 900 nm gap to met2, and the plate moved 2050 left over 1950 × 200 nm
    // of A (it then overhangs A's end at x 0).
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const extra = "corner hot temperature 125C\ncorner wide bias met1 40nm\ncorner moved shift met2 -2050nm 0nm\n";
    const r = try runOf(a, "corners/closed", try platesText(a, 25, extra), try layout(a, 0, .{ 0, 0 }));
    const nominal = &r.outputs.parasitics.?;
    const hot = &r.outputs.corners.items[0].network;
    const wide = &r.outputs.corners.items[1].network;
    const moved = &r.outputs.corners.items[2].network;
    const dt = (273.15 + 125.0) - (273.15 + 25.0);
    const ohm = 1.0 + 3e-3 * dt + 1e-6 * dt * dt;
    const eps = 1.0 - 2e-4 * dt;
    const e0 = 8.8541878128;
    for ([_]struct { *const ParasiticNetwork, f64, f64, f64 }{ .{ nominal, 0, 1, 1 }, .{ hot, 0, ohm, eps }, .{ wide, 40, 1, 1 } }) |case| {
        const L = 10000 + case[1];
        const W = 200 + case[1];
        try expectClose(0.1 * case[2] * L / W, between(&r, case[0], .resistance, "A", null), 1e-12);
        try expectClose(30.0 * L * W / 1e6 * case[3] / 1e3, between(&r, case[0], .ground_cap, "A", null), 1e-12);
        try expectClose(e0 * 3.9 * case[3] * (2000.0 * W / 1e6) / 0.9 / 1e3, between(&r, case[0], .coupling_cap, "A", "C"), 1e-12);
    }
    try expectClose(e0 * 3.9 * (1950.0 * 200.0 / 1e6) / 0.9 / 1e3, between(&r, moved, .coupling_cap, "A", "C"), 1e-12);
    try expectClose(between(&r, nominal, .resistance, "A", null), between(&r, moved, .resistance, "A", null), 0);
}

test "an edit that joins, opens or erases a wire is refused by name and place" {
    // Oracle: hand-derived. A and B are 300 apart: a 300 nm bias (150 a
    // side) closes the gap along x -150..10150 at y 350; a -200 nm bias
    // erases the 200-wide wires. Connectivity is the drawn layout's, so
    // both refuse, naming the layer, the nets and, for the join, where.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var f: harness.Fixture = .init("corners/join", &.{"PEX-006"}, try deckText(a, &.{}, 25, "corner fat bias met1 300nm\n"), .{ .pex = true });
    f.layout = try layout(a, 0, .{ 0, 0 });
    const joined = try harness.run(a, &f);
    try testing.expect(joined.summary.pex == .refused);
    try testing.expectEqualStrings("corner fat: layer met1: the edit joins net A and net B at (-150, 350)-(10150, 350), and a corner changes values, never connectivity", joined.summary.pex.refused);
    f.deck = try deckText(a, &.{}, 25, "corner thin bias met1 -200nm\n");
    const erased = try harness.run(a, &f);
    try testing.expect(erased.summary.pex == .refused);
    try testing.expect(std.mem.startsWith(u8, erased.summary.pex.refused, "corner thin: the edit of layer met1 opens, erases or reroutes net A:"));
}

test "a corner's temperature notes each layer whose capacitance it leaves" {
    // Oracle: spec example (P19). via1's row (dielectric 3.9) states no
    // dielectric_tc, nor, here, met2's; met1's does. A corner at 125C over
    // a 25C nominal names via1 and met2, in layer order; one at 25C, the
    // nominal temperature, names none.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const written = try deckText(a, &.{}, 25, "corner hot temperature 125C\ncorner same temperature 25C\n");
    const deck = try std.mem.replaceOwned(u8, a, written, "fringe_cap 30aF/um tc1 3e-3/K tc2 1e-6/K2 dielectric_tc -2e-4/K", "fringe_cap 30aF/um tc1 3e-3/K tc2 1e-6/K2");
    const r = try runOf(a, "corners/notes", deck, try layout(a, 0, .{ 0, 0 }));
    const notes = r.outputs.corners.items[0].notes;
    try testing.expectEqual(2, notes.len);
    try testing.expectEqualStrings("layer via1's capacitance does not move with temperature: its pex row states no dielectric_tc", notes[0]);
    try testing.expectEqualStrings("layer met2's capacitance does not move with temperature: its pex row states no dielectric_tc", notes[1]);
    try testing.expectEqual(0, r.outputs.corners.items[1].notes.len);
}

test "sensitivities match their closed-form derivatives and a smaller step" {
    // Oracle: closed forms. Wire A's R = 0.1·(L + Δ)/(W + Δ) has derivative
    // −0.1·(L − W)/W² at Δ = 0, and its central difference with step h is
    // −0.1·(L − W)/(W² − h²): second order in h/W. Its ground C, on rows
    // without fringe, is quadratic in Δ, so the difference is exact:
    // 30·(L + W)/1e6/1e3 fF per nm. The plate's ε0·k·A/g is linear in k
    // (ε0·A/g per unit k) and has derivative −ε0·k·A/g² in met2's height
    // (difference −ε0·k·A/(g² − h²)). A 10 nm width step lands nearer
    // the derivative than a 20 nm one, by the ratio (10/20)² to within
    // (h/W)² (2%).
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const L = 10000.0;
    const W = 200.0;
    const e0 = 8.8541878128;
    const plate = 2000.0 * 200.0 / 1e6;
    var exact_error: [2]f64 = undefined;
    for ([_]f64{ 20, 10 }, &exact_error) |h, *err| {
        const extra = try std.fmt.allocPrint(a, "sensitivity met1 width step {d}nm\nsensitivity met1 dielectric step 0.1\nsensitivity met2 height step 20nm\n", .{h});
        const r = try runOf(a, "corners/sensitivity", try platesText(a, 25, extra), try layout(a, 0, .{ 0, 0 }));
        const d = try derivatives(a, &r);
        const width_fd = between(&r, &d[1], .resistance, "A", null);
        try expectClose(-0.1 * (L - W) / (W * W - h * h), width_fd, 1e-9);
        err.* = @abs(width_fd - (-0.1 * (L - W) / (W * W)));
        try testing.expect(err.* <= 0.1 * (L - W) / (W * W) * (h / W) * (h / W) * 1.02);
        try expectClose(30.0 * (L + W) / 1e6 / 1e3, between(&r, &d[1], .ground_cap, "A", null), 1e-9);
        try expectClose(e0 * plate / 0.9 / 1e3, between(&r, &d[2], .coupling_cap, "A", "C"), 1e-9);
        try expectClose(-e0 * 3.9 * plate / ((900.0 * 900.0 - 400.0) / 1e6) / 1e3 / 1e3, between(&r, &d[3], .coupling_cap, "A", "C"), 1e-9);
    }
    try expectClose(exact_error[0] / 4.0, exact_error[1], 0.02);
}

test "the linear model reproduces a corner within its second-order bound" {
    // Oracle: Taylor's theorem on the closed forms. A corner with a 40 nm
    // bias, met1's dielectric 4.0 and met2 at 2010 nm is, to first order,
    // the nominal plus each derivative times its move. Wire A's R misses
    // by 0.1·(L − W)·(Δ²/W³ + h·|Δ|·h/(W²·(W² − h²))) at most and its
    // ground C (without fringe, quadratic, a dielectric and height that do not touch it)
    // by exactly 30·Δ²/1e6/1e3 fF.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const extra = "sensitivity met1 width step 20nm\nsensitivity met1 dielectric step 0.1\nsensitivity met2 height step 20nm\n" ++
        "corner lin bias met1 40nm\ncorner lin met1 dielectric 4.0\ncorner lin met2 height 2010nm\n";
    const r = try runOf(a, "corners/linear", try platesText(a, 25, extra), try layout(a, 0, .{ 0, 0 }));
    const d = try derivatives(a, &r);
    const corner = &r.outputs.corners.items[0].network;
    const moves = [_]f64{ 40, 0.1, 10 };
    const L = 10000.0;
    const W = 200.0;
    const h = 20.0;
    const D = 40.0;
    for ([_]struct { Kind, f64 }{ .{ .resistance, 0.1 * (L - W) * (D * D / (W * W * W) + h * D * h / (W * W * (W * W - h * h))) }, .{ .ground_cap, 30.0 * D * D / 1e6 / 1e3 } }) |case| {
        var predicted = between(&r, &d[0], case[0], "A", null);
        for (moves, d[1..]) |m, *dn| predicted += m * between(&r, dn, case[0], "A", null);
        const got = between(&r, corner, case[0], "A", null);
        if (!(@abs(got - predicted) <= case[1] * 1.000001)) {
            std.debug.print("{t}: corner {e}, linear model {e}, bound {e}\n", .{ case[0], got, predicted, case[1] });
            return error.TestUnexpectedResult;
        }
    }
}

test "the envelope holds min ≤ typ ≤ max, each a corner's own value" {
    // Oracle: the envelope's definition (accuracy.md, PEX-006): per slot,
    // min and max are the smallest and largest of the nominal's and every
    // corner's aligned value, typ the nominal's.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var lines: std.ArrayList(u8) = .empty;
    for (specs) |s| try lines.appendSlice(a, try cornerLines(a, s));
    const r = try runOf(a, "corners/envelope", try deckText(a, &.{}, 25, lines.items), try layout(a, 0, .{ 0, 0 }));
    const all = try a.alloc(*const ParasiticNetwork, specs.len + 1);
    all[0] = &r.outputs.parasitics.?;
    for (all[1..], r.outputs.corners.items) |*p, *c| p.* = &c.network;
    const aligned = try a.alloc(ParasiticNetwork, all.len);
    @memset(aligned, .empty);
    var diag: ex.Diagnostic = .{};
    try ex.envelope.alignInto(a, all, aligned, &diag);
    var three: [3]ParasiticNetwork = @splat(.empty);
    try ex.envelope.envelopeInto(a, all[0], all[1..], &three, &diag);
    for (three[0].value.items, three[1].value.items, three[2].value.items, 0..) |low, typ, high, row| {
        try testing.expect(low <= typ and typ <= high);
        try testing.expectEqual(aligned[0].value.items[row], typ);
        var held_low = false;
        var held_high = false;
        for (aligned) |n| {
            held_low = held_low or n.value.items[row] == low;
            held_high = held_high or n.value.items[row] == high;
        }
        try testing.expect(held_low and held_high);
    }
}
