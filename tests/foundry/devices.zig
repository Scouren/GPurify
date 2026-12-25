//! Every device a PDK ships a layout of, drawn once and extracted twice: by
//! the foundry's own LVS deck, run by KLayout, and by the shipped deck, whose
//! LVS then compares the two (-Dcomparison-tests=true). What each finds is a
//! row of `tests/xcheck/<deck>.devices.tsv`, held line by line, so a device
//! that is lost, renamed or found again fails until its row says so.
//!
//! The foundry's deck runs once a PDK, on all its layouts side by side
//! (devices.rb): it takes seconds to start and milliseconds a device. One run
//! has one set of switches, the options the shipped deck is written for; a
//! layout the foundry's own test runs with others says so in its rows, and
//! where the run finds nothing there, the two decks are not compared.
//!
//! Contents:
//! - `Source`, `Pdk`, `Drawn`, `Said`
//! - The sheet, the foundry's run on it, ours, the rows
//! - One test a PDK

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const gpurify = @import("gpurify");
const lvs = @import("check").lvs;
const paths = @import("paths");
const oracle = @import("testgen").oracle;
const klayout = @import("klayout.zig");
const ours = @import("ours.zig");
const pins = @import("pins.zig");
const record = @import("record.zig");
const Problems = @import("ledger.zig").Problems;
const gpa = testing.allocator;
const io = testing.io;

/// Who drew a layout: the foundry, or sky130_devices.rb where no layout of
/// the device is pinned.
const Source = enum { foundry, us };

/// A deck, the foundry's LVS script for it, the switches of the options the
/// shipped deck is written for, and the layouts the script stops on, which
/// then stay off the sheet.
const Pdk = struct { deck: []const u8, script: []const u8, switches: []const [2][]const u8, top: []const u8, stops: []const []const u8 = &.{} };

/// A layout, its one top cell and the `gds` pairs it draws.
const Drawn = struct {
    path: []const u8,
    source: Source,
    top: []const u8 = "",
    pairs: []const [2]u16 = &.{},
    /// The switches the foundry's own test of it sets to another value than
    /// this run's, `-` for none.
    switches: []const u8 = "-",
};

/// How often each model is found, by its name in lower case.
const Models = std.StringArrayHashMapUnmanaged(u32);

/// What the shipped deck says of one layout.
const Said = struct {
    models: Models = .empty,
    /// The `*.unrecognised` rows it refused, by the name before the dot.
    refused: []const u8 = "-",
    /// `lvs.terminal_net` found a recognised device with a terminal on no net.
    unwired: bool = false,
    /// The comparison with the foundry's netlist, in one word.
    verdict: []const u8,
};

/// Switches of a foundry test that do not change which devices there are:
/// how fingers join, and that nets of one label are one.
const joining = [_][]const u8{ "combine", "implicit_connect" };

/// The most layouts one PDK draws.
const max_layouts = 512;
/// The foundry deck's wall-clock bound; gf180mcu's sheet takes minutes.
const limit_s = 3600;

// ---- private ----

/// Every layout under `dir`, in the order of their paths.
fn listInto(a: Allocator, dir: []const u8, comptime ext: []const u8, source: Source, out: *std.ArrayList(Drawn)) !void {
    for (try pins.filesUnder(a, dir, ext)) |path| try out.append(a, .{ .path = path, .source = source });
    try testing.expect(out.items.len <= max_layouts);
}

