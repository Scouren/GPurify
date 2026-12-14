//! `matching_current` (GF180MCU MP.7) and `matching_dummies` (MP.4) on
//! hand-built matched groups (catalog ERC-H2), each under the plane's
//! symmetries; and the dummy law: adding a dummy never raises the dummy
//! findings.

const std = @import("std");
const Allocator = std.mem.Allocator;
const testing = std.testing;
const fixture = @import("../fixture.zig");
const Fixture = fixture.Fixture;
const Finding = fixture.Finding;
const Expect = fixture.Expect;
const pc = @import("../ported_circuit.zig");
const count = pc.count;
const board = @import("board.zig");
const Unit = board.Unit;
const Box = board.Box;
const a = board.a;
const af = board.a_flipped;
const b = board.b;
const bf = board.b_flipped;
const gpa = testing.allocator;

/// The dummy boards: units A and B in columns 0 and 1, in the group; a
/// dummy in column -1 and one in column 2 when asked, gate on net 4
/// (labelled `VSS`) unless `gate` says otherwise, outside the group.
const Dummies = struct { left: bool = false, right: bool = false, gate: usize = 4, marker: []const u8 = "mkn", w: i64 = 1000 };

// ---- private ----

/// A row of units in columns 0, 1, .. with the group over all of them.
fn row(arena: Allocator, nets: []const [3]usize) ![]const Unit {
    const out = try arena.alloc(Unit, nets.len);
    for (out, nets, 0..) |*u, n, k| u.* = .{ .col = @intCast(k), .nets = n };
    return out;
}

/// `matching_current`, hand-derived. Every unit's source is drawn on its
/// lower end along the channel, so its current runs from the end on net 0
/// (the shared end, or the lower net) toward +x for `a`/`b` and -x for the
/// flipped ones; the group's reference is the most common way. A A B B:
/// clean. A A' A A: A has one unit against, 1 against 0, or with
/// `balanced` 3 - 1 = 2. A A' alone: one against; balanced, clean. A A' A
/// A' A A' (three each way): 3 against, balanced clean. A A B' B': a tie,
/// the earliest unit's way the reference, so one device has 2 units
/// against. A, A and C from net 0 to net 2 with C reversed: net 0 holds
/// three channel ends, so it is every unit's "from" end and C runs
/// against, 1. A unit with a square gate has no channel axis: refused.
fn current(arena: Allocator, out: *std.ArrayList(Fixture)) !void {
    const c: [3]usize = .{ 2, 0, 2 };
    const cf: [3]usize = .{ 2, 2, 0 };
    const Case = struct { name: []const u8, nets: []const [3]usize, balanced: bool = false, findings: []const Finding = &.{} };
    const cases = [_]Case{
        .{ .name = "parallel", .nets = &.{ a, a, b, b } },
        .{ .name = "one-against", .nets = &.{ a, af, a, a }, .findings = &.{count(1)} },
        .{ .name = "one-against/balanced", .nets = &.{ a, af, a, a }, .balanced = true, .findings = &.{count(2)} },
        .{ .name = "pair", .nets = &.{ a, af }, .findings = &.{count(1)} },
        .{ .name = "pair/balanced", .nets = &.{ a, af }, .balanced = true },
        .{ .name = "three-each", .nets = &.{ a, af, a, af, a, af }, .findings = &.{count(3)} },
        .{ .name = "three-each/balanced", .nets = &.{ a, af, a, af, a, af }, .balanced = true },
        .{ .name = "device-reversed", .nets = &.{ a, a, bf, bf }, .findings = &.{count(2)} },
        .{ .name = "shared-source", .nets = &.{ a, a, c } },
        .{ .name = "shared-source/reversed", .nets = &.{ a, a, cf }, .findings = &.{count(1)} },
    };
    for (cases) |cs| try pc.everyPlacement(arena, out, .{
        .name = try std.fmt.allocPrint(arena, "erc/matching_current/{s}", .{cs.name}),
        .deck = try board.deck(arena, try std.fmt.allocPrint(arena, "rule mc matching_current(grp; balanced: {s})\n", .{if (cs.balanced) "true" else "false"})),
        .layout = try board.layout(arena, .{ .units = try row(arena, cs.nets), .group = board.rowGroup(@intCast(cs.nets.len)) }),
        .expect = try arena.dupe(Expect, &.{.{ .id = "mc", .findings = cs.findings, .examined = cs.nets.len }}),
    });
    try pc.everyPlacement(arena, out, .{
        .name = "erc/matching_current/square",
        .deck = try board.deck(arena, "rule mc matching_current(grp; balanced: false)\n"),
        .layout = try board.layout(arena, .{ .units = &.{ .{ .col = 0, .nets = a, .w = 200 }, .{ .col = 1, .nets = a, .w = 200 } }, .group = board.rowGroup(2) }),
        .expect = &.{.{ .id = "mc", .outcome = .refused }},
    });
}

