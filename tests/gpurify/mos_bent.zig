//! A MOS's `w` and `l` read off its gate's box when a diffusion bends round
//! the gate (catalog LVS-060): the current's axis is the one whose two sides
//! the source and drain lie against, wherever the diffusion's bulk sits.
//! Each transistor is a straight gate drawn at the origin, current along x,
//! its source and drain leaving it straight, in an L (one arm past a gate's
//! end), or in a U (that arm turned back over the gate's end), then moved by
//! one of the eight grid symmetries to its place in a row of them. A gate
//! that is itself bent, or wrapped at its end, has no `w` and `l` from its
//! box, only by its edges. The same
//! GDS is read by GPurify (the deck below) and by KLayout's
//! `DeviceExtractorMOS4Transistor`, transistors paired by their place in the
//! row.
//!
//! Contents: tests only.

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const testing = std.testing;
const geom = @import("geom");
const gpurify = @import("gpurify");
const testgen = @import("testgen");
const oracle = testgen.oracle;
const gpa = testing.allocator;
const io = testing.io;

const deck =
    \\grid 1nm
    \\layer diff = gds(1, 0)
    \\layer poly = gds(2, 0)
    \\layer well = gds(3, 0)
    \\layer gate = diff and poly
    \\layer sd = diff not poly
    \\connect conductors [sd, poly, well]
    \\connect touch_within_layer
    \\device mos gate model "nfet" terminals [poly, sd, sd, well]{s}
    \\
;

const klayout_script =
    \\import pya
    \\ly = pya.Layout()
    \\ly.read("bent.gds")
    \\top = ly.top_cell()
    \\l2n = pya.LayoutToNetlist(pya.RecursiveShapeIterator(ly, top, []))
    \\rdiff = l2n.make_layer(ly.layer(1, 0), "diff")
    \\rpoly = l2n.make_layer(ly.layer(2, 0), "poly")
    \\rwell = l2n.make_layer(ly.layer(3, 0), "well")
    \\rgate = rdiff & rpoly
    \\rsd = rdiff - rgate
    \\ex = pya.DeviceExtractorMOS4Transistor("NMOS")
    \\l2n.extract_devices(ex, {"SD": rsd, "G": rgate, "P": rpoly, "W": rwell})
    \\for r in (rsd, rpoly, rwell):
    \\    l2n.connect(r)
    \\l2n.extract_netlist()
    \\for c in l2n.netlist().each_circuit():
    \\    for d in c.each_device():
    \\        print("DEV %d %.17g %.17g" % (round(d.trans.disp.x * 2000), d.parameter("W") * 1000, d.parameter("L") * 1000))
    \\
;

const Box = [4]i32;
/// A box on a GDS layer.
const Placed = struct { u16, Box };
/// A grid symmetry: `x' = a x + b y`, `y' = c x + d y`.
const Sym = [4]i32;

const symmetries = [8]Sym{
    .{ 1, 0, 0, 1 },  .{ 0, -1, 1, 0 }, .{ -1, 0, 0, -1 }, .{ 0, 1, -1, 0 },
    .{ -1, 0, 0, 1 }, .{ 1, 0, 0, -1 }, .{ 0, 1, 1, 0 },   .{ 0, -1, -1, 0 },
};

/// One side's diffusion: it runs `reach` out from the gate at the gate's
/// full width, and past the gate's upper (`up`) or lower end by `past`, an
/// arm kept `clear` of the gate's line; `hook` turns that arm back over the
/// gate's end so far beyond the line, 0 for none.
const Side = struct { reach: i32, up: bool = true, past: i32 = 0, clear: i32 = 0, hook: i32 = 0 };

/// A transistor drawn `w` by `l`, its source on the left.
const Fet = struct { w: i32, l: i32, source: Side, drain: Side, sym: Sym };

/// The gate line's run past the diffusion, and an arm's thickness.
const overhang = 60;
const thick = 100;
/// No transistor leaves the square of this half side about its origin, so
/// the row's places never meet.
const half = 9000;

