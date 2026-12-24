//! User names and equivalence points (report id L23): `lvs
//! equivalence_points` pairs every net two sides name alike, `lvs
//! non_user_name` takes the names a tool generated out of it. The oracle is
//! a brute force over every net bijection that keeps the devices and maps
//! each user name onto itself, sharing no code with the refinement.

const std = @import("std");
const testing = std.testing;
const geom = @import("geom");
const StrId = geom.StrId;
const StrTable = geom.StrTable;
const ingest = @import("ingest");
const LvsControls = ingest.deck.LvsControls;
const check = @import("check");
const lvs = check.lvs;
const Graph = lvs.Graph;
const Rng = @import("testgen").Rng;
const common = @import("common.zig");
const id = common.id;
const gpa = testing.allocator;

const max_nets = 6;

const max_devs = 6;

/// A resistor's value, the one parameter the circuits state.
const value = id(60);

/// Resistors on numbered nets, each net maybe named (an index into the
/// test's name list).
const Circuit = struct {
    ends: [max_devs][2]u8 = undefined,
    ohms: [max_devs]u8 = undefined,
    devs: u8 = 0,
    name: [max_nets]?u8 = @splat(null),
};

// ---- private ----

/// A random circuit with every one of `max_nets` nets touched.
fn randomCircuit(rng: *Rng) Circuit {
    while (true) {
        var c: Circuit = .{ .devs = max_devs };
        var touched: [max_nets]bool = @splat(false);
        for (0..max_devs) |d| {
            const a: u8 = @intCast(rng.below(max_nets));
            const b: u8 = @intCast((a + 1 + rng.below(max_nets - 1)) % max_nets);
            c.ends[d] = .{ a, b };
            c.ohms[d] = @intCast(1 + rng.below(2));
            touched[a] = true;
            touched[b] = true;
        }
        if (std.mem.allEqual(bool, &touched, true)) return c;
    }
}

/// `c` with its nets renumbered by `perm` (old net `n` becomes `perm[n]`),
/// names travelling with them, devices in reverse.
fn permuted(c: *const Circuit, perm: []const u8) Circuit {
    var out: Circuit = .{ .devs = c.devs };
    for (0..c.devs) |d| {
        const from = c.devs - 1 - d;
        out.ends[d] = .{ perm[c.ends[from][0]], perm[c.ends[from][1]] };
        out.ohms[d] = c.ohms[from];
    }
    for (0..max_nets) |n| out.name[perm[n]] = c.name[n];
    return out;
}

/// The oracle: some net bijection maps `a`'s resistors onto `b`'s, and
/// each net named `k` with `user[k]` onto `b`'s net of that name.
fn oracleMatches(a: *const Circuit, b: *const Circuit, user: []const bool) bool {
    var perm: [max_nets]u8 = .{ 0, 1, 2, 3, 4, 5 };
    return permutations(a, b, user, &perm, 0);
}

fn permutations(a: *const Circuit, b: *const Circuit, user: []const bool, perm: *[max_nets]u8, at: usize) bool {
    if (at == max_nets) return fits(a, b, user, perm);
    for (at..max_nets) |i| {
        std.mem.swap(u8, &perm[at], &perm[i]);
        const found = permutations(a, b, user, perm, at + 1);
        std.mem.swap(u8, &perm[at], &perm[i]);
        if (found) return true;
    }
    return false;
}

fn fits(a: *const Circuit, b: *const Circuit, user: []const bool, perm: *const [max_nets]u8) bool {
    for (0..max_nets) |n| {
        const name = a.name[n] orelse continue;
        if (!user[name]) continue;
        // The image carries the name; a name the other side lacks binds nothing.
        const elsewhere = for (b.name) |m| (if (m == name) break true) else false;
        if (elsewhere and b.name[perm[n]] != name) return false;
    }
    var used: [max_devs]bool = @splat(false);
    for (0..a.devs) |d| {
        const x = perm[a.ends[d][0]];
        const y = perm[a.ends[d][1]];
        const hit = for (0..b.devs) |e| {
            const be = b.ends[e];
            if (!used[e] and a.ohms[d] == b.ohms[e] and ((be[0] == x and be[1] == y) or (be[0] == y and be[1] == x))) break e;
        } else null;
        used[hit orelse return false] = true;
    }
    return true;
}

