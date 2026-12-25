//! The violation table: pushing rows, concatenating tables, and the
//! canonical order. Oracles: law and determinism; ordering tests shuffle
//! first, with a seed, because the claim is that the sort key is total.
//! Ported from crates/check/tests/report/violation_table.rs.
//!
//! One change: Rust's ratio-ordering test paired a `Ratio` measured with a
//! `Count` limit, which its own docs forbid and the Zig table cannot hold
//! (one kind per row); the limit is a ratio here.

const std = @import("std");
const testing = std.testing;
const geom = @import("geom");
const check = @import("check");
const testgen = @import("testgen");
const report = check.report;
const Measurement = report.Measurement;
const Severity = report.Severity;
const Violation = report.Violation;
const Violations = report.Violations;
const Rng = testgen.Rng;
const point = testgen.shapes.point;

const gpa = testing.allocator;

// ---- private ----

/// Two values in each of the six key fields, walked in exactly the promised
/// order, so the nested loops enumerate the answer. Fields outside the key
/// vary independently: `measured` is the position, `limit` counts down,
/// severity cycles with period three.
fn orderedCorpus() [64]Violation {
    var rows: [64]Violation = undefined;
    var n: u32 = 0;
    for ([_]u32{ 2, 5 }) |r| for ([_]u16{ 1, 8 }) |l| for ([_]i64{ -40, 40 }) |y| for ([_]i64{ -40, 40 }) |x|
        for ([_]u32{ 3, 7 }) |sa| for ([_]u32{ 11, 13 }) |sb| {
            rows[n] = .{
                .rule = @fromBackingInt(r),
                .layer = @fromBackingInt(l),
                .severity = severityFor(n),
                .at = point(x, y),
                .measured = .count(n),
                .limit = .count(1_000 - n),
                .shape_a = @fromBackingInt(sa),
                .shape_b = @fromBackingInt(sb),
            };
            n += 1;
        };
    return rows;
}

fn severityFor(tag: u32) Severity {
    return if (tag % 3 == 0) .warning else .@"error";
}

/// The ordered corpus plus a single-shape twin of every row; only that the
/// twins land in the same place under every input order is asserted.
fn totalityCorpus() [128]Violation {
    var rows: [128]Violation = undefined;
    const ordered = orderedCorpus();
    @memcpy(rows[0..64], &ordered);
    for (ordered, 64..) |row, tag| {
        var twin = row;
        twin.shape_b = report.no_shape;
        twin.measured = .count(@intCast(tag));
        twin.limit = .count(@intCast(1_000 - tag));
        twin.severity = severityFor(@intCast(tag));
        rows[tag] = twin;
    }
    return rows;
}

fn tableOf(rows: []const Violation) !Violations {
    var table: Violations = .{};
    errdefer table.deinit(gpa);
    for (rows) |row| try table.push(gpa, row);
    return table;
}

fn sortedFromShuffle(rows: []const Violation, seed: u64) !Violations {
    const shuffled = try gpa.dupe(Violation, rows);
    defer gpa.free(shuffled);
    var rng = Rng.init(seed);
    rng.shuffle(Violation, shuffled);
    var table = try tableOf(shuffled);
    errdefer table.deinit(gpa);
    try table.sortCanonical(gpa);
    try assertColumnsParallel(&table);
    return table;
}

fn render(table: *const Violations) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    for (0..table.len()) |i| {
        const line = try std.fmt.allocPrint(gpa, "{any}\n", .{table.get(@intCast(i))});
        defer gpa.free(line);
        try out.appendSlice(gpa, line);
    }
    return out.toOwnedSlice(gpa);
}

/// The SoA invariant with no compiler behind it.
fn assertColumnsParallel(table: *const Violations) !void {
    const rows = table.rule.items.len;
    inline for (.{ "layer", "severity", "at", "kind", "measured", "limit", "shape_a", "shape_b" }) |name| {
        try testing.expectEqual(rows, @field(table, name).items.len);
    }
}

fn lineLess(_: void, a: []u8, b: []u8) bool {
    return std.mem.lessThan(u8, a, b);
}

