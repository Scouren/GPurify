//! pdks/ihp_sg13g2.deck's fringe capacitances: each is the number the pinned
//! PDK's Magic extraction file states, and with the row's area_cap it gives
//! a lone wire's capacitance to the substrate within the error the deck
//! states, against FastCap 2.0 (../extract/run_fastcap.zig) on IHP's stack.
//! Built only with `-Dcomparison-tests=true`; a missing `fastcap` or
//! checkout fails.
//!
//! The wire stands on the deck's own height and thickness, alone, in oxide
//! of k 4.1 over the grounded silicon. Over it is the passivation of the
//! process specification (SG13G2_os_process_spec.pdf, figure 1.1.1 and
//! §2.16): 1500 nm of oxide over the foot of TopMetal2, 400 nm of nitride of
//! k 6.6, then air, both layers drawn over a TopMetal2 wire and 600 nm down
//! its sides. FastCap runs two lengths, L and 2 L, and the
//! difference over L is the capacitance per µm, the ends cancelled. It moves
//! by 0.3 % when the panels are halved. The field oxide's 3.95 is taken as
//! 4.1 (1 % at the most, on GatPoly and Metal1).
//!
//! Contents: the test.

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const testing = std.testing;
const geom = @import("geom");
const ingest = @import("ingest");
const gpurify = @import("gpurify");
const run_fastcap = @import("../extract/run_fastcap.zig");
const pins = @import("../foundry/pins.zig");
const gpa = testing.allocator;
const io = testing.io;

/// A deck layer, its name in Magic's file, its least width in µm, and the
/// error the deck's comment states at that width and at four times it.
const Wire = struct { layer: []const u8, magic: []const u8, width: f64, stated: [2]f64 };
const wires = [_]Wire{
    .{ .layer = "gatpoly_c", .magic = "allpoly", .width = 0.13, .stated = .{ 0.06, 0.06 } },
    .{ .layer = "metal1", .magic = "allm1", .width = 0.16, .stated = .{ 0.01, 0.08 } },
    .{ .layer = "metal2", .magic = "allm2", .width = 0.20, .stated = .{ 0.01, 0.10 } },
    .{ .layer = "metal3", .magic = "allm3", .width = 0.20, .stated = .{ 0.01, 0.10 } },
    .{ .layer = "metal4", .magic = "allm4", .width = 0.20, .stated = .{ 0.01, 0.10 } },
    .{ .layer = "metal5", .magic = "allm5", .width = 0.20, .stated = .{ 0.01, 0.10 } },
    .{ .layer = "topmetal1", .magic = "allm6", .width = 1.64, .stated = .{ 0.04, 0.04 } },
    .{ .layer = "topmetal2", .magic = "allm7", .width = 2.0, .stated = .{ 0.12, 0.04 } },
};

/// Permittivities: oxide, nitride, air.
const k_oxide = 4.1;
const k_nitride = 6.6;
const k_air = 1.0;
/// Heights, µm: TopMetal2's foot, the oxide and the nitride over it, and
/// what each coat measures beside a TopMetal2 wire.
const top_foot = 11.23;
const oxide_over = 1.5;
const nitride_over = 0.4;
const oxide_beside = 0.6;

/// Panels across a face, along the shorter wire, the coat's first panel and
/// how far it reaches past the wire, µm.
const across = 6;
const along = 24;
const coat_step = 0.5;
const coat_reach = 40.0;
/// Bound on a coat's cuts along one axis.
const max_cuts = 256;

// ---- private ----

/// `n` panels from `lo` to `hi`, narrow at both ends, where the charge is.
fn graded(a: Allocator, lo: f64, hi: f64, n: usize) ![]const f64 {
    assert(hi > lo and n >= 1);
    const out = try a.alloc(f64, n + 1);
    for (out, 0..) |*x, i| x.* = lo + (hi - lo) * (1 - @cos(std.math.pi * @as(f64, @floatFromInt(i)) / @as(f64, @floatFromInt(n)))) / 2;
    return out;
}

/// Cuts from `at` out to `at + coat_reach`, each panel half as long again as
/// the one before, the first `step`.
fn growing(a: Allocator, at: f64, step: f64) ![]const f64 {
    assert(step > 0);
    var out: std.ArrayList(f64) = .empty;
    try out.append(a, at);
    var next = step;
    while (at + coat_reach - out.items[out.items.len - 1] > 1.3 * next) : (next *= 1.5) {
        assert(out.items.len < max_cuts);
        try out.append(a, out.items[out.items.len - 1] + next);
    }
    try out.append(a, at + coat_reach);
    return out.items;
}

