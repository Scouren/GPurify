//! Device families in the reference reader (catalog LVS-067, report ids
//! L15, L16): a deck model called as a device in either dialect, whether or
//! not the netlist defines a subcircuit of that name; and a transistor's
//! sizes written by position (catalog LVS-078, report id L17). Each
//! construct is checked against the netlist that states the same devices
//! the way the reader always read.

const std = @import("std");
const testing = std.testing;
const ingest = @import("ingest");
const geom = @import("geom");
const nl = ingest.netlist;
const StrTable = geom.StrTable;
const StrId = geom.StrId;
const DeviceKind = ingest.deck.DeviceKind;
const DeviceRecognition = ingest.deck.DeviceRecognition;
const gpa = testing.allocator;

/// A flattened netlist as sorted device lines: model, kind, terminal nets,
/// parameters to six significant digits.
const Flat = struct {
    arena: std.heap.ArenaAllocator,
    devices: []const []const u8 = &.{},

    fn deinit(f: *Flat) void {
        f.arena.deinit();
    }
};

/// The deck's recognisers, by model and kind.
const Model = struct { []const u8, DeviceKind };

/// The deck a netlist is read against: its models and reading switches.
const Deck = struct {
    models: []const Model,
    positional_wl: bool = false,
    /// Every model called as a subcircuit (`subckt`).
    called: bool = false,
};

// ---- private ----

/// `text` read in `dialect` against `deck`, flattened from its one top.
fn read(text: []const u8, dialect: nl.Dialect, deck: Deck, diag: *nl.Diagnostic) !Flat {
    const models = deck.models;
    var strings: StrTable = .empty;
    defer strings.deinit(gpa);
    var kinds: [8]DeviceKind = undefined;
    var ids: [8]StrId = undefined;
    std.debug.assert(models.len <= kinds.len);
    for (models, 0..) |m, k| {
        kinds[k] = m[1];
        ids[k] = try strings.intern(gpa, m[0]);
    }
    var called: [8]StrId = ids;
    std.mem.sortUnstable(StrId, called[0..models.len], {}, lessId);
    const devices: DeviceRecognition = .{ .called = if (deck.called) called[0..models.len] else &.{}, .kind = kinds[0..models.len], .model = ids[0..models.len], .netlist_positional_wl = deck.positional_wl };
    var n = try nl.readFiles(gpa, gpa, &.{.{ .path = "t", .text = text }}, dialect, &strings, &devices, .{}, diag);
    defer n.deinit(gpa);
    var f: Flat = .{ .arena = .init(gpa) };
    errdefer f.arena.deinit();
    const a = f.arena.allocator();
    const top = (try n.top(gpa)) orelse return error.NoTop;
    var flat = try nl.flattenTop(gpa, &n, top, &strings, diag);
    defer flat.deinit(gpa);
    const lines = try a.alloc([]const u8, flat.device_model.items.len);
    for (lines, 0..) |*d, row| {
        var text_out: std.ArrayList(u8) = .empty;
        try text_out.print(a, "{s} {s}", .{ strings.resolve(flat.device_model.items[row]), @tagName(flat.device_kind.items[row]) });
        for (flat.terminalsOf(@intCast(row))) |t| try text_out.print(a, " {s}", .{strings.resolve(flat.net_name.items[@backingInt(t)])});
        for (flat.paramsOf(@intCast(row))) |p| try text_out.print(a, " {s}={e:.5}", .{ strings.resolve(p.name), p.value });
        d.* = text_out.items;
    }
    std.mem.sort([]const u8, lines, {}, lessText);
    f.devices = lines;
    return f;
}

fn lessText(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.order(u8, a, b) == .lt;
}

fn lessId(_: void, a: StrId, b: StrId) bool {
    return @backingInt(a) < @backingInt(b);
}

/// The two texts read to the same flat devices.
fn same(a_text: []const u8, a_dialect: nl.Dialect, b_text: []const u8, b_dialect: nl.Dialect, deck: Deck) !void {
    var diag: nl.Diagnostic = .{};
    var a = try read(a_text, a_dialect, deck, &diag);
    defer a.deinit();
    var b = try read(b_text, b_dialect, deck, &diag);
    defer b.deinit();
    if (a.devices.len != b.devices.len) {
        for (a.devices) |l| std.debug.print("  a: {s}\n", .{l});
        for (b.devices) |l| std.debug.print("  b: {s}\n", .{l});
        return error.TestExpectedEqual;
    }
    for (a.devices, b.devices) |x, y| try testing.expectEqualStrings(x, y);
}

