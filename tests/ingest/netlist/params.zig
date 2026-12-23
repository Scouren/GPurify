//! SPICE reading switches and the constructs of catalog LVS-070 that need
//! more than one card to mean anything: `.param` and its expressions,
//! parameterised subcircuits with defaults and per-instance overrides,
//! `.global`, `.include` and `.lib`, `.model`, `.option scale`, and case
//! as a switch. Each against a hand-worked value or the netlist that
//! states the same circuit without the construct.

const std = @import("std");
const testing = std.testing;
const ingest = @import("ingest");
const geom = @import("geom");
const nl = ingest.netlist;
const Netlist = nl.Netlist;
const StrTable = geom.StrTable;
const DeviceRecognition = ingest.deck.DeviceRecognition;
const gpa = testing.allocator;

/// A flattened netlist as sorted text lines, one per device: model, name,
/// terminal nets, then each parameter `name=value` with the value to six
/// significant digits; and the port names in order.
const Flat = struct {
    arena: std.heap.ArenaAllocator,
    ports: []const []const u8 = &.{},
    devices: []const []const u8 = &.{},

    fn deinit(f: *Flat) void {
        f.arena.deinit();
    }

    fn expectSame(f: *const Flat, g: *const Flat) !void {
        try expectLines(f.ports, g.ports);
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

/// `files` read as `dialect` and flattened below their one top.
fn flatOf(files: []const nl.File, dialect: nl.Dialect, devices: *const DeviceRecognition, options: nl.Options, diag: *nl.Diagnostic) !Flat {
    var strings: StrTable = .empty;
    defer strings.deinit(gpa);
    var n = try nl.readFiles(gpa, gpa, files, dialect, &strings, devices, options, diag);
    defer n.deinit(gpa);
    return flatText(&n, &strings, diag);
}

fn spice(text: []const u8) !Flat {
    var diag: nl.Diagnostic = .{};
    return flatOf(&.{.{ .path = "top.sp", .text = text }}, .spice, &.{}, .{}, &diag);
}

fn flatText(n: *const Netlist, strings: *StrTable, diag: *nl.Diagnostic) !Flat {
    var f: Flat = .{ .arena = .init(gpa) };
    errdefer f.arena.deinit();
    const a = f.arena.allocator();
    const top = (try n.top(gpa)) orelse return error.NoTop;
    var flat = try nl.flattenTop(gpa, n, top, strings, diag);
    defer flat.deinit(gpa);
    const ports = try a.alloc([]const u8, flat.port_net.items.len);
    for (flat.port_net.items, ports) |p, *s| s.* = try a.dupe(u8, strings.resolve(flat.net_name.items[@backingInt(p)]));
    const devices = try a.alloc([]const u8, flat.device_model.items.len);
    for (devices, 0..) |*d, row| {
        var text: std.ArrayList(u8) = .empty;
        try text.print(a, "{s} {s}", .{ strings.resolve(flat.device_model.items[row]), @tagName(flat.device_kind.items[row]) });
        for (flat.terminalsOf(@intCast(row))) |t| try text.print(a, " {s}", .{strings.resolve(flat.net_name.items[@backingInt(t)])});
        for (flat.paramsOf(@intCast(row))) |p| try text.print(a, " {s}={e:.5}", .{ strings.resolve(p.name), p.value });
        d.* = text.items;
    }
    std.mem.sort([]const u8, devices, {}, lessText);
    f.ports = ports;
    f.devices = devices;
    return f;
}

fn lessText(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.order(u8, a, b) == .lt;
}

/// `text` read against a deck whose one device is the transistor `nch`,
/// its `netlist_scale` `scale_nm`, over `all` cards or `X` cards' bare sizes.
fn scaled(text: []const u8, scale_nm: ?f64, all: bool) !Flat {
    var strings: StrTable = .empty;
    defer strings.deinit(gpa);
    const model = try strings.intern(gpa, "nch");
    const devices: DeviceRecognition = .{ .kind = &.{.mos}, .model = &.{model}, .netlist_scale_nm = scale_nm, .netlist_scale_all = all };
    var diag: nl.Diagnostic = .{};
    var n = try nl.readFiles(gpa, gpa, &.{.{ .path = "top.sp", .text = text }}, .spice, &strings, &devices, .{}, &diag);
    defer n.deinit(gpa);
    return flatText(&n, &strings, &diag);
}

/// The one device of `text` (flattened) as its line.
fn oneDevice(text: []const u8) ![]const u8 {
    var f = try spice(text);
    defer f.deinit();
    try testing.expectEqual(1, f.devices.len);
    return gpa.dupe(u8, f.devices[0]);
}

test ".param values and expressions are worked by hand" {
    // Oracle: hand arithmetic. wn = 0.5u, wp = 2*wn = 1u, l = 'wn/2 + 25n'
    // = 0.275u; .param order is free (wp before wn reads the same).
    var f = try spice(
        \\.param wp = '2*wn' wn=0.5u
        \\.param l={wn/2 + 25n}
        \\.subckt inv a y vdd vss
        \\M1 y a vss vss nfet w=wn l=l
        \\M2 y a vdd vdd pfet w=wp l=l
        \\.ends
        \\
    );
    defer f.deinit();
    try expectLines(&.{
        "nfet mos y a vss vss w=5.00000e-7 l=2.75000e-7",
        "pfet mos y a vdd vdd w=1.00000e-6 l=2.75000e-7",
    }, f.devices);
}

test "a parameterised subcircuit equals the same subcircuit with its values substituted" {
    // Oracle: equivalence law. Defaults (w=1u, l='w/4'), one override of w
    // (so l follows it: 0.5u) and one of both, against the same three
    // devices written out with the numbers by hand.
    var params = try spice(
        \\.subckt leg d g s w=1u l='w/4'
        \\M1 d g s s nfet w=w l=l
        \\.ends
        \\.subckt top a b c
        \\X1 a b c leg
        \\X2 a b c leg w=2u
        \\X3 a b c leg PARAMS: w=3u l=1u
        \\.ends
        \\
    );
    defer params.deinit();
    var by_hand = try spice(
        \\.subckt top a b c
        \\M1 a b c c nfet w=1u l=0.25u
        \\M2 a b c c nfet w=2u l=0.5u
        \\M3 a b c c nfet w=3u l=1u
        \\.ends
        \\
    );
    defer by_hand.deinit();
    try params.expectSame(&by_hand);
    // A parameter the subcircuit does not declare is refused, never dropped.
    var diag: nl.Diagnostic = .{};
    try testing.expectError(error.Unexpected, flatOf(&.{.{ .path = "t.sp", .text = ".subckt leg d w=1u\nR1 d 0 1k r\n.ends\n.subckt top a\nX1 a leg q=2\n.ends\n" }}, .spice, &.{}, .{}, &diag));
    try testing.expectEqual(5, diag.line);
}

test "a local .param shadows a global, and an undefined name is refused" {
    // Oracle: ngspice scoping: a subcircuit's .param is local to it; the
    // global r0 = 1k is 2k inside `half`.
    const text =
        \\.param r0=1k
        \\.subckt half a b
        \\.param r0=2k
        \\R1 a b 'r0' rpoly
        \\.ends
        \\.subckt top a b
        \\X1 a b half
        \\R2 a b r0 rpoly
        \\.ends
        \\
    ;
    var f = try spice(text);
    defer f.deinit();
    try expectLines(&.{ "rpoly resistor a b r=1.00000e3", "rpoly resistor a b r=2.00000e3" }, f.devices);
    var diag: nl.Diagnostic = .{};
    try testing.expectError(error.UndefinedParam, flatOf(&.{.{ .path = "t.sp", .text = ".subckt top a b\nR1 a b 'rx*2' rpoly\n.ends\n" }}, .spice, &.{}, .{}, &diag));
    try testing.expectEqual(2, diag.line);
    try testing.expectEqualStrings("'rx*2'", diag.token());
}

test ".global nets are one net through the hierarchy" {
    // Oracle: construct-from-answer (ngspice .global): `vdd` inside `inv`
    // is the top's `vdd`, not `X1.vdd`; a non-global inner net is still
    // per instance.
    var f = try spice(
        \\.global vdd
        \\.subckt inv a y
        \\M1 y a vdd vdd pfet
        \\M2 y a n1 n1 nfet
        \\.ends
        \\.subckt top in out vdd
        \\X1 in out inv
        \\.ends
        \\
    );
    defer f.deinit();
    try expectLines(&.{ "nfet mos out in X1.n1 X1.n1", "pfet mos out in vdd vdd" }, f.devices);
    // A global the top does not name is still one net for every instance.
    var g = try spice(".global gnd\n.subckt c a\nR1 a gnd 1k r\n.ends\n.subckt top x y\nX1 x c\nX2 y c\n.ends\n");
    defer g.deinit();
    try expectLines(&.{ "r resistor x gnd r=1.00000e3", "r resistor y gnd r=1.00000e3" }, g.devices);
}

test "read case-blind, a .global net used in another case is the same global" {
    // Oracle: metamorphic relation (SPICE is case-blind): `.global VDD`
    // used as `vdd` in the top and `Vdd` in a cell the top does not wire
    // it to flattens, read with `case = .insensitive`, to the netlist
    // spelled `VDD` throughout read as written: one net, the declared
    // spelling, never `X1.Vdd`.
    const same =
        \\.global VDD
        \\.subckt inv a y
        \\M1 y a VDD VDD pfet
        \\.ends
        \\.subckt top a y VDD
        \\X1 a y inv
        \\.ends
        \\
    ;
    const mixed =
        \\.global VDD
        \\.subckt inv a y
        \\M1 y a Vdd vdd pfet
        \\.ends
        \\.subckt top a y vdd
        \\X1 a y inv
        \\.ends
        \\
    ;
    var want = try spice(same);
    defer want.deinit();
    try expectLines(&.{"pfet mos y a VDD VDD"}, want.devices);
    var diag: nl.Diagnostic = .{};
    var got = try flatOf(&.{.{ .path = "m.sp", .text = mixed }}, .spice, &.{}, .{ .case = .insensitive }, &diag);
    defer got.deinit();
    try want.expectSame(&got);
}

test "a netlist split across .include and .lib reads the same as the one file" {
    // Oracle: equivalence law: the same cards in one file and spread over
    // three, one of them a library section, a path relative to the
    // including file.
    const whole =
        \\.param wn=1u
        \\.subckt inv a y vdd vss
        \\M1 y a vss vss nfet w=wn
        \\M2 y a vdd vdd pfet w='2*wn'
        \\.ends
        \\.subckt top a y vdd vss
        \\X1 a y vdd vss inv
        \\.ends
        \\
    ;
    var one = try spice(whole);
    defer one.deinit();
    const files = [_]nl.File{
        .{ .path = "work/top.sp", .text = ".lib 'lib/corners.lib' tt\n.include \"cells/inv.sp\"\n.subckt top a y vdd vss\nX1 a y vdd vss inv\n.ends\n" },
        .{ .path = "work/lib/corners.lib", .text = ".lib ff\n.param wn=2u\n.endl\n.lib tt\n.param wn=1u\n.endl tt\n" },
        .{ .path = "work/cells/inv.sp", .text = ".subckt inv a y vdd vss\nM1 y a vss vss nfet w=wn\nM2 y a vdd vdd pfet w='2*wn'\n.ends\n" },
    };
    var diag: nl.Diagnostic = .{};
    var split = try flatOf(&files, .spice, &.{}, .{}, &diag);
    defer split.deinit();
    try one.expectSame(&split);
}

test "an include cycle and a missing include are refused with their file and line" {
    // Oracle: construct-from-answer: a.sp includes b.sp, which includes
    // a.sp again; a file the table lacks is `MissingInclude` at its line.
    var strings: StrTable = .empty;
    defer strings.deinit(gpa);
    var diag: nl.Diagnostic = .{};
    const cycle = [_]nl.File{ .{ .path = "a.sp", .text = "* a\n.include b.sp\n" }, .{ .path = "b.sp", .text = ".subckt x a\n.ends\n.include a.sp\n" } };
    try testing.expectError(error.CyclicInclude, nl.readFiles(gpa, gpa, &cycle, .spice, &strings, &.{}, .{}, &diag));
    try testing.expectEqualStrings("b.sp", diag.path());
    try testing.expectEqual(3, diag.line);
    const missing = [_]nl.File{.{ .path = "a.sp", .text = "* a\n\n.include gone.sp\n" }};
    try testing.expectError(error.MissingInclude, nl.readFiles(gpa, gpa, &missing, .spice, &strings, &.{}, .{}, &diag));
    try testing.expectEqual(3, diag.line);
    try testing.expectEqualStrings("a.sp", diag.path());
}

test "gathering includes from disk keeps only the files in the arena, each round's expansion freed" {
    // Oracle: a bound worked from the files: top.sp includes a.sp, which
    // includes b.sp, which includes c.sp, so the gather takes four rounds.
    // The arena is a fixed buffer of the paths and texts plus 4 KiB for
    // the file table; one round's cards (24 B a token, ~13 KB a file here)
    // kept in it would overflow it. The scratch is the leak-checking
    // allocator, so a round not freed fails too.
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const io = testing.io;
    var texts: [4]std.ArrayList(u8) = @splat(.empty);
    defer for (&texts) |*t| t.deinit(gpa);
    const names = [_][]const u8{ "top.sp", "a.sp", "b.sp", "c.sp" };
    var need: usize = 4096;
    for (names, &texts, 0..) |name, *t, k| {
        if (k + 1 < names.len) try t.print(gpa, ".include {s}\n", .{names[k + 1]});
        for (0..120) |r| try t.print(gpa, "R{d} n{d} n{d} 1k\n", .{ r, r, r + 1 });
        try tmp.dir.writeFile(io, .{ .sub_path = name, .data = t.items });
        need += name.len + t.items.len;
    }
    const buf = try gpa.alloc(u8, need);
    defer gpa.free(buf);
    var fixed: std.heap.FixedBufferAllocator = .init(buf);
    var diag: nl.Diagnostic = .{};
    const files = try nl.gather(fixed.allocator(), gpa, io, tmp.dir, .{ .path = "top.sp", .text = texts[0].items }, .spice, &diag);
    try testing.expectEqual(names.len, files.len);
    for (names, files, &texts) |name, f, t| {
        try testing.expectEqualStrings(name, f.path);
        try testing.expectEqualStrings(t.items, f.text);
    }
}

test ".model names a device family an X card may call" {
    // Oracle: ngspice's .model types: `nch nmos` makes `XM1 … nch` a MOS
    // transistor, as `M1 … nch` is; an M card on a resistor model is refused.
    const x = try oneDevice(".model nch nmos (level=54)\n.subckt top d g s b\nXM1 d g s b nch w=1u\n.ends\n");
    defer gpa.free(x);
    const m = try oneDevice(".subckt top d g s b\nM1 d g s b nch w=1u\n.ends\n");
    defer gpa.free(m);
    try testing.expectEqualStrings(m, x);
    var diag: nl.Diagnostic = .{};
    try testing.expectError(error.Unexpected, flatOf(&.{.{ .path = "t.sp", .text = ".model rp r\n.subckt top d g s b\nM1 d g s b rp\n.ends\n" }}, .spice, &.{}, .{}, &diag));
    try testing.expectEqual(3, diag.line);
}

test ".option scale multiplies every length, an area by its square" {
    // Oracle: HSPICE's element scale: w=2 with scale=1u is 2e-6 m; as=4
    // is 4e-12 m^2; a count (nf) is unscaled.
    const got = try oneDevice(".option scale=1u\n.subckt top d g s b\nM1 d g s b nch w=2 l=0.5 as=4 nf=2\n.ends\n");
    defer gpa.free(got);
    try testing.expectEqualStrings("nch mos d g s b w=2.00000e-6 l=5.00000e-7 as=4.00000e-12 nf=2.00000e0", got);
}

test "a deck's scale over all cards is the netlist's own .option scale" {
    // Oracle: metamorphic relation, the netlist with the line `.option
    // scale=1u` read without a deck scale; and sky130_fd_sc_hd's inv_1, whose
    // `w=650000u l=150000u` is drawn 0.65 by 0.15 um (650000e-6 times 1e-6 m).
    const body = ".subckt top d g s b\n" ++
        "X1 d g s b nch w=650000u l=150000u ad=1.69e+11p nf=2\n" ++
        "M1 d g s b nch W=0.42 L=0.15 PD=1.4\n" ++
        "D1 s d dnw area=4 pj=8e6u\n.ends\n";
    var stated = try scaled(".option scale=1u\n" ++ body, null, false);
    defer stated.deinit();
    var deck = try scaled(body, 1000.0, true);
    defer deck.deinit();
    try stated.expectSame(&deck);
    try expectLines(&.{
        "dnw diode s d area=4.00000e-12 perim=8.00000e-6",
        "nch mos d g s b w=4.20000e-7 l=1.50000e-7 pd=1.40000e-6",
        "nch mos d g s b w=6.50000e-7 l=1.50000e-7 ad=1.69000e-13 nf=2.00000e0",
    }, deck.devices);
}

test "a netlist's own .option scale takes the place of the deck's" {
    // Oracle: SPICE's one unit per netlist: `W=0.42` under `.option
    // scale=1u` is 0.42 um whatever the deck says, never scaled twice; at
    // `scale=2u` it is 0.84 um.
    const card = ".subckt top d g s b\nX1 d g s b nch W=0.42 L=0.15\n.ends\n";
    for ([_]bool{ false, true }) |all| {
        var once = try scaled(".option scale=1u\n" ++ card, 1000.0, all);
        defer once.deinit();
        try expectLines(&.{"nch mos d g s b w=4.20000e-7 l=1.50000e-7"}, once.devices);
        var other = try scaled(".option scale=2u\n" ++ card, 1000.0, all);
        defer other.deinit();
        try expectLines(&.{"nch mos d g s b w=8.40000e-7 l=3.00000e-7"}, other.devices);
    }
}

test "case-insensitive reading of a case-shuffled netlist equals the original" {
    // Oracle: metamorphic relation (SPICE is case-blind): every name's case
    // shuffled, read with `case = .insensitive`, flattens to the original
    // read as written; the first spelling of each name is kept.
    const original =
        \\.subckt inv a y vdd vss
        \\M1 y a vss vss nfet w=1u
        \\M2 y a vdd vdd pfet w=2u
        \\.ends
        \\.subckt top a y vdd vss
        \\X1 a y vdd vss inv
        \\.ends
        \\
    ;
    const shuffled =
        \\.SUBCKT inv a y vdd vss
        \\M1 Y A VSS vss nfet W=1u
        \\m2 y a VDD Vdd pfet w=2U
        \\.Ends
        \\.subckt top a y vdd vss
        \\x1 A y VDD vss INV
        \\.ENDS
        \\
    ;
    var want = try spice(original);
    defer want.deinit();
    var diag: nl.Diagnostic = .{};
    var got = try flatOf(&.{.{ .path = "s.sp", .text = shuffled }}, .spice, &.{}, .{ .case = .insensitive }, &diag);
    defer got.deinit();
    try want.expectSame(&got);
    // Read case-sensitively, `INV` is no subcircuit.
    try testing.expectError(error.UndefinedSubckt, flatOf(&.{.{ .path = "s.sp", .text = shuffled }}, .spice, &.{}, .{}, &diag));
}
