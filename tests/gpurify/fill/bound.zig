//! `max_coupling` against PEX itself (report F22): the layout before and
//! after `gpurify fill` extracted by the run's own analytical extraction,
//! and what the critical net's total capacitance gained held to the bound
//! the `fill` line states. Each square is a net of its own there, so what
//! the clock gains is its coupling to all of them, as if each were grounded:
//! the most any treatment of the fill leaves it. Then a known error of the
//! extraction beside floating squares, held at its present value.

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const gpurify = @import("gpurify");
const testgen = @import("testgen");
const work = @import("work.zig");
const Work = work.Work;
const Rect = work.Rect;
const Label = work.Label;

const die: Rect = .{ "die", 0, 0, 20_000, 20_000 };

// ---- private ----

/// met1 with its fill as one conductor, met2 over it, a coupling halo of
/// 1 um, and a line that bounds CLK's coupling.
fn deck(gpa: Allocator, min: []const u8, keys: []const u8) ![]u8 {
    return std.fmt.allocPrint(gpa,
        \\grid 1nm
        \\layer met1 = gds(1, 0)
        \\layer fill1 = gds(1, 1)
        \\layer via1 = gds(5, 0)
        \\layer met2 = gds(2, 0)
        \\layer m2lbl = gds(2, 5)
        \\layer die = gds(3, 0)
        \\layer m1all = met1 or fill1
        \\connect conductors [m1all, met2]
        \\connect touch_within_layer
        \\connect via via1 [m1all, met2]
        \\connect label m2lbl names met2
        \\pex m1all thickness 100nm height 1000nm sheet 0.1ohm dielectric 3.9 area_cap 30aF/um2 fringe_cap 40aF/um
        \\pex met2 thickness 100nm height 1600nm sheet 0.1ohm dielectric 3.9 area_cap 20aF/um2 fringe_cap 40aF/um
        \\pex via1 thickness 100nm height 1100nm sheet 2ohm dielectric 3.9 area_cap 0aF/um2 fringe_cap 0aF/um
        \\extraction cc coupling_halo 10
        \\rule pd.min density(m1all, die; window: 10um, step: 10um) >= {s}
        \\fill fill1 for m1all size 500nm space 300nm keep 300nm avoid [m1all] critical "CLK" critical_keep 300nm {s}
        \\
    , .{ min, keys });
}

/// CLK's capacitance to everything in `layout`, fF.
fn clockLoad(w: *Work, layout: []const u8) !f64 {
    var diag: gpurify.RunDiagnostic = .{};
    const r = try gpurify.run(testing.allocator, w.arena(), testing.io, w.tmp.dir, .{ .layout = layout, .deck = "test.deck" }, .{ .checks = .{ .pex = true } }, &.{}, &diag);
    const n = r.outputs.parasitics orelse {
        std.debug.print("{s}: no network: {any}\n", .{ layout, r.summary });
        return error.TestNoNetwork;
    };
    const clk = @backingInt(r.extracted.ports.netOf(r.loaded.strings.get("CLK").?).?);
    var sum: f64 = 0;
    for (n.from.items, n.to.items, n.kind.items, n.value.items) |from, to, kind, value| switch (kind) {
        .ground_cap, .coupling_cap => {
            const ends = [2]u32{ n.node_net.items[@backingInt(from)], if (to == .ground) std.math.maxInt(u32) else n.node_net.items[@backingInt(to)] };
            if (ends[0] == clk or ends[1] == clk) sum += value;
        },
        else => {},
    };
    return sum;
}

