//! gf180mcu's MIM capacitor (option B, FuseTop over Metal5 under MetalTop) on
//! the shipped deck, end to end: recognised with its plates in order and its
//! size, compared with a netlist, its top plate a conductor in PEX, and that
//! plate the victim of ANT.14.
//!
//! Contents:
//! - `pub const model`, `pub const Drawn = struct`: which capacitor to draw
//! - `pub fn drawn(a: Allocator, d: Drawn) !Layout`, `pub fn antenna(a: Allocator, metal_nm: i64) !Layout`
//! - `pub fn card(a: Allocator, name: []const u8, top: []const u8, bottom: []const u8, w: []const u8, l: []const u8) ![]const u8`
//! - `cards`, `runOf`
//! - LVS; an unmarked plate; PEX; ANT.14

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const gpurify = @import("gpurify");
const harness = @import("harness.zig");
const Fixture = harness.Fixture;
const Layout = harness.Layout;
const gpa = testing.allocator;

/// The model the shipped deck's `mim_option` names.
pub const model = "cap_mim_2f0fF";

/// A capacitor's FuseTop size, whether both markers are on it, whether a
/// Via5 joins the plate to its MetalTop, and whether a second plate, 5 um
/// square with a MetalTop of its own, stands on the same Metal5.
pub const Drawn = struct { w: i64 = 12_340, h: i64 = 5000, marked: bool = true, joined: bool = true, second: bool = false };

/// The plate at the origin on a Metal5 0.6 um larger all round, labelled BOT,
/// under a MetalTop 0.4 um smaller, labelled TOP.
pub fn drawn(a: Allocator, d: Drawn) !Layout {
    var l: Layout = .{};
    try l.rect(a, "metal5", -600, -600, d.w + 600, d.h + 600);
    try l.rect(a, "fusetop", 0, 0, d.w, d.h);
    try l.rect(a, "cap_mk", 0, 0, d.w, d.h);
    if (d.marked) try l.rect(a, "mim_l_mk", 0, 0, d.w, 100);
    if (d.joined) try l.rect(a, "via5", 1000, 1000, 1260, 1260);
    try l.rect(a, "metaltop", 400, 400, d.w - 400, d.h - 400);
    try l.label(a, "metal5_label", -300, -300, "BOT");
    try l.label(a, "metaltop_label", 2000, 2000, "TOP");
    if (!d.second) return l;
    const y = d.h + 2000;
    try l.rect(a, "metal5", -600, d.h, 5600, y + 5600);
    try l.rect(a, "fusetop", 0, y, 5000, y + 5000);
    try l.rect(a, "cap_mk", 0, y, 5000, y + 5000);
    try l.rect(a, "mim_l_mk", 0, y, 5000, y + 100);
    try l.rect(a, "via5", 1000, y + 1000, 1260, y + 1260);
    try l.rect(a, "metaltop", 400, y + 400, 4600, y + 4600);
    return l;
}

/// A 5 um square plate whose MetalTop is a bar 5 um by `metal_nm`.
pub fn antenna(a: Allocator, metal_nm: i64) !Layout {
    var l: Layout = .{};
    try l.rect(a, "metal5", -600, -600, 5600, 5600);
    try l.rect(a, "fusetop", 0, 0, 5000, 5000);
    try l.rect(a, "cap_mk", 0, 0, 5000, 5000);
    try l.rect(a, "mim_l_mk", 0, 0, 5000, 100);
    try l.rect(a, "via5", 2400, 2400, 2660, 2660);
    try l.rect(a, "metaltop", 0, 0, metal_nm, 5000);
    return l;
}

/// A netlist of one capacitor card between `top` and `bottom`.
pub fn card(a: Allocator, name: []const u8, top: []const u8, bottom: []const u8, w: []const u8, l: []const u8) ![]const u8 {
    return std.fmt.allocPrint(a, ".SUBCKT TOP TOP BOT\nC0 {s} {s} {s} M=1 l={s} w={s}\n.ENDS\n", .{ top, bottom, name, l, w });
}

