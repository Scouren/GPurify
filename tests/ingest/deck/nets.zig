//! Selection by net in the deck: each selector is its row of the layer
//! table, every layer that reads the nets takes an id after every layer
//! derived before them, the text prints back to the same source, and each
//! refusal carries its code at the statement or call it names, whether
//! parsed or lowered from a source built in code.

const std = @import("std");
const testing = std.testing;
const ingest = @import("ingest");
const geom = @import("geom");
const deck = ingest.deck;
const Code = deck.Code;
const StrTable = geom.StrTable;
const fx = @import("fixture.zig");
const same = @import("../deep.zig").same;
const gpa = testing.allocator;

/// Every selector, a layer made from one, and a plain layer declared
/// between them.
const selectors =
    \\connect conductors [met1, met2]
    \\connect via mcon [met1, met2]
    \\lvs supply "VDD" "VSS"
    \\layer vdd = met1.nets("VDD", "V?")
    \\layer wide = met1.sized(10nm)
    \\layer rest = met1.not_nets("VDD")
    \\layer near = met2.nets_touching(wide)
    \\layer far = met2.nets_not_touching(wide)
    \\layer pwr = met1.supply_nets()
    \\layer sig = met1.signal_nets()
    \\layer vdd_big = vdd.sized(5nm)
    \\rule s.1 width(vdd_big) >= 100nm
    \\
;

/// `met1.nets("A*")`, the pattern a hand-built source holds first.
const vdd_row: deck.DerivedSource = .{ .name = "vdd", .op = .{ .nets = .{ .keep = true, .first = 0, .count = 1 } }, .layers = &.{"met1"} };

// ---- private ----

/// `body` (after the fixture's header) is refused with `code` at the
/// first occurrence of `needle`.
fn coded(body: []const u8, code: Code, needle: []const u8) !void {
    const text = try std.mem.concat(gpa, u8, &.{ fx.head, body });
    defer gpa.free(text);
    var o = try fx.runText(text);
    defer o.deinit();
    const at = std.mem.indexOf(u8, text, needle).?;
    for (try fx.errors(&o)) |d| if (d.code == code) {
        if (d.start == at) return;
        std.debug.print("{t} at {d} `{s}`, wanted at {d} `{s}`: {s}\n", .{ code, d.start, text[d.start..d.end], at, needle, d.message });
        return error.TestUnexpectedResult;
    };
    std.debug.print("wanted {t} for {s}, got:\n", .{ code, body });
    for (o.diag.diagnostics) |d| std.debug.print("  {t} {s}\n", .{ d.code, d.message });
    return error.TestUnexpectedResult;
}

/// A source with met1 and met2 drawn, `met1` a conductor and `lvs supply
/// "VDD"`, plus `rows`, lowered: the error and its reason.
fn lowered(rows: []const deck.DerivedSource, more: *const fn (a: std.mem.Allocator, src: *deck.DeckSource) anyerror!void, needle: []const u8) !void {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var src: deck.DeckSource = .{};
    try src.layers.append(a, .{ .name = "met1", .stream = .{ 68, 20 } });
    try src.layers.append(a, .{ .name = "met2", .stream = .{ 69, 20 } });
    try src.layers.append(a, .{ .name = "via", .stream = .{ 68, 44 } });
    try src.connectivity.conductors.append(a, "met1");
    try src.lvs.supply.append(a, "VDD");
    try src.texts.append(a, "A*");
    try src.derived.appendSlice(a, rows);
    try more(a, &src);
    var diag: deck.Diag = .{};
    var strings: StrTable = .empty;
    defer strings.deinit(gpa);
    if (deck.lower(a, gpa, &src, &strings, &diag)) |_| {
        std.debug.print("lowered, wanted malformed with {s}\n", .{needle});
        return error.TestUnexpectedResult;
    } else |err| {
        try testing.expectEqual(error.Malformed, err);
        if (std.mem.indexOf(u8, diag.malformed, needle) == null) {
            std.debug.print("wanted {s}, got {s}\n", .{ needle, diag.malformed });
            return error.TestUnexpectedResult;
        }
    }
}

