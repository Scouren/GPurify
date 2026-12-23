//! A MOS's `w`, `l`, `as`, `ad`, `ps`, `pd` measured by its edges (`measure
//! edges`, catalog LVS-060) against KLayout's `DeviceExtractorMOS3Transistor`
//! and Magic's `extract` and `ext2spice` on the same cells (report L12).
//! KLayout draws each cell from the table below, extracts it and writes
//! the GDS that Magic (a two-layer technology of its own, `tech` below)
//! and GPurify (the deck below, `gate = diff and poly`, `sd = diff not
//! poly`, as KLayout's script derives them) read. Held to the ledger
//! `tests/xcheck/mos_measure.tsv` (values.zig), keyed `<cell>/<k> <tool>
//! <param>`:
//! - a cell's transistors ranked `k` by `w`, `l`, then their smaller
//!   diffusion area, per tool;
//! - `as`, `ps` the diffusion of smaller area (then perimeter) and `ad`,
//!   `pd` the other: which side a tool calls the source is arbitrary;
//! - lengths in µm, areas in µm²; KLayout writes them exactly (relative
//!   1e-9), Magic to six significant digits (relative 1e-5).
//! Built only with `-Dcomparison-tests=true`; a missing `klayout` or `magic`
//! fails.
//!
//! Contents: tests only.

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const testing = std.testing;
const gpurify = @import("gpurify");
const geom = @import("geom");
const DeviceTable = @import("check").topology.DeviceTable;
const oracle = @import("testgen").oracle;
const values = @import("../foundry/values.zig");
const Problems = @import("../foundry/ledger.zig").Problems;
const gpa = testing.allocator;
const io = testing.io;

/// One drawn cell: its `diff` and `poly` polygons, nm, counter-clockwise.
const Cell = struct { name: []const u8, diff: []const []const [2]i64, poly: []const []const [2]i64 };

const cells = [_]Cell{
    // A straight gate 150 long and 1000 wide.
    .{ .name = "straight", .diff = &.{box(-500, 0, 650, 1000)}, .poly = &.{box(0, -200, 150, 1200)} },
    // An L-shaped gate 150 thick cutting the diffusion in two.
    .{ .name = "bent", .diff = &.{box(-500, -500, 1000, 1000)}, .poly = &.{&.{ .{ 0, -700 }, .{ 150, -700 }, .{ 150, 450 }, .{ 1200, 450 }, .{ 1200, 600 }, .{ 0, 600 } }} },
    // The straight gate with a notch 50 deep and 200 long on its drain side.
    .{ .name = "notched", .diff = &.{box(-500, 0, 650, 1000)}, .poly = &.{&.{ .{ 0, -200 }, .{ 150, -200 }, .{ 150, 400 }, .{ 100, 400 }, .{ 100, 600 }, .{ 150, 600 }, .{ 150, 1200 }, .{ 0, 1200 } }} },
    // The straight cell's diffusion drawn as four abutting rectangles.
    .{ .name = "pieced", .diff = &.{ box(-500, 0, -200, 1000), box(-200, 0, 400, 600), box(-200, 600, 650, 1000), box(400, 0, 650, 600) }, .poly = &.{box(0, -200, 150, 1200)} },
    // Two fingers sharing the diffusion between them.
    .{ .name = "fingers", .diff = &.{box(-500, 0, 1300, 1000)}, .poly = &.{ box(0, -200, 150, 1200), box(650, -200, 800, 1200) } },
};

const deck =
    \\grid 1nm
    \\layer diff = gds(1, 0)
    \\layer poly = gds(2, 0)
    \\layer gate = diff and poly
    \\layer sd = diff not poly
    \\connect conductors [sd, poly]
    \\connect touch_within_layer
    \\device mos gate model "nfet" terminals [poly, sd, sd] measure edges
    \\
;

