//! Waivers keyed by net, device and path beside the layer-keyed ones
//! (catalog FLOW-016, report E41), end to end: each key waives exactly
//! the findings it names (name lists compared), a waived finding stays
//! listed as waived, a waiver that covers nothing is named as stale, and a
//! waiver file written from a run waives that run's findings when read
//! back (write, read, apply).

const std = @import("std");
const Allocator = std.mem.Allocator;
const testing = std.testing;
const gpurify = @import("gpurify");
const check = @import("check");
const Violations = check.report.Violations;
const harness = @import("harness.zig");
const Fixture = harness.Fixture;
const Layout = harness.Layout;
const gpa = testing.allocator;
const io = testing.io;

/// erc_netlist.zig's rules: `fg` flags a net only gates touch, `short` a
/// resistor joining the rails.
const netlist_deck =
    \\grid 1nm
    \\layer poly = gds(1, 0)
    \\layer diff = gds(2, 0)
    \\layer met1 = gds(3, 0)
    \\connect conductors [poly, diff, met1]
    \\device mos poly model "nch" terminals [poly, diff, diff]
    \\device resistor met1 model "res" terminals [met1, met1]
    \\rule fg floating_gate(; labels_are_ports: true)
    \\rule short measure(devices("res"), require: not (power_terminals > 0 and ground_terminals > 0))
    \\
;

/// FLOAT1 and FLOAT2 drive only gates; R1, R2 and R3 join the rails.
const spice =
    \\.subckt top VDD VSS OUT
    \\M1 OUT FLOAT1 VSS VSS nch
    \\M2 OUT FLOAT2 VSS VSS nch
    \\R1 VDD VSS res
    \\R2 VDD VSS res
    \\R3 VDD VSS res
    \\.ends
    \\
;

const intent =
    \\{"domains":{"d":{"voltage_mv":1800}},
    \\ "supplies":[{"net":"VDD","domain":"d","role":"power"},{"net":"VSS","domain":"d","role":"ground"}]}
;

/// path_debug.zig's rail process with one p2p limit every rail breaks and
/// a met2 layer no shape is drawn on.
const rail_deck =
    \\grid 1nm
    \\layer met1 = gds(1, 0)
    \\layer met2 = gds(3, 0)
    \\layer poly = gds(4, 0)
    \\layer mk   = gds(5, 0)
    \\layer met1_text = gds(11, 0)
    \\connect conductors [met1, met2, poly]
    \\connect touch_within_layer
    \\connect label met1_text names met1
    \\device resistor mk model "load" terminals [met1, poly]
    \\pex met1 thickness 100nm height 100nm sheet 0.125ohm dielectric 3.9 area_cap 1aF/um2 fringe_cap 1aF/um
    \\pex met2 thickness 100nm height 300nm sheet 0.0625ohm dielectric 3.9 area_cap 1aF/um2 fringe_cap 1aF/um
    \\pex poly thickness 100nm height 50nm sheet 8ohm dielectric 3.9 area_cap 1aF/um2 fringe_cap 1aF/um
    \\rule p2p p2p_resistance(; max: 0.01ohm)
    \\
;

// ---- private ----

/// A netlist-only ERC run of `netlist_deck ++ lines` over `spice`.
fn netlistRun(a: Allocator, lines: []const u8) !gpurify.Run {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "d.deck", .data = try std.mem.concat(a, u8, &.{ netlist_deck, lines }) });
    try tmp.dir.writeFile(io, .{ .sub_path = "top.sp", .data = spice });
    try tmp.dir.writeFile(io, .{ .sub_path = "i.json", .data = intent });
    var diag: gpurify.RunDiagnostic = .{};
    return gpurify.run(gpa, a, io, tmp.dir, .{ .layout = "", .deck = "d.deck", .reference = &.{"top.sp"}, .intent = "i.json" }, .{ .checks = .{ .erc = true } }, &.{}, &diag);
}

/// Two 20 µm met1 rails, VDD at y 0..1 µm and VSS at y 5..6 µm, each with
/// resistor loads at 4 and 16 µm: one p2p finding per rail.
fn rails(a: Allocator) !Layout {
    var l: Layout = .{};
    for ([_]i64{ 0, 5000 }, [_][]const u8{ "VDD", "VSS" }) |y, name| {
        try l.rect(a, "met1", 0, y, 20_000, y + 1000);
        try l.label(a, "met1_text", 10_000, y + 500, name);
        for ([_]i64{ 4000, 16_000 }) |x| {
            try l.rect(a, "mk", x - 100, y - 100, x + 100, y + 100);
            try l.rect(a, "poly", x - 100, y - 400, x + 100, y - 50);
        }
    }
    return l;
}

