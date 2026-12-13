//! The per-PDK ESD patterns `pdks/patterns/<pdk>.deck` ships (catalog
//! ERC-C1), each read with its PDK's shipped deck: on the foundry's own
//! I/O cell netlist (IHP's sg13g2_IOPadVdd, GF's gf180mcu_fd_io__dvdd;
//! tests/fixtures/foundry_io/, provenance in each file) the supply clamp
//! is found once, as read by hand from the netlist; a hand-built clamp of
//! the wrong polarity is not found, the right one is. SKY130's file reads
//! with its deck (its I/O library ships no netlist to check it on). A
//! rule naming a pattern whose glob fits no recognised model is refused.
//!
//! The netlists go through the netlist reader and `flattenTop` with two
//! edits the test makes and says: CDL's `$SUB=` on a resistor card is
//! dropped (the reader refuses a substrate pin on a two-pin device; the
//! patterns name two pins), and IHP's substrate tie `ptap1`, a primitive
//! the cell file calls but does not define, is given an empty definition
//! taking its `A` and `P` parameters (it joins a supply to the
//! substrate, no pattern net).

const std = @import("std");
const Allocator = std.mem.Allocator;
const testing = std.testing;
const paths = @import("paths");
const geom = @import("geom");
const StrTable = geom.StrTable;
const ingest = @import("ingest");
const nl_ = ingest.netlist;
const check = @import("check");
const pattern = check.erc.pattern;
const Library = pattern.library.Library;
const graph = pattern.graph;
const match = pattern.match;
const gpa = testing.allocator;

/// One PDK's shipped deck with its pattern file, and the string table
/// both and the netlists intern into.
const Env = struct {
    arena: std.heap.ArenaAllocator,
    strings: StrTable = .empty,
    deck: ingest.deck.Deck = undefined,
    lib: Library = .{},

    fn init(e: *Env, pdk: []const u8, extra: []const u8) !void {
        e.* = .{ .arena = .init(gpa) };
        const a = e.arena.allocator();
        const shipped = try readRepo(a, try std.fmt.allocPrint(a, "pdks/{s}.deck", .{pdk}));
        const patterns = try readRepo(a, try std.fmt.allocPrint(a, "pdks/patterns/{s}.deck", .{pdk}));
        const text = try std.mem.concat(a, u8, &.{ shipped, "\n", patterns, "\n", extra });
        var diag: ingest.deck.Diag = .{};
        e.deck = ingest.deck.parseDeck(a, gpa, text, try .init(1000), &e.strings, &diag) catch |err| {
            for (diag.diagnostics) |d| std.debug.print("{s}: deck: {s}\n", .{ pdk, d.message });
            return err;
        };
    }

    fn deinit(e: *Env) void {
        e.lib.deinit(gpa);
        e.strings.deinit(gpa);
        e.arena.deinit();
    }

    /// Every match of pattern `name` over `devs` (nets named `net_names`),
    /// each its device names sorted then `|power|ground`, sorted.
    fn matches(e: *Env, name: []const u8, devs: []const Dev, net_names: []const []const u8) ![]const []const u8 {
        const a = e.arena.allocator();
        const p = try e.lib.add(gpa, &e.deck, &e.strings, e.deck.patterns.find(name).?);
        const rows = try a.alloc(graph.Device, devs.len);
        for (rows, devs) |*row, d| row.* = .{ .kind = d.kind, .model = d.model, .nets = d.nets };
        var nl: graph.Netlist = .{};
        defer nl.deinit(gpa);
        try graph.buildInto(gpa, rows, @intCast(net_names.len), &nl);
        const roles = try a.alloc(match.Role, net_names.len);
        for (roles, net_names) |*r, n| r.* = roleOf(n);
        var out: std.ArrayList([]const u8) = .empty;
        const from, const to = e.lib.variantsOf(p);
        for (from..to) |v| {
            var m: match.Matches = .{};
            defer m.deinit(gpa);
            const pins = try a.alloc(match.Pin, e.lib.outer.items[v]);
            @memset(pins, match.Pin.free);
            pins[e.lib.power.items[p]].role = .power;
            pins[e.lib.ground.items[p]].role = .ground;
            try match.matchesInto(gpa, &nl, &e.lib, @intCast(v), pins, roles, match.max_matches, &m);
            for (0..m.len()) |k| {
                var names: std.ArrayList([]const u8) = .empty;
                for (m.groupsOf(@intCast(k))) |g| for (nl.membersOf(g)) |member| try names.append(a, devs[member].name);
                const outer = m.outerOf(@intCast(k));
                try out.append(a, try key(a, names.items, net_names[outer[e.lib.power.items[p]]], net_names[outer[e.lib.ground.items[p]]]));
            }
        }
        std.mem.sort([]const u8, out.items, {}, lessText);
        return out.items;
    }
};

