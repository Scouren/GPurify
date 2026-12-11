//! CDL's extensions and directives, and Spectre's `include`,
//! `parameters` and `simulator lang` sections (catalog LVS-070, LVS-071):
//! each construct against the plain SPICE or Spectre netlist that states
//! the same circuit, and the forms still refused.

const std = @import("std");
const testing = std.testing;
const ingest = @import("ingest");
const geom = @import("geom");
const nl = ingest.netlist;
const Netlist = nl.Netlist;
const StrTable = geom.StrTable;
const gpa = testing.allocator;

/// A flattened netlist as sorted device lines: model, kind, terminal
/// nets, parameters to six significant digits.
const Flat = struct {
    arena: std.heap.ArenaAllocator,
    devices: []const []const u8 = &.{},

    fn deinit(f: *Flat) void {
        f.arena.deinit();
    }

    fn expectSame(f: *const Flat, g: *const Flat) !void {
        try expectLines(f.devices, g.devices);
    }
};

// ---- private ----

fn expectLines(want: []const []const u8, got: []const []const u8) !void {
    if (want.len != got.len) {
        std.debug.print("want {d} lines, got {d}\n", .{ want.len, got.len });
        for (got) |g| std.debug.print("  got: {s}\n", .{g});
        return error.TestExpectedEqual;
    }
    for (want, got) |w, g| try testing.expectEqualStrings(w, g);
}

fn read(files: []const nl.File, dialect: nl.Dialect, diag: *nl.Diagnostic) !Flat {
    var strings: StrTable = .empty;
    defer strings.deinit(gpa);
    var n = try nl.readFiles(gpa, gpa, files, dialect, &strings, &.{}, .{}, diag);
    defer n.deinit(gpa);
    var f: Flat = .{ .arena = .init(gpa) };
    errdefer f.arena.deinit();
    const a = f.arena.allocator();
    const top = (try n.top(gpa)) orelse return error.NoTop;
    var flat = try nl.flattenTop(gpa, &n, top, &strings, diag);
    defer flat.deinit(gpa);
    const devices = try a.alloc([]const u8, flat.device_model.items.len);
    for (devices, 0..) |*d, row| {
        var text: std.ArrayList(u8) = .empty;
        try text.print(a, "{s} {s}", .{ strings.resolve(flat.device_model.items[row]), @tagName(flat.device_kind.items[row]) });
        for (flat.terminalsOf(@intCast(row))) |t| try text.print(a, " {s}", .{strings.resolve(flat.net_name.items[@backingInt(t)])});
        for (flat.paramsOf(@intCast(row))) |p| try text.print(a, " {s}={e:.5}", .{ strings.resolve(p.name), p.value });
        d.* = text.items;
    }
    std.mem.sort([]const u8, devices, {}, lessText);
    f.devices = devices;
    return f;
}

fn lessText(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.order(u8, a, b) == .lt;
}

fn spice(text: []const u8) !Flat {
    var diag: nl.Diagnostic = .{};
    return read(&.{.{ .path = "t.cdl", .text = text }}, .spice, &diag);
}

fn spectre(text: []const u8) !Flat {
    var diag: nl.Diagnostic = .{};
    return read(&.{.{ .path = "t.scs", .text = text }}, .spectre, &diag);
}

/// `text` (SPICE) refused with `err` on `line`.
fn refused(text: []const u8, err: anyerror, line: u32) !void {
    var diag: nl.Diagnostic = .{};
    try testing.expectError(err, read(&.{.{ .path = "t.cdl", .text = text }}, .spice, &diag));
    try testing.expectEqual(line, diag.line);
}

/// Two SPICE texts that must read to the same flat devices.
fn same(cdl: []const u8, plain: []const u8) !void {
    var a = try spice(cdl);
    defer a.deinit();
    var b = try spice(plain);
    defer b.deinit();
    try a.expectSame(&b);
}