/// Every property of `table` sits on a row whose `at.y` its value encodes:
/// `w` the row's y as a length, `n` the same as a count, `w` before `n` on
/// each row; `rows` rows carry the pair.
fn expectPropertiesOnTheirRows(table: *const Violations, rows: usize) !void {
    try testing.expectEqual(2 * rows, table.props.items.len);
    try testing.expectEqual(table.props.items.len, table.prop_row.items.len);
    var last: ?u32 = null;
    for (table.prop_row.items, table.props.items) |r, p| {
        const y = table.at.items[r].y;
        if (@backingInt(p.name) == 1) {
            try testing.expectEqual(Measurement.length(y), p.value);
            last = r;
        } else {
            try testing.expectEqual(@as(u32, 2), @backingInt(p.name));
            try testing.expectEqual(Measurement.count(@intCast(y)), p.value);
            // The row's `w` came before its `n`.
            try testing.expectEqual(r, last.?);
        }
    }
}

/// The place, labels and property `pushBoth` gave the row whose `at.y` is
/// ten times its id: even ids are placed, ids not 1 mod 3 carry a property
/// worth their y. Every row of `t` must answer so, and `rows` there be.
fn expectPlaceAndProperties(t: *const Violations, rows: usize) !void {
    try testing.expectEqual(rows, t.len());
    var both: usize = 0;
    for (0..t.len()) |r| {
        const row: u32 = @intCast(r);
        const y = t.at.items[r].y;
        const id: u32 = @intCast(@divExact(y, 10));
        const place: report.Place = if (id % 2 == 0) .{ .step = .{ .route = @intCast(id / 3 % 2 + 1), .routes = 2 } } else .none;
        try testing.expectEqual(place, t.placeOf(row));
        try testing.expectEqual(id % 2 == 0, t.labelsOf(row) != null);
        var props: u32 = 0;
        for (t.prop_row.items, t.props.items) |at, p| if (at == row) {
            props += 1;
            try testing.expectEqual(Measurement.length(y), p.value);
        };
        try testing.expectEqual(@as(u32, @intFromBool(id % 3 != 1)), props);
        both += @intFromBool(place != .none and props != 0);
    }
    try testing.expect(both > 0);
}

fn freeLines(lines: *std.ArrayList([]u8)) void {
    for (lines.items) |l| gpa.free(l);
    lines.deinit(gpa);
}

test "a shape is named by its layer and its number there, and a table takes the names its rows need" {
    // Oracle: construct-from-answer. Three layers of 4, 0 and 3 shapes, one
    // row after another: rows 0 to 3 are layer 11's shapes 0 to 3, rows 4
    // to 6 layer 13's 0 to 2, whichever is named first; the empty layer 12
    // is never named. A row copied into another table (`pushRow`), or a
    // table appended to one (`extend`), is on the same shapes there.
    const want = [_]struct { u32, u32 }{ .{ 11, 0 }, .{ 11, 1 }, .{ 11, 2 }, .{ 11, 3 }, .{ 13, 0 }, .{ 13, 1 }, .{ 13, 2 } };
    var all: Violations = .{};
    defer all.deinit(gpa);
    try testing.expectEqual(null, all.layers.of(@fromBackingInt(0)));
    try all.layers.name(gpa, @fromBackingInt(13), @fromBackingInt(4));
    try testing.expectEqual(null, all.layers.of(@fromBackingInt(3)));
    try all.layers.name(gpa, @fromBackingInt(11), @fromBackingInt(0));
    try all.layers.name(gpa, @fromBackingInt(13), @fromBackingInt(4));
    for (want, 0..) |w, id| {
        const got = all.layers.of(@fromBackingInt(@as(u32, @intCast(id)))).?;
        try testing.expectEqual(w, .{ @backingInt(got.layer), got.number });
    }
    try testing.expectEqual(null, all.layers.of(report.no_shape));

    var row = orderedCorpus()[0];
    row.shape_a = @fromBackingInt(5);
    row.shape_b = report.no_shape;
    try all.push(gpa, row);
    row.shape_b = @fromBackingInt(2);
    try all.push(gpa, row);
    var copied: Violations = .{};
    defer copied.deinit(gpa);
    try copied.pushRow(gpa, &all, 0);
    try testing.expectEqual(@as(u32, 1), copied.layers.of(@fromBackingInt(5)).?.number);
    try testing.expectEqual(null, copied.layers.of(@fromBackingInt(2)));
    try copied.pushRow(gpa, &all, 1);
    try testing.expectEqual(@as(u32, 2), copied.layers.of(@fromBackingInt(2)).?.number);
    var joined: Violations = .{};
    defer joined.deinit(gpa);
    try joined.extend(gpa, &all);
    try testing.expectEqual(all.layers.of(@fromBackingInt(5)), joined.layers.of(@fromBackingInt(5)));
    try testing.expectEqual(all.layers.of(@fromBackingInt(2)), joined.layers.of(@fromBackingInt(2)));
}

