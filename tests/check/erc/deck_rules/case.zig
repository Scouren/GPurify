//! One ERC run of a deck over a layout emitted from a netlist, its findings
//! read back as netlist nets and devices. Nothing here states an answer:
//! `layoutFromNetlist` decides every net and device before a polygon is
//! drawn, so a finding is named by the netlist item it was emitted for.
//!
//! Contents:
//! - `pub const header`: the deck lines every case's rules follow
//! - `pub const Setup = struct`, `pub const Row = struct`, `pub const Found = struct`, `pub const Result = struct`, `deinit`
//! - `pub fn run(s: Setup) !Result`
//! - `pub fn randomSpec(arena: Allocator, rng: *testgen.Rng) !nl.NetlistSpec`
//! - `pub fn rowOf(r: *const Result, id: []const u8) !Row`, `pub fn itemsOf(r: *const Result, arena: Allocator, id: []const u8) ![]const u32`

const std = @import("std");
const Allocator = std.mem.Allocator;
const testing = std.testing;
const geom = @import("geom");
const ingest = @import("ingest");
const check = @import("check");
const testgen = @import("testgen");
const StrTable = geom.StrTable;
const report = check.report;
const Outcome = report.Outcome;
const topology = check.topology;
const erc = check.erc;
const nl = testgen.netlist;
const common = @import("../common.zig");
const layouts = @import("../layouts.zig");
const gpa = common.gpa;

/// A conductor, a marker per model, and the three models the cases use:
/// `nch` and `pch` transistors and a `res` resistor. Extraction reads the
/// emitted layout's own recognisers; these only declare the models.
pub const header =
    \\grid 1nm
    \\layer a = gds(1, 0)
    \\layer m1 = gds(2, 0)
    \\layer m2 = gds(3, 0)
    \\layer m3 = gds(4, 0)
    \\connect conductors [a]
    \\device mos m1 model "nch" terminals [a, a, a]
    \\device mos m2 model "pch" terminals [a, a, a]
    \\device resistor m3 model "res" terminals [a, a]
    \\
;

/// What to run: the netlist, the nets declared power and ground (1800 mV
/// and 0 V), the nets carrying a label (`n<k>`), and the rule lines.
pub const Setup = struct {
    spec: nl.NetlistSpec,
    rails: ?[2]u32 = null,
    labelled: []const u32 = &.{},
    rules: []const u8,
};

pub const Row = struct { rule: []const u8, outcome: Outcome, examined: u64 };

/// A finding: its rule, the netlist net or device it names (by which
/// `net`), and its properties.
pub const Found = struct { rule: []const u8, net: bool, item: u32, props: []const report.Property };

pub const Result = struct {
    arena: std.heap.ArenaAllocator,
    rows: []const Row,
    found: []const Found,

    pub fn deinit(r: *Result) void {
        r.arena.deinit();
    }
};

/// Runs `s.rules` after `header` over the layout `s.spec` emits, every ERC
/// table and then the deck's measure rules, as `erc.check` runs them.
pub fn run(s: Setup) !Result {
    var e = try layouts.Extracted.init(s.spec);
    defer e.deinit();
    // The emitted layout draws every device on one marker layer, so the
    // recogniser names each by its first row's model; give each device
    // its own netlist model back, matched by marker polygon.
    for (e.case.expected_devices) |want| {
        const at = std.mem.indexOfScalar(geom.PolyId, e.devices.marker.items, want.marker) orelse return error.DeviceNotExtracted;
        e.devices.model.items[at] = want.model;
    }
    var arena: std.heap.ArenaAllocator = .init(gpa);
    errdefer arena.deinit();
    const a = arena.allocator();
    const text = try std.mem.concat(a, u8, &.{ header, s.rules, "\n" });
    var diag: check.deck.compile.Diag = .{};
    const grid = common.manufacturingGrid();
    const parsed = ingest.deck.parseDeck(a, gpa, text, grid, &e.strings, &diag.deck) catch |err| {
        for (diag.deck.diagnostics) |d| std.debug.print("deck: line {d}: {s}\n", .{ d.line, d.message });
        std.debug.print("deck: {s}\n", .{diag.deck.malformed});
        return err;
    };
    var cd = try check.deck.compile.fromDeck(gpa, parsed, grid, &e.strings, &diag);
    defer cd.deinit(gpa);
    var intent: erc.facts.IntentMap = if (s.rails) |r| try e.rails(r[0], r[1]) else .{};
    defer intent.deinit(gpa);
    var ports: topology.PortTable = .{};
    defer ports.deinit(gpa);
    var labels: std.ArrayList(ingest.provenance.Label) = .empty;
    for (s.labelled) |n| try labels.append(a, .{ .poly = e.lowestPoly(n), .name = try e.strings.intern(gpa, try std.fmt.allocPrint(a, "n{d}", .{n})) });
    try topology.bindPortsInto(gpa, &e.nets, labels.items, &ports);
    var voltage: erc.voltage.NetVoltage = .{};
    defer voltage.deinit(gpa);
    try erc.voltage.propagateInto(gpa, &e.nets, &e.devices, &intent, &voltage);
    var net_types: erc.facts.NetTypes = .{};
    defer net_types.deinit(gpa);
    var scratch: erc.scratch.Scratch = .{};
    defer scratch.deinit(gpa);
    var out: report.Violations = .{};
    defer out.deinit(gpa);
    var runs: std.ArrayList(report.RuleRun) = .empty;
    defer runs.deinit(gpa);
    try erc.run_.run(gpa, gpa, &cd.erc, .{
        .design = e.design(),
        .facts = &e.facts,
        .ports = &ports,
        .intent = &intent,
        .net_types = &net_types,
        .voltage = &voltage,
        .networks = null,
        .power = .no_supply,
        .rms_intent = &intent,
        .peak_intent = &intent,
        .die = .{ .xlo = 0, .ylo = 0, .xhi = 1, .yhi = 1 },
        .process = .{ .grid = grid, .stack = &cd.deck.stack, .connectivity = &cd.deck.connectivity },
        .temperature = common.operating_temperature,
    }, &scratch, &out, &runs);
    // Both read back before `arena` is copied out: a node it grows after
    // the copy would leak.
    const rows = try rowsOf(a, &e.strings, runs.items);
    const found = try foundOf(a, &e, &out);
    return .{ .arena = arena, .rows = rows, .found = found };
}