test "CDL's $[model] and $W= are the model and a parameter, not a comment" {
    // Oracle: the CDL convention (Calibre, Dracula): `$[rpoly]` names the
    // model and `$W=7u` is w; the doc's former warning case now reads as
    // `R1 A B 3k rpoly w=7u`. `$X=`/`$Y=` only place the symbol, and `$ `
    // with a space is still a comment.
    try same(".SUBCKT r A B\nR1 A B 3k $[rpoly] $W=7u $X=1.5 $Y=2 $ a comment\n.ENDS\n", ".subckt r A B\nR1 A B 3k rpoly w=7u\n.ends\n");
    try same(".SUBCKT c A B\nC1 A B $[cmim] 2p $L=4u\n.ENDS\n", ".subckt c A B\nC1 A B 2p cmim l=4u\n.ends\n");
}

test "a CDL X card's slash and $PINS place the same instance as SPICE's" {
    // Oracle: CDL instance syntax: `X1 n1 n2 / inv` and `X1 / inv $PINS
    // Y=n2 A=n1` connect port A to n1 and Y to n2, as `X1 n1 n2 inv`.
    const inv = ".SUBCKT inv A Y\nR1 A Y 1k rpoly\n.ENDS\n";
    const plain = inv ++ ".SUBCKT top n1 n2\nX1 n1 n2 inv\n.ENDS\n";
    try same(inv ++ ".SUBCKT top n1 n2\nX1 n1 n2 / inv\n.ENDS\n", plain);
    try same(inv ++ ".SUBCKT top n1 n2\nX1 n1 n2 /inv\n.ENDS\n", plain);
    try same(inv ++ ".SUBCKT top n1 n2\nX1 / inv $PINS Y=n2 A=n1\n.ENDS\n", plain);
    // A port left out of $PINS, or named twice, is refused.
    try refused(inv ++ ".SUBCKT top n1 n2\nX1 / inv $PINS Y=n2\n.ENDS\n", error.Unexpected, 5);
    try refused(inv ++ ".SUBCKT top n1 n2\nX1 / inv $PINS Y=n2 Y=n1\n.ENDS\n", error.Unexpected, 5);
}

test "$SUB= is a bipolar transistor's substrate and refused on a two-pin device" {
    // Oracle: CDL's `$SUB=` names the substrate terminal: `Q1 c b e $SUB=s
    // npn` is `Q1 c b e s npn`; the deck's resistor has no third pin to
    // compare it on.
    try same(".SUBCKT q c b e s\nQ1 c b e npn $SUB=s\n.ENDS\n", ".subckt q c b e s\nQ1 c b e s npn\n.ends\n");
    try refused(".SUBCKT r a b s\nR1 a b 1k rpoly $SUB=s\n.ENDS\n", error.Unsupported, 2);
}

test "*.CONNECT and *.EQUIV join nets, *.RESI shorts the small resistors" {
    // Oracle: the CDL directives: `*.CONNECT a b` and `*.EQUIV vcc=vdd`
    // make one net of two names; with `*.RESI = 2000 R` a 1 kOhm resistor
    // is a short and a 3 kOhm one a resistor. Hand-written equivalents.
    try same(".SUBCKT t a b c\n*.CONNECT a b\nR1 a c 5k rpoly\nR2 b c 6k rpoly\n.ENDS\n", ".subckt t a b c\nR1 a c 5k rpoly\nR2 a c 6k rpoly\n.ends\n");
    try same(".SUBCKT t vdd x\n*.EQUIV vcc=vdd\nR1 vcc x 5k rpoly\n.ENDS\n", ".subckt t vdd x\nR1 vdd x 5k rpoly\n.ends\n");
    try same("*.RESI = 2000 R\n.SUBCKT t a b c\nR1 a m 1k rpoly\nR2 m c 3k rpoly\nR3 b c 7k rpoly\n.ENDS\n", ".subckt t a b c\nR2 a c 3k rpoly\nR3 b c 7k rpoly\n.ends\n");
    try refused("*.CONNECT a b\n.SUBCKT t a b\n.ENDS\n", error.Unsupported, 1);
}

