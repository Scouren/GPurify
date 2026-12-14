//! GPurify's LVS against Netgen 1.5 (report F29) on every LVS fixture
//! (`tests/fixtures/lvs/<id>.gds` against `tests/fixtures/lvs_refs/<id>.spice`
//! under `tests/fixtures/params.deck`): GPurify extracts the layout, writes
//! what it extracted as a SPICE `.subckt` (devices, terminals on their nets,
//! `w` and `l`; nothing of its LVS), and Netgen compares that with the same
//! schematic. Per case, held to the ledger `tests/xcheck/netgen.tsv`
//! (values.zig), keyed `<id> <what> -`:
//! - `verdict`: GPurify's LVS verdict against Netgen's (1 match, 2 mismatch;
//!   Netgen's is a match when its top cell's netlists match, uniquely or
//!   with symmetries, without a property error);
//! - `ref_devices`, `ref_nets`: the schematic's device and net counts as
//!   GPurify read it against Netgen's (its `Contents of circuit 2`, less the
//!   tied bulk net below);
//! - `lay_devices`: the devices GPurify extracted against what Netgen read
//!   from the written netlist (its `Contents of circuit 1`), the writer's
//!   own check.
//! Built only with `-Dcomparison-tests=true`; a missing `netgen` fails.
//!
//! Both are asked the same question, GPurify's LVS as params.deck states it:
//! - Netgen's setup is `permute default` (a MOS's source and drain swap, as
//!   GPurify's LVS treats them) and each model's `w` and `l` compared to the
//!   deck's own `lvs tolerance default relative 2%`.
//! - GPurify compares a parameter only when both sides state it
//!   (`lvs.parameter_mismatch`); Netgen calls a parameter one side lacks a
//!   property error, so where the schematic states no `w` or `l` the setup
//!   deletes both, the same rule.
//! - params.deck's MOS have no bulk terminal and GPurify drops the
//!   schematic's bulks; Netgen keeps a MOS's four terminals, so both
//!   netlists handed to it tie every bulk to one net, `bulk`, not a pin.
//! - Without `lvs ports_by_name` (params.deck has none) GPurify pairs nets by
//!   structure, names only breaking ties; Netgen also matches the top cell's
//!   pins by name, which these fixtures' labels (`<cell>_n<k>`) never give,
//!   so its verdict is read from its netlist comparison, not its final line.
//!
//! Contents:
//! - `pub const Netgen`, `pub const bulk`
//! - `pub fn netgenOf(stdout: []const u8, summary: []const u8) !Netgen`, `pub fn matchOf(summary: []const u8) !bool`,
//!   `pub fn bulkTied(a: Allocator, schematic: []const u8) ![]const u8`
//!   (also blackbox_netgen.zig's)
//! - tests: every LVS fixture against Netgen

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const testing = std.testing;
const paths = @import("paths");
const gpurify = @import("gpurify");
const oracle = @import("testgen").oracle;
const values = @import("../foundry/values.zig");
const Problems = @import("../foundry/ledger.zig").Problems;
const gpa = testing.allocator;
const io = testing.io;

/// What Netgen made of one comparison.
pub const Netgen = struct { match: bool, lay_devices: u32, ref_devices: u32, ref_nets: u32 };

/// The net every MOS bulk is tied to in both netlists Netgen reads.
pub const bulk = "bulk";

const deck = "tests/fixtures/params.deck";

/// Netgen's setup: S/D permutation, then `w` and `l` at the deck's 2 %.
const setup =
    \\permute default
    \\property default
    \\foreach model {nfet_01v8 pfet_01v8 nfet_01v8_hvt nfet_01v8_lvt} {
    \\  foreach side {-circuit1 -circuit2} {
    \\    catch {property "$side $model" tolerance {w 0.02} {l 0.02}}
    \\
;

/// The setup's last lines where the schematic states `w` and `l`.
const compare_wl =
    \\  }
    \\}
    \\
;

/// The setup's last lines where it states neither: both deleted.
const delete_wl =
    \\    catch {property "$side $model" delete w l}
    \\  }
    \\}
    \\
;

/// Bound on LVS fixtures (there are 16).
const max_cases = 64;

/// Netgen's verdict from its comparison file `summary` and its counts from
/// its log `stdout`; the reference's net count less the tied bulk net.
pub fn netgenOf(stdout: []const u8, summary: []const u8) !Netgen {
    var out: Netgen = .{ .match = false, .lay_devices = 0, .ref_devices = 0, .ref_nets = 0 };
    const first = std.mem.indexOf(u8, stdout, "Contents of circuit 1:") orelse return error.TestNetgenOutput;
    const second = std.mem.indexOf(u8, stdout, "Contents of circuit 2:") orelse return error.TestNetgenOutput;
    out.lay_devices = try countAfter(stdout[first..second], " contains ", " device instances.");
    out.ref_devices = try countAfter(stdout[second..], " contains ", " device instances.");
    out.ref_nets = try countAfter(stdout[second..], "Circuit contains ", " nets.");
    if (out.ref_nets == 0) return error.TestNetgenOutput;
    out.ref_nets -= 1;
    out.match = try matchOf(summary);
    return out;
}