/// `cuts` and their mirror in 0, ascending, `middle` between them.
fn bothSides(a: Allocator, cuts: []const f64, middle: []const f64) ![]const f64 {
    var out: std.ArrayList(f64) = .empty;
    for (0..cuts.len) |i| try out.append(a, -cuts[cuts.len - 1 - i]);
    if (middle.len > 2) try out.appendSlice(a, middle[1 .. middle.len - 1]);
    for (cuts) |c| if (c > out.items[out.items.len - 1]) try out.append(a, c);
    return out.items;
}

/// A wire `w` wide and `length` long from `foot` up `t`, imaged: every face
/// cut by `across` and, along y, `rows`.
fn wireInput(a: Allocator, w: f64, foot: f64, t: f64, length: f64, rows: usize) !run_fastcap.Input {
    var in: run_fastcap.Input = try .init(a, 1, true);
    const xs = try graded(a, -w / 2, w / 2, across);
    const zs = try graded(a, foot, foot + t, across);
    const step = length / @as(f64, @floatFromInt(rows));
    for (0..rows) |i| {
        const y0 = step * @as(f64, @floatFromInt(i)) - length / 2;
        for (xs[0..across], xs[1..]) |l, r| for ([_]f64{ foot, foot + t }) |z| try in.quad(0, .{ .{ l, y0, z }, .{ r, y0, z }, .{ r, y0 + step, z }, .{ l, y0 + step, z } });
        for (zs[0..across], zs[1..]) |lo, hi| for ([_]f64{ -w / 2, w / 2 }) |x| try in.quad(0, .{ .{ x, y0, lo }, .{ x, y0 + step, lo }, .{ x, y0 + step, hi }, .{ x, y0, hi } });
    }
    for ([_]f64{ -length / 2, length / 2 }) |y| for (xs[0..across], xs[1..]) |l, r| for (zs[0..across], zs[1..]) |lo, hi| {
        try in.quad(0, .{ .{ l, y, lo }, .{ r, y, lo }, .{ r, y, hi }, .{ l, y, hi } });
    };
    return in;
}

/// The two faces of the passivation, oxide to nitride and nitride to air,
/// over a wire whose top is at `top`: flat, or for TopMetal2 stepped over it.
fn passivation(a: Allocator, w: f64, foot: f64, top: f64, length: f64, step_y: f64) ![]run_fastcap.Interface {
    var out: std.ArrayList(run_fastcap.Interface) = .empty;
    const middle = try a.alloc(f64, along + 1);
    for (middle, 0..) |*y, i| y.* = length * (@as(f64, @floatFromInt(i)) / along - 0.5);
    const ys = try bothSides(a, try growing(a, length / 2, step_y), middle);
    const stepped = foot >= top_foot;
    for ([_]f64{ 0, nitride_over }, [_][2]f64{ .{ k_nitride, k_oxide }, .{ k_air, k_nitride } }) |more, k| {
        const low = top_foot + oxide_over + more;
        const high = top + oxide_over + more;
        const edge = w / 2 + oxide_beside + more;
        for ([_]f64{ 1, -1 }) |mirror| {
            var flat: run_fastcap.Interface = try .init(a, k[0], k[1], .{ 0, 0, mirror * 1e4 });
            const cuts = try growing(a, if (stepped) edge else 0, coat_step);
            for (ys[0 .. ys.len - 1], ys[1..]) |y0, y1| {
                for (cuts[0 .. cuts.len - 1], cuts[1..]) |l, r| for ([_]f64{ -1, 1 }) |side| try flat.quad(.{ .{ side * l, y0, mirror * low }, .{ side * r, y0, mirror * low }, .{ side * r, y1, mirror * low }, .{ side * l, y1, mirror * low } });
                if (!stepped) continue;
                const over = try graded(a, -edge, edge, across + 2);
                for (over[0 .. over.len - 1], over[1..]) |l, r| try flat.quad(.{ .{ l, y0, mirror * high }, .{ r, y0, mirror * high }, .{ r, y1, mirror * high }, .{ l, y1, mirror * high } });
            }
            try out.append(a, flat);
        }
        if (stepped) for ([_]f64{ 1, -1 }) |side| {
            var wall: run_fastcap.Interface = try .init(a, k[0], k[1], .{ side * 1e4, 0, 0 });
            const zs = try graded(a, low, high, across);
            for (ys[0 .. ys.len - 1], ys[1..]) |y0, y1| for (zs[0..across], zs[1..]) |lo, hi| for ([_]f64{ 1, -1 }) |m| {
                try wall.quad(.{ .{ side * edge, y0, m * lo }, .{ side * edge, y1, m * lo }, .{ side * edge, y1, m * hi }, .{ side * edge, y0, m * hi } });
            };
            try out.append(a, wall);
        };
    }
    return out.items;
}