/// Magic's technology: diffusion, poly, and the transistor where they
/// cross, read from GDS 1/0 and 2/0 at 1 nm; one `mosfet` device.
const tech =
    \\tech
    \\  format 35
    \\  mosmeasure
    \\end
    \\version
    \\  version 1
    \\  description "two layers and an n-channel transistor, for W, L, AS, AD, PS, PD"
    \\end
    \\planes
    \\  active
    \\end
    \\types
    \\  active ndiff
    \\  active poly
    \\  active ntransistor
    \\end
    \\contact
    \\end
    \\styles
    \\  styletype mos
    \\  ndiff 2
    \\  poly 1
    \\  ntransistor 4
    \\end
    \\compose
    \\end
    \\connect
    \\  ndiff ndiff
    \\  poly ntransistor
    \\end
    \\cifoutput
    \\style gds
    \\  scalefactor 1 nanometers
    \\  layer DIFF ndiff,ntransistor
    \\    calma 1 0
    \\  layer POLY poly,ntransistor
    \\    calma 2 0
    \\end
    \\cifinput
    \\style gds
    \\  scalefactor 1 nanometers
    \\  layer ntransistor DIFF
    \\    and POLY
    \\  layer ndiff DIFF
    \\    and-not POLY
    \\  layer poly POLY
    \\    and-not DIFF
    \\  calma DIFF 1 0
    \\  calma POLY 2 0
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
    \\  resist ndiff 1000
    \\  resist poly 1000
    \\  device mosfet nfet ntransistor ndiff ndiff space Gnd!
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

/// KLayout's extraction, the cell drawn from `DIFF` and `POLY` (lists of
/// rings) first and written to `<name>.gds`; one line per transistor.
const klayout_script =
    \\import pya
    \\def extract(name, diff, poly):
    \\    ly = pya.Layout()
    \\    ly.dbu = 0.001
    \\    top = ly.create_cell(name)
    \\    ld = ly.layer(1, 0)
    \\    lp = ly.layer(2, 0)
    \\    for ring in diff:
    \\        top.shapes(ld).insert(pya.Polygon([pya.Point(x, y) for x, y in ring]))
    \\    for ring in poly:
    \\        top.shapes(lp).insert(pya.Polygon([pya.Point(x, y) for x, y in ring]))
    \\    ly.write(name + ".gds")
    \\    l2n = pya.LayoutToNetlist(pya.RecursiveShapeIterator(ly, top, []))
    \\    rdiff = l2n.make_layer(ld, "diff")
    \\    rpoly = l2n.make_layer(lp, "poly")
    \\    rgate = rdiff & rpoly
    \\    rsd = rdiff - rgate
    \\    ex = pya.DeviceExtractorMOS3Transistor("NMOS")
    \\    l2n.extract_devices(ex, {"SD": rsd, "G": rgate, "P": rpoly})
    \\    l2n.connect(rsd)
    \\    l2n.connect(rpoly)
    \\    l2n.extract_netlist()
    \\    for c in l2n.netlist().each_circuit():
    \\        for d in c.each_device():
    \\            print("DEV " + " ".join("%s=%.17g" % (p, d.parameter(p)) for p in ("W", "L", "AS", "AD", "PS", "PD")))
    \\
;

/// Bound on one tool run, seconds.
const limit_s = 120;

/// One transistor's six values, µm and µm², in the ledger's side order.
const Six = [6]f64;

const names = [6][]const u8{ "w", "l", "as", "ad", "ps", "pd" };

// ---- private ----

fn box(xlo: i64, ylo: i64, xhi: i64, yhi: i64) []const [2]i64 {
    return &.{ .{ xlo, ylo }, .{ xhi, ylo }, .{ xhi, yhi }, .{ xlo, yhi } };
}

/// `v` with its two sides ordered: the smaller area (then perimeter) first.
fn canonical(v: Six) Six {
    var out = v;
    if (v[3] < v[2] or (v[3] == v[2] and v[5] < v[4])) {
        out[2] = v[3];
        out[3] = v[2];
        out[4] = v[5];
        out[5] = v[4];
    }
    return out;
}

fn lessSix(_: void, a: Six, b: Six) bool {
    for ([_]usize{ 0, 1, 2 }) |i| if (a[i] != b[i]) return a[i] < b[i];
    return false;
}

/// The script's lines for `cell`: one `extract(...)` call.
fn scriptCall(a: Allocator, cell: Cell) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    try out.print(a, "extract(\"{s}\", [", .{cell.name});
    for (cell.diff) |ring| try ringText(a, &out, ring);
    try out.appendSlice(a, "], [");
    for (cell.poly) |ring| try ringText(a, &out, ring);
    try out.appendSlice(a, "])\n");
    return out.items;
}

