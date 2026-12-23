//! Hierarchical PEX (report ids P35, S02; catalog PEX-019) against the
//! flat run of the same layout.
//!
//! Contents:
//! - flat equality: the hierarchical netlist flattened by `reference`
//!   (written here, summing per pair of nodes) gives the flat run's
//!   elements per pair of nodes, at the nominal stack and every corner, with and without `pex_select`; and so does
//!   the run's own flat network
//! - the written hierarchical SPICE, flattened from its text, sums to
//!   the flat run's totals
//! - the replication relation: N placements of a context-free cell add N
//!   times its own elements and change nothing else
//! - a planted shape within the reach of one instance's net sends that
//!   net to the context
//! - conductors and cuts that are derived layers, on a deck written here
//!   and on the shipped sky130 deck; real cells on their shipped decks
//! - determinism over worker counts; the fallback to flat with its reason
//! - `pub const deck`, `pub fn runPex`, `pub fn expectFlatEqual`, `pub fn spiceOf`, `pub fn arrayOf` (`pub const Over`), `pub fn leaves` (`pub const Shape`, `pub const fed`), `pub fn wordsOf`, `pub fn spefOf`: shared

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const gpurify = @import("gpurify");
const testgen = @import("testgen");
const paths = @import("paths");
const gds = testgen.gds;
const extract = @import("extract");
const ParasiticNetwork = extract.network.ParasiticNetwork;
const gpa = testing.allocator;
const io = testing.io;

/// The closed-form deck of this file's layouts, every layer drawn.
pub const deck =
    \\grid 1nm
    \\extraction rcc coupling_halo 10
    \\layer met1 = gds(1, 0)
    \\layer via1 = gds(2, 0)
    \\layer met2 = gds(3, 0)
    \\connect conductors [met1, met2]
    \\connect touch_within_layer
    \\connect via via1 [met1, met2]
    \\connect label met1 names met1
    \\connect label met2 names met2
    \\pex met1 thickness 100nm height 1000nm sheet 0.1ohm dielectric 3.9 area_cap 30aF/um2 fringe_cap 40aF/um
    \\pex via1 thickness 100nm height 1100nm sheet 2ohm dielectric 3.9 area_cap 0aF/um2 fringe_cap 0aF/um
    \\pex met2 thickness 100nm height 2000nm sheet 0.05ohm dielectric 3.9 area_cap 20aF/um2 fringe_cap 30aF/um
    \\
;

/// A leaf whose port net has a region of its own in each placement: a met1
/// wire 300 above an internal one, fed by a via from the met2 tab.
pub const fed: gds.Structure = .{ .name = "leaf", .rects = &.{
    .{ 1, 0, .{ 0, 0, 2000, 200 } },
    .{ 1, 0, .{ 0, 500, 2000, 700 } },
    .{ 2, 0, .{ 1550, 550, 1650, 650 } },
    .{ 3, 0, .{ 1500, 480, 1700, 3000 } },
} };

/// What a top cell draws over the cells it places.
pub const Over = struct { rects: @FieldType(gds.Structure, "rects") = &.{}, texts: @FieldType(gds.Structure, "texts") = &.{} };

/// What a layout places: `cols` leaves 5000 apart joined by a met2 rail
/// along their tabs (or `cols` isolated ones), a turned leaf, a labelled
/// wire far off, and `plant` a top shape 400 right of instance 0's
/// lower wire.
pub const Shape = struct { cols: u16 = 4, joined: bool = true, turned: bool = true, plant: bool = false, cell: gds.Structure = leaf };

/// The leaf: two met1 wires 300 apart (internal nets), a third joined
/// by a via to a met2 strap over both (internal too), and a met2 tab at
/// its top edge that the top's rail joins (a port).
const leaf: gds.Structure = .{ .name = "leaf", .rects = &.{
    .{ 1, 0, .{ 0, 0, 2000, 200 } },
    .{ 1, 0, .{ 0, 500, 2000, 700 } },
    .{ 1, 0, .{ 0, 1000, 400, 1200 } },
    .{ 2, 0, .{ 100, 1050, 300, 1150 } },
    .{ 3, 0, .{ 100, -200, 300, 1250 } },
    .{ 3, 0, .{ 1500, 300, 1700, 3000 } },
} };

/// A flat node: its net and its place among the net's nodes, the net's
/// regions in order. Ground is `none` twice.
const Node = [2]u32;

