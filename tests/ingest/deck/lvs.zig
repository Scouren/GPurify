//! The deck language's `lvs` controls: what each lowers to and every
//! refusal. Ported from the `lvs_*` tests of crates/ingest/tests/deck_text.rs.

const std = @import("std");
const testing = std.testing;
const ingest = @import("ingest");
const deck = ingest.deck;
const fx = @import("fixture.zig");
const ok = fx.ok;
const gpa = testing.allocator;

const nfet = "device mos poly model \"nfet\" terminals [poly, diff, diff]\n";

// ---- private ----

/// The lvs body after the `nfet` device line, refused with `needle`.
fn lvsError(devices: []const u8, body: []const u8, needle: []const u8) !void {
    const text = try std.mem.concat(gpa, u8, &.{ devices, body });
    defer gpa.free(text);
    try fx.oneError(text, needle);
}

/// The lvs body after `devices`, refused as malformed with `needle`.
fn lvsMalformed(devices: []const u8, body: []const u8, needle: []const u8) !void {
    const text = try std.mem.concat(gpa, u8, &.{ devices, body });
    defer gpa.free(text);
    try fx.malformed(text, needle);
}

fn okWith(devices: []const u8, body: []const u8) !fx.Outcome {
    const text = try std.mem.concat(gpa, u8, &.{ devices, body });
    defer gpa.free(text);
    return ok(text);
}

test "lvs tolerances lower to SI on a declared model" {
    // Oracle: the language spec (docs/src/reference/deck/lvs-controls.md),
    // values converted by hand: 1 % is 0.01, 5 nm is 5e-9 m, 0.2 um² is
    // 2e-13 m², 2 kohm is 2000 ohm, 3 fF is 3e-15 F, a part left out is zero;
    // the parameter is lowercased. Each error class is refused.
    const devices = nfet ++ "device resistor met1 model \"rpoly\" terminals [met1, met1]\ndevice capacitor met2 model \"cmim\" terminals [met2, met1]\n";
    var o = try okWith(devices,
        \\lvs tolerance "nfet" W relative 1%
        \\lvs tolerance "nfet" l relative 0.5% absolute 5nm
        \\lvs tolerance "nfet" as absolute 0.2um2
        \\lvs tolerance "rpoly" r absolute 2kohm
        \\lvs tolerance "cmim" c relative 0.02 absolute 3fF
        \\lvs tolerance "nfet" m absolute 1
        \\
    );
    defer o.deinit();
    const want = [_]struct { []const u8, []const u8, f64, f64 }{
        .{ "nfet", "w", 0.01, 0.0 },
        .{ "nfet", "l", 0.005, 5e-9 },
        .{ "nfet", "as", 0.0, 2e-13 },
        .{ "rpoly", "r", 0.0, 2000.0 },
        .{ "cmim", "c", 0.02, 3e-15 },
        .{ "nfet", "m", 0.0, 1.0 },
    };
    const got = o.d().lvs.tolerance;
    try testing.expectEqual(want.len, got.len);
    for (want, got) |w, g| {
        try testing.expectEqual(o.id(w[0]), g.model);
        try testing.expectEqual(o.id(w[1]), g.param);
        try testing.expect(@abs(g.relative - w[2]) <= 1e-12 * @abs(w[2]));
        try testing.expect(@abs(g.absolute - w[3]) <= 1e-12 * @abs(w[3]));
    }
    const cases = [_][2][]const u8{
        .{ "lvs widen \"nfet\" w relative 1%\n", "unknown lvs control `widen`" },
        .{ "lvs tolerance \"nfet\" w by 1%\n", "unknown tolerance part `by`" },
        .{ "lvs tolerance \"nfet\" w relative 1% relative 2%\n", "`relative` is given twice" },
        .{ "lvs tolerance \"nfet\" w relative 1%\nlvs tolerance \"nfet\" W absolute 1nm\n", "`w` of \"nfet\" already has a tolerance" },
        .{ "lvs tolerance \"nfet\" w\n", "needs relative, absolute or both" },
        .{ "lvs tolerance \"nfet\" w relative 150%\n", "0% to 100%" },
        .{ "lvs tolerance \"nfet\" w absolute 1ohm\n", "a length" },
        .{ "lvs tolerance \"nfet\" w absolute -1nm\n", "zero or more" },
        .{ "lvs tolerance \"nfet\" vth0 absolute 1mV\n", "takes a relative tolerance only" },
        .{ "lvs tolerance nfet w relative 1%\n", "a model name in quotes" },
    };
    for (cases) |c| try lvsError(devices, c[0], c[1]);
    try lvsMalformed(devices, "lvs tolerance \"nfet_typo\" w relative 1%\n", "nfet_typo");
}