fn railRun(a: Allocator, lines: []const u8) !gpurify.Run {
    var f: Fixture = .init("erc/waivers_keyed", &.{"FLOW-016"}, try std.mem.concat(a, u8, &.{ rail_deck, lines }), .{ .erc = true });
    f.layout = try rails(a);
    return harness.run(a, &f);
}

/// The names `t`'s findings of `rule` are about, sorted: each one's
/// subject, else the first label of its first shape's net.
fn about(a: Allocator, r: *const gpurify.Run, t: *const Violations, rule: []const u8) ![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    for (t.rule.items, 0..) |id, row| {
        if (!std.mem.eql(u8, r.loaded.strings.resolve(id), rule)) continue;
        if (t.subjectOf(@intCast(row))) |s| {
            try out.append(a, r.loaded.strings.resolve(s.name));
            continue;
        }
        const net = r.extracted.nets.netOf(t.shape_a.items[row]);
        try out.append(a, r.loaded.strings.resolve(r.extracted.ports.namesOf(net)[0]));
    }
    std.mem.sort([]const u8, out.items, {}, lessText);
    return out.items;
}

fn lessText(_: void, x: []const u8, y: []const u8) bool {
    return std.mem.order(u8, x, y) == .lt;
}

/// Two name lists, compared in order.
fn expectNames(want: []const []const u8, got: []const []const u8) !void {
    const same = want.len == got.len and for (want, got) |w, g| {
        if (!std.mem.eql(u8, w, g)) break false;
    } else true;
    if (same) return;
    std.debug.print("want {any}\n got {any}\n", .{ want, got });
    return error.TestExpectedEqual;
}

/// The run's waiver file: `writeLines` over its findings.
fn waiverFile(a: Allocator, r: *const gpurify.Run) ![]const u8 {
    var keys: gpurify.waiver_keys.Keys = .{ .loaded = &r.loaded, .extracted = &r.extracted };
    var w: std.Io.Writer.Allocating = .init(a);
    const left = try gpurify.waiver_keys.writeLines(&w.writer, a, &keys, &r.outputs.violations);
    try testing.expectEqual(@as(u32, 0), left.unnamed + left.unruled);
    return w.written();
}

test "net and device keys waive exactly the findings they name on a netlist, and a key matching nothing is stale" {
    // Oracle: hand-worked on the netlist above. Unwaived, `fg` names
    // FLOAT1 and FLOAT2 and `short` R1, R2 and R3. `net "FLOAT2"` and
    // `device "R1"` move exactly those to the waived list, kept listed
    // there; `device "R9"` and `net "N*"` name nothing that ran, so each
    // is stale, by its line; the run's count for `short` drops to 2.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const lines = "waive short device \"R1\"\nwaive fg net \"FLOAT2\"\nwaive short device \"R9\"\nwaive fg net \"N*\"\n";
    const r = try netlistRun(a, lines);
    const o = &r.outputs;
    try expectNames(&.{"FLOAT1"}, try about(a, &r, &o.violations, "fg"));
    try expectNames(&.{ "R2", "R3" }, try about(a, &r, &o.violations, "short"));
    try expectNames(&.{"FLOAT2"}, try about(a, &r, &o.waived, "fg"));
    try expectNames(&.{"R1"}, try about(a, &r, &o.waived, "short"));
    try expectNames(&.{ "waive short device \"R9\"", "waive fg net \"N*\"" }, o.stale_waivers.items);
    for (o.runs.items) |run| if (std.mem.eql(u8, r.loaded.strings.resolve(run.rule), "short")) try testing.expectEqual(@as(u32, 2), run.violations);
}

