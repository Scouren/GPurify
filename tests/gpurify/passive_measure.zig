//! A resistor's `w` and `l` (`measure path`, catalog LVS-061) against
//! KLayout's `DeviceExtractorResistor` and Magic's `extract` and
//! `ext2spice`, and a bipolar's `ne`, `ae`, `pe`, `ab`, `pb`, `ac`, `pc`
//! (`measure emitters`, catalog LVS-064) against KLayout's
//! `DeviceExtractorBJT3Transistor`, its single-emitter devices folded by
//! `combine_devices`; on the same cells (report L13). KLayout draws each
//! cell from the table below, extracts it and writes the GDS that Magic (a
//! technology of its own, `tech` below) and GPurify (`deck` below) read.
//! Held to the ledger `tests/xcheck/passive_measure.tsv` (values.zig),
//! keyed `<cell> <tool> <param>`: lengths in µm, areas in µm²; KLayout
//! writes them exactly (relative 1e-9), Magic to its print (1e-5).
//!
//! Both tools count a resistor's bend as a whole square, so ours is read
//! under `corner 1` there; the cell `<name>.hall` is ours under the
//! deck's default, Hall's 0.559 squares, against the same tool values.
//! No tool here gives a capacitor's `w` and `l`: KLayout's capacitor
//! extractor states only its area and perimeter. Built only with
//! `-Dcomparison-tests=true`; a missing `klayout` or `magic` fails.
//!
//! Contents: tests only.

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const testing = std.testing;
const gpurify = @import("gpurify");
const geom = @import("geom");
const topology = @import("check").topology;
const DeviceParam = topology.device.DeviceParam;
const DeviceTable = topology.DeviceTable;
const oracle = @import("testgen").oracle;
const values = @import("../foundry/values.zig");
const Problems = @import("../foundry/ledger.zig").Problems;
const gpa = testing.allocator;
const io = testing.io;

/// One drawn cell: its rings by GDS layer, nm, counter-clockwise.
const Cell = struct { name: []const u8, kind: enum { resistor, bjt }, rings: []const struct { u8, []const [2]i64 } };

const cells = [_]Cell{
    .{ .name = "straight", .kind = .resistor, .rings = &.{ .{ 1, box(0, 0, 2000, 200) }, .{ 2, box(-300, 0, 0, 200) }, .{ 2, box(2000, 0, 2300, 200) } } },
    .{ .name = "bent", .kind = .resistor, .rings = &.{ .{ 1, &.{ .{ 0, 0 }, .{ 1000, 0 }, .{ 1000, 1000 }, .{ 800, 1000 }, .{ 800, 200 }, .{ 0, 200 } } }, .{ 2, box(-300, 0, 0, 200) }, .{ 2, box(800, 1000, 1000, 1300) } } },
    .{ .name = "snake", .kind = .resistor, .rings = &.{ .{ 1, &.{ .{ 0, 0 }, .{ 1000, 0 }, .{ 1000, 1000 }, .{ 2000, 1000 }, .{ 2000, 1200 }, .{ 800, 1200 }, .{ 800, 200 }, .{ 0, 200 } } }, .{ 2, box(-300, 0, 0, 200) }, .{ 2, box(2000, 1000, 2300, 1200) } } },
    .{ .name = "e1", .kind = .bjt, .rings = &(bjtRings(1)) },
    .{ .name = "e2", .kind = .bjt, .rings = &(bjtRings(2)) },
    .{ .name = "e4", .kind = .bjt, .rings = &(bjtRings(4)) },
    .{ .name = "lateral", .kind = .bjt, .rings = &.{ .{ 7, box(0, 0, 1200, 2000) }, .{ 8, box(300, 500, 500, 1500) }, .{ 9, box(1000, 0, 3000, 2000) } } },
    .{ .name = "inside", .kind = .bjt, .rings = &.{ .{ 7, box(0, 0, 3000, 2000) }, .{ 8, box(300, 500, 500, 1500) }, .{ 9, box(1000, 500, 2000, 1500) } } },
};

const deck =
    \\grid 1nm
    \\layer body = gds(1, 0)
    \\layer head = gds(2, 0)
    \\layer base = gds(7, 0)
    \\layer emit = gds(8, 0)
    \\layer coll = gds(9, 0)
    \\layer cont = gds(10, 0)
    \\layer strap = gds(11, 0)
    \\connect conductors [head, base, emit, coll, strap]
    \\connect touch_within_layer
    \\connect via cont [emit, strap]
    \\device resistor body model "r" terminals [head, head] measure path CORNER
    \\device bjt base model "npn" terminals [base, emit, coll] measure emitters
    \\
