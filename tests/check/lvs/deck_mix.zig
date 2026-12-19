//! Every shipped deck's device mix compared with itself: one device of
//! each of the deck's recognisers, all in one layout, each on nets of its
//! own, against a reference that calls each the way a PDK netlist does.
//! Whatever families and models a deck mixes, the pair must match.
//!
//! The layout side is the device table recognition writes (`roleAt` per
//! position) projected by `fromLayoutInto`; the reference side is SPICE
//! text read by the deck's own models and projected by
//! `fromReferenceInto`. Neither side is built from the other.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const geom = @import("geom");
const StrTable = geom.StrTable;
const ingest = @import("ingest");
const DeviceKind = ingest.deck.DeviceKind;
const check = @import("check");
const lvs = check.lvs;
const topology = check.topology;
const paths = @import("paths");
const gpa = testing.allocator;

/// The decks pdks/ ships, by file name. pdks/ is read too, and every file
/// it holds must be listed, so a new deck cannot pass unexamined.
const shipped = [_][]const u8{ "asap7.deck", "gf180mcu.deck", "ihp_sg13g2.deck", "sky130.deck" };

// ---- private ----

/// One device per recogniser of `devices` into `out`, device `i` on nets
/// `first[i] ..< first[i + 1]`, a terminal per position in its role.
fn layoutTable(devices: *const ingest.deck.DeviceRecognition, first: []const u32, out: *topology.DeviceTable) !void {
    try out.terminal_start.append(gpa, 0);
    try out.param_start.append(gpa, 0);
    for (devices.kind, devices.model, 0..) |kind, model, i| {
        try out.kind.append(gpa, kind);
        try out.model.append(gpa, model);
        for (first[i]..first[i + 1], 0..) |n, position| {
            try out.terminal_net.append(gpa, @fromBackingInt(@intCast(n)));
            try out.terminal_role.append(gpa, topology.device.roleAt(kind, @intCast(position)));
        }
        try out.terminal_start.append(gpa, @intCast(out.terminal_net.items.len));
        try out.param_start.append(gpa, 0);
    }
}

/// The reference of `layoutTable`'s devices: one `X` card each, a PDK
/// primitive called as a subcircuit, its nodes in SPICE order. A MOS card
/// is drain, gate, source, bulk, the bulk its source when the recogniser
/// lists none; a bipolar collector, base, emitter, then a fourth pin; a
/// resistor's or capacitor's ends, then its body; a diode's or inductor's
/// two pins.
fn referenceText(arena: Allocator, devices: *const ingest.deck.DeviceRecognition, first: []const u32, strings: *const StrTable) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    try out.appendSlice(arena, ".subckt TOP\n");
    for (devices.kind, devices.model, 0..) |kind, model, i| {
        const n = first[i];
        const count = first[i + 1] - n;
        try out.print(arena, "X{d}", .{i});
        switch (kind) {
            .mos => {
                try testing.expect(count == 3 or count == 4);
                try out.print(arena, " n{d} n{d} n{d} n{d}", .{ n + 2, n, n + 1, if (count == 4) n + 3 else n + 1 });
            },
            .bjt => {
                try testing.expect(count == 3 or count == 4);
                try out.print(arena, " n{d} n{d} n{d}", .{ n + 2, n, n + 1 });
                if (count == 4) try out.print(arena, " n{d}", .{n + 3});
            },
            .resistor, .capacitor, .diode, .inductor => for (n..n + count) |k| try out.print(arena, " n{d}", .{k}),
            // A recogniser of black boxes has no card a netlist calls.
            .cell => return error.CellRecogniser,
        }
        try out.print(arena, " {s}\n", .{strings.resolve(model)});
    }
    try out.appendSlice(arena, ".ends TOP\n");
    return out.items;
}

/// `devices` and, after them, each recogniser of a family with an
/// optional last terminal again with the other count, its model `alt_`
/// before the deck's: a MOS with a bulk beside one without, a bipolar with
/// a fourth pin beside one without, a resistor or capacitor with a body
/// beside one without. Every deck then mixes both in each such family.
fn withSiblings(arena: Allocator, devices: *const ingest.deck.DeviceRecognition, strings: *StrTable) !ingest.deck.DeviceRecognition {
    var kind: std.ArrayList(DeviceKind) = .empty;
    var model: std.ArrayList(geom.StrId) = .empty;
    var start: std.ArrayList(u32) = .empty;
    var terminal: std.ArrayList(geom.LayerId) = .empty;
    try kind.appendSlice(arena, devices.kind);
    try model.appendSlice(arena, devices.model);
    try start.appendSlice(arena, devices.terminal_start);
    try terminal.appendSlice(arena, devices.terminal);
    for (devices.kind, devices.model, 0..) |k, m, i| {
        const own = devices.terminal[devices.terminal_start[i]..devices.terminal_start[i + 1]];
        const short: u32 = switch (k) {
            .mos, .bjt => 3,
            .resistor, .capacitor => 2,
            .diode, .inductor, .cell => continue,
        };
        if (own.len != short and own.len != short + 1) continue;
        const count: u32 = if (own.len == short) short + 1 else short;
        try kind.append(arena, k);
        try model.append(arena, try strings.intern(gpa, try std.fmt.allocPrint(arena, "alt_{s}", .{strings.resolve(m)})));
        for (0..count) |t| try terminal.append(arena, own[@min(t, own.len - 1)]);
        try start.append(arena, @intCast(terminal.items.len));
    }
    return .{ .kind = kind.items, .marker = &.{}, .terminal_start = start.items, .terminal = terminal.items, .model = model.items };
}