/// `text` gives exactly the device lines `want`, sorted.
fn gives(text: []const u8, dialect: nl.Dialect, deck: Deck, want: []const []const u8) !void {
    var diag: nl.Diagnostic = .{};
    var f = try read(text, dialect, deck, &diag);
    defer f.deinit();
    if (f.devices.len != want.len) {
        for (f.devices) |l| std.debug.print("  got: {s}\n", .{l});
        return error.TestExpectedEqual;
    }
    for (want, f.devices) |w, g| try testing.expectEqualStrings(w, g);
}

test "a Spectre instance of a deck model is that device though the netlist defines the subcircuit" {
    // Oracle: metamorphic, catalog LVS-067 (report L16): the SPICE `X` call
    // of the same model, which the reader already reads as the device, and
    // the line worked by hand. The defined body (one inner resistor) never
    // appears, and the definition is no candidate top.
    const models = [_]Model{ .{ "rhigh", .resistor }, .{ "nch", .mos } };
    const scs =
        \\subckt rhigh a b
        \\r0 (a b) resistor r=1k
        \\ends rhigh
        \\subckt nch d g s b
        \\parameters w=1u l=1u
        \\m0 (d g s b) nmos w=w l=l
        \\ends nch
        \\subckt top n1 n2 n3
        \\xr1 (n1 n2) rhigh w=2u l=10u
        \\xm1 (n2 n3 n1 n1) nch w=1u l=150n
        \\ends top
        \\
    ;
    const spice =
        \\.subckt top n1 n2 n3
        \\XR1 n1 n2 rhigh w=2u l=10u
        \\XM1 n2 n3 n1 n1 nch w=1u l=0.15u
        \\.ends
        \\
    ;
    try same(scs, .spectre, spice, .spice, .{ .models = &models });
    try gives(scs, .spectre, .{ .models = &models }, &.{
        "nch mos n2 n3 n1 n1 w=1.00000e-6 l=1.50000e-7",
        "rhigh resistor n1 n2 w=2.00000e-6 l=1.00000e-5",
    });
}

test "positional transistor sizes read in HSPICE's order only under the deck's switch" {
    // Oracle: metamorphic, catalog LVS-078 (report L17): under
    // `netlist_positional_wl` a card's bare numbers are the named card's
    // `l`, `w`, `ad`, `as` (HSPICE's MOSFET element order); without it, and
    // with a token that is no number or a ninth number, the card is refused.
    const models = [_]Model{.{ "nch", .mos }};
    const positional = ".subckt top n1 n2 n3\nM1 n2 n3 n1 n1 nch 0.15u 1u 0.5p 0.4p\n.ends\n";
    const named = ".subckt top n1 n2 n3\nM1 n2 n3 n1 n1 nch l=0.15u w=1u ad=0.5p as=0.4p\n.ends\n";
    try same(positional, .spice, named, .spice, .{ .models = &models, .positional_wl = true });
    try gives(positional, .spice, .{ .models = &models, .positional_wl = true }, &.{"nch mos n2 n3 n1 n1 l=1.50000e-7 w=1.00000e-6 ad=5.00000e-13 as=4.00000e-13"});
    var diag: nl.Diagnostic = .{};
    try testing.expectError(error.TerminalCount, read(positional, .spice, .{ .models = &models }, &diag));
    for ([_][]const u8{
        ".subckt top n1 n2 n3\nM1 n2 n3 n1 n1 nch 0.15u big\n.ends\n",
        ".subckt top n1 n2 n3\nM1 n2 n3 n1 n1 nch 1 2 3 4 5 6 7 8 9\n.ends\n",
    }) |text| try testing.expectError(error.Unexpected, read(text, .spice, .{ .models = &models, .positional_wl = true }, &diag));
}

test "a diode card's bare numbers are its area and its junction perimeter" {
    // Oracle: metamorphic, HSPICE's diode element order (`Dxxx n+ n- mname
    // area pj`): the card gf180mcu_fd_sc_mcu7t5v0__antenna.cdl writes is the
    // card naming both; a third number, or a word after the area, is refused.
    const models = [_]Model{.{ "dnw", .diode }};
    const named = ".subckt top a k\nD0 a k dnw area=0.2052p pj=1.86u m=1\n.ends\n";
    try same(".subckt top a k\nd0 a k dnw 0.2052p 1.86u $m=1\n.ends\n", .spice, named, .spice, .{ .models = &models });
    try gives(".subckt top a k\nD0 a k dnw 4p\n.ends\n", .spice, .{ .models = &models }, &.{"dnw diode a k area=4.00000e-12"});
    var diag: nl.Diagnostic = .{};
    for ([_][]const u8{ "D0 a k dnw 4p 8u 1", "D0 a k dnw 4p off" }) |card| {
        const text = try std.fmt.allocPrint(gpa, ".subckt top a k\n{s}\n.ends\n", .{card});
        defer gpa.free(text);
        try testing.expectError(error.Unexpected, read(text, .spice, .{ .models = &models }, &diag));
    }
    // Four nets and no number is still a card with a terminal too many.
    try testing.expectError(error.TerminalCount, read(".subckt top a k b\nD0 a k b dnw\n.ends\n", .spice, .{ .models = &models }, &diag));
}