fn nothing(_: std.mem.Allocator, _: *deck.DeckSource) anyerror!void {}

// ---- tests ----

test "each selection by net is its row, after every layer derived before the nets" {
    // Oracle: hand-worked from the text and docs/src/reference/deck/layers.md
    // (Selection by net): drawn ids 0..7 by name; `wide` reads no net, so it
    // takes the first derived id though declared second; the six selections
    // and `vdd_big` (made from one) follow in declaration order, the first of
    // them `netStart`. The patterns are the stated ones, in order.
    var o = try fx.ok(selectors);
    defer o.deinit();
    const t = &o.d().layers;
    try testing.expectEqual(8, o.at("wide"));
    try testing.expectEqual(9, t.netStart());
    const order = [_][]const u8{ "vdd", "rest", "near", "far", "pwr", "sig", "vdd_big" };
    for (order, 9..) |name, want| {
        const at = t.id(&o.strings, name) orelse return error.TestUnexpectedResult;
        try testing.expectEqual(want, @backingInt(at));
    }
    try testing.expectEqual(16, t.len());
    const vdd = t.op(o.layer("vdd")).?;
    try testing.expect(vdd.nets.keep);
    try fx.expectStrings(&.{ "VDD", "V?" }, t.netPatterns(vdd));
    const rest = t.op(o.layer("rest")).?;
    try testing.expect(!rest.nets.keep);
    try fx.expectStrings(&.{"VDD"}, t.netPatterns(rest));
    try testing.expectEqual(true, t.op(o.layer("near")).?.nets_touching);
    try testing.expectEqual(false, t.op(o.layer("far")).?.nets_touching);
    try testing.expectEqualSlices(geom.LayerId, &.{ o.layer("met2"), o.layer("wide") }, t.operands(o.layer("near")));
    try testing.expectEqual(true, t.op(o.layer("pwr")).?.supply_nets);
    try testing.expectEqual(false, t.op(o.layer("sig")).?.supply_nets);
    try testing.expect(t.op(o.layer("vdd_big")).? == .sized);
    try testing.expect(!t.isEdges(o.layer("vdd")));
}

test "a deck with no selection by net keeps netStart at the end" {
    // Oracle: definition: no layer reads the nets, so the second pass is
    // empty and every id is as before.
    var o = try fx.ok("layer wide = met1.sized(10nm)\nlayer two = wide and met2\n");
    defer o.deinit();
    try testing.expectEqual(o.d().layers.len(), o.d().layers.netStart());
}

test "a hidden cut of a via stack is derived before the nets" {
    // Oracle: definition: a via stack's hidden cut reads drawn layers only,
    // so it takes an id below `netStart` though connectivity adds it after
    // the deck's derived rows.
    var o = try fx.ok("connect conductors [li, met1, met2]\nconnect via mcon [met2, met1, li]\nlayer v = met1.nets(\"A\")\n");
    defer o.deinit();
    const t = &o.d().layers;
    const cut = t.id(&o.strings, "mcon#met2/li") orelse return error.TestUnexpectedResult;
    try testing.expect(@backingInt(cut) < t.netStart());
    try testing.expectEqual(t.netStart(), o.at("v"));
}

test "selections by net print back to the same source" {
    // Oracle: law (round trip): print is the parser's inverse; the printed
    // text holds each call as written.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const text = try std.mem.concat(a, u8, &.{ fx.head, selectors });
    var diag: deck.Diag = .{};
    const src = try deck.parseSource(a, gpa, text, try .init(1000), &diag);
    var why: []const u8 = "";
    const printed = try deck.print(a, &src, try .init(1000), &why);
    for ([_][]const u8{ "met1.nets(\"VDD\", \"V?\")", "met1.not_nets(\"VDD\")", "met2.nets_touching(wide)", "met2.nets_not_touching(wide)", "met1.supply_nets()", "met1.signal_nets()" }) |call| {
        if (std.mem.indexOf(u8, printed, call) == null) {
            std.debug.print("missing {s} in:\n{s}\n", .{ call, printed });
            return error.TestUnexpectedResult;
        }
    }
    const again = try deck.parseSource(a, gpa, printed, try .init(1000), &diag);
    try testing.expect(same(src, again));
}

