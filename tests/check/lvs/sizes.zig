//! LVS among look-alikes: many copies of one circuit on two shared supplies,
//! their signals wired to nothing else, so that only device sizes tell one
//! copy from the next. A copy is a two-input NAND and an inverter; each
//! transistor's width is one of three, so most copies share a size with many
//! others and the ones that decide stand several devices apart. The answer is
//! known by construction: the reference is the layout's list in another order,
//! and in the last test with one transistor more.

const std = @import("std");
const testing = std.testing;
const check = @import("check");
const lvs = check.lvs;
const Graph = lvs.Graph;
const LvsControls = @import("ingest").deck.LvsControls;
const Rng = @import("testgen").Rng;
const common = @import("common.zig");
const nch = common.nch;
const pch = common.pch;
const gpa = testing.allocator;

const copies = 64;

/// The six widths of a copy: the NAND's two n and two p, the inverter's.
const Widths = [6]f64;

/// How a side writes what it holds.
const Form = struct {
    /// Every p transistor of the NAND as two fingers of half its width.
    fingers: bool = false,
    /// The NAND's stack upside down.
    stack_down: bool = false,
    /// Sources and drains exchanged, a copy's devices last to first.
    reversed: bool = false,
    /// A device left out, by the row it would have in a plain list.
    without: ?usize = null,
};

// ---- private ----

fn widths(rng: *Rng) [copies]Widths {
    const n = [_]f64{ 0.42e-6, 0.65e-6, 1.0e-6 };
    const p = [_]f64{ 0.64e-6, 1.0e-6, 1.65e-6 };
    var out: [copies]Widths = undefined;
    for (&out) |*w| for (w, 0..) |*x, i| {
        const from = if (i == 0 or i == 1 or i == 4) &n else &p;
        x.* = from[@intCast(rng.below(3))];
    };
    return out;
}

/// The copies in `order`; copy `c`'s transistor `k` is device
/// `at * per + k` for `order[at] == c`, `per` the devices a copy has.
fn circuit(copy: *const [copies]Widths, order: *const [copies]u32, form: Form) !Graph {
    const vss = 0;
    const vdd = 1;
    var b = common.GraphBuilder.init(2 + 5 * copies);
    defer b.deinit();
    for (order, 0..) |c, at| {
        const x = 2 + 5 * c;
        const y, const k, const o, const q = .{ x + 1, x + 2, x + 3, x + 4 };
        const top, const bottom = if (form.stack_down) .{ y, x } else .{ x, y };
        const devices = [6]struct { common.T, common.T, common.T }{
            .{ .{ .gate, top }, .{ .source, k }, .{ .drain, o } },
            .{ .{ .gate, bottom }, .{ .source, vss }, .{ .drain, k } },
            .{ .{ .gate, x }, .{ .source, vdd }, .{ .drain, o } },
            .{ .{ .gate, y }, .{ .source, vdd }, .{ .drain, o } },
            .{ .{ .gate, o }, .{ .source, vss }, .{ .drain, q } },
            .{ .{ .gate, o }, .{ .source, vdd }, .{ .drain, q } },
        };
        for (0..6) |i| {
            const d = if (form.reversed) 5 - i else i;
            if (form.without == 6 * at + d) continue;
            // The transistor on each input keeps its own width.
            const w = copy[c][if (form.stack_down and d < 2) 1 - d else d];
            var t = [3]common.T{ devices[d][0], devices[d][1], devices[d][2] };
            if (form.reversed) std.mem.swap(u32, &t[1][1], &t[2][1]);
            const split = form.fingers and (d == 2 or d == 3);
            for (0..@as(usize, if (split) 2 else 1)) |_| {
                _ = try b.deviceWithParams(.mos, if (d < 2 or d == 4) nch else pch, &t, &.{ .{ common.width, if (split) w / 2 else w }, .{ common.length, 0.15e-6 } });
            }
        }
    }
    return b.finish();
}

fn inOrder() [copies]u32 {
    var out: [copies]u32 = undefined;
    for (&out, 0..) |*x, i| x.* = @intCast(i);
    return out;
}

fn shuffled(rng: *Rng) [copies]u32 {
    var out = inOrder();
    rng.shuffle(u32, &out);
    return out;
}

