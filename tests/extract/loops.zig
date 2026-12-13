//! Loop inductance through a return path, and R(f) and L(f) with skin and
//! proximity effect: `henry.extractPortsInto` against closed forms and
//! laws. FastHenry on the same loops is in fasthenry.zig
//! (`-Dcomparison-tests`).
//!
//! The stack: a return plane on `m1` (layer 0, 100 nm thick, its top at
//! 100 nm) and signals on `m2` (layer 2, 100 nm thick from 200 nm), both
//! 0.1 ohm/sq, so a signal sits 100 nm above its return.
//!
//! Contents: helpers `rows`, `solve`, `loopLR`; then the tests.

const std = @import("std");
const testing = std.testing;
const extract = @import("extract");
const fixture = @import("fixture.zig");
const Box = fixture.Box;
const Case = fixture.Case;
const Rows = fixture.Rows;
const henry = extract.henry;
const filament = extract.filament;
const gpa = testing.allocator;

const mu0 = henry.skin.mu0;
const no_vias: extract.Vias = .{ .cut = &.{}, .connects = &.{} };
/// The signal's and the return's nets.
const signal: u32 = 0;
const ground: u32 = 1;
/// Search distance that every return in these layouts is within.
const near_m = 5e-6;

/// A 20 x 2 um bar on the thick `m1`, net 0.
const thick_bar = [_]Box{.{ .layer = 0, .net = 0, .r = .{ 0, 0, 20_000, 2_000 } }};
const sigma_thick = 1e8;

// ---- private ----

/// `m1` from 0 to 100 nm, `m2` from 200 to 300 nm, 0.1 ohm/sq each.
fn rows() Rows {
    var r = fixture.uniformRows(1.0, 0.25);
    r.height = .{ 0, 100, 200 };
    return r;
}

/// `Z(f)` of `signals` over `boxes`, as loops through `returns` (null:
/// each net alone).
fn solve(boxes: []const Box, signals: []const u32, returns: ?[]const u32, frequencies: []const f64, out: *henry.PortMatrix, refusal: *henry.Refusal) henry.PortsError!void {
    try solveOn(boxes, &rows(), henry.skin.default_face_fraction, signals, returns, frequencies, out, refusal);
}

/// `solve` on the stack `r` with the skin rule's face fraction `face`.
fn solveOn(boxes: []const Box, r: *const Rows, face: f64, signals: []const u32, returns: ?[]const u32, frequencies: []const f64, out: *henry.PortMatrix, refusal: *henry.Refusal) henry.PortsError!void {
    var c = Case.init(boxes, &.{}, 3) catch return error.OutOfMemory;
    defer c.deinit();
    const problem: henry.Problem = .{ .store = &c.store, .nets = &c.nets, .global = &.{}, .vias = no_vias, .stack = r.stack(), .grid = fixture.grid };
    const loop: ?henry.Loop = if (returns) |nets| .{ .returns = nets, .search_m = near_m } else null;
    try henry.extractPortsInto(gpa, 4, problem, signals, .{ .frequencies_hz = frequencies, .loop = loop, .face_fraction = face }, out, refusal);
}

/// A 2 um square section on `m1`, `σ = 10⁸` S/m: 0.005 ohm/sq.
fn thickRows() Rows {
    var r = rows();
    r.thickness[0] = 2000;
    r.sheet[0] = 0.005;
    return r;
}

/// The loop L and R of port `q` at frequency index `f`.
fn loopLR(m: *const henry.PortMatrix, f: usize, q: usize) [2]f64 {
    const z = m.at(f, q, q);
    return .{ z.im / (2.0 * std.math.pi * m.frequency_hz.items[f]), z.re };
}

/// A signal `l × w` um at the origin on `m2` and its return plane, the
/// same footprint widened by `margin` um each side, on `m1`.
fn stripOverPlane(l: i64, w: i64, margin: i64) [2]Box {
    return .{
        .{ .layer = 2, .net = signal, .r = .{ 0, 0, l * 1000, w * 1000 } },
        .{ .layer = 0, .net = ground, .r = .{ 0, -margin * 1000, l * 1000, (w + margin) * 1000 } },
    };
}