fn ringText(a: Allocator, out: *std.ArrayList(u8), ring: []const [2]i64) !void {
    try out.append(a, '[');
    for (ring) |p| try out.print(a, "({d}, {d}),", .{ p[0], p[1] });
    try out.appendSlice(a, "],");
}

/// KLayout's transistors from its `DEV` lines.
fn klayoutOf(a: Allocator, stdout: []const u8) ![]Six {
    var out: std.ArrayList(Six) = .empty;
    var lines = std.mem.splitScalar(u8, stdout, '\n');
    var budget: u32 = 1 << 16;
    while (lines.next()) |line| : (budget -= 1) {
        assert(budget > 0);
        if (!std.mem.startsWith(u8, line, "DEV ")) continue;
        var six: Six = undefined;
        var words = std.mem.tokenizeScalar(u8, line[4..], ' ');
        for (&six) |*v| {
            const word = words.next() orelse return error.TestKlayoutOutput;
            const eq = std.mem.indexOfScalar(u8, word, '=') orelse return error.TestKlayoutOutput;
            v.* = try std.fmt.parseFloat(f64, word[eq + 1 ..]);
        }
        try out.append(a, six);
    }
    return out.items;
}

/// Magic's transistors from its SPICE deck (`M` cards and their `+`
/// continuations), metres and square metres to µm and µm².
fn magicOf(a: Allocator, spice: []const u8) ![]Six {
    var out: std.ArrayList(Six) = .empty;
    var lines = std.mem.splitScalar(u8, spice, '\n');
    var current: ?Six = null;
    var budget: u32 = 1 << 16;
    while (lines.next()) |line| : (budget -= 1) {
        assert(budget > 0);
        const card = line.len > 0 and (line[0] == 'M' or line[0] == 'm');
        if (card or (line.len > 0 and line[0] != '+')) {
            if (current) |c| try out.append(a, c);
            current = if (card) @splat(std.math.nan(f64)) else null;
        }
        if (current == null) continue;
        var words = std.mem.tokenizeAny(u8, line, " \t\r+");
        while (words.next()) |word| {
            const eq = std.mem.indexOfScalar(u8, word, '=') orelse continue;
            const at = for (names, 0..) |n, i| {
                if (std.ascii.eqlIgnoreCase(n, word[0..eq])) break i;
            } else continue;
            const area = at == 2 or at == 3;
            current.?[at] = try siValue(word[eq + 1 ..]) * @as(f64, if (area) 1e12 else 1e6);
        }
    }
    if (current) |c| try out.append(a, c);
    for (out.items) |six| for (six) |v| if (std.math.isNan(v)) return error.TestMagicOutput;
    return out.items;
}

/// A SPICE number with its scale suffix.
fn siValue(text: []const u8) !f64 {
    const scales = [_]struct { u8, f64 }{ .{ 'f', 1e-15 }, .{ 'p', 1e-12 }, .{ 'n', 1e-9 }, .{ 'u', 1e-6 }, .{ 'm', 1e-3 } };
    if (text.len > 0) for (scales) |s| if (std.ascii.toLower(text[text.len - 1]) == s[0]) {
        return try std.fmt.parseFloat(f64, text[0 .. text.len - 1]) * s[1];
    };
    return std.fmt.parseFloat(f64, text);
}

/// Ours, from the extracted device table, µm and µm².
fn oursOf(a: Allocator, d: *const DeviceTable, dbu_per_um: i64) ![]Six {
    const per_um: f64 = @floatFromInt(dbu_per_um);
    var out: std.ArrayList(Six) = .empty;
    for (0..d.len()) |k| {
        var six: Six = @splat(std.math.nan(f64));
        const p = d.paramsOf(@fromBackingInt(@intCast(k)));
        for (p.names, p.measures) |name, m| {
            const at: usize = switch (name) {
                .width => 0,
                .length => 1,
                .source_area => 2,
                .drain_area => 3,
                .source_perimeter => 4,
                .drain_perimeter => 5,
                else => continue,
            };
            const v: f64 = switch (m) {
                .length => |x| @floatFromInt(x),
                .area => |x| @floatFromInt(x),
                .count => |x| @floatFromInt(x),
                .length_share => |s| @as(f64, @floatFromInt(s.length)) / @as(f64, @floatFromInt(s.ways)),
                .area_share => |s| @as(f64, @floatFromInt(s.area)) / @as(f64, @floatFromInt(s.ways)),
                .length_ratio => |r| @as(f64, @floatFromInt(r.num)) / @as(f64, @floatFromInt(r.den)),
            };
            six[at] = if (at == 2 or at == 3) v / (per_um * per_um) else v / per_um;
        }
        try out.append(a, six);
    }
    return out.items;
}

