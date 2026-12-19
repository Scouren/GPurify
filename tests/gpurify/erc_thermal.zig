//! ERC-E15 through the real reader and engine: a drawn VDD rail with three
//! resistor loads under a `thermal_map` row, the map's report (the wire
//! table in text and JSON, gpurify/export/thermal.zig), its grid file read
//! back, and a per-instance power table (gpurify/power_table.zig) placed
//! through LVS as heat, with its refusals. The map's own laws are
//! tests/check/erc/thermal_*.zig's.

const std = @import("std");
const Allocator = std.mem.Allocator;
const testing = std.testing;
const gpurify = @import("gpurify");
const harness = @import("harness.zig");
const Fixture = harness.Fixture;
const Layout = harness.Layout;
const exported = gpurify.@"export";

/// VDD at 1.8 V and a 3 mA budget over the loads.
const intent =
    \\{"temperature_c":85,"domains":{"core":{"voltage_mv":1800}},"supplies":[{"net":"VDD","domain":"core","role":"power"}],
    \\ "limits":[{"net":"VDD","budget_current_ua":3000}]}
;

/// 10 µm over 148 W/(m·K), half of it to the sink, under a 20 µm cell:
/// θ_sub = t / (2 k a²), K/W.
const theta_sub_20um = 10e-6 / (2.0 * 148.0 * 20e-6 * 20e-6);

/// The schematic: three loads from VDD to their own far ends.
const reference = ".subckt top VDD n12 n14 n18\nR12 VDD n12 load\nR14 VDD n14 load\nR18 VDD n18 load\n.ends\n";

/// A wire row's point and temperature as printed.
const Printed = struct { at: []const u8, kelvin: []const u8 };

// ---- private ----

/// A JSON number as f64, integer or float.
fn number(v: std.json.Value) f64 {
    return switch (v) {
        .integer => |i| @floatFromInt(i),
        .float => |f| f,
        else => std.math.nan(f64),
    };
}

/// erc_currents.zig's process and loads, under one `thermal_map` row on
/// met1 over a 10 µm silicon substrate, sink at 85 °C, every wire over the
/// limit (the sink's own temperature), `tcr` and the film as given.
fn deck(arena: Allocator, cell_um: u32, tcr: []const u8, film: []const u8) ![]const u8 {
    return std.fmt.allocPrint(arena,
        \\grid 1nm
        \\layer met1 = gds(1, 0)
        \\layer poly = gds(4, 0)
        \\layer mk   = gds(5, 0)
        \\layer met1_text = gds(11, 0)
        \\layer poly_text = gds(14, 0)
        \\connect conductors [met1, poly]
        \\connect touch_within_layer
        \\connect label met1_text names met1
        \\connect label poly_text names poly
        \\device resistor mk model "load" terminals [met1, poly]
        \\pex met1 thickness 100nm height 100nm sheet 0.125ohm dielectric 3.9 area_cap 1aF/um2 fringe_cap 1aF/um
        \\pex poly thickness 100nm height 50nm sheet 8ohm dielectric 3.9 area_cap 1aF/um2 fringe_cap 1aF/um
        \\lvs tolerance default relative 2%
        \\rule TH.map thermal_map(met1; cell: {d}um, conductivity: [1.4], tcr: [{s}], substrate_thickness: 10um, substrate_conductivity: 148W/mK, sink_temperature: 85C, ambient_temperature: 25C, film: {s}, device_resistance: 0, max_temperature: 85C, tolerance: 0.000001, max_iterations: 100)
        \\
    , .{ cell_um, tcr, film });
}

/// A 20 µm × 1 µm met1 rail labelled VDD at 5 µm, a load at each of
/// `loads` (µm·1000), its far end a poly stub `n<µm>`.
fn rail(arena: Allocator, loads: []const i64) !Layout {
    var l: Layout = .{};
    try l.rect(arena, "met1", 0, 0, 20_000, 1000);
    try l.label(arena, "met1_text", 5000, 500, "VDD");
    for (loads) |x| {
        try l.rect(arena, "mk", x - 100, -100, x + 100, 100);
        try l.rect(arena, "poly", x - 100, -400, x + 100, -50);
        try l.label(arena, "poly_text", x, -225, try std.fmt.allocPrint(arena, "n{d}", .{@divTrunc(x, 1000)}));
    }
    return l;
}

/// One ERC run of the rail with loads at `loads`.
fn ercRun(arena: Allocator, text: []const u8, loads: []const i64, ref: ?[]const u8, power: ?[]const u8) !gpurify.Run {
    var f: Fixture = .init("erc/thermal", &.{"ERC-E15"}, text, .{ .erc = true });
    f.layout = try rail(arena, loads);
    f.intent = intent;
    f.reference = ref;
    f.power = power;
    return harness.run(arena, &f);
}