fn graphOf(c: *const Circuit, names: []const StrId) !Graph {
    var b = common.GraphBuilder.init(max_nets);
    defer b.deinit();
    for (0..c.devs) |d| {
        _ = try b.deviceWithParams(.resistor, common.res, &.{ .{ .{ .pin = 0 }, c.ends[d][0] }, .{ .{ .pin = 0 }, c.ends[d][1] } }, &.{.{ value, @floatFromInt(c.ohms[d]) }});
    }
    for (c.name, 0..) |k, n| if (k) |i| try b.nameNet(@intCast(n), names[i]);
    return b.finish();
}

fn lvsMatches(layout: *const Circuit, reference: *const Circuit, names: []const StrId, strings: *const StrTable, controls: *const LvsControls) !bool {
    var lg = try graphOf(layout, names);
    defer lg.deinit(gpa);
    var rg = try graphOf(reference, names);
    defer rg.deinit(gpa);
    var options = common.decisive();
    options.strings = strings;
    var r = try common.compareWith(&lg, &rg, options, controls);
    defer r.deinit(gpa);
    return switch (r.verdict) {
        .match => true,
        .mismatch => false,
        .inconclusive => error.TestUnexpectedResult,
    };
}

/// A reference implementation of the pattern language: plain recursion.
fn slowMatches(pattern: []const u8, text: []const u8) bool {
    if (pattern.len == 0) return text.len == 0;
    return switch (pattern[0]) {
        '*' => slowMatches(pattern[1..], text) or (text.len > 0 and slowMatches(pattern, text[1..])),
        '#' => slowMatches(pattern[1..], text) or (text.len > 0 and std.ascii.isDigit(text[0]) and slowMatches(pattern, text[1..])),
        '?' => text.len > 0 and slowMatches(pattern[1..], text[1..]),
        else => |c| text.len > 0 and text[0] == c and slowMatches(pattern[1..], text[1..]),
    };
}

// ---- tests ----

test "name patterns match as the recursion does" {
    // Oracle: the spec examples, then a reference implementation (plain
    // recursion, `slowMatches`) on random patterns and names over a small
    // alphabet, every one compared.
    const names = lvs.names;
    try testing.expect(names.nameMatches("n#", "n", false));
    try testing.expect(names.nameMatches("n#", "n42", false));
    try testing.expect(!names.nameMatches("n#", "net4", false));
    try testing.expect(!names.nameMatches("n#", "n4a", false));
    try testing.expect(names.nameMatches("net*", "net", false));
    try testing.expect(names.nameMatches("_?", "_x", false));
    try testing.expect(!names.nameMatches("_?", "_", false));
    var rng = Rng.init(0x23);
    const alphabet = "n1e*?#";
    for (0..4000) |_| {
        var pattern: [6]u8 = undefined;
        var text: [7]u8 = undefined;
        const pl = rng.below(pattern.len + 1);
        const tl = rng.below(text.len + 1);
        for (pattern[0..pl]) |*c| c.* = alphabet[rng.below(alphabet.len)];
        // Names hold no metacharacters.
        for (text[0..tl]) |*c| c.* = alphabet[rng.below(3)];
        try testing.expectEqual(slowMatches(pattern[0..pl], text[0..tl]), names.nameMatches(pattern[0..pl], text[0..tl], false));
    }
}