fn options(tolerance: f64) lvs.CompareOptions {
    var o = common.decisive();
    o.param_tolerance = tolerance;
    o.params.width = common.width;
    o.params.length = common.length;
    return o;
}

/// The size mismatches of two circuits that differ in sizes alone; any other
/// finding, or more than `most`, fails.
fn sizesOnly(r: *const common.Result, most: usize) ![]const lvs.Discrepancy {
    const found = try common.discrepancies(r);
    for (found) |d| if (d != .parameter_mismatch) {
        std.debug.print("{any}\n", .{d});
        return error.TestNotASize;
    };
    if (found.len > most) {
        std.debug.print("{d} size mismatches, not {d}\n", .{ found.len, most });
        return error.TestTooMany;
    }
    return found;
}

// ---- tests ----

test "copies told apart only by sizes match, however each side writes them" {
    // Oracle: construct-from-answer: the reference is the layout's copies in
    // another order, with ends exchanged, and in turn the layout's fingers
    // and, where gates are recognised, the stack upside down.
    for (0..12) |seed| {
        errdefer std.debug.print("seed {d}\n", .{seed});
        var rng: Rng = .init(seed);
        const copy = widths(&rng);
        const order = inOrder();
        const other = shuffled(&rng);
        const gates = seed % 3 == 2;
        const controls: LvsControls = .{ .recognize_gates = gates };
        var a = try circuit(&copy, &order, .{ .fingers = seed % 3 == 1 });
        defer a.deinit(gpa);
        var b = try circuit(&copy, &other, .{ .reversed = true, .stack_down = gates });
        defer b.deinit(gpa);
        var r = try common.compareWith(&a, &b, options(1e-6), &controls);
        defer r.deinit(gpa);
        try common.expectMatch(&r);
    }
}

test "one wrong size among look-alikes is one size mismatch, on its own device" {
    // Oracle: construct-from-answer: one reference width is changed, first
    // to a value nothing else has, which names the device, then to one of
    // the other two in use, where a copy may stand in for another but one
    // pair alone still disagrees.
    for (0..24) |seed| {
        errdefer std.debug.print("seed {d}\n", .{seed});
        var rng: Rng = .init(seed);
        const copy = widths(&rng);
        const order = inOrder();
        const other = shuffled(&rng);
        const at: u32 = @intCast(rng.below(copies));
        const k: u32 = @intCast(seed % 6);
        var a = try circuit(&copy, &order, .{});
        defer a.deinit(gpa);
        for ([_]bool{ true, false }) |new| {
            var wrong = copy;
            const now = &wrong[other[at]][k];
            const was = now.*;
            now.* = if (new) 40e-6 else for (0..copies) |c| {
                if (copy[c][k] != was) break copy[c][k];
            } else unreachable;
            var b = try circuit(&wrong, &other, .{});
            defer b.deinit(gpa);
            var r = try common.compare(&a, &b, options(1e-6));
            defer r.deinit(gpa);
            const found = try sizesOnly(&r, 1);
            if (!new) continue;
            const pm = found[0].parameter_mismatch;
            try testing.expectEqualSlices(u32, &.{at * 6 + k}, r.referenceRowsOf(pm.ref_device));
            try testing.expectEqual(k, r.layoutRowsOf(pm.layout_device)[0] % 6);
            try testing.expectEqual(was, pm.layout_value);
            try testing.expectEqual(40e-6, pm.ref_value);
        }
    }
}

test "one wrong size among copies of two sizes leaves every other copy paired" {
    // Oracle: construct-from-answer. The copies differ in the inverter's p
    // width alone, one half of each, and the reference lists the halves the
    // other way round, so the first partners a search tries for a copy are
    // all of the other size. One reference copy has the wrong one of the two
    // widths: the layout holds one too many of the first, and that one alone
    // is left for it.
    var copy: [copies]Widths = undefined;
    var other: [copies]u32 = undefined;
    for (&copy, &other, 0..) |*w, *o, i| {
        w.* = .{ 0.42e-6, 0.42e-6, 0.64e-6, 0.64e-6, 0.42e-6, if (i < copies / 2) 0.64e-6 else 1.65e-6 };
        o.* = @intCast(copies - 1 - i);
    }
    var wrong = copy;
    wrong[3][5] = 1.65e-6;
    const order = inOrder();
    var a = try circuit(&copy, &order, .{});
    defer a.deinit(gpa);
    var b = try circuit(&wrong, &other, .{});
    defer b.deinit(gpa);
    var r = try common.compare(&a, &b, options(1e-6));
    defer r.deinit(gpa);
    const pm = (try sizesOnly(&r, 1))[0].parameter_mismatch;
    try testing.expectEqual(0.64e-6, pm.layout_value);
    try testing.expectEqual(1.65e-6, pm.ref_value);
}