/// A run whose ERC stage ran and whose map converged.
fn expectMap(ran: *const gpurify.Run) !void {
    if (ran.summary.erc != .ran or !ran.outputs.thermal.solved) {
        std.debug.print("erc: {any}, map solved: {}\n", .{ ran.summary.erc, ran.outputs.thermal.solved });
        return error.TestUnexpectedResult;
    }
}

/// The ERC stage's refusal; fails unless it refused saying `cause`.
fn expectRefused(ran: *const gpurify.Run, cause: []const u8) !void {
    switch (ran.summary.erc) {
        .refused => |why| if (std.mem.indexOf(u8, why, cause) == null) {
            std.debug.print("refused: {s}\nwanted: {s}\n", .{ why, cause });
            return error.TestUnexpectedResult;
        },
        else => {
            std.debug.print("erc: {any}, wanted refused: {s}\n", .{ ran.summary.erc, cause });
            return error.TestUnexpectedResult;
        },
    }
}

/// The text between the first `open` in `line` and the `close` after it.
fn between(line: []const u8, open: []const u8, close: []const u8) ?[]const u8 {
    const a = (std.mem.indexOf(u8, line, open) orelse return null) + open.len;
    const b = std.mem.indexOfPos(u8, line, a, close) orelse return null;
    return line[a..b];
}

/// The `TH.map` findings' markers and measured values in the text report.
fn printedFindings(arena: Allocator, text: []const u8) ![]const Printed {
    var out: std.ArrayList(Printed) = .empty;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        if (!std.mem.startsWith(u8, line, "  TH.map ")) continue;
        try out.append(arena, .{ .at = between(line, " at (", ")").?, .kelvin = between(line, " measured ", " against").? });
    }
    return out.items;
}

/// The wire table's first points and temperatures in the text report.
fn printedWires(arena: Allocator, text: []const u8, header: []const u8) ![]const Printed {
    var out: std.ArrayList(Printed) = .empty;
    var lines = std.mem.splitScalar(u8, text, '\n');
    var in_table = false;
    while (lines.next()) |line| {
        if (std.mem.eql(u8, line, header)) {
            in_table = true;
            continue;
        }
        if (!in_table or !std.mem.startsWith(u8, line, "  met1 (")) continue;
        const words_end = std.mem.lastIndexOf(u8, line, " K").?;
        const kelvin_at = std.mem.lastIndexOfScalar(u8, line[0..words_end], ' ').? + 1;
        try out.append(arena, .{ .at = between(line, "(", ")").?, .kelvin = line[kelvin_at..words_end] });
    }
    return out.items;
}

test "the text report's wire table prints each finding's own temperature at its marker" {
    // Oracle: the row's findings, the same report's other table: the limit
    // is the sink's temperature, so every wire is a finding, and each
    // finding's printed marker and measured value appear, character for
    // character, as one wire row's first point and temperature; each row's
    // printed temperature reads back as the exact f64 the map holds.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const ran = try ercRun(arena, try deck(arena, 2, "0.0039", "0"), &.{ 12_000, 14_000, 18_000 }, null, null);
    try expectMap(&ran);
    const o = &ran.outputs;
    var buf: std.Io.Writer.Allocating = .init(arena);
    try exported.text.writeViolations(&buf.writer, &ran.loaded.strings, &ran.loaded.deck.deck.layers, ran.loaded.grid, &o.violations, &o.waived);
    try exported.thermal.writeText(&buf.writer, &ran.loaded.strings, &ran.loaded.deck.deck.layers, &o.thermal);
    const header = try std.fmt.allocPrint(arena, "thermal map TH.map: {d} wires", .{o.thermal.wireCount()});
    const wires = try printedWires(arena, buf.written(), header);
    const findings = try printedFindings(arena, buf.written());
    try testing.expect(wires.len > 1);
    try testing.expectEqual(o.thermal.wireCount(), wires.len);
    try testing.expectEqual(wires.len, findings.len);
    for (wires, o.thermal.wire_k.items) |w, kelvin| try testing.expectEqual(kelvin, try std.fmt.parseFloat(f64, w.kelvin));
    for (findings) |f| {
        const hit = for (wires) |w| {
            if (std.mem.eql(u8, w.at, f.at) and std.mem.eql(u8, w.kelvin, f.kelvin)) break true;
        } else false;
        if (!hit) {
            std.debug.print("finding at ({s}) measuring {s} has no wire row\n{s}", .{ f.at, f.kelvin, buf.written() });
            return error.TestUnexpectedResult;
        }
    }
}