/// A drawing's rectangles, `(layer, datatype, box)`.
const Drawing = std.ArrayList(std.meta.Child(@FieldType(testgen.gds.Structure, "rects")));

/// `w`, `l` in nm by the transistor's place in the row.
const Sized = std.AutoArrayHashMapUnmanaged(i64, [2]f64);

/// A gate 150 thick that is no straight strip between two sides, with the
/// `w` and `l` its edges give.
const Bent = struct { name: []const u8, diffusion: []const Box, poly: []const Box, w: f64, l: f64 };

/// By hand, `w` the mean of the gate's edge along its source and along its
/// drain, `l` its area over `w`:
/// L (800 + 800 + 650 + 650) / 2, 217500 nm2; U (700 + 800 + 700 + 550 +
/// 500 + 550) / 2, 285000 nm2; step (500 + 300 + 500 + 350 + 300 + 650) / 2,
/// 195000 nm2; ring (4 x 700 + 4 x 400) / 2, 330000 nm2; and a straight gate
/// 600 wide whose source wraps its end for 100, (700 + 600) / 2, 90000 nm2.
const bent_gates = [_]Bent{
    .{ .name = "L", .diffusion = &.{.{ -400, -400, 1000, 1000 }}, .poly = &.{ .{ 200, 200, 350, 1060 }, .{ 200, 200, 1060, 350 } }, .w = 1450, .l = 150 },
    .{ .name = "U", .diffusion = &.{.{ -400, -400, 1200, 700 }}, .poly = &.{ .{ 0, 0, 150, 760 }, .{ 0, 0, 800, 150 }, .{ 650, 0, 800, 760 } }, .w = 1900, .l = 150 },
    .{ .name = "step", .diffusion = &.{.{ 0, -400, 1000, 850 }}, .poly = &.{ .{ -60, 0, 500, 150 }, .{ 350, 0, 500, 450 }, .{ 350, 300, 1060, 450 } }, .w = 1300, .l = 150 },
    .{ .name = "ring", .diffusion = &.{.{ -400, -400, 1100, 1100 }}, .poly = &.{ .{ 0, 0, 700, 150 }, .{ 0, 550, 700, 700 }, .{ 0, 0, 150, 700 }, .{ 550, 0, 700, 700 } }, .w = 2200, .l = 150 },
    .{ .name = "wrapped", .diffusion = &.{ .{ -400, 0, 500, 600 }, .{ -400, -300, 100, 0 } }, .poly = &.{.{ 0, 0, 150, 660 }}, .w = 650, .l = 90000.0 / 650.0 },
};

// ---- private ----

/// Draws `f` at place `k` of the row and notes its gate and size in `want`.
fn draw(a: Allocator, f: Fet, k: usize, out: *Drawing, want: *Sized) !void {
    const at: i32 = @intCast(k * 2 * half);
    try push(a, out, f.sym, at, 1, .{ -f.source.reach, 0, f.l + f.drain.reach, f.w });
    try push(a, out, f.sym, at, 2, .{ 0, -overhang, f.l, f.w + overhang });
    for ([2]Side{ f.source, f.drain }, [2]bool{ true, false }) |s, left| {
        if (s.past == 0) continue;
        assert(s.past > overhang + thick and s.clear < s.reach);
        // Drawn for a source and an upper arm, then mirrored in place.
        for ([2]Box{
            .{ -s.reach, 0, -s.clear, f.w + s.past },
            .{ -s.reach, f.w + s.past - thick, s.hook, f.w + s.past },
        }, 0..) |b, i| {
            if (i == 1 and s.hook == 0) continue;
            const m: Box = if (left) b else .{ f.l - b[2], b[1], f.l - b[0], b[3] };
            const placed: Box = if (s.up) m else .{ m[0], f.w - m[3], m[2], f.w - m[1] };
            try push(a, out, f.sym, at, 1, placed);
        }
    }
    try push(a, out, symmetries[0], at, 3, .{ 10 - half, 10 - half, half - 10, half - 10 });
    const g = moved(f.sym, at, .{ 0, 0, f.l, f.w });
    try want.putNoClobber(a, placeOf(@as(i64, g[0]) + g[2]), .{ @floatFromInt(f.w), @floatFromInt(f.l) });
}