test "lvs ignored parameters lower and exclude a tolerance" {
    // Oracle: the language spec (docs/src/reference/deck/lvs-controls.md):
    // `lvs ignore_parameter` lowers to `(model, parameter)`, the parameter
    // lowercased; `m` is refused, and so are a repeat, a tolerance on an
    // ignored parameter, and a model no device declares.
    var o = try okWith(nfet, "lvs ignore_parameter \"nfet\" AS\nlvs ignore_parameter \"nfet\" pd\n");
    defer o.deinit();
    try testing.expectEqualSlices(deck.ModelParam, &.{
        .{ .model = o.id("nfet"), .param = o.id("as") },
        .{ .model = o.id("nfet"), .param = o.id("pd") },
    }, o.d().lvs.ignore_parameter);
    try lvsError(nfet, "lvs ignore_parameter \"nfet\" m\n", "cannot be ignored");
    try lvsError(nfet, "lvs ignore_parameter \"nfet\" w\nlvs ignore_parameter \"nfet\" W\n", "already ignored");
    try lvsMalformed(nfet, "lvs ignore_parameter \"nfet\" w\nlvs tolerance \"nfet\" w relative 1%\n", "");
    try lvsMalformed(nfet, "lvs ignore_parameter \"pfet\" w\n", "");
}

test "lvs asymmetric names a declared transistor" {
    // Oracle: the language spec (docs/src/reference/deck/lvs-controls.md):
    // `lvs asymmetric` lowers to the model; a model given twice, one that is no
    // `mos` device, and one no device declares are refused.
    const devices = "device mos poly model \"ldmos\" terminals [poly, diff, diff]\ndevice resistor met1 model \"rpoly\" terminals [met1, met1]\n";
    var o = try okWith(devices, "lvs asymmetric \"ldmos\"\n");
    defer o.deinit();
    try testing.expectEqualSlices(@import("geom").StrId, &.{o.id("ldmos")}, o.d().lvs.asymmetric);
    try lvsError(devices, "lvs asymmetric \"ldmos\"\nlvs asymmetric \"ldmos\"\n", "already asymmetric");
    try lvsMalformed(devices, "lvs asymmetric \"rpoly\"\n", "");
    try lvsMalformed(devices, "lvs asymmetric \"nfet\"\n", "");
}

test "lvs permute names pins by kind" {
    // Oracle: the language spec (docs/src/reference/deck/lvs-controls.md,
    // Netgen's pin names): a capacitor's `top` and `bottom` are 0 and 1, a
    // bipolar's `emitter` and `collector` 1 and 2, a transistor's `gate` and
    // `bulk` 0 and 3. A pin the kind lacks, a pin with itself, an asymmetric
    // transistor's source and drain, and an undeclared model are refused.
    const devices = nfet ++ "device mos met2 model \"ldmos\" terminals [poly, diff, diff]\ndevice bjt met3 model \"npn\" terminals [met1, met2, met3]\ndevice capacitor met2 model \"cmim\" terminals [met2, met1]\n";
    var o = try okWith(devices, "lvs permute \"cmim\" bottom top\nlvs permute \"npn\" emitter collector\nlvs permute \"nfet\" gate bulk\n");
    defer o.deinit();
    try testing.expectEqualSlices(deck.Permute, &.{
        .{ .model = o.id("cmim"), .a = 1, .b = 0 },
        .{ .model = o.id("npn"), .a = 1, .b = 2 },
        .{ .model = o.id("nfet"), .a = 0, .b = 3 },
    }, o.d().lvs.permute);
    const diode = deck.pinNames(.diode);
    try testing.expectEqualStrings("anode", diode[0]);
    try testing.expectEqualStrings("cathode", diode[1]);
    for ([_][]const u8{
        "lvs permute \"cmim\" top gate\n",
        "lvs permute \"cmim\" top top\n",
        "lvs asymmetric \"ldmos\"\nlvs permute \"ldmos\" drain source\n",
        "lvs permute \"pnp\" emitter collector\n",
    }) |body| try lvsMalformed(devices, body, "");
    try lvsError(devices, "lvs permute \"cmim\" top\n", "a pin name");
}

test "lvs ignore names any model once" {
    // Oracle: the language spec (docs/src/reference/deck/lvs-controls.md):
    // `lvs ignore` and `lvs ignore_shorted` lower to the model, which no device
    // statement need declare; a model given twice is refused.
    var o = try okWith(nfet, "lvs ignore \"nfet\"\nlvs ignore \"decap\"\n");
    defer o.deinit();
    try testing.expectEqualSlices(@import("geom").StrId, &.{ o.id("nfet"), o.id("decap") }, o.d().lvs.ignore);
    try lvsError(nfet, "lvs ignore \"decap\"\nlvs ignore \"decap\"\n", "already ignored");
    var s = try okWith(nfet, "lvs ignore_shorted \"nfet\"\n");
    defer s.deinit();
    try testing.expectEqualSlices(@import("geom").StrId, &.{s.id("nfet")}, s.d().lvs.ignore_shorted);
    try lvsError(nfet, "lvs ignore_shorted \"nfet\"\nlvs ignore_shorted \"nfet\"\n", "already ignored");
}

