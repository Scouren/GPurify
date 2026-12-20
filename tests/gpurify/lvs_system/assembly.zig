//! 3D assemblies (gap report L10, catalog LVS-073): dies bonded through
//! bumps of any outline, through an interposer's routing and through a
//! middle die's TSVs, each fixture's joined nets worked by hand into its
//! system netlist; and the flat equivalence, the same assembly drawn as one
//! layout giving the same circuit. Grids, boundaries, symmetries and
//! refusals are assembly_edges.zig.
//!
//! Contents:
//! - `pub const Pad = struct`, `pub fn padded(arena, c, pads, k) !Layout`, `pub fn scaled(arena, layout, k) !Layout`
//! - `pub fn octagon(k: i64) []const [2]i64`, `pub fn withTsv(arena, system, die) ![]const u8`
//! - `pub fn subjects(r: *const Ran) ![]const []const u8`, `pub fn ruleNames(r: *const Ran) ![]const []const u8`
//! - `pub fn stack(arena, place, tsv) !struct { []DieSpec, []const u8, []const u8 }`

const std = @import("std");
const Allocator = std.mem.Allocator;
const testing = std.testing;
const geom = @import("geom");
const check = @import("check");
const lvs = check.lvs;
const Measurement = check.report.Measurement;
const gpurify = @import("gpurify");
const harness = @import("../harness.zig");
const Layout = harness.Layout;
const circuit = @import("../lvs_circuit.zig");
const Circuit = circuit.Circuit;
const Dev = circuit.Dev;
const sys = @import("root.zig");
const Place = sys.Place;
const DieSpec = sys.DieSpec;
const Ran = sys.Ran;
const Row = sys.Row;
const slotCentre = sys.slotCentre;
const gpa = testing.allocator;

/// A bump of a test die: its net and slot, its face layer and the cut
/// joining it to met1, and its outline in die units from the slot's lower
/// left corner (null: the slot's 200 nm square).
pub const Pad = struct { net: usize, slot: usize, face: []const u8 = "bump", cut: []const u8 = "vbump", outline: ?[]const [2]i64 = null };

/// `XB` reflected face down, turned a quarter, and moved off the origin.
const flip: Place = .{ .mirror = true, .turns = 1, .dx = 7000, .dy = -3000 };

/// `c` drawn with `pads`, as `sys.dieLayout` draws bumps, every coordinate
/// times `k` (a die on `k` thousand units per µm, the same in nanometres),
/// then each pad's outline added in those units.
pub fn padded(arena: Allocator, c: *const Circuit, pads: []const Pad, k: i64) !Layout {
    var nm = try circuit.draw(arena, c);
    for (pads) |p| {
        const x = slotCentre(p.slot)[0] - 100;
        const t = circuit.track(p.net);
        try nm.rect(arena, "met2", -1000, t, x + 200, t + 200);
        try nm.rect(arena, "via1", x, t, x + 200, t + 200);
        try nm.rect(arena, "met1", x, 0, x + 200, t + 200);
        try nm.rect(arena, p.cut, x, 0, x + 200, 200);
    }
    var out = try scaled(arena, &nm, k);
    for (pads) |p| {
        const x = k * (slotCentre(p.slot)[0] - 100);
        const square = [4][2]i64{ .{ 0, 0 }, .{ 200 * k, 0 }, .{ 200 * k, 200 * k }, .{ 0, 200 * k } };
        const outline: []const [2]i64 = p.outline orelse &square;
        const points = try arena.alloc([2]i64, outline.len);
        for (points, outline) |*q, o| q.* = .{ x + o[0], o[1] };
        try out.polygon(arena, p.face, points);
    }
    return out;
}

