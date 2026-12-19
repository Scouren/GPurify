//! ERC on a netlist alone (report E02): the topological rules and the deck
//! `measure` rules over a SPICE netlist name the nets and devices the same
//! rules flag on the layout drawn from that netlist (an LVS-clean pair by
//! construction); every geometric row is `skipped: needs_layout`, never
//! clean; and the run is a pure function of its inputs.
//!
//! Oracle: the layout run itself (deck_rules/case.zig: emitted, extracted,
//! labelled, checked), an independent path to the same circuit: polygons,
//! extraction and recognition there; a SPICE reader, flattening and card
//! roles here. Findings are compared by net and device name, never counts.

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const geom = @import("geom");
const ingest = @import("ingest");
const check = @import("check");
const testgen = @import("testgen");
const report = check.report;
const erc = check.erc;
const nl = testgen.netlist;
const common = @import("common.zig");
const case = @import("deck_rules/case.zig");
const gpa = common.gpa;

/// Compiled kinds, their deck-rule twins, and two rows that need a layout.
const rules =
    \\rule fg floating_gate(; labels_are_ports: false)
    \\rule fgp floating_gate(; labels_are_ports: true)
    \\rule thl tie_high_low()
    \\rule sp supply_path(; both: false, labels_are_ports: false)
    \\rule spb supply_path(; both: true, labels_are_ports: false)
    \\rule wbp well_bias(; pmos: ["pch"], nmos: none)
    \\rule wbn well_bias(; pmos: none, nmos: ["nch"])
    \\rule fan fanout(; max: 1)
    \\rule m.fg measure(nets, where: gates > 0, require: terminals > gates)
    \\rule m.short measure(devices("res"), require: not (power_terminals > 0 and ground_terminals > 0))
    \\rule m.v measure(devices("pch"), require: channel_vmax <= bulk_vmin, property: v = channel_vmax)
    \\rule geo.pin unconnected_pin(m1)
    \\rule geo.well floating_well(m2, m3)
    \\
;

/// The rows a netlist cannot check.
const geometric = [_][]const u8{ "geo.pin", "geo.well" };

// ---- private ----

/// `s` as SPICE: one subcircuit `top` whose ports are the labelled nets,
/// the rails included, each net `n<k>`, device `i` `M<i>` or `R<i>`.
fn spiceOf(a: Allocator, s: case.Setup) ![]const u8 {
    var text: std.ArrayList(u8) = .empty;
    try text.appendSlice(a, ".subckt top");
    for (s.labelled) |n| try text.print(a, " n{d}", .{n});
    try text.append(a, '\n');
    for (s.spec.devices, 0..) |d, i| {
        try text.print(a, "{s}{d}", .{ if (d.kind == .mos) "M" else "R", i });
        const order: []const check.topology.TerminalRole = if (d.kind == .mos) &.{ .drain, .gate, .source, .bulk } else &.{ .{ .pin = 0 }, .{ .pin = 1 } };
        for (order) |role| {
            const t = for (d.terminals) |t| (if (nl.roleEql(t.role, role)) break t) else return error.MissingTerminal;
            try text.print(a, " n{d}", .{t.net});
        }
        try text.print(a, " {s}\n", .{d.model});
    }
    try text.appendSlice(a, ".ends\n");
    return text.items;
}

/// The design intent the layout run's rails declare: `n<p>` power at
/// 1800 mV, `n<g>` ground.
fn intentOf(a: Allocator, rails: [2]u32) ![]const u8 {
    return std.fmt.allocPrint(a,
        \\{{"domains":{{"d":{{"voltage_mv":1800}}}},
        \\ "supplies":[{{"net":"n{d}","domain":"d","role":"power"}},{{"net":"n{d}","domain":"d","role":"ground"}}]}}
    , .{ rails[0], rails[1] });
}

