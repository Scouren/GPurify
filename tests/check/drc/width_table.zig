//! `width(L, horizontal|vertical; allowed: [...] | excluded: [...])`
//! (`width_table`, DRC-015, D06): LEF58 `WIDTHTABLE` and ASAP7 M4.W.3. A
//! merged figure is read as its maximal rectangles; one that runs the
//! row's way (at least as long that way as across) is a wire, held to the
//! list by its side across. Held to hand-worked figures (LEF 5.8's
//! Figure 1-32 reading: an L's arms judged one by one), to one grid step
//! either side of every listed width, and to a bitmap reference: random
//! figures drawn as cells of a 20 nm grid, every fully drawn block of
//! cells that cannot grow a row or column of drawn cells in any direction
//! enumerated by brute force, filtered by direction and judged against
//! the list. It shares no code with the kernel, which merges polygons,
//! decomposes them and sweeps slabs (`max_rects`).
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const geom = @import("geom");
const check = @import("check");
const testgen = @import("testgen");
const common = @import("common.zig");
const gpa = common.gpa;
const Finding = common.Finding;
const Measurement = check.report.Measurement;
const Rng = testgen.Rng;

const head = "grid 1nm\nlayer met1 = gds(68, 20)\n";

/// The reference's grid: a cell's side in nanometres, cells per side.
const cell = 20;
const side = 7;

/// How a random case's list reads, as the deck states it.
const List = enum { exact, open_last, excluded };

/// One random case's rule.
const Table = struct { vertical: bool, list: List, widths: [6]i64 = undefined, len: u8 = 0 };

/// One finding as the reference and the run both state it: the
/// rectangle's centre doubled, its width, the nearest listed width.
const Found = struct { x2: i64, y2: i64, measured: i64, limit: i64 };

const Bitmap = [side * side]bool;

// ---- private ----

/// The error compiling `rule` raised, or null when it compiled.
fn load(rule: []const u8) !?anyerror {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var strings: geom.StrTable = .empty;
    defer strings.deinit(gpa);
    var diag: check.deck.compile.Diag = .{};
    const text = try std.mem.concat(arena.allocator(), u8, &.{ head, rule, "\n" });
    var deck = check.deck.compile.compile(gpa, arena.allocator(), text, try geom.Grid.init(1000), &strings, &diag) catch |err| return @as(?anyerror, err);
    deck.deinit(gpa);
    return null;
}

fn at(b: *const Bitmap, x: i64, y: i64) bool {
    if (x < 0 or y < 0 or x >= side or y >= side) return false;
    return b[@intCast(y * side + x)];
}

/// Whether two drawn cells touch only at a corner somewhere: a merge may
/// read the shared point either way, so the generator leaves it out.
fn cornerOnly(b: *const Bitmap) bool {
    for (0..side + 1) |yu| for (0..side + 1) |xu| {
        const x: i64 = @intCast(xu);
        const y: i64 = @intCast(yu);
        const p = at(b, x - 1, y - 1);
        const q = at(b, x, y - 1);
        const r = at(b, x - 1, y);
        const s = at(b, x, y);
        if ((p and s and !q and !r) or (q and r and !p and !s)) return true;
    };
    return false;
}

/// Whether every cell of columns `x0..x1`, rows `y0..y1` is drawn; an
/// empty or off-grid block is not.
fn filled(b: *const Bitmap, x0: i64, y0: i64, x1: i64, y1: i64) bool {
    if (x0 < 0 or y0 < 0 or x1 > side or y1 > side or x0 >= x1 or y0 >= y1) return false;
    var y = y0;
    while (y < y1) : (y += 1) {
        var x = x0;
        while (x < x1) : (x += 1) if (!at(b, x, y)) return false;
    }
    return true;
}

