//! `--esd-netlist` (catalog ERC-C15, report E09) round-tripped through
//! ngspice: the written subcircuit, its clamp a real diode, simulated in a
//! transient run under a forced pulse, against the extracted network solved
//! directly (esd_clamp_resistance's pad-to-clamp solve and esd_path's path
//! solve). ngspice is found on PATH; a missing one fails by name (comparison
//! suite, `nix develop .#comparison`).

const std = @import("std");
const Allocator = std.mem.Allocator;
const testing = std.testing;
const gpurify = @import("gpurify");
const oracle = @import("testgen").oracle;
const esd = @import("../esd_netlist.zig");

/// The diode the bench gives model `down`: forward-biased by the pulse, so
/// its drop sits between the two strips' attach nodes.
const diode_model = ".model down d is=1e-14 n=1.05\n";

/// The pulse's flat top, A, and when it is read: past its 10 ns rise.
const amps = 1.0;
const read_at = "50n";

// ---- private ----

/// The value ngspice's `print` gave `name` in `out`.
fn printed(out: []const u8, name: []const u8) !f64 {
    var lines = std.mem.splitScalar(u8, out, '\n');
    while (lines.next()) |line| {
        const t = std.mem.trim(u8, line, " \t\r");
        if (!std.mem.startsWith(u8, t, name)) continue;
        const rest = std.mem.trimStart(u8, t[name.len..], " ");
        if (!std.mem.startsWith(u8, rest, "=")) continue;
        return std.fmt.parseFloat(f64, std.mem.trim(u8, rest[1..], " "));
    }
    std.debug.print("ngspice printed no {s}:\n{s}\n", .{ name, out });
    return error.TestUnexpectedResult;
}

/// The written `D` card's two nodes, lowercased as ngspice names them: the
/// VSS side (anode) and the pad side (cathode).
fn diodeNodes(arena: Allocator, text: []const u8) ![2][]const u8 {
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        if (!std.mem.startsWith(u8, line, "D")) continue;
        var words = std.mem.tokenizeScalar(u8, line, ' ');
        _ = words.next();
        const a = try std.ascii.allocLowerString(arena, words.next().?);
        const c = try std.ascii.allocLowerString(arena, words.next().?);
        return .{ a, c };
    }
    return error.TestUnexpectedResult;
}

// ---- tests ----

test "ngspice: the exported network's pad-to-clamp and path resistance are the direct solve's" {
    // Oracle: a round trip through an independent solver. The subcircuit
    // `--esd-netlist` writes, its clamp a diode model, simulated by ngspice
    // (tran, a 1 A pulse drawn out of the pin so the diode conducts, the
    // supply at ground): the drop from the pin to the clamp's pad-side node
    // over the current is the pad-to-clamp resistance esd_clamp_resistance
    // solves directly (0.5 Ω, 8 squares of 0.0625 Ω); the pin's drop less
    // the diode's own over the current is the metal of the path, esd_path's
    // resistance less its 1 Ω clamp (1.5 Ω). The pad node carries only the
    // pad resistor and the source, so the drop is exact past ngspice's
    // Newton tolerance on the diode.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const ran = try esd.ercOf(a, esd.deck, try esd.strips(a, &.{2000}), true);
    try testing.expect(ran.summary.erc == .ran);
    const text = try esd.netlistOf(a, &ran);
    const vss_side, const pad_side = try diodeNodes(a, text);
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "esd.sp", .data = text });
    var bench: std.Io.Writer.Allocating = .init(a);
    try bench.writer.print("* esd netlist round trip\n.include esd.sp\n{s}X1 pad 0 esd1\nI1 pad 0 pulse(0 {d} 0 10n 10n 100n 200n)\n", .{ diode_model, amps });
    try bench.writer.print(".control\nset numdgt=15\ntran 0.5n 60n\nmeas tran vpad find v(pad) at={s}\nmeas tran vclamp find v(x1.{s}) at={s}\nmeas tran vrail find v(x1.{s}) at={s}\nprint vpad vclamp vrail\n.endc\n.end\n", .{ read_at, pad_side, read_at, vss_side, read_at });
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "bench.sp", .data = bench.written() });
    var diag: oracle.Diagnostic = .{};
    const out = try oracle.run(a, testing.io, tmp.dir, &.{ "ngspice", "-b", "bench.sp" }, 600, &diag);
    const vpad = try printed(out, "vpad");
    const vclamp = try printed(out, "vclamp");
    const vrail = try printed(out, "vrail");
    // The diode conducts: its anode (VSS side) above its cathode.
    try testing.expect(vrail - vclamp > 0.3);
    const pad_to_clamp = (vclamp - vpad) / amps;
    const path_metal = (-vpad - (vrail - vclamp)) / amps;
    const direct_clamp = esd.ruleOhms(&ran, "ecr").?;
    const direct_path = esd.ruleOhms(&ran, "ep").? - 1.0;
    try testing.expectApproxEqRel(direct_clamp, pad_to_clamp, 1e-6);
    try testing.expectApproxEqRel(direct_path, path_metal, 1e-6);
    try testing.expectApproxEqRel(@as(f64, 0.5), direct_clamp, 1e-9);
}
