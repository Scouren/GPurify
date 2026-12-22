//! `gpurify fill` beside OpenROAD's `density_fill` (report F22). OpenROAD's
//! fill has no density target: it puts a square wherever one fits. So each
//! case is filled twice by GPurify: to the end (`cover_density 1`) on its
//! lattice alone (`Options.off_lattice`) against OpenROAD's squares, and to
//! a target, as `gpurify fill` runs, against the windows OpenROAD's reach.
//!
//! Both put squares on a lattice of the same pitch, but OpenROAD starts one
//! at the lower-left corner of every separate piece of free area where
//! GPurify has one for the die. With one piece the squares are the same;
//! with several, tests/xcheck/openroad_density_fill.differences.tsv records
//! each case's counts and its worst window, and an unrecorded difference,
//! or a recorded one that is gone, fails.
//!
//! The cases: random wires, some cutting the die in two, and eight rows of
//! real sky130_fd_sc_hd cells' met1 under sky130's met1 rules. Built only
//! with `-Dcomparison-tests=true`; it fails, never skips, when `openroad`
//! is not on `PATH` or the cells are not under `-Dfoundry-root`.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const geom = @import("geom");
const ingest = @import("ingest");
const paths = @import("paths");
const testgen = @import("testgen");
const pins = @import("../../foundry/pins.zig");
const work = @import("work.zig");
const Work = work.Work;
const Rect = work.Rect;
const io = testing.io;

const ledger = "tests/xcheck/openroad_density_fill.differences.tsv";

/// One layout's metal and what fill draws on it, nm.
const Case = struct { name: []const u8, metal: []const Rect, side: i64, size: i64, space: i64, keep: i64, window: i64, target: []const u8 };

/// The cells of the sky130 block, in the order placed; a row takes them
/// round until it is full.
const cells = [_][]const u8{ "dfxtp_1", "nand2_1", "inv_2", "a21oi_1", "mux2_1", "buf_4", "xor2_1", "nor2_2", "fa_1", "and2_0", "o21ai_1", "clkbuf_8" };

const lef =
    \\VERSION 5.8 ;
    \\UNITS
    \\  DATABASE MICRONS 1000 ;
    \\END UNITS
    \\LAYER met1
    \\  TYPE ROUTING ;
    \\  DIRECTION HORIZONTAL ;
    \\  PITCH 0.34 ;
    \\  WIDTH 0.14 ;
    \\  SPACING 0.14 ;
    \\END met1
    \\SITE unit
    \\  CLASS CORE ;
    \\  SIZE 0.46 BY 2.72 ;
    \\END unit
    \\END LIBRARY
    \\
;

// ---- private ----

/// `free` is where a square may lie: one shape per piece of it.
fn deck(gpa: Allocator, c: Case, cover: []const u8) ![]u8 {
    return std.fmt.allocPrint(gpa,
        \\grid 1nm
        \\layer met1 = gds(68, 20)
        \\layer fill1 = gds(68, 28)
        \\layer die = gds(235, 4)
        \\layer m1all = met1 or fill1
        \\layer kept = met1.sized({d}nm)
        \\layer free = die not kept
        \\rule pd.min density(m1all, die; window: {d}nm, step: {d}nm) >= {s}
        \\rule f.w width(fill1) >= {d}nm
        \\rule f.s space(fill1) >= {d}nm
        \\rule f.d space(fill1, met1) >= {d}nm
        \\layer over = fill1 not die
        \\rule f.o forbidden(over)
        \\fill fill1 for m1all size {d}nm space {d}nm keep {d}nm avoid [met1] {s}
        \\
    , .{ c.keep, c.window, c.window, c.target, c.size, c.space, c.keep, c.size, c.space, c.keep, cover });
}