fn push(a: Allocator, out: *Drawing, sym: Sym, at: i32, layer: u16, b: Box) !void {
    const m = moved(sym, at, b);
    assert(m[0] > at - half and m[2] < at + half and m[1] > -half and m[3] < half);
    try out.append(a, .{ layer, 0, m });
}

fn moved(s: Sym, at: i32, b: Box) Box {
    const xs = [2]i32{ s[0] * b[0] + s[1] * b[1] + at, s[0] * b[2] + s[1] * b[3] + at };
    const ys = [2]i32{ s[2] * b[0] + s[3] * b[1], s[2] * b[2] + s[3] * b[3] };
    return .{ @min(xs[0], xs[1]), @min(ys[0], ys[1]), @max(xs[0], xs[1]), @max(ys[0], ys[1]) };
}

/// The place in the row of the gate centred at `x2 / 2`.
fn placeOf(x2: i64) i64 {
    return @divFloor(x2 + 2 * half, 4 * half);
}

/// GPurify's sizes of `bent.gds` in `dir`, `how` the device line's `measure`.
fn ours(a: Allocator, dir: std.Io.Dir, comptime how: []const u8) !Sized {
    try dir.writeFile(io, .{ .sub_path = "bent.deck", .data = std.fmt.comptimePrint(deck, .{how}) });
    var strings: geom.StrTable = .empty;
    var ldiag: gpurify.LoadDiagnostic = .{};
    const die = try gpurify.loadDie(gpa, a, io, dir, "bent.gds", "bent.deck", &strings, &ldiag);
    var ediag: gpurify.ExtractDiagnostic = .none;
    const extracted = try gpurify.extractLayout(gpa, a, &die.store, &die.deck.deck, &die.provenance, &ediag);
    const d = &extracted.devices;
    var out: Sized = .empty;
    for (0..d.len()) |k| {
        var size: [2]f64 = @splat(std.math.nan(f64));
        const p = d.paramsOf(@fromBackingInt(@intCast(k)));
        for (p.names, p.measures) |name, m| {
            const v: *f64 = switch (name) {
                .width => &size[0],
                .length => &size[1],
                else => continue,
            };
            v.* = switch (m) {
                .length => |x| @floatFromInt(x),
                .length_ratio => |r| @as(f64, @floatFromInt(r.num)) / @as(f64, @floatFromInt(r.den)),
                .area, .count, .area_share, .length_share => return error.TestMeasureKind,
            };
        }
        const b = die.store.polyBbox(d.marker.items[k]);
        try out.putNoClobber(a, placeOf(@as(i64, b.xlo) + b.xhi), size);
    }
    return out;
}

fn klayout(a: Allocator, dir: std.Io.Dir) !Sized {
    try dir.writeFile(io, .{ .sub_path = "bent.py", .data = klayout_script });
    var diag: oracle.Diagnostic = .{};
    const text = try oracle.run(a, io, dir, &.{ "klayout", "-b", "-r", "bent.py" }, 120, &diag);
    var out: Sized = .empty;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        if (!std.mem.startsWith(u8, line, "DEV ")) continue;
        var f = std.mem.tokenizeScalar(u8, line[4..], ' ');
        const x = try std.fmt.parseInt(i64, f.next().?, 10);
        try out.putNoClobber(a, placeOf(x), .{ try std.fmt.parseFloat(f64, f.next().?), try std.fmt.parseFloat(f64, f.next().?) });
    }
    return out;
}