/// A flat layout with every coordinate times `k`.
pub fn scaled(arena: Allocator, layout: *const Layout, k: i64) !Layout {
    std.debug.assert(layout.cells.items.len == 0 and layout.instances.items.len == 0);
    var out: Layout = .{};
    for (layout.shapes.items) |sh| {
        const points = try arena.alloc([2]i64, sh.points.len);
        for (points, sh.points) |*q, p| q.* = .{ k * p[0], k * p[1] };
        try out.shapes.append(arena, .{ .layer = sh.layer, .points = points });
    }
    for (layout.labels.items) |t| try out.label(arena, t.layer, k * t.x, k * t.y, t.text);
    return out;
}

/// The octagon inscribed in a slot's 200 nm square, its corners cut 60 nm
/// back, in units of a die on `k` thousand per µm.
pub fn octagon(k: i64) []const [2]i64 {
    return switch (k) {
        inline 1...6 => |c| &[8][2]i64{ .{ 60 * c, 0 }, .{ 140 * c, 0 }, .{ 200 * c, 60 * c }, .{ 200 * c, 140 * c }, .{ 140 * c, 200 * c }, .{ 60 * c, 200 * c }, .{ 0, 140 * c }, .{ 0, 60 * c } },
        else => unreachable, // the fixtures' grids
    };
}

/// `system` with die `die`'s TSV: layer `tsv` joining `met1` to `bbump`.
pub fn withTsv(arena: Allocator, system: []const u8, die: []const u8) ![]const u8 {
    const at = try std.fmt.allocPrint(arena, "\"name\": \"{s}\", ", .{die});
    const with = try std.fmt.allocPrint(arena, "{s}\"tsv\": {{ \"layer\": \"tsv\", \"front\": \"met1\", \"back\": \"bbump\" }}, ", .{at});
    std.debug.assert(std.mem.count(u8, system, at) == 1);
    return std.mem.replaceOwned(u8, arena, system, at, with);
}

/// Every row's rule and subject, `rule subject`, sorted; rows with no
/// subject are left out.
pub fn subjects(r: *const Ran) ![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    const v = &r.outputs.violations;
    for (0..v.len()) |i| if (v.subjectOf(@intCast(i))) |s| {
        try out.append(r.arena, try std.fmt.allocPrint(r.arena, "{s} {s}", .{ r.strings.resolve(v.rule.items[i]), r.strings.resolve(s.name) }));
    };
    std.mem.sort([]const u8, out.items, {}, lessText);
    return out.items;
}

/// Every row's rule, sorted.
pub fn ruleNames(r: *const Ran) ![]const []const u8 {
    const rows = try r.rows();
    const out = try r.arena.alloc([]const u8, rows.len);
    for (out, rows) |*o, row| o.* = row.rule;
    std.mem.sort([]const u8, out, {}, lessText);
    return out;
}