/// OpenROAD's squares over `c`'s metal, drawn as DEF special routing.
fn theirs(a: Allocator, c: Case) ![]const [4]i64 {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var def: std.ArrayList(u8) = .empty;
    try def.print(a, "VERSION 5.8 ;\nDIVIDERCHAR \"/\" ;\nBUSBITCHARS \"[]\" ;\nDESIGN top ;\nUNITS DISTANCE MICRONS 1000 ;\nDIEAREA ( 0 0 ) ( {d} {d} ) ;\nSPECIALNETS 1 ;\n- VDD + USE POWER", .{ c.side, c.side });
    for (c.metal) |r| try def.print(a, " + RECT met1 ( {d} {d} ) ( {d} {d} )", .{ r[1], r[2], r[3], r[4] });
    try def.appendSlice(a, " ;\nEND SPECIALNETS\nEND DESIGN\n");
    const um = 1000.0;
    const size = @as(f64, @floatFromInt(c.size)) / um;
    const rules = try std.fmt.allocPrint(a,
        \\{{"layers": {{"met1": {{"layer": 68, "name": "met1", "space_to_outline": 0,
        \\  "non-opc": {{"datatype": 28, "width": [{d}], "height": [{d}], "space_to_fill": {d}, "space_to_non_fill": {d}}}}}}}}}
    , .{ size, size, @as(f64, @floatFromInt(c.space)) / um, @as(f64, @floatFromInt(c.keep)) / um });
    const side = @as(f64, @floatFromInt(c.side)) / um;
    const run = try std.fmt.allocPrint(a,
        \\read_lef t.lef
        \\read_def t.def
        \\density_fill -rules t.json -area {{0 0 {d} {d}}}
        \\foreach f [[ord::get_db_block] getFills] {{ set r [$f getRect]; puts "FILL [$r xMin] [$r yMin] [$r xMax] [$r yMax]" }}
        \\puts "DONE"
        \\exit
        \\
    , .{ side, side });
    for ([_][]const u8{ "t.lef", "t.def", "t.json", "run.tcl" }, [_][]const u8{ lef, def.items, rules, run }) |name, text| try tmp.dir.writeFile(io, .{ .sub_path = name, .data = text });
    var diag: testgen.oracle.Diagnostic = .{};
    const out = try testgen.oracle.run(a, io, tmp.dir, &.{ "openroad", "-no_splash", "-no_init", "-exit", "run.tcl" }, 600, &diag);
    if (std.mem.indexOf(u8, out, "DONE") == null) {
        std.debug.print("{s}: openroad did not run the case:\n{s}\n", .{ c.name, out });
        return error.TestUnexpectedResult;
    }
    var boxes: std.ArrayList([4]i64) = .empty;
    var lines = std.mem.tokenizeScalar(u8, out, '\n');
    while (lines.next()) |l| if (std.mem.startsWith(u8, l, "FILL ")) {
        var it = std.mem.tokenizeScalar(u8, l["FILL ".len..], ' ');
        var b: [4]i64 = undefined;
        for (&b) |*v| v.* = try std.fmt.parseInt(i64, it.next().?, 10);
        try boxes.append(a, b);
    };
    std.mem.sort([4]i64, boxes.items, {}, work.lessBox);
    return boxes.items;
}

/// Random wires across a 40 um die, on every fourth seed one that cuts it.
fn randomCase(a: Allocator, seed: u64) !Case {
    var rng: testgen.Rng = .init(seed);
    var metal: std.ArrayList(Rect) = .empty;
    for (0..@intCast(rng.range(1, 6))) |_| {
        const x = rng.range(0, 380) * 100;
        const y = rng.range(0, 380) * 100;
        const long = rng.range(50, 250) * 100;
        const wide = rng.range(4, 20) * 100;
        try metal.append(a, if (rng.below(2) == 0) .{ "met1", x, y, @min(x + long, 40_000), y + wide } else .{ "met1", x, y, x + wide, @min(y + long, 40_000) });
    }
    if (seed % 4 == 3) try metal.append(a, .{ "met1", 0, 17_300, 40_000, 18_500 });
    return .{ .name = try std.fmt.allocPrint(a, "wires_{d}", .{seed}), .metal = metal.items, .side = 40_000, .size = 2_000, .space = 1_000, .keep = 1_000, .window = 20_000, .target = "0.3" };
}