/// Runs `s` on its netlist alone, findings mapped back to netlist items by
/// the names `spiceOf` gave them.
fn runNetlist(s: case.Setup) !case.Result {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    errdefer arena.deinit();
    const a = arena.allocator();
    var strings: geom.StrTable = .empty;
    defer strings.deinit(gpa);
    var diag: check.deck.compile.Diag = .{};
    const grid = common.manufacturingGrid();
    const parsed = ingest.deck.parseDeck(a, gpa, try std.mem.concat(a, u8, &.{ case.header, s.rules, "\n" }), grid, &strings, &diag.deck) catch |err| {
        for (diag.deck.diagnostics) |d| std.debug.print("deck: line {d}: {s}\n", .{ d.line, d.message });
        std.debug.print("deck: {s}\n", .{diag.deck.malformed});
        return err;
    };
    var cd = try check.deck.compile.fromDeck(gpa, parsed, grid, &strings, &diag);
    defer cd.deinit(gpa);
    var ndiag: ingest.netlist.Diagnostic = .{};
    var read = try ingest.netlist.readSpice(gpa, try spiceOf(a, s), &strings, &parsed.devices, &ndiag);
    defer read.deinit(gpa);
    var flat = try ingest.netlist.flattenTop(gpa, &read, (try read.top(gpa)).?, &strings, &ndiag);
    defer flat.deinit(gpa);
    try erc.netlist.internNamesInto(gpa, &flat, &strings);
    var nd: erc.netlist.NetlistDesign = .{};
    defer nd.deinit(gpa);
    try erc.netlist.designInto(gpa, &flat, &strings, &nd);
    var idiag: ingest.intent.Diagnostic = .{};
    const intent: ?ingest.intent.DesignIntent = if (s.rails) |r| try ingest.intent.parseIntent(a, gpa, try intentOf(a, r), &strings, &idiag) else null;
    var out: report.Violations = .{};
    defer out.deinit(gpa);
    var runs: std.ArrayList(report.RuleRun) = .empty;
    defer runs.deinit(gpa);
    try erc.netlist.check(gpa, &cd.erc, .{
        .design = nd.design(),
        .ports = &nd.ports,
        .intent = if (intent) |*i| i else null,
        .strings = &strings,
        .process = .{ .grid = grid, .stack = &cd.deck.stack, .connectivity = &cd.deck.connectivity },
        .temperature = common.operating_temperature,
    }, &out, &runs);
    const rows = try a.alloc(case.Row, runs.items.len);
    for (rows, runs.items) |*row, r| row.* = .{ .rule = try a.dupe(u8, strings.resolve(r.rule)), .outcome = r.outcome, .examined = r.examined };
    const found = try a.alloc(case.Found, out.len());
    for (found, 0..) |*f, k| {
        const row: u32 = @intCast(k);
        const subject = out.subjectOf(row) orelse return error.FindingNamesNothing;
        const name = strings.resolve(subject.name);
        var props: std.ArrayList(report.Property) = .empty;
        for (out.prop_row.items, out.props.items) |pr, p| if (pr == row) try props.append(a, p);
        f.* = .{ .rule = try a.dupe(u8, strings.resolve(out.rule.items[row])), .net = subject.what == .net, .item = try std.fmt.parseInt(u32, name[1..], 10), .props = props.items };
    }
    return .{ .arena = arena, .rows = rows, .found = found };
}

fn isGeometric(rule: []const u8) bool {
    for (geometric) |g| if (std.mem.eql(u8, g, rule)) return true;
    return false;
}

test "a netlist alone flags what its layout's run flags, by name, and skips what needs a layout" {
    // Oracle: the layout run (module doc); outcomes and examined counts per
    // topological row, named findings and their properties per row.
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var rng = testgen.Rng.init(0xE02);
    var compared: usize = 0;
    for (0..60) |seed| {
        const spec = try case.randomSpec(a, &rng);
        const rails: ?[2]u32 = if (seed % 10 == 9) null else .{ 0, 1 };
        var labelled: std.ArrayList(u32) = .empty;
        for (0..spec.nets) |n| if ((rails != null and n < 2) or rng.below(3) == 0) try labelled.append(a, @intCast(n));
        const setup: case.Setup = .{ .spec = spec, .rails = rails, .labelled = labelled.items, .rules = rules };
        var lay = try case.run(setup);
        defer lay.deinit();
        var net = try runNetlist(setup);
        defer net.deinit();
        for (lay.rows) |want| {
            const got = try case.rowOf(&net, want.rule);
            if (isGeometric(want.rule)) {
                try testing.expectEqual(report.Outcome{ .skipped = .needs_layout }, got.outcome);
                continue;
            }
            errdefer std.debug.print("seed {d} rule {s}\n", .{ seed, want.rule });
            try testing.expectEqual(want.outcome, got.outcome);
            try testing.expectEqual(want.examined, got.examined);
            const k = try case.itemsOf(&lay, a, want.rule);
            try testing.expectEqualSlices(u32, k, try case.itemsOf(&net, a, want.rule));
            compared += k.len;
        }
        try testing.expectEqual(lay.rows.len, net.rows.len);
        // Each finding's properties, matched by rule and item.
        for (lay.found) |x| if (!isGeometric(x.rule)) {
            const y = for (net.found) |y| {
                if (std.mem.eql(u8, x.rule, y.rule) and x.item == y.item and x.net == y.net) break y;
            } else return error.TestExpectedEqual;
            try testing.expectEqual(x.props.len, y.props.len);
            for (x.props, y.props) |p, q| try testing.expect(p.value.eql(q.value));
        };
    }
    try testing.expect(compared >= 50);
}

test "a geometric rule on a netlist is skipped by name, and its run fails" {
    // Oracle: the skip reasons (report.zig `SkipReason`): `needs_layout`
    // for each geometric row, never `ran` with nothing found.
    var r = try runNetlist(.{ .spec = .{ .nets = 3, .devices = &.{} }, .rules = rules });
    defer r.deinit();
    for (geometric) |g| try testing.expectEqual(report.Outcome{ .skipped = .needs_layout }, (try case.rowOf(&r, g)).outcome);
    try testing.expectEqual(report.Outcome.ran, (try case.rowOf(&r, "fg")).outcome);
    try testing.expectEqual(report.Outcome{ .skipped = .no_design_intent }, (try case.rowOf(&r, "thl")).outcome);
}
