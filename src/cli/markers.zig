//! The files a check writes beside its report (gap report F02, F19, F21): its
//! findings as a results database (`--rdb`, `--rdb-format`), its heat map
//! (`--heatmap`, `--heatmap-window`) and its derived layers (`--dump-layers`,
//! with the layer map at `FILE.map`), and its ESD sub-networks as SPICE
//! (`--esd-netlist`, report E09, gpurify/esd_netlist.zig), and its thermal
//! map as a grid file (`--thermal-map`, catalog ERC-E15,
//! gpurify/export/thermal.zig), and its dynamic IR drop probe waves as a
//! table (`--dynamic-waves`, catalog ERC-E11, gpurify/export/dynamic.zig),
//! and its substrate noise as CSV (`--noise-map`, reports E30, P31,
//! gpurify/substrate/noise.zig). In: the run's loaded layout and its
//! outputs. Out: the files, each written whole under a temporary name
//! and renamed into place, and a refusal on stderr for
//! anything they cannot say. The stdout report is unchanged by any of them.
//!
//! Contents:
//! - `pub const Error = error{ Reported, OutOfMemory, WriteFailed }`
//! - `pub fn writeMarkers(io: std.Io, dir: std.Io.Dir, arena: Allocator, cli_: *const args.Cli, loaded: *const gpurify.Loaded, outputs: *const gpurify.Outputs, err: *Writer) Error!void`
//! - `pub fn writeEsdNetlist(io: std.Io, dir: std.Io.Dir, arena: Allocator, cli_: *const args.Cli, loaded: *const gpurify.Loaded, extracted: ?*const gpurify.Extracted, head: *const gpurify.@"export".Header, err: *Writer) Error!void`
//! - `pub fn writeThermalMap(io: std.Io, dir: std.Io.Dir, arena: Allocator, cli_: *const args.Cli, outputs: *const gpurify.Outputs, err: *Writer) Error!void`
//! - `pub fn writeNoiseMap(io: std.Io, dir: std.Io.Dir, cli_: *const args.Cli, outputs: *const gpurify.Outputs, err: *Writer) Error!void`
//! - `pub fn writeDynamicWaves(io: std.Io, dir: std.Io.Dir, arena: Allocator, cli_: *const args.Cli, loaded: *const gpurify.Loaded, outputs: *const gpurify.Outputs,
//!   err: *Writer) Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const assert = std.debug.assert;
const gpurify = @import("gpurify");
const args = @import("args.zig");

/// `Reported`: the refusal is already on stderr.
pub const Error = error{ Reported, OutOfMemory, WriteFailed };

const rdb = gpurify.@"export".rdb;

/// A run's rule records, as a database reads them.
const Runs = @FieldType(rdb.Report, "runs");

/// The most root names a refusal lists.
const max_named_roots = 8;