test "two sizes exchanged between look-alikes are two size mismatches" {
    // Oracle: construct-from-answer. The copies' widths are multisets, so an
    // exchange that is no relabelling takes two disagreeing pairs at least,
    // and pairing the copies as drawn takes two.
    for (0..24) |seed| {
        errdefer std.debug.print("seed {d}\n", .{seed});
        var rng: Rng = .init(seed);
        const copy = widths(&rng);
        const order = inOrder();
        const other = shuffled(&rng);
        const k = seed % 6;
        const i: usize = @intCast(rng.below(copies));
        const j = for (0..copies) |c| {
            var differ: usize = 0;
            for (copy[i], copy[c], 0..) |x, y, n| differ += @intFromBool(n != k and x != y);
            if (copy[c][k] != copy[i][k] and differ > 0) break c;
        } else unreachable;
        var wrong = copy;
        std.mem.swap(f64, &wrong[i][k], &wrong[j][k]);
        var a = try circuit(&copy, &order, .{});
        defer a.deinit(gpa);
        var b = try circuit(&wrong, &other, .{});
        defer b.deinit(gpa);
        var r = try common.compare(&a, &b, options(1e-6));
        defer r.deinit(gpa);
        try testing.expectEqual(2, (try sizesOnly(&r, 2)).len);
    }
}

test "sizes within the tolerance stay together wherever a value falls" {
    // Oracle: construct-from-answer: every layout width is off by up to
    // 0.9 % either way under a tolerance of 2 %, so each pair agrees while
    // equal reference widths have layout widths on both sides of any line
    // drawn between them. Then three widths in steps of 1.5 %, where the
    // ends of the run disagree and only one of the two pairings agrees.
    for (0..12) |seed| {
        errdefer std.debug.print("seed {d}\n", .{seed});
        var rng: Rng = .init(seed);
        const copy = widths(&rng);
        var drawn = copy;
        for (&drawn) |*w| for (w) |*x| {
            x.* *= 1.0 + 0.009 * (@as(f64, @floatFromInt(rng.below(2001))) / 1000.0 - 1.0);
        };
        const order = inOrder();
        const other = shuffled(&rng);
        var a = try circuit(&drawn, &order, .{});
        defer a.deinit(gpa);
        var b = try circuit(&copy, &other, .{});
        defer b.deinit(gpa);
        var r = try common.compare(&a, &b, options(0.02));
        defer r.deinit(gpa);
        try common.expectMatch(&r);
    }
    const twins = struct {
        fn f(w: [2]f64) !Graph {
            var b = common.GraphBuilder.init(2);
            defer b.deinit();
            for (w) |x| _ = try b.deviceWithParams(.mos, nch, &.{ .{ .gate, 0 }, .{ .source, 0 }, .{ .drain, 1 } }, &.{.{ common.width, x }});
            return b.finish();
        }
    }.f;
    var a = try twins(.{ 1.015e-6, 1.030e-6 });
    defer a.deinit(gpa);
    var b = try twins(.{ 1.000e-6, 1.015e-6 });
    defer b.deinit(gpa);
    var o = common.decisive();
    o.param_tolerance = 0.02;
    var r = try common.compare(&a, &b, o);
    defer r.deinit(gpa);
    try common.expectMatch(&r);
}