fn ranked(list: []Six) []Six {
    for (list) |*s| s.* = canonical(s.*);
    std.mem.sort(Six, list, {}, lessSix);
    return list;
}

test "mos measure: w, l and the diffusions against KLayout and Magic" {
    // Oracle: KLayout's MOS3 device extractor and Magic's extraction on
    // the same GDS (the module doc), cell by cell of
    // tests/xcheck/mos_measure.tsv.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var root = try std.Io.Dir.cwd().openDir(io, @import("paths").root, .{});
    defer root.close(io);
    const rel = "tests/xcheck/mos_measure.tsv";
    var problems: Problems = .empty;
    const rows = try values.read(a, rel, try root.readFileAlloc(io, rel, a, .unlimited), &problems);
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "measure.deck", .data = deck });
    try tmp.dir.writeFile(io, .{ .sub_path = "mosmeasure.tech", .data = tech });
    var measured: std.ArrayList(values.Measured) = .empty;
    var report: std.Io.Writer.Allocating = .init(a);
    const log = &report.writer;
    for (cells) |cell| {
        try tmp.dir.writeFile(io, .{ .sub_path = "extract.py", .data = try a.print("{s}{s}", .{ klayout_script, try scriptCall(a, cell) }) });
        var kdiag: oracle.Diagnostic = .{};
        const kl = ranked(try klayoutOf(a, try oracle.run(a, io, tmp.dir, &.{ "klayout", "-b", "-r", "extract.py" }, limit_s, &kdiag)));
        const tcl = try a.print("gds read {s}.gds\nload {s}\nextract all\next2spice format ngspice\next2spice scale off\next2spice\nquit -noprompt\n", .{ cell.name, cell.name });
        try tmp.dir.writeFile(io, .{ .sub_path = "extract.tcl", .data = tcl });
        var mdiag: oracle.Diagnostic = .{};
        _ = try oracle.run(a, io, tmp.dir, &.{ "magic", "-dnull", "-noconsole", "-T", "./mosmeasure.tech", "extract.tcl" }, limit_s, &mdiag);
        const mg = ranked(try magicOf(a, try tmp.dir.readFileAlloc(io, try a.print("{s}.spice", .{cell.name}), a, .unlimited)));
        var strings: geom.StrTable = .empty;
        var ldiag: gpurify.LoadDiagnostic = .{};
        const die = try gpurify.loadDie(gpa, a, io, tmp.dir, try a.print("{s}.gds", .{cell.name}), "measure.deck", &strings, &ldiag);
        var ediag: gpurify.ExtractDiagnostic = .none;
        const extracted = try gpurify.extractLayout(gpa, a, &die.store, &die.deck.deck, &die.provenance, &ediag);
        const ours = ranked(try oursOf(a, &extracted.devices, die.grid.dbu_per_um));
        for ([_]struct { []const u8, []Six, f64 }{ .{ "klayout", kl, 1e-9 }, .{ "magic", mg, 1e-5 } }) |tool| {
            if (tool[1].len != ours.len) {
                try log.print("{s}: {s} found {d} transistors, ours {d}\n", .{ cell.name, tool[0], tool[1].len, ours.len });
                return error.TestTransistorCount;
            }
            for (tool[1], ours, 0..) |theirs, mine, k| for (names, theirs, mine) |param, want, got| {
                try log.print("{s}/{d} {s} {s}: theirs {d} ours {d}\n", .{ cell.name, k, tool[0], param, want, got });
                try measured.append(a, .{
                    .key = try a.print("{s}/{d} {s} {s}", .{ cell.name, k, tool[0], param }),
                    .want = want,
                    .tolerance = tool[2],
                    .got = if (std.math.isNan(got)) .{ .refused = "not measured" } else .{ .value = got },
                });
            };
        }
    }
    try values.judgeInto(a, rel, rows, measured.items, &problems);
    if (problems.items.len != 0) std.debug.print("{s}", .{report.written()});
    for (problems.items) |p| std.debug.print("{s}\n", .{p});
    try testing.expectEqualDeep(@as([]const []const u8, &.{}), problems.items);
}