test "lvs blackbox and filter_unused lower as stated" {
    // Oracle: the language spec (docs/src/reference/deck/lvs-controls.md):
    // `lvs blackbox` keeps its globs in deck order, each once, refusing an
    // empty one, KLayout's class and escape characters, and one matching a
    // device model; `lvs filter_unused` keeps its options in deck order,
    // refusing an unknown letter, a repeat, none, a second statement, and `c`
    // with no `lvs supply`; `lvs supply` keeps its names across statements.
    var o = try okWith(nfet, "lvs blackbox \"SRAM_*\"\nlvs blackbox \"pad\"\nlvs filter_unused ag c u\nlvs supply \"VDD\" \"VSS\"\nlvs supply \"GND\"\n");
    defer o.deinit();
    try fx.expectStrings(&.{ "SRAM_*", "pad" }, o.d().lvs.blackbox);
    try testing.expectEqualSlices(deck.UnusedFilter, &.{ .ag, .c, .u }, o.d().lvs.filter_unused);
    const supply = o.d().lvs.supply;
    try testing.expectEqual(3, supply.len);
    for ([_][]const u8{ "VDD", "VSS", "GND" }, supply) |w, g| try testing.expectEqualStrings(w, o.strings.resolve(g));
    const cases = [_][2][]const u8{
        .{ "lvs blackbox \"\"\n", "matches no cell" },
        .{ "lvs blackbox \"a[bc]\"\n", "`*` and `?` only" },
        .{ "lvs blackbox \"pad\"\nlvs blackbox \"pad\"\n", "already a black box" },
        .{ "lvs filter_unused\n", "one or more" },
        .{ "lvs filter_unused ae x\n", "unknown filter option" },
        .{ "lvs filter_unused ae ae\n", "given twice" },
        .{ "lvs filter_unused ae\nlvs filter_unused u\n", "already stated" },
        .{ "lvs supply\n", "one net or more" },
        .{ "lvs supply \"VDD\" \"VDD\"\n", "already a supply" },
    };
    for (cases) |c| try lvsError(nfet, c[0], c[1]);
    try lvsMalformed(nfet, "lvs filter_unused c\n", "no lvs supply");
    try lvsMalformed(nfet, "lvs blackbox \"n*\"\n", "matches the device model \"nfet\"");
}

test "lvs blackbox sides and lvs swappable lower as stated" {
    // Oracle: the language spec (docs/src/reference/deck/lvs-controls.md,
    // Black boxes and swappable pins; report ids L29, L26): a pattern with
    // no side boxes both, `layout` and `reference` one each, any other word
    // is refused; `lvs swappable` keeps its cell and pins, a pin a word, a
    // number or a quoted name, refusing one pin, a pin twice in a row, and a
    // pin another row of the cell names.
    var o = try okWith(nfet, "lvs blackbox \"A\"\nlvs blackbox \"B\" layout\nlvs blackbox \"C\" reference\nlvs swappable \"BUF2\" a b\nlvs swappable \"BUF2\" c 3 \"x.y\"\nlvs swappable \"M\" 1 2\n");
    defer o.deinit();
    const c = &o.d().lvs;
    try fx.expectStrings(&.{ "A", "B", "C" }, c.blackbox);
    for ([_][2]bool{ .{ true, true }, .{ true, false }, .{ false, true } }, 0..) |want, row| {
        try testing.expectEqual(want[0], c.boxesOn(row, true));
        try testing.expectEqual(want[1], c.boxesOn(row, false));
    }
    try testing.expectEqual(3, c.swappable.len);
    const rows = [_]struct { []const u8, []const []const u8 }{ .{ "BUF2", &.{ "a", "b" } }, .{ "BUF2", &.{ "c", "3", "x.y" } }, .{ "M", &.{ "1", "2" } } };
    for (rows, c.swappable) |want, got| {
        try testing.expectEqualStrings(want[0], o.strings.resolve(got.cell));
        try testing.expectEqual(want[1].len, got.pins.len);
        for (want[1], got.pins) |w, g| try testing.expectEqualStrings(w, o.strings.resolve(g));
    }
    // A control built in code with no sides boxes both.
    const plain: deck.LvsControls = .{ .blackbox = &.{"X"} };
    try testing.expect(plain.boxesOn(0, true) and plain.boxesOn(0, false));
    const cases = [_][2][]const u8{
        .{ "lvs blackbox \"A\" sideways\n", "expected layout, reference or both" },
        .{ "lvs blackbox \"A\" layout\nlvs blackbox \"A\" reference\n", "already a black box" },
        .{ "lvs swappable \"M\" a\n", "two pins or more" },
        .{ "lvs swappable \"M\" a b a\n", "named twice" },
        .{ "lvs swappable \"M\" a b\nlvs swappable \"M\" c b\n", "already swappable" },
        .{ "lvs swappable M a b\n", "a cell name in quotes" },
    };
    for (cases) |k| try lvsError(nfet, k[0], k[1]);
    // Another cell's row may name the same pins.
    var other = try okWith(nfet, "lvs swappable \"M\" a b\nlvs swappable \"N\" a b\n");
    defer other.deinit();
    try testing.expectEqual(2, other.d().lvs.swappable.len);
}