test "sortCanonical orders by rule then layer then y then x then shapes" {
    // Oracle: construct-from-answer. The corpus is the cartesian product of
    // two values in each key field, enumerated in the promised order, so its
    // sorted form is known before any sort; shuffling makes the input
    // arbitrary.
    const rows = orderedCorpus();
    var expected = try tableOf(&rows);
    defer expected.deinit(gpa);
    for (0..16) |seed| {
        var actual = try sortedFromShuffle(&rows, seed);
        defer actual.deinit(gpa);
        try testgen.assertViolationsEq(&actual, &expected);
    }
}

test "sortCanonical gives one byte sequence whatever order the rows arrived in" {
    // Oracle: law, and the determinism gate. A total key makes the sorted
    // table a function of the set of rows, not of their arrival order.
    const rows = totalityCorpus();
    var first_table = try sortedFromShuffle(&rows, 0);
    defer first_table.deinit(gpa);
    const first = try render(&first_table);
    defer gpa.free(first);
    for (1..32) |seed| {
        var again_table = try sortedFromShuffle(&rows, seed);
        defer again_table.deinit(gpa);
        const again = try render(&again_table);
        defer gpa.free(again);
        try testgen.assertBytesIdentical("sortCanonical", first, again);
    }
}

test "sorting an already canonical table moves nothing" {
    // Oracle: law. Sorting under a total order is idempotent; the empty and
    // the one-row table are what a clean run produces.
    const rows = totalityCorpus();
    var table = try sortedFromShuffle(&rows, 101);
    defer table.deinit(gpa);
    const once = try render(&table);
    defer gpa.free(once);
    try table.sortCanonical(gpa);
    const twice = try render(&table);
    defer gpa.free(twice);
    try testgen.assertBytesIdentical("a second sortCanonical", once, twice);

    var empty: Violations = .{};
    try empty.sortCanonical(gpa);
    try testing.expectEqual(@as(u32, 0), empty.len());

    const single = orderedCorpus()[0..1];
    var one_row = try tableOf(single);
    defer one_row.deinit(gpa);
    try one_row.sortCanonical(gpa);
    var want = try tableOf(single);
    defer want.deinit(gpa);
    try testgen.assertViolationsEq(&one_row, &want);
}

test "sortCanonical preserves the multiset of rows" {
    // Oracle: law. A sort permutes; sorting one column apart from the rest
    // would leave rows that were never pushed. Compared as sorted renderings.
    const rows = totalityCorpus();
    var before = try tableOf(&rows);
    defer before.deinit(gpa);
    var after = try sortedFromShuffle(&rows, 77);
    defer after.deinit(gpa);
    var a: std.ArrayList([]u8) = .empty;
    defer freeLines(&a);
    var b: std.ArrayList([]u8) = .empty;
    defer freeLines(&b);
    for (0..before.len()) |i| try a.append(gpa, try std.fmt.allocPrint(gpa, "{any}", .{before.get(@intCast(i))}));
    for (0..after.len()) |i| try b.append(gpa, try std.fmt.allocPrint(gpa, "{any}", .{after.get(@intCast(i))}));
    std.mem.sortUnstable([]u8, a.items, {}, lineLess);
    std.mem.sortUnstable([]u8, b.items, {}, lineLess);
    for (a.items, b.items) |x, y| try testing.expectEqualStrings(x, y);
}

test "a pushed row reads back out of the columns unchanged" {
    // Oracle: law. `push` is the inverse of reading the columns back; `len`
    // counts what was pushed at every step, the empty table included.
    const rows = orderedCorpus();
    var table: Violations = .{};
    defer table.deinit(gpa);
    try testing.expectEqual(@as(u32, 0), table.len());
    for (rows, 1..) |row, count| {
        try table.push(gpa, row);
        try testing.expectEqual(@as(u32, @intCast(count)), table.len());
    }
    try assertColumnsParallel(&table);
    var want = try tableOf(&rows);
    defer want.deinit(gpa);
    try testgen.assertViolationsEq(&table, &want);
}

