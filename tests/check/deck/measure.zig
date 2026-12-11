//! `measure` rules at run time (D50, D55): hand-worked findings, the
//! fail-closed refusals, and the batch program against an independent
//! evaluator over random expressions and rows.

const std = @import("std");
const Allocator = std.mem.Allocator;
const testing = std.testing;
const geom = @import("geom");
const ingest = @import("ingest");
const check = @import("check");
const testgen = @import("testgen");
const common = @import("../drc/common.zig");
const Layout = common.Layout;
const report = check.report;
const Measurement = report.Measurement;
const Violations = report.Violations;
const RuleRun = report.RuleRun;
const program = check.deck.measure.program;
const columns = ingest.deck.measure.columns;
const gpa = testing.allocator;

/// One rule's run: its record and its findings.
const Ran = struct {
    run: RuleRun,
    found: []const report.Violation,
};

/// A random expression, as a tree the test evaluates itself.
const Op = enum { lit, col, neg, abs, sqrt, add, sub, mul, div, min, max, sel, lt, le, gt, ge, eq, ne, @"and", @"or", not };

const Node = struct { op: Op, a: u32 = 0, b: u32 = 0, c: u32 = 0, value: f64 = 0, col: u8 = 0 };

const Gen = struct {
    rng: std.Random,
    nodes: std.ArrayList(Node) = .empty,
    text: std.ArrayList(u8) = .empty,
    a: Allocator,

    /// A number of length power `power` (0 to 2), `depth` operators deep at most.
    fn number(g: *Gen, power: i8, depth: u32) anyerror!u32 {
        const r = g.rng;
        if (depth == 0 or r.uintLessThan(u8, 4) == 0) {
            if (r.boolean()) {
                const names: []const []const u8 = switch (power) {
                    0 => &.{"holes"},
                    1 => &.{ "width", "height" },
                    else => &.{"area"},
                };
                const name = names[r.uintLessThan(usize, names.len)];
                try g.text.appendSlice(g.a, name);
                return g.push(.{ .op = .col, .col = ingest.deck.measure.column(.figures, name).? });
            }
            const v: u64 = r.uintAtMost(u64, if (power == 2) 4_000_000 else 2000);
            try g.text.print(g.a, "{d}{s}", .{ v, switch (power) {
                0 => "",
                1 => "nm",
                else => "nm2",
            } });
            return g.push(.{ .op = .lit, .value = @floatFromInt(v) });
        }
        const pick = r.uintLessThan(u8, 9);
        try g.text.append(g.a, '(');
        defer g.text.append(g.a, ')') catch {};
        switch (pick) {
            0, 1, 2, 3 => {
                const op: Op = ([_]Op{ .add, .sub, .min, .max })[pick];
                if (op == .min or op == .max) try g.text.appendSlice(g.a, @tagName(op));
                if (op == .min or op == .max) try g.text.append(g.a, '(');
                const x = try g.number(power, depth - 1);
                try g.text.appendSlice(g.a, switch (op) {
                    .add => " + ",
                    .sub => " - ",
                    else => ", ",
                });
                const y = try g.number(power, depth - 1);
                if (op == .min or op == .max) try g.text.append(g.a, ')');
                return g.push(.{ .op = op, .a = x, .b = y });
            },
            4 => {
                const op: Op = if (r.boolean()) .neg else .abs;
                try g.text.appendSlice(g.a, if (op == .neg) "-" else "abs(");
                const x = try g.number(power, depth - 1);
                if (op == .abs) try g.text.append(g.a, ')');
                return g.push(.{ .op = op, .a = x });
            },
            5 => {
                const x: i8 = @intCast(r.uintAtMost(u8, @intCast(power)));
                const lhs = try g.number(x, depth - 1);
                try g.text.appendSlice(g.a, " * ");
                const rhs = try g.number(power - x, depth - 1);
                return g.push(.{ .op = .mul, .a = lhs, .b = rhs });
            },
            6 => {
                const y: i8 = @intCast(r.uintAtMost(u8, @intCast(2 - power)));
                const lhs = try g.number(power + y, depth - 1);
                try g.text.appendSlice(g.a, " / ");
                const rhs = try g.number(y, depth - 1);
                return g.push(.{ .op = .div, .a = lhs, .b = rhs });
            },
            7 => {
                if (power == 2) return g.number(power, 0);
                try g.text.appendSlice(g.a, "sqrt(");
                const x = try g.number(power * 2, depth - 1);
                try g.text.append(g.a, ')');
                return g.push(.{ .op = .sqrt, .a = x });
            },
            else => {
                try g.text.appendSlice(g.a, "if ");
                const c = try g.condition(depth - 1);
                try g.text.appendSlice(g.a, " then ");
                const x = try g.number(power, depth - 1);
                try g.text.appendSlice(g.a, " else ");
                const y = try g.number(power, depth - 1);
                return g.push(.{ .op = .sel, .a = c, .b = x, .c = y });
            },
        }
    }

    fn condition(g: *Gen, depth: u32) anyerror!u32 {
        const r = g.rng;
        const pick = if (depth == 0) 0 else r.uintLessThan(u8, 4);
        try g.text.append(g.a, '(');
        defer g.text.append(g.a, ')') catch {};
        switch (pick) {
            0 => {
                const ops = [_]Op{ .lt, .le, .gt, .ge, .eq, .ne };
                const words = [_][]const u8{ " < ", " <= ", " > ", " >= ", " == ", " != " };
                const k = r.uintLessThan(usize, ops.len);
                const power: i8 = @intCast(r.uintAtMost(u8, 2));
                const x = try g.number(power, if (depth == 0) 0 else depth - 1);
                try g.text.appendSlice(g.a, words[k]);
                const y = try g.number(power, if (depth == 0) 0 else depth - 1);
                return g.push(.{ .op = ops[k], .a = x, .b = y });
            },
            1, 2 => {
                const op: Op = if (pick == 1) .@"and" else .@"or";
                const x = try g.condition(depth - 1);
                try g.text.appendSlice(g.a, if (op == .@"and") " and " else " or ");
                const y = try g.condition(depth - 1);
                return g.push(.{ .op = op, .a = x, .b = y });
            },
            else => {
                try g.text.appendSlice(g.a, "not ");
                const x = try g.condition(depth - 1);
                return g.push(.{ .op = .not, .a = x });
            },
        }
    }

    fn push(g: *Gen, n: Node) !u32 {
        try g.nodes.append(g.a, n);
        return @intCast(g.nodes.items.len - 1);
    }

    /// The test's own value of node `i` for a row: plain `f64` arithmetic,
    /// conditions as 1 and 0.
    fn eval(g: *const Gen, i: u32, row: []const f64) f64 {
        const n = g.nodes.items[i];
        const x = if (n.op == .lit or n.op == .col) 0 else g.eval(n.a, row);
        return switch (n.op) {
            .lit => n.value,
            .col => row[n.col],
            .neg => -x,
            .abs => @abs(x),
            .sqrt => @sqrt(x),
            .not => b(x == 0),
            .sel => if (x != 0) g.eval(n.b, row) else g.eval(n.c, row),
            else => blk: {
                const y = g.eval(n.b, row);
                break :blk switch (n.op) {
                    .add => x + y,
                    .sub => x - y,
                    .mul => x * y,
                    .div => x / y,
                    .min => @min(x, y),
                    .max => @max(x, y),
                    .lt => b(x < y),
                    .le => b(x <= y),
                    .gt => b(x > y),
                    .ge => b(x >= y),
                    .eq => b(x == y),
                    .ne => b(x != y),
                    .@"and" => b(x != 0 and y != 0),
                    .@"or" => b(x != 0 or y != 0),
                    else => unreachable,
                };
            },
        };
    }
};