/// A network's sums per pair of flat nodes, keyed `(kind, low, high)`.
const Sums = std.AutoArrayHashMapUnmanaged([5]u32, f64);
const none = std.math.maxInt(u32);

const Totals = struct { r: f64, c: f64, calls: usize };

/// One PEX-only run, flat or hierarchical, on `threads` workers. A `text`
/// that names a shipped deck is that deck.
pub fn runPex(a: Allocator, bytes: []const u8, text: []const u8, hierarchical: bool, threads: u16) !gpurify.Run {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "t.gds", .data = bytes });
    const shipped = std.mem.findScalar(u8, text, '\n') == null;
    if (!shipped) try tmp.dir.writeFile(io, .{ .sub_path = "t.deck", .data = text });
    var diag: gpurify.RunDiagnostic = .{};
    const options: gpurify.RunOptions = .{ .checks = .{ .pex = true }, .pex_hierarchical = hierarchical, .device = .{ .backend = .cpu, .min_work = .never, .threads = threads } };
    return gpurify.run(gpa, a, io, tmp.dir, .{ .layout = "t.gds", .deck = if (shipped) text else "t.deck" }, options, &gpurify.pdks.decks, &diag);
}

/// The hierarchical run's netlist, flattened by `reference`, and its own
/// flat network equal the flat run's, at every stack.
pub fn expectFlatEqual(a: Allocator, flat: *const gpurify.Run, hier: *const gpurify.Run) !void {
    const hp = &(hier.outputs.pex_hier orelse return error.TestUnexpectedFlat);
    try testing.expectEqual(flat.outputs.corners.items.len + 1, hp.top.len);
    for (0..hp.top.len) |s| {
        const want = try sumsOf(a, if (s == 0) &flat.outputs.parasitics.? else &flat.outputs.corners.items[s - 1].network);
        try expectSums(&want, &try reference(a, hp, s), 1e-9);
        const own = if (s == 0) &hier.outputs.parasitics.? else &hier.outputs.corners.items[s - 1].network;
        try expectSums(&want, &try sumsOf(a, own), 1e-9);
    }
}

/// A hierarchical run's SPICE netlist.
pub fn spiceOf(a: Allocator, hier: *const gpurify.Run) ![]const u8 {
    var plan: gpurify.@"export".hier_spef.Plan = .{};
    try gpurify.hier_pex.planInto(a, &hier.loaded, &hier.extracted, &hier.outputs, &plan);
    var cards: gpurify.hier_pex.cards.Cards = .{};
    var why: []const u8 = "";
    try gpurify.hier_pex.cards.cardsInto(a, &hier.loaded, &hier.extracted, &hier.outputs, &cards, &why);
    const head: gpurify.@"export".Header = .{ .tool_version = "0.1.0", .deck_path = "t.deck", .layout_path = "t.gds" };
    var out: std.Io.Writer.Allocating = .init(a);
    var diag: gpurify.@"export".Diagnostic = .{};
    try gpurify.@"export".hier_netlist.writeHierNetlist(&out.writer, a, &hier.outputs.pex_hier.?, &plan, &cards, .spice, &head, &diag);
    return out.written();
}

/// A hierarchical run's SPEF.
pub fn spefOf(a: Allocator, hier: *const gpurify.Run) ![]const u8 {
    var plan: gpurify.@"export".hier_spef.Plan = .{};
    try gpurify.hier_pex.planInto(a, &hier.loaded, &hier.extracted, &hier.outputs, &plan);
    var cards: gpurify.hier_pex.cards.Cards = .{};
    var why: []const u8 = "";
    try gpurify.hier_pex.cards.cardsInto(a, &hier.loaded, &hier.extracted, &hier.outputs, &cards, &why);
    const head: gpurify.@"export".Header = .{ .tool_version = "0.1.0", .deck_path = "t.deck", .layout_path = "t.gds" };
    var out: std.Io.Writer.Allocating = .init(a);
    var diag: gpurify.@"export".Diagnostic = .{};
    const flat = [1]ParasiticNetwork{hier.outputs.parasitics.?};
    try gpurify.@"export".hier_spef.writeHierSpef(&out.writer, a, &hier.outputs.pex_hier.?, &flat, &plan, &cards, &hier.extracted.ports, &head, &diag);
    return out.written();
}