/// Three inverters stacked: `XT` (`in` to `out`) on `XM` (`a` to `q`) on
/// `XB` (`b` to `z`). `XT.out` meets `XM.a` on `XM`'s front (octagons,
/// slot 0); `XM.q` leaves through a TSV to its back face, slot 3, where
/// `XB.b` meets it; `vss` and `vdd` cross both bonds the same way (slots
/// 1, 2 and 4, 5). `XB` is drawn so that `place` puts its bumps on
/// `XM`'s back; `tsv` states `XM`'s TSV. Returns the dies, the system file
/// and the system netlist: `in -> XT -> n1 -> XM -> n2 -> XB -> out`.
pub fn stack(arena: Allocator, place: Place, tsv: bool) !struct { []DieSpec, []const u8, []const u8 } {
    const inverter = [_]Dev{ Dev.mos(.n, 0, 2, 1), Dev.mos(.p, 0, 3, 1) };
    const t = try sys.named(arena, &.{ "in", "out", "vss", "vdd" }, &inverter);
    const m = try sys.named(arena, &.{ "a", "q", "vss", "vdd" }, &inverter);
    const b = try sys.named(arena, &.{ "b", "z", "vss", "vdd" }, &inverter);
    const o = octagon(1);
    const top = try padded(arena, &t, &.{ .{ .net = 1, .slot = 0, .outline = o }, .{ .net = 2, .slot = 1, .outline = o }, .{ .net = 3, .slot = 2, .outline = o } }, 1);
    const back: Pad = .{ .net = 1, .slot = 3, .face = "bbump", .cut = "tsv" };
    const mid = try padded(arena, &m, &.{
        .{ .net = 0, .slot = 0, .outline = o }, .{ .net = 2, .slot = 1, .outline = o },                  .{ .net = 3, .slot = 2, .outline = o },
        back,                                   .{ .net = 2, .slot = 4, .face = "bbump", .cut = "tsv" }, .{ .net = 3, .slot = 5, .face = "bbump", .cut = "tsv" },
    }, 1);
    const bottom = try padded(arena, &b, &.{ .{ .net = 0, .slot = 3 }, .{ .net = 2, .slot = 4 }, .{ .net = 3, .slot = 5 } }, 1);
    const dies = try arena.dupe(DieSpec, &.{ sys.die("XT", top), sys.die("XM", mid), .{ .name = "XB", .layout = try sys.unplaced(arena, &bottom, place), .place = place } });
    var system = try sys.systemJson(arena, dies, &.{ .{ .{ "XT", "bump" }, .{ "XM", "bump" } }, .{ .{ "XM", "bbump" }, .{ "XB", "bump" } } }, null, null);
    if (tsv) system = try withTsv(arena, system, "XM");
    const reference = try sys.systemSpice(arena, &.{ .{ "INV_T", &t }, .{ "INV_M", &m }, .{ "INV_B", &b } }, &.{ "in", "out", "vss", "vdd" }, &.{
        .{ "XT", "INV_T", &.{ "in", "n1", "vss", "vdd" } },
        .{ "XM", "INV_M", &.{ "n1", "n2", "vss", "vdd" } },
        .{ "XB", "INV_B", &.{ "n2", "out", "vss", "vdd" } },
    });
    return .{ dies, system, reference };
}

// ---- private ----

fn contains(list: []const []const u8, item: []const u8) bool {
    for (list) |x| if (std.mem.eql(u8, x, item)) return true;
    return false;
}

fn lessText(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.order(u8, a, b) == .lt;
}

// ---- tests ----

