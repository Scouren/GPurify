//! The circuit-pattern matcher (catalog ERC-C1) on plain netlists: its
//! matches against an exhaustive search that tries every one-to-one
//! assignment of parts to devices, on random netlists of up to 8 devices
//! with patterns planted, own nets exact and open; then three metamorphic relations: device order
//! and net numbers shuffled, a device split into parallel fingers, and a
//! chain against the same stages written out.
//!
//! Nets 0 and 1 are a declared power and ground supply; the rest are
//! signals. A match is named by its devices' names, sorted, and its outer
//! nets, so two searches compare as sorted lists of names.

const std = @import("std");
const Allocator = std.mem.Allocator;
const testing = std.testing;
const geom = @import("geom");
const StrId = geom.StrId;
const StrTable = geom.StrTable;
const ingest = @import("ingest");
const deck_ = ingest.deck;
const DeviceKind = deck_.DeviceKind;
const pattern = @import("check").erc.pattern;
const Library = pattern.library.Library;
const graph = pattern.graph;
const match = pattern.match;
const gpa = testing.allocator;

/// Four patterns without a chain, two of them again with an own net open,
/// the models the netlists draw from, a chain with its two-stage form
/// written out, a resistor and a capacitor with a body pin, a resistor
/// without one, and two resistors in series through an own net.
const deck_text =
    \\grid 1nm
    \\layer diff = gds(1, 0)
    \\layer poly = gds(2, 0)
    \\layer mkn = gds(3, 0)
    \\layer mkp = gds(4, 0)
    \\layer mkr = gds(5, 0)
    \\layer mkc = gds(6, 0)
    \\layer mkd = gds(7, 0)
    \\device mos mkn model "nfet" terminals [poly, diff, diff]
    \\device mos mkp model "pfet" terminals [poly, diff, diff]
    \\device resistor mkr model "res" terminals [diff, diff]
    \\device capacitor mkc model "cap" terminals [diff, diff]
    \\device diode mkd model "dio" terminals [diff, diff]
    \\pattern rc(power, ground) [resistor "*" (power, t), capacitor "*" (t, ground), mos "nfet" (t, ground, power)]
    \\pattern inv(a, y, power, ground) [mos "pfet" (a, power, y), mos "nfet" (a, ground, y)]
    \\pattern dstr(power, ground) [diode "*" (power, m), diode "*" (m, ground)]
    \\pattern gg(pad, ground) [mos "nfet" (ground, ground, pad)]
    \\pattern rco(power, ground) open (t) [resistor "*" (power, t), capacitor "*" (t, ground), mos "nfet" (t, ground, power)]
    \\pattern dstro(power, ground) open (m) [diode "*" (power, m), diode "*" (m, ground)]
    \\pattern buf(a, y, power, ground) [chain 2 to 2 (a, y) [mos "pfet" (in, power, out), mos "nfet" (in, ground, out)]]
    \\pattern buf2(a, y, power, ground) [mos "pfet" (a, power, m), mos "nfet" (a, ground, m), mos "pfet" (m, power, y), mos "nfet" (m, ground, y)]
    \\pattern rbody(a, y, ground) [resistor "*" (a, y, ground)]
    \\pattern cbody(a, y, ground) [capacitor "*" (a, y, ground)]
    \\pattern rends(a, y) [resistor "*" (a, y)]
    \\pattern rser(a, b) [resistor "*" (a, m), resistor "*" (m, b)]
    \\
;

/// The own nets the deck text above marks open, by pattern and net name:
/// the brute force reads them here, not from the parsed table.
const open_nets = [_][2][]const u8{ .{ "rco", "t" }, .{ "dstro", "m" } };

/// One netlist device: its name, model (an index into `models`) and nets.
const Dev = struct { name: u8, model: u8, nets: []const u32 };