// ---- private ----

fn b(v: bool) f64 {
    return if (v) 1 else 0;
}

fn sameValue(x: f64, y: f64) bool {
    return x == y or (std.math.isNan(x) and std.math.isNan(y));
}

/// Parses `rules` (after met1 and met2 on a 1 nm grid), draws `layout`, and
/// runs the deck's `measure` rules alone: each rule's record and findings.
fn runMeasures(arena: Allocator, rules: []const u8, layout: *const Layout) ![]const Ran {
    var strings: geom.StrTable = .empty;
    defer strings.deinit(gpa);
    var diag: check.deck.compile.Diag = .{};
    const text = try common.deck(arena, rules);
    const parsed = ingest.deck.parseDeck(arena, gpa, text, try .init(1000), &strings, &diag.deck) catch |e| {
        for (diag.deck.diagnostics) |d| std.debug.print("deck: {s}\n", .{d.message});
        return e;
    };
    var lb = testgen.shapes.LayoutBuilder.init(@intCast(parsed.layers.len()));
    defer lb.deinit(gpa);
    for (layout.layer.items, layout.xs.items, layout.ys.items) |name, xs, ys| _ = try lb.push(gpa, @backingInt(parsed.layers.id(&strings, name).?), xs, ys);
    var store: geom.GeometryStore = .empty;
    defer store.deinit(gpa);
    var ids: testgen.shapes.Ids = .{};
    defer ids.deinit(gpa);
    try lb.finish(gpa, &store, &ids);
    var compiled = try check.deck.compile.fromDeck(gpa, parsed, try .init(1000), &strings, &diag);
    defer compiled.deinit(gpa);
    var out: Violations = .{};
    defer out.deinit(gpa);
    var runs: std.ArrayList(RuleRun) = .empty;
    defer runs.deinit(gpa);
    try check.deck.measure.run(gpa, .cpu, null, compiled.measures.items, compiled.deck.measures.exprs.slice(), &compiled.drc, &store, null, &out, &runs);
    const result = try arena.alloc(Ran, runs.items.len);
    for (result, runs.items) |*r, rr| {
        var found: std.ArrayList(report.Violation) = .empty;
        for (0..out.len()) |k| if (out.rule.items[k] == rr.rule) try found.append(arena, out.get(@intCast(k)));
        r.* = .{ .run = rr, .found = found.items };
    }
    return result;
}

