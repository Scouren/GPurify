//! Pin antenna data through the whole run (ERC-A14): a LEF macro pin's
//! per-oxide gate areas (`ANTENNAMODEL OXIDE1` to `OXIDE4`) counted by the
//! row of that oxide, a DEF `PINS` entry's top-down `ANTENNAPIN*` values
//! counted beside the pin's shape, and a pin's partial area on a layer it
//! states a CAR for counted once. Each expected ratio is worked by hand
//! from LEF/DEF 5.8 (pp. 140-142, DEF PINS, Appendix C) in its test.

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const gpurify = @import("gpurify");
const gpa = testing.allocator;
const io = testing.io;

/// The 10 µm × 1 µm met1 wire of net `n`, from (1000, 1000) to (11000,
/// 2000) nm: 10 µm², covering every pin placed at (1000, 1000).
const wire = "+ RECT met1 ( 1000 1000 ) ( 11000 2000 ) ;\n";

/// One component `u1 INV` at (1000, 1000), its pin on net `n` under the wire.
const one_inv = defText("COMPONENTS 1 ;\n- u1 INV + PLACED ( 1000 1000 ) N ;\nEND COMPONENTS\nSPECIALNETS 1 ;\n- n ( u1 A )\n" ++ wire ++ "END SPECIALNETS\n");

/// What an ERC run found: each finding's rule and ratio, and the stage.
const Found = struct {
    erc: gpurify.StageStatus,
    rule: []const []const u8,
    ratio: []const f64,

    fn of(arena: Allocator, def: []const u8, lef: []const u8, deck: []const u8) !Found {
        var tmp = testing.tmpDir(.{});
        defer tmp.cleanup();
        try tmp.dir.writeFile(io, .{ .sub_path = "top.def", .data = def });
        try tmp.dir.writeFile(io, .{ .sub_path = "top.deck", .data = deck });
        try tmp.dir.writeFile(io, .{ .sub_path = "tech.lef", .data = lef });
        var diag: gpurify.RunDiagnostic = .{};
        const inputs: gpurify.Inputs = .{ .layout = "top.def", .deck = "top.deck", .lef = &.{"tech.lef"} };
        const r = try gpurify.run(gpa, arena, io, tmp.dir, inputs, .{ .checks = .{ .erc = true } }, &.{}, &diag);
        var rules: std.ArrayList([]const u8) = .empty;
        var ratios: std.ArrayList(f64) = .empty;
        for (0..r.outputs.violations.len()) |k| {
            const v = r.outputs.violations.get(@intCast(k));
            try rules.append(arena, r.loaded.strings.resolve(v.rule));
            try ratios.append(arena, v.measured.float());
        }
        const erc: gpurify.StageStatus = switch (r.summary.erc) {
            .refused => |why| .{ .refused = try arena.dupe(u8, why) },
            else => r.summary.erc,
        };
        return .{ .erc = erc, .rule = rules.items, .ratio = ratios.items };
    }

    /// The one finding of `rule`, its ratio within rounding of `want`.
    fn expect(f: Found, rule: []const u8, want: f64) !void {
        var hit: ?f64 = null;
        for (f.rule, f.ratio) |r, v| if (std.mem.eql(u8, r, rule)) {
            try testing.expect(hit == null);
            hit = v;
        };
        const got = hit orelse {
            std.debug.print("no finding of {s}\n", .{rule});
            return error.TestFindingMissing;
        };
        if (@abs(got - want) > 1e-9 * want) {
            std.debug.print("{s}: {d}, want {d}\n", .{ rule, got, want });
            return error.TestRatioWrong;
        }
    }

    fn count(f: Found, rule: []const u8) usize {
        var n: usize = 0;
        for (f.rule) |r| n += @intFromBool(std.mem.eql(u8, r, rule));
        return n;
    }
};

// ---- private ----