test "equivalence points pair the nets two sides name alike" {
    // Oracle: the brute force (`oracleMatches`) with every name a user's.
    // The layout is the reference renumbered, so it always matches without
    // the control; with it, each name binds its net, and half the layouts
    // carry one name on another net, which matches only where the brute
    // force finds a bijection mapping each name onto itself.
    var strings: StrTable = .empty;
    defer strings.deinit(gpa);
    const names = [_]StrId{ try strings.intern(gpa, "a"), try strings.intern(gpa, "b"), try strings.intern(gpa, "c") };
    const user = [_]bool{ true, true, true };
    var rng = Rng.init(0x2323);
    var refused: usize = 0;
    for (0..80) |_| {
        var reference = randomCircuit(&rng);
        var nets: [max_nets]u8 = .{ 0, 1, 2, 3, 4, 5 };
        rng.shuffle(u8, &nets);
        for (names, 0..) |_, k| reference.name[nets[k]] = @intCast(k);
        var perm: [max_nets]u8 = .{ 0, 1, 2, 3, 4, 5 };
        rng.shuffle(u8, &perm);
        var layout = permuted(&reference, &perm);
        if (rng.below(2) == 0) {
            // One name moved to an unnamed net.
            const from = perm[nets[0]];
            const to = perm[nets[3]];
            layout.name[to] = layout.name[from];
            layout.name[from] = null;
        }
        try testing.expect(try lvsMatches(&layout, &reference, &names, &strings, &.{}));
        const want = oracleMatches(&layout, &reference, &user);
        refused += @intFromBool(!want);
        try testing.expectEqual(want, try lvsMatches(&layout, &reference, &names, &strings, &.{ .equivalence_points = true }));
    }
    try testing.expect(refused > 10);
}

test "renaming tool-generated nets never changes the verdict" {
    // Oracle: metamorphic, then the brute force. Two user names `a`, `b`
    // and three tool names `n1`..`n3`; the layout is the reference
    // renumbered with the tool names shuffled among their nets. Under
    // `non_user_name "n#"` the tool names bind nothing, so it matches
    // exactly where the brute force with the users' names does (always);
    // without the row they bind, and the verdict is the brute force's with
    // every name.
    var strings: StrTable = .empty;
    defer strings.deinit(gpa);
    var names: [5]StrId = undefined;
    for ([_][]const u8{ "a", "b", "n1", "n2", "n3" }, &names) |text, *slot| slot.* = try strings.intern(gpa, text);
    const users = [_]bool{ true, true, false, false, false };
    const everyone = [_]bool{ true, true, true, true, true };
    var rng = Rng.init(0x0123);
    var bound: usize = 0;
    for (0..60) |_| {
        var reference = randomCircuit(&rng);
        var nets: [max_nets]u8 = .{ 0, 1, 2, 3, 4, 5 };
        rng.shuffle(u8, &nets);
        for (0..5) |k| reference.name[nets[k]] = @intCast(k);
        var perm: [max_nets]u8 = .{ 0, 1, 2, 3, 4, 5 };
        rng.shuffle(u8, &perm);
        var layout = permuted(&reference, &perm);
        var tool = [_]u8{ 2, 3, 4 };
        rng.shuffle(u8, &tool);
        for (&layout.name) |*k| {
            if (k.*) |i| if (i >= 2) {
                k.* = tool[i - 2];
            };
        }
        const patterned: LvsControls = .{ .equivalence_points = true, .non_user_name = &.{"n#"} };
        try testing.expect(oracleMatches(&layout, &reference, &users));
        try testing.expect(try lvsMatches(&layout, &reference, &names, &strings, &patterned));
        const want = oracleMatches(&layout, &reference, &everyone);
        bound += @intFromBool(!want);
        try testing.expectEqual(want, try lvsMatches(&layout, &reference, &names, &strings, &.{ .equivalence_points = true }));
    }
    try testing.expect(bound > 10);
}

/// A resistor between two nets, the first named `used`, and one net on no
/// device per entry of `idle`, named or not, in that order after them.
fn withIdle(used: ?StrId, idle: []const ?StrId) !Graph {
    var b = common.GraphBuilder.init(@intCast(2 + idle.len));
    defer b.deinit();
    _ = try b.deviceWithParams(.resistor, common.res, &.{ .{ .{ .pin = 0 }, 0 }, .{ .{ .pin = 0 }, 1 } }, &.{.{ value, 5 }});
    if (used) |n| try b.nameNet(0, n);
    for (idle, 2..) |name, net| if (name) |n| {
        try b.nameNet(@intCast(net), n);
        try b.port(@intCast(net));
    };
    return b.finish();
}