fn dummyBoard(arena: Allocator, d: Dummies) !fixture.Layout {
    var units: std.ArrayList(Unit) = .empty;
    try units.appendSlice(arena, &.{ .{ .col = 0, .nets = a, .w = d.w }, .{ .col = 1, .nets = b, .w = d.w } });
    if (d.left) try units.append(arena, .{ .col = -1, .nets = .{ d.gate, 0, 3 }, .marker = d.marker, .w = d.w });
    if (d.right) try units.append(arena, .{ .col = 2, .nets = .{ d.gate, 0, 3 }, .marker = d.marker, .w = d.w });
    return board.layout(arena, .{ .units = units.items, .group = board.rowGroup(2), .labels = &.{ "", "", "", "", "VSS" } });
}

/// `matching_dummies`, hand-derived. Gates are 200 long at x `4000 k +
/// 1000`, so neighbouring gates are 3800 apart. Within 4 µm: A and B close
/// each other's inner side; each outer side needs a dummy, so none drawn
/// gives 2 findings (0 dummies against 1), one drawn 1, both 0. A dummy
/// whose gate is on an unlabelled net, or of another model (`pfet`), does
/// not count. Within 3799 nm nothing is close enough: every side of both
/// units is open, 4; within 3800 nm the dummies count. With no `ties`, a
/// gate on a supply the intent declares is a tie; without intent the row
/// is skipped. Square gates: refused.
fn dummies(arena: Allocator, out: *std.ArrayList(Fixture)) !void {
    const tied = "rule md matching_dummies(grp; within: 4um, ties: [\"VSS\"])\n";
    const Case = struct { name: []const u8, rows: []const u8 = tied, d: Dummies, findings: []const Finding = &.{}, outcome: fixture.Want = .ran, intent: ?[]const u8 = null };
    const vss = try pc.intentText(arena, &.{.{ .name = "d", .mv = 1800 }}, &.{.{ "VSS", "d", "ground" }});
    const cases = [_]Case{
        .{ .name = "none", .d = .{}, .findings = &.{ count(0), count(0) } },
        .{ .name = "left", .d = .{ .left = true }, .findings = &.{count(0)} },
        .{ .name = "both", .d = .{ .left = true, .right = true } },
        .{ .name = "untied", .d = .{ .left = true, .right = true, .gate = 1 }, .findings = &.{ count(0), count(0) } },
        .{ .name = "other-model", .d = .{ .left = true, .right = true, .marker = "mkp" }, .findings = &.{ count(0), count(0) } },
        .{ .name = "within-below", .rows = "rule md matching_dummies(grp; within: 3799nm, ties: [\"VSS\"])\n", .d = .{ .left = true, .right = true }, .findings = &.{ count(0), count(0), count(0), count(0) } },
        .{ .name = "within-at", .rows = "rule md matching_dummies(grp; within: 3800nm, ties: [\"VSS\"])\n", .d = .{ .left = true, .right = true } },
        .{ .name = "intent", .rows = "rule md matching_dummies(grp; within: 4um)\n", .d = .{ .left = true, .right = true }, .intent = vss },
        .{ .name = "intent/none", .rows = "rule md matching_dummies(grp; within: 4um)\n", .d = .{}, .intent = vss, .findings = &.{ count(0), count(0) } },
        .{ .name = "no-intent", .rows = "rule md matching_dummies(grp; within: 4um)\n", .d = .{ .left = true, .right = true }, .outcome = .skipped },
        .{ .name = "square", .d = .{ .left = true, .right = true, .w = 200 }, .outcome = .refused },
    };
    for (cases) |cs| try pc.everyPlacement(arena, out, .{
        .name = try std.fmt.allocPrint(arena, "erc/matching_dummies/{s}", .{cs.name}),
        .deck = try board.deck(arena, cs.rows),
        .layout = try dummyBoard(arena, cs.d),
        .intent = cs.intent,
        .expect = try arena.dupe(Expect, &.{.{ .id = "md", .outcome = cs.outcome, .findings = cs.findings }}),
    });
}