/// Fails unless `got` sizes exactly the gates of `want`, each within 1 pm
/// (KLayout's values went through µm in floating point).
fn expectSizes(want: Sized, got: Sized) !void {
    var wrong: u32 = 0;
    for (want.keys(), want.values()) |at, w| {
        const g = got.get(at) orelse [2]f64{ std.math.nan(f64), std.math.nan(f64) };
        if (@abs(g[0] - w[0]) < 1e-3 and @abs(g[1] - w[1]) < 1e-3) continue;
        wrong += 1;
        if (wrong <= 5) std.debug.print("place {d}: want w {d} l {d}, got w {d} l {d}\n", .{ at, w[0], w[1], g[0], g[1] });
    }
    if (wrong != 0) std.debug.print("{d} of {d} wrong\n", .{ wrong, want.count() });
    try testing.expectEqual(@as(u32, 0), wrong);
    try testing.expectEqual(want.count(), got.count());
}

/// Writes the row of `fets` as `bent.gds` and returns the sizes drawn.
fn write(a: Allocator, dir: std.Io.Dir, fets: []const Fet) !Sized {
    var rects: Drawing = .empty;
    var want: Sized = .empty;
    for (fets, 0..) |f, k| try draw(a, f, k, &rects, &want);
    var bytes: std.ArrayList(u8) = .empty;
    try testgen.gds.writeLibrary(a, &.{.{ .name = "TOP", .rects = rects.items }}, &bytes);
    try dir.writeFile(io, .{ .sub_path = "bent.gds", .data = bytes.items });
    return want;
}

/// An L and a U, past a wide and past a long gate, on the source's side and
/// on the drain's, in every orientation.
fn byHand(a: Allocator) ![]Fet {
    var fets: std.ArrayList(Fet) = .empty;
    const straight: Side = .{ .reach = 300 };
    for ([2][2]i32{ .{ 650, 150 }, .{ 420, 1000 } }) |size| {
        for ([2]Side{ .{ .reach = 300, .past = 900 }, .{ .reach = 300, .past = 900, .hook = size[1] + 200 } }) |bent| for ([2]bool{ true, false }) |left| for (symmetries) |sym| {
            try fets.append(a, .{ .w = size[0], .l = size[1], .source = if (left) bent else straight, .drain = if (left) straight else bent, .sym = sym });
        };
    }
    return fets.items;
}

/// Random straight gates, longer than wide as often as not, each side
/// straight, an L or a U.
fn random(a: Allocator, seed: u64, n: usize) ![]Fet {
    var prng = std.Random.DefaultPrng.init(seed);
    const r = prng.random();
    const fets = try a.alloc(Fet, n);
    for (fets) |*f| {
        f.* = .{ .w = r.intRangeAtMost(i32, 100, 2000), .l = r.intRangeAtMost(i32, 100, 2000), .source = undefined, .drain = undefined, .sym = symmetries[r.uintLessThan(usize, 8)] };
        for ([2]*Side{ &f.source, &f.drain }) |s| {
            s.* = .{ .reach = r.intRangeAtMost(i32, 120, 1500), .up = r.boolean() };
            if (r.uintLessThan(u32, 4) == 0) continue;
            s.past = r.intRangeAtMost(i32, overhang + thick + 1, 4000);
            s.clear = r.intRangeAtMost(i32, 0, s.reach - 100);
            if (r.boolean()) s.hook = r.intRangeAtMost(i32, 1, f.l + 1500);
        }
        // Two arms past one end would join over it: the drain's goes past
        // the other, clear of the source's.
        f.drain.up = !f.source.up;
    }
    return fets;
}

/// Every bent gate in every orientation, one a place, and the sizes above.
fn writeBent(a: Allocator, dir: std.Io.Dir) !Sized {
    var rects: Drawing = .empty;
    var want: Sized = .empty;
    for (bent_gates, 0..) |g, i| for (symmetries, 0..) |sym, j| {
        const k = i * symmetries.len + j;
        const at: i32 = @intCast(k * 2 * half);
        for ([2]u16{ 1, 2 }, [2][]const Box{ g.diffusion, g.poly }) |layer, boxes| for (boxes) |b| try push(a, &rects, sym, at, layer, b);
        try push(a, &rects, symmetries[0], at, 3, .{ 10 - half, 10 - half, half - 10, half - 10 });
        try want.putNoClobber(a, @intCast(k), .{ g.w, g.l });
    };
    var bytes: std.ArrayList(u8) = .empty;
    try testgen.gds.writeLibrary(a, &.{.{ .name = "TOP", .rects = rects.items }}, &bytes);
    try dir.writeFile(io, .{ .sub_path = "bent.gds", .data = bytes.items });
    return want;
}