test "a labelled wire on no device is a net the other side must have" {
    // Oracle: hand-worked. The reference has a resistor and the unused port
    // p. A layout with a second labelled wire has a net named `stray` that
    // no reference net is, and it alone is to blame, whether p is there too
    // or not; the same wire without its label is nothing to compare.
    const p = id(70);
    const stray = id(72);
    var reference = try withIdle(null, &.{p});
    defer reference.deinit(gpa);
    const Case = struct { idle: []const ?StrId, stray: ?u32, missing: bool };
    for ([_]Case{
        .{ .idle = &.{ p, stray }, .stray = 3, .missing = false },
        .{ .idle = &.{ stray, null, p }, .stray = 2, .missing = false },
        .{ .idle = &.{stray}, .stray = 2, .missing = true },
        .{ .idle = &.{ null, p }, .stray = null, .missing = false },
    }) |case| {
        var layout = try withIdle(null, case.idle);
        defer layout.deinit(gpa);
        var r = try common.compareWith(&layout, &reference, common.decisive(), &.{});
        defer r.deinit(gpa);
        try testing.expectEqual(case.stray == null and !case.missing, r.verdict == .match);
        try testing.expectEqual(@as(usize, @intFromBool(case.stray != null)) + @intFromBool(case.missing), r.found.items.len);
        for (r.found.items) |d| {
            const side = d.unpaired_net.side;
            try testing.expectEqual(if (side == .layout) case.stray.? else 2, d.unpaired_net.net);
        }
    }
}

test "a port no device uses pairs by its name alone" {
    // Oracle: hand-worked. The reference has a resistor and the unused ports
    // p and q. A layout with an idle net of each name is that circuit,
    // whatever unlabelled wires it has besides; one without a label q, or
    // with q on the resistor, has no port q, and q is the net to blame. As
    // many idle nets on both sides, or fewer, never make up for the name.
    const p = id(70);
    const q = id(71);
    var reference = try withIdle(null, &.{ p, q });
    defer reference.deinit(gpa);
    const Case = struct { used: ?StrId = null, idle: []const ?StrId, matches: bool };
    var wrong: usize = 0;
    for ([_]Case{
        .{ .idle = &.{ p, q }, .matches = true },
        .{ .idle = &.{ q, p }, .matches = true },
        .{ .idle = &.{ null, q, null, p, null }, .matches = true },
        .{ .idle = &.{p}, .matches = false },
        .{ .idle = &.{ p, null }, .matches = false },
        .{ .idle = &.{ null, p, null }, .matches = false },
        .{ .idle = &.{ p, id(72) }, .matches = false },
        .{ .used = q, .idle = &.{ p, null }, .matches = false },
        .{ .used = q, .idle = &.{p}, .matches = false },
        .{ .used = q, .idle = &.{ null, null, p }, .matches = false },
    }, 0..) |case, k| {
        var layout = try withIdle(case.used, case.idle);
        defer layout.deinit(gpa);
        var r = try common.compareWith(&layout, &reference, common.decisive(), &.{});
        defer r.deinit(gpa);
        var blamed = [2]bool{ false, false };
        for (r.found.items) |d| for (&blamed, 2..) |*b, net| {
            b.* = b.* or common.blamesNet(d, .reference, @intCast(net));
        };
        if ((r.verdict == .match) == case.matches and !blamed[0] and blamed[1] != case.matches) continue;
        wrong += 1;
        std.debug.print("case {d}: {t}, p blamed {}, q blamed {}\n", .{ k, r.verdict, blamed[0], blamed[1] });
    }
    try testing.expectEqual(0, wrong);
}
