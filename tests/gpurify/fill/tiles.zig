//! `gpurify fill` tile by tile (report F22): on random layouts, every tile
//! edge and thread count writes the bytes one tile on one thread writes,
//! and the deck's own DRC finds no fill width, spacing or fill-to-drawn
//! finding in them.

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const testgen = @import("testgen");
const work = @import("work.zig");
const Work = work.Work;
const Rect = work.Rect;
const Label = work.Label;

// ---- private ----

/// A 20 um die's deck: met1 under overlapping 5 um windows (2.5 um step),
/// the fill rules, and a timing-aware `fill` line of small squares ending
/// in `keys`.
fn deck(gpa: Allocator, keys: []const u8) ![]u8 {
    return std.fmt.allocPrint(gpa,
        \\grid 1nm
        \\layer met1 = gds(1, 0)
        \\layer fill1 = gds(1, 1)
        \\layer m1lbl = gds(1, 5)
        \\layer nofill = gds(2, 0)
        \\layer die = gds(3, 0)
        \\layer m1all = met1 or fill1
        \\connect conductors [met1]
        \\connect touch_within_layer
        \\connect label m1lbl names met1
        \\pex met1 thickness 100nm height 1000nm sheet 0.1ohm dielectric 3.9 area_cap 30aF/um2 fringe_cap 40aF/um
        \\extraction rcc coupling_halo 10
        \\rule pd.min density(m1all, die; window: 5um, step: 2500nm) >= 0.25
        \\rule pd.max density(m1all, die; window: 5um, step: 2500nm) <= 0.7
        \\rule f.w width(fill1) >= 200nm
        \\rule f.s space(fill1) >= 200nm
        \\rule f.d space(fill1, met1) >= 300nm
        \\rule f.x space(fill1, nofill) >= 300nm
        \\fill fill1 for m1all space 200nm keep 300nm avoid [met1, nofill] critical "CLK" critical_keep 500nm max_coupling 20aF {s}
        \\
    , .{keys});
}

/// One seed: random wires, a no-fill box and fill keys; the fill at every
/// tile edge and thread count against one tile on one thread.
fn sameEverywhere(seed: u64) !void {
    var rng: testgen.Rng = .init(seed);
    var rects: std.ArrayList(Rect) = .empty;
    defer rects.deinit(testing.allocator);
    try rects.append(testing.allocator, .{ "die", 0, 0, 20_000, 20_000 });
    const wires: usize = @intCast(rng.range(1, 10));
    for (0..wires) |_| {
        const x = rng.range(0, 190) * 100;
        const y = rng.range(0, 190) * 100;
        const tall = rng.below(2) == 0;
        const long = rng.range(10, 120) * 100;
        const wide = rng.range(2, 8) * 100;
        try rects.append(testing.allocator, if (tall) .{ "met1", x, y, x + wide, @min(y + long, 20_000) } else .{ "met1", x, y, @min(x + long, 20_000), y + wide });
    }
    const nx = rng.range(0, 150) * 100;
    const ny = rng.range(0, 150) * 100;
    try rects.append(testing.allocator, .{ "nofill", nx, ny, nx + rng.range(5, 50) * 100, ny + rng.range(5, 50) * 100 });
    const first = rects.items[1];
    const label: Label = .{ "m1lbl", "CLK", first[1] + 50, first[2] + 50 };
    const keys = switch (rng.below(4)) {
        0 => "size 200nm",
        1 => "size [600nm, 200nm] stagger 300nm",
        2 => "size [400nm, 200nm] cover_density 0.4 density_balance 0.05",
        else => "size 200nm stagger 100nm density_cmp 0.2",
    };
    var reference: ?[]u8 = null;
    defer if (reference) |r| testing.allocator.free(r);
    var coupling: f64 = 0;
    for ([_]u32{ 4096, 8, 16, 64 }) |edge| for ([_]u16{ 1, 3 }) |threads| {
        var w: Work = try .init(try deck(testing.allocator, keys), rects.items, &.{label});
        defer w.deinit();
        const got = try w.fill(.{ .tile_sites = edge, .threads = threads });
        const added = got[0][0].coupling[0].added_ff;
        if (reference == null) {
            reference = try testing.allocator.dupe(u8, got[1]);
            coupling = added;
            try testing.expect(added <= 20.0 / 1000.0);
            for (try w.drc("out.gds")) |rule| if (rule[0] == 'f') {
                std.debug.print("seed {d}: {s}\n", .{ seed, rule });
                return error.TestFillFinding;
            };
        } else {
            if (!std.mem.eql(u8, reference.?, got[1])) {
                std.debug.print("seed {d}: edge {d}, {d} threads differs from one tile\n", .{ seed, edge, threads });
                return error.TestTiledDiffers;
            }
            try testing.expectEqual(coupling, added);
        }
    };
}

test "every tile edge and thread count writes the bytes of one tile on one thread" {
    // Oracle: law (tiled equals untiled, 1 thread equals N), on 12 random
    // layouts of wires, a no-fill box, one or two sizes, staggered rows and
    // each density target; and a law on the reference: the deck's own DRC
    // finds no fill width, spacing or fill-to-drawn finding.
    for (0..12) |seed| try sameEverywhere(seed);
}