/// LVS of the L gate at the origin against a card of its edges' `w` and
/// `l`, `how` the device line's `measure`, `lines` appended to the deck:
/// whether it matched, and the undeclared parameters named as bent gates'.
fn compared(a: Allocator, dir: std.Io.Dir, how: []const u8, lines: []const u8) !struct { bool, u32, []const u8 } {
    const g = bent_gates[0];
    var rects: Drawing = .empty;
    for ([2]u16{ 1, 2 }, [2][]const Box{ g.diffusion, g.poly }) |layer, boxes| for (boxes) |b| try push(a, &rects, symmetries[0], 0, layer, b);
    try push(a, &rects, symmetries[0], 0, 3, .{ -900, -900, 1500, 1500 });
    var bytes: std.ArrayList(u8) = .empty;
    try testgen.gds.writeLibrary(a, &.{.{ .name = "TOP", .rects = rects.items }}, &bytes);
    try dir.writeFile(io, .{ .sub_path = "bent.gds", .data = bytes.items });
    const text = try std.mem.replaceOwned(u8, a, deck, "{s}", how);
    try dir.writeFile(io, .{ .sub_path = "bent.deck", .data = try std.mem.concat(a, u8, &.{ text, "lvs tolerance default relative 1%\n", lines }) });
    try dir.writeFile(io, .{ .sub_path = "bent.spice", .data = ".subckt TOP\nM0 d g s b nfet w=1450n l=150n\n.ends\n" });
    var diag: gpurify.RunDiagnostic = .{};
    const r = try gpurify.run(gpa, a, io, dir, .{ .layout = "bent.gds", .deck = "bent.deck", .reference = &.{"bent.spice"} }, .{ .checks = .{ .lvs = true } }, &.{}, &diag);
    var out: std.Io.Writer.Allocating = .init(a);
    const by_cell = std.mem.find(u8, lines, "hierarchical") != null;
    const traced = if (by_cell) &r.outputs.lvs_cells.?.traced[0] else &r.outputs.lvs.?;
    try gpurify.@"export".text.writeViolations(&out.writer, &r.loaded.strings, &r.loaded.deck.deck.layers, r.loaded.grid, &r.outputs.violations, &r.outputs.waived);
    var named: u32 = 0;
    for (traced.found.items) |d| named += @intFromBool(d == .undeclared_param and d.undeclared_param.bent_gate);
    return .{ traced.verdict == .match, named, out.written() };
}

test "a bent, stepped, ring or end-wrapped gate has a w and l by its edges and none by its box" {
    // Oracle: by hand (`bent_gates`): no box holds such a channel, so the
    // box gives no number; the edges' means and the area over them are
    // KLayout's too (compared below).
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const want = try writeBent(a, tmp.dir);
    try expectSizes(want, try ours(a, tmp.dir, " measure edges"));
    const boxed = try ours(a, tmp.dir, "");
    try testing.expectEqual(want.count(), boxed.count());
    for (boxed.keys(), boxed.values()) |at, size| {
        if (std.math.isNan(size[0]) and std.math.isNan(size[1])) continue;
        std.debug.print("{s}, orientation {d}: w {d} l {d} from a box\n", .{ bent_gates[@intCast(@divFloor(at, 8))].name, @mod(at, 8), size[0], size[1] });
        return error.TestSizedByBox;
    }
}

