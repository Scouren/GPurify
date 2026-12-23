//! gf180mcu's `fringe_cap` rows against FastCap 2.0: one wire of each metal
//! alone over the grounded substrate, on the shipped deck's own heights,
//! thicknesses and k, under the passivation the foundry's table 4 states.
//! Built only with `-Dcomparison-tests=true`; a missing `fastcap` fails.
//!
//! `fringe_cap` is one side of a lone wire: per µm of length the wire holds
//! `C' = ε₀ k w / h + 2 · fringe`. FastCap has no ground plane, so the wire is
//! imaged in it, and no infinite wire, so `C'` is the difference between a
//! wire 160 µm long and one of 80, where the ends cancel. The two faces of
//! the nitride over the top metal's oxide are dielectric panels
//! (../extract/run_fastcap.zig, `solveCoated`), 30 µm past the wire on every
//! side and finest over it.
//!
//! FastCap's own error: six panels to a side of the cross-section instead of
//! three, order 6 instead of 4, and faces that reach 40 µm move MetalTop's
//! value by 0.3 %, 0.1 % and 0.05 %; a two-dimensional solution of the
//! same section, with charges on the faces, gives 25.762 aF/µm.

const std = @import("std");
const Allocator = std.mem.Allocator;
const testing = std.testing;
const geom = @import("geom");
const ingest = @import("ingest");
const gpurify = @import("gpurify");
const fastcap_run = @import("../extract/run_fastcap.zig");
const gpa = testing.allocator;

/// A flat face at `z`, µm, and the relative permittivity from it upward.
const Face = struct { z: f64, above: f64 };

/// ε₀ in aF/µm (CODATA 2018).
const epsilon0_af_per_um = 8.854_187_812_8;

/// Table 4 of the foundry's inter_specs, typical column: the 9 kA oxide,
/// 2.0025 µm from the foot of the 1.0025 µm top metal at 7.28 µm, then 0.3 µm
/// of nitride (k 7), then air; both faces flat, as its section 3.22 draws them.
const passivation = [_]Face{
    .{ .z = 9.2825, .above = 7 },
    .{ .z = 9.5825, .above = 1 },
};

/// How far the faces reach past the wire, µm, and their panels: `face_cols`
/// across, rows of `face_row` µm along it.
const face_reach = 30.0;
const face_cols = 24;
const face_row = 4.0;

/// A wire's cross-section over the substrate, µm.
const Wire = struct { w: f64, t: f64, h: f64 };

/// One metal: its layer, the least width the design manual allows it (Mn.1,
/// MT.1), which the foundry's own table 3 simulates, and how far its row may
/// lie from FastCap. MetalTop and Metal5 hold the field's value, to FastCap's
/// error; the others hold Magic's, up to 1.6 % from it.
const Metal = struct { layer: []const u8, w: f64, bound: f64 };

// ---- private ----

/// `n + 1` places from `lo` to `hi`, closer together at both ends.
fn graded(lo: f64, hi: f64, n: usize, i: usize) f64 {
    const turn = std.math.pi * @as(f64, @floatFromInt(i)) / @as(f64, @floatFromInt(n));
    return lo + (hi - lo) * (1 - @cos(turn)) / 2;
}

/// The passivation's faces over dielectric `k`, each with its image, in the
/// panels `xs` by `ys`.
fn faces(a: Allocator, k: f64, xs: []const f64, ys: []const f64) ![]fastcap_run.Interface {
    var out: std.ArrayList(fastcap_run.Interface) = .empty;
    var below = k;
    for (passivation) |face| {
        for ([_]f64{ 1, -1 }) |mirror| {
            const z = mirror * face.z;
            var flat: fastcap_run.Interface = try .init(a, face.above, below, .{ 0, 0, mirror * (face.z + 1) });
            for (xs[0 .. xs.len - 1], xs[1..]) |x0, x1| for (ys[0 .. ys.len - 1], ys[1..]) |y0, y1| {
                try flat.quad(.{ .{ x0, y0, z }, .{ x1, y0, z }, .{ x1, y1, z }, .{ x0, y1, z } });
            };
            try out.append(a, flat);
        }
        below = face.above;
    }
    return out.items;
}

