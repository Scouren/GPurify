//! LEF58_AREA's exceptions on `area(L) >= a` (DRC-017, D22): which merged
//! figures `except_min_width`, `except_edge_length`, `except_min_size`,
//! `rect_width` and `except_rectangle` take out of the rule, and the
//! qualifiers refused by name (`mask`, `except_step`, `trim_layer`). Held to
//! hand-worked figures and to a bitmap reference: random figures drawn as
//! cells of a 20 nm grid, each exception applied to the cells by the
//! definition of docs/src/reference/drc/dimension.md (DRC-017): a figure
//! is its 4-connected cells, its area the cell count, a rectangle when the
//! cells fill their box, an edge a maximal run of cell sides between the
//! figure and the rest, and a `w` by `h` box fits when a block of
//! `ceil(w / 20)` by `ceil(h / 20)` cells lies in the figure. It shares no
//! code with the kernel, which merges polygons and erodes them.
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

/// The bitmap's cell side, and its side in cells.
const cell = 20;
const side = 6;

/// One random case's exceptions, each null or false when not stated.
const Except = struct {
    min_width: ?i64 = null,
    edge: ?i64 = null,
    edge_max: ?i64 = null,
    sizes: [2]?[2]i64 = .{ null, null },
    rect_width: ?i64 = null,
    rectangle: bool = false,
};

/// One finding of the bitmap reference or the rule: the figure (its
/// label in the bitmap) and the area measured.
const Found = struct { figure: u32, area: i128 };

/// Cells of a `side` by `side` bitmap, row-major, `true` drawn.
const Bitmap = [side * side]bool;

// ---- private ----

/// `area(met1; params) >= limit` over `layout`: the rule's findings, or
/// error.TestUnexpectedResult when the row did not run.
fn runArea(arena: std.mem.Allocator, params: []const u8, limit: []const u8, layout: *const common.Layout) !common.Run {
    const text = try std.fmt.allocPrint(arena, "{s}rule a area(met1{s}) >= {s}\n", .{ head, params, limit });
    return common.run(text, layout);
}

/// The rule's findings on rectangles `boxes`, as their areas, sorted.
fn flaggedAreas(params: []const u8, limit: []const u8, boxes: []const [4]i64, polys: []const []const [2]i64) ![]i128 {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var layout = try common.met1(boxes);
    defer layout.deinit();
    for (polys) |p| try layout.polygon("met1", p);
    var r = try runArea(arena.allocator(), params, limit, &layout);
    defer r.deinit();
    const row = r.row("a");
    if (row.outcome != .ran) return error.TestUnexpectedResult;
    const out = try gpa.alloc(i128, row.findings.len);
    for (out, row.findings) |*o, f| o.* = f.measured.exact();
    std.mem.sortUnstable(i128, out, {}, std.sort.asc(i128));
    return out;
}

fn expectAreas(want: []const i128, params: []const u8, limit: []const u8, boxes: []const [4]i64, polys: []const []const [2]i64) !void {
    const got = try flaggedAreas(params, limit, boxes, polys);
    defer gpa.free(got);
    try testing.expectEqualSlices(i128, want, got);
}

/// Compiles `rule`: the error and the parameter the diagnostic names, or
/// null for a deck that loads.
fn load(rule: []const u8) !?struct { anyerror, []const u8 } {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var strings: geom.StrTable = .empty;
    defer strings.deinit(gpa);
    var diag: check.deck.compile.Diag = .{};
    const text = try std.mem.concat(arena.allocator(), u8, &.{ head, "layer trim = gds(1, 0)\n", rule, "\n" });
    var deck = check.deck.compile.compile(gpa, arena.allocator(), text, try geom.Grid.init(1000), &strings, &diag) catch |err| {
        return .{ err, try gpa.dupe(u8, diag.rule.param) };
    };
    deck.deinit(gpa);
    return null;
}

fn at(b: *const Bitmap, x: i64, y: i64) bool {
    if (x < 0 or y < 0 or x >= side or y >= side) return false;
    return b[@intCast(y * side + x)];
}

/// Whether two drawn cells touch only at a corner somewhere: such a pair
/// is one figure or two depending on how a merge reads the shared point,
/// so the generator leaves it out.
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