test "extraction reading a layer selected by net is E3601 at the statement" {
    // Oracle: definition (docs/src/reference/deck/layers.md, E3601): every
    // layer a `connect` line or a `device` names feeds extraction; each case
    // names one layer read from the nets, directly or through a layer made
    // from one, and the legal deck before it parses (the first test).
    const pre = "connect conductors [met1, met2]\nlayer v = met1.nets(\"A\")\nlayer w = v.sized(5nm)\n";
    const cases = [_]struct { []const u8, []const u8 }{
        .{ "connect conductors [w]\n", "conductors [w]" },
        .{ "connect global v\n", "global v" },
        .{ "connect via v [met1, met2]\n", "via v" },
        .{ "connect via mcon [w, met2]\n", "via mcon" },
        .{ "connect label met3 names v\n", "label met3" },
        .{ "device mos v model \"n\" terminals [poly, diff, diff]\n", "mos v model" },
        .{ "device mos poly model \"n\" terminals [w, diff, diff]\n", "mos poly model" },
    };
    for (cases) |c| {
        const body = try std.mem.concat(gpa, u8, &.{ pre, c[0] });
        defer gpa.free(body);
        try coded(body, .E3601, c[1]);
    }
    try coded(pre ++ "device mos poly model \"n\" terminals [poly, diff, diff] fins v\n", .E3601, "fins v");
}

test "a selection by net on a layer that carries no net is E3602 at the call" {
    // Oracle: definition: met2 is listed in no `connect conductors` or
    // `connect global`, met1 is; the same call on met1 parses.
    try coded("connect conductors [met1]\nlayer v = met2.nets(\"A\")\n", .E3602, ".nets(\"A\")");
    try coded("connect conductors [met1]\nlayer v = met2.supply_nets()\nlvs supply \"VDD\"\n", .E3602, ".supply_nets");
    try coded("connect conductors [met1]\nlayer v = diff.nets_touching(met1)\n", .E3602, ".nets_touching");
    var o = try fx.ok("connect conductors [met1]\nlayer v = met1.nets(\"A\")\n");
    o.deinit();
}

test "a touching selection reading a layer selected by net is E3603 at its argument" {
    // Oracle: definition: the argument must exist before the nets do.
    try coded("connect conductors [met1, met2]\nlayer v = met1.nets(\"A\")\nlayer t = met2.nets_touching(v)\n", .E3603, "v)\n");
    try coded("connect conductors [met1, met2]\nlayer v = met1.nets(\"A\")\nlayer t = met2.nets_not_touching(v and met1)\n", .E3603, "v and met1)");
}

test "a supply selection with no lvs supply names is E3604" {
    // Oracle: definition: the supply names are what the selection reads; a
    // later `lvs supply` statement counts.
    try coded("connect conductors [met1]\nlayer v = met1.signal_nets()\n", .E3604, ".signal_nets");
    var o = try fx.ok("connect conductors [met1]\nlayer v = met1.supply_nets()\nlvs supply \"VDD\"\n");
    o.deinit();
}