test "a call of a PDK resistor or capacitor model may name its body" {
    // Oracle: the PDK models' pin lists (sky130 `res_high_po_0p35 r0 r1 b`,
    // `cap_var_lvt c0 c1 b`; report id L15): the third net of a call is the
    // device's third terminal, in SPICE and Spectre alike; a primitive `R`
    // card's third token stays its value, and a call naming four nets is
    // refused.
    const models = [_]Model{ .{ "rhigh", .resistor }, .{ "cvar", .capacitor } };
    const spice = ".subckt top n1 n2 n3\nXR1 n1 n2 n3 rhigh w=0.35u l=5u\nXC1 n2 n1 n3 cvar w=5u l=0.5u\n.ends\n";
    const scs = "subckt top n1 n2 n3\nxr1 (n1 n2 n3) rhigh w=0.35u l=5u\nxc1 (n2 n1 n3) cvar w=5u l=0.5u\nends top\n";
    try same(scs, .spectre, spice, .spice, .{ .models = &models });
    try gives(spice, .spice, .{ .models = &models }, &.{
        "cvar capacitor n2 n1 n3 w=5.00000e-6 l=5.00000e-7",
        "rhigh resistor n1 n2 n3 w=3.50000e-7 l=5.00000e-6",
    });
    try gives(".subckt top n1 n2\nR1 n1 n2 2k rhigh\n.ends\n", .spice, .{ .models = &models }, &.{"rhigh resistor n1 n2 r=2.00000e3"});
    var diag: nl.Diagnostic = .{};
    try testing.expectError(error.TerminalCount, read(".subckt top n1 n2 n3 n4\nXR1 n1 n2 n3 n4 rhigh\n.ends\n", .spice, .{ .models = &models }, &diag));
}

test "an R card of a model the deck calls as a subcircuit has a body where another has its value" {
    // Oracle: SG13G2's own netlist, res_devices/netlist/rppd.cdl: its four
    // spellings of one resistor, each a call of the model with three nets
    // (resistors_mod.lib: `.subckt rppd 1 2 bn`). A model called by an R card
    // keeps its value there, so a name is no value and is refused.
    const deck: Deck = .{ .models = &.{ .{ "rppd", .resistor }, .{ "cap", .capacitor } }, .called = true };
    const call = ".subckt top a b s\nX1 a b s rppd w=0.7u l=1.2u\n.ends\n";
    try same(".SUBCKT top a b s\nRp3 a b s rppd l=1.2u w=0.7u\n.ENDS\n", .spice, ".subckt top a b s\nX1 a b s rppd l=1.2u w=0.7u\n.ends\n", .spice, deck);
    try same(".SUBCKT top a b s\nRp3 a b $SUB=s $[rppd] w=0.7u l=1.2u\n.ENDS\n", .spice, call, .spice, deck);
    try same(".SUBCKT top a b s\nRp3 a b 520 $SUB=s $[rppd] w=0.7u l=1.2u\n.ENDS\n", .spice, ".subckt top a b s\nX1 a b s rppd r=520 w=0.7u l=1.2u\n.ends\n", .spice, deck);
    try same(".SUBCKT top a b s\nC1 a b s cap w=1u\n.ENDS\n", .spice, ".subckt top a b s\nX1 a b s cap w=1u\n.ends\n", .spice, deck);
    var diag: nl.Diagnostic = .{};
    const plain: Deck = .{ .models = deck.models };
    try testing.expectError(error.UndefinedParam, read(".SUBCKT top a b s\nR1 a b s rppd w=1u\n.ENDS\n", .spice, plain, &diag));
    try testing.expectError(error.Unsupported, read(".SUBCKT top a b s\nR1 a b 5 $SUB=s $[rppd]\n.ENDS\n", .spice, plain, &diag));
}