/// `name`'s mix compared with itself, with `withSiblings`' recognisers
/// beside the deck's when `siblings`: whether it matched.
fn selfMatches(name: []const u8, siblings: bool) !bool {
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var strings: StrTable = .empty;
    defer strings.deinit(gpa);
    const path = try std.fmt.allocPrint(arena, "{s}/pdks/{s}", .{ paths.root, name });
    const text = try std.Io.Dir.cwd().readFileAlloc(testing.io, path, arena, .unlimited);
    var deck_diag: ingest.deck.Diag = .{};
    const dk = try ingest.deck.parseDeck(arena, gpa, text, try geom.Grid.init(1000), &strings, &deck_diag);
    try testing.expect(dk.devices.kind.len > 0);
    var alt: ingest.deck.DeviceRecognition = .{};
    if (siblings) alt = try withSiblings(arena, &dk.devices, &strings);
    const devices = if (siblings) &alt else &dk.devices;

    // Nets: each device's own, as many as its recogniser's positions.
    const first = try arena.alloc(u32, devices.kind.len + 1);
    first[0] = 0;
    for (0..devices.kind.len) |i| first[i + 1] = first[i] + devices.terminal_start[i + 1] - devices.terminal_start[i];
    const net_count = first[devices.kind.len];

    var table: topology.DeviceTable = .{};
    defer table.deinit(gpa);
    try layoutTable(devices, first, &table);
    var nets: topology.NetTable = .{};
    defer nets.deinit(gpa);
    try nets.net_start.appendNTimes(gpa, 0, net_count + 1);
    var ports: topology.PortTable = .{};
    defer ports.deinit(gpa);
    try lvs.internRuleIds(gpa, &strings);
    var layout: lvs.Graph = .{};
    defer layout.deinit(gpa);
    try lvs.fromLayoutInto(gpa, &nets, &table, &ports, &strings, null, &layout);

    var net_diag: ingest.netlist.Diagnostic = .{};
    var read = try ingest.netlist.readSpice(gpa, try referenceText(arena, devices, first, &strings), &strings, devices, &net_diag);
    defer read.deinit(gpa);
    const read_top = (try read.top(gpa)) orelse return error.TestNoTop;
    var flat = try ingest.netlist.flattenTop(gpa, &read, read_top, &strings, &net_diag);
    defer flat.deinit(gpa);
    const top = (try flat.top(gpa)) orelse return error.TestNoTop;
    var reference: lvs.Graph = .{};
    defer reference.deinit(gpa);
    try lvs.fromReferenceInto(gpa, &flat, top, &reference);
    try testing.expectEqual(layout.deviceCount(), reference.deviceCount());

    var traced: lvs.Traced = .{};
    defer traced.deinit(gpa);
    try lvs.compareTraced(gpa, &layout, &reference, .{ .param_tolerance = dk.lvs.default_tolerance orelse 0.02, .strings = &strings }, &dk.lvs, &traced);
    if (traced.verdict != .match) std.debug.print("{s} (siblings {}): its device mix compared with itself is {t}\n", .{ name, siblings, traced.verdict });
    return traced.verdict == .match;
}

// ---- tests ----

test "every shipped deck's device mix compared with itself matches" {
    // Oracle: metamorphic, from construct-from-answer: a circuit compared
    // with itself matches, whatever device families and models it mixes.
    // Each device is the deck's own recogniser, called as a PDK netlist
    // calls it, and again beside a sibling of each with the other count
    // of terminals (`withSiblings`). A comparison that decides per kind
    // what the layout extracts (an `nmos` with no bulk beside an `nmosb`
    // with one) fails on every deck's siblings; one that reads a card's
    // pins in another order than recognition writes them fails on the
    // deck as shipped.
    var names: std.ArrayList([]const u8) = .empty;
    defer names.deinit(gpa);
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    var dir = try std.Io.Dir.cwd().openDir(testing.io, try std.fmt.allocPrint(arena_state.allocator(), "{s}/pdks", .{paths.root}), .{ .iterate = true });
    defer dir.close(testing.io);
    var it = dir.iterate();
    while (try it.next(testing.io)) |e| if (e.kind == .file and std.mem.endsWith(u8, e.name, ".deck")) try names.append(gpa, try arena_state.allocator().dupe(u8, e.name));
    std.mem.sort([]const u8, names.items, {}, struct {
        fn less(_: void, a: []const u8, b: []const u8) bool {
            return std.mem.lessThan(u8, a, b);
        }
    }.less);
    try testing.expectEqual(shipped.len, names.items.len);
    for (shipped, names.items) |want, got| try testing.expectEqualStrings(want, got);
    var failed: std.ArrayList([]const u8) = .empty;
    defer failed.deinit(gpa);
    for (shipped) |name| {
        if (!try selfMatches(name, false)) try failed.append(gpa, name);
        if (!try selfMatches(name, true)) try failed.append(gpa, try std.fmt.allocPrint(arena_state.allocator(), "{s}+siblings", .{name}));
    }
    try testing.expectEqualStrings("", try std.mem.join(arena_state.allocator(), " ", failed.items));
}