const models = [_]struct { kind: DeviceKind, name: []const u8 }{
    .{ .kind = .mos, .name = "nfet" },
    .{ .kind = .mos, .name = "pfet" },
    .{ .kind = .resistor, .name = "res" },
    .{ .kind = .capacitor, .name = "cap" },
    .{ .kind = .diode, .name = "dio" },
};

/// The compiled deck and the ids its models were interned as.
const Env = struct {
    arena: std.heap.ArenaAllocator,
    strings: StrTable = .empty,
    deck: deck_.Deck = undefined,
    lib: Library = .{},
    model_id: [models.len]StrId = undefined,

    fn init(e: *Env) !void {
        e.* = .{ .arena = .init(gpa) };
        var diag: deck_.Diag = .{};
        e.deck = try deck_.parseDeck(e.arena.allocator(), gpa, deck_text, try .init(1000), &e.strings, &diag);
        for (models, &e.model_id) |m, *id| id.* = try e.strings.intern(gpa, m.name);
    }

    fn deinit(e: *Env) void {
        e.lib.deinit(gpa);
        e.strings.deinit(gpa);
        e.arena.deinit();
    }

    fn pattern(e: *Env, name: []const u8) !u32 {
        return e.lib.add(gpa, &e.deck, &e.strings, e.deck.patterns.find(name).?);
    }
};

// ---- private ----

/// The matcher's matches of library pattern `p` on `devs` over `n` nets,
/// as sorted `variant:names|outer nets` strings.
fn matched(arena: Allocator, e: *Env, p: u32, devs: []const Dev, n: u32) ![]const []const u8 {
    const rows = try arena.alloc(graph.Device, devs.len);
    for (rows, devs) |*row, d| row.* = .{ .kind = models[d.model].kind, .model = e.model_id[d.model], .nets = d.nets };
    var nl: graph.Netlist = .{};
    defer nl.deinit(gpa);
    try graph.buildInto(gpa, rows, n, &nl);
    const roles = try rolesOf(arena, n);
    var out: std.ArrayList([]const u8) = .empty;
    const from, const to = e.lib.variantsOf(p);
    for (from..to) |v| {
        var m: match.Matches = .{};
        defer m.deinit(gpa);
        const pins = try pinsOf(arena, e, p, @intCast(v));
        try match.matchesInto(gpa, &nl, &e.lib, @intCast(v), pins, roles, match.max_matches, &m);
        for (0..m.len()) |k| {
            var names: std.ArrayList(u8) = .empty;
            for (m.groupsOf(@intCast(k))) |g| for (nl.membersOf(g)) |member| try names.append(arena, devs[member].name);
            try out.append(arena, try key(arena, names.items, m.outerOf(@intCast(k))));
        }
    }
    // Not deduplicated: a match reported twice is a matcher bug.
    std.mem.sort([]const u8, out.items, {}, lessText);
    return out.items;
}