// ---- private ----

/// `card` 5 by 12.34 um between `top` and `bottom`, and the second plate's.
fn cards(a: Allocator, top: []const u8, bottom: []const u8) ![]const u8 {
    return std.fmt.allocPrint(a, ".SUBCKT TOP TOP BOT\nC0 {s} {s} {s} l=12.34u w=5u\nC1 OTHER BOT {s} l=5u w=5u\n.ENDS\n", .{ top, bottom, model, model });
}

fn runOf(a: Allocator, checks: gpurify.Checks, layout: Layout, reference: ?[]const u8) !gpurify.Run {
    var f: Fixture = .init("gf180mcu/mim", &.{"LVS-062"}, gpurify.pdks.gf180mcu, checks);
    f.layout = layout;
    f.reference = reference;
    return harness.run(a, &f);
}

// ---- tests ----

test "gf180mcu's MIM matches its card, and another plate order, size, option or an open plate does not" {
    // Oracle: the drawing, 5 by 12.34 um, and [KL] mimcap_extraction.lvs and
    // mimcap_connections.lvs: P1 is Metal5, P2 FuseTop, which only a Via5
    // joins to MetalTop. The PDK's own netlists write either side as `l`. A
    // netlist of another option fails and names both models. A plate order
    // shows only where something tells the two nets apart: here a second
    // plate on the same Metal5.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const lvs: gpurify.Checks = .{ .lvs = true };
    const good = try drawn(a, .{});
    const two = try drawn(a, .{ .second = true });
    const Row = struct { layout: Layout, card: []const u8, matches: bool };
    for ([_]Row{
        .{ .layout = good, .card = try card(a, model, "TOP", "BOT", "5u", "12.34u"), .matches = true },
        .{ .layout = good, .card = try card(a, model, "TOP", "BOT", "12.34u", "5u"), .matches = true },
        .{ .layout = two, .card = try cards(a, "TOP", "BOT"), .matches = true },
        .{ .layout = two, .card = try cards(a, "BOT", "TOP"), .matches = false },
        .{ .layout = good, .card = try card(a, model, "TOP", "BOT", "5u", "12u"), .matches = false },
        .{ .layout = good, .card = try card(a, "cap_mim_1f0fF", "TOP", "BOT", "5u", "12.34u"), .matches = false },
        .{ .layout = try drawn(a, .{ .joined = false }), .card = try card(a, model, "TOP", "BOT", "5u", "12.34u"), .matches = false },
    }, 0..) |row, i| {
        errdefer std.debug.print("row {d}\n", .{i});
        const r = try runOf(a, lvs, row.layout, row.card);
        try testing.expectEqual(row.matches, r.outputs.lvs.?.verdict == .match);
        if (i != 5) continue;
        const m = r.outputs.lvs.?.found.items[0].model_mismatch;
        try testing.expectEqualStrings(model, r.loaded.strings.resolve(m.layout_model));
        try testing.expectEqualStrings("cap_mim_1f0fF", r.loaded.strings.resolve(m.ref_model));
    }
}

test "the MIM's C is its model's, a term per area and one per edge" {
    // Oracle: the PDK's own netlist cap_mim_2f0fF_B_6LM_2p0.cdl, which states
    // the C of each size it draws: 5 by 5 um 54.516 fF, 5 by 12.34 um
    // 131.04724 fF, 100 by 100 um 19995.32 fF.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    for ([_]struct { [2]i64, []const u8, []const u8 }{
        .{ .{ 5000, 5000 }, "54.516f", "55.7f" },
        .{ .{ 5000, 12_340 }, "131.04724f", "134f" },
        .{ .{ 100_000, 100_000 }, "19995.32f", "19500f" },
    }) |row| for ([_][]const u8{ row[1], row[2] }, [_]bool{ true, false }) |c, matches| {
        const reference = try std.fmt.allocPrint(a, ".SUBCKT TOP TOP BOT\nC0 TOP BOT {s} c={s}\n.ENDS\n", .{ model, c });
        const r = try runOf(a, .{ .lvs = true }, try drawn(a, .{ .w = row[0][0], .h = row[0][1] }), reference);
        try testing.expectEqual(matches, r.outputs.lvs.?.verdict == .match);
    };
}

