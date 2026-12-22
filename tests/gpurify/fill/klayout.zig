//! `gpurify fill` beside KLayout's `Cell#fill_region` (report F22): on
//! random layouts, maximal fill and staggered maximal fill draw the same
//! squares. `fill_region` has one lattice, so the pass off the lattice for
//! windows still short is off here (`Options.off_lattice`). Built only with `-Dcomparison-tests=true`, inside
//! `nix develop .#comparison`; it fails, never skips, when `klayout` is
//! not on `PATH`.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const testgen = @import("testgen");
const work = @import("work.zig");
const Work = work.Work;
const Rect = work.Rect;
const io = testing.io;

/// The fill KLayout draws for GPurify's line: the region is the die less
/// met1 and nofill grown by `keep` (square at a rectangle's corners, as
/// `sized` grows a right angle) and less met1 itself; one `size` square
/// cell is placed at every lattice point `origin + i·(pitch, 0) +
/// j·(stagger, pitch)` whose square lies in the region, anchored at the
/// die's lower-left corner. Prints each square, flattened.
const script =
    \\ly = RBA::Layout.new
    \\ly.read($input)
    \\top = ly.top_cell
    \\rd = lambda { |l, d| RBA::Region.new(top.begin_shapes_rec(ly.layer(l, d))) }
    \\size = $size.to_i
    \\pitch = size + $space.to_i
    \\keep = $keep.to_i
    \\die = rd.call(3, 0)
    \\met = rd.call(1, 0)
    \\region = die - met.sized(keep) - rd.call(2, 0).sized(keep) - met
    \\cell = ly.create_cell("FILL")
    \\fl = ly.layer(1, 1)
    \\box = RBA::Box.new(0, 0, size, size)
    \\cell.shapes(fl).insert(box)
    \\top.fill_region(region, cell.cell_index, box, RBA::Vector.new(pitch, 0), RBA::Vector.new($stagger.to_i, pitch), die.bbox.p1)
    \\top.flatten(-1, true)
    \\top.shapes(fl).each { |s| b = s.bbox; puts "#{b.left} #{b.bottom} #{b.right} #{b.top}" }
    \\
;

// ---- private ----

/// A 20 um die's deck: met1, a no-fill layer, a minimum density of 1 that
/// no fill reaches (so fill takes every free site), and a `fill` line of
/// 500 nm squares 300 nm apart keeping 400 nm, staggered by `stagger` nm.
fn deck(gpa: Allocator, stagger: i64) ![]u8 {
    return std.fmt.allocPrint(gpa,
        \\grid 1nm
        \\layer met1 = gds(1, 0)
        \\layer fill1 = gds(1, 1)
        \\layer nofill = gds(2, 0)
        \\layer die = gds(3, 0)
        \\layer m1all = met1 or fill1
        \\rule pd.min density(m1all, die; window: 20um, step: 20um) >= 1
        \\fill fill1 for m1all size 500nm space 300nm keep 400nm avoid [met1, nofill] stagger {d}nm
        \\
    , .{stagger});
}

/// KLayout's squares for `in.gds` under `w`'s directory, sorted.
fn theirs(w: *Work, stagger: i64) ![]const [4]i64 {
    const a = w.arena();
    try w.tmp.dir.writeFile(io, .{ .sub_path = "fill.rb", .data = script });
    var diag: testgen.oracle.Diagnostic = .{};
    const st = try std.fmt.allocPrint(a, "stagger={d}", .{stagger});
    const out = try testgen.oracle.run(a, io, w.tmp.dir, &.{ "klayout", "-b", "-r", "fill.rb", "-rd", "input=in.gds", "-rd", "size=500", "-rd", "space=300", "-rd", "keep=400", "-rd", st }, 600, &diag);
    var boxes: std.ArrayList([4]i64) = .empty;
    var lines = std.mem.tokenizeScalar(u8, out, '\n');
    while (lines.next()) |line| {
        var it = std.mem.tokenizeScalar(u8, line, ' ');
        var b: [4]i64 = undefined;
        for (&b) |*v| v.* = try std.fmt.parseInt(i64, it.next() orelse return error.BadKLayoutLine, 10);
        try boxes.append(a, b);
    }
    std.mem.sort([4]i64, boxes.items, {}, work.lessBox);
    return boxes.items;
}

/// Twenty random layouts at `stagger`: GPurify's and KLayout's squares
/// agree. The odd seeds sit on a 100 nm grid, which the sites and the keep
/// share, so a square often ends exactly at the keep.
fn differential(stagger: i64) !void {
    for (0..20) |seed| {
        const snap: i64 = if (seed % 2 == 1) 100 else 1;
        var rng: std.Random.DefaultPrng = .init(seed);
        const r = rng.random();
        var rects: [9]Rect = undefined;
        rects[0] = .{ "die", 0, 0, 20_000, 20_000 };
        for (rects[1..8]) |*m| {
            const x = @divFloor(r.intRangeLessThan(i64, 0, 18_000), snap) * snap;
            const y = @divFloor(r.intRangeLessThan(i64, 0, 18_000), snap) * snap;
            const wide = @divFloor(r.intRangeAtMost(i64, 100, 2_000), snap) * snap;
            const high = @divFloor(r.intRangeAtMost(i64, 100, 2_000), snap) * snap;
            m.* = .{ "met1", x, y, x + wide, y + high };
        }
        const nx = @divFloor(r.intRangeLessThan(i64, 0, 16_000), snap) * snap;
        const ny = @divFloor(r.intRangeLessThan(i64, 0, 16_000), snap) * snap;
        rects[8] = .{ "nofill", nx, ny, nx + 3_000, ny + 3_000 };
        var w: Work = try .init(try deck(testing.allocator, stagger), &rects, &.{});
        defer w.deinit();
        _ = try w.fill(.{ .off_lattice = false });
        const ours = try w.boxes("out.gds", "fill1");
        try testing.expect(ours.len > 0);
        try testing.expectEqualDeep(try theirs(&w, stagger), ours);
    }
}

// ---- tests ----

test "maximal fill draws the squares KLayout's fill_region draws" {
    // Oracle: differential against KLayout `Cell#fill_region`, an
    // independent fill (region booleans, then a lattice of cells kept
    // wholly inside), exact by construction: the same lattice from the
    // same corner and the same region.
    try differential(0);
}

test "staggered maximal fill draws the squares KLayout's skewed fill_region draws" {
    // Oracle: differential against KLayout `Cell#fill_region` with column
    // step (stagger, pitch): row j starts j·stagger along, the lattice
    // GPurify's rows at (j·stagger) mod pitch are, by translation.
    try differential(300);
}
