//! The pad opening shape kind (D33, DRC-096) and the slot pattern kind
//! (D29, DRC-075). `pad_shape` flags each merged figure of no allowed
//! class, circle or octagon as IHP's KLayout deck defines them (IHP
//! SG13G2 Padb.f, Padc.f); `slot_pattern` states GF180 MSLOT.6 and
//! MSLOT.4b, which no public source gives as geometry, and is refused at
//! load by the condition's name.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const geom = @import("geom");
const check = @import("check");
const common = @import("common.zig");
const Finding = common.Finding;
const gpa = common.gpa;

/// A regular octagon in a 100 box, 30 cut off each corner: 2 + 2 axis
/// edges and 4 at 45 degrees, area 100^2 - 4 * 30^2 / 2 = 8200.
const octagon = [_][2]i64{ .{ 30, 0 }, .{ 70, 0 }, .{ 100, 30 }, .{ 100, 70 }, .{ 70, 100 }, .{ 30, 100 }, .{ 0, 70 }, .{ 0, 30 } };

/// `octagon`'s lower and upper halves, split at y = 50: one octagon merged.
const lower = [_][2]i64{ .{ 30, 0 }, .{ 70, 0 }, .{ 100, 30 }, .{ 100, 50 }, .{ 0, 50 }, .{ 0, 30 } };
const upper = [_][2]i64{ .{ 0, 50 }, .{ 100, 50 }, .{ 100, 70 }, .{ 70, 100 }, .{ 30, 100 }, .{ 0, 70 } };

/// An octagon in a 100 x 120 box (corners cut 30): not square, area
/// 12000 - 1800 = 10200.
const tall = [_][2]i64{ .{ 30, 0 }, .{ 70, 0 }, .{ 100, 30 }, .{ 100, 90 }, .{ 70, 120 }, .{ 30, 120 }, .{ 0, 90 }, .{ 0, 30 } };

/// A 16-gon in a 1000 box: each corner cut by (330, 0), (230, 97),
/// (97, 230), (0, 330), which takes 107511 / 2 off each corner (shoelace),
/// leaving 1000000 - 2 * 107511 = 784978; box over area 1.27392, inside
/// 1.270 to 1.276, so a circle.
const disc = [_][2]i64{
    .{ 330, 0 },    .{ 670, 0 },    .{ 770, 97 },  .{ 903, 230 },
    .{ 1000, 330 }, .{ 1000, 670 }, .{ 903, 770 }, .{ 770, 903 },
    .{ 670, 1000 }, .{ 330, 1000 }, .{ 230, 903 }, .{ 97, 770 },
    .{ 0, 670 },    .{ 0, 330 },    .{ 97, 230 },  .{ 230, 97 },
};

const rules =
    \\rule both pad_shape(met1; circle: true, octagon: true)
    \\rule circ pad_shape(met1; circle: true)
    \\rule octo pad_shape(met1; octagon: true)
    \\
;

const head = "grid 1nm\nlayer met1 = gds(68, 20)\nlayer met2 = gds(69, 20)\n";

// ---- private ----

/// `ring` moved by `(dx, dy)`.
fn moved(comptime ring: []const [2]i64, dx: i64, dy: i64) [ring.len][2]i64 {
    var out: [ring.len][2]i64 = undefined;
    for (ring, &out) |p, *q| q.* = .{ p[0] + dx, p[1] + dy };
    return out;
}

/// Compiles `rule`; the error and the parameter the diagnostic names, or
/// null for a deck that loads.
fn load(rule: []const u8) !?struct { anyerror, []const u8 } {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var strings: geom.StrTable = .empty;
    defer strings.deinit(gpa);
    var diag: check.deck.compile.Diag = .{};
    const text = try std.mem.concat(arena.allocator(), u8, &.{ head, rule, "\n" });
    var deck = check.deck.compile.compile(gpa, arena.allocator(), text, try geom.Grid.init(1000), &strings, &diag) catch |err| {
        return .{ err, try gpa.dupe(u8, diag.rule.param) };
    };
    deck.deinit(gpa);
    return null;
}

// ---- tests ----

test "pad_shape flags each merged figure of no allowed class, under every symmetry" {
    // Oracle: hand-worked classes and areas (the constants' comments): the
    // octagon and the 16-gon are allowed where their class is; the square
    // (10000) and the tall octagon (10200) are flagged by every row; two
    // halves that merge into the octagon are one octagon (a hole is held
    // in pad.zig's own test).
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var l: common.Layout = .{};
    defer l.deinit();
    try l.polygon("met1", &octagon);
    try l.polygon("met1", &moved(&disc, 2000, 0));
    try l.rect("met1", 4000, 0, 4100, 100);
    try l.polygon("met1", &moved(&tall, 6000, 0));
    try l.polygon("met1", &moved(&lower, 10000, 0));
    try l.polygon("met1", &moved(&upper, 10000, 0));
    const flagged = [_]Finding{ .area(10000), .area(10200) };
    try common.checkEverywhere("pad_shape", try common.deck(arena.allocator(), rules), &l, &.{
        .{ .id = "both", .findings = &flagged },
        .{ .id = "circ", .findings = &(flagged ++ [_]Finding{ .area(8200), .area(8200) }) },
        .{ .id = "octo", .findings = &(flagged ++ [_]Finding{.area(784978)}) },
    });
}

test "a pad_shape row allows a class; a slot_pattern row is refused by its condition's name" {
    // Oracle: the kinds' contract (docs/src/reference/drc/chip.md DRC-096,
    // density.md DRC-075): a pad row allowing no class says nothing; GF180
    // MSLOT.6 (stagger) and MSLOT.4b (maximum slot space) state no
    // geometry in any public source, so a row stating one must not load as
    // if it were checked, and a row stating neither says nothing.
    for ([_]struct { []const u8, anyerror, []const u8 }{
        .{ "rule p pad_shape(met1)", error.MissingParam, "circle" },
        .{ "rule p pad_shape(met1; circle: false, octagon: false)", error.MissingParam, "circle" },
        .{ "rule s slot_pattern(met1, met2; stagger: true)", error.UndefinedCondition, "stagger" },
        .{ "rule s slot_pattern(met1, met2; max_space: 30um)", error.UndefinedCondition, "max_space" },
        .{ "rule s slot_pattern(met1, met2; stagger: false)", error.MissingParam, "stagger" },
        .{ "rule s slot_pattern(met1, met2)", error.MissingParam, "stagger" },
    }) |cs| {
        const got = (try load(cs[0])) orelse return error.TestExpectedRefusal;
        defer gpa.free(got[1]);
        try testing.expectEqual(cs[1], got[0]);
        try testing.expectEqualStrings(cs[2], got[1]);
    }
    try testing.expectEqual(null, try load("rule p pad_shape(met1; octagon: true)"));
}