/// Netgen's verdict from its comparison file `summary`: the top cell's
/// comparison is the last, its result the line after its summary table,
/// a match without a property error.
pub fn matchOf(summary: []const u8) !bool {
    const at = std.mem.lastIndexOf(u8, summary, "Subcircuit summary:") orelse return error.TestNetgenOutput;
    assert(at < summary.len);
    var lines = std.mem.splitScalar(u8, summary[at..], '\n');
    var budget: u32 = 1 << 16;
    while (lines.next()) |line| : (budget -= 1) {
        assert(budget > 0);
        if (!std.mem.startsWith(u8, line, "Netlists ")) continue;
        return std.mem.startsWith(u8, line, "Netlists match") and std.mem.indexOf(u8, line, "property error") == null;
    }
    return error.TestNetgenOutput;
}

/// `schematic` with each MOS card's bulk (its fifth word) tied to `bulk`.
pub fn bulkTied(a: Allocator, schematic: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var lines = std.mem.splitScalar(u8, schematic, '\n');
    var budget: u32 = 1 << 20;
    while (lines.next()) |line| : (budget -= 1) {
        assert(budget > 0);
        if (line.len == 0 or (line[0] != 'M' and line[0] != 'm')) {
            try out.print(a, "{s}\n", .{line});
            continue;
        }
        var words = std.mem.tokenizeAny(u8, line, " \t\r");
        var k: u32 = 0;
        while (words.next()) |word| : (k += 1) try out.print(a, "{s}{s}", .{ if (k == 0) "" else " ", if (k == 4) bulk else word });
        if (k < 6) return error.TestShortMosCard;
        try out.append(a, '\n');
    }
    return out.items;
}

// ---- private ----

/// The extracted layout of `run` as a `.subckt` named `top`: each labelled
/// net a pin under its first name, every other net `n<id>`; each MOS
/// `M<k> d g s bulk model w=… l=…` in µm.
fn extractedSpice(a: Allocator, run: *const gpurify.Run, top: []const u8) ![]const u8 {
    var out: std.Io.Writer.Allocating = .init(a);
    const w = &out.writer;
    const nets = run.extracted.nets.netCount();
    const names = try a.alloc([]const u8, nets);
    var pins: std.ArrayList(u8) = .empty;
    for (names, 0..) |*n, i| {
        const id: @import("check").topology.NetId = @fromBackingInt(@intCast(i));
        n.* = if (run.extracted.ports.nameOf(id)) |s| run.loaded.strings.resolve(s) else try a.print("n{d}", .{i});
        if (run.extracted.ports.nameOf(id) != null) try pins.print(a, " {s}", .{n.*});
    }
    try w.print(".subckt {s}{s}\n", .{ top, pins.items });
    const d = &run.extracted.devices;
    const per_um: f64 = @floatFromInt(run.loaded.grid.dbu_per_um);
    for (0..d.len()) |k| {
        const id: @import("check").topology.DeviceId = @fromBackingInt(@intCast(k));
        const t = d.terminalsOf(id);
        var role: [3]?u32 = @splat(null);
        for (t.nets, t.roles) |net, r| switch (r) {
            .drain => role[0] = @backingInt(net),
            .gate => role[1] = @backingInt(net),
            .source => role[2] = @backingInt(net),
            else => return error.TestUnsupportedDevice,
        };
        for (role) |r| if (r == null) return error.TestUnsupportedDevice;
        try w.print("M{d} {s} {s} {s} {s} {s}", .{ k, names[role[0].?], names[role[1].?], names[role[2].?], bulk, run.loaded.strings.resolve(d.model.items[k]) });
        const p = d.paramsOf(id);
        for (p.names, p.measures) |name, m| switch (name) {
            .width, .length => try w.print(" {s}={d}u", .{ if (name == .width) "w" else "l", @as(f64, @floatFromInt(m.length)) / per_um }),
            else => {},
        };
        try w.writeByte('\n');
    }
    try w.print(".ends {s}\n", .{top});
    return out.written();
}

/// The number between the first `before` and the `after` that ends its line.
fn countAfter(text: []const u8, before: []const u8, after: []const u8) !u32 {
    const end = std.mem.indexOf(u8, text, after) orelse return error.TestNetgenOutput;
    const start = (std.mem.lastIndexOf(u8, text[0..end], before) orelse return error.TestNetgenOutput) + before.len;
    return std.fmt.parseInt(u32, std.mem.trim(u8, text[start..end], " "), 10);
}

/// Whether any device line of a schematic states a `w` or an `l`.
fn statesWl(text: []const u8) bool {
    var lines = std.mem.splitScalar(u8, text, '\n');
    var budget: u32 = 1 << 20;
    while (lines.next()) |line| : (budget -= 1) {
        assert(budget > 0);
        if (line.len == 0 or (line[0] != 'M' and line[0] != 'm')) continue;
        var words = std.mem.tokenizeAny(u8, line, " \t\r");
        while (words.next()) |word| {
            if (word.len > 2 and word[1] == '=' and (std.ascii.toLower(word[0]) == 'w' or std.ascii.toLower(word[0]) == 'l')) return true;
        }
    }
    return false;
}

