//! ECO `gpurify fill` (report F22, `--eco`): over an edited filled layout,
//! the fill the edit blocks is taken out, what then falls short is filled,
//! and every other byte of the file stays.
//!
//! Contents:
//! - `pub const head`, `pub const lines`, `pub const frame`, `pub const labels`, `pub const clock`, `pub const timed_form`: the
//!   forms and layout pack.zig runs too

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const ingest = @import("ingest");
const testgen = @import("testgen");
const work = @import("work.zig");
const Work = work.Work;
const Rect = work.Rect;
const Label = work.Label;
const io = testing.io;
const Placed = ingest.layout.Placed;
const StreamBox = ingest.layout.StreamBox;

/// The layers and rules every form reads.
pub const head =
    \\grid 1nm
    \\layer met1 = gds(1, 0)
    \\layer fill1 = gds(1, 1)
    \\layer fill2 = gds(1, 2)
    \\layer via1 = gds(5, 0)
    \\layer met2 = gds(2, 0)
    \\layer m1lbl = gds(1, 5)
    \\layer m2lbl = gds(2, 5)
    \\layer die = gds(3, 0)
    \\layer m1all = met1 or fill1 or fill2
    \\layer met1_a = met1.lele(mask: 1, space: 300nm)
    \\layer met1_b = met1.lele(mask: 2, space: 300nm)
    \\layer mask_a = met1_a or fill1
    \\layer mask_b = met1_b or fill2
    \\rule f.w width(fill1) >= 200nm
    \\rule f.s space(fill1) >= 200nm
    \\rule f.d space(fill1, met1) >= 300nm
    \\rule f.v space(via1) >= 200nm
    \\rule pd.min density(m1all, die; window: 5um, step: 5um) >= 0.15
    \\rule pd.max density(m1all, die; window: 5um, step: 5um) <= 0.6
    \\
;

/// The fill lines each law runs over: every form, and what shapes them.
pub const lines = [_][]const u8{
    plain,
    plain ++ " density_balance 0.05 cover_density 0.25",
    timed ++ plain ++ " density_cmp 0.1 critical \"CLK\" critical_keep 400nm max_coupling 20aF",
    "rule f.a space(mask_a) >= 300nm\nrule f.b space(mask_b) >= 300nm\n" ++ plain ++ " masks [(met1_a, fill1), (met1_b, fill2)] mask_space 300nm",
    tied ++ plain ++ " ground \"VSS\" tie via1 tie_size 200nm tie_enclosure 100nm tie_space 200nm link 200nm",
};

/// The die, met2 straps, one of VSS under or beside every column of
/// windows so that its fill can be tied, and their nets.
pub const frame = [_]Rect{ .{ "die", 0, 0, 20_000, 20_000 }, .{ "met2", 0, 0, 600, 20_000 }, .{ "met2", 10_000, 0, 10_600, 20_000 }, .{ "met2", 15_000, 0, 15_600, 20_000 }, .{ "met2", 18_000, 0, 18_600, 20_000 } };
pub const labels = [_]Label{ .{ "m2lbl", "VSS", 50, 50 }, .{ "m2lbl", "VSS", 10_050, 50 }, .{ "m2lbl", "VDD", 15_050, 50 }, .{ "m2lbl", "VSS", 18_050, 50 }, .{ "m1lbl", "CLK", 16_050, 2_050 } };

/// The timed form's critical wire, drawn last so that no edit drops it.
pub const clock: Rect = .{ "met1", 16_000, 2_000, 16_400, 18_000 };
pub const timed_form = 2;

/// The timed form reads met1's nets and the stack between them.
const timed =
    \\connect conductors [met1, met2]
    \\connect touch_within_layer
    \\connect via via1 [met1, met2]
    \\connect label m1lbl names met1
    \\pex met1 thickness 100nm height 1000nm sheet 0.1ohm dielectric 3.9 area_cap 30aF/um2 fringe_cap 40aF/um
    \\pex met2 thickness 100nm height 1500nm sheet 0.1ohm dielectric 3.9 area_cap 20aF/um2 fringe_cap 40aF/um
    \\pex via1 thickness 100nm height 1100nm sheet 2ohm dielectric 3.9 area_cap 0aF/um2 fringe_cap 0aF/um
    \\extraction rcc coupling_halo 10
    \\
;

/// The grounded form ties its fill to met2.
const tied =
    \\connect conductors [m1all, met2]
    \\connect touch_within_layer
    \\connect via via1 [m1all, met2]
    \\connect label m2lbl names met2
    \\
;

const plain = "fill fill1 for m1all size [900nm, 400nm] space 300nm keep 300nm avoid [met1] stagger 200nm";