/// Writes every file `cli_.markers` names; nothing when it names none.
/// Asserts the command checked one layout (the parser refuses the rest).
pub fn writeMarkers(io: std.Io, dir: std.Io.Dir, arena: Allocator, cli_: *const args.Cli, loaded: *const gpurify.Loaded, outputs: *const gpurify.Outputs, err: *Writer) Error!void {
    const m = cli_.markers;
    if (m.rdb == null and m.heatmap == null and m.dump_layers == null) return;
    assert(cli_.command == .check);
    const layout = cli_.inputs.layout;
    const def = gpurify.isDef(layout);
    assert(!(def and m.dump_layers != null));
    const gds: []const u8 = if (def) "" else rdb.readGdsBytes(arena, io, dir, layout) catch |e| return refuse(err, "{s}: {t}", .{ layout, e });
    const layers = &loaded.deck.deck.layers;
    var heat: rdb.HeatMap = .{};
    if (m.heatmap) |path| {
        const window = if (m.heatmap_window) |um| rdb.windowOf(loaded.grid, um) catch |e|
            return refuse(err, "--heatmap-window {d} um: {t} on the layout's {d}-per-um grid", .{ um, e, loaded.grid.dbu_per_um }) else null;
        rdb.heatMapInto(arena, &outputs.violations, gpurify.designExtent(loaded), window, &heat) catch |e| switch (e) {
            error.TooManyWindows => return refuse(err, "--heatmap: the die needs more windows than a 32-bit count; give a larger --heatmap-window", .{}),
            error.OutOfMemory => return error.OutOfMemory,
        };
        var bytes: Writer.Allocating = .init(arena);
        try rdb.writeHeatMapJson(&bytes.writer, &heat, &loaded.strings, loaded.grid);
        try save(io, dir, path, bytes.written(), err);
    }
    if (m.rdb) |path| {
        // The checked cell is the database's top: `--top` or `--cell`'s
        // name, else the layout's one root (the load refused several).
        const top = switch (cli_.inputs.top) {
            .root, .cell => |name| name,
            .every, .only => if (def) loaded.design.?.def.design else try oneRoot(arena, gds, err, layout),
        };
        if (top.len == 0 or std.mem.findAny(u8, top, " \t\r\n") != null) return refuse(err, "--rdb: the layout's top cell \"{s}\" is not one word, which a results database names its cell by", .{top});
        const report: rdb.Report = .{ .top = top, .grid = loaded.grid, .strings = &loaded.strings, .rules = &loaded.deck.deck.rules, .layers = layers, .runs = try selected(arena, outputs.runs.items), .violations = &outputs.violations, .debug = &outputs.debug };
        var bytes: Writer.Allocating = .init(arena);
        switch (m.rdb_format) {
            .lyrdb => rdb.writeLyrdb(arena, &bytes.writer, &report, if (m.heatmap != null) &heat else null) catch return error.OutOfMemory,
            .ascii => rdb.writeAscii(arena, &bytes.writer, &report) catch return error.OutOfMemory,
        }
        try save(io, dir, path, bytes.written(), err);
    }
    if (m.dump_layers) |path| {
        var diag: rdb.dump.Diagnostic = .{};
        const first = rdb.dump.firstFreeLayer(arena, gds, layers, &diag) catch |e| return dumpRefusal(err, e, loaded, &diag);
        // Into the checked top cell; the parser refuses `--cell` here.
        assert(cli_.inputs.top != .cell);
        const dumped = rdb.dump.dumpLayersIn(arena, gds, cli_.inputs.top.name(), &loaded.store, layers, first, &diag) catch |e| return dumpRefusal(err, e, loaded, &diag);
        // The file's name picks GDSII or OASIS, as for `fill` and `enhance`.
        const data = gpurify.layout_file.encode(arena, dumped, path, &diag.gds) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            error.OasisAsGds => return refuse(err, "{s}: the layout is OASIS, so the dump is written as OASIS: name it *.oas", .{path}),
            else => return refuse(err, "--dump-layers {s}: {t}", .{ path, e }),
        };
        try save(io, dir, path, data, err);
        var map: Writer.Allocating = .init(arena);
        try rdb.dump.writeLayerMap(&map.writer, layers, &loaded.strings, first);
        try save(io, dir, try std.fmt.allocPrint(arena, "{s}.map", .{path}), map.written(), err);
    }
}

/// Writes the file `cli_.esd_netlist` names; nothing when it names none.
/// A refusal (no `esd_path` row, no supply, no network) is on `err`.
pub fn writeEsdNetlist(io: std.Io, dir: std.Io.Dir, arena: Allocator, cli_: *const args.Cli, loaded: *const gpurify.Loaded, extracted: ?*const gpurify.Extracted, head: *const gpurify.@"export".Header, err: *Writer) Error!void {
    const path = cli_.esd_netlist orelse return;
    assert(cli_.command == .check and cli_.options.checks.erc);
    assert(path.len > 0);
    const ex = extracted orelse return refuse(err, "--esd-netlist: the run kept no extraction to write", .{});
    if (loaded.hierarchy != null) return refuse(err, "--esd-netlist: the run read the layout as cells and traced no nets", .{});
    var bytes: Writer.Allocating = .init(arena);
    var why: []const u8 = "";
    gpurify.esd_netlist.write(arena, &bytes.writer, loaded, ex, head, &why) catch |e| switch (e) {
        error.Refused => return refuse(err, "{s}", .{why}),
        error.OutOfMemory => return error.OutOfMemory,
        error.WriteFailed => return error.WriteFailed,
    };
    try save(io, dir, path, bytes.written(), err);
}

/// Writes the wave table `cli_.dynamic_waves` names (gpurify/export/
/// dynamic.zig); nothing when it names none. Refused on `err` when no RLC
/// `dynamic_ir_drop` row was walked.
pub fn writeDynamicWaves(io: std.Io, dir: std.Io.Dir, arena: Allocator, cli_: *const args.Cli, loaded: *const gpurify.Loaded, outputs: *const gpurify.Outputs, err: *Writer) Error!void {
    const path = cli_.dynamic_waves orelse return;
    assert(cli_.command == .check and cli_.options.checks.erc and cli_.options.dynamic_waves);
    assert(path.len > 0);
    if (!outputs.dynamic.solved) return refuse(err, "--dynamic-waves: no dynamic_ir_drop row walked an RLC circuit, so the run has no waves to write", .{});
    var bytes: Writer.Allocating = .init(arena);
    try gpurify.@"export".dynamic.writeWaves(&bytes.writer, &loaded.strings, &outputs.dynamic);
    try save(io, dir, path, bytes.written(), err);
}