/// The run row of rule `id`.
pub fn rowOf(r: *const Result, id: []const u8) !Row {
    for (r.rows) |row| if (std.mem.eql(u8, row.rule, id)) return row;
    std.debug.print("no run row for {s}\n", .{id});
    return error.TestExpectedEqual;
}

/// The netlist items rule `id` flagged, ascending.
pub fn itemsOf(r: *const Result, arena: Allocator, id: []const u8) ![]const u32 {
    var out: std.ArrayList(u32) = .empty;
    for (r.found) |f| if (std.mem.eql(u8, f.rule, id)) try out.append(arena, f.item);
    std.mem.sortUnstable(u32, out.items, {}, std.sort.asc(u32));
    return out.items;
}

/// A random netlist: 3 to 9 nets, 1 to 10 devices, each a transistor of
/// either model on random nets or a resistor; nets 0 and 1 are the rails.
pub fn randomSpec(arena: std.mem.Allocator, rng: *testgen.Rng) !nl.NetlistSpec {
    const nets: u32 = @intCast(3 + rng.below(7));
    const devices = try arena.alloc(nl.DeviceSpec, 1 + rng.below(10));
    for (devices) |*d| {
        const pick = rng.below(5);
        if (pick == 4) {
            const pins = try arena.alloc(nl.TerminalSpec, 2);
            for (pins, 0..) |*p, k| p.* = .{ .role = .{ .pin = @intCast(k) }, .net = @intCast(rng.below(nets)) };
            d.* = .{ .kind = .resistor, .model = "res", .terminals = pins };
            continue;
        }
        const terms = try arena.alloc(nl.TerminalSpec, 4);
        for (terms, [_]check.topology.TerminalRole{ .gate, .source, .drain, .bulk }) |*p, role| p.* = .{ .role = role, .net = @intCast(rng.below(nets)) };
        d.* = .{ .kind = .mos, .model = if (pick < 2) "nch" else "pch", .terminals = terms };
    }
    return .{ .nets = nets, .devices = devices };
}

// ---- private ----

fn rowsOf(a: Allocator, strings: *const StrTable, runs: []const report.RuleRun) ![]const Row {
    const rows = try a.alloc(Row, runs.len);
    for (rows, runs) |*row, run_| row.* = .{ .rule = try a.dupe(u8, strings.resolve(run_.rule)), .outcome = run_.outcome, .examined = run_.examined };
    return rows;
}

/// Each finding named by the netlist net whose lowest polygon it sits on,
/// or the device whose marker it names.
fn foundOf(a: Allocator, e: *const layouts.Extracted, out: *const report.Violations) ![]const Found {
    const found = try a.alloc(Found, out.len());
    for (found, 0..) |*f, k| {
        const row: u32 = @intCast(k);
        const v = out.get(row);
        var props: std.ArrayList(report.Property) = .empty;
        for (out.prop_row.items, out.props.items) |pr, p| if (pr == row) try props.append(a, p);
        f.* = .{ .rule = try a.dupe(u8, e.strings.resolve(v.rule)), .net = true, .item = 0, .props = props.items };
        const net = for (e.case.expected_net_polys, 0..) |polys, n| {
            if (polys[0] == v.shape_a) break n;
        } else null;
        if (net) |n| {
            f.item = @intCast(n);
            continue;
        }
        const device = for (e.case.expected_devices, 0..) |d, i| {
            if (d.marker == v.shape_a) break i;
        } else return error.FindingOnNoNetlistItem;
        f.* = .{ .rule = f.rule, .net = false, .item = @intCast(device), .props = props.items };
    }
    return found;
}