/// The uniform-current loop of two stacked `l × w` bars, `t` thick, their
/// centres `dz` apart: `Ls + Lr − 2M` from whole-bar integrals.
fn platesLoop(l: f64, w: f64, t: f64, dz: f64) f64 {
    const self = filament.selfInductanceExact(l, w, t);
    const a: filament.Filament = .init(.{ 0, w / 2.0, 0 }, .{ l, w / 2.0, 0 }, w, t);
    const b: filament.Filament = .init(.{ 0, w / 2.0, dz }, .{ l, w / 2.0, dz }, w, t);
    return 2.0 * self - 2.0 * filament.mutual(a, b);
}

test "a strip over its own width of plane is the plates' loop at low frequency" {
    // Oracle: reference implementation. At 1 kHz `ωL/R` is 1e-7, so the
    // current in each plate is the one of least resistance: uniform. The
    // loop is then `Ls + Lr − 2M` of the two whole bars, from the exact
    // uniform-current integrals of one brick each, where the solve sums
    // its gridded return cell by cell; to 1e-6. R is the two plates in
    // series, `2 · 0.1 · l/w` ohm, to 1e-9.
    var out: henry.PortMatrix = .empty;
    defer out.deinit(gpa);
    var refusal: henry.Refusal = .{};
    const boxes = stripOverPlane(20, 5, 0);
    try solve(&boxes, &.{signal}, &.{ground}, &.{1e3}, &out, &refusal);
    const lr = loopLR(&out, 0, 0);
    const want_l = platesLoop(20e-6, 5e-6, 100e-9, 200e-9);
    try testing.expect(@abs(lr[0] - want_l) / want_l < 1e-6);
    try testing.expect(@abs(lr[1] - 0.8) / 0.8 < 1e-9);
}

test "wider plates approach the parallel-plate closed form" {
    // Oracle: closed form (the parallel-plate line, `L = µ0·l·(h + (t1 +
    // t2)/3)/w` for plates of width w at gap h, uniform current). The
    // closed form drops the plates' edges and ends, so the solve sits
    // below it by a share that falls as `w/h` grows: 7.7, 4.8, 3.2 and
    // 2.6 % for 40 um plates 5, 10, 20 and 30 um wide in the whole-bar
    // integrals (`platesLoop`); held to falling at each step, under 10 %
    // at 5 um and under 3 % at 30 um.
    var last: f64 = 0.1;
    for ([_]i64{ 5, 10, 20, 30 }) |w| {
        var out: henry.PortMatrix = .empty;
        defer out.deinit(gpa);
        var refusal: henry.Refusal = .{};
        const boxes = stripOverPlane(40, w, 0);
        try solve(&boxes, &.{signal}, &.{ground}, &.{1e3}, &out, &refusal);
        const wm = @as(f64, @floatFromInt(w)) * 1e-6;
        const plates = mu0 * 40e-6 * (100e-9 + 200e-9 / 3.0) / wm;
        const short = (plates - loopLR(&out, 0, 0)[0]) / plates;
        try testing.expect(short > 0.0 and short < last);
        last = short;
    }
    try testing.expect(last < 0.03);
}

test "a loop reads the same from either end" {
    // Oracle: law (a loop's impedance does not depend on which end is its
    // port). The plane overhangs the 5 um strip by 1 um at x < 0 and 2 um
    // past x = 5 um; mirroring the layout in x puts the port at the other
    // end of the same loop. L and R agree to 1e-7 at 1 MHz and 10 GHz: the
    // mirror moves every brick integral to other coordinates, whose
    // cancellation leaves the 1 MHz loop L 5e-9 apart (R to 1e-15).
    const drawn = [_]Box{
        .{ .layer = 2, .net = signal, .r = .{ 0, 0, 5_000, 1_000 } },
        .{ .layer = 0, .net = ground, .r = .{ -1_000, -1_000, 7_000, 2_000 } },
    };
    var mirrored = drawn;
    for (&mirrored, drawn) |*b, d| b.r = .{ 5_000 - d.r[2], d.r[1], 5_000 - d.r[0], d.r[3] };
    var got: [2][2][2]f64 = undefined;
    for ([_][]const Box{ &drawn, &mirrored }, &got) |boxes, *g| {
        var out: henry.PortMatrix = .empty;
        defer out.deinit(gpa);
        var refusal: henry.Refusal = .{};
        try solve(boxes, &.{signal}, &.{ground}, &.{ 1e6, 1e10 }, &out, &refusal);
        g.* = .{ loopLR(&out, 0, 0), loopLR(&out, 1, 0) };
    }
    for (got[0], got[1]) |a, b| {
        for (a, b) |x, y| try testing.expect(@abs(x - y) <= 1e-7 * @abs(x));
    }
}