test "the JSON report's thermal key holds each finding's own temperature at its marker" {
    // Oracle: the row's findings in the same JSON document, read back with
    // std.json: every `TH.map` violation's `at` and `measured.value` are
    // one wire's `from` and `temperature.value`, and the wires are as many
    // as the findings. A run's report without a map is byte for byte the
    // report `writeReport` writes (no `thermal` key).
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const ran = try ercRun(arena, try deck(arena, 2, "0.0039", "0"), &.{ 12_000, 14_000, 18_000 }, null, null);
    try expectMap(&ran);
    const o = &ran.outputs;
    const header: exported.Header = .{ .tool_version = "t", .deck_path = "d", .layout_path = "l" };
    const layers = &ran.loaded.deck.deck.layers;
    var with: std.Io.Writer.Allocating = .init(arena);
    try exported.json.writeReportWith(&with.writer, &header, &ran.loaded.strings, layers, ran.loaded.grid, &o.violations, &o.waived, o.runs.items, o.run_domain.items, o.refusals.items, ran.summary, &o.thermal);
    const doc = try std.json.parseFromSliceLeaky(std.json.Value, arena, with.written(), .{});
    const thermal = doc.object.get("thermal").?.object;
    try testing.expectEqualStrings("TH.map", thermal.get("rule").?.string);
    const wires = thermal.get("wires").?.array.items;
    try testing.expectEqual(o.thermal.wireCount(), wires.len);
    var found: usize = 0;
    for (doc.object.get("violations").?.array.items) |v| {
        if (!std.mem.eql(u8, v.object.get("rule").?.string, "TH.map")) continue;
        const at = v.object.get("at").?.object;
        const kelvin = v.object.get("measured").?.object.get("value").?;
        const hit = for (wires) |w| {
            const from = w.object.get("from").?.object;
            if (number(from.get("x").?) == number(at.get("x").?) and number(from.get("y").?) == number(at.get("y").?) and
                number(w.object.get("temperature").?.object.get("value").?) == number(kelvin)) break true;
        } else false;
        try testing.expect(hit);
        found += 1;
    }
    try testing.expectEqual(wires.len, found);

    var without: std.Io.Writer.Allocating = .init(arena);
    try exported.json.writeReport(&without.writer, &header, &ran.loaded.strings, layers, ran.loaded.grid, &o.violations, &o.waived, o.runs.items, o.run_domain.items, o.refusals.items, ran.summary);
    var none: std.Io.Writer.Allocating = .init(arena);
    const unsolved: @TypeOf(o.thermal) = .{};
    try exported.json.writeReportWith(&none.writer, &header, &ran.loaded.strings, layers, ran.loaded.grid, &o.violations, &o.waived, o.runs.items, o.run_domain.items, o.refusals.items, ran.summary, &unsolved);
    try testing.expectEqualStrings(without.written(), none.written());
    try testing.expect(std.mem.indexOf(u8, without.written(), "\"thermal\"") == null);
}

test "the grid file read back gives the map's cells and its heat balance" {
    // Oracle: conservation of energy on the file alone: from its own stack
    // lines, every substrate cell loses (T − T_sink) · a² / (t₀/2k₀) to the
    // sink and every top cell (T − T_amb) · a² / (t_top/2k_top + 1/h) to the
    // ambient through the film, the sides adiabatic, so their sum is the
    // file's total watts, within the solve's residual (1e-10 of the power).
    // Every cell's temperature and watts read back as the map's exact f64.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const ran = try ercRun(arena, try deck(arena, 2, "0.0039", "100000"), &.{ 12_000, 14_000, 18_000 }, null, null);
    try expectMap(&ran);
    const t = &ran.outputs.thermal;
    var buf: std.Io.Writer.Allocating = .init(arena);
    try exported.thermal.writeGrid(&buf.writer, t);

    var lines = std.mem.splitScalar(u8, buf.written(), '\n');
    try testing.expectEqualStrings("gpurify-thermal-map 1", lines.next().?);
    var head = std.mem.tokenizeScalar(u8, lines.next().?, ' ');
    try testing.expectEqualStrings("cell", head.next().?);
    const a = try std.fmt.parseFloat(f64, head.next().?) * 1e-9;
    for (0..3) |_| _ = head.next().?; // origin x y
    try testing.expectEqualStrings("nx", head.next().?);
    const nx = try std.fmt.parseInt(usize, head.next().?, 10);
    try testing.expectEqualStrings("ny", head.next().?);
    const ny = try std.fmt.parseInt(usize, head.next().?, 10);
    try testing.expectEqualStrings("slabs", head.next().?);
    const slabs = try std.fmt.parseInt(usize, head.next().?, 10);
    try testing.expect(nx * ny > 1 and slabs == 2);
    var bounds = std.mem.tokenizeScalar(u8, lines.next().?, ' ');
    _ = bounds.next();
    const sink = try std.fmt.parseFloat(f64, bounds.next().?);
    _ = bounds.next();
    const ambient = try std.fmt.parseFloat(f64, bounds.next().?);
    _ = bounds.next();
    const film = try std.fmt.parseFloat(f64, bounds.next().?);
    try testing.expectEqual(1e5, film);
    var thickness: [2]f64 = undefined;
    var conductivity: [2]f64 = undefined;
    for (0..slabs) |z| {
        var w = std.mem.tokenizeScalar(u8, lines.next().?, ' ');
        for (0..3) |_| _ = w.next();
        thickness[z] = try std.fmt.parseFloat(f64, w.next().?);
        _ = w.next();
        conductivity[z] = try std.fmt.parseFloat(f64, w.next().?);
    }
    try testing.expectEqualStrings("# slab row column kelvin watts", lines.next().?);
    const g_sink = a * a / (thickness[0] / (2.0 * conductivity[0]));
    const g_film = a * a / (thickness[1] / (2.0 * conductivity[1]) + 1.0 / film);
    var leaving: f64 = 0.0;
    var put: f64 = 0.0;
    var cells: usize = 0;
    while (lines.next()) |line| {
        if (line.len == 0) continue;
        var w = std.mem.tokenizeScalar(u8, line, ' ');
        const z = try std.fmt.parseInt(usize, w.next().?, 10);
        const j = try std.fmt.parseInt(usize, w.next().?, 10);
        const i = try std.fmt.parseInt(usize, w.next().?, 10);
        const kelvin = try std.fmt.parseFloat(f64, w.next().?);
        const watts = try std.fmt.parseFloat(f64, w.next().?);
        try testing.expectEqual(cells, (z * ny + j) * nx + i);
        try testing.expectEqual(t.cell_k.items[cells], kelvin);
        try testing.expectEqual(t.cell_w.items[cells], watts);
        if (z == 0) leaving += g_sink * (kelvin - sink);
        if (z == slabs - 1) leaving += g_film * (kelvin - ambient);
        put += watts;
        cells += 1;
    }
    try testing.expectEqual(nx * ny * slabs, cells);
    try testing.expect(put > 1e-3);
    try std.testing.expectApproxEqRel(put, leaving, 1e-8);
}

