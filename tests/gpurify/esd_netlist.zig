//! `erc --esd-netlist` (catalog ERC-C15, report E09) through the real
//! reader and engine: a pad strip and a VSS strip joined by diode clamps,
//! the written subcircuits read back by a dense nodal solve that shares no
//! code with the engine's, against the closed form of the strips' squares;
//! and the refusals, each naming its cause. The same netlist under ngspice
//! is ngspice/esd_netlist.zig's (comparison suite).
//!
//! Contents:
//! - `pub const deck`, `pub const intent`, `pub fn strips(arena, clamps_at: []const i64) !Layout`
//! - `pub fn ercOf(arena, d: []const u8, layout: Layout, with_intent: bool) !gpurify.Run`, `pub fn netlistOf(arena, ran: *const gpurify.Run) ![]const u8`
//! - `pub fn ruleOhms(ran: *const gpurify.Run, rule: []const u8) ?f64`

const std = @import("std");
const Allocator = std.mem.Allocator;
const testing = std.testing;
const gpurify = @import("gpurify");
const harness = @import("harness.zig");
const Fixture = harness.Fixture;
const Layout = harness.Layout;

/// A pad strip (0.0625 Ω/sq) and a VSS strip (0.125 Ω/sq), each 20 × 1 µm,
/// joined only by `down` diodes (VSS to the pad); `ep` forces 1 A at the
/// pad with each clamp held at 1 Ω and every path past 0.1 Ω a finding,
/// `ecr` the pad-to-clamp resistance past 0.1 Ω.
pub const deck =
    \\grid 1nm
    \\layer pad = gds(1, 0)
    \\layer met1 = gds(2, 0)
    \\layer padtxt = gds(1, 1)
    \\layer m1txt = gds(2, 1)
    \\layer mkd = gds(10, 0)
    \\connect conductors [pad, met1]
    \\connect touch_within_layer
    \\connect label padtxt names pad
    \\connect label m1txt names met1
    \\device diode mkd model "down" terminals [met1, pad]
    \\pex pad thickness 100nm height 500nm sheet 0.0625ohm dielectric 3.9 area_cap 1aF/um2 fringe_cap 1aF/um
    \\pex met1 thickness 100nm height 100nm sheet 0.125ohm dielectric 3.9 area_cap 1aF/um2 fringe_cap 1aF/um
    \\rule ep esd_path(pad; clamps: ["down"], current: 1000mA, clamp_resistance: 1ohm, max_resistance: 100mohm, clamp_it2: none, max_density: none, max_current_per_cut: none, max_voltage: none, min_width: none, clamp_voltage: none)
    \\rule ecr esd_clamp_resistance(pad; clamps: ["down"], max_resistance: 100mohm)
    \\
;

/// VSS the ground of a 1.8 V domain.
pub const intent =
    \\{"domains":{"a":{"voltage_mv":1800}},"supplies":[{"net":"VSS","domain":"a","role":"ground"}]}
;

/// The pad strip on y 0 to 1 µm, VSS on y −3 to −2 µm, both x 0 to 20 µm
/// and labelled at their left ends; a `down` clamp at each of `clamps_at`
/// (nm), its marker spanning the gap.
pub fn strips(arena: Allocator, clamps_at: []const i64) !Layout {
    var l: Layout = .{};
    try l.rect(arena, "pad", 0, 0, 20_000, 1000);
    try l.label(arena, "padtxt", 100, 500, "PAD");
    try l.rect(arena, "met1", 0, -3000, 20_000, -2000);
    try l.label(arena, "m1txt", 100, -2500, "VSS");
    for (clamps_at) |x| try l.rect(arena, "mkd", x - 100, -2100, x + 100, 100);
    return l;
}

/// One ERC run of `layout` on deck `d`, with `intent` unless
/// `with_intent` is false.
pub fn ercOf(arena: Allocator, d: []const u8, layout: Layout, with_intent: bool) !gpurify.Run {
    var f: Fixture = .init("erc/esd_netlist", &.{"ERC-C15"}, d, .{ .erc = true });
    f.layout = layout;
    if (with_intent) f.intent = intent;
    return harness.run(arena, &f);
}

/// The ESD netlist of an ERC run, as `--esd-netlist` writes it.
pub fn netlistOf(arena: Allocator, ran: *const gpurify.Run) ![]const u8 {
    var out: std.Io.Writer.Allocating = .init(arena);
    var why: []const u8 = "";
    const head: gpurify.@"export".Header = .{ .tool_version = "test", .deck_path = "fixture.deck", .layout_path = "fixture.gds" };
    gpurify.esd_netlist.write(arena, &out.writer, &ran.loaded, &ran.extracted, &head, &why) catch |e| {
        std.debug.print("esd netlist: {t}: {s}\n", .{ e, why });
        return e;
    };
    return out.written();
}