/// Every maximal drawn block judged against `t`, its findings appended
/// to `out` sorted; returns the count of blocks running `t`'s way.
fn reference(b: *const Bitmap, t: *const Table, out: *std.ArrayList(Found)) !u64 {
    var held: u64 = 0;
    for (0..side) |y0u| for (y0u + 1..side + 1) |y1u| for (0..side) |x0u| for (x0u + 1..side + 1) |x1u| {
        const x0: i64 = @intCast(x0u);
        const y0: i64 = @intCast(y0u);
        const x1: i64 = @intCast(x1u);
        const y1: i64 = @intCast(y1u);
        if (!filled(b, x0, y0, x1, y1)) continue;
        const grows = filled(b, x0 - 1, y0, x1, y1) or filled(b, x0, y0, x1 + 1, y1) or
            filled(b, x0, y0 - 1, x1, y1) or filled(b, x0, y0, x1, y1 + 1);
        if (grows) continue;
        const w = (x1 - x0) * cell;
        const h = (y1 - y0) * cell;
        const along = if (t.vertical) h else w;
        const across = if (t.vertical) w else h;
        if (along < across) continue;
        held += 1;
        const widths = t.widths[0..t.len];
        const listed = std.mem.indexOfScalar(i64, widths, across) != null;
        const legal = switch (t.list) {
            .exact => listed,
            .open_last => listed or across >= widths[widths.len - 1],
            .excluded => !listed,
        };
        if (legal) continue;
        var best = widths[0];
        for (widths) |v| {
            const dv = @abs(v - across);
            const db = @abs(best - across);
            if (dv < db or (dv == db and v < best)) best = v;
        }
        try out.append(gpa, .{ .x2 = (x0 + x1) * cell, .y2 = (y0 + y1) * cell, .measured = across, .limit = best });
    };
    std.mem.sortUnstable(Found, out.items, {}, lessFound);
    return held;
}

/// A random row: a direction, a list kind and one to six multiples of the
/// cell, ascending.
fn randomTable(rng: *Rng) Table {
    var t: Table = .{ .vertical = rng.below(2) == 0, .list = @fromBackingInt(@intCast(rng.below(3))) };
    while (t.len == 0) for (1..7) |k| if (rng.below(3) == 0) {
        t.widths[t.len] = @as(i64, @intCast(k)) * cell;
        t.len += 1;
    };
    return t;
}

/// `t` as a deck row with id `wt`, in `a`.
fn ruleOf(a: std.mem.Allocator, t: *const Table) ![]const u8 {
    var s: std.ArrayList(u8) = .empty;
    try s.print(a, "rule wt width(met1, {s}; {s}: [", .{ if (t.vertical) "vertical" else "horizontal", if (t.list == .excluded) "excluded" else "allowed" });
    for (t.widths[0..t.len], 0..) |w, k| try s.print(a, "{s}{d}nm", .{ if (k == 0) "" else ", ", w });
    try s.appendSlice(a, if (t.list == .open_last) "], open_last: true)" else "])");
    return s.items;
}

fn lessFound(_: void, p: Found, q: Found) bool {
    const kp = [4]i64{ p.x2, p.y2, p.measured, p.limit };
    const kq = [4]i64{ q.x2, q.y2, q.measured, q.limit };
    return std.mem.order(i64, &kp, &kq) == .lt;
}

// ---- tests ----

test "LEF Figure 1-32: each wire of a figure is judged by its own width" {
    // Oracle: LEF/DEF 5.8 LEF58_WIDTHTABLE (WIDTHTABLE 0.10 0.20 0.40, the
    // last width open, on a horizontal layer): a 100 nm wire carrying a
    // 420 nm wide stretch is legal, its two maximal rectangles 100 and 420
    // wide; with a 280 nm stretch the stretch alone is flagged, at its
    // centre, measuring 280 against 200, where `allowed_width` (the
    // figure's narrowest width, 100) passes the figure whole.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const text = try common.deck(arena.allocator(),
        \\rule wt width(met1, horizontal; allowed: [100nm, 200nm, 400nm], open_last: true)
        \\rule aw width(met1; allowed: [100nm, 200nm, 400nm], open_last: true)
    );
    try common.axes("wide_stretch", text, try common.met1(&.{ .{ 0, 0, 3000, 100 }, .{ 1000, -160, 2000, 260 } }), "wt", &[_]Finding{});
    const stretch = Finding.length(280).atPoint(1500, 50).limitOf(.length(200));
    var l = try common.met1(&.{ .{ 0, 0, 3000, 100 }, .{ 1000, -90, 2000, 190 } });
    defer l.deinit();
    try common.checkAxes("narrow_stretch", text, &l, &.{
        .{ .id = "wt", .findings = &.{stretch} },
        .{ .id = "aw", .findings = &.{} },
    });
}