test "get returns the row that was pushed at that index" {
    // Oracle: law. `get` and `push` are the two halves of one round trip.
    const rows = orderedCorpus();
    var table: Violations = .{};
    defer table.deinit(gpa);
    for (rows) |row| try table.push(gpa, row);
    for (rows, 0..) |row, i| try testing.expectEqualDeep(row, table.get(@intCast(i)));
}

test "concatenation order is invisible after the canonical sort" {
    // Oracle: law. The same rows split anywhere, extended in either order,
    // sort to the same table, and to the known answer; before the sort,
    // `extend` appends.
    const rows = orderedCorpus();
    var expected = try tableOf(&rows);
    defer expected.deinit(gpa);
    for (0..8) |seed| {
        var rng = Rng.init(seed);
        var shuffled = rows;
        rng.shuffle(Violation, &shuffled);
        const split: usize = @intCast(rng.below(shuffled.len));
        var head = try tableOf(shuffled[0..split]);
        defer head.deinit(gpa);
        var tail = try tableOf(shuffled[split..]);
        defer tail.deinit(gpa);

        var forwards = try tableOf(shuffled[0..split]);
        defer forwards.deinit(gpa);
        try forwards.extend(gpa, &tail);
        try assertColumnsParallel(&forwards);
        var whole = try tableOf(&shuffled);
        defer whole.deinit(gpa);
        try testgen.assertViolationsEq(&forwards, &whole);
        try forwards.sortCanonical(gpa);

        var backwards = try tableOf(shuffled[split..]);
        defer backwards.deinit(gpa);
        try backwards.extend(gpa, &head);
        try backwards.sortCanonical(gpa);

        try testgen.assertViolationsEq(&forwards, &expected);
        try testgen.assertViolationsEq(&backwards, &expected);
    }
}

test "extending by an empty table changes nothing" {
    // Oracle: law. Extending by an empty table is the identity: what a
    // gatherer does on every rule that found nothing.
    const rows = orderedCorpus();
    var table = try tableOf(&rows);
    defer table.deinit(gpa);
    const empty: Violations = .{};
    try table.extend(gpa, &empty);
    try assertColumnsParallel(&table);
    var want = try tableOf(&rows);
    defer want.deinit(gpa);
    try testgen.assertViolationsEq(&table, &want);
}

test "a warning never outranks an error" {
    // Oracle: the documented order, `warning < error`, so the max over a
    // run's findings is its worst.
    try testing.expect(@backingInt(Severity.warning) < @backingInt(Severity.@"error"));
    try testing.expectEqual(Severity.@"error", @as(Severity, @fromBackingInt(@max(@backingInt(Severity.@"error"), @backingInt(Severity.warning)))));
}

test "rows differing only in a ratio sort by its numeric value" {
    // Oracle: law. Rows equal in every key field but a ratio sort by the
    // ratio in numeric order, the sign deciding first: the input is the
    // answer reversed.
    const ratios = [_]f64{ -3.0, -0.5, -0.0, 0.25, 2.0, 1e300 };
    var rows: [ratios.len]Violation = undefined;
    for (&rows, 0..) |*r, i| r.* = .{
        .rule = @fromBackingInt(1),
        .layer = @fromBackingInt(1),
        .severity = .@"error",
        .at = point(0, 0),
        .measured = .ratio(ratios[ratios.len - 1 - i]),
        .limit = .ratio(0),
        .shape_a = @fromBackingInt(0),
        .shape_b = report.no_shape,
    };
    var table = try tableOf(&rows);
    defer table.deinit(gpa);
    try table.sortCanonical(gpa);
    for (ratios, 0..) |want, i| try testing.expectEqual(@as(u64, @bitCast(want)), @as(u64, @bitCast(table.get(@intCast(i)).measured.float())));
}

test "a fix hint follows its row through the sort, extend and truncate" {
    // Oracle: law. The sparse hint column is part of its row: after a sort
    // the row carrying the hint still carries it, `extend` offsets it, and
    // `truncate` drops it with its row.
    const rows = orderedCorpus();
    var table = try tableOf(&rows);
    defer table.deinit(gpa);
    try table.setFix(gpa, 5, .area(42));
    const tagged = table.get(5);
    var reversed: Violations = .{};
    defer reversed.deinit(gpa);
    var i: u32 = table.len();
    while (i > 0) {
        i -= 1;
        try reversed.pushRow(gpa, &table, i);
    }
    try reversed.sortCanonical(gpa);
    for (0..reversed.len()) |r| {
        const has = reversed.fixOf(@intCast(r)) != null;
        try testing.expectEqual(std.meta.eql(reversed.get(@intCast(r)), tagged), has);
    }
    try table.extend(gpa, &reversed);
    try testing.expect(table.fixOf(5 + rows.len) != null);
    table.truncate(rows.len);
    try testing.expectEqual(@as(usize, 1), table.fix_row.items.len);
}