test "lvs power, ground and abort_on_supply_error lower as stated" {
    // Oracle: the language spec (docs/src/reference/deck/lvs-controls.md,
    // catalog LVS-021): `lvs power` and `lvs ground` keep their names in deck
    // order across statements, each name once in the two lists together;
    // `lvs abort_on_supply_error` is a flag stated once; `filter_unused c`
    // reads power and ground names as supplies.
    var o = try okWith(nfet, "lvs power \"VDD\" \"VPWR\"\nlvs ground \"VSS\"\nlvs power \"AVDD\"\nlvs abort_on_supply_error\nlvs filter_unused c\n");
    defer o.deinit();
    const power = o.d().lvs.power;
    try testing.expectEqual(3, power.len);
    for ([_][]const u8{ "VDD", "VPWR", "AVDD" }, power) |w, g| try testing.expectEqualStrings(w, o.strings.resolve(g));
    try testing.expectEqual(1, o.d().lvs.ground.len);
    try testing.expectEqualStrings("VSS", o.strings.resolve(o.d().lvs.ground[0]));
    try testing.expect(o.d().lvs.abort_on_supply_error);
    var none = try okWith(nfet, "");
    defer none.deinit();
    try testing.expect(!none.d().lvs.abort_on_supply_error and none.d().lvs.power.len == 0);
    const cases = [_][2][]const u8{
        .{ "lvs power\n", "power names one net or more" },
        .{ "lvs ground\n", "ground names one net or more" },
        .{ "lvs power \"VDD\" \"VDD\"\n", "already a power or ground name" },
        .{ "lvs power \"VDD\"\nlvs ground \"VDD\"\n", "already a power or ground name" },
        .{ "lvs abort_on_supply_error\nlvs abort_on_supply_error\n", "already aborts" },
    };
    for (cases) |c| try lvsError(nfet, c[0], c[1]);
}

test "lvs virtual_connect lowers as stated" {
    // Oracle: the language spec (docs/src/reference/deck/lvs-controls.md,
    // catalog LVS-002): `lvs virtual_connect colon` and `report` are flags,
    // each stated once; `report` needs `colon`; no other option; the colon
    // names are the load's, empty in the deck.
    var o = try okWith(nfet, "lvs virtual_connect colon\nlvs virtual_connect report\n");
    defer o.deinit();
    try testing.expect(o.d().lvs.virtual_colon and o.d().lvs.virtual_report);
    try testing.expectEqual(0, o.d().lvs.colon_names.len);
    var none = try okWith(nfet, "");
    defer none.deinit();
    try testing.expect(!none.d().lvs.virtual_colon and !none.d().lvs.virtual_report);
    const cases = [_][2][]const u8{
        .{ "lvs virtual_connect colon\nlvs virtual_connect colon\n", "already virtual connects" },
        .{ "lvs virtual_connect colon\nlvs virtual_connect report\nlvs virtual_connect report\n", "already reported" },
        .{ "lvs virtual_connect name\n", "expected colon or report" },
    };
    for (cases) |c| try lvsError(nfet, c[0], c[1]);
    try lvsMalformed(nfet, "lvs virtual_connect report\n", "no lvs virtual_connect colon");
}

test "lvs port_text lowers as stated" {
    // Oracle: the language spec (docs/src/reference/deck/lvs-controls.md,
    // catalog LVS-022): `lvs port_text` names one text layer or more, each
    // once, each read by a `connect label` row; its names are the load's,
    // empty in the deck.
    const labels = "layer pin1 = gds(68, 16)\nlayer lab1 = gds(68, 5)\nconnect conductors [met1]\nconnect label pin1 names met1\nconnect label lab1 names met1\n";
    var o = try okWith(labels, "lvs port_text pin1\n");
    defer o.deinit();
    try testing.expectEqual(1, o.d().lvs.port_text.len);
    try testing.expectEqualStrings("pin1", o.strings.resolve(o.d().lvs.port_text[0]));
    try testing.expectEqual(0, o.d().lvs.port_names.len);
    const cases = [_][2][]const u8{
        .{ "lvs port_text\n", "one text layer or more" },
        .{ "lvs port_text pin1 pin1\n", "already a port text layer" },
        .{ "lvs port_text nowhere\n", "unknown layer `nowhere`" },
    };
    for (cases) |c| try lvsError(labels, c[0], c[1]);
    try lvsMalformed(labels, "lvs port_text met1\n", "no `connect label` row reads its text");
}

test "lvs port polygons and port switches lower as stated" {
    // Oracle: the language spec (docs/src/reference/deck/lvs-controls.md,
    // catalog LVS-022): `lvs port_polygon` names one layer or more, each
    // once, and needs a port text layer; `ignore_ports` and
    // `globals_are_ports` are flags stated once, off when unstated;
    // `ignore_ports` refuses any statement that names ports; the per-cell
    // switch `ignore_trivial_named_ports` is refused by name.
    const labels = "layer pin1 = gds(68, 16)\nlayer box1 = gds(68, 17)\nconnect conductors [met1]\nconnect label pin1 names met1\n";
    var o = try okWith(labels, "lvs port_text pin1\nlvs port_polygon box1\n");
    defer o.deinit();
    try testing.expectEqual(1, o.d().lvs.port_polygon.len);
    try testing.expectEqualStrings("box1", o.strings.resolve(o.d().lvs.port_polygon[0]));
    try testing.expect(!o.d().lvs.ignore_ports and !o.d().lvs.globals_are_ports);
    var f = try okWith(labels, "lvs ignore_ports\n");
    defer f.deinit();
    try testing.expect(f.d().lvs.ignore_ports);
    var g = try okWith(labels, "lvs globals_are_ports\n");
    defer g.deinit();
    try testing.expect(g.d().lvs.globals_are_ports);
    const cases = [_][2][]const u8{
        .{ "lvs port_polygon\n", "one polygon layer or more" },
        .{ "lvs port_polygon box1 box1\n", "already a port polygon layer" },
        .{ "lvs port_polygon nowhere\n", "unknown layer `nowhere`" },
        .{ "lvs ignore_ports\nlvs ignore_ports\n", "already ignored" },
        .{ "lvs globals_are_ports\nlvs globals_are_ports\n", "already ports" },
        .{ "lvs ignore_trivial_named_ports\n", "only `lvs hierarchical` compares the ports of subcells" },
    };
    for (cases) |c| try lvsError(labels, c[0], c[1]);
    try lvsMalformed(labels, "lvs port_polygon box1\n", "no lvs port_text names a port text layer");
    try lvsMalformed(labels, "lvs ignore_ports\nlvs ports_by_name\n", "lvs ports_by_name names ports");
    try lvsMalformed(labels, "lvs ignore_ports\nlvs port_text pin1\n", "lvs port_text names ports");
    try lvsMalformed(labels, "lvs ignore_ports\nlvs globals_are_ports\n", "lvs globals_are_ports names ports");
}