/// What the test file of `path` sets otherwise than `pdk` does. IHP keeps one
/// beside the layout (`<name>.yaml`), gf180mcu one a directory
/// (`../config/default.yaml`); both write a line `<name>:` and under it, one
/// a line and further in, `<switch>: <value>`.
fn switchesOf(a: Allocator, pdk: *const Pdk, path: []const u8) ![]const u8 {
    const dir = std.fs.path.dirname(path).?;
    const file = std.fs.path.basename(path);
    const name = file[0..std.mem.find(u8, file, ".gds").?];
    const text = for ([_][]const u8{ try std.fmt.allocPrint(a, "{s}/{s}.yaml", .{ dir, name }), try std.fmt.allocPrint(a, "{s}/../config/default.yaml", .{dir}) }) |config| {
        break std.Io.Dir.cwd().readFileAlloc(io, config, a, .unlimited) catch |e| switch (e) {
            error.FileNotFound => continue,
            else => return e,
        };
    } else return "-";
    var found: std.ArrayList([]const u8) = .empty;
    var named = false;
    var lines = std.mem.tokenizeAny(u8, text, "\r\n");
    while (lines.next()) |line| {
        const word = std.mem.trim(u8, line, " \t\"");
        if (word.len == 0 or word[0] == '#') continue;
        const colon = std.mem.findScalar(u8, word, ':') orelse return error.TestHelperOutput;
        const key = std.mem.trim(u8, word[0..colon], " \t\"-");
        const value = std.mem.trim(u8, word[colon + 1 ..], " \t\"");
        if (value.len == 0 or value[0] == '{') {
            named = std.mem.eql(u8, key, name);
            continue;
        }
        if (!named) continue;
        const same = for (joining) |j| {
            if (std.mem.eql(u8, key, j)) break true;
        } else for (pdk.switches) |s| {
            if (std.mem.eql(u8, key, s[0])) break std.mem.eql(u8, value, s[1]);
        } else return error.TestHelperOutput;
        if (!same) try found.append(a, try std.fmt.allocPrint(a, "{s}={s}", .{ key, value }));
    }
    return if (found.items.len == 0) "-" else std.mem.join(a, ",", found.items);
}

/// Places `drawn` on one sheet, all but `stops`, and reads each one's top cell and pairs.
fn placed(a: Allocator, dir: std.Io.Dir, root: []const u8, stops: []const []const u8, drawn: []Drawn) !void {
    var list: std.ArrayList(u8) = .empty;
    for (drawn) |d| try list.print(a, "{s}\n", .{d.path});
    try dir.writeFile(io, .{ .sub_path = "list", .data = list.items });
    try klayout.klayout(a, try script(a, "devices.rb"), &.{
        "-rd", "mode=sheet",
        "-rd", try std.fmt.allocPrint(a, "list={s}/list", .{root}),
        "-rd", try std.fmt.allocPrint(a, "out={s}/sheet.gds", .{root}),
        "-rd", try std.fmt.allocPrint(a, "stops={s}", .{try std.mem.join(a, ",", stops)}),
    }, root);
    var rows = std.mem.tokenizeScalar(u8, try dir.readFileAlloc(io, "sheet.gds.x", a, .unlimited), '\n');
    for (drawn) |*d| {
        var f = std.mem.splitScalar(u8, rows.next() orelse return error.TestHelperOutput, '\t');
        _ = f.next();
        d.top = f.next() orelse return error.TestHelperOutput;
        var pairs: std.ArrayList([2]u16) = .empty;
        var names = std.mem.tokenizeScalar(u8, f.next() orelse return error.TestHelperOutput, ',');
        while (names.next()) |name| {
            const at = std.mem.findScalar(u8, name, '/') orelse return error.TestHelperOutput;
            try pairs.append(a, .{ try std.fmt.parseInt(u16, name[0..at], 10), try std.fmt.parseInt(u16, name[at + 1 ..], 10) });
        }
        d.pairs = pairs.items;
    }
    try testing.expectEqual(null, rows.next());
}

fn script(a: Allocator, name: []const u8) ![]const u8 {
    return std.fmt.allocPrint(a, "{s}/tests/foundry/{s}", .{ paths.root, name });
}