test "sizes joined by a run of others part no pair that agrees" {
    // Oracle: construct-from-answer: reference copy `i` is layout copy `i`,
    // its first width within 0.4 % under a tolerance of 1 %, the other two
    // equal, so the circuits match. The first widths make one run in steps
    // of 0.9 % and 0.4 %. A line through it, 1 % above the lowest, leaves
    // three copies of each side below, and of each other width as many on
    // both sides, but not of the two together: of (2, 5) and (3, 6) the
    // layout's, of (2, 6) and (3, 5) the reference's. In turn each
    // transistor of a copy has each width.
    const Copy = struct { [2]f64, f64, f64 };
    const drawn = [_]Copy{
        .{ .{ 1.000e-6, 1.000e-6 }, 4e-6, 7e-6 },
        .{ .{ 1.009e-6, 1.013e-6 }, 2e-6, 5e-6 },
        .{ .{ 1.009e-6, 1.013e-6 }, 3e-6, 6e-6 },
        .{ .{ 1.013e-6, 1.009e-6 }, 2e-6, 6e-6 },
        .{ .{ 1.013e-6, 1.009e-6 }, 3e-6, 5e-6 },
    };
    const chains = struct {
        fn f(side: usize, turn: [3]u2) !Graph {
            var b = common.GraphBuilder.init(1 + 4 * drawn.len);
            defer b.deinit();
            for (drawn, 0..) |c, i| for (turn, 0..) |which, k| {
                const w = [3]f64{ c[0][side], c[1], c[2] };
                const from: u32 = @intCast(1 + 4 * i + k);
                _ = try b.deviceWithParams(.mos, nch, &.{ .{ .gate, from }, .{ .source, 0 }, .{ .drain, from + 1 } }, &.{.{ common.width, w[which] }});
            };
            return b.finish();
        }
    }.f;
    for ([_][3]u2{ .{ 0, 1, 2 }, .{ 0, 2, 1 }, .{ 1, 0, 2 }, .{ 2, 0, 1 }, .{ 1, 2, 0 }, .{ 2, 1, 0 } }) |turn| {
        errdefer std.debug.print("{any}\n", .{turn});
        var a = try chains(0, turn);
        defer a.deinit(gpa);
        var b = try chains(1, turn);
        defer b.deinit(gpa);
        var r = try common.compare(&a, &b, options(0.01));
        defer r.deinit(gpa);
        try common.expectMatch(&r);
    }
}

test "a transistor missing from one of many look-alikes is one row" {
    // Oracle: construct-from-answer: the layout is the reference without one
    // transistor, so that one alone has no partner. The copies are told
    // apart by their sizes; then, all of one size, by the names of their
    // nets; then by nothing, as the only names are wrong: in the layout each
    // copy's input has the name of the next one's output and the other way
    // round, which look nothing alike.
    for (0..12) |seed| for (std.enums.values(enum { sizes, names, wrong_names })) |by| {
        errdefer std.debug.print("seed {d} by {t}\n", .{ seed, by });
        var rng: Rng = .init(seed);
        const copy = if (by == .sizes) widths(&rng) else @as([copies]Widths, @splat(.{ 0.42e-6, 0.42e-6, 0.64e-6, 0.64e-6, 0.42e-6, 0.64e-6 }));
        const order = inOrder();
        const other = shuffled(&rng);
        const without = 6 * rng.below(copies) + seed % 6;
        var a = try circuit(&copy, &order, .{ .without = without });
        defer a.deinit(gpa);
        var b = try circuit(&copy, &other, .{});
        defer b.deinit(gpa);
        if (by == .names) for (a.net_name.items, b.net_name.items, 0..) |*x, *y, n| {
            x.* = common.id(@intCast(1000 + n));
            y.* = x.*;
        };
        if (by == .wrong_names) for (0..copies) |c| {
            const in, const out = .{ 2 + 5 * c, 2 + 5 * ((c + 1) % copies) + 4 };
            b.net_name.items[in] = common.id(@intCast(1000 + in));
            b.net_name.items[out] = common.id(@intCast(1000 + out));
            a.net_name.items[in] = b.net_name.items[out];
            a.net_name.items[out] = b.net_name.items[in];
        };
        var r = try common.compare(&a, &b, options(1e-6));
        defer r.deinit(gpa);
        const found = try common.discrepancies(&r);
        errdefer for (found[0..@min(found.len, 8)]) |d| std.debug.print("  {any}\n", .{d});
        try testing.expectEqual(1, found.len);
        const missing = r.referenceRowsOf(found[0].unpaired_device.device)[0];
        try testing.expectEqual(.reference, found[0].unpaired_device.side);
        const at = 6 * other[missing / 6] + missing % 6;
        // Copies that are twins but for it may trade places.
        if (by == .names) try testing.expectEqual(without, at) else try testing.expectEqual(copy[without / 6][without % 6], copy[at / 6][at % 6]);
    };
}