/// One device: its full name, kind, model and nets in the matcher's
/// order (a MOS gate, source, drain, bulk).
const Dev = struct { name: []const u8, kind: ingest.deck.DeviceKind, model: geom.StrId, nets: []const u32 };

/// A flattened netlist as devices, and its net names lower-cased.
const Read = struct { devs: []const Dev, nets: []const []const u8 };

// ---- private ----

fn readRepo(a: Allocator, rel: []const u8) ![]const u8 {
    const path = try std.fmt.allocPrint(a, "{s}/{s}", .{ paths.root, rel });
    return std.Io.Dir.cwd().readFileAlloc(testing.io, path, a, .unlimited);
}

/// A supply's role by its name: the I/O cells' power and ground pins.
fn roleOf(net: []const u8) match.Role {
    const power = [_][]const u8{ "vdd", "iovdd", "dvdd" };
    const ground = [_][]const u8{ "vss", "iovss", "dvss" };
    for (power) |p| if (std.mem.eql(u8, p, net)) return .power;
    for (ground) |g| if (std.mem.eql(u8, g, net)) return .ground;
    return .any;
}

/// Reads cell file `rel`, with the two edits the file header names,
/// flattens its top cell, and returns its devices.
fn readCell(e: *Env, rel: []const u8) !Read {
    const a = e.arena.allocator();
    const raw = try readRepo(a, rel);
    var text: std.ArrayList(u8) = .empty;
    var lines = std.mem.splitScalar(u8, raw, '\n');
    while (lines.next()) |line| {
        var words = std.mem.tokenizeAny(u8, line, " \t\r");
        const resistor = line.len > 0 and (line[0] == 'R' or line[0] == 'r');
        var first = true;
        while (words.next()) |w| {
            if (resistor and std.ascii.startsWithIgnoreCase(w, "$SUB=")) continue;
            if (!first) try text.append(a, ' ');
            try text.appendSlice(a, w);
            first = false;
        }
        try text.append(a, '\n');
    }
    if (std.mem.indexOf(u8, raw, " ptap1 ") != null) try text.appendSlice(a, ".SUBCKT ptap1 a b A=0 P=0\n.ENDS\n");
    var diag: nl_.Diagnostic = .{};
    var hier = nl_.readSpice(gpa, text.items, &e.strings, &e.deck.devices, &diag) catch |err| {
        std.debug.print("{s}: line {d} `{s}`: {t}\n", .{ rel, diag.line, diag.token(), err });
        return err;
    };
    defer hier.deinit(gpa);
    const top = (try hier.top(gpa)).?;
    var flat = try nl_.flattenTop(gpa, &hier, top, &e.strings, &diag);
    defer flat.deinit(gpa);
    const nets = try a.alloc([]const u8, flat.net_name.items.len);
    for (nets, flat.net_name.items) |*n, id| n.* = try std.ascii.allocLowerString(a, e.strings.resolve(id));
    const devs = try a.alloc(Dev, flat.device_model.items.len);
    for (devs, 0..) |*d, i| {
        const terms = flat.terminalsOf(@intCast(i));
        const ids = try a.alloc(u32, terms.len);
        for (ids, terms) |*x, t| x.* = @backingInt(t);
        const kind = flat.device_kind.items[i];
        // Card order is drain, gate, source, bulk; the matcher's gate first.
        if (kind == .mos) {
            const drain = ids[0];
            ids[0] = ids[1];
            ids[1] = ids[2];
            ids[2] = drain;
        }
        // The innermost placement holding the device names its path.
        var path: []const u8 = "";
        for (flat.placements.items) |pl| if (i >= pl.devices[0] and i < pl.devices[1]) {
            path = e.strings.resolve(pl.path);
        };
        const own = e.strings.resolve(flat.device_name.items[i]);
        const full = if (path.len == 0) own else try std.fmt.allocPrint(a, "{s}.{s}", .{ path, own });
        d.* = .{ .name = try std.ascii.allocLowerString(a, full), .kind = kind, .model = flat.device_model.items[i], .nets = ids };
    }
    return .{ .devs = devs, .nets = nets };
}

