//! `max_coupling` against PEX itself (report F22): the layout before and
//! after `gpurify fill` extracted by the run's own analytical extraction,
//! and what the critical net's total capacitance gained held to the bound
//! the `fill` line states. Each square is a net of its own there, so what
//! the clock gains is its coupling to all of them, as if each were grounded:
//! the most any treatment of the fill leaves it.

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
    // alone does not see; without `max_coupling` PEX does find them.
    const bound = 30.0 / 1000.0;
    var most: f64 = 0;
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
            most = @max(most, gained);
            try testing.expect(f.coupling[0].added_ff <= gained + 1e-9);
            if (gained <= bound + 1e-9) continue;
            std.debug.print("seed {d}: CLK gains {d} fF, over {d}\n", .{ seed, gained, bound });
            return error.TestPastBound;
        }
    }
    try testing.expect(most > 0.5 * bound and unbounded > 2 * bound);
}