/// The first `.subckt` name of a schematic.
fn topOf(text: []const u8) ![]const u8 {
    const at = std.mem.indexOf(u8, text, ".subckt ") orelse return error.TestNoSubckt;
    var words = std.mem.tokenizeAny(u8, text[at + ".subckt ".len ..], " \t\n");
    return words.next() orelse error.TestNoSubckt;
}

test "netgen: every LVS fixture's verdict and counts against Netgen's" {
    // Oracle: Netgen 1.5 comparing GPurify's extracted netlist with the
    // same schematic (the module doc), case by case of tests/xcheck/netgen.tsv.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var root = try std.Io.Dir.cwd().openDir(io, paths.root, .{ .iterate = true });
    defer root.close(io);
    const rel = "tests/xcheck/netgen.tsv";
    var problems: Problems = .empty;
    const rows = try values.read(a, rel, try root.readFileAlloc(io, rel, a, .unlimited), &problems);
    var ids: std.ArrayList([]const u8) = .empty;
    {
        var dir = try root.openDir(io, "tests/fixtures/lvs", .{ .iterate = true });
        defer dir.close(io);
        var it = dir.iterate();
        while (try it.next(io)) |e| if (std.mem.endsWith(u8, e.name, ".gds")) try ids.append(a, try a.dupe(u8, e.name[0 .. e.name.len - 4]));
    }
    assert(ids.items.len <= max_cases);
    std.mem.sort([]const u8, ids.items, {}, struct {
        fn less(_: void, x: []const u8, y: []const u8) bool {
            return std.mem.order(u8, x, y) == .lt;
        }
    }.less);
    var measured: std.ArrayList(values.Measured) = .empty;
    var report: std.Io.Writer.Allocating = .init(a);
    const log = &report.writer;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    for (ids.items) |id| {
        const reference = try a.print("tests/fixtures/lvs_refs/{s}.spice", .{id});
        const schematic = try root.readFileAlloc(io, reference, a, .unlimited);
        try tmp.dir.writeFile(io, .{ .sub_path = "ref.spice", .data = try bulkTied(a, schematic) });
        try tmp.dir.writeFile(io, .{ .sub_path = "setup.tcl", .data = try a.print("{s}{s}", .{ setup, if (statesWl(schematic)) compare_wl else delete_wl }) });
        var diag: gpurify.RunDiagnostic = .{};
        const run = try gpurify.run(gpa, a, io, root, .{ .layout = try a.print("tests/fixtures/lvs/{s}.gds", .{id}), .deck = deck, .reference = &.{reference} }, .{ .checks = .{ .lvs = true } }, &.{}, &diag);
        const top = try topOf(schematic);
        const written = try extractedSpice(a, &run, top);
        try tmp.dir.writeFile(io, .{ .sub_path = "lay.spice", .data = written });
        var odiag: oracle.Diagnostic = .{};
        const out = try oracle.run(a, io, tmp.dir, &.{ "netgen", "-batch", "lvs", try a.print("lay.spice {s}", .{top}), try a.print("ref.spice {s}", .{top}), "setup.tcl", "out.txt" }, 600, &odiag);
        const summary = try tmp.dir.readFileAlloc(io, "out.txt", a, .unlimited);
        const theirs = try netgenOf(out, summary);
        const ours_match = if (run.outputs.lvs) |t| t.verdict == .match else return error.TestNoLvs;
        const ref = &run.loaded.reference.?;
        const ours = [_]f64{ if (ours_match) 1 else 2, @floatFromInt(ref.device_model.items.len), @floatFromInt(ref.net_name.items.len), @floatFromInt(run.extracted.devices.len()) };
        if (ours_match != theirs.match) {
            const from = std.mem.indexOf(u8, summary, "Subcircuit summary:") orelse 0;
            try log.print("written:\n{s}netgen:\n{s}\n", .{ written, summary[from..][0..@min(summary.len - from, 2000)] });
        }
        const want = [_]f64{ if (theirs.match) 1 else 2, @floatFromInt(theirs.ref_devices), @floatFromInt(theirs.ref_nets), @floatFromInt(theirs.lay_devices) };
        for ([_][]const u8{ "verdict", "ref_devices", "ref_nets", "lay_devices" }, ours, want) |what, g, w| {
            try log.print("{s:<24} {s:<12} netgen {d:>4} ours {d:>4}\n", .{ id, what, w, g });
            try measured.append(a, .{ .key = try a.print("{s} {s} -", .{ id, what }), .want = w, .tolerance = 1e-9, .got = .{ .value = g } });
        }
    }
    try values.judgeInto(a, rel, rows, measured.items, &problems);
    if (problems.items.len != 0) std.debug.print("{s}", .{report.written()});
    for (problems.items) |p| std.debug.print("{s}\n", .{p});
    try testing.expectEqualDeep(@as([]const []const u8, &.{}), problems.items);
}