/// 4-connected labels into `label` (maxInt for empty cells); the count.
fn labelFigures(b: *const Bitmap, label: *[side * side]u32) u32 {
    @memset(label, std.math.maxInt(u32));
    var n: u32 = 0;
    var stack: [side * side]u32 = undefined;
    for (0..side * side) |start| {
        if (!b[start] or label[start] != std.math.maxInt(u32)) continue;
        var top: usize = 1;
        stack[0] = @intCast(start);
        label[start] = n;
        while (top > 0) {
            top -= 1;
            const k = stack[top];
            const x: i64 = k % side;
            const y: i64 = k / side;
            for ([4][2]i64{ .{ 1, 0 }, .{ -1, 0 }, .{ 0, 1 }, .{ 0, -1 } }) |d| {
                const nx = x + d[0];
                const ny = y + d[1];
                if (!at(b, nx, ny)) continue;
                const m: usize = @intCast(ny * side + nx);
                if (label[m] != std.math.maxInt(u32)) continue;
                label[m] = n;
                stack[top] = @intCast(m);
                top += 1;
            }
        }
        n += 1;
    }
    return n;
}

fn inFigure(label: *const [side * side]u32, f: u32, x: i64, y: i64) bool {
    if (x < 0 or y < 0 or x >= side or y >= side) return false;
    return label[@intCast(y * side + x)] == f;
}

/// Whether a block of `bw` by `bh` cells lies in figure `f`.
fn blockFits(label: *const [side * side]u32, f: u32, bw: i64, bh: i64) bool {
    var y: i64 = 0;
    while (y + bh <= side) : (y += 1) {
        var x: i64 = 0;
        while (x + bw <= side) : (x += 1) {
            var all = true;
            for (0..@intCast(bh)) |dy| for (0..@intCast(bw)) |dx| {
                if (!inFigure(label, f, x + @as(i64, @intCast(dx)), y + @as(i64, @intCast(dy)))) all = false;
            };
            if (all) return true;
        }
    }
    return false;
}

/// Whether a maximal run of figure `f`'s boundary, cell sides between
/// the figure and the rest along one grid line, has a length (in nm) in
/// `[least, most]`.
fn edgeRunWithin(label: *const [side * side]u32, f: u32, least: i64, most: i64) bool {
    // Horizontal lines y between cell rows y-1 and y, then vertical ones;
    // a run continues while the same side of the line is in the figure.
    for (0..2) |axis| for (0..side + 1) |line_u| {
        const line: i64 = @intCast(line_u);
        var run: i64 = 0;
        var run_below = false;
        for (0..side + 1) |pos_u| {
            const pos: i64 = @intCast(pos_u);
            const lo = if (axis == 0) inFigure(label, f, pos, line - 1) else inFigure(label, f, line - 1, pos);
            const hi = if (axis == 0) inFigure(label, f, pos, line) else inFigure(label, f, line, pos);
            const boundary = pos < side and lo != hi;
            if (boundary and run > 0 and lo == run_below) {
                run += 1;
                continue;
            }
            if (run > 0 and least <= run * cell and run * cell <= most) return true;
            run = if (boundary) 1 else 0;
            run_below = lo;
        }
    };
    return false;
}

fn ceilCells(nm: i64) i64 {
    return @divFloor(nm + cell - 1, cell);
}