test "two dies face to face join through octagonal bumps, and a die's own fault names it" {
    // Oracle: hand-derived from the system netlist and the bumps drawn.
    // `XA.out` meets `XB.a` (net `mid`), and `vss`, `vdd` meet, through
    // octagons on both faces with `XB` reflected, turned and moved: every
    // bump bonds and the flat circuits are the same, so a match with no
    // row. `XB` drawn without its pmos: the assembly misses the netlist's
    // `XB.M1` (its card `M1` under instance `XB`) and `XB` alone misses its
    // cell's, so `system.die_mismatch` names `XB` and not `XA`; every LVS
    // row's device or layout net names its die first.
    var state: std.heap.ArenaAllocator = .init(gpa);
    defer state.deinit();
    const a = state.allocator();
    const ca, const cb, const reference = try sys.inverters(a);
    const o = octagon(1);
    const top = try padded(a, &ca, &.{ .{ .net = 1, .slot = 0, .outline = o }, .{ .net = 2, .slot = 1, .outline = o }, .{ .net = 3, .slot = 2, .outline = o } }, 1);
    const pads = [_]Pad{ .{ .net = 0, .slot = 0, .outline = o }, .{ .net = 2, .slot = 1, .outline = o }, .{ .net = 3, .slot = 2, .outline = o } };
    const bonds = [_][2]sys.FaceOf{.{ .{ "XA", "bump" }, .{ "XB", "bump" } }};

    const good = [_]DieSpec{ sys.die("XA", top), .{ .name = "XB", .layout = try sys.unplaced(a, &try padded(a, &cb, &pads, 1), flip), .place = flip } };
    const matched = try sys.ran(a, &good, try sys.systemJson(a, &good, &bonds, null, null), reference);
    try testing.expect(try matched.matched());
    try sys.expectRows(try matched.rows(), &.{});
    try testing.expectEqual(sys.RunRow{ .outcome = .ran, .examined = 6, .violations = 0 }, try matched.runOf("system.multi_bonded_bump"));
    try testing.expectEqual(sys.RunRow{ .outcome = .ran, .examined = 2, .violations = 0 }, try matched.runOf("system.die_mismatch"));

    var half = cb;
    half.devs = cb.devs[0..1];
    const broken = [_]DieSpec{ good[0], .{ .name = "XB", .layout = try sys.unplaced(a, &try padded(a, &half, &pads, 1), flip), .place = flip } };
    const faulty = try sys.ran(a, &broken, try sys.systemJson(a, &broken, &bonds, null, null), reference);
    try testing.expect(!try faulty.matched());
    const named = try subjects(&faulty);
    errdefer for (named) |n| std.debug.print("subject {s}\n", .{n});
    // The missing device by its netlist name, and the die at fault alone.
    try testing.expect(contains(named, "lvs.unpaired_device XB.M1"));
    var alone: std.ArrayList([]const u8) = .empty;
    for (named) |n| if (std.mem.startsWith(u8, n, "system.")) try alone.append(a, n);
    try testing.expectEqualDeep(@as([]const []const u8, &.{"system.die_mismatch XB"}), alone.items);
    // Every device and every layout net named begins with its die; a net
    // only the netlist has is one of its top's (`in`, `mid`, `q`, `vss`, `vdd`).
    const top_nets = [_][]const u8{ "in", "mid", "q", "vss", "vdd" };
    for (named) |n| if (std.mem.startsWith(u8, n, "lvs.")) {
        const subject = n[std.mem.indexOfScalar(u8, n, ' ').? + 1 ..];
        const in_die = std.mem.startsWith(u8, subject, "XA.") or std.mem.startsWith(u8, subject, "XA: ") or std.mem.startsWith(u8, subject, "XB.") or std.mem.startsWith(u8, subject, "XB: ");
        try testing.expect(in_die or (std.mem.startsWith(u8, n, "lvs.unpaired_net ") and contains(&top_nets, subject)));
    };
}

test "a die on an interposer joins through the interposer's routing" {
    // Oracle: hand-derived. `XA` and `XB` sit side by side on interposer
    // `XI`, which no instance names: `XA`'s bumps in slots 0..2, `XB`'s
    // (moved 100 µm along x) in slots 100..102, and `XI`'s met2 tracks join
    // slot 0 to 100 (`mid`), 1 to 101 (`vss`), 2 to 102 (`vdd`). One face of
    // `XI` meets both dies, so each of its six bumps bonds once: a match,
    // no row. Without `XI`'s `mid` track the netlist's `mid` is split: the
    // pins `XA.out` and `XB.a` land on two nets, one `system.open` at the
    // second, `XB.a`'s bump.
    var state: std.heap.ArenaAllocator = .init(gpa);
    defer state.deinit();
    const a = state.allocator();
    const ca, const cb, const reference = try sys.inverters(a);
    const top = try padded(a, &ca, &.{ .{ .net = 1, .slot = 0 }, .{ .net = 2, .slot = 1 }, .{ .net = 3, .slot = 2 } }, 1);
    const right = try padded(a, &cb, &.{ .{ .net = 0, .slot = 100 }, .{ .net = 2, .slot = 101 }, .{ .net = 3, .slot = 102 } }, 1);
    const wires = try sys.named(a, &.{ "mid", "vss", "vdd" }, &.{});
    const bonds = [_][2]sys.FaceOf{ .{ .{ "XA", "bump" }, .{ "XI", "bump" } }, .{ .{ "XB", "bump" }, .{ "XI", "bump" } } };
    for ([_]bool{ true, false }) |routed| {
        var pads: std.ArrayList(Pad) = .empty;
        for (0..3) |net| for ([_]usize{ 0, 100 }) |base| {
            if (net == 0 and !routed and base == 100) continue;
            try pads.append(a, .{ .net = net, .slot = base + net });
        };
        var interposer = try padded(a, &wires, pads.items, 1);
        if (!routed) try interposer.rect(a, "bump", slotCentre(100)[0] - 100, 0, slotCentre(100)[0] + 100, 200);
        const dies = [_]DieSpec{ sys.die("XA", top), .{ .name = "XB", .layout = try sys.unplaced(a, &right, flip), .place = flip }, sys.die("XI", interposer) };
        const r = try sys.ran(a, &dies, try sys.systemJson(a, &dies, &bonds, null, null), reference);
        try sys.expectRows(try r.of("system.unbonded_bump"), &.{});
        try sys.expectRows(try r.of("system.multi_bonded_bump"), &.{});
        try testing.expectEqual(routed, try r.matched());
        const opens: []const Row = if (routed) &.{} else &.{.{ .rule = "system.open", .at = slotCentre(100), .measured = .count(2) }};
        try sys.expectRows(try r.of("system.open"), opens);
        try sys.expectRows(try r.of("system.die_mismatch"), &.{});
    }
}

