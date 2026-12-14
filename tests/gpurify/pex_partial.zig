//! The deck's `pex_partial` (P36) end to end: the netlist of a layout LVS
//! does not pass, or whose labels short or open nets, is named in the
//! layout's own terms instead of refused (`subckt_build.buildInto`). The
//! corpus's LVS_INV cell against its reference, a swapped one and one
//! with a pin only a filtered resistor reaches; a drawn layout of three
//! met1 wires whose labels short and open them.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const paths = @import("paths");
const gpurify = @import("gpurify");
const fixtures = @import("fixtures.zig");
const harness = @import("harness.zig");
const gpa = testing.allocator;
const io = testing.io;
const ex = gpurify.@"export";

const params = "tests/fixtures/params.deck";
const header: ex.Header = .{ .tool_version = "0.1.0", .deck_path = params, .layout_path = "layout.gds", .reference_path = "ref.spice" };

/// LVS_INV's circuit with a fifth pin `RN` behind a resistor from VDD:
/// under `lvs filter resistor short reference` the resistor joins RN into
/// VDD, so LVS matches and `RN` pairs with no layout net.
const shorted_pin = ".subckt LVS_INV Y A VSS VDD RN\nM0 Y A VSS VSS nfet_01v8\nM1 Y A VDD VDD pfet_01v8\nR0 VDD RN 10\n.ends\n";

/// LVS_INV's nfet with gate and drain swapped: another circuit.
const swapped = ".subckt LVS_INV Y A VSS VDD\nM0 A Y VSS VSS nfet_01v8\nM1 Y A VDD VDD pfet_01v8\n.ends\n";

const met1_deck =
    \\grid 1nm
    \\extraction rc coupling_halo 10
    \\layer met1 = gds(1, 0)
    \\connect conductors [met1]
    \\connect touch_within_layer
    \\connect label met1 names met1
    \\pex met1 thickness 100nm height 1000nm sheet 0.1ohm dielectric 3.9 area_cap 30aF/um2 fringe_cap 40aF/um
    \\
;

// ---- private ----

/// Runs LVS (with a reference) and PEX on corpus cell LVS_CLEAN_MATCH
/// with params.deck plus `deck_tail`, and writes its SPICE netlist into
/// `arena`; `error.Refused` leaves `why` set.
fn spiceOf(arena: Allocator, deck_tail: []const u8, reference: ?[]const u8, why: *[]const u8) ![]const u8 {
    var root = try std.Io.Dir.cwd().openDir(io, paths.root, .{});
    defer root.close(io);
    _ = try fixtures.ensure(gpa, root);
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "layout.gds", .data = try root.readFileAlloc(io, "tests/fixtures/lvs/LVS_CLEAN_MATCH.gds", arena, .unlimited) });
    const deck = try std.mem.concat(arena, u8, &.{ try root.readFileAlloc(io, params, arena, .unlimited), deck_tail });
    try tmp.dir.writeFile(io, .{ .sub_path = "params.deck", .data = deck });
    if (reference) |text| try tmp.dir.writeFile(io, .{ .sub_path = "ref.spice", .data = text });
    const inputs: gpurify.Inputs = .{ .layout = "layout.gds", .deck = "params.deck", .reference = if (reference != null) &.{"ref.spice"} else &.{} };
    var diag: gpurify.RunDiagnostic = .{};
    const r = gpurify.run(gpa, arena, io, tmp.dir, inputs, .{ .checks = .{ .lvs = reference != null, .pex = true } }, &.{}, &diag) catch |err| {
        std.debug.print("run: {t} at {t}: {s}\n", .{ err, diag.load.stage, diag.load.deck.deck.malformed });
        for (diag.load.deck.deck.diagnostics) |d| std.debug.print("  {any}\n", .{d});
        return err;
    };
    var s: ex.subckt.Subckt = .{};
    try gpurify.subckt_build.buildInto(arena, &r.loaded, &r.extracted, &r.outputs, "cells/LVS_INV.gds", &r.outputs.parasitics.?, &s, why);
    var out: std.Io.Writer.Allocating = .init(arena);
    var d: ex.Diagnostic = .{};
    try ex.netlist.writeSpice(&out.writer, arena, &r.outputs.parasitics.?, &s, "nominal", &header, &d);
    return out.written();
}

/// The corpus reference netlist LVS_CLEAN_MATCH compares against.
fn cleanReference(arena: Allocator) ![]const u8 {
    var root = try std.Io.Dir.cwd().openDir(io, paths.root, .{});
    defer root.close(io);
    return root.readFileAlloc(io, "tests/fixtures/lvs_refs/LVS_CLEAN_MATCH.spice", arena, .unlimited);
}

/// Three met1 wires 600 apart: the lowest labelled X and Y (a short),
/// the middle and the top both labelled Z (an open).
fn labelled(arena: Allocator) !harness.Layout {
    var l: harness.Layout = .{};
    try l.rect(arena, "met1", 0, 0, 4000, 200);
    try l.rect(arena, "met1", 0, 800, 4000, 1000);
    try l.rect(arena, "met1", 0, 1600, 4000, 1800);
    try l.label(arena, "met1", 100, 100, "X");
    try l.label(arena, "met1", 3900, 100, "Y");
    try l.label(arena, "met1", 100, 900, "Z");
    try l.label(arena, "met1", 100, 1700, "Z");
    return l;
}

