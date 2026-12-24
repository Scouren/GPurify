//! Another net's wire over a shipped deck's MiM capacitor, against FastCap
//! 2.0 (../extract/run_fastcap.zig) on the deck's own heights and
//! thicknesses in one dielectric over the grounded silicon: sky130_mim.zig's
//! two drawings, and the same shapes in IHP's metals with W on TopMetal2.
//! Panels of 500 nm; at 1000 nm no value moves by more than 3 %, and the
//! multipole order moves none by 0.3 %. Built only with
//! `-Dcomparison-tests=true`; a missing `fastcap` fails.
//!
//! IHP's deck gives its `MIM` plate no height (`pex mim sheet unstated`),
//! since no source states one, so W couples past the plate to Metal5. The row holds that
//! error at the size the reference states (docs, "Inside a capacitor
//! device"). Without the MIM the same wire is 24 % under FastCap in total:
//! the closed forms' own error 2.8 um over a wide metal.
//!
//! Contents: `Case`, `cases`, `span`; the test.

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const gpurify = @import("gpurify");
const run_fastcap = @import("../extract/run_fastcap.zig");
const harness = @import("harness.zig");
const mim = @import("sky130_mim.zig");
const gpa = testing.allocator;

/// A capacitor of `deck` under a wire on `wire`; its plate's foot and top,
/// nm, where the deck has no row for it; and our values less FastCap's, in
/// total, to BOT and to TOP, each a fraction of FastCap's and within
/// `tolerance` of it.
const Case = struct {
    deck: []const u8,
    plate: mim.Plate,
    wire: []const u8,
    span: ?[2]f64 = null,
    off: [3]f64 = @splat(0),
    tolerance: [3]f64 = .{ 0.1, 0.2, 0.2 },
};

/// IHP's plate is 150 nm of metal on 40 nm of dielectric over Metal5's top,
/// 1.5 fF/um^2 in nitride; twice the gap moves W's values by under 1 %.
const cases = [_]Case{
    .{ .deck = gpurify.pdks.sky130, .plate = mim.plates[0], .wire = mim.over[0].wire },
    .{ .deck = gpurify.pdks.sky130, .plate = mim.plates[0], .wire = mim.over[1].wire },
    .{
        .deck = gpurify.pdks.ihp_sg13g2,
        .plate = .{ .model = "cap_cmim", .bottom = "metal5", .plate = "mim", .cut = "topvia1", .top = "topmetal1", .cut_nm = 420 },
        .wire = "topmetal2",
        .span = .{ 5620, 5770 },
        .off = .{ -0.249, 0.268, -0.702 },
        .tolerance = @splat(0.02),
    },
};

/// The panels' side, nm.
const panel = 500;

// ---- private ----

/// Layer `name`'s foot and top on the run's stack, nm.
fn span(r: *const gpurify.Run, name: []const u8) ![2]f64 {
    const deck = &r.loaded.deck.deck;
    const layer = @backingInt(deck.layers.id(&r.loaded.strings, name) orelse return error.TestNoLayer);
    const foot = deck.stack.height_nm[layer];
    return .{ foot, foot + deck.stack.thickness_nm[layer] };
}

// ---- tests ----

test "fastcap: another net's wire over a shipped deck's MiM" {
    // Oracle: FastCap 2.0 (the module doc). sky130's recorded values, which
    // sky130_mim.zig reads, are this run's within 1 %.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    for (cases, 0..) |c, i| {
        errdefer std.debug.print("{s} under {s}\n", .{ c.plate.plate, c.wire });
        var f: harness.Fixture = .init("fastcap/mim", &.{"PEX-003"}, c.deck, .{ .pex = true });
        f.layout = try mim.drawn(a, c.plate, c.wire);
        const r = try harness.run(a, &f);
        try testing.expectEqual(1, r.extracted.devices.len());
        var in: run_fastcap.Input = try .init(a, mim.names.len, true);
        for (mim.boxes) |b| {
            const z = switch (b[1]) {
                .bottom => try span(&r, c.plate.bottom),
                .plate => c.span orelse try span(&r, c.plate.plate),
                .top => try span(&r, c.plate.top),
                .wire => try span(&r, c.wire),
            };
            const q = b[2];
            try in.box(b[0], .{ @floatFromInt(q[0]), @floatFromInt(q[1]), z[0] }, .{ @floatFromInt(q[2]), @floatFromInt(q[3]), z[1] }, panel);
        }
        const m = try run_fastcap.solve(a, tmp.dir, try a.print("mim{d}.qui", .{i}), &in, 4.1, 3);
        const theirs = [3]f64{ m[2 * 3 + 2], -m[2 * 3 + 0], -m[2 * 3 + 1] };
        if (i < mim.over.len) for (theirs, mim.over[i].fastcap) |now, recorded| try testing.expectApproxEqRel(recorded, now, 0.01);
        for (mim.couplings(&r), theirs, c.off, c.tolerance) |ours, want, off, tolerance| {
            errdefer std.debug.print("ours {d:.4}, FastCap {d:.4} fF\n", .{ ours, want });
            try testing.expectApproxEqAbs(off, ours / want - 1.0, tolerance);
        }
    }
}