test "lvs open_names lowers as stated" {
    // Oracle: the language spec (docs/src/reference/deck/lvs-controls.md,
    // catalog LVS-001): `keep_all` (the default) or `keep_one`, once.
    var o = try okWith(nfet, "lvs open_names keep_one\n");
    defer o.deinit();
    try testing.expectEqual(.keep_one, o.d().lvs.open_names);
    var none = try okWith(nfet, "");
    defer none.deinit();
    try testing.expectEqual(.keep_all, none.d().lvs.open_names);
    try lvsError(nfet, "lvs open_names keep_one\nlvs open_names keep_all\n", "open_names is already stated");
    try lvsError(nfet, "lvs open_names merge\n", "unknown open_names `merge`");
}

test "lvs soft_check and abort_on_soft_check lower as stated" {
    // Oracle: the language spec (docs/src/reference/deck/lvs-controls.md,
    // catalog LVS-003): `soft_check` is `lower` (the default) or `upper`,
    // once; `abort_on_soft_check` a flag, once, off when unstated.
    var o = try okWith(nfet, "lvs soft_check upper\nlvs abort_on_soft_check\n");
    defer o.deinit();
    try testing.expectEqual(.upper, o.d().lvs.soft_check);
    try testing.expect(o.d().lvs.abort_on_soft_check);
    var none = try okWith(nfet, "");
    defer none.deinit();
    try testing.expectEqual(.lower, none.d().lvs.soft_check);
    try testing.expect(!none.d().lvs.abort_on_soft_check);
    try lvsError(nfet, "lvs soft_check upper\nlvs soft_check lower\n", "soft_check is already stated");
    try lvsError(nfet, "lvs soft_check contact\n", "unknown soft_check `contact`");
    try lvsError(nfet, "lvs abort_on_soft_check\nlvs abort_on_soft_check\n", "already aborts on a soft conflict");
}

test "lvs must_join_all_ports lowers as stated" {
    // Oracle: the language spec (docs/src/reference/deck/lvs-controls.md,
    // catalog LVS-002): a flag, stated once, off when unstated.
    var o = try okWith(nfet, "lvs must_join_all_ports\n");
    defer o.deinit();
    try testing.expect(o.d().lvs.must_join_all_ports);
    var none = try okWith(nfet, "");
    defer none.deinit();
    try testing.expect(!none.d().lvs.must_join_all_ports);
    try lvsError(nfet, "lvs must_join_all_ports\nlvs must_join_all_ports\n", "already checked");
}

test "lvs thresholds and same_nets lower as stated" {
    // Oracle: the language spec (docs/src/reference/deck/lvs-controls.md):
    // `lvs max_res` in ohms (2 kohm is 2000) and `lvs min_caps` in aF (1.5 fF
    // is 1500), each once and positive, each interning the value name LVS
    // computes it under; `lvs same_nets` keeps its names in order; `lvs count`
    // its whole-number bounds; `lvs recognize_gates` a flag once; `lvs lde` its
    // layers and lengths (10 um is 10 000 dbu), needing `od` and `max`.
    var o = try okWith(nfet, "lvs max_res 2kohm\nlvs min_caps 1.5fF\nlvs same_nets \"A\" \"a\"\nlvs same_nets \"B\" \"b\"\n");
    defer o.deinit();
    try testing.expectEqual(2000.0, o.d().lvs.max_res.?);
    try testing.expectEqual(1500.0, o.d().lvs.min_caps.?);
    try testing.expect(o.strings.get("r") != null and o.strings.get("c") != null);
    try testing.expectEqualSlices(deck.SameNets, &.{ .{ .layout = o.id("A"), .reference = o.id("a") }, .{ .layout = o.id("B"), .reference = o.id("b") } }, o.d().lvs.same_nets);
    try lvsError(nfet, "lvs max_res 1kohm\nlvs max_res 2kohm\n", "already stated");
    try lvsError(nfet, "lvs min_caps 0aF\n", "must be positive");
    var l = try okWith(nfet, "lvs lde \"nfet\" max 10um od diff well met3 scref 950nm\n");
    defer l.deinit();
    const row = l.d().lvs.lde[0];
    try testing.expectEqual(l.id("nfet"), row.model);
    try testing.expectEqual(l.id("diff"), row.od);
    try testing.expectEqual(10_000, row.max);
    try testing.expectEqual(l.id("met3"), row.well.?.layer);
    try testing.expectEqual(950, row.well.?.scref);
    const lde_cases = [_][2][]const u8{
        .{ "lvs lde \"nfet\" od diff\n", "needs od and max" },
        .{ "lvs lde \"nfet\" od diff max 1um well met3\n", "go together" },
        .{ "lvs lde \"nfet\" od diff max 0um\n", "must be positive" },
        .{ "lvs lde \"nfet\" od diff max 1um od diff\n", "given twice" },
    };
    for (lde_cases) |c| try lvsError(nfet, c[0], c[1]);
    var g = try okWith(nfet, "lvs recognize_gates\n");
    defer g.deinit();
    try testing.expect(g.d().lvs.recognize_gates);
    try lvsError(nfet, "lvs recognize_gates\nlvs recognize_gates\n", "already recognised");
    var c = try okWith(nfet, "lvs count \"nfet\" >= 2 <= 4000\n");
    defer c.deinit();
    try testing.expectEqualSlices(deck.LvsCount, &.{.{ .model = c.id("nfet"), .min = 2, .max = 4000 }}, c.d().lvs.count);
    try lvsError(nfet, "lvs count \"nfet\" <= 1 >= 2\n", "admits no value");
    try lvsError(nfet, "lvs count \"nfet\"\n", "needs >=, <= or both");
    try lvsError(nfet, "lvs count \"nfet\" <= 1.5\n", "whole number");
    try lvsError(nfet, "lvs count \"nfet\" <= 1\nlvs count \"nfet\" >= 1\n", "already has a count");
    try lvsError(nfet, "lvs max_res 1fF\n", "resistance");
    try lvsError(nfet, "lvs same_nets \"A\" \"a\"\nlvs same_nets \"A\" \"b\"\n", "one same_nets statement");
}