/// Every stream pair the fill lines draw on.
const fill_streams = [_][2]u16{ .{ 1, 1 }, .{ 1, 2 }, .{ 5, 0 } };

const met1_stream = [_][2]u16{.{ 1, 0 }};

// ---- private ----

fn random(rng: *testgen.Rng) Rect {
    const x = rng.range(0, 180) * 100;
    const y = rng.range(0, 180) * 100;
    return .{ "met1", x, y, x + rng.range(4, 20) * 100, y + rng.range(4, 20) * 100 };
}

fn boxesOn(a: Allocator, bytes: []const u8, streams: []const [2]u16) ![]const Placed {
    var out: std.ArrayList(Placed) = .empty;
    var diag: ingest.gds.Diagnostic = .{};
    try ingest.layout.boxesOnInto(a, bytes, null, streams, &out, &diag);
    return out.items;
}

fn holds(list: []const Placed, b: StreamBox) bool {
    return for (list) |p| (if (std.meta.eql(p.drawn, b)) break true) else false;
}

/// `bytes` without the boxes of `mine` that `other` does not hold.
fn common(a: Allocator, bytes: []const u8, mine: []const Placed, other: []const Placed) ![]const u8 {
    var spans: std.ArrayList([2]usize) = .empty;
    for (mine) |p| if (!holds(other, p.drawn)) try spans.append(a, p.span);
    return ingest.layout.withoutSpans(a, bytes, spans.items);
}

/// `filled` with `add` drawn on met1, and its first met1 box gone if `drop`.
fn edited(a: Allocator, filled: []const u8, add: Rect, drop: bool) ![]const u8 {
    var diag: ingest.gds.Diagnostic = .{};
    const met1 = try boxesOn(a, filled, &met1_stream);
    const base = if (drop) try ingest.layout.withoutSpans(a, filled, &.{met1[0].span}) else filled;
    return ingest.layout.withBoxesIn(a, base, null, &.{.{ .stream = met1_stream[0], .box = .{ .xlo = add[1], .ylo = add[2], .xhi = add[3], .yhi = add[4] } }}, &diag);
}

/// Whether two spans lie in, or reach into, one same 5 um window.
fn windowsMeet(a0: i64, a1: i64, b0: i64, b1: i64) bool {
    return @divFloor(a0, 5000) <= @divFloor(b1 - 1, 5000) and @divFloor(b0, 5000) <= @divFloor(a1 - 1, 5000);
}

test "re-filling an unedited layout gives its bytes" {
    // Oracle: law (idempotence), over every fill form on 8 random layouts
    // each, and for a second ECO run over an edited one.
    for (lines, 0..) |line, form| for (0..8) |seed| {
        var rng: testgen.Rng = .init(seed);
        var rects: std.ArrayList(Rect) = .empty;
        defer rects.deinit(testing.allocator);
        try rects.appendSlice(testing.allocator, &frame);
        for (0..@intCast(rng.range(2, 8))) |_| try rects.append(testing.allocator, random(&rng));
        if (form == timed_form) try rects.append(testing.allocator, clock);
        var w: Work = try .init(try std.mem.concat(testing.allocator, u8, &.{ head, line, "\n" }), rects.items, &labels);
        defer w.deinit();
        const a = w.arena();
        const first = (try w.fill(.{}))[1];
        const again = try w.eco(first, .{});
        if (!std.mem.eql(u8, first, again[1])) {
            std.debug.print("form {d} seed {d}: {d} kept, {d} removed of {d}\n", .{ form, seed, again[0][0].kept, again[0][0].removed, again[0][0].squares.len });
            return error.TestNotIdempotent;
        }
        const once = (try w.eco(try edited(a, first, random(&rng), seed % 2 == 1), .{}))[1];
        const twice = (try w.eco(once, .{}))[1];
        if (!std.mem.eql(u8, once, twice)) {
            std.debug.print("form {d} seed {d}: a second re-fill differs\n", .{ form, seed });
            return error.TestNotIdempotent;
        }
    };
}