/// The resistance of rule `rule`'s one finding, or null without one.
pub fn ruleOhms(ran: *const gpurify.Run, rule: []const u8) ?f64 {
    const v = &ran.outputs.violations;
    var found: ?f64 = null;
    for (0..v.len()) |i| {
        const row = v.get(@intCast(i));
        if (!std.mem.eql(u8, ran.loaded.strings.resolve(row.rule), rule)) continue;
        if (found != null) return null;
        found = row.measured.float();
    }
    return found;
}

// ---- private ----

/// The resistance between the first subcircuit's first two ports, every
/// `D` card a `clamp_ohms` resistor: a dense nodal solve (Gaussian
/// elimination with partial pivoting) of the cards as text, 1 A into the
/// first port, the second at 0 V.
fn portOhms(arena: Allocator, text: []const u8, clamp_ohms: f64) !f64 {
    var names: std.ArrayList([]const u8) = .empty;
    const Branch = struct { a: usize, b: usize, ohms: f64 };
    var branches: std.ArrayList(Branch) = .empty;
    var ports: [2]usize = undefined;
    var lines = std.mem.splitScalar(u8, text, '\n');
    var inside = false;
    while (lines.next()) |line| {
        var words = std.mem.tokenizeScalar(u8, line, ' ');
        const first = words.next() orelse continue;
        if (std.mem.eql(u8, first, ".subckt")) {
            if (inside or names.items.len > 0) break; // the first one only
            inside = true;
            _ = words.next();
            for (&ports) |*p| p.* = try nodeOf(arena, &names, words.next().?);
            continue;
        }
        if (std.mem.eql(u8, first, ".ends")) break;
        if (!inside) continue;
        const a = try nodeOf(arena, &names, words.next().?);
        const b = try nodeOf(arena, &names, words.next().?);
        const value = words.next().?;
        const ohms = switch (first[0]) {
            'R' => try std.fmt.parseFloat(f64, value),
            'D' => clamp_ohms,
            else => return error.TestUnexpectedResult,
        };
        try branches.append(arena, .{ .a = a, .b = b, .ohms = ohms });
    }
    // Every node but the second port, which is the reference.
    const n = names.items.len;
    const m = try arena.alloc(f64, n * (n + 1));
    @memset(m, 0.0);
    for (branches.items) |br| {
        const g = 1.0 / br.ohms;
        m[br.a * (n + 1) + br.a] += g;
        m[br.b * (n + 1) + br.b] += g;
        m[br.a * (n + 1) + br.b] -= g;
        m[br.b * (n + 1) + br.a] -= g;
    }
    m[ports[0] * (n + 1) + n] = 1.0;
    // Pin the reference: its row says v = 0.
    @memset(m[ports[1] * (n + 1) ..][0 .. n + 1], 0.0);
    m[ports[1] * (n + 1) + ports[1]] = 1.0;
    for (0..n) |col| {
        var best = col;
        for (col + 1..n) |r| if (@abs(m[r * (n + 1) + col]) > @abs(m[best * (n + 1) + col])) {
            best = r;
        };
        for (0..n + 1) |k| std.mem.swap(f64, &m[col * (n + 1) + k], &m[best * (n + 1) + k]);
        const pivot = m[col * (n + 1) + col];
        try testing.expect(@abs(pivot) > 1e-12);
        for (0..n) |r| {
            if (r == col) continue;
            const f = m[r * (n + 1) + col] / pivot;
            for (col..n + 1) |k| m[r * (n + 1) + k] -= f * m[col * (n + 1) + k];
        }
    }
    return m[ports[0] * (n + 1) + n] / m[ports[0] * (n + 1) + ports[0]];
}

fn nodeOf(arena: Allocator, names: *std.ArrayList([]const u8), name: []const u8) !usize {
    for (names.items, 0..) |known, i| if (std.mem.eql(u8, known, name)) return i;
    try names.append(arena, name);
    return names.items.len - 1;
}

/// The run's ERC stage refused or ran; fails unless it ran.
fn expectRan(ran: *const gpurify.Run) !void {
    if (ran.summary.erc == .ran) return;
    std.debug.print("erc: {any}\n", .{ran.summary.erc});
    return error.TestUnexpectedResult;
}