/// Every match by brute force: each one-to-one assignment of the written
/// pattern's parts to devices, each orientation, kept when every pattern
/// net lands on one design net and no two on the same, a power or ground
/// outer net on that supply, and each own net's device terminals (a bulk
/// aside) exactly the pattern's, or at least as many for an open net.
/// Chain-free patterns only.
fn exhaustive(arena: Allocator, e: *Env, name: []const u8, devs: []const Dev) ![]const []const u8 {
    const t = &e.deck.patterns;
    const row = t.find(name).?;
    std.debug.assert(t.chain.items[row].hi == 0);
    const nets = t.netsOf(row);
    const outer = t.outer.items[row];
    const from, const to = t.partsOf(row);
    const k = to - from;
    var out: std.ArrayList([]const u8) = .empty;
    var pick: [8]usize = undefined;
    // Every k-tuple of distinct devices, then every orientation mask.
    var tuple: usize = 0;
    const total = std.math.pow(usize, devs.len, k);
    while (tuple < total) : (tuple += 1) {
        var rest = tuple;
        for (0..k) |i| {
            pick[i] = rest % devs.len;
            rest /= devs.len;
        }
        var distinct = true;
        for (0..k) |i| for (0..i) |j| {
            distinct = distinct and pick[i] != pick[j];
        };
        if (!distinct) continue;
        for (0..(@as(usize, 1) << @intCast(k))) |mask| {
            var bind: [16]?u32 = @splat(null);
            const ok = for (0..k) |i| {
                const part = from + i;
                const d = devs[pick[i]];
                const kind = t.part_kind.items[part];
                if (models[d.model].kind != kind) break false;
                const glob = t.part_model.items[part];
                if (!std.mem.eql(u8, glob, "*") and !std.mem.eql(u8, glob, models[d.model].name)) break false;
                const terms = t.termsOf(part);
                if (terms.len != d.nets.len) break false;
                const flip = (mask >> @intCast(i)) & 1 == 1;
                var agrees = true;
                for (terms, 0..) |pn, j| {
                    const at = if (!flip) j else switch (kind) {
                        .mos => if (j == 1) @as(usize, 2) else if (j == 2) 1 else j,
                        .resistor, .capacitor => 1 - j,
                        else => j,
                    };
                    const dn = d.nets[at];
                    if (bind[pn]) |b| {
                        agrees = agrees and b == dn;
                    } else bind[pn] = dn;
                }
                if (!agrees) break false;
            } else true;
            if (!ok) continue;
            // One-to-one nets, supplies, own nets' degrees.
            var fine = true;
            for (0..nets.len) |a| for (0..a) |b| {
                fine = fine and bind[a].? != bind[b].?;
            };
            if (!fine) continue;
            fine = for (0..nets.len) |a| {
                const net = bind[a].?;
                if (std.mem.eql(u8, nets[a], "power") and net != 0) break false;
                if (std.mem.eql(u8, nets[a], "ground") and net != 1) break false;
                if (a < outer) continue;
                const on = countOn(devs, net);
                const want = countPattern(t, from, to, @intCast(a));
                if (if (isOpen(name, nets[a])) on < want else on != want) break false;
            } else true;
            if (!fine) continue;
            var names: std.ArrayList(u8) = .empty;
            for (pick[0..k]) |i| try names.append(arena, devs[i].name);
            var outer_nets: [16]u32 = undefined;
            for (0..outer) |a| outer_nets[a] = bind[a].?;
            try out.append(arena, try key(arena, names.items, outer_nets[0..outer]));
        }
    }
    std.mem.sort([]const u8, out.items, {}, lessText);
    return dedupe(out.items);
}

fn isOpen(pattern_name: []const u8, net: []const u8) bool {
    for (open_nets) |o| if (std.mem.eql(u8, o[0], pattern_name) and std.mem.eql(u8, o[1], net)) return true;
    return false;
}

fn countOn(devs: []const Dev, net: u32) u32 {
    var n: u32 = 0;
    for (devs) |d| for (d.nets) |x| {
        n += @intFromBool(x == net);
    };
    return n;
}

fn countPattern(t: *const deck_.pattern.Patterns, from: u32, to: u32, net: u8) u32 {
    var n: u32 = 0;
    for (from..to) |part| for (t.termsOf(part)) |x| {
        n += @intFromBool(x == net);
    };
    return n;
}

fn key(arena: Allocator, names: []u8, outer: []const u32) ![]const u8 {
    std.mem.sort(u8, names, {}, std.sort.asc(u8));
    var out: std.ArrayList(u8) = .empty;
    try out.appendSlice(arena, names);
    for (outer) |net| try out.print(arena, "|{d}", .{net});
    return out.items;
}

fn dedupe(items: [][]const u8) []const []const u8 {
    var n: usize = 0;
    for (items, 0..) |it, i| if (i == 0 or !std.mem.eql(u8, it, items[n - 1])) {
        items[n] = it;
        n += 1;
    };
    return items[0..n];
}

fn lessText(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.lessThan(u8, a, b);
}