/// The library at `tests/fixtures/pdk_cells/<path>` with a top that places
/// its cell `name` 2 x 2 at `pitch`, under `over`.
pub fn arrayOf(a: Allocator, path: []const u8, name: []const u8, pitch: [2]i32, over: Over) ![]const u8 {
    const full = try std.fmt.allocPrint(a, "{s}/tests/fixtures/pdk_cells/{s}", .{ paths.root, path });
    const cell = try std.Io.Dir.cwd().readFileAlloc(io, full, a, .limited(1 << 22));
    var ours: std.ArrayList(u8) = .empty;
    const refs = [_]gds.Placement{.{ .cell = name, .array = .{ .cols = 2, .rows = 2, .col_step = .{ pitch[0], 0 }, .row_step = .{ 0, pitch[1] } } }};
    try gds.writeLibrary(a, &.{.{ .name = "top", .refs = &refs, .rects = over.rects, .texts = over.texts }}, &ours);
    // Records are a big-endian length, a type and their data: the cell's
    // file up to its ENDLIB, then our library from its first BGNSTR.
    const end = try recordOf(cell, 0x0400);
    const start = try recordOf(ours.items, 0x0502);
    return std.mem.concat(a, u8, &.{ cell[0..end], ours.items[start..] });
}

/// `text`'s first line opening with `start`, its words after it.
pub fn wordsOf(a: Allocator, text: []const u8, start: []const u8) ![]const []const u8 {
    var lines = std.mem.tokenizeScalar(u8, text, '\n');
    while (lines.next()) |line| if (std.mem.startsWith(u8, line, start)) {
        var out: std.ArrayList([]const u8) = .empty;
        var words = std.mem.tokenizeScalar(u8, line[start.len..], ' ');
        while (words.next()) |word| try out.append(a, word);
        return out.items;
    };
    return error.TestExpectedEqual;
}

/// The layout `s` describes (`Shape`).
pub fn leaves(a: Allocator, s: Shape) ![]const u8 {
    var rects: std.ArrayList(struct { u16, u16, [4]i32 }) = .empty;
    var texts: std.ArrayList(struct { u16, u16, i32, i32, []const u8 }) = .empty;
    var refs: std.ArrayList(gds.Placement) = .empty;
    try refs.append(a, .{ .cell = "leaf", .array = .{ .cols = s.cols, .rows = 1, .col_step = .{ 5000, 0 }, .row_step = .{ 0, 0 } } });
    if (s.joined) {
        try rects.append(a, .{ 3, 0, .{ 1500, 3000, 5000 * @as(i32, s.cols), 3200 } });
        try texts.append(a, .{ 3, 0, 1600, 3100, "VDD" });
    }
    if (s.turned) try refs.append(a, .{ .cell = "leaf", .quarter_turns = 1, .at = .{ -3000, 10000 } });
    try rects.append(a, .{ 1, 0, .{ 0, -5000, 9000, -4800 } });
    try texts.append(a, .{ 1, 0, 100, -4900, "SIG" });
    if (s.plant) {
        try rects.append(a, .{ 1, 0, .{ 2400, 0, 2600, 200 } });
        try texts.append(a, .{ 1, 0, 2500, 100, "PLANT" });
    }
    const top: gds.Structure = .{ .name = "top", .rects = rects.items, .refs = refs.items, .texts = texts.items };
    var out: std.ArrayList(u8) = .empty;
    try gds.writeLibrary(a, &.{ s.cell, top }, &out);
    return out.items;
}

// ---- private ----

/// Where the first record of type `kind` starts.
fn recordOf(bytes: []const u8, kind: u16) !usize {
    var at: usize = 0;
    while (at + 4 <= bytes.len) {
        if (std.mem.readInt(u16, bytes[at + 2 ..][0..2], .big) == kind) return at;
        at += @max(4, std.mem.readInt(u16, bytes[at..][0..2], .big));
    }
    return error.TestUnexpectedResult;
}

fn add(a: Allocator, sums: *Sums, kind: extract.network.Kind, x: Node, y: Node, value: f64) !void {
    const swap = x[0] > y[0] or (x[0] == y[0] and x[1] > y[1]);
    const lo, const hi = if (swap) .{ y, x } else .{ x, y };
    const got = try sums.getOrPut(a, .{ @backingInt(kind), lo[0], lo[1], hi[0], hi[1] });
    if (!got.found_existing) got.value_ptr.* = 0;
    got.value_ptr.* += value;
}