/// FastCap's capacitance to the substrate of a lone wire, aF per µm.
fn loneWire(a: Allocator, dir: std.Io.Dir, w: f64, foot: f64, t: f64) !f64 {
    const length = 3 * (foot + t);
    var c: [2]f64 = undefined;
    for (&c, [_]usize{ 1, 2 }) |*slot, times| {
        const long = length * @as(f64, @floatFromInt(times));
        var in = try wireInput(a, w, foot, t, long, along * times);
        slot.* = (try run_fastcap.solveCoated(a, dir, "wire", &in, try passivation(a, w, foot, foot + t, long, 2 * length / along), k_oxide, 3))[0];
    }
    return (c[1] - c[0]) / length * 1e3;
}

/// The number Magic's nominal extraction style gives `keyword types`, aF
/// per µm or µm²: the lines after `variants ()` alone on its line.
fn magicNumber(text: []const u8, keyword: []const u8, types: []const u8) !f64 {
    var lines = std.mem.tokenizeScalar(u8, text, '\n');
    var nominal = false;
    while (lines.next()) |line| {
        var words = std.mem.tokenizeAny(u8, line, " \t");
        const word = words.next() orelse continue;
        if (std.mem.eql(u8, word, "variants")) {
            nominal = std.mem.eql(u8, words.next() orelse "", "()");
            continue;
        }
        if (!nominal or !std.mem.eql(u8, word, keyword) or !std.mem.eql(u8, words.next() orelse "", types)) continue;
        _ = words.next(); // the plane
        return std.fmt.parseFloat(f64, words.next() orelse return error.TestMagicFile);
    }
    return error.TestMagicFile;
}

// ---- tests ----

test "fastcap: ihp_sg13g2's fringe capacitances are Magic's and give a lone wire's capacitance" {
    // Oracle: the pinned PDK's ihp-sg13g2-extract.tech for the numbers, name
    // by name, and FastCap 2.0 on the process specification's stack for what
    // they mean, each held to the error the deck states (`wires`).
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const tech = try pins.need(a, try pins.checkout(a, "ihp_open_pdk"), "ihp-sg13g2/libs.tech/magic/ihp-sg13g2-extract.tech");
    const text = try std.Io.Dir.cwd().readFileAlloc(io, tech, a, .unlimited);
    var strings: geom.StrTable = .empty;
    var diag: ingest.deck.Diag = .{};
    const deck = try ingest.deck.parseDeck(a, a, gpurify.pdks.ihp_sg13g2, try .init(1000), &strings, &diag);
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    var wrong: usize = 0;
    for (wires) |wire| {
        const row = for (0..deck.layers.len()) |i| {
            if (std.mem.eql(u8, strings.resolve(deck.layers.name(@fromBackingInt(@intCast(i)))), wire.layer)) break i;
        } else return error.TestNoLayer;
        const area = deck.stack.area_cap_af_um2[row];
        const fringe = deck.stack.fringe_cap_af_um[row];
        try testing.expectEqual(try magicNumber(text, "defaultperimeter", wire.magic), fringe);
        for (wire.stated, [_]f64{ 1, 4 }) |stated, times| {
            const w = wire.width * times;
            const ours = area * w + 2 * fringe;
            const theirs = try loneWire(a, tmp.dir, w, deck.stack.height_nm[row] / 1e3, deck.stack.thickness_nm[row] / 1e3);
            const off = ours / theirs - 1;
            const bad = @abs(off) > stated;
            wrong += @intFromBool(bad);
            std.debug.print("{s} {d:.2} um: fastcap {d:.2} aF/um, ours {d:.2}, {d:.1} %, stated {d:.0} %{s}\n", .{ wire.layer, w, theirs, ours, off * 100, stated * 100, if (bad) " WRONG" else "" });
        }
    }
    try testing.expectEqual(0, wrong);
}