test "a listed width passes and one grid step either side fails" {
    // Oracle: LEF/DEF 5.8 LEF58_WIDTHTABLE ("all the given widths are
    // exact width values, except for the last one, which is equal to or
    // greater than the value"), boundary sweep: horizontal wires 2000 nm
    // long at 99, 100, 101 (exact: only 100 passes) and 199, 200, 201
    // (open last: 199 fails); with `excluded` (ASAP7 M4.W.3: these widths
    // and no other are illegal) 47, 49, 95, 97 pass and 48, 96 fail, each
    // measured against itself. One finding per wire, at its centre.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const open = try common.deck(arena.allocator(), "rule wt width(met1, horizontal; allowed: [100nm, 200nm], open_last: true)");
    const excluded = try common.deck(arena.allocator(), "rule wt width(met1, horizontal; excluded: [48nm, 96nm])");
    var label: [32]u8 = undefined;
    for ([_]i64{ 100, 200 }) |listed| for (common.steps(listed)) |w| {
        const near: i64 = if (w < 150) 100 else 200;
        const want = common.opt(w != 100 and w < 200, Finding.length(w).atHalf(2000, w).limitOf(.length(near)));
        try common.axes(try std.fmt.bufPrint(&label, "open/{d}", .{w}), open, try common.met1(&.{.{ 0, 0, 2000, w }}), "wt", want);
    };
    for ([_]i64{ 48, 96 }) |listed| for (common.steps(listed)) |w| {
        const want = common.opt(w == listed, Finding.length(w).atHalf(2000, w).limitOf(.length(listed)));
        try common.axes(try std.fmt.bufPrint(&label, "excluded/{d}", .{w}), excluded, try common.met1(&.{.{ 0, 0, 2000, w }}), "wt", want);
    };
}

test "a row holds the wires running its way: a square runs both ways" {
    // Oracle: LEF/DEF 5.8 LEF58_WIDTHTABLE WRONGDIRECTION (the table then
    // applies to wires across the layer's direction), by construction: a
    // vertical 150 nm wire is no horizontal row's wire (examined 0, clean)
    // and is the vertical row's (flagged, 150 against 100); a 150 nm
    // square is both rows' wire.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const text = try common.deck(arena.allocator(),
        \\rule h width(met1, horizontal; allowed: [100nm])
        \\rule v width(met1, vertical; allowed: [100nm])
    );
    const across = Finding.length(150).atPoint(75, 1000).limitOf(.length(100));
    var bar = try common.met1(&.{.{ 0, 0, 150, 2000 }});
    defer bar.deinit();
    try common.checkAxes("vertical_bar", text, &bar, &.{ .{ .id = "h", .findings = &.{} }, .{ .id = "v", .findings = &.{across} } });
    var r = try common.run(text, &bar);
    defer r.deinit();
    try testing.expectEqual(0, r.row("h").examined);
    try testing.expectEqual(1, r.row("v").examined);
    const square = Finding.length(150).atPoint(75, 75).limitOf(.length(100));
    var sq = try common.met1(&.{.{ 0, 0, 150, 150 }});
    defer sq.deinit();
    try common.checkAxes("square", text, &sq, &.{ .{ .id = "h", .findings = &.{square} }, .{ .id = "v", .findings = &.{square} } });
}

test "a jog's overlap is a wire of its own" {
    // Oracle: maximal rectangles by hand: wires [0,0,500,100] and
    // [400,50,1000,150] meet in a 50 nm strip [0,50,1000,100], a maximal
    // rectangle 1000 long running horizontally; under `allowed: [100nm]`
    // the strip is flagged at (500, 75), the two wires pass, and the
    // 100 x 150 piece [400,0,500,150] runs vertically and is not held
    // (examined 3).
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const text = try common.deck(arena.allocator(), "rule wt width(met1, horizontal; allowed: [100nm])");
    var l = try common.met1(&.{ .{ 0, 0, 500, 100 }, .{ 400, 50, 1000, 150 } });
    defer l.deinit();
    try common.checkCase("jog", text, &l, &.{.{ .id = "wt", .findings = &.{Finding.length(50).atPoint(500, 75).limitOf(.length(100))} }});
    var r = try common.run(text, &l);
    defer r.deinit();
    try testing.expectEqual(3, r.row("wt").examined);
}