test "a path key and a net key each waive their own rail's finding, and an empty layer waiver is stale" {
    // Oracle: hand-worked on the two rails. Each rail's p2p finding has
    // both shapes on its rail; (2 µm, 0.5 µm) and (18 µm, 0.5 µm) lie on
    // VDD's rail alone, so the path key waives VDD's finding and not
    // VSS's; `net "VS?"` matches VSS alone. No met2 is drawn, so `waive
    // p2p met2` covers nothing and is stale, named by its line.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const by_path = try railRun(a, "waive p2p path (2um, 0.5um) (18um, 0.5um)\nwaive p2p met2\n");
    try expectNames(&.{"VDD"}, try about(a, &by_path, &by_path.outputs.waived, "p2p"));
    try expectNames(&.{"VSS"}, try about(a, &by_path, &by_path.outputs.violations, "p2p"));
    try expectNames(&.{"waive p2p met2"}, by_path.outputs.stale_waivers.items);
    const by_net = try railRun(a, "waive p2p net \"VS?\"\n");
    try expectNames(&.{"VSS"}, try about(a, &by_net, &by_net.outputs.waived, "p2p"));
    try expectNames(&.{"VDD"}, try about(a, &by_net, &by_net.outputs.violations, "p2p"));
    try testing.expectEqual(@as(usize, 0), by_net.outputs.stale_waivers.items.len);
}

test "a path key waives a finding between two shapes in either order of its points" {
    // Oracle: definition (FLOW-016: "one shape holds one point and other
    // shape the other, in either order"). VDD's rail drawn as two
    // abutting halves puts the loads at 4 and 16 µm, so the p2p finding's
    // two shapes, on different halves; the key written left to right and
    // right to left each waive it, and neither is stale.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var l: Layout = .{};
    try l.rect(a, "met1", 0, 0, 10_000, 1000);
    try l.rect(a, "met1", 10_000, 0, 20_000, 1000);
    try l.label(a, "met1_text", 10_000, 500, "VDD");
    for ([_]i64{ 4000, 16_000 }) |x| {
        try l.rect(a, "mk", x - 100, -100, x + 100, 100);
        try l.rect(a, "poly", x - 100, -400, x + 100, -50);
    }
    for ([_][]const u8{ "waive p2p path (2um, 0.5um) (18um, 0.5um)\n", "waive p2p path (18um, 0.5um) (2um, 0.5um)\n" }) |line| {
        var f: Fixture = .init("erc/waivers_keyed/halves", &.{"FLOW-016"}, try std.mem.concat(a, u8, &.{ rail_deck, line }), .{ .erc = true });
        f.layout = l;
        const r = try harness.run(a, &f);
        const w = &r.outputs.waived;
        testing.expectEqual(@as(u32, 1), w.len()) catch |e| {
            std.debug.print("{s}: {d} kept, {d} waived\n", .{ line, r.outputs.violations.len(), w.len() });
            return e;
        };
        try testing.expect(w.shape_a.items[0] != w.shape_b.items[0]);
        try testing.expectEqual(@as(u32, 0), r.outputs.violations.len());
        try testing.expectEqual(@as(usize, 0), r.outputs.stale_waivers.items.len);
    }
}

test "a keyed waiver of a rule the run did not check is not stale" {
    // Oracle: definition (FLOW-016: "a waiver of a rule the run did not
    // check is not judged"). The ERC run checks p2p, not the DRC rule w:
    // `waive w net "VDD"` is not stale, while `waive p2p net "NONE"`,
    // whose rule ran and which covers nothing, is.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const r = try railRun(a, "rule w width(met1) >= 400nm\nwaive w net \"VDD\"\nwaive p2p net \"NONE\"\n");
    try expectNames(&.{"waive p2p net \"NONE\""}, r.outputs.stale_waivers.items);
}

test "a waiver file written from a run waives exactly that run's findings when read back" {
    // Oracle: round trip (write, read, apply). The file `writeLines`
    // writes from an unwaived run, appended to the deck, leaves no finding
    // kept, lists the first run's findings as waived by the same names,
    // and none of its lines is stale: on a netlist (device and net keys)
    // and on a layout (net keys from labels).
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const first = try netlistRun(a, "");
    const again = try netlistRun(a, try waiverFile(a, &first));
    try testing.expectEqual(@as(u32, 0), again.outputs.violations.len());
    for ([_][]const u8{ "fg", "short" }) |rule| try expectNames(try about(a, &first, &first.outputs.violations, rule), try about(a, &again, &again.outputs.waived, rule));
    try testing.expectEqual(@as(usize, 0), again.outputs.stale_waivers.items.len);
    const drawn = try railRun(a, "");
    const file = try waiverFile(a, &drawn);
    try testing.expectEqualStrings("waive p2p net \"VDD\"\nwaive p2p net \"VSS\"\n", file);
    const redrawn = try railRun(a, file);
    try testing.expectEqual(@as(u32, 0), redrawn.outputs.violations.len());
    try expectNames(try about(a, &drawn, &drawn.outputs.violations, "p2p"), try about(a, &redrawn, &redrawn.outputs.waived, "p2p"));
}