test "a signal with no return within the search distance is refused" {
    // Oracle: definition. A return 0.2 um below each end is within a
    // search of 5 um; the same plane moved 100 um aside is not, and the
    // refusal names the net and the nearest return cell's distance, which
    // is at least the 100 um offset. A net named as signal and return, or
    // no return net at all, is refused too.
    var out: henry.PortMatrix = .empty;
    defer out.deinit(gpa);
    var refusal: henry.Refusal = .{};
    const aside = [_]Box{
        .{ .layer = 2, .net = signal, .r = .{ 0, 0, 5_000, 1_000 } },
        .{ .layer = 0, .net = ground, .r = .{ 0, 101_000, 5_000, 103_000 } },
    };
    try testing.expectError(error.NoReturn, solve(&aside, &.{signal}, &.{ground}, &.{1e6}, &out, &refusal));
    try testing.expectEqual(signal, refusal.net);
    try testing.expect(refusal.metres >= 100e-6 and refusal.metres < 110e-6);
    try testing.expectEqual(0, out.z.items.len);

    const boxes = stripOverPlane(5, 1, 2);
    try testing.expectError(error.ReturnIsSignal, solve(&boxes, &.{ signal, ground }, &.{ground}, &.{1e6}, &out, &refusal));
    try testing.expectEqual(ground, refusal.net);
    try testing.expectError(error.NoReturn, solve(&boxes, &.{signal}, &.{}, &.{1e6}, &out, &refusal));
    try testing.expect(std.math.isInf(refusal.metres));
    // The same plane under the strip is a loop.
    try solve(&boxes, &.{signal}, &.{ground}, &.{1e6}, &out, &refusal);
    try testing.expect(out.at(0, 0, 0).im > 0.0);
}

test "a differential pair over a plane is reciprocal and passive at every frequency" {
    // Oracle: laws (reciprocity, `Z = Zᵀ`; passivity, `Re Z` positive
    // semi-definite), checked by `sparams.checkInto` at every frequency.
    // Two strips 5 x 1 um at 2 um pitch over one plane share its return
    // current, so their loops couple; the stored magnetic energy is
    // positive for every pair of port currents, so `Im Z` is positive
    // definite: `Im Z12² < Im Z11 · Im Z22`. (The coupling's sign is not a
    // law here: at low frequency each loop's return spreads under the
    // other strip, and the coupling can read negative.)
    const boxes = [_]Box{
        .{ .layer = 2, .net = 0, .r = .{ 0, 0, 5_000, 1_000 } },
        .{ .layer = 2, .net = 1, .r = .{ 0, 2_000, 5_000, 3_000 } },
        .{ .layer = 0, .net = 2, .r = .{ 0, -1_000, 5_000, 4_000 } },
    };
    const freqs = [_]f64{ 1e6, 1e8, 1e9, 1e10 };
    var out: henry.PortMatrix = .empty;
    defer out.deinit(gpa);
    var refusal: henry.Refusal = .{};
    try solve(&boxes, &.{ 0, 1 }, &.{2}, &freqs, &out, &refusal);
    var worst: henry.sparams.Worst = .{};
    try henry.sparams.checkInto(gpa, out.z.items, 2, &worst);
    for (0..freqs.len) |f| {
        const z12 = out.at(f, 0, 1);
        try testing.expect(z12.im * z12.im < out.at(f, 0, 0).im * out.at(f, 1, 1).im);
    }
}

test "a loop's inductance falls and its resistance rises with frequency" {
    // Oracle: law (skin and proximity effect: as the frequency rises the
    // current crowds to the strip's underside and the plane's band under
    // the strip, which shrinks the loop's area and the conductors'
    // effective section). A 5 x 1 um strip over a plane 5 um wide; L
    // strictly falls and R strictly rises from 1 MHz to 50 GHz, and the
    // 1 MHz R is above the strip's own 0.5 ohm (the plane adds its share).
    const freqs = [_]f64{ 1e6, 1e9, 5e9, 1e10, 5e10 };
    var out: henry.PortMatrix = .empty;
    defer out.deinit(gpa);
    var refusal: henry.Refusal = .{};
    const boxes = stripOverPlane(5, 1, 2);
    try solve(&boxes, &.{signal}, &.{ground}, &freqs, &out, &refusal);
    try testing.expect(out.sub_filaments > out.filaments);
    var last = loopLR(&out, 0, 0);
    try testing.expect(last[1] > 0.5);
    for (1..freqs.len) |f| {
        const lr = loopLR(&out, f, 0);
        try testing.expect(lr[0] < last[0]);
        try testing.expect(lr[1] > last[1]);
        last = lr;
    }
}