test "lvs ports_by_name is a flag" {
    // Oracle: the language spec (docs/src/reference/deck/lvs-controls.md):
    // `lvs ports_by_name` sets the flag, off without it, refused twice;
    // `lvs topology` is strict unless it says relaxed, takes one of the two
    // words, once; `lvs connect_implicit` keeps its pattern and
    // `lvs connect_explicit` its labels, two or more.
    inline for (.{ .{ "", false, false }, .{ "lvs ports_by_name\n", true, false }, .{ "lvs topology relaxed\n", false, true }, .{ "lvs topology strict\n", false, false } }) |c| {
        var o = try ok(c[0]);
        defer o.deinit();
        try testing.expectEqual(c[1], o.d().lvs.ports_by_name);
        try testing.expectEqual(c[2], o.d().lvs.relaxed);
    }
    try fx.oneError("lvs topology loose\n", "unknown topology `loose`");
    var o = try ok("lvs connect_implicit \"VDD*\"\nlvs connect_explicit \"VSS\" \"GND\"\n");
    defer o.deinit();
    try fx.expectStrings(&.{"VDD*"}, o.d().lvs.connect_implicit);
    try testing.expectEqual(1, o.d().lvs.connect_explicit.len);
    try testing.expectEqualSlices(@import("geom").StrId, &.{ o.id("VSS"), o.id("GND") }, o.d().lvs.connect_explicit[0]);
    try fx.oneError("lvs connect_explicit \"VSS\"\n", "joins two labels or more");
    try fx.oneError("lvs connect_implicit VDD\n", "a label pattern in quotes");
    try fx.oneError("lvs topology strict\nlvs topology relaxed\n", "the topology is already stated");
    try fx.oneError("lvs ports_by_name\nlvs ports_by_name\n", "already compared by name");
}

test "lvs ranges lower to layout units" {
    // Oracle: the language spec (docs/src/reference/deck/lvs-controls.md),
    // converted by hand on the 5 nm deck grid and 1 nm layout grid: 420 nm and
    // 100 um as lengths, 0.2 um² as 200 000 square units, an `nf` as a count.
    // Each misuse is refused.
    var o = try okWith(nfet, "lvs range \"nfet\" W >= 420nm <= 100um\nlvs range \"nfet\" as >= 0.2um2\nlvs range \"nfet\" nf <= 4\n");
    defer o.deinit();
    try testing.expectEqualSlices(deck.LvsRange, &.{
        .{ .model = o.id("nfet"), .param = o.id("w"), .min = .{ .length = 420 }, .max = .{ .length = 100_000 } },
        .{ .model = o.id("nfet"), .param = o.id("as"), .min = .{ .area = 200_000 }, .max = null },
        .{ .model = o.id("nfet"), .param = o.id("nf"), .min = null, .max = .{ .count = 4 } },
    }, o.d().lvs.range);
    const cases = [_][2][]const u8{
        .{ "lvs range \"nfet\" r >= 1ohm\n", "not measured on a device" },
        .{ "lvs range \"nfet\" w >= 422nm\n", "not a multiple of the grid" },
        .{ "lvs range \"nfet\" w >= 420nm >= 500nm\n", "already given" },
        .{ "lvs range \"nfet\" w >= 1um <= 500nm\n", "admits no value" },
        .{ "lvs range \"nfet\" w\n", "needs >=, <= or both" },
        .{ "lvs range \"nfet\" w > 1um\n", "expected >= or <=" },
        .{ "lvs range \"nfet\" w >= 1um\nlvs range \"nfet\" w <= 2um\n", "already has a range" },
    };
    for (cases) |c| try lvsError(nfet, c[0], c[1]);
    try fx.malformed("lvs range \"pfet\" w >= 1um\n", "");
}