/// Node `k` of `n` as its net and its place there.
fn nodeAt(n: *const ParasiticNetwork, k: extract.network.NodeId) Node {
    if (k == .ground) return .{ none, none };
    const at = @backingInt(k);
    var first = at;
    while (first > 0 and n.node_net.items[first - 1] == n.node_net.items[at]) first -= 1;
    return .{ n.node_net.items[at], at - first };
}

fn sumsOf(a: Allocator, n: *const ParasiticNetwork) !Sums {
    var sums: Sums = .empty;
    for (n.from.items, n.to.items, n.kind.items, n.value.items) |f, t, k, v| try add(a, &sums, k, nodeAt(n, f), nodeAt(n, t), v);
    return sums;
}

/// The reference flattener: every master element at each instance, its
/// internal nodes the flat net's own, its ports the nodes met, and the
/// context's elements, summed.
fn reference(a: Allocator, hp: *const gpurify.hier_pex.HierPex, stack: usize) !Sums {
    var sums = try sumsOf(a, &hp.top[stack]);
    for (hp.inst_master, 0..) |m, i| {
        const nets = hp.class_net[hp.inst_first[i]..hp.inst_first[i + 1]];
        const met = hp.class_at[hp.inst_first[i]..hp.inst_first[i + 1]];
        const n = &hp.masters[m].networks[stack];
        for (n.from.items, n.to.items, n.kind.items, n.value.items) |f, t, k, v| {
            var ends: [2]Node = .{ nodeAt(n, f), nodeAt(n, t) };
            for (&ends) |*e| if (e[0] != none) {
                const at = if (hp.masters[m].role[e[0]] == .port) met[e[0]] else e[1];
                e.* = .{ nets[e[0]], at };
            };
            try add(a, &sums, k, ends[0], ends[1], v);
        }
    }
    return sums;
}

/// Every key of `want` in `got` at the same value to `rel`, and no other.
fn expectSums(want: *const Sums, got: *const Sums, rel: f64) !void {
    var missing: usize = 0;
    for (want.keys(), want.values()) |key, v| {
        const g = got.get(key) orelse {
            std.debug.print("missing kind and nodes {any}: {e}\n", .{ key, v });
            missing += 1;
            continue;
        };
        if (@abs(g - v) > rel * @max(@abs(v), 1e-12)) {
            std.debug.print("kind and nodes {any}: flat {e}, hierarchical {e}\n", .{ key, v, g });
            return error.TestExpectedEqual;
        }
    }
    try testing.expectEqual(@as(usize, 0), missing);
    try testing.expectEqual(want.count(), got.count());
}

/// The SPICE text's R and C cards summed over the top subcircuit with
/// every `X` call expanded once into its master's cards.
fn spiceTotals(a: Allocator, text: []const u8) !Totals {
    var per: std.StringArrayHashMapUnmanaged([2]f64) = .empty;
    var calls: std.ArrayList([]const u8) = .empty;
    var current: ?[]const u8 = null;
    var top: [2]f64 = .{ 0, 0 };
    var lines = std.mem.tokenizeScalar(u8, text, '\n');
    var last: []const u8 = "";
    while (lines.next()) |line| {
        var words = std.mem.tokenizeScalar(u8, line, ' ');
        const first = words.next() orelse continue;
        if (std.mem.eql(u8, first, ".subckt")) {
            current = words.next();
            last = current.?;
            try per.put(a, current.?, .{ 0, 0 });
            continue;
        }
        if (std.mem.eql(u8, first, ".ends")) {
            current = null;
            continue;
        }
        const name = current orelse continue;
        var fields: std.ArrayList([]const u8) = .empty;
        while (words.next()) |w| try fields.append(a, w);
        if (first[0] == 'X') {
            try calls.append(a, fields.items[fields.items.len - 1]);
            continue;
        }
        if (first[0] != 'R' and first[0] != 'C') continue;
        const raw = fields.items[2];
        const v = try std.fmt.parseFloat(f64, if (raw[raw.len - 1] == 'f') raw[0 .. raw.len - 1] else raw);
        per.getPtr(name).?[@intFromBool(first[0] == 'C')] += v;
    }
    top = per.get(last).?;
    for (calls.items) |m| {
        const s = per.get(m).?;
        top[0] += s[0];
        top[1] += s[1];
    }
    return .{ .r = top[0], .c = top[1], .calls = calls.items.len };
}

// ---- tests ----