/// The bitmap reference: each figure below `limit` no stated exception
/// covers, by label; and the count of figures held.
fn reference(label: *const [side * side]u32, n: u32, limit: i128, e: Except, out: *std.ArrayList(Found)) !u64 {
    var held: u64 = 0;
    for (0..n) |fu| {
        const f: u32 = @intCast(fu);
        var cells: i64 = 0;
        var box = [4]i64{ side, side, -1, -1 };
        for (0..side * side) |k| if (label[k] == f) {
            cells += 1;
            const x: i64 = @intCast(k % side);
            const y: i64 = @intCast(k / side);
            box = .{ @min(box[0], x), @min(box[1], y), @max(box[2], x), @max(box[3], y) };
        };
        const bw = box[2] - box[0] + 1;
        const bh = box[3] - box[1] + 1;
        const is_rect = cells == bw * bh;
        var exempt = false;
        if (is_rect and e.rectangle) exempt = true;
        if (is_rect) if (e.rect_width) |w| if (@min(bw, bh) * cell > w) {
            exempt = true;
        };
        if (e.edge) |least| if (edgeRunWithin(label, f, least, e.edge_max orelse std.math.maxInt(i64))) {
            exempt = true;
        };
        if (e.min_width) |w| if (!blockFits(label, f, ceilCells(w), ceilCells(w))) {
            exempt = true;
        };
        for (e.sizes) |size| if (size) |k| {
            if (blockFits(label, f, ceilCells(k[0]), ceilCells(k[1])) or blockFits(label, f, ceilCells(k[1]), ceilCells(k[0]))) exempt = true;
        };
        if (exempt) continue;
        held += 1;
        const area: i128 = @as(i128, cells) * cell * cell;
        if (area < limit) try out.append(gpa, .{ .figure = f, .area = area });
    }
    return held;
}

/// The deck parameters stating `e`.
fn paramsOf(a: std.mem.Allocator, e: Except) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    if (e.min_width) |w| try out.print(a, ", except_min_width: {d}nm", .{w});
    if (e.edge) |w| try out.print(a, ", except_edge_length: {d}nm", .{w});
    if (e.edge_max) |w| try out.print(a, ", except_edge_length_max: {d}nm", .{w});
    if (e.sizes[0]) |k0| {
        try out.print(a, ", except_min_size: [{d}nm x {d}nm", .{ k0[0], k0[1] });
        if (e.sizes[1]) |k1| try out.print(a, ", {d}nm x {d}nm", .{ k1[0], k1[1] });
        try out.appendSlice(a, "]");
    }
    if (e.rect_width) |w| try out.print(a, ", rect_width: {d}nm", .{w});
    if (e.rectangle) try out.appendSlice(a, ", except_rectangle: true");
    return if (out.items.len == 0) "" else try std.fmt.allocPrint(a, ";{s}", .{out.items[1..]});
}

fn lessFound(_: void, a: Found, b: Found) bool {
    return a.figure < b.figure;
}

fn randomExcept(rng: *Rng) Except {
    const lengths = [_]i64{ 20, 30, 40, 50, 60, 80 };
    var e: Except = .{};
    if (rng.below(2) == 0) e.min_width = lengths[rng.below(lengths.len)];
    if (rng.below(2) == 0) {
        e.edge = lengths[rng.below(lengths.len)] + 20;
        if (rng.below(2) == 0) e.edge_max = e.edge.? + @as(i64, @intCast(rng.below(3))) * 20;
    }
    if (rng.below(2) == 0) {
        e.sizes[0] = .{ lengths[rng.below(lengths.len)], lengths[rng.below(lengths.len)] };
        if (rng.below(2) == 0) e.sizes[1] = .{ lengths[rng.below(lengths.len)], lengths[rng.below(lengths.len)] };
    }
    if (rng.below(3) == 0) e.rect_width = lengths[rng.below(lengths.len)];
    e.rectangle = rng.below(4) == 0;
    return e;
}

// ---- tests ----

test "except_min_width exempts a figure no square of the width fits in" {
    // Oracle: hand-worked (DRC-017's reading of EXCEPTMINWIDTH). A 50 x 400
    // bar (20 000 nm2) holds no 100 square; a 100 x 150 block (15 000)
    // holds one exactly, so only the block is short of 30 000.
    const boxes = [_][4]i64{ .{ 0, 0, 50, 400 }, .{ 1000, 0, 1100, 150 } };
    try expectAreas(&.{ 15_000, 20_000 }, "", "30000nm2", &boxes, &.{});
    try expectAreas(&.{15_000}, "; except_min_width: 100nm", "30000nm2", &boxes, &.{});
    try expectAreas(&.{}, "; except_min_width: 101nm", "30000nm2", &boxes, &.{});
}