/// Eight rows of `cells` abutted to 40 um, every other row turned over, as
/// a placer lays them: their met1 cut into rectangles.
fn sky130Case(a: Allocator) !Case {
    const dir = try pins.checkout(a, "sky130_fd_sc_hd");
    const side = 40_000;
    const row_high = 2_720;
    var metal: std.ArrayList(Rect) = .empty;
    var next: usize = 0;
    for (0..8) |row| {
        var x: i64 = 0;
        while (true) : (next += 1) {
            const name = cells[next % cells.len];
            const base = name[0..std.mem.lastIndexOfScalar(u8, name, '_').?];
            const path = try pins.need(a, dir, try std.fmt.allocPrint(a, "cells/{s}/sky130_fd_sc_hd__{s}.gds", .{ base, name }));
            const rects, const wide = try met1Of(a, path);
            if (x + wide > side) break;
            const y = @as(i64, @intCast(row)) * row_high;
            for (rects) |b| {
                const lo = if (row % 2 == 0) b.ylo else row_high - b.yhi;
                const r: Rect = .{ "met1", @max(x + b.xlo, 0), @max(y + lo, 0), x + b.xhi, y + lo + (b.yhi - b.ylo) };
                try metal.append(a, r);
            }
            x += wide;
        }
    }
    // sky130's m1.1, m1.2 and m1.6: 140 nm wide and apart, and a square of
    // 290 nm is the first on the 5 nm grid past the 0.083 um² of an island.
    return .{ .name = "sky130_rows", .metal = metal.items, .side = side, .size = 290, .space = 140, .keep = 140, .window = 10_000, .target = "0.3" };
}

/// A cell's met1 as rectangles, and its width (its met1 rail's).
fn met1Of(a: Allocator, path: []const u8) !struct { []const geom.Bbox, i64 } {
    const bytes = try std.Io.Dir.cwd().readFileAlloc(io, path, a, .unlimited);
    var strings: geom.StrTable = .empty;
    var diag: ingest.gds.Diagnostic = .{};
    const lib = try ingest.gds.Library.parse(a, bytes, &strings, &diag);
    var builder: geom.GeometryStoreBuilder = .{};
    for (0..lib.elems.len) |i| {
        const e = lib.elems.get(i);
        if (e.layer != 68 or e.datatype != 20) continue;
        _ = try builder.push(a, @fromBackingInt(0), lib.xs.items[e.vert_start..][0..e.vert_len], lib.ys.items[e.vert_start..][0..e.vert_len]);
    }
    var store: geom.GeometryStore = .empty;
    var order: std.ArrayList(u32) = .empty;
    try builder.finish(a, 1, &store, &order);
    var drawn: geom.ValidatedLayer = .empty;
    try testing.expect(try geom.view.validateLayer(a, &store, @fromBackingInt(0), .rectilinear, &drawn) == null);
    var rects: std.ArrayList(geom.Bbox) = .empty;
    var start: std.ArrayList(u32) = .empty;
    try geom.rects.decomposeInto(a, &drawn, &rects, &start);
    var wide: i64 = 0;
    for (rects.items) |b| wide = @max(wide, b.xhi);
    return .{ rects.items, wide };
}

fn less(only: []const [4]i64, than: []const [4]i64) usize {
    var n: usize = 0;
    for (only) |b| {
        const there = std.sort.binarySearch([4]i64, than, b, struct {
            fn order(x: [4]i64, y: [4]i64) std.math.Order {
                return std.mem.order(i64, &x, &y);
            }
        }.order) != null;
        n += @intFromBool(!there);
    }
    return n;
}