/// `write`'s refusal for `ran`; fails unless it refused saying `cause`.
fn expectRefusal(arena: Allocator, ran: *const gpurify.Run, cause: []const u8) !void {
    var out: std.Io.Writer.Allocating = .init(arena);
    var why: []const u8 = "";
    const head: gpurify.@"export".Header = .{ .tool_version = "test", .deck_path = "d", .layout_path = "l" };
    gpurify.esd_netlist.write(arena, &out.writer, &ran.loaded, &ran.extracted, &head, &why) catch |e| {
        try testing.expectEqual(error.Refused, e);
        if (std.mem.indexOf(u8, why, cause) != null) return try testing.expectEqual(0, out.written().len);
        std.debug.print("refused: {s}\nwanted: {s}\n", .{ why, cause });
        return error.TestUnexpectedResult;
    };
    std.debug.print("wrote, wanted a refusal naming: {s}\n{s}\n", .{ cause, out.written() });
    return error.TestUnexpectedResult;
}

// ---- tests ----

test "one clamp: the subcircuit's resistors solve to the strips' squares and the clamp's resistance" {
    // Oracle: closed form. The pad current enters at the pad's centre (x
    // 10 µm) and VSS is held at its own (no pad-layer pin), the clamp
    // attaches at 2 µm: 8 squares of pad at 0.0625 Ω, the 1 Ω clamp, 8
    // squares of met1 at 0.125 Ω, 2.5 Ω; the netlist read back by a dense
    // nodal solve (no code shared with the engine's CG) gives it, as
    // esd_path's own finding does. The ports are the pin and the supply,
    // and the clamp is a diode card of its model on one pad and one VSS
    // node.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const ran = try ercOf(arena, deck, try strips(arena, &.{2000}), true);
    try expectRan(&ran);
    const text = try netlistOf(arena, &ran);
    try testing.expect(std.mem.indexOf(u8, text, "\n.subckt esd1 PAD VSS\n") != null);
    try testing.expect(std.mem.indexOf(u8, text, "\n.ends esd1\n") != null);
    try testing.expect(std.mem.indexOf(u8, text, "\n.subckt esd2") == null);
    try testing.expect(std.mem.indexOf(u8, text, "\n* sizes in units of 1.0 m: a bench's .option scale must say the same\n") != null);
    var diodes: u32 = 0;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| if (std.mem.startsWith(u8, line, "D")) {
        diodes += 1;
        var words = std.mem.tokenizeScalar(u8, line, ' ');
        _ = words.next();
        try testing.expect(std.mem.startsWith(u8, words.next().?, "VSS"));
        try testing.expect(std.mem.startsWith(u8, words.next().?, "PAD"));
        try testing.expectEqualStrings("down", words.next().?);
    };
    try testing.expectEqual(1, diodes);
    try testing.expectApproxEqRel(@as(f64, 2.5), try portOhms(arena, text, 1.0), 1e-9);
    try testing.expectApproxEqRel(@as(f64, 2.5), ruleOhms(&ran, "ep").?, 1e-9);
}

test "two clamps in parallel: the read-back solve is the closed form, as esd_path's is" {
    // Oracle: closed form. Clamps at 2 and 14 µm: through 2 µm 0.5 + 1 +
    // 1 = 2.5 Ω, through 14 µm 4 squares of pad (0.25 Ω), the clamp, 4 of
    // met1 (0.5 Ω), 1.75 Ω; in parallel 2.5 · 1.75 / 4.25 Ω.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const ran = try ercOf(arena, deck, try strips(arena, &.{ 2000, 14_000 }), true);
    try expectRan(&ran);
    const text = try netlistOf(arena, &ran);
    const want = 2.5 * 1.75 / 4.25;
    try testing.expectApproxEqRel(want, try portOhms(arena, text, 1.0), 1e-9);
    try testing.expectApproxEqRel(want, ruleOhms(&ran, "ep").?, 1e-9);
    try testing.expectEqual(2, std.mem.count(u8, text, "\nD"));
}

test "the netlist is refused without an esd_path row, without intent, or with no pin reaching a supply" {
    // Oracle: the refusal contract (docs/src/reference/erc/esd.md, ERC-C15):
    // the row names the pad layer, the clamps and the current; the intent
    // names the supplies; a file with no subcircuit would read as a design
    // without ESD paths. Each refusal writes nothing.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const rowless = deck[0..std.mem.indexOf(u8, deck, "rule ep").?];
    try expectRefusal(arena, &try ercOf(arena, rowless, try strips(arena, &.{2000}), true), "the deck states no esd_path rule");
    try expectRefusal(arena, &try ercOf(arena, deck, try strips(arena, &.{2000}), false), "--esd-netlist needs --intent");
    try expectRefusal(arena, &try ercOf(arena, deck, try strips(arena, &.{}), true), "no pin of the esd_path rows reaches a supply");
}