fn rolesOf(arena: Allocator, n: u32) ![]const match.Role {
    const roles = try arena.alloc(match.Role, n);
    @memset(roles, .any);
    roles[0] = .power;
    roles[1] = .ground;
    return roles;
}

/// The pins the kinds give: `power` and `ground` held to their role.
fn pinsOf(arena: Allocator, e: *Env, p: u32, v: u32) ![]const match.Pin {
    const pins = try arena.alloc(match.Pin, e.lib.outer.items[v]);
    @memset(pins, match.Pin.free);
    if (e.lib.power.items[p] != pattern.library.no_net) pins[e.lib.power.items[p]].role = .power;
    if (e.lib.ground.items[p] != pattern.library.no_net) pins[e.lib.ground.items[p]].role = .ground;
    return pins;
}

/// A random netlist of up to 8 devices: one or two copies of pattern
/// `planted`'s parts, then random devices on the first `n` nets, none in
/// parallel with another. A copy's `power` and `ground` are nets 0 and 1,
/// its other outer nets random signals, its own nets, by a coin, random
/// signals or fresh nets past `n`, which `n` grows to count.
fn randomNetlist(arena: Allocator, rand: std.Random, e: *Env, planted: []const u8, n: *u32) ![]const Dev {
    const signals = n.*;
    var devs: std.ArrayList(Dev) = .empty;
    const t = &e.deck.patterns;
    const row = t.find(planted).?;
    const from, const to = t.partsOf(row);
    const copies = rand.intRangeAtMost(usize, 1, 2);
    for (0..copies) |_| {
        var map: [16]u32 = undefined;
        const fresh = rand.boolean();
        for (t.netsOf(row), 0..) |net, i| map[i] = if (std.mem.eql(u8, net, "power")) 0 else if (std.mem.eql(u8, net, "ground")) 1 else if (fresh and i >= t.outer.items[row]) blk: {
            n.* += 1;
            break :blk n.* - 1;
        } else rand.intRangeLessThan(u32, 2, signals);
        for (from..to) |part| {
            const terms = t.termsOf(part);
            const nets = try arena.alloc(u32, terms.len);
            for (terms, nets) |pn, *dn| dn.* = map[pn];
            const glob = t.part_model.items[part];
            const model: u8 = for (models, 0..) |m, i| {
                if (m.kind == t.part_kind.items[part] and (std.mem.eql(u8, glob, "*") or std.mem.eql(u8, glob, m.name))) break @intCast(i);
            } else unreachable;
            try addDistinct(arena, &devs, .{ .name = @intCast('A' + devs.items.len), .model = model, .nets = nets });
        }
    }
    while (devs.items.len < 8 and rand.boolean()) {
        const model = rand.uintLessThan(u8, models.len);
        const len: usize = if (models[model].kind == .mos) 3 else 2;
        const nets = try arena.alloc(u32, len);
        for (nets) |*x| x.* = rand.uintLessThan(u32, signals);
        try addDistinct(arena, &devs, .{ .name = @intCast('A' + devs.items.len), .model = model, .nets = nets });
    }
    return devs.items;
}

/// Appends `d` unless it is in parallel with a device already there.
fn addDistinct(arena: Allocator, devs: *std.ArrayList(Dev), d: Dev) !void {
    if (devs.items.len >= 8) return;
    const mine = canon(d);
    for (devs.items) |o| {
        const theirs = canon(o);
        if (o.model == d.model and std.mem.eql(u32, &theirs, &mine)) return;
    }
    try devs.append(arena, d);
}

fn canon(d: Dev) [3]u32 {
    var c: [3]u32 = .{ 0, 0, 0 };
    @memcpy(c[0..d.nets.len], d.nets);
    switch (models[d.model].kind) {
        .mos => if (c[1] > c[2]) std.mem.swap(u32, &c[1], &c[2]),
        .resistor, .capacitor => if (c[0] > c[1]) std.mem.swap(u32, &c[0], &c[1]),
        else => {},
    }
    return c;
}