test "a three-die stack joins through its middle die's TSVs" {
    // Oracle: hand-derived (`stack`'s doc). With `XM`'s TSV stated, `n2`,
    // `vss` and `vdd` reach `XB` through it: a match, no row, each die
    // alone matching its cell. Without it, `XM`'s back bumps still bond
    // `XB`'s but reach nothing of `XM`: the netlist's `n2`, `vss`, `vdd`
    // each land on two nets, one `system.open` each at `XB`'s pin, its
    // bump (slots 3, 4, 5); every die alone still matches its cell.
    var state: std.heap.ArenaAllocator = .init(gpa);
    defer state.deinit();
    const a = state.allocator();
    for ([_]bool{ true, false }) |tsv| {
        const dies, const system, const reference = try stack(a, flip, tsv);
        const r = try sys.ran(a, dies, system, reference);
        try testing.expectEqual(tsv, try r.matched());
        try sys.expectRows(try r.of("system.unbonded_bump"), &.{});
        var want: std.ArrayList(Row) = .empty;
        if (!tsv) for (3..6) |slot| try want.append(a, .{ .rule = "system.open", .at = slotCentre(slot), .measured = .count(2) });
        try sys.expectRows(try r.of("system.open"), want.items);
        try sys.expectRows(try r.of("system.short"), &.{});
        try testing.expectEqual(sys.RunRow{ .outcome = .ran, .examined = 3, .violations = 0 }, try r.runOf("system.die_mismatch"));
        if (tsv) try testing.expectEqualDeep(@as([]const []const u8, &.{}), try ruleNames(&r));
    }
}