test "a figure below its area is one finding at its centre" {
    // Oracle: hand-worked. A 100 nm square has 10000 nm2, under 40000; a
    // 300 nm square has 90000, over. Two figures examined, one reported at
    // the small square's centre, measured and limit as square grid units.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var l = try common.met1(&.{ .{ 0, 0, 100, 100 }, .{ 200, 0, 500, 300 } });
    defer l.deinit();
    const ran = try runMeasures(arena.allocator(), "rule a measure(figures(met1), require: area >= 40000nm2)", &l);
    try testing.expectEqual(1, ran.len);
    try testing.expectEqual(2, ran[0].run.examined);
    try testing.expectEqual(1, ran[0].found.len);
    const f = ran[0].found[0];
    try testing.expectEqual(Measurement.area(10000), f.measured);
    try testing.expectEqual(Measurement.area(40000), f.limit);
    try testing.expectEqual(geom.Point{ .x = 50, .y = 50 }, f.at);
    try testing.expectEqual(report.Severity.@"error", f.severity);
}

test "a warning measure reports warnings; where narrows what is examined" {
    // Oracle: hand-worked. Two squares 50 nm apart and a third 300 nm off:
    // within 100 nm there is one pair, its space 50, under 100. A `where`
    // that no row meets examines nothing and finds nothing.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var l = try common.met1(&.{ .{ 0, 0, 100, 100 }, .{ 150, 0, 250, 100 }, .{ 550, 0, 650, 100 } });
    defer l.deinit();
    const ran = try runMeasures(arena.allocator(),
        \\rule s warning measure(pairs(met1; within: 100nm), require: space >= 100nm)
        \\rule t measure(pairs(met1; within: 100nm), where: space > 1um, require: space >= 100nm)
    , &l);
    try testing.expectEqual(2, ran.len);
    try testing.expectEqual(1, ran[0].run.examined);
    try testing.expectEqual(1, ran[0].found.len);
    try testing.expectEqual(Measurement.length(50), ran[0].found[0].measured);
    try testing.expectEqual(Measurement.length(100), ran[0].found[0].limit);
    try testing.expectEqual(report.Severity.warning, ran[0].found[0].severity);
    try testing.expectEqual(0, ran[1].run.examined);
    try testing.expectEqual(0, ran[1].found.len);
}