test "except_edge_length exempts a figure with an edge in the stated range" {
    // Oracle: hand-worked (DRC-017's reading of EXCEPTEDGELENGTH). Edges:
    // 50 x 300 has a 300 edge, 50 x 400 a 400 edge, 100 x 200 none above
    // 200; the L of 50 x 350 and 50 x 50 has a 350 outer edge.
    const boxes = [_][4]i64{ .{ 0, 0, 50, 300 }, .{ 1000, 0, 1050, 400 }, .{ 2000, 0, 2100, 200 } };
    const ell = [_][2]i64{ .{ 3000, 0 }, .{ 3100, 0 }, .{ 3100, 50 }, .{ 3050, 50 }, .{ 3050, 350 }, .{ 3000, 350 } };
    try expectAreas(&.{ 15_000, 20_000, 20_000, 20_000 }, "", "30000nm2", &boxes, &.{&ell});
    try expectAreas(&.{20_000}, "; except_edge_length: 300nm", "30000nm2", &boxes, &.{&ell});
    try expectAreas(&.{ 20_000, 20_000 }, "; except_edge_length: 300nm, except_edge_length_max: 350nm", "30000nm2", &boxes, &.{&ell});
}

test "except_min_size exempts a figure a stated box fits in, either way round" {
    // Oracle: hand-worked (DRC-017's reading of EXCEPTMINSIZE). 100 x 200
    // and 200 x 100 each hold the 100 by 200 box; 150 x 150 holds neither
    // way round, nor does 90 x 300.
    const boxes = [_][4]i64{ .{ 0, 0, 100, 200 }, .{ 1000, 0, 1200, 100 }, .{ 2000, 0, 2150, 150 }, .{ 3000, 0, 3090, 300 } };
    try expectAreas(&.{ 20_000, 20_000, 22_500, 27_000 }, "", "30000nm2", &boxes, &.{});
    try expectAreas(&.{ 22_500, 27_000 }, "; except_min_size: [100nm x 200nm]", "30000nm2", &boxes, &.{});
    try expectAreas(&.{27_000}, "; except_min_size: [100nm x 200nm, 150nm x 150nm]", "30000nm2", &boxes, &.{});
}

test "rect_width and except_rectangle read rectangles only" {
    // Oracle: hand-worked (DRC-017's readings of RECTWIDTH and
    // EXCEPTRECTANGLE). The 150 x 200 rectangle is wider than 100, the
    // 100 x 200 one is not; the L (15 000) is no rectangle, so neither
    // exception takes it.
    const boxes = [_][4]i64{ .{ 0, 0, 150, 200 }, .{ 1000, 0, 1100, 200 } };
    const ell = [_][2]i64{ .{ 3000, 0 }, .{ 3200, 0 }, .{ 3200, 50 }, .{ 3050, 50 }, .{ 3050, 150 }, .{ 3000, 150 } };
    try expectAreas(&.{ 15_000, 20_000, 30_000 }, "", "40000nm2", &boxes, &.{&ell});
    try expectAreas(&.{ 15_000, 20_000 }, "; rect_width: 100nm", "40000nm2", &boxes, &.{&ell});
    try expectAreas(&.{15_000}, "; except_rectangle: true", "40000nm2", &boxes, &.{&ell});
    try expectAreas(&.{ 15_000, 20_000, 30_000 }, "; except_rectangle: false", "40000nm2", &boxes, &.{&ell});
}

test "mask, except_step and trim_layer are refused by name; a lone maximum names its minimum" {
    // Oracle: the kind's contract (DRC-017): no mask colours, no public
    // definition of EXCEPTSTEP, no trim-layer overlap are read, so each
    // condition, stated, must refuse the row and not load as if absent.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    for ([_]struct { []const u8, anyerror, []const u8 }{
        .{ "rule a area(met1; mask: 2) >= 100nm2", error.NeedsMasks, "mask" },
        .{ "rule a area(met1; except_step: 100nm x 50nm) >= 100nm2", error.UndefinedCondition, "except_step" },
        .{ "rule a area(met1; trim_layer: trim) >= 100nm2", error.UndefinedCondition, "trim_layer" },
        .{ "rule a area(met1; except_edge_length_max: 100nm) >= 100nm2", error.MissingParam, "except_edge_length" },
    }) |cs| {
        const got = (try load(cs[0])) orelse return error.TestExpectedRefusal;
        defer gpa.free(got[1]);
        try testing.expectEqual(cs[1], got[0]);
        try testing.expectEqualStrings(cs[2], got[1]);
    }
    try testing.expectEqual(null, try load("rule a area(met1; mask: none, except_step: none, trim_layer: none) >= 100nm2"));
    const flipped = (try load("rule a area(met1; except_edge_length: 200nm, except_edge_length_max: 100nm) >= 100nm2")) orelse return error.TestExpectedRefusal;
    defer gpa.free(flipped[1]);
    try testing.expectEqual(error.NonPositiveLimit, flipped[0]);
}

