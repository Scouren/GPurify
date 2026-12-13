//! The deck language's compare controls (`reduce`, `reduction_priority`,
//! `merge`, `trace`, `subtypes`, `filter`, `non_user_name`,
//! `equivalence_points`, and `filter_unused`'s sides): what each lowers to,
//! every refusal, and the printed text reading back (report ids L20, L23,
//! L25, L27, L28).

const std = @import("std");
const testing = std.testing;
const ingest = @import("ingest");
const deck = ingest.deck;
const fx = @import("fixture.zig");
const gpa = testing.allocator;

const devices =
    \\device mos poly model "nfet" terminals [poly, diff, diff]
    \\device resistor met1 model "rpoly" terminals [met1, met1]
    \\device capacitor met2 model "cmim" terminals [met2, met1]
    \\
;

const body =
    \\lvs reduce mos parallel tolerance W 5% l 0.1
    \\lvs reduce "nfet" series off
    \\lvs reduce "nfet" semi_series
    \\lvs reduction_priority series
    \\lvs merge resistor series r = sum(r)
    \\lvs merge "nfet" parallel l = sum(w * l) / sum(w) - -2
    \\lvs merge capacitor parallel c = max(c) * count() + sqrt(min(c))
    \\lvs trace "nfet" w wd relative 2% absolute 5nm
    \\lvs trace resistor r rval
    \\lvs trace mos m m relative 0
    \\lvs subtypes loose
    \\lvs filter "cmim" short
    \\lvs filter resistor open reference
    \\lvs non_user_name "net*" "_?" "n#"
    \\lvs equivalence_points
    \\lvs filter_unused k p q reference
    \\lvs filter_unused u
    \\
;

// ---- private ----

fn okWith(text_body: []const u8) !fx.Outcome {
    const text = try std.mem.concat(gpa, u8, &.{ devices, text_body });
    defer gpa.free(text);
    return fx.ok(text);
}

fn near(want: f64, got: f64) bool {
    return @abs(want - got) <= 1e-12 * @abs(want);
}

// ---- tests ----

test "lvs compare controls lower as stated" {
    // Oracle: the language spec (docs/src/reference/deck/lvs-controls.md,
    // Comparison controls), values converted by hand: 5 % is 0.05, 5 nm is
    // 5e-9 m; parameters lowercased; a rule's expression in postfix, read
    // off the grammar by hand: `sum(w * l) / sum(w) - -2` is w l * sum w
    // sum / 2 neg -.
    var o = try okWith(body);
    defer o.deinit();
    const lvs = o.d().lvs;
    try testing.expectEqual(3, lvs.reduce.len);
    try testing.expectEqual(deck.LvsTarget{ .kind = .mos }, lvs.reduce[0].target);
    try testing.expect(lvs.reduce[0].on and lvs.reduce[0].mode == .parallel);
    try testing.expectEqual(2, lvs.reduce[0].gate.len);
    try testing.expectEqual(o.id("w"), lvs.reduce[0].gate[0].param);
    try testing.expect(near(0.05, lvs.reduce[0].gate[0].relative) and near(0.1, lvs.reduce[0].gate[1].relative));
    try testing.expectEqual(deck.LvsTarget{ .model = o.id("nfet") }, lvs.reduce[1].target);
    try testing.expect(!lvs.reduce[1].on and lvs.reduce[1].mode == .series);
    try testing.expect(lvs.reduce[2].on and lvs.reduce[2].mode == .semi_series);
    try testing.expectEqual(deck.ReductionPriority.series, lvs.reduction_priority);

    try testing.expectEqual(3, lvs.merge.len);
    const rule = lvs.merge[1];
    try testing.expectEqual(o.id("l"), rule.param);
    const ops = [_]deck.MergeOp{ .param, .param, .mul, .sum, .param, .sum, .div, .number, .neg, .sub };
    try testing.expectEqual(ops.len, rule.program.len);
    for (ops, rule.program) |w, g| try testing.expectEqual(w, g.op);
    try testing.expectEqual(o.id("w"), rule.program[0].name);
    try testing.expectEqual(2.0, rule.program[7].value);
    try testing.expectEqual(@as(u8, 6), rule.program[9].lhs);
    try testing.expectEqual(@as(u8, 8), rule.program[9].rhs);

    try testing.expectEqual(3, lvs.trace.len);
    try testing.expect(lvs.trace[2].bounded and lvs.trace[2].relative == 0 and lvs.trace[2].absolute == 0);
    try testing.expectEqual(o.id("wd"), lvs.trace[0].layout);
    try testing.expect(near(0.02, lvs.trace[0].relative) and near(5e-9, lvs.trace[0].absolute));
    try testing.expect(lvs.trace[0].bounded and !lvs.trace[1].bounded);
    try testing.expectEqual(deck.Subtypes.loose, lvs.subtypes);
    try testing.expectEqualSlices(deck.LvsFilter, &.{
        .{ .target = .{ .model = o.id("cmim") }, .as = .short, .sides = .both },
        .{ .target = .{ .kind = .resistor }, .as = .open, .sides = .reference },
    }, lvs.filter);
    try fx.expectStrings(&.{ "net*", "_?", "n#" }, lvs.non_user_name);
    try testing.expect(lvs.equivalence_points);
    try testing.expectEqualSlices(deck.UnusedFilter, &.{.u}, lvs.filter_unused);
    try testing.expectEqualSlices(deck.UnusedFilter, &.{ .k, .p, .q }, lvs.filter_unused_reference);
}