test "an lvs default tolerance is one fraction" {
    // Oracle: hand-derived: 2% is 0.02, and each misuse's message.
    var o = try ok("lvs tolerance default relative 2%\n");
    defer o.deinit();
    try testing.expectEqual(0.02, o.d().lvs.default_tolerance.?);
    var none = try ok("");
    defer none.deinit();
    try testing.expectEqual(null, none.d().lvs.default_tolerance);
    try fx.oneError("lvs tolerance default relative 2%\nlvs tolerance default relative 1%\n", "the default tolerance is already stated");
    try fx.oneError("lvs tolerance default relative 150%\n", "a fraction: 0 to 1");
    try fx.oneError("lvs tolerance default absolute 5nm\n", "expected `relative`");
}

test "lvs netlist conventions and ignored pins lower as stated, and print back" {
    // Oracle: the language spec (docs/src/reference/deck/lvs-controls.md,
    // Netlist conventions, Ignored pins): multiplier names lowercased in
    // order, 0.5 um is 500 nm, a transistor's `bulk` is position 3 and a
    // bipolar's `substrate` 3; each refusal the page names is refused. The
    // printed source parses back to itself (law: round trip).
    const devices = nfet ++ "device bjt met3 model \"npn\" terminals [met1, met2, met3]\ndevice resistor met1 model \"rpoly\" terminals [met1, met1]\ndevice capacitor met2 model \"cmim\" terminals [met2, met1]\n";
    const body =
        \\lvs multiplier_name "MULT"
        \\lvs multiplier_name "mf"
        \\lvs reverse_wl
        \\lvs implied_mos_area 0.5um
        \\lvs ignore_pin "nfet" bulk
        \\lvs ignore_pin "npn" substrate
        \\netlist_positional_wl
        \\
    ;
    var o = try okWith(devices, body);
    defer o.deinit();
    const lvs = o.d().lvs;
    try testing.expectEqualSlices(@import("geom").StrId, &.{ o.id("mult"), o.id("mf") }, lvs.multiplier_name);
    try testing.expect(lvs.reverse_wl);
    try testing.expect(o.d().devices.netlist_positional_wl);
    try testing.expectEqual(@as(?f64, 500.0), lvs.implied_diffusion_nm);
    try testing.expectEqualSlices(deck.IgnoredPin, &.{
        .{ .model = o.id("nfet"), .position = 3 },
        .{ .model = o.id("npn"), .position = 3 },
    }, lvs.ignore_pin);
    for ([_]struct { []const u8, []const u8 }{
        .{ "lvs multiplier_name \"m\"\n", "the multiplier already" },
        .{ "lvs multiplier_name \"mult\"\nlvs multiplier_name \"MULT\"\n", "already a multiplier name" },
        .{ "lvs multiplier_name mult\n", "a parameter name in quotes" },
        .{ "lvs reverse_wl\nlvs reverse_wl\n", "already reversed" },
        .{ "lvs implied_mos_area 0nm\n", "must be positive" },
        .{ "lvs implied_mos_area 1ohm\n", "a length" },
        .{ "lvs implied_mos_area 1um\nlvs implied_mos_area 2um\n", "already stated" },
        .{ "lvs ignore_pin \"nfet\" bulk\nlvs ignore_pin \"nfet\" bulk\n", "already ignored" },
        .{ "netlist_positional_wl\nnetlist_positional_wl\n", "already stated" },
    }) |c| try lvsError(devices, c[0], c[1]);
    for ([_][]const u8{
        "lvs ignore_pin \"nfet\" drain\n",
        "lvs ignore_pin \"rpoly\" end_a\n",
        "lvs ignore_pin \"nfet\" body\n",
        "lvs ignore_pin \"pfet\" bulk\n",
        "lvs permute \"cmim\" top bottom\nlvs ignore_pin \"cmim\" top\n",
    }) |b| try lvsMalformed(devices, b, "");

    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var diag: deck.Diag = .{};
    const text = try std.mem.concat(a, u8, &.{ fx.head, devices, body });
    const src = try deck.parseSource(a, gpa, text, try .init(1000), &diag);
    var why: []const u8 = "";
    const printed = try deck.print(a, &src, try .init(1000), &why);
    for ([_][]const u8{ "lvs multiplier_name \"mult\"", "lvs reverse_wl", "lvs implied_mos_area 5e2nm", "lvs ignore_pin \"npn\" substrate", "netlist_positional_wl" }) |line| {
        try testing.expect(std.mem.indexOf(u8, printed, line) != null);
    }
    const again = try deck.parseSource(a, gpa, printed, try .init(1000), &diag);
    try testing.expect(@import("../deep.zig").same(src, again));
}