fn key(a: Allocator, names: [][]const u8, power: []const u8, ground: []const u8) ![]const u8 {
    std.mem.sort([]const u8, names, {}, lessText);
    var out: std.ArrayList(u8) = .empty;
    for (names) |n| try out.print(a, "{s} ", .{n});
    try out.print(a, "|{s}|{s}", .{ power, ground });
    return out.items;
}

fn lessText(_: void, x: []const u8, y: []const u8) bool {
    return std.mem.lessThan(u8, x, y);
}

/// `names` and `power`, `ground` as `Env.matches` writes one match.
fn want(a: Allocator, names: []const []const u8, power: []const u8, ground: []const u8) ![]const u8 {
    return key(a, try a.dupe([]const u8, names), power, ground);
}

fn expectMatches(expected: []const []const u8, got: []const []const u8) !void {
    const same = expected.len == got.len and for (expected, got) |x, y| {
        if (!std.mem.eql(u8, x, y)) break false;
    } else true;
    if (same) return;
    std.debug.print("want {d}:\n", .{expected.len});
    for (expected) |x| std.debug.print("  {s}\n", .{x});
    std.debug.print("got {d}:\n", .{got.len});
    for (got) |x| std.debug.print("  {s}\n", .{x});
    return error.TestExpectedEqual;
}

/// `prefix` then each number in `[lo, hi]` then `suffix`.
fn numbered(a: Allocator, out: *std.ArrayList([]const u8), prefix: []const u8, lo: u32, hi: u32, suffix: []const u8) !void {
    for (lo..hi + 1) |k| try out.append(a, try std.fmt.allocPrint(a, "{s}{d}{s}", .{ prefix, k, suffix }));
}

/// A hand-built device on nets `nets`, model `model` interned in `e`.
fn dev(e: *Env, name: []const u8, kind: ingest.deck.DeviceKind, model: []const u8, nets: []const u32) !Dev {
    return .{ .name = name, .kind = kind, .model = try e.strings.intern(gpa, model), .nets = nets };
}

// ---- tests ----

test "IHP's rc_clamp finds sg13g2_IOPadVdd's supply clamp, once" {
    // Oracle: read by hand from sg13g2_IOPadVdd (sg13g2_io.cdl): XI4's
    // RR0..RR25 run vdd to net1; XI3's MN0 and MN1 (gate net1, source and
    // drain iovss) are the capacitor, MP0 and MN2+MN3 the inverter to
    // net3; XI1's MN0<1>..MN0<172> the shunt, drain vdd, gate net3,
    // source iovss; XI1's DD0 (dantenna) also sits on net3, so the match
    // needs g open. power vdd, ground iovss.
    var e: Env = undefined;
    try e.init("ihp_sg13g2", "");
    defer e.deinit();
    const a = e.arena.allocator();
    const cell = try readCell(&e, "tests/fixtures/foundry_io/sg13g2_IOPadVdd.cdl");
    var names: std.ArrayList([]const u8) = .empty;
    try numbered(a, &names, "xi4.rr", 0, 25, "");
    try names.appendSlice(a, &.{ "xi3.mn0", "xi3.mn1", "xi3.mp0", "xi3.mn2", "xi3.mn3" });
    try numbered(a, &names, "xi1.mn0<", 1, 172, ">");
    try expectMatches(&.{try want(a, names.items, "vdd", "iovss")}, try e.matches("rc_clamp", cell.devs, cell.nets));
}