/// Writes the grid file `cli_.thermal_map` names; nothing when it names
/// none. Refused on `err` when no `thermal_map` row converged.
pub fn writeThermalMap(io: std.Io, dir: std.Io.Dir, arena: Allocator, cli_: *const args.Cli, outputs: *const gpurify.Outputs, err: *Writer) Error!void {
    const path = cli_.thermal_map orelse return;
    assert(cli_.command == .check and cli_.options.checks.erc);
    assert(path.len > 0);
    if (!outputs.thermal.solved) return refuse(err, "--thermal-map: no thermal_map row converged, so the run has no map to write", .{});
    var bytes: Writer.Allocating = .init(arena);
    try gpurify.@"export".thermal.writeGrid(&bytes.writer, &outputs.thermal);
    try save(io, dir, path, bytes.written(), err);
}

/// Writes the CSV `cli_.noise_map` names; nothing when it names none.
/// Refused on `err` when no `substrate_noise` row solved.
pub fn writeNoiseMap(io: std.Io, dir: std.Io.Dir, cli_: *const args.Cli, outputs: *const gpurify.Outputs, err: *Writer) Error!void {
    const path = cli_.noise_map orelse return;
    assert(cli_.command == .check and cli_.options.checks.erc and cli_.options.noise_map);
    assert(path.len > 0);
    if (outputs.noise_map.len == 0) return refuse(err, "--noise-map: no substrate_noise row solved, so the run has no noise to write", .{});
    try save(io, dir, path, outputs.noise_map, err);
}

// ---- private ----

/// The layout's one root cell, every item's cell; refused, naming them,
/// when it has several: a database item lies in one cell, and naming one
/// root for another's findings would draw them where that cell has nothing.
fn oneRoot(arena: Allocator, gds: []const u8, err: *Writer, layout: []const u8) Error![]const u8 {
    var diag: rdb.GdsDiagnostic = .{};
    const roots = rdb.rootCells(arena, arena, gds, &diag) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return refuse(err, "{s}: {t}", .{ layout, e }),
    };
    assert(roots.len > 0);
    if (roots.len == 1) return roots[0];
    const shown = @min(roots.len, max_named_roots);
    var names: Writer.Allocating = .init(arena);
    for (roots[0..shown], 0..) |name, i| try names.writer.print("{s}{s}", .{ if (i > 0) ", " else "", name });
    if (roots.len > shown) try names.writer.print(" and {d} more", .{roots.len - shown});
    return refuse(err, "--rdb: {s} has {d} top cells ({s}); a results database puts every finding in one cell", .{ layout, roots.len, names.written() });
}

/// The runs the command line selected: a database lists a rule it checked,
/// and a rule not asked for is not one.
fn selected(arena: Allocator, runs: Runs) Allocator.Error!Runs {
    var kept: std.ArrayList(std.meta.Elem(Runs)) = try .initCapacity(arena, runs.len);
    for (runs) |r| if (gpurify.asked(r.outcome)) kept.appendAssumeCapacity(r);
    assert(kept.items.len <= runs.len);
    return kept.items;
}

/// Writes `data` under a temporary name and renames it onto `path`: a run
/// stopped midway leaves the old file or none, never a prefix of the new.
fn save(io: std.Io, dir: std.Io.Dir, path: []const u8, data: []const u8, err: *Writer) Error!void {
    assert(path.len > 0);
    var file = dir.createFileAtomic(io, path, .{ .replace = true }) catch |e| return refuse(err, "{s}: {t}", .{ path, e });
    defer file.deinit(io);
    file.file.writePositionalAll(io, data, 0) catch |e| return refuse(err, "{s}: {t}", .{ path, e });
    file.replace(io) catch |e| return refuse(err, "{s}: {t}", .{ path, e });
    try err.print("wrote {s}\n", .{path});
}

fn dumpRefusal(err: *Writer, e: rdb.dump.Error, loaded: *const gpurify.Loaded, diag: *const rdb.dump.Diagnostic) Error {
    const name = loaded.strings.resolve(loaded.deck.deck.layers.name(diag.layer));
    return switch (e) {
        error.OutOfMemory => error.OutOfMemory,
        error.NotRectilinear => refuse(err, "--dump-layers: derived layer {s} is not rectilinear, so it has no exact rectangles to write", .{name}),
        error.Uncomputed => refuse(err, "--dump-layers: derived layer {s} was not computed", .{name}),
        error.Invalid => refuse(err, "--dump-layers: derived layer {s} holds an invalid polygon", .{name}),
        error.TooManyLayers => refuse(err, "--dump-layers: the derived layers do not fit below GDSII layer {d}", .{rdb.dump.max_layer}),
        // else: the stream read once already; a GDSII error here is its own
        else => refuse(err, "--dump-layers: {t}", .{e}),
    };
}

fn refuse(err: *Writer, comptime fmt: []const u8, a: anytype) Error {
    err.print("error: " ++ fmt ++ "\n", a) catch return error.WriteFailed;
    return error.Reported;
}