test "a short's labels follow their row through the sort, extend and truncate" {
    // Oracle: law, as the fix hint's: the sparse label column is part of its
    // row through `pushRow`, the sort, `extend` and `truncate`.
    const rows = orderedCorpus();
    var table = try tableOf(&rows);
    defer table.deinit(gpa);
    const names: [2]geom.StrId = .{ @fromBackingInt(3), @fromBackingInt(4) };
    try table.setLabels(gpa, 5, names);
    const tagged = table.get(5);
    var reversed: Violations = .{};
    defer reversed.deinit(gpa);
    var i: u32 = table.len();
    while (i > 0) {
        i -= 1;
        try reversed.pushRow(gpa, &table, i);
    }
    try reversed.sortCanonical(gpa);
    for (0..reversed.len()) |r| {
        const has = reversed.labelsOf(@intCast(r));
        try testing.expectEqual(std.meta.eql(reversed.get(@intCast(r)), tagged), has != null);
        if (has) |got| try testing.expectEqual(names, got);
    }
    try table.extend(gpa, &reversed);
    try testing.expect(table.labelsOf(5 + rows.len) != null);
    table.truncate(rows.len);
    try testing.expectEqual(@as(usize, 1), table.label_row.items.len);
}

test "every row's labels and place, set in any order and some replaced, survive the sort, extend and truncate" {
    // Oracle: model. A dense array keyed by each row's own `measured` (its
    // place in the corpus) holds the last pair and place set on it; the
    // sparse columns must answer the same for every row, and keep their
    // rows ascending.
    const rows = orderedCorpus();
    var rng = Rng.init(0x1abe15);
    for (0..8) |_| {
        var shuffled = rows;
        rng.shuffle(Violation, &shuffled);
        var table = try tableOf(&shuffled);
        defer table.deinit(gpa);
        var model: [rows.len]?[2]geom.StrId = @splat(null);
        var placed: [rows.len]report.Place = @splat(.none);
        for (0..3 * rows.len / 2) |_| {
            const row: u32 = @intCast(rng.below(rows.len));
            const first: u32 = @intCast(rng.below(100));
            const names: [2]geom.StrId = .{ @fromBackingInt(first), @fromBackingInt(first + 1) };
            try table.setLabels(gpa, row, names);
            const id: usize = @intCast(table.get(row).measured.exact());
            model[id] = names;
            if (rng.below(2) == 0) {
                const place: report.Place = if (rng.below(2) == 0) .cut else .{ .step = .{ .route = 1, .routes = 2 } };
                table.setPlace(row, place);
                placed[id] = place;
            }
        }
        try table.sortCanonical(gpa);
        var twice: Violations = .{};
        defer twice.deinit(gpa);
        try twice.extend(gpa, &table);
        try twice.extend(gpa, &table);
        for ([_]*const Violations{ &table, &twice }) |t| {
            for (t.label_row.items[1..], t.label_row.items[0 .. t.label_row.items.len - 1]) |r, before| try testing.expect(before < r);
            for (0..t.len()) |r| {
                const id: usize = @intCast(t.get(@intCast(r)).measured.exact());
                try testing.expectEqual(model[id], t.labelsOf(@intCast(r)));
                try testing.expectEqual(placed[id], t.placeOf(@intCast(r)));
            }
        }
        twice.truncate(rows.len);
        try testing.expectEqualSlices(u32, table.label_row.items, twice.label_row.items);
    }
}