/// Two metals and a cut; macro `INV` (pin `A`, a 0.2 µm square of met1 at
/// its origin) with `pin_text` in its `PIN`, and macro `BUF` whose pin `B`
/// states 1.0 µm² of OXIDE1 gate and nothing else.
fn lefText(comptime pin_text: []const u8) []const u8 {
    return
    \\VERSION 5.8 ;
    \\UNITS DATABASE MICRONS 1000 ; END UNITS
    \\LAYER met1 TYPE ROUTING ; WIDTH 0.2 ; END met1
    \\LAYER via1 TYPE CUT ; END via1
    \\LAYER met2 TYPE ROUTING ; WIDTH 0.2 ; END met2
    \\MACRO INV
    \\  CLASS CORE ; ORIGIN 0 0 ; SIZE 1 BY 1 ;
    \\  PIN A
    \\    DIRECTION INPUT ;
    \\
    ++ pin_text ++
        \\    PORT
        \\      LAYER met1 ;
        \\        RECT 0 0 0.2 0.2 ;
        \\    END
        \\  END A
        \\END INV
        \\MACRO BUF
        \\  CLASS CORE ; ORIGIN 0 0 ; SIZE 1 BY 1 ;
        \\  PIN B
        \\    DIRECTION INPUT ;
        \\    ANTENNAGATEAREA 1.0 LAYER met1 ;
        \\    PORT
        \\      LAYER met1 ;
        \\        RECT 0 0 0.2 0.2 ;
        \\    END
        \\  END B
        \\END BUF
        \\END LIBRARY
        \\
    ;
}

/// The LEF's layers and stack, then `rules`.
fn deckText(comptime rules: []const u8) []const u8 {
    return
    \\grid 1nm
    \\layer met1 = gds(1, 0)
    \\layer via1 = gds(2, 0)
    \\layer met2 = gds(3, 0)
    \\layer gate = gds(6, 0)
    \\layer dio = gds(7, 0)
    \\connect conductors [met1, met2]
    \\connect touch_within_layer
    \\connect via via1 [met1, met2]
    \\connect label met1 names met1
    \\connect label met2 names met2
    \\
    ++ rules;
}

/// A plain single-layer row over met1 flagging every ratio above a
/// millionth, with `extra` parameters.
fn par(comptime id: []const u8, comptime extra: []const u8) []const u8 {
    return "rule " ++ id ++ " antenna(gate, met1; max_ratio: 1e-6, sidewall: none, diode: none, diode_area: none, diode_min: none" ++ extra ++ ")\n";
}

/// A DEF of `body` on a 20 × 5 µm die.
fn defText(comptime body: []const u8) []const u8 {
    return "VERSION 5.8 ;\nDESIGN top ;\nUNITS DISTANCE MICRONS 1000 ;\nDIEAREA ( 0 0 ) ( 20000 5000 ) ;\n" ++ body ++ "END DESIGN\n";
}

test "a row counts a macro pin's gate area of its own oxide model only" {
    // Oracle: LEF 5.8 p. 141 (the ANTENNAGATEAREA after `ANTENNAMODEL
    // OXIDE2` is the OXIDE2 gate; with no model, OXIDE1), hand-derived: the
    // met1 PAR is (10 µm² wire + 1 µm² partial) over the row's gate area,
    // 11 / 0.5 = 22 for OXIDE1 (the row left without `oxide`), 11 / 0.25 =
    // 44 for OXIDE2; no OXIDE3 gate, so that row examines nothing.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const lef = lefText(
        \\    ANTENNAGATEAREA 0.5 LAYER met1 ;
        \\    ANTENNAPARTIALMETALAREA 1.0 LAYER met1 ;
        \\    ANTENNAMODEL OXIDE2 ;
        \\    ANTENNAGATEAREA 0.25 LAYER met1 ;
        \\
    );
    const deck = deckText(par("ox1", "") ++ par("ox2", ", oxide: oxide2") ++ par("ox3", ", oxide: oxide3"));
    const f = try Found.of(arena_state.allocator(), one_inv, lef, deck);
    try testing.expect(f.erc == .ran);
    try f.expect("ox1", 22.0);
    try f.expect("ox2", 44.0);
    try testing.expectEqual(0, f.count("ox3"));
    try testing.expectEqual(2, f.rule.len);
}

