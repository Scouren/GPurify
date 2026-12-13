//! Undefined subcircuits a reference-side black box declares (report id
//! L29, catalog LVS-033): a call of a subcircuit the netlist never defines
//! is a placeholder, its ports numbered `1`.. as Netgen numbers them, only
//! when `Options.placeholders` names it; otherwise it is refused by name.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const ingest = @import("ingest");
const geom = @import("geom");
const nl = ingest.netlist;
const StrTable = geom.StrTable;
const gpa = testing.allocator;

// ---- private ----

fn expectNames(want: []const []const u8, got: []const []const u8) !void {
    try testing.expectEqual(want.len, got.len);
    for (want, got) |w, g| try testing.expectEqualStrings(w, g);
}

test "an undefined call a black box names is a placeholder of numbered ports, kept whole" {
    // Oracle: Netgen 1.5's reading of the same SPICE (its log: "cell macro
    // is a placeholder, treated as a black box", pins `1`, `2`, `3`), by
    // hand: one subcircuit `macro` with ports `1 2 3` and no device, called
    // twice; flattened under the same pattern, each call is one `cell`
    // device on the caller's nets in call order, the ports listed once.
    var strings: StrTable = .empty;
    defer strings.deinit(gpa);
    var diag: nl.Diagnostic = .{};
    const text = ".subckt top a b c\nX1 a b c macro\nX2 c c a macro\nM1 a b c c nfet\n.ends\n";
    const devices: ingest.deck.DeviceRecognition = .{ .kind = &.{.mos}, .model = &.{try strings.intern(gpa, "nfet")} };
    var n = try nl.readFiles(gpa, gpa, &.{.{ .path = "t.sp", .text = text }}, .spice, &strings, &devices, .{ .placeholders = &.{"mac*"} }, &diag);
    defer n.deinit(gpa);
    try testing.expectEqual(2, n.subcktCount());
    const macro: nl.SubcktId = for (0..n.subcktCount()) |s| {
        if (std.mem.eql(u8, strings.resolve(n.subckt_name.items[s]), "macro")) break @fromBackingInt(@as(u32, @intCast(s)));
    } else return error.TestUnexpectedResult;
    var ports: [3][]const u8 = undefined;
    for (n.portsOf(macro), &ports) |p, *s| s.* = strings.resolve(n.net_name.items[@backingInt(p)]);
    try expectNames(&.{ "1", "2", "3" }, &ports);
    try testing.expectEqual(0, n.devicesOf(macro)[1] - n.devicesOf(macro)[0]);
    const top = (try n.top(gpa)).?;
    try testing.expectEqualStrings("top", strings.resolve(n.subckt_name.items[@backingInt(top)]));
    var flat = try nl.flattenTopWith(gpa, &n, top, &.{"mac*"}, &strings, &diag);
    defer flat.deinit(gpa);
    try testing.expectEqualSlices(ingest.deck.DeviceKind, &.{ .mos, .cell, .cell }, flat.device_kind.items);
    try testing.expectEqual(1, flat.black_box_cell.items.len);
    for (flat.blackBoxPorts(0), [_][]const u8{ "1", "2", "3" }) |p, want| try testing.expectEqualStrings(want, strings.resolve(p));
    var on: [3][]const u8 = undefined;
    for (flat.terminalsOf(2), &on) |t, *s| s.* = strings.resolve(flat.net_name.items[@backingInt(t)]);
    try expectNames(&.{ "c", "c", "a" }, &on);
}

test "an undefined call no black box names is refused by name, and a placeholder holds its port count" {
    // Oracle: construct-from-answer. Without a matching pattern the reader
    // refuses the call as it always has, naming the cell; a second call of
    // a placeholder with another net count is the terminal-count error any
    // subcircuit gives; a Spectre instance of an undefined master is a
    // placeholder the same way.
    var strings: StrTable = .empty;
    defer strings.deinit(gpa);
    var diag: nl.Diagnostic = .{};
    const text = ".subckt top a b c\nX1 a b c macro\n.ends\n";
    try testing.expectError(error.UndefinedSubckt, nl.readFiles(gpa, gpa, &.{.{ .path = "t.sp", .text = text }}, .spice, &strings, &.{}, .{ .placeholders = &.{"other"} }, &diag));
    try testing.expectEqualStrings("macro", diag.token());
    const twice = ".subckt top a b c\nX1 a b c macro\nX2 a b macro\n.ends\n";
    try testing.expectError(error.TerminalCount, nl.readFiles(gpa, gpa, &.{.{ .path = "t.sp", .text = twice }}, .spice, &strings, &.{}, .{ .placeholders = &.{"macro"} }, &diag));
    try testing.expectEqual(2, diag.got);
    try testing.expectEqual(3, diag.want);
    const scs = "subckt top a b\nI1 (a b) macro\nends top\n";
    var n = try nl.readFiles(gpa, gpa, &.{.{ .path = "t.scs", .text = scs }}, .spectre, &strings, &.{}, .{ .placeholders = &.{"macro"} }, &diag);
    defer n.deinit(gpa);
    try testing.expectEqual(2, n.subcktCount());
    try testing.expectError(error.Unsupported, nl.readFiles(gpa, gpa, &.{.{ .path = "t.scs", .text = scs }}, .spectre, &strings, &.{}, .{}, &diag));
}