test "*.MEGA reads m as mega; *.SCALE METER is accepted, any other unit refused" {
    // Oracle: CDL's `*.MEGA`: `1M` is 1e6 ohms (SPICE alone reads 1e-3);
    // `*.SCALE METER` states SPICE's own unit.
    try same("*.MEGA\n*.SCALE METER\n*.BIPOLAR\n.SUBCKT t a b\nR1 a b 2M rpoly\n.ENDS\n", ".subckt t a b\nR1 a b 2meg rpoly\n.ends\n");
    try refused("*.SCALE MICRON\n.SUBCKT t a b\n.ENDS\n", error.Unsupported, 1);
}

test "*.PININFO names ports of its subcircuit" {
    // Oracle: construct-from-answer: every pin `*.PININFO` names is a port
    // with direction I, O or B; anything else is refused at its line.
    try same(".SUBCKT t a b\n*.PININFO a:I b:O\nR1 a b 1k rpoly\n.ENDS\n", ".subckt t a b\nR1 a b 1k rpoly\n.ends\n");
    try refused(".SUBCKT t a b\n*.PININFO a:I c:O\nR1 a b 1k rpoly\n.ENDS\n", error.Unexpected, 2);
    try refused(".SUBCKT t a b\n*.PININFO a:Q\n.ENDS\n", error.Unexpected, 2);
}

test "a Spectre netlist split across include reads the same as one file" {
    // Oracle: equivalence law, Spectre's `include "file"`.
    const cells = "subckt inv (a y vdd vss)\n  M1 (y a vss vss) nch w=1u\n  M2 (y a vdd vdd) pch w=2u\nends inv\n";
    const top = "subckt top (a y vdd vss)\n  X1 (a y vdd vss) inv\nends top\nmodel nch bsim4\nmodel pch bsim4\n";
    var one = try spectre(cells ++ top);
    defer one.deinit();
    var diag: nl.Diagnostic = .{};
    var split = try read(&.{ .{ .path = "top.scs", .text = "include \"cells.scs\"\n" ++ top }, .{ .path = "cells.scs", .text = cells } }, .spectre, &diag);
    defer split.deinit();
    try one.expectSame(&split);
}

test "Spectre parameters: globals, subcircuit defaults and instance overrides" {
    // Oracle: hand-substituted: `parameters wmin=0.5u` globally; `leg`'s
    // w defaults to 2*wmin = 1u and l to w/4; X2 overrides w=3u (l 0.75u).
    var params = try spectre(
        \\parameters wmin=0.5u
        \\model nch bsim4
        \\subckt leg (d g s)
        \\  parameters w=2*wmin l=w/4
        \\  M1 (d g s s) nch w=w l=l
        \\ends leg
        \\subckt top (a b c)
        \\  X1 (a b c) leg
        \\  X2 (a b c) leg w=3u
        \\ends top
        \\
    );
    defer params.deinit();
    var by_hand = try spectre("model nch bsim4\nsubckt top (a b c)\n  M1 (a b c c) nch w=1u l=0.25u\n  M2 (a b c c) nch w=3u l=0.75u\nends top\n");
    defer by_hand.deinit();
    try params.expectSame(&by_hand);
}

test "simulator lang switches between Spectre and SPICE sections of one file" {
    // Oracle: Spectre's `simulator lang=` statement: a SPICE subcircuit
    // in a SPICE section, placed from the Spectre section, reads as the
    // all-Spectre netlist.
    var mixed = try spectre(
        \\model nch bsim4
        \\simulator lang=spice
        \\.subckt inv a y vss
        \\M1 y a vss vss nch w=1u $ a SPICE comment
        \\.ends
        \\simulator lang=spectre
        \\subckt top (a y vss)
        \\  X1 (a y vss) inv
        \\ends top
        \\
    );
    defer mixed.deinit();
    var plain = try spectre("model nch bsim4\nsubckt inv (a y vss)\n  M1 (y a vss vss) nch w=1u\nends inv\nsubckt top (a y vss)\n  X1 (a y vss) inv\nends top\n");
    defer plain.deinit();
    try mixed.expectSame(&plain);
}