/// The capacitance to ground, aF, of `length` µm of `wire` in dielectric `k`
/// under the passivation.
fn solve(a: Allocator, dir: std.Io.Dir, wire: Wire, length: f64, k: f64) !f64 {
    const n = 3;
    var in: fastcap_run.Input = try .init(a, 1, true);
    const rows: usize = @intFromFloat(length / 2);
    for (0..n) |i| {
        const x = [2]f64{ graded(0, wire.w, n, i), graded(0, wire.w, n, i + 1) };
        const z = [2]f64{ graded(wire.h, wire.h + wire.t, n, i), graded(wire.h, wire.h + wire.t, n, i + 1) };
        for (0..rows) |j| {
            const y = [2]f64{ 2 * @as(f64, @floatFromInt(j)), 2 * @as(f64, @floatFromInt(j + 1)) };
            for ([_]f64{ wire.h, wire.h + wire.t }) |at| try in.quad(0, .{ .{ x[0], y[0], at }, .{ x[1], y[0], at }, .{ x[1], y[1], at }, .{ x[0], y[1], at } });
            for ([_]f64{ 0, wire.w }) |at| try in.quad(0, .{ .{ at, y[0], z[0] }, .{ at, y[1], z[0] }, .{ at, y[1], z[1] }, .{ at, y[0], z[1] } });
        }
        for ([_]f64{ 0, length }) |y| for (0..n) |m| {
            const at = [2]f64{ graded(wire.h, wire.h + wire.t, n, m), graded(wire.h, wire.h + wire.t, n, m + 1) };
            try in.quad(0, .{ .{ x[0], y, at[0] }, .{ x[1], y, at[0] }, .{ x[1], y, at[1] }, .{ x[0], y, at[1] } });
        };
    }
    var xs: [face_cols + 1]f64 = undefined;
    for (&xs, 0..) |*x, i| x.* = wire.w / 2 + face_reach * std.math.sinh(4 * (2 * @as(f64, @floatFromInt(i)) / face_cols - 1)) / std.math.sinh(@as(f64, 4));
    const ys = try a.alloc(f64, 1 + @as(usize, @intFromFloat((length + 2 * face_reach) / face_row)));
    for (ys, 0..) |*y, i| y.* = face_row * @as(f64, @floatFromInt(i)) - face_reach;
    return (try fastcap_run.solveLayered(a, dir, "wire", &in, try faces(a, k, &xs, ys), k, 4))[0] * 1e3;
}

// ---- tests ----

test "fastcap: gf180mcu's fringe rows are a lone narrowest wire's" {
    // Oracle: FastCap 2.0 on the wire alone (module doc), and a plate's
    // ε₀ k / h, from which Magic's area rows lie up to 1.8 %.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var strings: geom.StrTable = .empty;
    var diag: ingest.deck.Diag = .{};
    const deck = try ingest.deck.parseDeck(a, a, gpurify.pdks.gf180mcu, try .init(1000), &strings, &diag);
    const s = &deck.stack;
    var wrong: u32 = 0;
    for ([_]Metal{
        .{ .layer = "metal1_con", .w = 0.23, .bound = 0.01 },
        .{ .layer = "metal2_con", .w = 0.28, .bound = 0.01 },
        .{ .layer = "metal3_con", .w = 0.28, .bound = 0.01 },
        .{ .layer = "metal4", .w = 0.28, .bound = 0.02 },
        .{ .layer = "metal5", .w = 0.28, .bound = 0.005 },
        .{ .layer = "metaltop_con", .w = 0.44, .bound = 0.005 },
    }) |metal| {
        const at = @backingInt(deck.layers.id(&strings, metal.layer).?);
        const wire: Wire = .{ .w = metal.w, .t = s.thickness_nm[at] / 1e3, .h = s.height_nm[at] / 1e3 };
        const k = s.dielectric_k[at];
        const plate = epsilon0_af_per_um * k / wire.h;
        const per_um = (try solve(a, tmp.dir, wire, 160, k) - try solve(a, tmp.dir, wire, 80, k)) / 80;
        const field = (per_um - plate * wire.w) / 2;
        const fringe = s.fringe_cap_af_um[at];
        const area = s.area_cap_af_um2[at];
        if (@abs(fringe - field) > metal.bound * field or @abs(area - plate) > 0.02 * plate) {
            wrong += 1;
            std.debug.print("{s}: fringe {d:.3} aF/um, FastCap {d:.3}; area {d:.4} aF/um2, a plate {d:.4}\n", .{ metal.layer, fringe, field, area, plate });
        }
    }
    try testing.expectEqual(0, wrong);
}