test "a measure the engine cannot hold exactly is refused, never clean" {
    // Oracle: the fail-closed rule (docs/src/reference/deck/measure.md):
    // `manhattan` over a slanted edge, a division by zero compared, and a
    // `within` past 2^25 grid units each refuse the rule with no findings.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var l: Layout = .{};
    defer l.deinit();
    try l.polygon("met1", &.{ .{ 0, 0 }, .{ 100, 0 }, .{ 0, 100 } });
    try l.rect("met2", 0, 0, 10, 10);
    const ran = try runMeasures(arena.allocator(),
        \\rule a measure(figures(met1, manhattan), require: area >= 1nm2)
        \\rule b measure(figures(met2), require: area / (width - width) >= 1nm)
        \\rule c measure(pairs(met2; within: 40000000nm), require: space >= 1nm)
        \\rule d measure(figures(met1), require: area >= 1nm2)
    , &l);
    for (ran[0..3]) |r| {
        try testing.expect(r.run.outcome == .refused);
        try testing.expectEqual(0, r.found.len);
    }
    try testing.expect(ran[3].run.outcome == .ran);
}

test "the batch program equals a plain evaluation of random expressions" {
    // Oracle: a model. The test grows random well-typed expressions as its
    // own trees, evaluates them per row with plain f64 arithmetic, and
    // writes them as deck text; the parsed program over a batch of random
    // rows must give every row the same values (NaN where the model's is).
    var prng: std.Random.DefaultPrng = .init(0x5eed_d50);
    const r = prng.random();
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const cols = try a.create(program.Columns);
    var rows: [program.lanes][columns.len]f64 = undefined;
    for (&rows, 0..) |*row, lane| {
        row.* = @splat(0);
        const w: f64 = @floatFromInt(r.uintAtMost(u32, 2000));
        const h: f64 = @floatFromInt(r.uintAtMost(u32, 2000));
        for (columns, 0..) |c, k| if (c.source == .figures) {
            row[k] = if (std.mem.eql(u8, c.name, "width")) w else if (std.mem.eql(u8, c.name, "height")) h else if (std.mem.eql(u8, c.name, "area")) w * h else @floatFromInt(r.uintAtMost(u8, 3));
        };
        for (cols, row) |*col, v| col[lane] = v;
    }
    for (0..300) |case| {
        var g: Gen = .{ .rng = r, .a = a };
        try g.text.appendSlice(a, "grid 1nm\nlayer met1 = gds(1, 0)\nrule r measure(figures(met1), require: ");
        const power: i8 = @intCast(r.uintAtMost(u8, 2));
        const x = try g.number(power, 4);
        try g.text.appendSlice(a, " >= ");
        const y = try g.number(power, 4);
        try g.text.appendSlice(a, ")\n");
        var diag: ingest.deck.Diag = .{};
        const src = ingest.deck.parseSource(a, gpa, g.text.items, try .init(1000), &diag) catch |err| {
            std.debug.print("case {d}: {s}\n", .{ case, g.text.items });
            for (diag.diagnostics) |d| std.debug.print("  {s}\n", .{d.message});
            return err;
        };
        const t = src.measures.exprs.slice();
        const row = src.measures.rules.items[0];
        const vals = try a.alloc(program.Batch, row.require - row.first + 1);
        program.evaluate(t, row.first, row.require, cols, vals);
        const req = t.node(row.require);
        for (rows, 0..) |values, lane| {
            const want_x = g.eval(x, &values);
            const want_y = g.eval(y, &values);
            const got_x = vals[req.lhs - row.first][lane];
            const got_y = vals[req.rhs - row.first][lane];
            if (!sameValue(want_x, got_x) or !sameValue(want_y, got_y) or vals[row.require - row.first][lane] != b(want_x >= want_y)) {
                std.debug.print("case {d} lane {d}: {s}\n  want {d} >= {d}, got {d} >= {d}\n", .{ case, lane, g.text.items, want_x, want_y, got_x, got_y });
                return error.TestUnexpectedResult;
            }
            // The program's own recursive form agrees too.
            try testing.expect(sameValue(program.scalar(t, req.lhs, &values), got_x));
        }
    }
}