test "a Spectre M is mega, as Spectre's scale factors say" {
    // Oracle: Spectre's scale-factor table (M 1e6, m 1e-3): `r=2M` is 2e6
    // ohms where SPICE's `2M` is 2e-3.
    var f = try spectre("model rp resistor\nsubckt t (a b)\n  R1 (a b) rp r=2M\n  R2 (a b) rp r=3m\nends t\n");
    defer f.deinit();
    try expectLines(&.{ "rp resistor a b r=2.00000e6", "rp resistor a b r=3.00000e-3" }, f.devices);
}

test "the fuzz seeds for the new constructs read, as worked by hand" {
    // Oracle: each seed counted by hand, rows in the order they are made
    // (every definition's defaults in file order, then each new value set
    // where it is placed). params_cdl.sp: inv read twice (the default
    // w=1u, then X2's w=3u), two devices and the nets a, y, vss, vdd each;
    // top holds R1, C1 and the instances X1, X2, X3 on in, out (out2 joined
    // by *.CONNECT), m, n2, vss. resi.cdl: R2 (1 ohm under *.RESI = 10) is
    // a short, so top holds R1 and R3 on a, n2 (= n3), b. params_lang.scs:
    // inv twice (w=1u, then X1's w=2u), buf with two instances on a, y,
    // vdd, vss, m, top with one.
    // The fuzz oracle's card law replays these, so each must be accepted.
    const paths = @import("paths");
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var root = try std.Io.Dir.cwd().openDir(testing.io, paths.root, .{});
    defer root.close(testing.io);
    const Want = struct { []const u8, nl.Dialect, []const u8 };
    const seeds = [_]Want{
        .{ "tests/fuzz/seeds/netlist_spice/params_cdl.sp", .spice, "inv 2 0 4\ntop 2 3 5\ninv 2 0 4\n" },
        .{ "tests/fuzz/seeds/netlist_spice/resi.cdl", .spice, "top 2 0 3\n" },
        .{ "tests/fuzz/seeds/netlist_spectre/params_lang.scs", .spectre, "inv 2 0 4\nbuf 0 2 5\ntop 0 1 4\ninv 2 0 4\n" },
    };
    for (seeds) |s| {
        const text = try root.readFileAlloc(testing.io, s[0], a, .unlimited);
        var strings: StrTable = .empty;
        defer strings.deinit(gpa);
        var diag: nl.Diagnostic = .{};
        var n = nl.readFiles(gpa, gpa, &.{.{ .path = s[0], .text = text }}, s[1], &strings, &.{}, .{}, &diag) catch |err| {
            std.debug.print("{s}: {t} line {d}: {s}\n", .{ s[0], err, diag.line, diag.token() });
            return err;
        };
        defer n.deinit(gpa);
        // Per row: name, devices, instances, nets.
        var got: std.ArrayList(u8) = .empty;
        for (0..n.subcktCount()) |row| {
            const id: nl.SubcktId = @fromBackingInt(@as(u32, @intCast(row)));
            const d = n.devicesOf(id);
            var inst: u32 = 0;
            for (n.instance_subckt.items) |c| inst += @intFromBool(c == id);
            var nets: u32 = 0;
            for (n.net_subckt.items) |c| nets += @intFromBool(c == id);
            try got.print(a, "{s} {d} {d} {d}\n", .{ strings.resolve(n.subckt_name.items[row]), d[1] - d[0], inst, nets });
        }
        try testing.expectEqualStrings(s[2], got.items);
    }
}