test "an LVS difference follows its row through the sort, extend and truncate" {
    // Oracle: model, as for the labels: a random half of the rows are about
    // a parameter numbered as the row's own `measured`, its place in the
    // corpus, and stay so; the rest are about none.
    const rows = orderedCorpus();
    var rng = Rng.init(0xd1ff);
    for (0..8) |_| {
        var shuffled = rows;
        rng.shuffle(Violation, &shuffled);
        var table = try tableOf(&shuffled);
        defer table.deinit(gpa);
        var model: [rows.len]?report.Difference = @splat(null);
        for (&shuffled, 0..) |*row, at| {
            if (rng.below(2) == 0) continue;
            const id: usize = @intCast(row.measured.exact());
            model[id] = .{ .what = .{ .param = @fromBackingInt(@as(u32, @intCast(id))) } };
            try table.differences.append(gpa, @intCast(at), model[id].?);
        }
        try table.sortCanonical(gpa);
        var twice: Violations = .{};
        defer twice.deinit(gpa);
        for (0..table.len()) |r| try twice.pushRow(gpa, &table, @intCast(r));
        try twice.extend(gpa, &table);
        for ([_]*const Violations{ &table, &twice }) |t| for (0..t.len()) |r| {
            const id: usize = @intCast(t.get(@intCast(r)).measured.exact());
            const got: ?report.Difference = if (t.differences.of(@intCast(r))) |x| x.* else null;
            try testing.expectEqualDeep(model[id], got);
        };
        twice.truncate(rows.len);
        try testing.expectEqualSlices(u32, table.differences.row.items, twice.differences.row.items);
    }
}

test "placed rows of one rule list short by short, route by route, step by step" {
    // Oracle: model. Steps of two shorts' routes pushed shuffled, each at a
    // random point, sort to the order a nested loop over (short, route,
    // step) writes them, whatever their points; an unplaced row of the
    // same rule sorts first, and a row of an earlier rule before all.
    const rule: geom.StrId = @fromBackingInt(9);
    const shorts = [2][2]geom.StrId{ .{ @fromBackingInt(3), @fromBackingInt(4) }, .{ @fromBackingInt(5), @fromBackingInt(6) } };
    const lengths = [3]u32{ 3, 1, 4 };
    var rng = Rng.init(0x9ace5);
    for (0..8) |_| {
        var expected: std.ArrayList([4]u32) = .empty;
        defer expected.deinit(gpa);
        for (0..2) |s| for (lengths, 1..) |n, route| for (1..n + 1) |step| try expected.append(gpa, .{ @intCast(s), @intCast(route), @intCast(step), n });
        const order = try gpa.dupe([4]u32, expected.items);
        defer gpa.free(order);
        rng.shuffle([4]u32, order);
        var table: Violations = .{};
        defer table.deinit(gpa);
        for (order) |e| {
            const x: i64 = @intCast(rng.below(1000));
            try table.push(gpa, .{ .rule = rule, .layer = @fromBackingInt(1), .severity = .@"error", .at = point(x, -x), .measured = .count(e[2]), .limit = .count(e[3]), .shape_a = @fromBackingInt(@as(u32, @intCast(x))), .shape_b = report.no_shape });
            try table.setLabels(gpa, table.len() - 1, shorts[e[0]]);
            table.setPlace(table.len() - 1, .{ .step = .{ .route = @intCast(e[1]), .routes = 3 } });
        }
        try table.push(gpa, .{ .rule = rule, .layer = @fromBackingInt(1), .severity = .@"error", .at = point(5000, 5000), .measured = .count(1), .limit = .count(1), .shape_a = report.no_shape, .shape_b = report.no_shape });
        try table.push(gpa, .{ .rule = @fromBackingInt(2), .layer = @fromBackingInt(1), .severity = .@"error", .at = point(9000, 9000), .measured = .count(1), .limit = .count(1), .shape_a = report.no_shape, .shape_b = report.no_shape });
        try table.sortCanonical(gpa);
        try testing.expectEqual(@as(geom.StrId, @fromBackingInt(2)), table.get(0).rule);
        try testing.expectEqual(report.Place.none, table.placeOf(1));
        for (expected.items, 2..) |e, r| {
            const row: u32 = @intCast(r);
            try testing.expectEqual(shorts[e[0]], table.labelsOf(row).?);
            try testing.expectEqual(e[1], table.placeOf(row).step.route);
            try testing.expectEqual(@as(i128, e[2]), table.get(row).measured.exact());
        }
    }
}