test "laws: sums and products commute, min is at most each side" {
    // Oracle: algebraic laws over random rows: `a + b` and `b + a`, `a * b`
    // and `b * a` give the same value on every row (IEEE addition and
    // multiplication commute), `min(a, b) <= a` and `max(a, b) >= b` hold.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var prng: std.Random.DefaultPrng = .init(0x1a75);
    const r = prng.random();
    const cols = try a.create(program.Columns);
    for (cols) |*col| for (col) |*v| {
        v.* = @floatFromInt(r.uintAtMost(u32, 1_000_000));
    };
    const text =
        \\grid 1nm
        \\layer met1 = gds(1, 0)
        \\rule s measure(figures(met1), require: width + height * width / height == height * width / height + width)
        \\rule p measure(figures(met1), require: width * height == height * width)
        \\rule m measure(figures(met1), require: min(width, height) <= width)
        \\rule x measure(figures(met1), require: max(width, height) >= height)
        \\
    ;
    var diag: ingest.deck.Diag = .{};
    const src = try ingest.deck.parseSource(a, gpa, text, try .init(1000), &diag);
    const t = src.measures.exprs.slice();
    for (src.measures.rules.items) |row| {
        const vals = try a.alloc(program.Batch, row.require - row.first + 1);
        program.evaluate(t, row.first, row.require, cols, vals);
        for (vals[row.require - row.first]) |holds| try testing.expectEqual(@as(f64, 1), holds);
    }
}

test "measure rules and hierarchy controls decompile to a deck that reads back the same" {
    // Oracle: law (round trip) through the decompiler: a compiled deck
    // printed from its tables compiles to the same typed rules and prints
    // to the same text (common.assertRoundTrip), and the measure programs
    // and hierarchy table it carries are the original's, node by node.
    const deck_common = @import("common.zig");
    const text =
        \\grid 5nm
        \\layer met1 = gds(68, 20)
        \\layer met2 = gds(69, 20)
        \\rule m.area measure(figures(met1), require: area >= 0.04um2, message: "too small")
        \\rule m.prl warning measure(pairs(met1, manhattan; within: 200nm), where: run >= 500nm, require: space >= 200nm)
        \\rule m1.w width(met1) >= 140nm
        \\hierarchy hierarchical
        \\hierarchy rule m.prl flat
        \\hierarchy cell "sram_*" black_box
        \\
    ;
    var c = try deck_common.compileText(text, 1000);
    defer c.deinit();
    try deck_common.assertRoundTrip("measure and hierarchy", &c);
    const arena = c.arena.allocator();
    var why: []const u8 = "";
    const printed = try check.deck.source.print(arena, &c.cd, &c.strings, &why);
    var diag: check.deck.compile.Diag = .{};
    var again = try check.deck.compile.compile(gpa, arena, printed, c.cd.grid, &c.strings, &diag);
    defer again.deinit(gpa);
    try testing.expectEqualSlices(ingest.deck.expr.Tag, c.cd.deck.measures.exprs.tag.items, again.deck.measures.exprs.tag.items);
    try testing.expectEqualSlices(f64, c.cd.deck.measures.exprs.numbers.items, again.deck.measures.exprs.numbers.items);
    try testing.expectEqual(c.cd.deck.measures.rules.items.len, again.deck.measures.rules.items.len);
    for (c.cd.deck.measures.rules.items, again.deck.measures.rules.items) |x, y| {
        try testing.expectEqualStrings(x.rule, y.rule);
        try testing.expectEqualStrings(x.message, y.message);
        try testing.expectEqual(x.require, y.require);
        try testing.expectEqual(x.where, y.where);
    }
    const h1 = c.cd.deck.hierarchy;
    const h2 = again.deck.hierarchy;
    try testing.expectEqual(h1.mode, h2.mode);
    try testing.expectEqualSlices(geom.StrId, h1.rule, h2.rule);
    try testing.expectEqualSlices(ingest.deck.hierarchy.Mode, h1.rule_mode, h2.rule_mode);
    try testing.expectEqual(1, h2.cell.len);
    try testing.expectEqualStrings(h1.cell[0], h2.cell[0]);
    try testing.expectEqualSlices(ingest.deck.hierarchy.Treatment, h1.cell_treatment, h2.cell_treatment);
}