;

/// Magic's technology: a resistor body between two poly heads, read from
/// GDS 1/0 and 2/0 at 1 nm; one `resistor` device.
const tech =
    \\tech
    \\  format 35
    \\  passivemeasure
    \\end
    \\version
    \\  version 1
    \\  description "a resistor body between two heads, for w and l"
    \\end
    \\planes
    \\  active
    \\end
    \\types
    \\  active poly
    \\  active rpoly
    \\end
    \\contact
    \\end
    \\styles
    \\  styletype mos
    \\  poly 1
    \\  rpoly 2
    \\end
    \\compose
    \\end
    \\connect
    \\  poly poly
    \\end
    \\cifoutput
    \\style gds
    \\  scalefactor 1 nanometers
    \\  layer BODY rpoly
    \\    calma 1 0
    \\  layer HEAD poly
    \\    calma 2 0
    \\end
    \\cifinput
    \\style gds
    \\  scalefactor 1 nanometers
    \\  layer rpoly BODY
    \\  layer poly HEAD
    \\    and-not BODY
    \\  calma BODY 1 0
    \\  calma HEAD 2 0
    \\end
    \\drc
    \\end
    \\extract
    \\  style default
    \\  cscale 1
    \\  lambda 0.1
    \\  step 100
    \\  sidehalo 0
    \\  planeorder active 0
    \\  resist poly 1000
    \\  resist rpoly 100000
    \\  device resistor rmodel rpoly poly
    \\end
    \\wiring
    \\end
    \\router
    \\end
    \\plowing
    \\end
    \\plot
    \\end
    \\
;

/// KLayout's extraction: the cell drawn from `RINGS` (layer, ring) first
/// and written to `<name>.gds`; one `DEV` line of `name=value` per device.
const klayout_script =
    \\import pya
    \\def extract(name, kind, rings):
    \\    ly = pya.Layout()
    \\    ly.dbu = 0.001
    \\    top = ly.create_cell(name)
    \\    li = {}
    \\    for l in (1, 2, 7, 8, 9, 10, 11):
    \\        li[l] = ly.layer(l, 0)
    \\    for l, ring in rings:
    \\        top.shapes(li[l]).insert(pya.Polygon([pya.Point(x, y) for x, y in ring]))
    \\    ly.write(name + ".gds")
    \\    l2n = pya.LayoutToNetlist(pya.RecursiveShapeIterator(ly, top, []))
    \\    r = dict((l, l2n.make_layer(li[l], "l%d" % l)) for l in li)
    \\    if kind == "resistor":
    \\        l2n.extract_devices(pya.DeviceExtractorResistor("RES", 1.0), {"R": r[1], "C": r[2]})
    \\        l2n.connect(r[2])
    \\    else:
    \\        l2n.extract_devices(pya.DeviceExtractorBJT3Transistor("NPN"), {"C": r[9], "B": r[7], "E": r[8]})
    \\        for l in (7, 8, 9, 10, 11):
    \\            l2n.connect(r[l])
    \\        l2n.connect(r[8], r[10])
    \\        l2n.connect(r[10], r[11])
    \\    l2n.extract_netlist()
    \\    nl = l2n.netlist()
    \\    nl.combine_devices()
    \\    for c in nl.each_circuit():
    \\        for d in c.each_device():
    \\            print("DEV " + " ".join("%s=%.17g" % (p.name, d.parameter(p.name)) for p in d.device_class().parameter_definitions()))
    \\
;

/// Bound on one tool run, seconds.
const limit_s = 120;

/// The ledger's names of what each kind compares, KLayout's in capitals.
const resistor_params = [_]struct { []const u8, DeviceParam }{ .{ "w", .width }, .{ "l", .length } };
const bjt_params = [_]struct { []const u8, DeviceParam }{
    .{ "ne", .emitters },            .{ "ae", .emitter_area },   .{ "pe", .emitter_perimeter },
    .{ "ab", .base_area },           .{ "pb", .base_perimeter }, .{ "ac", .collector_area },
    .{ "pc", .collector_perimeter },
};

// ---- private ----

fn box(xlo: i64, ylo: i64, xhi: i64, yhi: i64) []const [2]i64 {
    return &.{ .{ xlo, ylo }, .{ xhi, ylo }, .{ xhi, yhi }, .{ xlo, yhi } };
}