fn expectSame(want: []const []const u8, got: []const []const u8, what: []const u8) !void {
    const same = want.len == got.len and for (want, got) |a, b| {
        if (!std.mem.eql(u8, a, b)) break false;
    } else true;
    if (same) return;
    std.debug.print("{s}: want {d}: {s}\n  got {d}: {s}\n", .{ what, want.len, try std.mem.join(std.heap.page_allocator, " ", want), got.len, try std.mem.join(std.heap.page_allocator, " ", got) });
    return error.TestExpectedEqual;
}

// ---- tests ----

test "the matcher finds what trying every assignment finds" {
    // Oracle: exhaustive search over every one-to-one assignment of the
    // written parts to devices and every orientation, on random netlists
    // of up to 8 devices with one or two copies of a pattern planted.
    var e: Env = undefined;
    try e.init();
    defer e.deinit();
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var prng = std.Random.DefaultPrng.init(0xE03);
    const rand = prng.random();
    const names = [_][]const u8{ "rc", "inv", "dstr", "gg" };
    var nonempty: usize = 0;
    for (0..400) |case| {
        const name = names[case % names.len];
        var n = rand.intRangeAtMost(u32, 3, 6);
        const devs = try randomNetlist(arena, rand, &e, name, &n);
        for (names) |pn| {
            const want = try exhaustive(arena, &e, pn, devs);
            const got = try matched(arena, &e, try e.pattern(pn), devs, n);
            nonempty += @intFromBool(want.len > 0);
            const what = try std.fmt.allocPrint(arena, "case {d} pattern {s} on {any}", .{ case, pn, devs });
            try expectSame(want, got, what);
        }
    }
    // The planted copies make searches find something (351 of 1600 at
    // this seed): the comparison is not between two empty lists.
    try testing.expect(nonempty > 300);
}

test "an open own net admits more terminals, an exact one none" {
    // Oracle: exhaustive search as above, an open net's terminals counted
    // at least the pattern's, on random netlists with rc and dstr
    // planted; and the open form finds every exact match and, here, more.
    var e: Env = undefined;
    try e.init();
    defer e.deinit();
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var prng = std.Random.DefaultPrng.init(0xE03 + 4);
    const rand = prng.random();
    const pairs = [_][2][]const u8{ .{ "rc", "rco" }, .{ "dstr", "dstro" } };
    var only_open: usize = 0;
    var exact_found: usize = 0;
    for (0..300) |case| {
        const pair = pairs[case % pairs.len];
        var n = rand.intRangeAtMost(u32, 3, 6);
        const devs = try randomNetlist(arena, rand, &e, pair[0], &n);
        const exact = try matched(arena, &e, try e.pattern(pair[0]), devs, n);
        const open = try matched(arena, &e, try e.pattern(pair[1]), devs, n);
        const what = try std.fmt.allocPrint(arena, "case {d} pattern {s} on {any}", .{ case, pair[1], devs });
        try expectSame(try exhaustive(arena, &e, pair[0], devs), exact, pair[0]);
        try expectSame(try exhaustive(arena, &e, pair[1], devs), open, what);
        // Every exact match is an open one.
        for (exact) |x| {
            const in_open = for (open) |o| {
                if (std.mem.eql(u8, o, x)) break true;
            } else false;
            try testing.expect(in_open);
        }
        exact_found += exact.len;
        only_open += open.len - exact.len;
    }
    // At this seed: 384 exact matches, 61 more with the net open.
    try testing.expect(exact_found > 300 and only_open > 40);
}