test "a def pin's top-down values count beside its shape" {
    // Oracle: DEF 5.8 PINS (ANTENNAPINGATEAREA, ANTENNAPINPARTIALMETALAREA,
    // ANTENNAPINDIFFAREA, ANTENNAMODEL: what lies beyond the pin, stated on
    // it) with LEF 5.8 Appendix C's PAR, hand-derived: the pin's 0.2 µm
    // square lies inside the 10 µm² wire, so met1 collects 10 + 1 = 11 µm²
    // over 0.5 µm² of gate, 22; 44 over the OXIDE2 gate of 0.25 µm²; with
    // a diode credit of 2 per µm² of the pin's 1 µm² of diffusion, 22 - 2 =
    // 20 (SKY130 EGAR's form).
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const def = defText(
        \\PINS 1 ;
        \\- p + NET n + DIRECTION INPUT + ANTENNAPINGATEAREA 0.5 LAYER met1
        \\  + ANTENNAPINPARTIALMETALAREA 1 LAYER met1 + ANTENNAPINDIFFAREA 1 LAYER met1
        \\  + ANTENNAMODEL OXIDE2 + ANTENNAPINGATEAREA 0.25 LAYER met1
        \\  + LAYER met1 ( 0 0 ) ( 200 200 ) + PLACED ( 1000 1000 ) N ;
        \\END PINS
        \\SPECIALNETS 1 ;
        \\- n ( PIN p )
        \\
    ++ wire ++ "END SPECIALNETS\n");
    const electrical = "rule egar antenna_electrical(gate, met1; max_ratio: 1e-6, sidewall: none, cut_factor: 1, diode: dio, diode_credit: 2, diode_bonus: 0, area_minus_diode: 0, gate_plus_diode: 0, diode_reduce: none, diode_max_ratio: none, exempt: none)\n";
    const deck = deckText(par("ox1", "") ++ par("ox2", ", oxide: oxide2") ++ electrical);
    const f = try Found.of(arena_state.allocator(), def, lefText(""), deck);
    try testing.expect(f.erc == .ran);
    try f.expect("ox1", 22.0);
    try f.expect("ox2", 44.0);
    try f.expect("egar", 20.0);
    try testing.expectEqual(3, f.rule.len);
}

test "a def pin with antenna values and no placed shape refuses erc by name" {
    // Oracle: fail closed: values no polygon carries would be dropped
    // unseen, so the stage refuses naming the pin.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const def = defText("PINS 1 ;\n- p + NET n + ANTENNAPINGATEAREA 0.5 LAYER met1 ;\nEND PINS\nSPECIALNETS 1 ;\n- n ( PIN p )\n" ++ wire ++ "END SPECIALNETS\n");
    const f = try Found.of(arena_state.allocator(), def, lefText(""), deckText(par("ox1", "")));
    try testing.expectEqual(0, f.rule.len);
    try testing.expect(std.mem.indexOf(u8, f.erc.refused, "DEF pin p") != null);
}

test "a pin's partial area on its car layer counts once for its own gate" {
    // Oracle: LEF 5.8 (ANTENNAMAXAREACAR: the cumulative ratio "using the
    // metal area at or below the current pin layer"; ANTENNAPARTIALMETALAREA:
    // the metal joined to the pin inside the macro) with Appendix C's CAR,
    // hand-derived. Net n holds INV's pin A (gate 1, partial met1 1, CAR
    // met1 3) and BUF's pin B (gate 1) under the 10 µm² wire: met1 collects
    // 10 + 1 = 11 µm² over 2 µm² of gate. B's CAR is 11 / 2 = 5.5; A's is
    // its own 3 plus the met1 term without the partial area its CAR already
    // holds, 3 + 10 / 2 = 8, not 3 + 5.5 = 8.5. One group, its worst: 8.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const lef = lefText(
        \\    ANTENNAGATEAREA 1.0 LAYER met1 ;
        \\    ANTENNAPARTIALMETALAREA 1.0 LAYER met1 ;
        \\    ANTENNAMAXAREACAR 3.0 LAYER met1 ;
        \\
    );
    const def = defText("COMPONENTS 2 ;\n- u1 INV + PLACED ( 1000 1000 ) N ;\n- u2 BUF + PLACED ( 5000 1000 ) N ;\nEND COMPONENTS\nSPECIALNETS 1 ;\n- n ( u1 A ) ( u2 B )\n" ++ wire ++ "END SPECIALNETS\n");
    const car = "rule car antenna(gate, met1, met2; max_ratio: 1e-6, sidewall: none, diode: none, diode_area: none, diode_min: none)\n";
    const electrical = "rule car_e antenna_electrical(gate, met1, met2; max_ratio: 1e-6, sidewall: none, cut_factor: 1, diode: none, diode_credit: 0, diode_bonus: 0, area_minus_diode: 0, gate_plus_diode: 0, diode_reduce: none, diode_max_ratio: none, exempt: none)\n";
    const f = try Found.of(arena_state.allocator(), def, lef, deckText(car ++ electrical ++ par("par1", "")));
    try testing.expect(f.erc == .ran);
    try f.expect("car", 8.0);
    try f.expect("car_e", 8.0);
    // A single-layer row is a PAR: no CAR is added and nothing is left out.
    try f.expect("par1", 5.5);
}