/// KLayout's probe cells: `n` emitters 200 by 1000, 600 apart, each with a
/// contact to a strap; the base (600 n + 600) by 2000 inside a collector.
fn bjtRings(comptime n: i64) [3 + 2 * n]struct { u8, []const [2]i64 } {
    var out: [3 + 2 * n]struct { u8, []const [2]i64 } = undefined;
    out[0] = .{ 7, box(0, 0, 600 * n + 600, 2000) };
    out[1] = .{ 9, box(-1000, -1000, 600 * n + 1600, 3000) };
    out[2] = .{ 11, box(400, 1250, 600 * n + 500, 1450) };
    for (0..n) |k| {
        const x = 500 + 600 * @as(i64, @intCast(k));
        out[3 + 2 * k] = .{ 8, box(x, 500, x + 200, 1500) };
        out[4 + 2 * k] = .{ 10, box(x + 50, 1300, x + 150, 1400) };
    }
    return out;
}

/// The script's `extract(...)` call for `cell`.
fn scriptCall(a: Allocator, cell: Cell) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    try out.print(a, "extract(\"{s}\", \"{t}\", [", .{ cell.name, cell.kind });
    for (cell.rings) |r| {
        try out.print(a, "({d}, [", .{r[0]});
        for (r[1]) |p| try out.print(a, "({d}, {d}),", .{ p[0], p[1] });
        try out.appendSlice(a, "]),");
    }
    try out.appendSlice(a, "])\n");
    return out.items;
}

/// `name=value` of a KLayout `DEV` line or a Magic card, case ignored.
fn valueOf(line: []const u8, name: []const u8) !?f64 {
    var words = std.mem.tokenizeAny(u8, line, " \t\r+");
    while (words.next()) |word| {
        const eq = std.mem.indexOfScalar(u8, word, '=') orelse continue;
        if (!std.ascii.eqlIgnoreCase(word[0..eq], name)) continue;
        return try siValue(word[eq + 1 ..]);
    }
    return null;
}

/// A SPICE number with its scale suffix.
fn siValue(text: []const u8) !f64 {
    const scales = [_]struct { u8, f64 }{ .{ 'f', 1e-15 }, .{ 'p', 1e-12 }, .{ 'n', 1e-9 }, .{ 'u', 1e-6 }, .{ 'm', 1e-3 } };
    if (text.len > 0) for (scales) |s| if (std.ascii.toLower(text[text.len - 1]) == s[0]) {
        return try std.fmt.parseFloat(f64, text[0 .. text.len - 1]) * s[1];
    };
    return std.fmt.parseFloat(f64, text);
}

/// The one line of `text` starting with `prefix`; an error for none or two.
fn onlyLine(text: []const u8, prefix: []const u8) ![]const u8 {
    var found: ?[]const u8 = null;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| if (std.mem.startsWith(u8, line, prefix)) {
        if (found != null) return error.TestMoreThanOneDevice;
        found = line;
    };
    return found orelse error.TestNoDevice;
}

/// Our value of `param` on the one device of `d`, µm or µm²; null when
/// not measured.
fn oursOf(d: *const DeviceTable, param: DeviceParam, dbu_per_um: i64) !?f64 {
    if (d.len() != 1) return error.TestNotOneDevice;
    const per_um: f64 = @floatFromInt(dbu_per_um);
    const p = d.paramsOf(@fromBackingInt(0));
    for (p.names, p.measures) |name, m| {
        if (name != param) continue;
        return switch (m) {
            .count => |x| @floatFromInt(x),
            .area => |x| @as(f64, @floatFromInt(x)) / (per_um * per_um),
            .length => |x| @as(f64, @floatFromInt(x)) / per_um,
            .length_ratio => |r| @as(f64, @floatFromInt(r.num)) / @as(f64, @floatFromInt(r.den)) / per_um,
            .area_share, .length_share => error.TestUnexpectedShare,
        };
    }
    return null;
}