test "a row states exactly one list, and open_last only with allowed" {
    // Oracle: the kind's contract (DRC-015): a width table states its
    // legal widths or its illegal ones, never both or neither; an open
    // last width reads only on legal widths; widths are positive.
    for ([_]struct { []const u8, anyerror }{
        .{ "rule wt width(met1, horizontal)", error.MissingParam },
        .{ "rule wt width(met1, horizontal; allowed: [100nm], excluded: [48nm])", error.BadTable },
        .{ "rule wt width(met1, vertical; excluded: [48nm], open_last: true)", error.BadTable },
        .{ "rule wt width(met1, vertical; excluded: [48nm], open_last: false)", error.BadTable },
    }) |cs| {
        try testing.expectEqual(@as(?anyerror, cs[1]), try load(cs[0]));
    }
    try testing.expect(try load("rule wt width(met1, vertical; allowed: [0nm])") != null);
    try testing.expectEqual(null, try load("rule wt width(met1, vertical; allowed: [100nm, 100nm, 50nm])"));
}

test "a slanted layer is refused, not read" {
    // Oracle: the kind's contract (DRC-015): maximal rectangles are read
    // on a rectilinear layer only, so a 45-degree edge refuses the row.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const text = try common.deck(arena.allocator(), "rule wt width(met1, horizontal; allowed: [100nm])");
    var l: common.Layout = .{};
    defer l.deinit();
    try l.polygon("met1", &.{ .{ 0, 0 }, .{ 1000, 0 }, .{ 1100, 100 }, .{ 0, 100 } });
    var r = try common.run(text, &l);
    defer r.deinit();
    try testing.expect(r.row("wt").outcome != .ran);
}

test "random cell figures: the rule's findings are the bitmap reference's" {
    // Oracle: bitmap reference (header): every maximal block of cells by
    // brute force, held when it runs the row's way, judged against the
    // list; compared finding by finding (centre, width, nearest listed
    // width, the smaller on a tie) and by the count of blocks held.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var rng: Rng = .init(0xd06_0015);
    var trials: u32 = 0;
    var flagged: u32 = 0;
    var attempts: u32 = 0;
    while (trials < 300) : (attempts += 1) {
        if (attempts >= 3000) return error.TestTooFewLayouts;
        _ = arena.reset(.retain_capacity);
        const a = arena.allocator();
        var bits: Bitmap = undefined;
        const fill = 3 + rng.below(5);
        for (&bits) |*b| b.* = rng.below(8) < fill;
        if (cornerOnly(&bits)) continue;
        trials += 1;
        const t = randomTable(&rng);
        var want: std.ArrayList(Found) = .empty;
        defer want.deinit(gpa);
        const held = try reference(&bits, &t, &want);
        var layout: common.Layout = .{};
        defer layout.deinit();
        for (bits, 0..) |b, k| if (b) {
            const x: i64 = @intCast(k % side);
            const y: i64 = @intCast(k / side);
            try layout.rect("met1", x * cell, y * cell, (x + 1) * cell, (y + 1) * cell);
        };
        const rule = try ruleOf(a, &t);
        var r = try common.run(try std.mem.concat(a, u8, &.{ head, rule, "\n" }), &layout);
        defer r.deinit();
        const row = r.row("wt");
        try testing.expectEqual(.ran, row.outcome);
        var got: std.ArrayList(Found) = .empty;
        defer got.deinit(gpa);
        for (row.findings) |f| try got.append(gpa, .{ .x2 = 2 * f.at[0], .y2 = 2 * f.at[1], .measured = @intCast(f.measured.exact()), .limit = @intCast(f.limit.exact()) });
        std.mem.sortUnstable(Found, got.items, {}, lessFound);
        testing.expectEqualSlices(Found, want.items, got.items) catch |err| {
            std.debug.print("trial {d}: `{s}`\n", .{ trials, rule });
            return err;
        };
        try testing.expectEqual(held, row.examined);
        flagged += @intCast(want.items.len);
    }
    // The generator reaches flagged wires often, not by luck.
    try testing.expect(flagged > 100);
}