test "a width exception on a slanted layer is refused, not read" {
    // Oracle: the kind's contract (DRC-017): what fits inside a figure
    // with a slanted edge is not read, so the row is refused rather than
    // holding or freeing the triangle.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var layout: common.Layout = .{};
    defer layout.deinit();
    try layout.polygon("met1", &.{ .{ 0, 0 }, .{ 200, 0 }, .{ 0, 200 } });
    var r = try runArea(arena.allocator(), "; except_min_width: 100nm", "30000nm2", &layout);
    defer r.deinit();
    try testing.expect(r.row("a").outcome != .ran);
    var plain = try runArea(arena.allocator(), "; except_edge_length: 200nm", "30000nm2", &layout);
    defer plain.deinit();
    try testing.expectEqual(.ran, plain.row("a").outcome);
    try testing.expectEqual(0, plain.row("a").findings.len);
}

test "random cell figures: the rule's findings are the bitmap reference's" {
    // Oracle: bitmap reference (header): each exception applied cell by
    // cell, figure by figure, compared finding by finding through the
    // cell each finding's point lies in, and the held-figure count.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var rng: Rng = .init(0xa4ea_0017);
    var trials: u32 = 0;
    var flagged: u32 = 0;
    var exempted: u32 = 0;
    var attempts: u32 = 0;
    while (trials < 300) : (attempts += 1) {
        if (attempts >= 3000) return error.TestTooFewLayouts;
        _ = arena.reset(.retain_capacity);
        const a = arena.allocator();
        var bits: Bitmap = undefined;
        const fill = 3 + rng.below(4);
        for (&bits) |*b| b.* = rng.below(8) < fill;
        if (cornerOnly(&bits)) continue;
        trials += 1;
        var label: [side * side]u32 = undefined;
        const n = labelFigures(&bits, &label);
        const e = randomExcept(&rng);
        const limit: i128 = @as(i128, @intCast(1 + rng.below(14))) * cell * cell;
        var want: std.ArrayList(Found) = .empty;
        defer want.deinit(gpa);
        const held = try reference(&label, n, limit, e, &want);
        var layout: common.Layout = .{};
        defer layout.deinit();
        for (bits, 0..) |b, k| if (b) {
            const x: i64 = @intCast(k % side);
            const y: i64 = @intCast(k / side);
            try layout.rect("met1", x * cell, y * cell, (x + 1) * cell, (y + 1) * cell);
        };
        var r = try runArea(a, try paramsOf(a, e), try std.fmt.allocPrint(a, "{d}nm2", .{limit}), &layout);
        defer r.deinit();
        const row = r.row("a");
        try testing.expectEqual(.ran, row.outcome);
        var got: std.ArrayList(Found) = .empty;
        defer got.deinit(gpa);
        for (row.findings) |f| {
            const x = @divFloor(f.at[0], cell);
            const y = @divFloor(f.at[1], cell);
            try testing.expect(at(&bits, x, y));
            try got.append(gpa, .{ .figure = label[@intCast(y * side + x)], .area = f.measured.exact() });
        }
        std.mem.sortUnstable(Found, got.items, {}, lessFound);
        testing.expectEqualSlices(Found, want.items, got.items) catch |err| {
            std.debug.print("trial {d}: params `{s}` limit {d}\n", .{ trials, try paramsOf(a, e), limit });
            return err;
        };
        try testing.expectEqual(held, row.examined);
        flagged += @intCast(want.items.len);
        exempted += n - @as(u32, @intCast(held));
    }
    // The generator reaches both outcomes often, not by luck.
    try testing.expect(flagged > 100);
    try testing.expect(exempted > 100);
}
