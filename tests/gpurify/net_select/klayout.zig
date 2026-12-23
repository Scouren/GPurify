//! Selection by net (catalog DRC-121) beside KLayout's `nets` in deep
//! mode, on random two-metal layouts with labels: the shapes GPurify
//! selects by net name equal KLayout's, box for box. Built only with
//! `-Dcomparison-tests=true`; it fails, never skips, when `klayout` is not
//! on `PATH`.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const testgen = @import("testgen");
const harness = @import("../harness.zig");
const Layout = harness.Layout;
const Fixture = harness.Fixture;
const ns = @import("root.zig");
const Rect = ns.Rect;
const c = @import("../drc_common.zig");
const gpa = testing.allocator;
const io = testing.io;

/// Each selection: its GPurify layer and the KLayout expression `script` writes for it.
const selections = [_]struct { name: []const u8, klayout: []const u8 }{
    .{ .name = "a_m1", .klayout = "m1.nets(\"A*\")" },
    .{ .name = "b_m1", .klayout = "m1.nets(\"B0\") + m1.nets(\"VDD\")" },
    .{ .name = "q_m2", .klayout = "m2.nets(\"?1\")" },
    .{ .name = "all_m2", .klayout = "m2.nets(\"*\")" },
};

const deck_body =
    \\connect conductors [met1, met2]
    \\connect touch_within_layer
    \\connect via via [met1, met2]
    \\connect label lbl names met1
    \\layer a_m1 = met1.nets("A*")
    \\layer b_m1 = met1.nets("B0", "VDD")
    \\layer q_m2 = met2.nets("?1")
    \\layer all_m2 = met2.nets("*")
    \\
;

/// The same connectivity in KLayout: labels attach to met1, a cut joins
/// what it touches. KLayout's `nets` takes one name pattern (a second
/// argument is not another pattern), so two are joined, which with one
/// label per net never lists a shape twice. Each selection's boxes are
/// written one per line.
const script =
    \\source($input)
    \\deep
    \\m1 = input(1, 0)
    \\via = input(2, 0)
    \\m2 = input(3, 0)
    \\lbl = labels(4, 0)
    \\connect(m1, via)
    \\connect(via, m2)
    \\connect(m1, lbl)
    \\File.open($out, "w") do |f|
    \\  [ ["a_m1", m1.nets("A*")], ["b_m1", m1.nets("B0") + m1.nets("VDD")], ["q_m2", m2.nets("?1")], ["all_m2", m2.nets("*")] ].each do |name, layer|
    \\    layer.flatten.data.each { |p| b = p.bbox; f.puts "#{name} #{b.left} #{b.bottom} #{b.right} #{b.top}" }
    \\  end
    \\end
    \\
;

// ---- private ----

/// A random layout no two of whose boundaries abut or meet at a corner
/// (lows on 200 nm, sides odd multiples of 100 nm), so the tools' touch
/// rules cannot differ; every cut lies in a met1 and met2 overlap, so it
/// lands on both; at most one label per net (`ns.netRoots`), at a
/// rectangle's centre, which lies on no boundary.
fn layoutOf(arena: Allocator, r: std.Random) !Layout {
    var l: Layout = .{};
    for ([_][]const u8{ "met1", "met2" }, [_]u32{ 16, 8 }) |layer, count| for (0..count) |_| {
        const x = r.intRangeLessThan(i64, 0, 20) * 200;
        const y = r.intRangeLessThan(i64, 0, 20) * 200;
        const w = (2 * r.intRangeAtMost(i64, 0, 3) + 1) * 100;
        const h = (2 * r.intRangeAtMost(i64, 0, 3) + 1) * 100;
        try l.rect(arena, layer, x, y, x + w, y + h);
    };
    const metals = l.shapes.items.len;
    for (l.shapes.items[0..metals]) |a| for (l.shapes.items[0..metals]) |b| {
        if (!std.mem.eql(u8, a.layer, "met1") or !std.mem.eql(u8, b.layer, "met2") or r.boolean()) continue;
        const ra = ns.rectOf(a);
        const rb = ns.rectOf(b);
        const x0 = @max(ra[0], rb[0]);
        const y0 = @max(ra[1], rb[1]);
        const x1 = @min(ra[2], rb[2]);
        const y1 = @min(ra[3], rb[3]);
        if (x0 < x1 and y0 < y1) try l.rect(arena, "via", x0, y0, x1, y1);
    };
    const roots = try ns.netRoots(arena, &l);
    const named = try arena.alloc(bool, roots.len);
    @memset(named, false);
    const names = [_][]const u8{ "A0", "A1", "B0", "B1", "VDD" };
    for (l.shapes.items, roots) |s, root| {
        if (!std.mem.eql(u8, s.layer, "met1") or named[root] or r.uintLessThan(u32, 3) == 0) continue;
        named[root] = true;
        const b = ns.rectOf(s);
        try l.label(arena, "lbl", @divExact(b[0] + b[2], 2), @divExact(b[1] + b[3], 2), names[r.uintLessThan(usize, names.len)]);
    }
    return l;
}