test "an edit changes only the fill it affects, and the result is drc clean" {
    // Oracle: laws, over every fill form on 8 random layouts and edits
    // (a wire added, on odd seeds another taken out). Bytes: the edited
    // file less the fill taken out is the output less the fill added. The
    // deck's DRC finds nothing on the output, every window at its minimum
    // among it (but beside a bounded critical net), though it does on the edited file for some. For the first
    // form, whose windows are disjoint and alone decide: a square taken
    // out was within the keep of the new wire, or in a window it reaches
    // into, and one added lies in a window the edit changed.
    var dirty: usize = 0;
    var changed: usize = 0;
    for (lines, 0..) |line, form| for (0..8) |seed| {
        var rng: testgen.Rng = .init(100 + seed);
        var rects: std.ArrayList(Rect) = .empty;
        defer rects.deinit(testing.allocator);
        try rects.appendSlice(testing.allocator, &frame);
        for (0..@intCast(rng.range(2, 8))) |_| try rects.append(testing.allocator, random(&rng));
        if (form == timed_form) try rects.append(testing.allocator, clock);
        var w: Work = try .init(try std.mem.concat(testing.allocator, u8, &.{ head, line, "\n" }), rects.items, &labels);
        defer w.deinit();
        const a = w.arena();
        const first = (try w.fill(.{}))[1];
        const add = random(&rng);
        const drop = seed % 2 == 1;
        const edit = try edited(a, first, add, drop);
        const got = try w.eco(edit, .{ .threads = 2, .tile_sites = 16 });
        dirty += @intFromBool((try w.drc("edited.gds")).len > 0);
        for (try w.drc("eco.gds")) |rule| {
            // `max_coupling` may leave a window by the wire short.
            if (form == timed_form and std.mem.eql(u8, rule, "pd.min")) continue;
            std.debug.print("form {d} seed {d}: {s}\n", .{ form, seed, rule });
            return error.TestUnexpectedFinding;
        }
        const before = try boxesOn(a, edit, &fill_streams);
        const after = try boxesOn(a, got[1], &fill_streams);
        try testing.expectEqualSlices(u8, try common(a, edit, before, after), try common(a, got[1], after, before));
        if (form == lines.len - 1) try testing.expectEqual(0, try w.off("eco.gds", "fill1", "m1all", "VSS"));
        for (before) |p| changed += @intFromBool(!holds(after, p.drawn));
        if (form != 0) continue;
        const gone = (try boxesOn(a, first, &met1_stream))[0].drawn.box;
        for (before) |p| if (!holds(after, p.drawn)) {
            const b = p.drawn.box;
            const kept_off = b.xhi + 300 <= add[1] or add[3] + 300 <= b.xlo or b.yhi + 300 <= add[2] or add[4] + 300 <= b.ylo;
            // Or moved, in a window the new wire left short.
            const near_add = windowsMeet(b.xlo, b.xhi, add[1] - 300, add[3] + 300) and windowsMeet(b.ylo, b.yhi, add[2] - 300, add[4] + 300);
            try testing.expect(!kept_off or near_add);
        };
        for (after) |p| if (!holds(before, p.drawn)) {
            const b = p.drawn.box;
            // The 5 um windows the square shares with either edited shape.
            const near_add = windowsMeet(b.xlo, b.xhi, add[1] - 300, add[3] + 300) and windowsMeet(b.ylo, b.yhi, add[2] - 300, add[4] + 300);
            const near_gone = drop and windowsMeet(b.xlo, b.xhi, gone.xlo, gone.xhi) and windowsMeet(b.ylo, b.yhi, gone.ylo, gone.yhi);
            // A square taken out may have reached into the next window.
            const reach = near_add or near_gone or for (before) |q| {
                if (!holds(after, q.drawn) and windowsMeet(b.xlo, b.xhi, q.drawn.box.xlo, q.drawn.box.xhi) and windowsMeet(b.ylo, b.yhi, q.drawn.box.ylo, q.drawn.box.yhi)) break true;
            } else false;
            try testing.expect(reach);
        };
    };
    try testing.expect(dirty > 10 and changed > 50);
}