test "the hierarchical netlist flattened gives the flat run's R per net and C per net pair" {
    // Oracle: the flat run of the same layout (load flattens it), which
    // never sees a cell, against `reference`, which sums the masters at
    // their instances with no code of the hierarchical path. Its own flat
    // network is checked the same way. Not vacuous: two masters (a leaf
    // and the turned leaf), internal nets in each, and the rail a port.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const bytes = try leaves(a, .{});
    const flat = try runPex(a, bytes, deck, false, 1);
    const hier = try runPex(a, bytes, deck, true, 1);
    if (hier.outputs.pex_flat_because) |why| std.debug.print("flat because {s}\n", .{why});
    try expectFlatEqual(a, &flat, &hier);
    const t = hier.outputs.pex_trace;
    try testing.expectEqual(@as(u32, 2), t.masters);
    try testing.expectEqual(@as(u32, 5), t.instances);
    // Three internal nets in each joined leaf, four in the turned one.
    try testing.expectEqual(@as(u32, 4 * 3 + 4), t.internal_nets);
    var ports: usize = 0;
    for (hier.outputs.pex_hier.?.masters) |m| for (m.role) |r| {
        ports += @intFromBool(r == .port);
    };
    try testing.expect(ports >= 1);
}

test "an instance's coupling lands on the region of the boundary net it faces" {
    // Oracle: the flat run, node by node, and a hand count. The rail's net
    // has one met1 region per joined leaf before its met2 one, and each
    // leaf's internal wire couples to its own: four different nodes met.
    // The met2 one, the fifth, stands over the last 20 nm of the gap
    // between the two wires, so each internal wire's fringe meets it too,
    // by 0.940 aF (the forms on this leaf, worked outside the Zig). It is
    // the net's port, so SPEF writes it as the bare name.
    // The top's SPEF couples each to that instance's wire, so its total
    // for the rail is the flat file's, and the rail is a net of no other
    // document.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const bytes = try leaves(a, .{ .cell = fed, .turned = false });
    const flat = try runPex(a, bytes, deck, false, 1);
    const hier = try runPex(a, bytes, deck, true, 1);
    if (hier.outputs.pex_flat_because) |why| std.debug.print("flat because {s}\n", .{why});
    try expectFlatEqual(a, &flat, &hier);
    try testing.expectEqual(@as(u32, 4), hier.outputs.pex_trace.internal_nets);
    const hp = &hier.outputs.pex_hier.?;
    var met: std.ArrayList(u32) = .empty;
    for (hp.inst_first[0..4]) |first| for (hp.masters[0].role, 0..) |r, c| {
        if (r == .port) try met.append(a, hp.class_at[first + c]);
    };
    std.mem.sort(u32, met.items, {}, std.sort.asc(u32));
    try testing.expectEqualSlices(u32, &.{ 0, 1, 2, 3, 4, 4, 4, 4 }, met.items);
    const text = try spefOf(a, &hier);
    for (0..4) |i| {
        const coupling = try std.fmt.allocPrint(a, " VDD:{d} X{d}/n0:0 ", .{ met.items[i], i });
        try testing.expectEqual(1, std.mem.count(u8, text, coupling));
        try testing.expectEqual(1, std.mem.count(u8, text, try std.fmt.allocPrint(a, " VDD X{d}/n0:0 0.000940\n", .{i})));
    }
    var totals: std.ArrayList(f64) = .empty;
    try flat.outputs.parasitics.?.capacitancePerNetInto(a, &totals);
    const rail = @backingInt(flat.extracted.ports.netOf(flat.loaded.strings.get("VDD").?).?);
    try testing.expectEqual(1, std.mem.count(u8, text, try std.fmt.allocPrint(a, "*D_NET VDD {d:.6}\n", .{totals.items[rail]})));
    try testing.expectEqual(0, std.mem.count(u8, text, "*D_NET p"));
}

test "corners and pex_select hold the flat equality" {
    // Oracle: as above, at each corner's stack and with the selection the
    // flat run makes (couplings to dropped nets grounded on the kept end).
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const bytes = try leaves(a, .{});
    const corners = "corner cworst met1 thickness 110nm dielectric 4.2\ncorner rcbest met2 sheet 0.04ohm height 1900nm\n";
    const cc = try std.mem.replaceOwned(u8, a, deck, "extraction rcc", "extraction cc");
    for ([_][2][]const u8{ .{ deck, corners }, .{ deck, "pex_select nets \"VDD\" \"SIG\"\n" }, .{ cc, "" } }) |pair| {
        const text = try std.mem.concat(a, u8, &pair);
        const flat = try runPex(a, bytes, text, false, 1);
        const hier = try runPex(a, bytes, text, true, 1);
        if (hier.outputs.pex_flat_because) |why| std.debug.print("flat because {s}\n", .{why});
        try expectFlatEqual(a, &flat, &hier);
    }
}