test "a row with both a place and properties keeps both through sort, extend, pushRow and truncate" {
    // Oracle: model. A row's `at.y` names it, and the place, labels and
    // property it was given follow from that name alone
    // (`expectPlaceAndProperties`); every reorder, copy and cut of the table
    // must still answer so, row by row.
    const n = 12;
    var ids: [n]u32 = undefined;
    for (&ids, 0..) |*id, i| id.* = @intCast(i);
    var rng = Rng.init(0xb07e);
    rng.shuffle(u32, &ids);
    var table: Violations = .{};
    defer table.deinit(gpa);
    for (ids) |id| {
        const y: i64 = @as(i64, id) * 10;
        try table.push(gpa, .{ .rule = @fromBackingInt(3), .layer = @fromBackingInt(1), .severity = .@"error", .at = point(0, y), .measured = .count(id % 3 + 1), .limit = .count(3), .shape_a = report.no_shape, .shape_b = report.no_shape });
        const row = table.len() - 1;
        if (id % 2 == 0) {
            try table.setLabels(gpa, row, .{ @fromBackingInt(5), @fromBackingInt(6) });
            table.setPlace(row, .{ .step = .{ .route = @intCast(id / 3 % 2 + 1), .routes = 2 } });
        }
        if (id % 3 != 1) try table.addProperty(gpa, row, .{ .name = @fromBackingInt(1), .value = .length(y) });
    }
    try expectPlaceAndProperties(&table, n);
    try table.sortCanonical(gpa);
    try expectPlaceAndProperties(&table, n);
    var twice: Violations = .{};
    defer twice.deinit(gpa);
    try twice.extend(gpa, &table);
    try twice.extend(gpa, &table);
    try expectPlaceAndProperties(&twice, 2 * n);
    try twice.pushRow(gpa, &table, table.prop_row.items[0]);
    try expectPlaceAndProperties(&twice, 2 * n + 1);
    try twice.sortCanonical(gpa);
    try expectPlaceAndProperties(&twice, 2 * n + 1);
    twice.truncate(n + 3);
    try expectPlaceAndProperties(&twice, n + 3);
}

test "a property follows its row through sort, extend, pushRow and truncate" {
    // Oracle: law, construct-from-answer. Each property's value encodes its
    // row's own `at.y`, so whatever reorders or copies the rows (the flat
    // DRC path copies every finding through `extend`, the run sorts them
    // canonically), a property read back must agree with the row it sits
    // on, keep its place among the row's properties, and be counted once.
    const ys = [_]i64{ 30, 10, 50, 20, 0, 40 };
    var table: Violations = .{};
    defer table.deinit(gpa);
    var rng = Rng.init(0x5eed);
    var order = ys;
    rng.shuffle(i64, &order);
    var carried_ys: std.ArrayList(i64) = .empty;
    defer carried_ys.deinit(gpa);
    for (order, 0..) |y, i| {
        try table.push(gpa, .{ .rule = @fromBackingInt(3), .layer = @fromBackingInt(1), .severity = .@"error", .at = point(0, y), .measured = .count(1), .limit = .count(2), .shape_a = report.no_shape, .shape_b = report.no_shape });
        if (i % 2 == 1) continue;
        try carried_ys.append(gpa, y);
        try table.addProperty(gpa, @intCast(i), .{ .name = @fromBackingInt(1), .value = .length(y) });
        try table.addProperty(gpa, @intCast(i), .{ .name = @fromBackingInt(2), .value = .count(@intCast(y)) });
    }
    try expectPropertiesOnTheirRows(&table, 3);
    try table.sortCanonical(gpa);
    try expectPropertiesOnTheirRows(&table, 3);
    var copy: Violations = .{};
    defer copy.deinit(gpa);
    try copy.push(gpa, .{ .rule = @fromBackingInt(9), .layer = @fromBackingInt(1), .severity = .@"error", .at = point(0, 99), .measured = .count(1), .limit = .count(2), .shape_a = report.no_shape, .shape_b = report.no_shape });
    try copy.extend(gpa, &table);
    try expectPropertiesOnTheirRows(&copy, 3);
    const carried = for (table.prop_row.items) |r| (break r) else unreachable;
    try copy.pushRow(gpa, &table, carried);
    try expectPropertiesOnTheirRows(&copy, 4);
    try copy.sortCanonical(gpa);
    try expectPropertiesOnTheirRows(&copy, 4);
    // Truncation keeps the properties of the rows it keeps: those whose y
    // was given properties when built.
    copy.truncate(3);
    var kept: usize = 0;
    for (copy.at.items) |p| kept += @intFromBool(std.mem.indexOfScalar(i64, carried_ys.items, p.y) != null);
    try expectPropertiesOnTheirRows(&copy, kept);
}