test "lvs hierarchical and same_cells lower as stated, and print back" {
    // Oracle: the language spec (docs/src/reference/deck/lvs-controls.md,
    // Hierarchical comparison): the switch defaults off, each pair keeps
    // its names in deck order, a cell named twice and a repeated switch
    // are refused. The printed source parses back to itself (law: round
    // trip).
    var plain = try okWith(nfet, "");
    defer plain.deinit();
    try testing.expect(!plain.d().lvs.hierarchical);
    const body =
        \\lvs hierarchical
        \\lvs same_cells "inv_x1" "INV"
        \\lvs same_cells "nand2" "NAND2_X1"
        \\
    ;
    var o = try okWith(nfet, body);
    defer o.deinit();
    const lvs = o.d().lvs;
    try testing.expect(lvs.hierarchical);
    try testing.expectEqual(2, lvs.same_cells.len);
    try testing.expectEqualStrings("inv_x1", lvs.same_cells[0].layout);
    try testing.expectEqualStrings("INV", lvs.same_cells[0].reference);
    try testing.expectEqualStrings("NAND2_X1", lvs.same_cells[1].reference);
    for ([_]struct { []const u8, []const u8 }{
        .{ "lvs hierarchical\nlvs hierarchical\n", "already hierarchical" },
        .{ "lvs same_cells \"a\" \"B\"\nlvs same_cells \"a\" \"C\"\n", "one same_cells statement" },
        .{ "lvs same_cells \"a\" \"B\"\nlvs same_cells \"c\" \"B\"\n", "one same_cells statement" },
        .{ "lvs same_cells a \"B\"\n", "a layout cell name in quotes" },
    }) |c| try lvsError(nfet, c[0], c[1]);

    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var diag: deck.Diag = .{};
    const text = try std.mem.concat(a, u8, &.{ fx.head, nfet, body });
    const src = try deck.parseSource(a, gpa, text, try .init(1000), &diag);
    var why: []const u8 = "";
    const printed = try deck.print(a, &src, try .init(1000), &why);
    for ([_][]const u8{ "lvs hierarchical\n", "lvs same_cells \"inv_x1\" \"INV\"\n", "lvs same_cells \"nand2\" \"NAND2_X1\"\n" }) |line| {
        try testing.expect(std.mem.indexOf(u8, printed, line) != null);
    }
    const again = try deck.parseSource(a, gpa, printed, try .init(1000), &diag);
    try testing.expect(@import("../deep.zig").same(src, again));
}

test "lvs hierarchy switches lower to their defaults or as stated, and print back" {
    // Oracle: the language spec (docs/src/reference/deck/lvs-controls.md,
    // Hierarchical comparison): flatten_small defaults to 0 and
    // expand_unbalanced to on, the patterns to none; each switch is stated
    // once, each pattern once, and a pattern takes `*` and `?` only. The
    // printed source parses back to itself (law: round trip).
    var plain = try okWith(nfet, "");
    defer plain.deinit();
    try testing.expectEqual(0, plain.d().lvs.flatten_small);
    try testing.expect(plain.d().lvs.expand_unbalanced);
    try testing.expectEqual(0, plain.d().lvs.flatten_inside.len);
    try testing.expectEqual(0, plain.d().lvs.preserve_cells.len);
    const body =
        \\lvs hierarchical
        \\lvs flatten_small 4
        \\lvs expand_unbalanced off
        \\lvs flatten_inside "pad_*"
        \\lvs flatten_inside "io?"
        \\lvs preserve_cells "pcell_*"
        \\
    ;
    var o = try okWith(nfet, body);
    defer o.deinit();
    const lvs = o.d().lvs;
    try testing.expectEqual(4, lvs.flatten_small);
    try testing.expect(!lvs.expand_unbalanced);
    try testing.expectEqual(2, lvs.flatten_inside.len);
    try testing.expectEqualStrings("pad_*", lvs.flatten_inside[0]);
    try testing.expectEqualStrings("io?", lvs.flatten_inside[1]);
    try testing.expectEqual(1, lvs.preserve_cells.len);
    try testing.expectEqualStrings("pcell_*", lvs.preserve_cells[0]);
    var on = try okWith(nfet, "lvs expand_unbalanced on\n");
    defer on.deinit();
    try testing.expect(on.d().lvs.expand_unbalanced);
    for ([_]struct { []const u8, []const u8 }{
        .{ "lvs flatten_small 2\nlvs flatten_small 3\n", "flatten_small is already stated" },
        .{ "lvs expand_unbalanced on\nlvs expand_unbalanced off\n", "expand_unbalanced is already stated" },
        .{ "lvs expand_unbalanced maybe\n", "expand_unbalanced is on or off, not `maybe`" },
        .{ "lvs flatten_inside \"a*\"\nlvs flatten_inside \"a*\"\n", "\"a*\" is already flattened inside" },
        .{ "lvs preserve_cells \"p\"\nlvs preserve_cells \"p\"\n", "\"p\" is already preserved" },
        .{ "lvs preserve_cells \"\"\n", "an empty pattern matches no cell" },
        .{ "lvs flatten_inside \"a[bc]\"\n", "takes `*` and `?` only" },
        .{ "lvs flatten_inside pad\n", "a cell-name pattern in quotes" },
    }) |c| try lvsError(nfet, c[0], c[1]);

    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var diag: deck.Diag = .{};
    const text = try std.mem.concat(a, u8, &.{ fx.head, nfet, body });
    const src = try deck.parseSource(a, gpa, text, try .init(1000), &diag);
    var why: []const u8 = "";
    const printed = try deck.print(a, &src, try .init(1000), &why);
    for ([_][]const u8{ "lvs flatten_small 4\n", "lvs expand_unbalanced off\n", "lvs flatten_inside \"pad_*\"\n", "lvs flatten_inside \"io?\"\n", "lvs preserve_cells \"pcell_*\"\n" }) |line| {
        try testing.expect(std.mem.indexOf(u8, printed, line) != null);
    }
    const again = try deck.parseSource(a, gpa, printed, try .init(1000), &diag);
    try testing.expect(@import("../deep.zig").same(src, again));
}