/// Extracts the sheet with the foundry's deck; `<root>/<i>.sp` is then what
/// it found in layout `i`.
fn theirs(a: Allocator, dir: std.Io.Dir, root: []const u8, pdk: *const Pdk) !void {
    // Without a schematic the decks of gf180mcu and sky130 stop before they
    // write their database. This one matches nothing.
    try dir.writeFile(io, .{ .sub_path = "none.cdl", .data = ".subckt SHEET\n.ends\n" });
    // The two end with status 1 where the netlists differ; what counts is that
    // the database is there, and "split" fails on one that is not whole.
    var args: std.ArrayList([]const u8) = .empty;
    try args.appendSlice(a, &.{ "sh", "-c", "\"$@\" || test -s sheet.lvsdb", "sh", "klayout", "-b", "-r", pdk.script });
    for (pdk.switches) |s| try args.appendSlice(a, &.{ "-rd", try std.fmt.allocPrint(a, "{s}={s}", .{ s[0], s[1] }) });
    try args.appendSlice(a, &.{
        "-rd", try std.fmt.allocPrint(a, "{s}=SHEET", .{pdk.top}),
        "-rd", try std.fmt.allocPrint(a, "input={s}/sheet.gds", .{root}),
        "-rd", try std.fmt.allocPrint(a, "schematic={s}/none.cdl", .{root}),
        "-rd", try std.fmt.allocPrint(a, "report={s}/sheet.lvsdb", .{root}),
        "-rd", try std.fmt.allocPrint(a, "target_netlist={s}/sheet.cir", .{root}),
    });
    var diag: oracle.Diagnostic = .{};
    _ = try oracle.run(a, io, dir, args.items, limit_s, &diag);
    try klayout.klayout(a, try script(a, "devices.rb"), &.{
        "-rd", "mode=split",
        "-rd", try std.fmt.allocPrint(a, "list={s}/sheet.gds.x", .{root}),
        "-rd", try std.fmt.allocPrint(a, "db={s}/sheet.lvsdb", .{root}),
        "-rd", try std.fmt.allocPrint(a, "cir={s}/sheet.cir", .{root}),
        "-rd", try std.fmt.allocPrint(a, "out={s}", .{root}),
    }, root);
}

/// The devices a netlist's cards call, a card's `m` each.
fn called(a: Allocator, text: []const u8) !Models {
    var models: Models = .empty;
    var lines = std.mem.tokenizeScalar(u8, text, '\n');
    while (lines.next()) |line| {
        if (line[0] == '.') continue;
        var model: []const u8 = "";
        var words = std.mem.tokenizeAny(u8, line, " \r");
        while (words.next()) |word| if (std.mem.findScalar(u8, word, '=') == null) {
            model = word;
        };
        const slot = try models.getOrPutValue(a, try std.ascii.allocLowerString(a, model), 0);
        slot.value_ptr.* += 1;
    }
    return models;
}

/// The shipped deck's devices and refusals in `drawn`, and its LVS against
/// the netlist `reference`. A netlist the run does not take is its verdict,
/// and the devices come from a run without one.
fn said(a: Allocator, dir: std.Io.Dir, pdk: *const Pdk, drawn: *const Drawn, reference: []const u8) !Said {
    const text = try std.Io.Dir.cwd().readFileAlloc(io, try std.fmt.allocPrint(a, "{s}/pdks/{s}.deck", .{ paths.root, pdk.deck }), a, .unlimited);
    try dir.writeFile(io, .{ .sub_path = "ours.deck", .data = try ours.ignoring(a, text, drawn.pairs) });
    var diag: gpurify.RunDiagnostic = .{};
    var verdict: ?[]const u8 = null;
    const r = for ([_][]const u8{ reference, "none.cdl" }) |netlist| {
        break gpurify.run(gpa, a, io, dir, .{ .layout = drawn.path, .deck = "ours.deck", .top = .{ .root = drawn.top }, .reference = &.{netlist} }, .{ .checks = .{ .lvs = true } }, &.{}, &diag) catch |e| {
            if (verdict == null) verdict = @errorName(e);
            continue;
        };
    } else return .{ .verdict = verdict.? };
    var out: Said = .{ .verdict = verdict orelse oneWord(&r.outputs.lvs.?) };
    for (r.extracted.devices.model.items) |name| {
        const slot = try out.models.getOrPutValue(a, try std.ascii.allocLowerString(a, r.loaded.strings.resolve(name)), 0);
        slot.value_ptr.* += 1;
    }
    var refused: std.ArrayList([]const u8) = .empty;
    for (r.outputs.runs.items) |run| {
        const id = r.loaded.strings.resolve(run.rule);
        if (run.outcome == .refused and std.mem.endsWith(u8, id, ".unrecognised")) try refused.append(a, id[0 .. id.len - ".unrecognised".len]);
    }
    if (refused.items.len != 0) out.refused = try std.mem.join(a, ",", refused.items);
    for (r.outputs.violations.rule.items) |rule| out.unwired = out.unwired or std.mem.startsWith(u8, r.loaded.strings.resolve(rule), "lvs.terminal_");
    return out;
}