test "a power table's instance warms the wires by its power over the sink path" {
    // Oracle: superposition on the docs' worked rail (reference entry
    // ERC-E15): with no temperature coefficient the map is linear in its
    // sources, and one 20 µm cell holds the die, so P watts placed at R14's
    // device lift the substrate cell, and every wire over it, by
    // P · θ_sub, θ_sub = 10 µm / (2 · 148 W/(m·K) · (20 µm)²) by hand.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const text = try deck(arena, 20, "0", "0");
    const loads = [_]i64{ 12_000, 14_000, 18_000 };
    const base = try ercRun(arena, text, &loads, reference, null);
    try expectMap(&base);
    for ([_]f64{ 0.001, 0.004 }) |p| {
        const table = try std.fmt.allocPrint(arena, "# instance power, W\ninstance power\nR14 {e}\n", .{p});
        const warm = try ercRun(arena, text, &loads, reference, table);
        try expectMap(&warm);
        try testing.expectEqual(base.outputs.thermal.wireCount(), warm.outputs.thermal.wireCount());
        for (base.outputs.thermal.wire_k.items, warm.outputs.thermal.wire_k.items) |cool, hot| {
            try std.testing.expectApproxEqRel(p * theta_sub_20um, hot - cool, 1e-9);
        }
    }
}

test "a power table naming an instance the layout lacks is refused by its name" {
    // Oracle: the refusal contract (power_table.zig's module doc, catalog
    // ERC-E15): R99 is no device of the reference; R18 is one the layout
    // does not draw, so LVS leaves it unpaired; without a reference nothing
    // places an instance at all; a negative power is refused by its line.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const text = try deck(arena, 20, "0", "0");
    const all = [_]i64{ 12_000, 14_000, 18_000 };
    const two = [_]i64{ 12_000, 14_000 };
    const cases = [_]struct { loads: []const i64, ref: ?[]const u8, table: []const u8, cause: []const u8 }{
        .{ .loads = &all, .ref = reference, .table = "instance power\nR99 0.001\n", .cause = "--power: R99 is no device of the reference" },
        .{ .loads = &two, .ref = reference, .table = "instance power\nR18 0.001\n", .cause = "--power: R18 (r18) is a reference device LVS left unmatched" },
        .{ .loads = &all, .ref = null, .table = "instance power\nR14 0.001\n", .cause = "--power needs the reference netlist" },
        .{ .loads = &all, .ref = reference, .table = "instance power\nR14 -1\n", .cause = "--power: line 2: power -1 is not a finite number of watts at least 0" },
    };
    for (cases) |c| {
        const ran = try ercRun(arena, text, c.loads, c.ref, c.table);
        try expectRefused(&ran, c.cause);
    }
}