test "GF's rc_clamp finds gf180mcu_fd_io__dvdd's supply clamp, once" {
    // Oracle: read by hand from gf180mcu_fd_io__dvdd.cdl: R15 R8 R7 R6 R5
    // R4 R14 R13 R12 R11 R10 R9 run DVDD to n8; C3 (cap_nmos_06v0) n8 to
    // DVSS; inverters M1/M16 (n8 to n7), M0/M19 (n7 to n6), M2/M18 (n6
    // to n4); shunt M17, drain DVDD, gate n4, source DVSS. C21 and D20
    // sit on DVDD and DVSS only. power dvdd, ground dvss.
    var e: Env = undefined;
    try e.init("gf180mcu", "");
    defer e.deinit();
    const a = e.arena.allocator();
    const cell = try readCell(&e, "tests/fixtures/foundry_io/gf180mcu_fd_io__dvdd.cdl");
    var names: std.ArrayList([]const u8) = .empty;
    try numbered(a, &names, "r", 4, 15, "");
    try names.appendSlice(a, &.{ "c3", "m1", "m16", "m0", "m19", "m2", "m18", "m17" });
    try expectMatches(&.{try want(a, names.items, "dvdd", "dvss")}, try e.matches("rc_clamp", cell.devs, cell.nets));
}

test "IHP's rc_clamp refuses a clamp of the wrong polarity" {
    // Oracle: hand-built from the pattern's circuit: nets vdd, iovss, m,
    // t, g. Two rppd in series vdd-m-t, an HV NMOS gate capacitor t to
    // iovss, the inverter (PMOS to vdd, NMOS to iovss) t to g, the HV NMOS
    // shunt: found once. The inverter's two models swapped (NMOS up, PMOS
    // down), or a PMOS shunt: an inverter or a shunt of the wrong polarity,
    // not found.
    var e: Env = undefined;
    try e.init("ihp_sg13g2", "");
    defer e.deinit();
    const a = e.arena.allocator();
    const nets = [_][]const u8{ "vdd", "iovss", "m", "t", "g" };
    const r1 = try dev(&e, "r1", .resistor, "rppd", &.{ 0, 2 });
    const r2 = try dev(&e, "r2", .resistor, "rppd", &.{ 2, 3 });
    const c = try dev(&e, "c", .mos, "sg13_hv_nmos", &.{ 3, 1, 1 });
    const p = try dev(&e, "p", .mos, "sg13_hv_pmos", &.{ 3, 0, 4 });
    const n = try dev(&e, "n", .mos, "sg13_hv_nmos", &.{ 3, 1, 4 });
    const s = try dev(&e, "s", .mos, "sg13_hv_nmos", &.{ 4, 1, 0 });
    try expectMatches(&.{try want(a, &.{ "c", "n", "p", "r1", "r2", "s" }, "vdd", "iovss")}, try e.matches("rc_clamp", &.{ r1, r2, c, p, n, s }, &nets));
    const n_up = try dev(&e, "p", .mos, "sg13_hv_nmos", &.{ 3, 0, 4 });
    const p_down = try dev(&e, "n", .mos, "sg13_hv_pmos", &.{ 3, 1, 4 });
    try expectMatches(&.{}, try e.matches("rc_clamp", &.{ r1, r2, c, n_up, p_down, s }, &nets));
    const p_shunt = try dev(&e, "s", .mos, "sg13_hv_pmos", &.{ 4, 1, 0 });
    try expectMatches(&.{}, try e.matches("rc_clamp", &.{ r1, r2, c, p, n, p_shunt }, &nets));
}