/// The comparison in one word: `match`, or the first kind of difference in
/// the order below, which is from "another circuit" to "another number".
fn oneWord(compared: *const lvs.Traced) []const u8 {
    if (compared.verdict == .match) return "match";
    if (compared.verdict == .inconclusive) return "undecided";
    for ([_]std.meta.Tag(lvs.Discrepancy){ .model_mismatch, .unpaired_device, .class_imbalance, .terminal_mismatch, .undeclared_param, .parameter_mismatch, .unpaired_net }) |kind| {
        for (compared.found.items) |d| if (d == kind) return switch (kind) {
            .model_mismatch => "model",
            .unpaired_device => "unpaired",
            .class_imbalance, .terminal_mismatch => "wiring",
            .undeclared_param => "unmeasured",
            .parameter_mismatch => "size",
            .unpaired_net => "nets",
        };
    }
    return "mismatch";
}

/// One line a model either deck finds in the layout.
fn rowsInto(a: Allocator, pdk: *const Pdk, d: *const Drawn, foundry: Models, s: *const Said, rows: *std.ArrayList([]const u8)) !void {
    var stranger = false;
    for (s.models.keys()) |name| stranger = stranger or !foundry.contains(name);
    const file = std.fs.path.basename(d.path);
    const name = file[0..std.mem.find(u8, file, ".gds").?];
    const stops = for (pdk.stops) |stop| {
        if (std.mem.eql(u8, name, stop)) break true;
    } else false;
    var all = try foundry.clone(a);
    for (s.models.keys()) |model| _ = try all.getOrPutValue(a, model, 0);
    if (all.count() == 0) try all.put(a, "-", 0);
    for (all.keys(), all.values()) |model, n| {
        const m = s.models.get(model) orelse 0;
        const state = if (stops)
            "stops"
        else if (n == 0 and !std.mem.eql(u8, d.switches, "-"))
            "not compared"
        else if (n == 0 and m == 0)
            "neither"
        else if (n != 0 and m == 0)
            (if (stranger) "fails model" else if (!std.mem.eql(u8, s.refused, "-")) "named" else if (s.unwired) "fails unwired" else if (s.models.count() == 0 and s.verdict.len != 0 and std.ascii.isUpper(s.verdict[0])) try std.fmt.allocPrint(a, "fails {s}", .{s.verdict}) else "fails missing")
        else if (n == 0)
            "fails extra"
        else if (std.mem.eql(u8, s.verdict, "match"))
            "equal"
        else
            try std.fmt.allocPrint(a, "fails {s}", .{s.verdict});
        try rows.append(a, try std.fmt.allocPrint(a, "{s}\t{s}\t{t}\t{s}\t{d}\t{d}\t{s}\t{s}", .{ name, model, d.source, d.switches, n, m, s.refused, state }));
    }
}

/// The whole table of `pdk` over `drawn`, held to its record.
fn held(a: Allocator, dir: std.Io.Dir, root: []const u8, pdk: *const Pdk, drawn: []Drawn) !void {
    for (drawn) |*d| d.switches = if (d.source == .foundry) try switchesOf(a, pdk, d.path) else "-";
    try placed(a, dir, root, pdk.stops, drawn);
    try theirs(a, dir, root, pdk);
    var rows: std.ArrayList([]const u8) = .empty;
    for (drawn, 0..) |*d, i| {
        errdefer std.debug.print("{s}\n", .{d.path});
        var one: std.heap.ArenaAllocator = .init(gpa);
        defer one.deinit();
        const file = try std.fmt.allocPrint(a, "{d}.sp", .{i});
        const foundry = try called(a, try dir.readFileAlloc(io, file, a, .unlimited));
        const s = try said(one.allocator(), dir, pdk, d, file);
        try rowsInto(a, pdk, d, foundry, &s, &rows);
    }
    assert(rows.items.len >= drawn.len);
    var problems: Problems = .empty;
    try record.heldInto(a, try std.fmt.allocPrint(a, "tests/xcheck/{s}.devices.tsv", .{pdk.deck}), "device", rows.items, &problems);
    for (problems.items) |p| std.debug.print("{s}\n", .{p});
    try testing.expectEqual(0, problems.items.len);
}