test "a malformed selection by net is refused where written" {
    // Oracle: spec: patterns are quoted, non-empty, `*` and `?` only; a
    // selection applies to a named layer; the touching argument is polygons.
    const pre = "connect conductors [met1]\n";
    try fx.oneError(pre ++ "layer v = met1.nets()\n", "a net-name pattern in quotes");
    try fx.oneError(pre ++ "layer v = met1.nets(\"\")\n", "an empty pattern matches no net");
    try fx.oneError(pre ++ "layer v = met1.nets(\"[AB]\")\n", "`*` and `?` only");
    try fx.oneError(pre ++ "layer v = (met1 and met2).nets(\"A\")\n", "apply it to a layer");
    try fx.oneError(pre ++ "layer e = met2.edges()\nlayer v = met1.nets_touching(e)\n", "takes a polygon layer");
}

test "lowering a source built in code refuses what the parser refuses" {
    // Oracle: definition, one case per refusal, each message led by its
    // code; the same source without the fault lowers (the last case).
    const conductor = struct {
        fn f(a: std.mem.Allocator, src: *deck.DeckSource) anyerror!void {
            try src.connectivity.conductors.append(a, "vdd");
        }
    }.f;
    try lowered(&.{vdd_row}, conductor, "E3601: connect reads layer vdd");
    const via = struct {
        fn f(a: std.mem.Allocator, src: *deck.DeckSource) anyerror!void {
            try src.connectivity.vias.append(a, .{ .layer = "via", .connects = .{ "vdd", "met1" } });
        }
    }.f;
    try lowered(&.{vdd_row}, via, "E3601: connect reads layer vdd");
    const device = struct {
        fn f(a: std.mem.Allocator, src: *deck.DeckSource) anyerror!void {
            try src.devices.append(a, .{ .kind = .resistor, .marker = "met2", .model = "r", .terminals = &.{ "vdd", "met1" } });
        }
    }.f;
    try lowered(&.{vdd_row}, device, "E3601: device \"r\" reads layer vdd");
    try lowered(&.{.{ .name = "v", .op = .{ .nets = .{ .keep = true, .first = 0, .count = 1 } }, .layers = &.{"met2"} }}, nothing, "E3602: layer v selects by net on met2");
    try lowered(&.{ vdd_row, .{ .name = "t", .op = .{ .nets_touching = true }, .layers = &.{ "met1", "vdd" } } }, nothing, "E3603: layer t reads the nets");
    const no_supply = struct {
        fn f(_: std.mem.Allocator, src: *deck.DeckSource) anyerror!void {
            src.lvs.supply = .empty;
        }
    }.f;
    try lowered(&.{.{ .name = "s", .op = .{ .supply_nets = false }, .layers = &.{"met1"} }}, no_supply, "E3604: layer s selects supply nets");
    try lowered(&.{ vdd_row, .{ .name = "w", .op = .{ .sized = .{ .dx = 5, .dy = 5 } }, .layers = &.{"later"} }, .{ .name = "later", .op = .holes, .layers = &.{"met1"} } }, nothing, "w: unknown layer later");
    try lowered(&.{ vdd_row, .{ .name = "vdd", .op = .holes, .layers = &.{"met1"} } }, nothing, "layer vdd is declared twice");

    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var src: deck.DeckSource = .{};
    try src.layers.append(a, .{ .name = "met1", .stream = .{ 68, 20 } });
    try src.connectivity.conductors.append(a, "met1");
    try src.texts.append(a, "A*");
    try src.derived.append(a, vdd_row);
    try src.derived.append(a, .{ .name = "big", .op = .{ .sized = .{ .dx = 5, .dy = 5 } }, .layers = &.{"vdd"} });
    try src.derived.append(a, .{ .name = "fat", .op = .{ .sized = .{ .dx = 5, .dy = 5 } }, .layers = &.{"met1"} });
    var diag: deck.Diag = .{};
    var strings: StrTable = .empty;
    defer strings.deinit(gpa);
    const d = try deck.lower(a, gpa, &src, &strings, &diag);
    try testing.expectEqual(2, d.layers.netStart());
    try testing.expectEqual(1, @backingInt(d.layers.id(&strings, "fat").?));
    try testing.expectEqual(3, @backingInt(d.layers.id(&strings, "big").?));
}