test "GF's rc_clamp refuses a clamp of the wrong polarity" {
    // Oracle: hand-built from the pattern's circuit: nets DVDD, DVSS, t,
    // a, b, g. One ppolyf_u DVDD to t, a cap_nmos_06v0 t to DVSS, three
    // inverters t-a-b-g (pfet_06v0 to DVDD, nfet_06v0 to DVSS), the
    // nfet_06v0 shunt: found once. The first inverter's models swapped,
    // or an nfet_06v0 in the capacitor's place: not found.
    var e: Env = undefined;
    try e.init("gf180mcu", "");
    defer e.deinit();
    const a = e.arena.allocator();
    const nets = [_][]const u8{ "dvdd", "dvss", "t", "a", "b", "g" };
    const r = try dev(&e, "r", .resistor, "ppolyf_u", &.{ 0, 2 });
    const c = try dev(&e, "c", .capacitor, "cap_nmos_06v0", &.{ 2, 1 });
    const p1 = try dev(&e, "p1", .mos, "pfet_06v0", &.{ 2, 0, 3 });
    const n1 = try dev(&e, "n1", .mos, "nfet_06v0", &.{ 2, 1, 3 });
    const p2 = try dev(&e, "p2", .mos, "pfet_06v0", &.{ 3, 0, 4 });
    const n2 = try dev(&e, "n2", .mos, "nfet_06v0", &.{ 3, 1, 4 });
    const p3 = try dev(&e, "p3", .mos, "pfet_06v0", &.{ 4, 0, 5 });
    const n3 = try dev(&e, "n3", .mos, "nfet_06v0", &.{ 4, 1, 5 });
    const s = try dev(&e, "s", .mos, "nfet_06v0", &.{ 5, 1, 0 });
    try expectMatches(&.{try want(a, &.{ "c", "n1", "n2", "n3", "p1", "p2", "p3", "r", "s" }, "dvdd", "dvss")}, try e.matches("rc_clamp", &.{ r, c, p1, n1, p2, n2, p3, n3, s }, &nets));
    const n_up = try dev(&e, "p1", .mos, "nfet_06v0", &.{ 2, 0, 3 });
    const p_down = try dev(&e, "n1", .mos, "pfet_06v0", &.{ 2, 1, 3 });
    try expectMatches(&.{}, try e.matches("rc_clamp", &.{ r, c, n_up, p_down, p2, n2, p3, n3, s }, &nets));
    const mos_cap = try dev(&e, "c", .mos, "nfet_06v0", &.{ 2, 1, 1 });
    try expectMatches(&.{}, try e.matches("rc_clamp", &.{ r, mos_cap, p1, n1, p2, n2, p3, n3, s }, &nets));
}

test "SKY130's patterns read with its deck, each part fitting a recognised model" {
    // Oracle: the polarity of each part, written by hand from the circuit
    // each pattern names (not read from its glob): ggnmos an NMOS,
    // ggpmos a PMOS, rc_clamp's inverter a PMOS then an NMOS and its shunt
    // an NMOS ('-' a part with no polarity). Every part resolves against
    // pdks/sky130.deck's `device` rows to at least one model, and every
    // model of an NMOS part names `nfet`, of a PMOS part `pfet`.
    var e: Env = undefined;
    try e.init("sky130", "");
    defer e.deinit();
    const names = [_][]const u8{ "ggnmos", "ggpmos", "pad_diode_ground", "rc_clamp" };
    const polarity = [_][]const u8{ "n", "p", "-", "--pnn" };
    try testing.expectEqual(names.len, e.deck.patterns.count());
    for (names, polarity) |name, want_polarity| {
        const row = e.deck.patterns.find(name).?;
        const written_from, const written_to = e.deck.patterns.partsOf(row);
        try testing.expectEqual(want_polarity.len, written_to - written_from);
        const p = try e.lib.add(gpa, &e.deck, &e.strings, row);
        const from, const to = e.lib.partsOf(e.lib.variantsOf(p)[0]);
        for (from..to) |part| {
            const models = e.lib.modelsOf(@intCast(part));
            try testing.expect(models.len > 0);
            const needle: []const u8 = switch (want_polarity[e.lib.written.items[part] - written_from]) {
                'n' => "nfet",
                'p' => "pfet",
                else => continue,
            };
            for (models) |m| if (std.mem.indexOf(u8, e.strings.resolve(m), needle) == null) {
                std.debug.print("{s}: written part {d} wants {s}, resolves to {s}\n", .{ name, e.lib.written.items[part] - written_from, needle, e.strings.resolve(m) });
                return error.TestExpectedEqual;
            };
        }
    }
}

test "a rule naming a pattern whose glob fits no recognised model is refused" {
    // Oracle: build_pattern.zig's contract: a pattern part's glob must fit
    // a model a `device` row of its kind declares; `sg13_hv_nfet` is no
    // IHP model (IHP names its NMOS `sg13_hv_nmos`).
    var e: Env = undefined;
    try e.init("ihp_sg13g2", "pattern typo(pad, ground) [mos \"sg13_hv_nfet\" (ground, ground, pad)]\nlayer typo_pad = gds(250, 77)\nrule typo esd_stage(typo_pad; patterns: [\"typo\"])\n");
    defer e.deinit();
    var diag: check.deck.compile.Diag = .{};
    try testing.expectError(error.BadTable, check.deck.compile.fromDeck(gpa, e.deck, try .init(1000), &e.strings, &diag));
    try testing.expect(std.mem.indexOf(u8, diag.rule.why, "matches no model") != null);
}