test "a planted shape within the reach of one instance's net sends it to the context" {
    // Oracle: the module rule on a hand-placed shape. A top wire 400 right
    // of instance 0's lower wire is inside the coupling reach (10 times
    // 100 nm): that net is no longer the master's at every instance, so
    // the lower wire's class leaves every instance
    // nets), and so does the upper wire, whose box is within the reach
    // too; the flat equality still holds.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const bytes = try leaves(a, .{ .plant = true, .turned = false });
    const flat = try runPex(a, bytes, deck, false, 1);
    const hier = try runPex(a, bytes, deck, true, 1);
    try expectFlatEqual(a, &flat, &hier);
    try testing.expectEqual(@as(u32, 4 * 1), hier.outputs.pex_trace.internal_nets);
    const clean = try runPex(a, try leaves(a, .{ .turned = false }), deck, true, 1);
    try testing.expectEqual(@as(u32, 4 * 3), clean.outputs.pex_trace.internal_nets);
}

test "derived conductors and cuts are owned by shape" {
    // Oracle: the flat run, and a hand count. Every read layer is a
    // boolean, so no polygon is the hierarchy's ring for ring. The rail
    // and the joined leaves' tabs merge into one met2 comb, the top's, whose
    // box covers every leaf: its rectangles cross the upper wire and pass
    // 100 nm from the lower one, inside the reach of 1 um, and 1.1 um from
    // the strap's net, outside it. So in a joined leaf that net alone stays
    // internal (1 x 4); the turned leaf keeps its four.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var text: []const u8 = deck;
    for ([_][2][]const u8{ .{ "met1", "1" }, .{ "via1", "2" }, .{ "met2", "3" } }) |l| {
        const old = try std.fmt.allocPrint(a, "layer {s} = gds({s}, 0)", .{ l[0], l[1] });
        const new = try std.fmt.allocPrint(a, "layer {s}_d = gds({s}, 0)", .{ l[0], l[1] });
        text = try std.mem.replaceOwned(u8, a, text, old, new);
    }
    // A label layer is a drawn one.
    text = try std.mem.replaceOwned(u8, a, text, "label met", "label_met");
    for ([_][]const u8{ "1", "2" }) |n| text = try std.mem.replaceOwned(u8, a, text, try std.mem.concat(a, u8, &.{ "label_met", n }), try std.mem.concat(a, u8, &.{ "label met", n, "_d" }));
    text = try std.mem.replaceOwned(u8, a, text, "connect conductors", "layer res = gds(4, 0)\nlayer met1 = met1_d not res\nlayer via1 = via1_d not res\nlayer met2 = met2_d not res\nconnect conductors");
    const bytes = try leaves(a, .{});
    const flat = try runPex(a, bytes, text, false, 1);
    const hier = try runPex(a, bytes, text, true, 1);
    if (hier.outputs.pex_flat_because) |why| std.debug.print("flat because {s}\n", .{why});
    try expectFlatEqual(a, &flat, &hier);
    try testing.expectEqual(@as(u32, 2), hier.outputs.pex_trace.masters);
    try testing.expectEqual(@as(u32, 4 * 1 + 4), hier.outputs.pex_trace.internal_nets);
}