test "the assembly is the same circuit as its flat drawing" {
    // Oracle: a reference implementation, the existing flat flow. `XB`
    // reflected left to right (mirror and two turns) and moved 82.2 µm
    // lands its bumps, drawn in slots 2, 1, 0, on `XA`'s in slots 0, 1, 2
    // and its devices clear of `XA`'s. Drawn as one layout, the same shapes
    // on the same layers (the bumps overlapping on `bump`) extract through
    // the single-die flow; its circuit, names set aside, is the assembled
    // one, with `XB`'s `a` bump drawn or left out; and the comparison is
    // not vacuous: each variant's assembly differs from the other's flat.
    var state: std.heap.ArenaAllocator = .init(gpa);
    defer state.deinit();
    const a = state.allocator();
    const ca, const cb, _ = try sys.inverters(a);
    const mirror: Place = .{ .mirror = true, .turns = 2, .dx = 82_200 };
    const top = try padded(a, &ca, &.{ .{ .net = 1, .slot = 0 }, .{ .net = 2, .slot = 1 }, .{ .net = 3, .slot = 2 } }, 1);
    var strings: geom.StrTable = .empty;
    var graphs: [2][2]*lvs.Graph = undefined; // [variant][assembled, flat]
    for ([_]bool{ true, false }, &graphs) |whole, *g| {
        var pads: std.ArrayList(Pad) = .empty;
        if (whole) try pads.append(a, .{ .net = 0, .slot = 2 });
        try pads.appendSlice(a, &.{ .{ .net = 2, .slot = 1 }, .{ .net = 3, .slot = 0 } });
        const bottom = try padded(a, &cb, pads.items, 1);
        const dies = [_]DieSpec{ sys.die("XA", top), .{ .name = "XB", .layout = bottom, .place = mirror } };
        g[0] = try a.create(lvs.Graph);
        g[0].* = .{};
        try assemble(a, &dies, &strings, g[0]);
        var flat_layout: Layout = .{};
        try flat_layout.shapes.appendSlice(a, top.shapes.items);
        for (bottom.shapes.items) |sh| {
            const points = try a.alloc([2]i64, sh.points.len);
            for (points, 0..) |*p, i| p.* = mirror.apply(sh.points[sh.points.len - 1 - i]);
            try flat_layout.shapes.append(a, .{ .layer = sh.layer, .points = points });
        }
        g[1] = try flatGraph(a, &flat_layout, &strings);
        for (g) |graph| {
            @memset(graph.net_name.items, null);
            graph.port_net.clearRetainingCapacity();
        }
    }
    for (0..2) |assembled| for (0..2) |flat| {
        var traced: lvs.Traced = .{};
        try lvs.compareTraced(a, graphs[assembled][0], graphs[flat][1], .{ .params = gpurify.paramNames(&strings), .param_tolerance = circuit.tolerance }, &.{}, &traced);
        errdefer std.debug.print("assembled {d} against flat {d}: {t}\n", .{ assembled, flat, traced.verdict });
        try testing.expectEqual(assembled == flat, traced.verdict == .match);
    };
}

/// The dies' assembled graph, as `checkSystem` compares it.
fn assemble(a: Allocator, dies: []const DieSpec, strings: *geom.StrTable, out: *lvs.Graph) !void {
    const read = try a.alloc(gpurify.Die, dies.len);
    for (dies, read) |d, *r| {
        var diag: gpurify.LoadDiagnostic = .{};
        r.* = try gpurify.readDie(a, try harness.written(a, sys.deck, &d.layout), sys.deck, "system.deck", strings, &diag);
    }
    var system_diag: @import("ingest").system.Diagnostic = .{};
    const spec = try @import("ingest").system.parseSystem(a, try sys.systemJson(a, dies, &.{.{ .{ "XA", "bump" }, .{ "XB", "bump" } }}, null, null), "", &system_diag);
    var diag: gpurify.system.Diagnostic = .{};
    try gpurify.system.assembleSystem(a, &spec, read, strings, out, &diag);
}

/// One layout extracted through the single-die flow, as a graph.
fn flatGraph(a: Allocator, layout: *const Layout, strings: *geom.StrTable) !*lvs.Graph {
    var diag: gpurify.LoadDiagnostic = .{};
    const die = try gpurify.readDie(a, try harness.written(a, sys.deck, layout), sys.deck, "system.deck", strings, &diag);
    var extract_diag: gpurify.ExtractDiagnostic = .none;
    const ex = try gpurify.extractLayout(a, &die.store, &die.deck.deck, &die.provenance, &extract_diag);
    const out = try a.create(lvs.Graph);
    out.* = .{};
    try lvs.fromLayoutInto(a, &ex.nets, &ex.devices, &ex.ports, strings, die.grid, out);
    return out;
}