// ---- tests ----

test "device table: ihp_sg13g2 against IHP-Open-PDK's LVS deck on its own test layouts" {
    // Oracle: a reference implementation: the foundry's LVS deck says which
    // devices a layout holds, of which model and of what size; its netlist of
    // the same layout is what ours is compared with.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try pins.need(a, try pins.checkout(a, "ihp_open_pdk"), "ihp-sg13g2/libs.tech/klayout/tech/lvs");
    var drawn: std.ArrayList(Drawn) = .empty;
    try listInto(a, try pins.need(a, dir, "testing/testcases/unit"), ".gds", .foundry, &drawn);
    try held(a, tmp.dir, try tmp.dir.realPathFileAlloc(io, ".", a), &.{
        .deck = "ihp_sg13g2",
        .script = try pins.need(a, dir, "sg13g2.lvs"),
        .switches = &.{ .{ "run_mode", "flat" }, .{ "net_only", "false" }, .{ "disable_tap_extraction", "false" } },
        .top = "topcell",
    }, drawn.items);
}

test "device table: sky130 against sky130_klayout_pdk's LVS deck on SkyWater's cells and on sky130_devices.rb's" {
    // Oracle: a reference implementation: sky130_klayout_pdk's LVS deck says which
    // devices a layout holds, of which model and of what size; its netlist of
    // the same layout is what ours is compared with.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try tmp.dir.realPathFileAlloc(io, ".", a);
    var drawn: std.ArrayList(Drawn) = .empty;
    try listInto(a, try pins.need(a, try pins.checkout(a, "sky130_fd_pr"), "cells"), ".gds", .foundry, &drawn);
    try tmp.dir.createDir(io, "drawn", .default_dir);
    const ours_dir = try std.fmt.allocPrint(a, "{s}/drawn", .{root});
    try klayout.klayout(a, try script(a, "sky130_devices.rb"), &.{ "-rd", try std.fmt.allocPrint(a, "out={s}", .{ours_dir}) }, root);
    try listInto(a, ours_dir, ".gds", .us, &drawn);
    try held(a, tmp.dir, root, &.{
        .deck = "sky130",
        .script = try pins.need(a, try pins.checkout(a, "sky130_klayout_pdk"), "tech/sky130/lvs/sky130.lvs"),
        .switches = &.{ .{ "run_mode", "flat" }, .{ "net_only", "true" } },
        .top = "top_cell",
        // Its FixBJT4Transistor and VPP3NHVExtractor are errors in the pinned
        // KLayout, whose `Region::&` does not take the polygon it is given.
        .stops = &.{
            "sky130_fd_pr__rf_npn_11v0_W1p00L1p00",
            "sky130_fd_pr__cap_vpp_11p3x11p8_l1m1m2m3m4_shieldm5_nhv",
            "sky130_fd_pr__cap_vpp_11p3x11p8_l1m1m2m3m4_shieldm5_nhvtop",
        },
    }, drawn.items);
}

test "device table: gf180mcu against gf180mcu_fd_pv's LVS deck on its own test layouts" {
    // Oracle: a reference implementation: the foundry's LVS deck says which
    // devices a layout holds, of which model and of what size; its netlist of
    // the same layout is what ours is compared with.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try pins.need(a, try pins.checkout(a, "gf180mcu_fd_pv"), "klayout/lvs");
    var drawn: std.ArrayList(Drawn) = .empty;
    try listInto(a, try pins.need(a, dir, "testing/unit"), ".gds.gz", .foundry, &drawn);
    try held(a, tmp.dir, try tmp.dir.realPathFileAlloc(io, ".", a), &.{
        .deck = "gf180mcu",
        .script = try pins.need(a, dir, "gf180mcu.lvs"),
        .switches = &.{ .{ "run_mode", "flat" }, .{ "net_only", "false" }, .{ "metal_level", "6LM" }, .{ "metal_top", "9K" }, .{ "mim_option", "B" }, .{ "mim_cap", "2" }, .{ "poly_res", "1k" }, .{ "consider_dn_dw_features", "false" } },
        .top = "topcell",
    }, drawn.items);
}