/// The `md` findings of `f`'s run.
fn dummyFindings(arena: Allocator, f: *const Fixture) !usize {
    const ran = try fixture.run(arena, f);
    var n: usize = 0;
    for (ran.findings) |fd| n += @intFromBool(std.mem.eql(u8, fd.id, "md"));
    return n;
}

// Oracle: the hand-derived current directions and dummy sides each case's
// doc comment works out, under three placements (as drawn, transposed far
// off, turned half way).
test "matching_current and matching_dummies report their derived findings" {
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var all: std.ArrayList(Fixture) = .empty;
    try current(arena, &all);
    try dummies(arena, &all);
    try fixture.checkAll(all.items);
}

// Oracle: metamorphic: a dummy added anywhere (beside the group or far
// from it, tied or not, of the units' model or another) never raises the
// number of dummy findings; each sequence adds dummies one at a time and
// ends where its hand count says.
test "adding a dummy never raises the dummy findings" {
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const Added = struct { col: i64, gate: usize = 4, marker: []const u8 = "mkn" };
    const Sequence = struct { added: []const Added, last: usize };
    // Columns -2 and 3 are 7800 past the outer gates, too far to count.
    const sequences = [_]Sequence{
        .{ .added = &.{ .{ .col = 3 }, .{ .col = -2, .gate = 1 }, .{ .col = 2 }, .{ .col = -1 } }, .last = 0 },
        .{ .added = &.{ .{ .col = 2, .gate = 2 }, .{ .col = -1, .marker = "mkp" }, .{ .col = -2 }, .{ .col = 3 } }, .last = 2 },
        .{ .added = &.{ .{ .col = 2 }, .{ .col = -1 }, .{ .col = 3 }, .{ .col = -2 } }, .last = 0 },
    };
    for (sequences, 0..) |seq, s| {
        var units: std.ArrayList(Unit) = .empty;
        try units.appendSlice(arena, &.{ .{ .col = 0, .nets = a }, .{ .col = 1, .nets = b } });
        var last: ?usize = null;
        for (0..seq.added.len + 1) |step| {
            if (step > 0) {
                const d = seq.added[step - 1];
                try units.append(arena, .{ .col = d.col, .nets = .{ d.gate, 0, 3 }, .marker = d.marker });
            }
            const f: Fixture = .{
                .name = try std.fmt.allocPrint(arena, "erc/matching_dummies/law/{d}/{d}", .{ s, step }),
                .deck = try board.deck(arena, "rule md matching_dummies(grp; within: 4um, ties: [\"VSS\"])\n"),
                .layout = try board.layout(arena, .{ .units = try arena.dupe(Unit, units.items), .group = board.rowGroup(2), .labels = &.{ "", "", "", "", "VSS" } }),
            };
            const n = try dummyFindings(arena, &f);
            if (last) |before| if (n > before) {
                std.debug.print("{s}: {d} dummy findings after {d}\n", .{ f.name, n, before });
                return error.TestUnexpectedResult;
            };
            last = n;
        }
        // Where the sequence ends: both outer sides tied, or neither.
        try testing.expectEqual(@as(?usize, seq.last), last);
    }
}