test "lvs compare controls print back to themselves" {
    // Oracle: law (round trip): the printed source parses back to the same
    // source, the merge rules' postfix programs included.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var diag: deck.Diag = .{};
    const text = try std.mem.concat(a, u8, &.{ fx.head, devices, body });
    const src = try deck.parseSource(a, gpa, text, try .init(1000), &diag);
    var why: []const u8 = "";
    const printed = try deck.print(a, &src, try .init(1000), &why);
    for ([_][]const u8{ "lvs reduce mos parallel tolerance w 5e-2 l 1e-1", "lvs reduce \"nfet\" series off", "lvs filter resistor open reference", "lvs filter_unused k p q reference", "lvs equivalence_points" }) |line| {
        if (std.mem.indexOf(u8, printed, line) == null) {
            std.debug.print("missing `{s}` in:\n{s}\n", .{ line, printed });
            return error.TestUnexpectedResult;
        }
    }
    const again = try deck.parseSource(a, gpa, printed, try .init(1000), &diag);
    try testing.expect(@import("../deep.zig").same(src, again));
}

test "lvs compare controls refuse what they cannot mean" {
    // Oracle: the language spec (docs/src/reference/deck/lvs-controls.md,
    // Comparison controls): each refusal the page names is refused.
    for ([_][2][]const u8{
        .{ "lvs reduce mos sideways\n", "expected parallel, series or semi_series" },
        .{ "lvs reduce widget parallel\n", "unknown device kind `widget`" },
        .{ "lvs reduce mos parallel off tolerance w 1%\n", "turned off" },
        .{ "lvs reduce mos parallel tolerance\n", "one parameter or more" },
        .{ "lvs reduce mos semi_series tolerance l 1%\n", "on the series row" },
        .{ "lvs reduce mos parallel tolerance w 1% w 2%\n", "given twice" },
        .{ "lvs reduce mos parallel tolerance w 150%\n", "a fraction" },
        .{ "lvs reduce mos parallel\nlvs reduce mos parallel off\n", "already stated" },
        .{ "lvs reduction_priority parallel\nlvs reduction_priority series\n", "already stated" },
        .{ "lvs merge mos parallel w = w\n", "stands inside sum, min or max" },
        .{ "lvs merge mos parallel w = sum(sum(w))\n", "inside another" },
        .{ "lvs merge mos parallel w = log(w)\n", "unknown function `log`" },
        .{ "lvs merge mos parallel m = count()\n", "no rule writes" },
        .{ "lvs merge mos parallel w = sum(w) sum(w)\n", "expected an operator" },
        .{ "lvs merge mos parallel w = sum(w)\nlvs merge mos parallel w = max(w)\n", "already has a rule" },
        .{ "lvs trace mos w wd relative 1% relative 2%\n", "given twice" },
        .{ "lvs trace mos foo bar absolute 1nm\n", "relative tolerance only" },
        .{ "lvs trace mos w wd\nlvs trace mos w wx\n", "already traced" },
        .{ "lvs trace mos m mult relative 0.1\n", "agrees only exactly" },
        .{ "lvs subtypes loose\nlvs subtypes strict\n", "already stated" },
        .{ "lvs filter mos closed\n", "open or short" },
        .{ "lvs non_user_name \"a[b]\"\n", "`*`, `?` and `#` only" },
        .{ "lvs non_user_name \"nnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnn\"\n", "at most 127 characters" },
        .{ "lvs non_user_name \"n*\" \"n*\"\n", "already a non-user name" },
        .{ "lvs non_user_name\n", "one net-name pattern or more" },
        .{ "lvs equivalence_points\nlvs equivalence_points\n", "already on" },
        .{ "lvs filter_unused q\n", "none is given" },
        .{ "lvs filter_unused k both\nlvs filter_unused u reference\n", "already stated" },
    }) |c| {
        const text = try std.mem.concat(gpa, u8, &.{ devices, c[0] });
        defer gpa.free(text);
        try fx.oneError(text, c[1]);
    }
    for ([_][2][]const u8{
        .{ "lvs reduce \"pfet\" parallel\n", "not declared" },
        .{ "lvs reduce bjt parallel\n", "no device statement declares a bjt" },
        .{ "lvs reduce resistor semi_series\n", "no mos target" },
        .{ "lvs tolerance \"nfet\" w relative 1%\nlvs trace mos w wd\n", "has a tolerance already" },
        .{ "lvs ignore_parameter \"nfet\" w\nlvs trace \"nfet\" w wd\n", "is ignored" },
        .{ "lvs ignore \"cmim\"\nlvs filter \"cmim\" open\n", "ignored already" },
        .{ "lvs filter mos open\nlvs filter mos short both\n", "already filtered" },
        .{ "lvs filter_unused c reference\n", "no lvs supply" },
    }) |c| {
        const text = try std.mem.concat(gpa, u8, &.{ devices, c[0] });
        defer gpa.free(text);
        try fx.malformed(text, c[1]);
    }
}