/// Case `c`'s line of the ledger, null when the squares are the same; what
/// must hold on both sides is checked here.
fn compare(a: Allocator, c: Case) !?[]const u8 {
    const t = try theirs(a, c);
    const cols: usize = @intCast(@divExact(c.side, c.window));
    var rects: std.ArrayList(Rect) = .empty;
    try rects.append(a, .{ "die", 0, 0, c.side, c.side });
    try rects.appendSlice(a, c.metal);
    var full: Work = try .init(try deck(testing.allocator, c, "cover_density 1"), rects.items, &.{});
    defer full.deinit();
    _ = try full.fill(.{ .off_lattice = false });
    const o = try full.boxes("out.gds", "fill1");
    const pieces = (try full.boxes("in.gds", "free")).len;
    try testing.expect(o.len > 0 and t.len > 0);
    const only_ours = less(o, t);
    const only_theirs = less(t, o);
    if (pieces == 1) try testing.expectEqual([2]usize{ 0, 0 }, .{ only_ours, only_theirs });

    // The deck's DRC on each: no width, spacing, keep or outline finding.
    var with_theirs: std.ArrayList(Rect) = .empty;
    try with_theirs.appendSlice(a, rects.items);
    for (t) |b| try with_theirs.append(a, .{ "fill1", b[0], b[1], b[2], b[3] });
    var other: Work = try .init(try deck(testing.allocator, c, ""), with_theirs.items, &.{});
    defer other.deinit();
    for ([_]*Work{ &full, &other }, [_][]const u8{ "out.gds", "in.gds" }) |w, layout| for (try w.drc(layout)) |rule| if (rule[0] == 'f') {
        std.debug.print("{s} {s}: {s}\n", .{ c.name, layout, rule });
        return error.TestFillFinding;
    };

    // To the target: a window OpenROAD's fill brings to it, GPurify's does.
    var aimed: Work = try .init(try deck(testing.allocator, c, ""), rects.items, &.{});
    defer aimed.deinit();
    _ = try aimed.fill(.{});
    const metal = [_][]const u8{ "met1", "fill1" };
    const ours_at = try aimed.densities("out.gds", &metal, c.window, c.window, cols, cols);
    const ours_full = try full.densities("out.gds", &metal, c.window, c.window, cols, cols);
    const theirs_at = try other.densities("in.gds", &metal, c.window, c.window, cols, cols);
    const target = try std.fmt.parseFloat(f64, c.target);
    var worst: f64 = 0;
    var short: usize = 0;
    for (ours_at, ours_full, theirs_at) |at, end, their| {
        if (@abs(end - their) > @abs(worst)) worst = end - their;
        short += @intFromBool(at < target and their >= target);
    }
    if (only_ours + only_theirs + short == 0) return null;
    return try std.fmt.allocPrint(a, "{s}\t{d}\t{d}\t{d}\t{d}\t{d}\t{d:.4}\t{d}", .{ c.name, pieces, o.len, t.len, only_ours, only_theirs, worst, short });
}

/// A ledger line without its cause, the last column.
fn key(line: []const u8) []const u8 {
    return line[0 .. std.mem.lastIndexOfScalar(u8, line, '\t') orelse line.len];
}

// ---- tests ----

test "fill to the end is OpenROAD's density_fill but where the ledger says" {
    // Oracle: OpenROAD 26Q2's `density_fill` (fin), an implementation that
    // shares nothing with GPurify's: the same squares where the free area
    // is one piece; elsewhere each recorded line says by how much, and the
    // deck's own DRC passes both sides' fill.
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var found: std.ArrayList([]const u8) = .empty;
    for (0..12) |seed| if (try compare(a, try randomCase(a, seed))) |line| try found.append(a, line);
    if (try compare(a, try sky130Case(a))) |line| try found.append(a, line);
    const text = try std.Io.Dir.cwd().readFileAlloc(io, try std.fmt.allocPrint(a, "{s}/{s}", .{ paths.root, ledger }), a, .unlimited);
    var recorded: std.ArrayList([]const u8) = .empty;
    var lines = std.mem.tokenizeScalar(u8, text, '\n');
    while (lines.next()) |line| if (line[0] != '#') try recorded.append(a, key(line));
    var same = recorded.items.len == found.items.len;
    if (same) for (recorded.items, found.items) |r, f| {
        same = same and std.mem.eql(u8, r, f);
    };
    if (same) return;
    std.debug.print("{s} differs from what the two give:\n", .{ledger});
    for (found.items) |f| std.debug.print("{s}\n", .{f});
    return error.TestUnexpectedResult;
}