test "the shipped sky130 deck extracts a placed transistor once" {
    // Oracle: the flat run, and a hand count. One NMOS (gate poly, two
    // contacted diffusions, the source up to met1) placed 4 times, 20 um
    // apart: past li1 and met1's coupling reach, so the source, drain and
    // gate of each are internal; the substrate net joins all four.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const nfet: gds.Structure = .{ .name = "nfet", .rects = &.{
        .{ 65, 20, .{ 0, 0, 1000, 420 } },
        .{ 66, 20, .{ 400, -300, 550, 720 } },
        .{ 93, 44, .{ -125, -125, 1125, 545 } },
        .{ 66, 44, .{ 100, 125, 270, 295 } },
        .{ 66, 44, .{ 700, 125, 870, 295 } },
        .{ 67, 20, .{ 50, 45, 320, 375 } },
        .{ 67, 20, .{ 650, 45, 920, 375 } },
        .{ 67, 44, .{ 100, 125, 270, 295 } },
        .{ 68, 20, .{ 40, 65, 330, 1500 } },
    } };
    const top: gds.Structure = .{ .name = "top", .refs = &.{
        .{ .cell = "nfet", .array = .{ .cols = 4, .rows = 1, .col_step = .{ 20000, 0 }, .row_step = .{ 0, 0 } } },
    } };
    var bytes: std.ArrayList(u8) = .empty;
    try gds.writeLibrary(a, &.{ nfet, top }, &bytes);
    const flat = try runPex(a, bytes.items, "sky130", false, 1);
    const hier = try runPex(a, bytes.items, "sky130", true, 1);
    if (hier.outputs.pex_flat_because) |why| std.debug.print("flat because {s}\n", .{why});
    try testing.expect(flat.outputs.parasitics.?.elementCount() > 4 * 3);
    try expectFlatEqual(a, &flat, &hier);
    try testing.expectEqual(@as(u32, 1), hier.outputs.pex_trace.masters);
    try testing.expectEqual(@as(u32, 4 * 3), hier.outputs.pex_trace.internal_nets);

    // The SPICE netlist, against the flat run's own cards: the transistor
    // once, in its cell, with the flat card's model and sizes; drain, gate
    // and source on nodes the cell's elements use, the bulk on a pin each
    // of the four calls ties to the one substrate net.
    const text = try spiceOf(a, &hier);
    var s: gpurify.@"export".subckt.Subckt = .{};
    var why: []const u8 = "";
    try gpurify.subckt_build.buildInto(a, &flat.loaded, &flat.extracted, &flat.outputs, "top.gds", &flat.outputs.parasitics.?, &s, &why);
    try testing.expectEqual(@as(usize, 4), s.deviceCount());
    var sizes: std.Io.Writer.Allocating = .init(a);
    try gpurify.@"export".subckt.writeParams(&sizes.writer, &s, 0);
    const card = try wordsOf(a, text, "XM0 ");
    try testing.expectEqual(@as(usize, 1), std.mem.count(u8, text, "\nXM"));
    try testing.expectEqualStrings(s.device_model.items[0], card[4]);
    try testing.expectEqualStrings(std.mem.trimStart(u8, sizes.written(), " "), try std.mem.join(a, " ", card[5..]));
    for (card[0..3]) |node| try testing.expect(std.mem.count(u8, text, try std.fmt.allocPrint(a, " {s} ", .{node})) >= 2);
    const pins = try wordsOf(a, text, ".subckt nfet ");
    try testing.expectEqualStrings(pins[pins.len - 1], card[3]);
    const call = try wordsOf(a, text, "X0 ");
    for ([_][]const u8{ "X1 ", "X2 ", "X3 " }) |x| try testing.expectEqualDeep(call, try wordsOf(a, text, x));
    try testing.expectEqual(pins.len + 1, call.len);
}

test "real PDK cells on their shipped decks give the flat network" {
    // Oracle: the flat run, node by node, on cells and decks no code here
    // drew: a flip-flop abutted, whose rails and wells merge across the
    // cells, then cells far apart, where the hierarchical SPICE holds each
    // of their transistors once. The abutted cells keep no net internal, by
    // hand: they are 2.72 um high between two met1 rails that all of them
    // share, and met1 reaches ten times 0.36 um.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const flop = "sky130_fd_sc_hd__dfxtp_1";
    const cases = [_]struct { []const u8, []const u8, []const u8, [2]i32 }{
        .{ "sky130", "sky130/" ++ flop ++ ".gds", flop, .{ 7360, 5440 } },
        .{ "ihp_sg13g2", "ihp_sg13g2/sg13g2_nand2_1.gds", "sg13g2_nand2_1", .{ 20000, 20000 } },
        .{ "gf180mcu", "gf180mcu/gf180mcu_fd_sc_mcu7t5v0__nand2_1.gds", "gf180mcu_fd_sc_mcu7t5v0__nand2_1", .{ 20000, 20000 } },
        .{ "sky130", "sky130/" ++ flop ++ ".gds", flop, .{ 20000, 20000 } },
    };
    for (cases, 0..) |c, k| {
        const bytes = try arrayOf(a, c[1], c[2], c[3], .{});
        const flat = try runPex(a, bytes, c[0], false, 1);
        const hier = try runPex(a, bytes, c[0], true, 1);
        if (hier.outputs.pex_flat_because) |why| std.debug.print("{s}: flat because {s}\n", .{ c[0], why });
        try expectFlatEqual(a, &flat, &hier);
        try testing.expectEqual(k != 0, hier.outputs.pex_trace.internal_nets > 0);
        if (k == 0) continue;
        const cards = std.mem.count(u8, try spiceOf(a, &hier), "\nXM");
        try testing.expectEqual(flat.extracted.devices.len(), 4 * cards);
    }
}