/// The drawn layout's run under `met1_deck` plus `tail`, its netlist
/// built into `s`.
fn labelledRun(a: Allocator, tail: []const u8, s: *ex.subckt.Subckt, why: *[]const u8) !gpurify.Run {
    var f: harness.Fixture = .init("pex_partial", &.{"PEX-017"}, try std.mem.concat(a, u8, &.{ met1_deck, tail }), .{ .pex = true });
    f.layout = try labelled(a);
    const r = try harness.run(a, &f);
    try gpurify.subckt_build.buildInto(a, &r.loaded, &r.extracted, &r.outputs, "cells/T.gds", &r.outputs.parasitics.?, s, why);
    return r;
}

// ---- tests ----

test "pex_partial changes nothing where the pairing names every net" {
    // Oracle: metamorphic. LVS_CLEAN_MATCH matches its reference, so the
    // statement has nothing to name: the SPICE text with it is the text
    // without it, byte for byte. Planted fault: `pex_partial` always taking
    // the layout's names (red: `.subckt` pins and cards differ).
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var why: []const u8 = "";
    const reference = try cleanReference(a);
    try testing.expectEqualStrings(try spiceOf(a, "", reference, &why), try spiceOf(a, "\npex_partial\n", reference, &why));
}

test "pex_partial names a layout LVS does not match in its own terms" {
    // Oracle: the run without a reference (docs/src/reference/pex/
    // output.md, PEX-017): the swapped reference is refused without the
    // statement, and with it the SPICE text equals, byte for byte, the
    // text of the same layout and deck run with no reference at all.
    // Planted fault: the fallback returning the refusal (red: Refused).
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var why: []const u8 = "";
    try testing.expectError(error.Refused, spiceOf(a, "", swapped, &why));
    try testing.expect(std.mem.indexOf(u8, why, "does not match its reference") != null);
    const own = try spiceOf(a, "", null, &why);
    try testing.expectEqualStrings(own, try spiceOf(a, "\npex_partial\n", swapped, &why));
}

test "pex_partial names a short by its first label and an open's lower piece" {
    // Oracle: the rule as docs/src/reference/pex/output.md states it,
    // read off the port table (not the builder): the shorted net is its
    // first label in string order (`PortTable.nameOf`), the open's label
    // names its lower net and the upper one falls back to `n<id>`; each
    // named net is a pin, in ascending order. Without the statement both
    // are refused. Planted fault: every net taking its first label even
    // when a lower net took it (red: Z twice, three pins).
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var s: ex.subckt.Subckt = .{};
    var why: []const u8 = "";
    try testing.expectError(error.Refused, labelledRun(a, "", &s, &why));
    const r = try labelledRun(a, "pex_partial\n", &s, &why);
    const ports = &r.extracted.ports;
    const strings = &r.loaded.strings;
    const z = strings.get("Z").?;
    const opened = ports.netsOf(z);
    try testing.expectEqual(2, opened.len);
    const shorted = ports.netOf(strings.get("X").?).?;
    try testing.expectEqual(2, ports.namesOf(shorted).len);
    const short_name = strings.resolve(ports.nameOf(shorted).?);
    try testing.expectEqualStrings(short_name, s.net_name.items[@backingInt(shorted)].?);
    try testing.expectEqualStrings("Z", s.net_name.items[@backingInt(opened[0])].?);
    const upper = @backingInt(opened[1]);
    try testing.expectEqualStrings(try std.fmt.allocPrint(a, "n{d}", .{upper}), s.net_name.items[upper].?);
    var want: [2]u32 = .{ @backingInt(shorted), @backingInt(opened[0]) };
    std.mem.sort(u32, &want, {}, std.sort.asc(u32));
    try testing.expectEqualSlices(u32, &want, s.pin_net.items);
}

test "pex_partial drops the pins a pairing named before it refused" {
    // Oracle: the run without a reference, as above. LVS_CLEAN_MATCH
    // matches `shorted_pin` once its resistor is filtered as a short, but
    // the pin RN that resistor joined into VDD pairs with no layout net,
    // so the pairing refuses after naming Y, A, VSS and VDD; under
    // `pex_partial` the SPICE text, its `.subckt` pin list included,
    // equals the no-reference run's byte for byte. Planted fault: keeping
    // the pins the pairing appended before it refused (red: the `.subckt`
    // line lists them twice).
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var why: []const u8 = "";
    // A resistor device the layout never draws, so a filter may name the kind.
    const tail = "\nlayer rmark = gds(60, 0)\ndevice resistor rmark model \"rshort\" terminals [poly, poly]\nlvs filter resistor short reference\n";
    try testing.expectError(error.Refused, spiceOf(a, tail, shorted_pin, &why));
    testing.expect(std.mem.indexOf(u8, why, "reference pin RN pairs with no layout net") != null) catch |err| {
        std.debug.print("refused otherwise: {s}\n", .{why});
        return err;
    };
    const own = try spiceOf(a, tail, null, &why);
    try testing.expectEqualStrings(own, try spiceOf(a, tail ++ "pex_partial\n", shorted_pin, &why));
}