test "LVS of an L gate says the gate is no rectangle and `measure edges` is the way out, which then matches" {
    // Oracle: by hand, the card states the L's own w and l (`bent_gates`):
    // measured by its edges it matches; by its box each of the two is
    // undeclared, the sentence naming the cause and the remedy, compared
    // flat or cell by cell.
    for ([2][]const u8{ "", "lvs hierarchical\n" }) |lines| {
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        const a = arena.allocator();
        var tmp = testing.tmpDir(.{});
        defer tmp.cleanup();
        const boxed = try compared(a, tmp.dir, "", lines);
        try testing.expect(!boxed[0]);
        try testing.expectEqual(2, boxed[1]);
        for ([2][]const u8{ "not a rectangle", "put `measure edges`" }) |part| try testing.expectEqual(2, std.mem.count(u8, boxed[2], part));
        const edges = try compared(a, tmp.dir, " measure edges", lines);
        try testing.expect(edges[0]);
    }
}

test "a bent gate drawn in a child cell compared inside its parent is named, and the plain gate beside it is not" {
    // Oracle: by hand. The parent holds a plain gate, its child a finned
    // one, then the L gate, so no gate of the child has the same place in
    // the parent's graph as in the child, and reading the parent's place in
    // the child takes one for the other. The L's `w` and `l` are undeclared
    // for its bend; the finned gate's `w` for its fins, a straight gate that
    // must not read as bent. The child reaches its parent's graph either
    // way: flattened into it by the deck, or cut out of the reference.
    const l_gate = bent_gates[0];
    const child_shapes = [_]Placed{ .{ 1, .{ -400, 0, 550, 600 } }, .{ 5, .{ -400, 0, 550, 600 } }, .{ 2, .{ 0, -overhang, 150, 600 + overhang } }, .{ 6, .{ -400, 100, 550, 120 } }, .{ 6, .{ -400, 300, 550, 320 } } };
    const cards = [2][]const u8{
        ".subckt CELL d g s b e h f\nMF e h f b ffet w=600n l=150n\nML d g s b nfet w=1450n l=150n\n.ends\n.subckt TOP\nMS d1 g1 s1 b1 nfet w=600n l=150n\nXC d g s b e h f CELL\n.ends\n",
        ".subckt TOP\nMS d1 g1 s1 b1 nfet w=600n l=150n\nMF e h f b ffet w=600n l=150n\nML d g s b nfet w=1450n l=150n\n.ends\n",
    };
    for (cards, [2][]const u8{ "lvs flatten_inside \"TOP\"\n", "" }) |reference, how| {
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        const a = arena.allocator();
        var tmp = testing.tmpDir(.{});
        defer tmp.cleanup();
        var child: Drawing = .empty;
        for (child_shapes) |c| try push(a, &child, symmetries[0], 0, c[0], c[1]);
        for ([2]u16{ 1, 2 }, [2][]const Box{ l_gate.diffusion, l_gate.poly }) |layer, boxes| for (boxes) |b| try push(a, &child, symmetries[0], 2 * half, layer, b);
        var top: Drawing = .empty;
        // Each cell its own well, apart: a terminal's layer touching across
        // the two cells has the child extracted in the parent, where a gate
        // has one place only.
        try child.append(a, .{ 3, 0, .{ -half, -half, 3 * half, half } });
        try push(a, &top, symmetries[0], -2 * half, 1, .{ -400, 0, 550, 600 });
        try push(a, &top, symmetries[0], -2 * half, 2, .{ 0, -overhang, 150, 600 + overhang });
        try top.append(a, .{ 3, 0, .{ -3 * half, -half, -half - 1000, half } });
        var bytes: std.ArrayList(u8) = .empty;
        try testgen.gds.writeLibrary(a, &.{ .{ .name = "TOP", .rects = top.items, .refs = &.{.{ .cell = "CELL" }} }, .{ .name = "CELL", .rects = child.items } }, &bytes);
        const dir = tmp.dir;
        try dir.writeFile(io, .{ .sub_path = "bent.gds", .data = bytes.items });
        // The finned model's line first: its devices come before the L.
        const plain = "device mos gate model \"nfet\"";
        const base = try std.mem.replaceOwned(u8, a, deck, "{s}", "");
        const finned = "layer finned = gds(5, 0)\nlayer fin = gds(6, 0)\nlayer fgate = gate and finned\nlayer ngate = gate not finned\ndevice mos fgate model \"ffet\" terminals [poly, sd, sd, well] fins fin\ndevice mos ngate model \"nfet\"";
        const text = try std.mem.replaceOwned(u8, a, base, plain, finned);
        try testing.expect(text.len > base.len);
        try dir.writeFile(io, .{ .sub_path = "bent.deck", .data = try std.mem.concat(a, u8, &.{ text, "lvs tolerance default relative 1%\nlvs hierarchical\n", how }) });
        try dir.writeFile(io, .{ .sub_path = "bent.spice", .data = reference });
        var diag: gpurify.RunDiagnostic = .{};
        const r = try gpurify.run(gpa, a, io, dir, .{ .layout = "bent.gds", .deck = "bent.deck", .reference = &.{"bent.spice"} }, .{ .checks = .{ .lvs = true } }, &.{}, &diag);
        const cells = r.outputs.lvs_cells.?;
        try testing.expectEqual(1, cells.traced.len);
        const traced = &cells.traced[0];
        const from = &cells.layout[0];
        try testing.expect(from.origin_cell.items[0] != from.origin_cell.items[1]);
        try testing.expect(from.origin_row.items[1] != 1);
        // `[bent, blamed]` counts of `nfet` and `ffet`, by the reference.
        var nfet: [2]u32 = @splat(0);
        var ffet: [2]u32 = @splat(0);
        for (traced.found.items) |d| {
            if (d != .undeclared_param) return error.TestUnexpectedResult;
            const u = d.undeclared_param;
            const model = r.loaded.strings.resolve(cells.reference[0].g.device_model.items[traced.referenceRowsOf(u.ref_device)[0]]);
            const of = if (std.mem.eql(u8, model, "ffet")) &ffet else &nfet;
            of[@intFromBool(!u.bent_gate)] += 1;
        }
        try testing.expectEqual([2]u32{ 2, 0 }, nfet);
        try testing.expectEqual([2]u32{ 0, 1 }, ffet);
    }
}