/// Ours on `cell`'s GDS (in `dir`) under `deck` with `corner` in place.
fn extracted(a: Allocator, dir: std.Io.Dir, cell: Cell, corner: []const u8) !struct { DeviceTable, i64 } {
    const text = try std.mem.replaceOwned(u8, a, deck, "CORNER", corner);
    try dir.writeFile(io, .{ .sub_path = "measure.deck", .data = text });
    var strings: geom.StrTable = .empty;
    var ldiag: gpurify.LoadDiagnostic = .{};
    const die = try gpurify.loadDie(gpa, a, io, dir, try a.print("{s}.gds", .{cell.name}), "measure.deck", &strings, &ldiag);
    var ediag: gpurify.ExtractDiagnostic = .none;
    const out = try gpurify.extractLayout(gpa, a, &die.store, &die.deck.deck, &die.provenance, &ediag);
    return .{ out.devices, die.grid.dbu_per_um };
}

fn note(a: Allocator, measured: *std.ArrayList(values.Measured), key: []const u8, want: ?f64, got: ?f64, tolerance: f64) !void {
    const theirs = want orelse return error.TestToolGaveNoValue;
    try measured.append(a, .{ .key = key, .want = theirs, .tolerance = tolerance, .got = if (got) |g| .{ .value = g } else .{ .refused = "not measured" } });
}

test "passive measure: a resistor's w and l and a bipolar's emitters against KLayout and Magic" {
    // Oracle: KLayout's resistor and BJT3 device extractors and Magic's
    // resistor extraction on the same GDS (the module doc), cell by cell of
    // tests/xcheck/passive_measure.tsv.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var root = try std.Io.Dir.cwd().openDir(io, @import("paths").root, .{});
    defer root.close(io);
    const rel = "tests/xcheck/passive_measure.tsv";
    var problems: Problems = .empty;
    const rows = try values.read(a, rel, try root.readFileAlloc(io, rel, a, .unlimited), &problems);
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "passivemeasure.tech", .data = tech });
    var measured: std.ArrayList(values.Measured) = .empty;
    for (cells) |cell| {
        try tmp.dir.writeFile(io, .{ .sub_path = "extract.py", .data = try a.print("{s}{s}", .{ klayout_script, try scriptCall(a, cell) }) });
        var kdiag: oracle.Diagnostic = .{};
        const kl = try onlyLine(try oracle.run(a, io, tmp.dir, &.{ "klayout", "-b", "-r", "extract.py" }, limit_s, &kdiag), "DEV ");
        switch (cell.kind) {
            .resistor => {
                const tcl = try a.print("gds read {s}.gds\nload {s}\nextract all\next2spice format ngspice\next2spice scale off\next2spice\nquit -noprompt\n", .{ cell.name, cell.name });
                try tmp.dir.writeFile(io, .{ .sub_path = "extract.tcl", .data = tcl });
                var mdiag: oracle.Diagnostic = .{};
                _ = try oracle.run(a, io, tmp.dir, &.{ "magic", "-dnull", "-noconsole", "-T", "./passivemeasure.tech", "extract.tcl" }, limit_s, &mdiag);
                const mg = try onlyLine(try tmp.dir.readFileAlloc(io, try a.print("{s}.spice", .{cell.name}), a, .unlimited), "R");
                for ([_][]const u8{ "corner 1", "" }, [_][]const u8{ "", ".hall" }) |corner, suffix| {
                    const ours = try extracted(a, tmp.dir, cell, corner);
                    for (resistor_params) |p| {
                        const got = try oursOf(&ours[0], p[1], ours[1]);
                        try note(a, &measured, try a.print("{s}{s} klayout {s}", .{ cell.name, suffix, p[0] }), try valueOf(kl, p[0]), got, 1e-9);
                        // Magic writes metres.
                        const m = if (try valueOf(mg, p[0])) |v| v * 1e6 else null;
                        try note(a, &measured, try a.print("{s}{s} magic {s}", .{ cell.name, suffix, p[0] }), m, got, 1e-5);
                    }
                }
            },
            .bjt => {
                const ours = try extracted(a, tmp.dir, cell, "");
                for (bjt_params) |p| {
                    const got = try oursOf(&ours[0], p[1], ours[1]);
                    try note(a, &measured, try a.print("{s} klayout {s}", .{ cell.name, p[0] }), try valueOf(kl, p[0]), got, 1e-9);
                }
            },
        }
    }
    try values.judgeInto(a, rel, rows, measured.items, &problems);
    for (measured.items) |m| if (problems.items.len != 0) std.debug.print("{s}: theirs {d} ours {any}\n", .{ m.key, m.want, m.got });
    for (problems.items) |p| std.debug.print("{s}\n", .{p});
    try testing.expectEqualDeep(@as([]const []const u8, &.{}), problems.items);
}