test "shuffled devices and renumbered nets give the same matches" {
    // Oracle: metamorphic: device order and net numbers carry no meaning,
    // so matches map through the renumbering (supplies stay 0 and 1).
    var e: Env = undefined;
    try e.init();
    defer e.deinit();
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var prng = std.Random.DefaultPrng.init(0xE03 + 1);
    const rand = prng.random();
    const names = [_][]const u8{ "rc", "inv", "dstr", "gg", "buf" };
    for (0..100) |case| {
        var n: u32 = 6;
        const devs = try randomNetlist(arena, rand, &e, names[case % names.len], &n);
        const perm = try arena.alloc(u32, n);
        for (perm, 0..) |*x, i| x.* = @intCast(i);
        rand.shuffle(u32, perm[2..]);
        const moved = try arena.dupe(Dev, devs);
        rand.shuffle(Dev, moved);
        for (moved) |*d| {
            const nets = try arena.alloc(u32, d.nets.len);
            for (nets, d.nets) |*x, y| x.* = perm[y];
            d.nets = nets;
        }
        for (names) |pn| {
            const p = try e.pattern(pn);
            const want = try matched(arena, &e, p, devs, n);
            // Renumber the expected outer nets.
            const mapped = try arena.alloc([]const u8, want.len);
            for (want, mapped) |w, *m| {
                var it = std.mem.splitScalar(u8, w, '|');
                var out: std.ArrayList(u8) = .empty;
                try out.appendSlice(arena, it.next().?);
                while (it.next()) |net| try out.print(arena, "|{d}", .{perm[try std.fmt.parseInt(u32, net, 10)]});
                m.* = out.items;
            }
            std.mem.sort([]const u8, mapped, {}, lessText);
            try expectSame(mapped, try matched(arena, &e, p, moved, n), pn);
        }
    }
}

test "a device split into parallel fingers matches as the device did" {
    // Oracle: metamorphic: fingers in parallel are one part, so adding a
    // twin of each device (same name, drain and source swapped) leaves
    // every match's name set unchanged.
    var e: Env = undefined;
    try e.init();
    defer e.deinit();
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var prng = std.Random.DefaultPrng.init(0xE03 + 2);
    const rand = prng.random();
    const names = [_][]const u8{ "rc", "inv", "dstr", "gg" };
    for (0..100) |case| {
        var n = rand.intRangeAtMost(u32, 3, 6);
        const devs = try randomNetlist(arena, rand, &e, names[case % names.len], &n);
        var split: std.ArrayList(Dev) = .empty;
        for (devs) |d| {
            try split.append(arena, d);
            const twin = try arena.dupe(u32, d.nets);
            switch (models[d.model].kind) {
                .mos => std.mem.swap(u32, &twin[1], &twin[2]),
                .resistor, .capacitor => std.mem.swap(u32, &twin[0], &twin[1]),
                else => {},
            }
            try split.append(arena, .{ .name = d.name, .model = d.model, .nets = twin });
        }
        for (names) |pn| {
            const p = try e.pattern(pn);
            const want = try matched(arena, &e, p, devs, n);
            // A twin repeats its name in a match's sorted names: drop repeats.
            const got = try matched(arena, &e, p, split.items, n);
            const undoubled = try arena.alloc([]const u8, got.len);
            for (got, undoubled) |g, *u| {
                const bar = std.mem.indexOfScalar(u8, g, '|') orelse g.len;
                var out: std.ArrayList(u8) = .empty;
                for (g[0..bar], 0..) |c, i| if (i == 0 or c != g[i - 1]) try out.append(arena, c);
                try out.appendSlice(arena, g[bar..]);
                u.* = out.items;
            }
            try expectSame(want, undoubled, pn);
        }
    }
}

test "a chain matches as its stages written out do" {
    // Oracle: metamorphic: `chain 2 to 2` of an inverter is the two
    // inverters written out (buf2), part for part.
    var e: Env = undefined;
    try e.init();
    defer e.deinit();
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var prng = std.Random.DefaultPrng.init(0xE03 + 3);
    const rand = prng.random();
    var found: usize = 0;
    for (0..150) |_| {
        var n = rand.intRangeAtMost(u32, 4, 6);
        const devs = try randomNetlist(arena, rand, &e, "buf2", &n);
        const want = try matched(arena, &e, try e.pattern("buf2"), devs, n);
        found += want.len;
        try expectSame(want, try matched(arena, &e, try e.pattern("buf"), devs, n), "buf");
        try expectSame(want, try exhaustive(arena, &e, "buf2", devs), "buf2 exhaustive");
    }
    // 97 matches at this seed: the lists compared are not empty.
    try testing.expect(found > 80);
}