test "a bar cut for skin effect keeps its DC resistance and inductance" {
    // Oracle: closed form (the DC limit). Cut for 100 GHz into 7 x 7
    // pieces, the 20 x 2 x 2 um bar at 1 kHz carries uniform current, so
    // R is the sheet's `0.005 · 10` ohm to 1e-9 and L the exact
    // uniform-current self term of the whole bar to 1e-6.
    var out: henry.PortMatrix = .empty;
    defer out.deinit(gpa);
    var refusal: henry.Refusal = .{};
    const r = thickRows();
    try solveOn(&thick_bar, &r, henry.skin.default_face_fraction, &.{0}, null, &.{ 1e3, 1e11 }, &out, &refusal);
    try testing.expectEqual(49, out.sub_filaments);
    const lr = loopLR(&out, 0, 0);
    const want_l = filament.selfInductanceExact(20e-6, 2e-6, 2e-6);
    try testing.expect(@abs(lr[0] - want_l) / want_l < 1e-6);
    try testing.expect(@abs(lr[1] - 0.05) / 0.05 < 1e-9);
}

test "a bar's resistance grows as the root of frequency once the skin is thin" {
    // Oracle: closed form (the high-frequency limit). Where the skin depth
    // δ is well under the section, the current fills a shell δ deep, `R =
    // l / (σ·δ·(P − 4δ))`, P the perimeter and the corner squares counted
    // once, whose log-log slope is `1/2 − 2δ/(P − 4δ)`: 0.448 between 50
    // and 100 GHz on the 2 um square bar (δ = 0.23 to 0.16 um). The
    // solve's secant slope there is held within 0.02 of the shell's and
    // below 1/2; the shell omits the current's crowding at the corners,
    // which is the rest.
    const freqs = [_]f64{ 1e3, 1e10, 5e10, 1e11 };
    var out: henry.PortMatrix = .empty;
    defer out.deinit(gpa);
    var refusal: henry.Refusal = .{};
    const r = thickRows();
    try solveOn(&thick_bar, &r, henry.skin.default_face_fraction, &.{0}, null, &freqs, &out, &refusal);
    var shell: [2]f64 = undefined;
    for (&shell, freqs[2..]) |*s, f| {
        const delta = henry.skin.skinDepth(f, sigma_thick);
        s.* = 20e-6 / (sigma_thick * delta * (8e-6 - 4.0 * delta));
    }
    const want = @log(shell[1] / shell[0]) / @log(2.0);
    const got = @log(loopLR(&out, 3, 0)[1] / loopLR(&out, 2, 0)[1]) / @log(2.0);
    try testing.expect(@abs(got - want) < 0.02 and got < 0.5);
}

test "refining the skin cut moves R up and L down, each step smaller" {
    // Oracle: law (refinement converges monotonically). Halving the skin
    // rule's face fraction (0.5, 0.25, 0.125 of δ at 100 GHz) resolves the
    // crowding better: at 10 and 100 GHz the bar's R rises and its L falls
    // at each step, and the second step is smaller than the first, as a
    // sequence converging toward its limit does.
    const freqs = [_]f64{ 1e10, 1e11 };
    var got: [3][2][2]f64 = undefined;
    const r = thickRows();
    for ([_]f64{ 0.5, 0.25, 0.125 }, &got) |face, *g| {
        var out: henry.PortMatrix = .empty;
        defer out.deinit(gpa);
        var refusal: henry.Refusal = .{};
        try solveOn(&thick_bar, &r, face, &.{0}, null, &freqs, &out, &refusal);
        g.* = .{ loopLR(&out, 0, 0), loopLR(&out, 1, 0) };
    }
    for (0..2) |f| {
        const l = [3]f64{ got[0][f][0], got[1][f][0], got[2][f][0] };
        const rr = [3]f64{ got[0][f][1], got[1][f][1], got[2][f][1] };
        try testing.expect(l[1] < l[0] and l[2] < l[1] and l[1] - l[2] < l[0] - l[1]);
        try testing.expect(rr[1] > rr[0] and rr[2] > rr[1] and rr[2] - rr[1] < rr[1] - rr[0]);
    }
}