test "w and l of a gate whose diffusion is an L or a U on either side, in the eight orientations" {
    // Oracle: by hand, the gate is drawn 650 wide and 150 long (and 420 by
    // 1000, longer than wide); its diffusions' arms carry no current across
    // it. KLayout agrees (the comparison below draws these too).
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const want = try write(a, tmp.dir, try byHand(a));
    try testing.expectEqual(@as(usize, 2 * 4 * 8), want.count());
    try expectSizes(want, try ours(a, tmp.dir, ""));
    try expectSizes(want, try ours(a, tmp.dir, " measure edges"));
}

test "w and l of random gates between random bent diffusions are the drawn ones" {
    // Oracle: by construction, each gate's drawn w and l (random above).
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const want = try write(a, tmp.dir, try random(a, 0x62656e74, 300));
    try expectSizes(want, try ours(a, tmp.dir, ""));
    try expectSizes(want, try ours(a, tmp.dir, " measure edges"));
}

test "w and l of bent diffusions agree with KLayout's MOS4 extractor" {
    // Oracle: KLayout's DeviceExtractorMOS4Transistor on the same GDS.
    if (!@import("paths").comparison_tests) return;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    for ([2][]const Fet{ try byHand(a), try random(a, 0x6b6c61796f7574, 2000) }) |fets| {
        _ = try write(a, tmp.dir, fets);
        const theirs = try klayout(a, tmp.dir);
        try testing.expectEqual(fets.len, theirs.count());
        try expectSizes(theirs, try ours(a, tmp.dir, ""));
        try expectSizes(theirs, try ours(a, tmp.dir, " measure edges"));
    }
    try expectSizes(try writeBent(a, tmp.dir), try klayout(a, tmp.dir));
}