test "a passive's body pin stays its body when the ends trade places" {
    // Oracle: hand-derived. rbody and cbody ask for a part whose ends are
    // free and whose third pin, its body, is on ground (net 1). R and C
    // sit on (2, 3) with the body on ground: each matches twice, once per
    // end order, the body on ground both times. S and D put an end on
    // ground and the body on signal 3: no match either way round, since
    // the ends trading places never moves the body. rends writes no body:
    // like a MOS part without its bulk, it matches R and S each way round.
    // R and a twin with its ends swapped are one part (fingers), so rbody
    // still matches twice, the group named RR.
    var e: Env = undefined;
    try e.init();
    defer e.deinit();
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const devs = [_]Dev{
        .{ .name = 'R', .model = 2, .nets = &.{ 2, 3, 1 } },
        .{ .name = 'S', .model = 2, .nets = &.{ 2, 1, 3 } },
        .{ .name = 'C', .model = 3, .nets = &.{ 2, 3, 1 } },
        .{ .name = 'D', .model = 3, .nets = &.{ 2, 1, 3 } },
    };
    try expectSame(&.{ "R|2|3|1", "R|3|2|1" }, try matched(arena, &e, try e.pattern("rbody"), &devs, 4), "rbody");
    try expectSame(&.{ "C|2|3|1", "C|3|2|1" }, try matched(arena, &e, try e.pattern("cbody"), &devs, 4), "cbody");
    try expectSame(&.{ "R|2|3", "R|3|2", "S|1|2", "S|2|1" }, try matched(arena, &e, try e.pattern("rends"), &devs, 4), "rends");
    const fingers = [_]Dev{ devs[0], .{ .name = 'R', .model = 2, .nets = &.{ 3, 2, 1 } } };
    try expectSame(&.{ "RR|2|3|1", "RR|3|2|1" }, try matched(arena, &e, try e.pattern("rbody"), &fingers, 4), "rbody fingers");
}

test "a body on a pattern's own net is not one of its terminals" {
    // Oracle: hand-derived from "a body is not counted on an own net".
    // rser is P and Q in series through own net m, pattern degree 2. Nets:
    // P (2, 4), Q (4, 3), so m = 4 and its two ends are P's and Q's.
    // With T (5, 6) whose body is on 4, or Q's own body on 4, net 4 still
    // holds two terminals: rser matches PQ once per direction, a = 2 and
    // b = 3 or the reverse. Control: U (4, 6) puts a real end on 4, which
    // then holds three terminals: an own net carries exactly the
    // pattern's, so no match.
    var e: Env = undefined;
    try e.init();
    defer e.deinit();
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const p: Dev = .{ .name = 'P', .model = 2, .nets = &.{ 2, 4 } };
    const q: Dev = .{ .name = 'Q', .model = 2, .nets = &.{ 4, 3 } };
    const rser = try e.pattern("rser");
    const both = [_][]const u8{ "PQ|2|3", "PQ|3|2" };
    const third_body = [_]Dev{ p, q, .{ .name = 'T', .model = 2, .nets = &.{ 5, 6, 4 } } };
    try expectSame(&both, try matched(arena, &e, rser, &third_body, 7), "a third resistor's body on m");
    const own_body = [_]Dev{ p, .{ .name = 'Q', .model = 2, .nets = &.{ 4, 3, 4 } } };
    try expectSame(&both, try matched(arena, &e, rser, &own_body, 7), "Q's own body on m");
    const third_end = [_]Dev{ p, q, .{ .name = 'U', .model = 2, .nets = &.{ 4, 6 } } };
    try expectSame(&.{}, try matched(arena, &e, rser, &third_end, 7), "a third resistor's end on m");
}