test "N placements of a context-free cell add N times its elements and change nothing else" {
    // Oracle: a metamorphic relation over flat runs only, which the
    // hierarchical path must also hold: the leaf alone has E elements and
    // four nets; N isolated copies beside a labelled wire have the
    // wire's elements plus N E, on both paths, and the masters hold E.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var alone: std.ArrayList(u8) = .empty;
    try gds.writeLibrary(a, &.{leaf}, &alone);
    const e = (try runPex(a, alone.items, deck, false, 1)).outputs.parasitics.?.elementCount();
    try testing.expect(e > 3);
    var base: ?usize = null;
    for ([_]u16{ 1, 3, 7 }) |n| {
        const bytes = try leaves(a, .{ .cols = n, .joined = false, .turned = false });
        const flat = try runPex(a, bytes, deck, false, 1);
        const hier = try runPex(a, bytes, deck, true, 1);
        const count = flat.outputs.parasitics.?.elementCount();
        if (base == null) base = count - e;
        try testing.expectEqual(base.? + n * e, count);
        try testing.expectEqual(count, hier.outputs.parasitics.?.elementCount());
        const hp = &hier.outputs.pex_hier.?;
        try testing.expectEqual(e, hp.masters[0].networks[0].elementCount());
        try testing.expectEqual(@as(u32, 4) * n, hier.outputs.pex_trace.internal_nets);
        try expectFlatEqual(a, &flat, &hier);
    }
}

test "the written hierarchical SPICE, flattened from its text, sums to the flat run" {
    // Oracle: a text flattener written here (each `X` call expanded, its
    // ports on the call's nodes) summing every R and C card, against the
    // flat run's network; the tolerance is the six decimals each card
    // prints. And the same bytes from 1 and 4 workers.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const bytes = try leaves(a, .{});
    const flat = try runPex(a, bytes, deck, false, 1);
    var texts: [2][]const u8 = undefined;
    for (&texts, [_]u16{ 1, 4 }) |*t, threads| {
        const hier = try runPex(a, bytes, deck, true, threads);
        const spef = try spefOf(a, &hier);
        try testing.expectEqual(@as(usize, 3), std.mem.count(u8, spef, "*SPEF "));
        try testing.expect(std.mem.find(u8, spef, "*DEFINE X4 \"leaf_R90\"") != null);
        t.* = try std.mem.concat(a, u8, &.{ try spiceOf(a, &hier), spef });
    }
    try testing.expectEqualStrings(texts[0], texts[1]);
    var want: [2]f64 = .{ 0, 0 };
    const n = &flat.outputs.parasitics.?;
    for (n.kind.items, n.value.items) |k, v| switch (k) {
        .resistance => want[0] += v,
        .ground_cap, .coupling_cap => want[1] += v,
        else => {},
    };
    const got = try spiceTotals(a, texts[0]);
    try testing.expectApproxEqAbs(want[0], got.r, 1e-6 * @as(f64, @floatFromInt(n.elementCount())));
    try testing.expectApproxEqAbs(want[1], got.c, 1e-6 * @as(f64, @floatFromInt(n.elementCount())));
    try testing.expect(got.calls == 5);
}

test "a deck line no route bounds sends the run flat and says why" {
    // Oracle: the flat run's network, exactly, and the reason named.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const bytes = try leaves(a, .{});
    const text = try std.mem.concat(a, u8, &.{ deck, "pex_reduce series\n" });
    const flat = try runPex(a, bytes, text, false, 1);
    const hier = try runPex(a, bytes, text, true, 1);
    try testing.expectEqualStrings("`pex_reduce` rewrites the whole network", hier.outputs.pex_flat_because.?);
    try testing.expectEqual(null, hier.outputs.pex_hier);
    try testing.expectEqualSlices(f64, flat.outputs.parasitics.?.value.items, hier.outputs.parasitics.?.value.items);
}