test "a wire through one window moves the fill there and nowhere else" {
    // Oracle: hand-derived. Two 10 um windows side by side, 1 um squares on
    // a 2 um pitch, a minimum of 0.1: ten squares each, rows 0 and 1. A
    // 1 um wire up x = 12 to 13 um of the right window (0.1 by itself, so
    // the window needs none) blocks the column at 12 um: its two squares
    // go and none is added. A 1 um by 2 um wire there instead leaves the
    // window at 0.08 + 0.02 = 0.1: again none; a no-fill box (no metal)
    // over them, up to y = 3 um, leaves 0.08, and row 2 (y = 4 um), clear
    // of it, gets its first two squares.
    const deck =
        \\grid 1nm
        \\layer met1 = gds(1, 0)
        \\layer fill1 = gds(1, 1)
        \\layer nofill = gds(2, 0)
        \\layer die = gds(3, 0)
        \\layer m1all = met1 or fill1
        \\rule pd.min density(m1all, die; window: 10um, step: 10um) >= 0.1
        \\fill fill1 for m1all size 1um space 1um keep 500nm avoid [met1, nofill]
        \\
    ;
    const Case = struct { stream: [2]u16, box: [4]i64, added: usize };
    for ([_]Case{
        .{ .stream = .{ 1, 0 }, .box = .{ 12_000, 0, 13_000, 10_000 }, .added = 0 },
        .{ .stream = .{ 1, 0 }, .box = .{ 12_000, 0, 13_000, 2_000 }, .added = 0 },
        .{ .stream = .{ 2, 0 }, .box = .{ 12_000, 0, 13_000, 3_000 }, .added = 2 },
    }) |c| {
        var w: Work = try .init(try testing.allocator.dupe(u8, deck), &.{.{ "die", 0, 0, 20_000, 10_000 }}, &.{});
        defer w.deinit();
        const a = w.arena();
        const first = (try w.fill(.{}))[1];
        const old = try w.boxes("out.gds", "fill1");
        try testing.expectEqual(20, old.len);
        var diag: ingest.gds.Diagnostic = .{};
        const edit = try ingest.layout.withBoxesIn(a, first, null, &.{.{ .stream = c.stream, .box = .{ .xlo = c.box[0], .ylo = c.box[1], .xhi = c.box[2], .yhi = c.box[3] } }}, &diag);
        const f = (try w.eco(edit, .{}))[0][0];
        try testing.expectEqual(2, f.removed);
        try testing.expectEqual(18, f.kept);
        try testing.expectEqual(c.added, f.squares.len - f.kept);
        for (f.squares[f.kept..], 0..) |b, i| try testing.expectEqual([2]i64{ 10_000 + 2_000 * @as(i64, @intCast(i)), 4_000 }, [2]i64{ b.xlo, b.ylo });
        try testing.expectEqual(0, (try w.drc("eco.gds")).len);
    }
}

test "metal drawn by hand on the fill layer survives a re-fill byte for byte" {
    // Oracle: byte identity. Rectangles the line could not have drawn go
    // into a filled layout by hand: a strap 100 nm over a row of squares, a bar a
    // `link` long but too wide, and a cut of another size inside a square.
    // The file less the squares taken out is the output less those added,
    // the count is of the two on the fill layer, and fill keeps its space
    // from both. A square within the strap's space goes, the strap stays.
    for ([_][]const u8{ plain, lines[lines.len - 1] }) |line| {
        var w: Work = try .init(try std.mem.concat(testing.allocator, u8, &.{ head, line, "\n" }), &frame, &labels);
        defer w.deinit();
        const a = w.arena();
        const first = (try w.fill(.{}))[1];
        const square = (try boxesOn(a, first, &.{.{ 1, 1 }}))[0].drawn.box;
        const by_hand = [_]StreamBox{
            .{ .stream = .{ 1, 1 }, .box = .{ .xlo = 0, .ylo = square.yhi + 100, .xhi = 20_000, .yhi = square.yhi + 350 } },
            .{ .stream = .{ 1, 1 }, .box = .{ .xlo = 0, .ylo = 19_000, .xhi = 300, .yhi = 19_950 } },
            .{ .stream = .{ 5, 0 }, .box = .{ .xlo = square.xlo + 100, .ylo = square.ylo + 50, .xhi = square.xlo + 200, .yhi = square.ylo + 150 } },
        };
        var diag: ingest.gds.Diagnostic = .{};
        const edit = try ingest.layout.withBoxesIn(a, first, null, &by_hand, &diag);
        const got = try w.eco(edit, .{});
        try testing.expectEqual(2, got[0][0].foreign);
        const before = try boxesOn(a, edit, &fill_streams);
        const after = try boxesOn(a, got[1], &fill_streams);
        for (by_hand) |b| try testing.expect(holds(after, b));
        try testing.expect(got[0][0].removed > 0);
        try testing.expectEqualSlices(u8, try common(a, edit, before, after), try common(a, got[1], after, before));
        for (try w.drc("eco.gds")) |rule| try testing.expect(!std.mem.eql(u8, rule, "f.s"));
        // The next re-fill leaves them too.
        try testing.expectEqualSlices(u8, got[1], (try w.eco(got[1], .{}))[1]);
    }
}

test "eco fill refuses an oasis layout and two lines on one fill layer" {
    // Oracle: docs/src/reference/deck/fill-and-enhance.md (ECO fill).
    var w: Work = try .init(try std.mem.concat(testing.allocator, u8, &.{ head, plain, "\n", plain, "\n" }), &frame, &labels);
    defer w.deinit();
    const bytes = try w.tmp.dir.readFileAlloc(io, "in.gds", w.arena(), .unlimited);
    try testing.expectError(error.SharedFillLayer, w.eco(bytes, .{}));
    var diag: ingest.gds.Diagnostic = .{};
    try testing.expectError(error.EcoOasis, w.eco(try ingest.oasis.fromGds(w.arena(), bytes, &diag), .{}));
}