test "a FuseTop plate without its length marker is no capacitor and the run names it" {
    // Oracle: [KL] mimcap_derivations.lvs takes FuseTop under both markers
    // only; the deck's `passive.unrecognised` line answers for the rest.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    for ([_]bool{ true, false }) |marked| {
        const r = try runOf(a, .{ .lvs = true }, try drawn(a, .{ .marked = marked }), try card(a, model, "TOP", "BOT", "5u", "12.34u"));
        try testing.expectEqual(@intFromBool(marked), r.extracted.devices.len());
        const named = for (r.outputs.runs.items) |x| {
            if (std.mem.eql(u8, r.loaded.strings.resolve(x.rule), "passive.unrecognised")) break x.outcome != .ran;
        } else false;
        try testing.expectEqual(!marked, named);
    }
}

test "a net through the MIM's top plate has the plate's resistance, and no second plate capacitance" {
    // Oracle: by hand from [SPEC 5]: a plate 40 um by 5 um is 8 squares of
    // 0.18 ohm, 1.44 ohm, between the two MetalTop bars at its ends. TOP to
    // BOT, C is only what the two bars' edges give Metal5 past the plate,
    // under 1 fF, where the plate's own (42 nm over Metal5) is 169 fF.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var l: Layout = .{};
    try l.rect(a, "metal5", -600, -600, 40_600, 5600);
    try l.rect(a, "fusetop", 0, 0, 40_000, 5000);
    try l.rect(a, "cap_mk", 0, 0, 40_000, 5000);
    try l.rect(a, "mim_l_mk", 0, 0, 5000, 100);
    for ([_]i64{ 1000, 39_000 }) |x| {
        try l.rect(a, "via5", x - 130, 2370, x + 130, 2630);
        try l.rect(a, "metaltop", x - 500, 0, x + 500, 5000);
    }
    try l.label(a, "metal5_label", -300, 2500, "BOT");
    try l.label(a, "metaltop_label", 1000, 1000, "TOP");
    const r = try runOf(a, .{ .pex = true }, l, null);
    try testing.expectEqual(1, r.extracted.devices.len());
    const n = &r.outputs.parasitics.?;
    var plate_ohm: usize = 0;
    var coupled: f64 = 0;
    for (n.kind.items, n.value.items) |kind, v| {
        if (kind == .coupling_cap) coupled += v;
        if (kind == .resistance and @abs(v - 1.44) < 1e-9) plate_ohm += 1;
    }
    try testing.expectEqual(1, plate_ohm);
    try testing.expect(coupled < 1.0);
}

test "ANT.14 holds a MIM plate's MetalTop to 400 times its area at the limit" {
    // Oracle: by hand, [DRM] ANT.14 with MetalTop 0.99 um thick: a bar 5 um
    // by L has a side area 2 (L + 5) 0.99 um^2 over the 25 um^2 plate, 399.9996
    // at L = 5045.500 um and 400.0004 at 5045.510. The foundry's deck, beside
    // it: tests/foundry/gf180_mim.zig.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    for ([_]i64{ 5_045_500, 5_045_510 }, [_]u32{ 0, 1 }) |metal, findings| {
        const r = try runOf(a, .{ .erc = true }, try antenna(a, metal), null);
        const row = for (r.outputs.runs.items) |x| {
            if (std.mem.eql(u8, r.loaded.strings.resolve(x.rule), "ANT.14")) break x;
        } else return error.TestNoRow;
        try testing.expectEqual(findings, row.violations);
    }
}