test "PEX finds no critical net past max_coupling, over it or beside it" {
    // Oracle: the run's own PEX of the layout before and after, on 12
    // random layouts whose clock runs on met1 and crosses open area on
    // met2: its total capacitance gains no more than the bound. The squares
    // over which met2 would couple are the ones a sum of side coupling
    // alone does not see; without `max_coupling` PEX does find them. A
    // square beside met2 in the view from above takes some of its fringe.
    const bound = 30.0 / 1000.0;
    var most: [2]f64 = @splat(0);
    var unbounded: f64 = 0;
    for (0..12) |seed| {
        var rng: testgen.Rng = .init(seed);
        const x = rng.range(20, 150) * 100;
        const y = rng.range(20, 150) * 100;
        var rects: std.ArrayList(Rect) = .empty;
        defer rects.deinit(testing.allocator);
        try rects.appendSlice(testing.allocator, &.{ die, .{ "met1", x, 0, x + 400, y + 400 }, .{ "met2", 0, y, 20_000, y + 400 }, .{ "via1", x + 100, y + 100, x + 300, y + 300 } });
        for (0..@intCast(rng.range(0, 4))) |_| {
            const wx = rng.range(0, 180) * 100;
            const wy = rng.range(0, 180) * 100;
            if (wx < x + 1_000 and x < wx + 2_000) continue; // no short to the clock
            try rects.append(testing.allocator, .{ "met1", wx, wy, wx + 1_500, wy + 400 });
        }
        const label: Label = .{ "m2lbl", "CLK", 50, y + 50 };
        for ([_][]const u8{ "max_coupling 30aF", "" }) |keys| {
            var w: Work = try .init(try deck(testing.allocator, "0.3", keys), rects.items, &.{label});
            defer w.deinit();
            const f = (try w.fill(.{}))[0][0];
            try testing.expect(f.squares.len > 100);
            const gained = try clockLoad(&w, "out.gds") - try clockLoad(&w, "in.gds");
            if (keys.len == 0) {
                unbounded = @max(unbounded, gained);
                continue;
            }
            most = .{ @max(most[0], gained), @max(most[1], f.coupling[0].added_ff) };
            try testing.expect(gained <= f.coupling[0].added_ff + 1e-9 and f.coupling[0].added_ff <= bound + 1e-9);
            if (gained <= bound + 1e-9) continue;
            std.debug.print("seed {d}: CLK gains {d} fF, over {d}\n", .{ seed, gained, bound });
            return error.TestPastBound;
        }
    }
    // The bound holds the whole coupling, before the wire's ground C gives
    // any up for it, so a net gains about a third of what it spends.
    errdefer std.debug.print("gains {d}, reports {d}, without a bound {d} fF\n", .{ most[0], most[1], unbounded });
    try testing.expect(most[0] > 0.25 * bound and most[1] > 0.8 * bound and unbounded > bound);
}

test "KNOWN WRONG: floating squares half a micrometre off lower a wire's total" {
    // Oracle: the forms and a Kron reduction worked outside the Zig, on a
    // 10 um wire of 952 aF and the twelve squares beside it. Grounded, they
    // raise its load; floating, they do so 0.3 um off. At 0.5 um they lower
    // it by 6.1 aF, which no real conductor can do: the squares' ends and
    // backs are not priced, so what the wire gives up to them does not all
    // come back (docs, PEX-003, limits). When that is mended this test
    // fails: then hold every gain to zero or more.
    const cases = [_]struct { gap: i64, treatment: []const u8, af: f64 }{
        .{ .gap = 300, .treatment = "grounded", .af = 98.375320 },
        .{ .gap = 500, .treatment = "grounded", .af = 38.657742 },
        .{ .gap = 300, .treatment = "floating", .af = 20.071393 },
        .{ .gap = 500, .treatment = "floating", .af = -6.137787 },
    };
    for (cases) |c| {
        var load: [2]f64 = undefined;
        for (&load, [_]usize{ 0, 12 }) |*l, squares| {
            var rects: [14]Rect = undefined;
            rects[0..2].* = .{ die, .{ "met1", 2_000, 2_000, 12_000, 2_400 } };
            for (rects[2..], 0..) |*s, i| {
                const x = 2_000 + 800 * @as(i64, @intCast(i));
                s.* = .{ "fill1", x, 2_400 + c.gap, x + 500, 2_900 + c.gap };
            }
            const text = try std.fmt.allocPrint(testing.allocator,
                \\grid 1nm
                \\layer met1 = gds(1, 0)
                \\layer fill1 = gds(1, 1)
                \\layer m1lbl = gds(1, 5)
                \\layer die = gds(3, 0)
                \\connect conductors [met1, fill1]
                \\connect label m1lbl names met1
                \\pex met1 thickness 100nm height 1000nm sheet 0.1ohm dielectric 3.9 area_cap 30aF/um2 fringe_cap 40aF/um
                \\pex fill1 thickness 100nm height 1000nm sheet 0.1ohm dielectric 3.9 area_cap 30aF/um2 fringe_cap 40aF/um
                \\pex_fill fill1 {s}
                \\extraction cc coupling_halo 10
                \\
            , .{c.treatment});
            var w: Work = try .init(text, rects[0 .. 2 + squares], &.{.{ "m1lbl", "CLK", 2_100, 2_200 }});
            defer w.deinit();
            l.* = 1000.0 * try clockLoad(&w, "in.gds");
        }
        errdefer std.debug.print("{s}, {d} nm: {d} then {d} aF\n", .{ c.treatment, c.gap, load[0], load[1] });
        try testing.expectApproxEqAbs(952.0, load[0], 1e-9);
        try testing.expectApproxEqAbs(c.af, load[1] - load[0], 1e-5);
    }
}