/// KLayout's boxes for selection `name`, sorted, from its output lines.
fn klayoutBoxes(arena: Allocator, text: []const u8, name: []const u8) ![]Rect {
    var out: std.ArrayList(Rect) = .empty;
    var lines = std.mem.tokenizeScalar(u8, text, '\n');
    while (lines.next()) |line| {
        var words = std.mem.tokenizeScalar(u8, line, ' ');
        if (!std.mem.eql(u8, words.next().?, name)) continue;
        var box: Rect = undefined;
        for (&box) |*v| v.* = try std.fmt.parseInt(i64, words.next().?, 10);
        try out.append(arena, box);
    }
    ns.sortRects(out.items);
    return out.items;
}

/// Adds up to six texts, each spelling a name of `l`'s labels, on no met1
/// shape (between them, or past them all); how many.
fn straysInto(arena: Allocator, r: std.Random, l: *Layout) !u32 {
    const placed = l.labels.items.len;
    var added: u32 = 0;
    for (0..if (placed == 0) 0 else 6) |_| {
        const x = r.intRangeLessThan(i64, 0, 60) * 100 + 50;
        const y = r.intRangeLessThan(i64, 0, 60) * 100 + 50;
        const over = for (l.shapes.items) |s| {
            const b = ns.rectOf(s);
            if (std.mem.eql(u8, s.layer, "met1") and x >= b[0] and x <= b[2] and y >= b[1] and y <= b[3]) break true;
        } else false;
        if (over) continue;
        try l.label(arena, "lbl", x, y, l.labels.items[r.uintLessThan(usize, placed)].text);
        added += 1;
    }
    return added;
}

// ---- tests ----

test "selection by net name equals KLayout's nets in deep mode, box for box" {
    // Oracle: KLayout 0.30's `nets` on a deep netter with the same
    // connectivity (a second implementation, run as a separate process):
    // the shapes of each net whose name matches, as drawn. Layouts keep the
    // two tools' touch and naming rules from differing (`layoutOf`). The
    // same file holds texts on no met1, which name no net in KLayout; here
    // each is one warning and changes no selection (catalog LVS-001).
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const deck = try c.newDeck(a, &.{ "met1", "via", "met2", "lbl" }, deck_body);
    var prng: std.Random.DefaultPrng = .init(0x6b1a7);
    var compared: [selections.len]usize = @splat(0);
    var lost: u32 = 0;
    for (0..24) |seed| {
        var tmp = testing.tmpDir(.{});
        defer tmp.cleanup();
        var l = try layoutOf(a, prng.random());
        const strays = try straysInto(a, prng.random(), &l);
        lost += strays;
        var f: Fixture = .init("net_select/klayout", &.{"DRC-121"}, deck, harness.drc);
        f.layout = l;
        f.reads_layout = true;
        const ran = try harness.run(a, &f);
        const rows = for (ran.outputs.runs.items) |run| {
            if (std.mem.eql(u8, ran.loaded.strings.resolve(run.rule), "lvs.unplaced_label")) break run.violations;
        } else 0;
        try testing.expectEqual(strays, rows);
        try tmp.dir.writeFile(io, .{ .sub_path = "t.gds", .data = try harness.written(a, deck, &l) });
        try tmp.dir.writeFile(io, .{ .sub_path = "k.lvs", .data = script });
        var diag: testgen.oracle.Diagnostic = .{};
        _ = testgen.oracle.run(a, io, tmp.dir, &.{ "klayout", "-b", "-r", "k.lvs", "-rd", "input=t.gds", "-rd", "out=k.txt" }, 120, &diag) catch |err| {
            std.debug.print("klayout: {s}\n{s}\n", .{ diag.stdout, diag.stderr });
            return err;
        };
        const text = try tmp.dir.readFileAlloc(io, "k.txt", a, .unlimited);
        for (selections, &compared) |sel, *n| {
            const want = try klayoutBoxes(a, text, sel.name);
            const got = try ns.selectedInto(a, &ran, sel.name);
            n.* += want.len;
            if (!std.mem.eql(u8, std.mem.sliceAsBytes(want), std.mem.sliceAsBytes(got))) {
                std.debug.print("seed {d}, {s} (KLayout {s}): KLayout {any}\n GPurify {any}\n", .{ seed, sel.name, sel.klayout, want, got });
                return error.TestUnexpectedResult;
            }
        }
    }
    for (compared) |n| try testing.expect(n > 0);
    try testing.expect(lost > 24);
}
