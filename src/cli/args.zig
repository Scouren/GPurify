//! The command line → a `Cli`: what to run on which inputs, how to report
//! it, and on which backend. Ported from src/cli/args.rs.
//!
//! `gpurify <drc|erc|lvs|pex|all|lib> <layout> --deck <deck> [options]`,
//! `gpurify erc --deck <deck> --reference <netlist> [options]` (no layout:
//! the netlist's topological rules alone),
//! `gpurify xor <layout> <other> --deck <deck>`,
//! `gpurify <fill|enhance> <layout> <output.gds|output.oas> --deck <deck>`, or
//! `gpurify system <system.json> --reference <netlist>`. Which options a
//! command takes, how each is spelled, and whether it repeats is the option
//! table's (options.zig); an option a command has no use for is refused,
//! never dropped. A value follows its option as the next argument or after
//! `=` (`--deck=sky130`); `--` ends the options; a single-valued option
//! given twice is refused. Everything else lives where it is already
//! stated: the grid in the layout's `UNITS`, the extra reports and
//! temperature in the deck, `lib`'s accuracy in its spec; a flag that moved
//! there is refused with where it went. `--backend` and `--threads` pick the
//! `Device` (docs/src/explanation/cpu-and-gpu.md, How `--backend auto`
//! decides). `--rdb`, `--heatmap` and `--dump-layers` write a check's
//! markers, heat map and derived layers beside its report. `--top`,
//! `--cell`, `--rule`, `--skip-rule` and `--area` select what is checked;
//! the `--short-*` options what short isolation looks at; `--checkpoint`
//! and `--resume` (one, not both) the directory a run keeps its finished
//! units in (gpurify/checkpoint/root.zig). `--loop` with
//! `--return` solves loops over `--frequency` and `--sweep` (loops.zig),
//! written by `--ladder` and `--touchstone`.
//!
//! Contents:
//! - `pub const Format = enum { text, json, spef, dspf, spice, gpdb, rail }`, `pub const Edit = enum { fill, enhance }`
//! - `pub const Lib = struct { spec, output_dir, lef }`
//! - `pub const Command = union(enum) { check, xor, edit, lib, system }`
//! - `pub const Backend = enum { auto, cpu, cuda, hip }`
//! - `pub const RdbFormat = enum { lyrdb, ascii }`, `pub const Markers = struct`
//! - `pub const Selection = struct { rules, skip_rules, area_um }`
//! - `pub const Cli = struct`, `pub const Checkpoint = struct { dir, mode }`, `pub const Error = error{ Usage, OutOfMemory }`
//! - `pub fn parse(arena: Allocator, argv: []const []const u8, message: *[]const u8) Error!Cli`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const gpurify = @import("gpurify");
const options = @import("options.zig");
const loops = @import("loops.zig");
const debug = @import("debug.zig");
const Flag = options.Flag;
const spelling = options.spelling;
const testing = std.testing;

/// How to render the result.
pub const Format = enum { text, json, spef, dspf, spice, gpdb, rail };

/// A layout edit the deck configures, written to a new GDSII file.
pub const Edit = enum {
    /// Density fill on each `fill` line's layer (FLOW-007).
    fill,
    /// Redundant cuts and widened straps (FLOW-009).
    enhance,
};

/// What `lib` was asked for; the levels are the spec's `accuracy`.
pub const Lib = struct { spec: []const u8, output_dir: []const u8, lef: ?[]const u8 };

/// What the run does with its inputs.
pub const Command = union(enum) {
    /// `drc`, `erc`, `lvs`, `pex` or `all`: check `inputs.layout`.
    check,
    /// `xor`: compare `inputs.layout` with this layout instead of checking.
    xor: []const u8,
    /// `fill` or `enhance`: the edit and the GDSII file it writes; the
    /// report is DRC's on that file. `eco`: `fill --eco`, over the fill of
    /// an earlier run.
    edit: struct { edit: Edit, output: []const u8, eco: bool = false },
    /// `lib`: a macro's Liberty files instead of a check.
    lib: Lib,
    /// `system`: the system description, its netlist `inputs.reference[0]`;
    /// `inputs.layout` and `inputs.deck` are empty.
    system: []const u8,
};

/// `--backend`: `auto` takes the first GPU backend that runs here, else the
/// CPU, and sends a kernel call to it only where the startup calibration
/// (gpurify/calibrate.zig) measured the GPU faster for its class; a named
/// GPU backend takes every kernel call.
pub const Backend = enum { auto, cpu, cuda, hip };

/// `--rdb-format`: KLayout's XML report database or the ASCII results
/// format.
pub const RdbFormat = enum { lyrdb, ascii };

/// The files a check writes beside its report (gap report F02, F19, F21);
/// each null when not asked for.
pub const Markers = struct {
    /// `--rdb FILE`: every finding with its marker, in `rdb_format`.
    rdb: ?[]const u8 = null,
    rdb_format: RdbFormat = .lyrdb,
    /// `--heatmap FILE`: violations per window as JSON, also a category of
    /// the `.lyrdb`.
    heatmap: ?[]const u8 = null,
    /// `--heatmap-window <um>`, positive; null: the die over 32.
    heatmap_window: ?f64 = null,
    /// `--dump-layers FILE`: the layout with every derived layer added,
    /// and its layer map at `FILE.map`.
    dump_layers: ?[]const u8 = null,
};

/// The rules and the window the run reports (gap report S12); the deck
/// resolves the names, the layout's grid the window (cli/select.zig).
pub const Selection = struct {
    /// `--rule`: run only these deck rules; empty for every rule.
    rules: []const []const u8 = &.{},
    /// `--skip-rule`: never run these; none is also in `rules`.
    skip_rules: []const []const u8 = &.{},
    /// `--area x0,y0,x1,y1` in um, `x0 < x1` and `y0 < y1`: report only the
    /// findings that touch it.
    area_um: ?[4]f64 = null,
};

/// A parsed command line; every slice is `argv`'s or the arena's.
pub const Cli = struct {
    inputs: gpurify.Inputs,
    /// `device` is left `.cpu`: the caller builds it from `backend` and
    /// `threads`; `deselected` is left empty: the caller resolves
    /// `selection` against the deck.
    options: gpurify.RunOptions,
    format: Format,
    command: Command,
    backend: Backend = .auto,
    /// Null: one per CPU.
    threads: ?u16 = null,
    /// `-o FILE`, `--format spef`, `dspf` or `spice`: each process corner,
    /// alone, goes to `FILE.<corner>`; stdout carries what it carries
    /// without it.
    output: ?[]const u8 = null,
    /// `--triplet MIN,TYP,MAX`, `--format spef` only: the corners whose own
    /// values fill SPEF's three slots (`nominal` the nominal stack); null
    /// writes the envelope over every corner.
    triplet: ?[3][]const u8 = null,
    markers: Markers = .{},
    selection: Selection = .{},
    /// `--lvs-report FILE`: the structured LVS report, JSON for a `.json`
    /// file, else text (cli/lvs_report.zig).
    lvs_report: ?[]const u8 = null,
    /// `--l2n FILE` and `--lvsdb FILE`: KLayout's cross-reference
    /// databases (cli/lvs_report.zig).
    l2n: ?[]const u8 = null,
    lvsdb: ?[]const u8 = null,
    /// `--esd-netlist FILE`: the `esd_path` networks as SPICE subcircuits
    /// (cli/markers.zig, catalog ERC-C15).
    esd_netlist: ?[]const u8 = null,
    /// `--thermal-map FILE`: the converged thermal map's grid file
    /// (cli/markers.zig, gpurify/export/thermal.zig, catalog ERC-E15).
    thermal_map: ?[]const u8 = null,
    /// `--dynamic-waves FILE`: the dynamic IR drop walk's probe wave table
    /// (cli/markers.zig, gpurify/export/dynamic.zig, catalog ERC-E11).
    dynamic_waves: ?[]const u8 = null,
    /// `--noise-map FILE`: the substrate noise rows' CSV (cli/markers.zig,
    /// gpurify/substrate/noise.zig, reports E30, P31).
    noise_map: ?[]const u8 = null,
    /// `--sim-models FILE`, repeated: the model files the simulated ERC
    /// rows' benches include (catalog ERC-H5).
    sim_models: []const []const u8 = &.{},
    /// `--ladder` and `--touchstone`: where the loop solve is written.
    loop_files: loops.Files = .{},
    /// `--checkpoint DIR` (fresh) or `--resume DIR`: where the run keeps
    /// each finished rule and stage (catalog FLOW-014).
    checkpoint: ?Checkpoint = null,
    /// `--incremental DIR`: where the run reads and writes its state
    /// (cli/incremental.zig, catalog FLOW-008).
    incremental: ?[]const u8 = null,
    /// `--whatif FILE` and `--write-waivers FILE` (cli/debug.zig).
    debug: debug.Files = .{},
};

/// A run's checkpoint directory and whether it starts it or resumes it.
pub const Checkpoint = struct { dir: []const u8, mode: gpurify.checkpoint.Mode };

/// `Usage`: the command line is malformed; `message` says how.
pub const Error = error{ Usage, OutOfMemory };

/// How the reference netlist is read (`--define`, `--tie-low`, `--tie-high`,
/// `--case`, `--bus`), and one `--define`.
const Reading = @FieldType(gpurify.Inputs, "netlist");
const Define = @typeInfo(@FieldType(Reading, "defines")).pointer.child;

/// The commands `parse` reads; `compare` and `deck` have their own lines.
const Subcommand = enum { drc, erc, lvs, pex, all, lib, xor, fill, enhance, system };

/// What a subcommand checks, and which of the optional inputs it reads.
const Takes = struct { checks: gpurify.Checks, intent: bool = false, currents: bool = false, reference: bool = false, quasistatic: bool = false, hierarchy: bool = false };

/// A flag the command line no longer takes, and what says it now.
const moved = std.StaticStringMap([]const u8).initComptime(.{
    .{ "--p2p", "the deck's `report p2p \"<net>\" at [(x, y), ..]` statement" },
    .{ "--coupling", "the deck's `report coupling \"<net>\" \"<net>\"` statement" },
    .{ "--cluster", "the deck's `report cluster <len>` statement" },
    .{ "--accuracy", "the macro spec's `accuracy` field" },
});

/// Parses `argv` (without the program name and never `compare` or `deck`,
/// which have their own command lines). `--help`, `-h` and `--version` are
/// the caller's to answer first (help.zig): here they are refused.
pub fn parse(arena: Allocator, argv: []const []const u8, message: *[]const u8) Error!Cli {
    if (argv.len == 0) return usage(arena, message, "expected a subcommand: drc, erc, lvs, pex, all, lib, xor, fill, enhance, system, compare or deck", .{});
    const word = argv[0];
    var layouts: std.ArrayList([]const u8) = .empty;
    var reference: std.ArrayList([]const u8) = .empty;
    var quasistatic: std.ArrayList([]const u8) = .empty;
    var loop_nets: std.ArrayList([]const u8) = .empty;
    var return_nets: std.ArrayList([]const u8) = .empty;
    var frequencies: std.ArrayList(f64) = .empty;
    var loop_files: loops.Files = .{};
    var lef: std.ArrayList([]const u8) = .empty;
    var rules: std.ArrayList([]const u8) = .empty;
    var skip_rules: std.ArrayList([]const u8) = .empty;
    var deck: ?[]const u8 = null;
    var intent: ?[]const u8 = null;
    var currents: ?[]const u8 = null;
    var esd_netlist: ?[]const u8 = null;
    var power: ?[]const u8 = null;
    var thermal_map: ?[]const u8 = null;
    var vcd: ?[]const u8 = null;
    var windows: ?[]const u8 = null;
    var dynamic_waves: ?[]const u8 = null;
    var noise_map: ?[]const u8 = null;
    var sim_models: std.ArrayList([]const u8) = .empty;
    var spec: ?[]const u8 = null;
    var output_dir: ?[]const u8 = null;
    var format: Format = .text;
    var backend: Backend = .auto;
    var threads: ?u16 = null;
    var hierarchy: ?gpurify.hier_drc.Mode = null;
    var tile_um: ?f64 = null;
    var incremental: ?[]const u8 = null;
    var random_walk: ?f64 = null;
    var output: ?[]const u8 = null;
    var triplet: ?[3][]const u8 = null;
    var markers: Markers = .{};
    var rdb_format: ?RdbFormat = null;
    var reading: Reading = .{};
    var defines: std.ArrayList(Define) = .empty;
    // A layout with several top cells names no one design: the command
    // line refuses it unless --top or --cell names one.
    var top: @FieldType(gpurify.Inputs, "top") = .only;
    var area_um: ?[4]f64 = null;
    var shorts: @FieldType(gpurify.RunOptions, "shorts") = .{};
    var short_nets: std.ArrayList([]const u8) = .empty;
    var short_ignore: std.ArrayList([]const u8) = .empty;
    var short_cut: std.ArrayList([]const u8) = .empty;
    var short_labels: ?[]const u8 = null;
    var recipe: ?[]const u8 = null;
    var lvs_report: ?[]const u8 = null;
    var l2n: ?[]const u8 = null;
    var lvsdb: ?[]const u8 = null;
    var early = false;
    var eco = false;
    var early_rules = false;
    var floorplan = false;
    var debug_files: debug.Files = .{};
    var early_budget: ?u64 = null;
    var checkpoint: ?Checkpoint = null;
    var seen: std.EnumSet(Flag) = .empty;
    var options_end = false;

    var i: usize = 1;
    while (i < argv.len) : (i += 1) {
        const token = argv[i];
        if (!options_end and std.mem.eql(u8, token, "--")) {
            options_end = true;
            continue;
        }
        if (options_end or !std.mem.startsWith(u8, token, "-")) {
            if (token.len == 0) return usage(arena, message, "the layout file was given as an empty path", .{});
            try layouts.append(arena, token);
            continue;
        }
        // `--name=value` carries its value; a short option never does.
        const eq = if (std.mem.startsWith(u8, token, "--")) std.mem.indexOfScalar(u8, token, '=') else null;
        const name = token[0 .. eq orelse token.len];
        const f = options.flagOf(name) orelse {
            if (moved.get(name)) |to| return usage(arena, message, "{s} is no longer an option: {s} says it now", .{ name, to });
            return usage(arena, message, "unknown option {s}", .{name});
        };
        const row = options.rows.get(f);
        if (row.value == null) {
            if (eq != null) return usage(arena, message, "{s} takes no value", .{name});
            if (f == .early or f == .@"early-rules" or f == .floorplan or f == .eco) {
                if (seen.contains(f)) return usage(arena, message, "{s} was given twice", .{name});
                seen.insert(f);
                if (f == .early) early = true else if (f == .eco) eco = true else if (f == .floorplan) floorplan = true else early_rules = true;
                continue;
            }
            // `deck`'s own switches: the takes check below refuses them here.
            if (f == .partial or f == .@"assume-unread-unrelated") {
                seen.insert(f);
                continue;
            }
            return usage(arena, message, "{s} is answered alone: gpurify {s}, or gpurify <command> --help", .{ name, name });
        }
        if (row.repeat == .once and seen.contains(f)) return usage(arena, message, "{s} was given twice; it takes one value", .{name});
        seen.insert(f);
        const value = if (eq) |e| token[e + 1 ..] else blk: {
            i += 1;
            if (i == argv.len) break :blk null;
            break :blk argv[i];
        };
        // Every valued option names a path, a net or a number: none is empty.
        if (f == .o and (value == null or value.?.len == 0)) return usage(arena, message, "-o wants a file name", .{});
        const v = value orelse return usage(arena, message, "{s} wants a value", .{name});
        if (v.len == 0) return usage(arena, message, "{s} was given an empty value", .{name});
        switch (f) {
            .deck => deck = v,
            .intent => intent = v,
            .currents => currents = v,
            .@"esd-netlist" => esd_netlist = v,
            .power => power = v,
            .@"thermal-map" => thermal_map = v,
            .vcd => vcd = v,
            .windows => windows = v,
            .@"dynamic-waves" => dynamic_waves = v,
            .@"noise-map" => noise_map = v,
            .@"sim-models" => try sim_models.append(arena, v),
            .reference => try reference.append(arena, v),
            .quasistatic => try quasistatic.append(arena, v),
            .loop => try loop_nets.append(arena, v),
            .@"return" => try return_nets.append(arena, v),
            .frequency => try frequencies.append(arena, loops.frequencyOf(v) orelse
                return usage(arena, message, "--frequency wants a positive frequency in Hz, got {s}", .{v})),
            .sweep => if (!try loops.sweepInto(arena, v, &frequencies))
                return usage(arena, message, "--sweep wants start:stop:per-decade, 0 < start <= stop in Hz and 1 to 100 a decade, at most {d} frequencies in all, got {s}", .{ loops.max_frequencies, v }),
            .ladder => loop_files.ladder = v,
            .touchstone => loop_files.touchstone = v,
            .@"random-walk" => random_walk = blk: {
                const target = std.fmt.parseFloat(f64, v) catch 0.0;
                if (!(target >= 1e-4 and target <= 0.5)) return usage(arena, message, "--random-walk wants the target relative error, from 0.0001 to 0.5, got {s}", .{v});
                break :blk target;
            },
            .spec => spec = v,
            .@"output-dir" => output_dir = v,
            .lef => try lef.append(arena, v),
            .format => format = std.meta.stringToEnum(Format, v) orelse
                return usage(arena, message, "unknown --format {s}; expected text, json, spef, dspf, spice, gpdb or rail", .{v}),
            .o => output = v,
            .triplet => triplet = blk: {
                var names: [3][]const u8 = undefined;
                var parts = std.mem.splitScalar(u8, v, ',');
                for (&names) |*corner| {
                    corner.* = parts.next() orelse "";
                    if (corner.len == 0) return usage(arena, message, "--triplet wants three corner names, min,typ,max, got {s}", .{v});
                }
                if (parts.next() != null) return usage(arena, message, "--triplet wants three corner names, min,typ,max, got {s}", .{v});
                break :blk names;
            },
            .backend => backend = std.meta.stringToEnum(Backend, v) orelse
                return usage(arena, message, "unknown --backend {s}; expected auto, cpu, cuda or hip", .{v}),
            .threads => threads = blk: {
                const n = std.fmt.parseInt(u16, v, 10) catch 0;
                if (n == 0) return usage(arena, message, "--threads wants a count from 1 to 65535, got {s}", .{v});
                break :blk n;
            },
            .rdb => markers.rdb = v,
            .@"rdb-format" => rdb_format = std.meta.stringToEnum(RdbFormat, v) orelse
                return usage(arena, message, "unknown --rdb-format {s}; expected lyrdb or ascii", .{v}),
            .heatmap => markers.heatmap = v,
            .@"heatmap-window" => markers.heatmap_window = blk: {
                const um = std.fmt.parseFloat(f64, v) catch 0;
                if (!(um > 0 and std.math.isFinite(um))) return usage(arena, message, "--heatmap-window wants a positive length in um, got {s}", .{v});
                break :blk um;
            },
            .@"dump-layers" => markers.dump_layers = v,
            .hierarchy => hierarchy = std.meta.stringToEnum(gpurify.hier_drc.Mode, v) orelse
                return usage(arena, message, "unknown --hierarchy {s}; expected flat, hierarchical or tiled", .{v}),
            .tile => tile_um = blk: {
                const um = std.fmt.parseFloat(f64, v) catch 0;
                if (!(um > 0 and std.math.isFinite(um))) return usage(arena, message, "--tile wants a positive length in um, got {s}", .{v});
                break :blk um;
            },
            .incremental => incremental = v,
            .whatif => debug_files.whatif = v,
            .@"write-waivers" => debug_files.waivers = v,
            // `--define NAME[=VALUE]`: a Verilog macro defined before reading.
            .define => {
                const at = std.mem.indexOfScalar(u8, v, '=') orelse v.len;
                if (at == 0) return usage(arena, message, "--define wants NAME or NAME=VALUE, got {s}", .{v});
                try defines.append(arena, .{ .name = v[0..at], .value = if (at < v.len) v[at + 1 ..] else "" });
            },
            .@"tie-low" => reading.tie_low = v,
            .@"tie-high" => reading.tie_high = v,
            .case => reading.case = std.meta.stringToEnum(@TypeOf(reading.case), v) orelse
                return usage(arena, message, "unknown --case {s}; expected sensitive or insensitive", .{v}),
            .bus => reading.bus = std.meta.stringToEnum(@TypeOf(reading.bus), v) orelse
                return usage(arena, message, "unknown --bus {s}; expected square or angle", .{v}),
            .top => top = .{ .root = v },
            .cell => top = .{ .cell = v },
            .rule => try rules.append(arena, v),
            .@"skip-rule" => try skip_rules.append(arena, v),
            .recipe => recipe = v,
            .@"early-budget" => early_budget = std.fmt.parseInt(u64, v, 10) catch
                return usage(arena, message, "--early-budget wants a whole number of work units, 0 or more, got {s}", .{v}),
            .area => area_um = areaOf(v) orelse
                return usage(arena, message, "--area wants x0,y0,x1,y1 in um with x0 < x1 and y0 < y1, got {s}", .{v}),
            .@"short-net" => try short_nets.append(arena, v),
            .@"short-ignore" => try short_ignore.append(arena, v),
            .@"short-cut" => try short_cut.append(arena, v),
            .@"short-window" => shorts.window = areaOf(v) orelse
                return usage(arena, message, "--short-window wants x0,y0,x1,y1 in um with x0 < x1 and y0 < y1, got {s}", .{v}),
            .@"short-order" => shorts.supplies_first = switch (std.meta.stringToEnum(enum { names, supplies }, v) orelse
                return usage(arena, message, "unknown --short-order {s}; expected names or supplies", .{v})) {
                .names => false,
                .supplies => true,
            },
            .@"short-labels" => short_labels = v,
            .checkpoint, .@"resume" => {
                if (checkpoint != null) return usage(arena, message, "--checkpoint and --resume were both given; a run starts a checkpoint directory or resumes one", .{});
                checkpoint = .{ .dir = v, .mode = if (f == .checkpoint) .fresh else .@"resume" };
            },
            .@"lvs-report" => lvs_report = v,
            .l2n => l2n = v,
            .lvsdb => lvsdb = v,
            .xref, .@"xref-net", .@"xref-device", .@"xref-shapes" => return usage(arena, message, "{s} belongs to the cross-reference query, which runs nothing: gpurify lvs --xref <file.lvsdb> --xref-net <net>", .{name}),
            // `deck`'s own: the takes check below refuses them here.
            .from, .precision, .rd => {},
            // A switch was answered above: it takes no value.
            .help, .version, .early, .@"early-rules", .floorplan, .eco, .partial, .@"assume-unread-unrelated" => unreachable,
        }
    }

    const sub = std.meta.stringToEnum(Subcommand, word) orelse
        return usage(arena, message, "unknown subcommand {s}; expected drc, erc, lvs, pex, all, lib, xor, fill, enhance, system, compare or deck", .{word});
    const takes: Takes = switch (sub) {
        // `xor` reports as the DRC stage; `fill` and `enhance` report DRC
        // on the layout they write.
        .drc => .{ .checks = .{ .drc = true }, .hierarchy = true },
        .xor, .fill, .enhance => .{ .checks = .{ .drc = true } },
        // ERC reads a reference only to place `--currents` through LVS.
        .erc => .{ .checks = .{ .erc = true }, .intent = true, .currents = true, .reference = true, .hierarchy = true },
        .lvs => .{ .checks = .{ .lvs = true }, .reference = true },
        // `pex`'s reference names its netlist (PEX-017), through LVS.
        .pex => .{ .checks = .{ .pex = true }, .quasistatic = true, .reference = true, .hierarchy = true },
        // `all` keeps LVS selected without a reference, so it reports Skipped.
        .all => .{ .checks = .all, .intent = true, .currents = true, .reference = true, .hierarchy = true },
        // `lib` cross-checks a reference against its spec's pins; `system`'s
        // reference is the system netlist.
        .lib, .system => .{ .checks = .{}, .reference = true },
    };
    const edit: ?Edit = switch (sub) {
        .fill => .fill,
        .enhance => .enhance,
        .drc, .erc, .lvs, .pex, .all, .lib, .xor, .system => null,
    };
    const two = sub == .xor or edit != null;
    const n = layouts.items.len;
    if (!two and n > 1) return usage(arena, message, "one layout file, but a second was given: {s}", .{layouts.items[1]});
    if (two and n > 2) return usage(arena, message, "two layout files, but a third was given: {s}", .{layouts.items[2]});
    if (two and n < 2) {
        if (edit != null) return usage(arena, message, "{s} writes the edited layout to a new file: {s} <layout> <output.gds|output.oas> --deck <deck>", .{ word, word });
        return usage(arena, message, "xor compares two layout files: xor <layout> <other> --deck <deck>", .{});
    }
    const is_lib = sub == .lib;
    if (!is_lib and spec != null) return usage(arena, message, "{s} takes no --spec", .{word});
    if (!is_lib and output_dir != null) return usage(arena, message, "{s} takes no --output-dir", .{word});
    // `lib` compares one macro LEF's pins; any other command reads a DEF
    // layout's LEFs, and only a DEF layout's.
    const def_layout = n > 0 and gpurify.isDef(layouts.items[0]);
    if (is_lib and (def_layout or lef.items.len > 1)) return usage(arena, message, "lib reads a GDS layout and at most one macro --lef", .{});
    if (edit != null and def_layout) return usage(arena, message, "{s} edits a GDS layout, not a DEF", .{word});
    if (!is_lib and lef.items.len > 0 and !def_layout) return usage(arena, message, "{s} takes --lef only with a DEF layout (*.def)", .{word});
    if (is_lib and format != .text) return usage(arena, message, "lib writes its files under --output-dir and takes no --format", .{});
    if (is_lib and spec == null) return usage(arena, message, "lib requires a macro spec (--spec)", .{});
    if (is_lib and output_dir == null) return usage(arena, message, "lib requires --output-dir", .{});
    if (intent != null and !takes.intent) return usage(arena, message, "{s} takes no --intent", .{word});
    if (reference.items.len > 0 and !takes.reference) return usage(arena, message, "{s} takes no --reference", .{word});
    if (currents != null and !takes.currents) return usage(arena, message, "{s} takes no --currents", .{word});
    if (currents != null and reference.items.len == 0) return usage(arena, message, "--currents needs the reference netlist (--reference): LVS is what places each simulated instance on a layout device", .{});
    if (power != null and !takes.currents) return usage(arena, message, "{s} takes no --power", .{word});
    if (power != null and reference.items.len == 0) return usage(arena, message, "--power needs the reference netlist (--reference): LVS is what places each instance on a layout device", .{});
    if ((vcd != null or windows != null) and takes.currents and currents == null) return usage(arena, message, "--vcd and --windows need --currents: they name the simulated instances it places", .{});
    if (esd_netlist != null and takes.intent and intent == null) return usage(arena, message, "--esd-netlist needs the design intent (--intent): the supplies a pin discharges into are the intent's", .{});
    // `erc` with a reference and no layout checks the netlist alone (E02).
    const netlist_only = sub == .erc and n == 0 and reference.items.len > 0;
    if (netlist_only and incremental != null) return usage(arena, message, "--incremental keeps the state of a layout's checks, and erc on a netlist alone reads no layout", .{});
    if (netlist_only and (currents != null or power != null)) return usage(arena, message, "erc on a netlist alone takes no --currents or --power: LVS places them on a layout", .{});
    if (sub == .erc and !netlist_only and reference.items.len > 0 and currents == null and power == null) return usage(arena, message, "erc takes --reference only with --currents or --power, which LVS places through it", .{});
    if (quasistatic.items.len > 0 and !takes.quasistatic) return usage(arena, message, "{s} takes no --quasistatic", .{word});
    if (hierarchy != null and !takes.hierarchy) return usage(arena, message, "{s} takes no --hierarchy", .{word});
    if (sub == .erc and hierarchy == .tiled) return usage(arena, message, "erc runs flat or hierarchical: --hierarchy tiled tiles DRC alone", .{});
    if (sub == .pex and hierarchy == .tiled) return usage(arena, message, "pex runs flat or hierarchical: --hierarchy tiled tiles DRC alone", .{});
    if (netlist_only and hierarchy != null) return usage(arena, message, "--hierarchy reads a layout's cells, and erc on a netlist alone reads no layout", .{});
    if (tile_um != null and hierarchy != .tiled) return usage(arena, message, "--tile sizes the tiles of --hierarchy tiled, which was not given", .{});
    if (random_walk != null and !takes.quasistatic) return usage(arena, message, "{s} takes no --random-walk", .{word});
    if (random_walk != null and quasistatic.items.len == 0) return usage(arena, message, "--random-walk solves the --quasistatic nets, and none was named", .{});
    const looped = seen.contains(.@"return") or seen.contains(.frequency) or seen.contains(.sweep) or seen.contains(.ladder) or seen.contains(.touchstone);
    if (takes.quasistatic and looped and loop_nets.items.len == 0) return usage(arena, message, "--return, --frequency, --sweep, --ladder and --touchstone belong to the --loop solve, and no --loop net was named", .{});
    if (loop_nets.items.len > 0 and return_nets.items.len == 0) return usage(arena, message, "--loop needs a --return net for its current to return on", .{});
    if (frequencies.items.len > loops.max_frequencies) return usage(arena, message, "--frequency and --sweep give {d} frequencies, past the {d} one solve takes", .{ frequencies.items.len, loops.max_frequencies });
    if (loop_nets.items.len > 0 and frequencies.items.len == 0) try frequencies.append(arena, loops.default_frequency_hz);
    if (sub == .lvs and reference.items.len == 0) return usage(arena, message, "lvs requires a reference netlist (--reference)", .{});
    const compared = lvs_report != null or l2n != null or lvsdb != null;
    if ((compared or early) and takes.reference and reference.items.len == 0) return usage(arena, message, "--lvs-report, --l2n, --lvsdb and --early are about the comparison with --reference, which was not given", .{});
    reading.defines = defines.items;
    const shaped = defines.items.len > 0 or reading.tie_low != null or reading.tie_high != null or reading.case != .sensitive or reading.bus != .square;
    if (shaped and (reference.items.len == 0 or sub == .system)) return usage(arena, message, "--define, --tie-low, --tie-high, --case and --bus say how a --reference is read, and {s} reads none", .{word});
    // A check with no parasitic network would write an empty file that reads as clean.
    // A system writes its assembly's network (PEX-015) as SPEF or DSPF.
    const assembly_format = sub == .system and (format == .spef or format == .dspf);
    if ((format == .spef or format == .dspf or format == .spice or format == .gpdb) and !takes.checks.pex and !assembly_format) return usage(arena, message, "--format {t} is not something this check produces", .{format});
    if (format == .rail and !takes.checks.erc) return usage(arena, message, "--format rail is not something this check produces", .{});
    if (output != null and format != .spef and format != .dspf and format != .spice) return usage(arena, message, "-o names where --format spef, dspf or spice writes each corner, and the format is {t}", .{format});
    if (triplet != null and format != .spef) return usage(arena, message, "--triplet names the corners of SPEF's min:typ:max slots, and the format is {t}", .{format});
    if (rdb_format != null and markers.rdb == null) return usage(arena, message, "--rdb-format names the format of --rdb FILE, which was not given", .{});
    markers.rdb_format = rdb_format orelse .lyrdb;
    if (markers.heatmap_window != null and markers.heatmap == null) return usage(arena, message, "--heatmap-window sizes the windows of --heatmap FILE, which was not given", .{});
    const marked = markers.rdb != null or markers.heatmap != null or markers.dump_layers != null;
    if (marked and (two or is_lib or sub == .system)) return usage(arena, message, "{s} takes no --rdb, --heatmap or --dump-layers", .{word});
    if (markers.dump_layers != null and def_layout) return usage(arena, message, "--dump-layers adds the derived layers to a GDS layout, not a DEF", .{});
    if (seen.contains(.top) and seen.contains(.cell)) return usage(arena, message, "--top and --cell each name the one cell to check; give one", .{});
    // A cell other cells may place has no one place in the file for what
    // is written into it: it would repeat at every placement.
    if (edit != null and seen.contains(.cell)) return usage(arena, message, "{s} writes its edit into a top cell of the file, and a cell --cell names may be placed many times, each placement taking the edit: name a top cell with --top", .{word});
    if (markers.dump_layers != null and seen.contains(.cell)) return usage(arena, message, "--dump-layers adds the derived layers to a top cell of the file, and a cell --cell names may be placed many times, each placement taking them: name a top cell with --top", .{});
    for (rules.items) |r| for (skip_rules.items) |s| if (std.mem.eql(u8, r, s))
        return usage(arena, message, "--rule {s} and --skip-rule {s} ask for the same rule both ways", .{ r, s });
    if (early_budget != null and !early_rules) return usage(arena, message, "--early-budget bounds the --early-rules subset, which was not asked for", .{});
    if (sub == .system and deck != null) return usage(arena, message, "system takes no --deck: each die names its deck in the system file", .{});
    // Every option the table does not give this command, after the
    // messages above that say more.
    const command = std.meta.stringToEnum(options.Command, word).?; // a Subcommand is a Command
    var given = seen.iterator();
    while (given.next()) |f| if (!options.rows.get(f).takes.contains(command))
        return usage(arena, message, "{s} takes no {s}", .{ word, spelling(f) });
    // A netlist in the reference's terms needs the pairing LVS makes.
    var checks = takes.checks;
    assert(!(seen.contains(.top) and seen.contains(.cell)));
    if ((format == .spice or format == .dspf) and reference.items.len > 0) checks.lvs = true;
    // Early LVS reports power-to-ground shorts first (catalog LVS-082),
    // unless --short-order says otherwise.
    if (early and !seen.contains(.@"short-order")) shorts.supplies_first = true;
    shorts.nets = short_nets.items;
    shorts.ignore_layers = short_ignore.items;
    shorts.cut_layers = short_cut.items;

    var cli: Cli = .{
        .inputs = .{ .layout = "", .deck = "", .reference = reference.items, .intent = intent, .currents = currents, .power = power, .vcd = vcd, .windows = windows, .netlist = reading, .top = top, .short_labels = short_labels, .every_cell_a_box = early },
        // Only the results database and an area draw markers: the heat map
        // counts findings and the dump copies layers, both from the flat
        // layout.
        .options = .{ .checks = checks, .quasistatic_nets = quasistatic.items, .random_walk = random_walk, .loops = .{ .signals = loop_nets.items, .returns = return_nets.items, .frequencies_hz = loops.ascending(frequencies.items), .ladder = loop_files.ladder != null }, .drc_mode = if (checks.drc) hierarchy else null, .erc_mode = if (checks.erc) hierarchy else null, .pex_hierarchical = checks.pex and hierarchy == .hierarchical, .tile_um = tile_um, .markers = markers.rdb != null or area_um != null, .reads_layout = markers.heatmap != null or markers.dump_layers != null, .recipe = recipe, .early = if (early_rules) .{ .budget = early_budget } else null, .shorts = shorts, .lvs_report = compared, .lvs_mode = if (early) .early else .full, .dynamic_waves = dynamic_waves != null, .noise_map = noise_map != null, .floorplan = floorplan },
        .format = format,
        .command = .check,
        .backend = backend,
        .threads = threads,
        .output = output,
        .triplet = triplet,
        .markers = markers,
        .selection = .{ .rules = rules.items, .skip_rules = skip_rules.items, .area_um = area_um },
        .lvs_report = lvs_report,
        .l2n = l2n,
        .lvsdb = lvsdb,
        .esd_netlist = esd_netlist,
        .thermal_map = thermal_map,
        .dynamic_waves = dynamic_waves,
        .noise_map = noise_map,
        .sim_models = sim_models.items,
        .loop_files = loop_files,
        .checkpoint = checkpoint,
        .incremental = incremental,
        .debug = debug_files,
    };
    if (debug.usageOf(&cli)) |why| return usage(arena, message, "{s}", .{why});
    if (sub == .system) {
        if (n == 0) return usage(arena, message, "system needs a system description: system <system.json> --reference <netlist>", .{});
        if (reference.items.len != 1) return usage(arena, message, "system requires one system netlist (--reference)", .{});
        cli.command = .{ .system = layouts.items[0] };
        return cli;
    }
    if (n == 0 and !netlist_only) return usage(arena, message, "{s} needs a layout file: {s} <layout> --deck <deck>", .{ word, word });
    cli.inputs.layout = if (netlist_only) "" else layouts.items[0];
    cli.inputs.deck = deck orelse return usage(arena, message, "--deck <deck> is required", .{});
    if (!is_lib) cli.inputs.lef = lef.items;
    cli.command = if (is_lib)
        .{ .lib = .{ .spec = spec.?, .output_dir = output_dir.?, .lef = if (lef.items.len > 0) lef.items[0] else null } }
    else if (edit) |e|
        .{ .edit = .{ .edit = e, .output = layouts.items[1], .eco = eco } }
    else if (sub == .xor)
        .{ .xor = layouts.items[1] }
    else
        .check;
    assert((cli.inputs.layout.len > 0) != netlist_only and cli.inputs.deck.len > 0);
    return cli;
}

// ---- private ----

fn usage(arena: Allocator, message: *[]const u8, comptime fmt: []const u8, args: anytype) Error {
    message.* = try std.fmt.allocPrint(arena, fmt, args);
    return error.Usage;
}

/// `x0,y0,x1,y1`, four finite numbers with `x0 < x1` and `y0 < y1`, or null.
fn areaOf(text: []const u8) ?[4]f64 {
    var out: [4]f64 = undefined;
    var parts = std.mem.splitScalar(u8, text, ',');
    for (&out) |*v| {
        v.* = std.fmt.parseFloat(f64, parts.next() orelse return null) catch return null;
        if (!std.math.isFinite(v.*)) return null;
    }
    if (parts.next() != null) return null;
    if (!(out[0] < out[2] and out[1] < out[3])) return null;
    return out;
}

// ---- tests ----

fn parseLine(arena: Allocator, line: []const u8) Error!Cli {
    var argv: std.ArrayList([]const u8) = .empty;
    var words = std.mem.tokenizeScalar(u8, line, ' ');
    while (words.next()) |w| try argv.append(arena, w);
    var message: []const u8 = "";
    return parse(arena, argv.items, &message);
}

fn refusal(arena: Allocator, line: []const u8) ![]const u8 {
    var argv: std.ArrayList([]const u8) = .empty;
    var words = std.mem.tokenizeScalar(u8, line, ' ');
    while (words.next()) |w| try argv.append(arena, w);
    var message: []const u8 = "";
    if (parse(arena, argv.items, &message)) |_| return error.TestUnexpectedResult else |err| try std.testing.expectEqual(error.Usage, err);
    return message;
}

test "a full command line reaches every field" {
    // Oracle: construct-from-answer, against docs/src/reference/cli.md
    // (Options): every value reads back as given, --quasistatic repeats in
    // order, and `all` selects all four checks.
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const cli = try parseLine(a, "pex top.gds --deck d.deck --format spef --quasistatic vdd --quasistatic clk");
    try testing.expectEqualStrings("top.gds", cli.inputs.layout);
    try testing.expectEqualStrings("d.deck", cli.inputs.deck);
    try testing.expectEqual(Format.spef, cli.format);
    try testing.expectEqual(2, cli.options.quasistatic_nets.len);
    try testing.expectEqualStrings("vdd", cli.options.quasistatic_nets[0]);
    try testing.expectEqualStrings("clk", cli.options.quasistatic_nets[1]);
    try testing.expectEqual(null, cli.options.random_walk);
    const walk = try parseLine(a, "pex top.gds --deck d.deck --quasistatic clk --random-walk 0.005");
    try testing.expectEqual(0.005, walk.options.random_walk.?);
    const all = try parseLine(a, "all t --deck d --reference r --intent i");
    try testing.expectEqual(gpurify.Checks.all, all.options.checks);
    try testing.expect(all.inputs.reference.len == 1 and all.inputs.intent != null);
    // docs/src/reference/cli.md (Options, `--reference`): a Verilog top is
    // given beside its cell library.
    const two = try parseLine(a, "lvs t --deck d --reference cells.spice --reference top.v");
    try testing.expectEqualStrings("cells.spice", two.inputs.reference[0]);
    try testing.expectEqualStrings("top.v", two.inputs.reference[1]);
}

test "the reference reading flags reach the netlist options" {
    // Oracle: docs/src/reference/lvs/netlists.md (Reading options): each flag
    // reads back as given, `--define` repeats in order with and without a
    // value, and the flags are refused where no reference is read.
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const cli = try parseLine(a, "lvs t --deck d --reference top.v --define USE_POWER_PINS --define W=4 --tie-low VSS --tie-high VDD --case insensitive --bus angle");
    const r = cli.inputs.netlist;
    try testing.expectEqual(2, r.defines.len);
    try testing.expectEqualStrings("USE_POWER_PINS", r.defines[0].name);
    try testing.expectEqualStrings("", r.defines[0].value);
    try testing.expectEqualStrings("W", r.defines[1].name);
    try testing.expectEqualStrings("4", r.defines[1].value);
    try testing.expectEqualStrings("VSS", r.tie_low.?);
    try testing.expectEqualStrings("VDD", r.tie_high.?);
    try testing.expectEqual(.insensitive, r.case);
    try testing.expectEqual(.angle, r.bus);
    _ = try refusal(a, "drc t --deck d --define X");
    _ = try refusal(a, "lvs t --deck d --reference r --define =1");
    _ = try refusal(a, "lvs t --deck d --reference r --bus round");
    _ = try refusal(a, "all t --deck d --tie-low VSS");
}

test "a simulator netlist with a reference also runs LVS for its names" {
    // Oracle: docs/src/reference/cli.md (Formats, Options) and
    // docs/src/reference/pex/output.md (PEX-017): `pex --reference
    // --format spice` names the netlist through LVS's pairing; `-o` sends
    // the corners to files; DSPF's instance section takes the same names.
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const cli = try parseLine(a, "pex ota.gds --deck sky130 --reference ota.spice --format spice -o ota.pex.spice");
    try testing.expectEqual(Format.spice, cli.format);
    try testing.expectEqual(gpurify.Checks{ .lvs = true, .pex = true }, cli.options.checks);
    try testing.expectEqualStrings("ota.pex.spice", cli.output.?);
    try testing.expectEqual(gpurify.Checks{ .lvs = true, .pex = true }, (try parseLine(a, "pex t --deck d --reference r --format dspf")).options.checks);
    // Without a reference there is nothing to pair, and SPEF needs no names.
    try testing.expectEqual(gpurify.Checks{ .pex = true }, (try parseLine(a, "pex t --deck d --format spice")).options.checks);
    try testing.expectEqual(gpurify.Checks{ .pex = true }, (try parseLine(a, "pex t --deck d --reference r --format spef")).options.checks);
}

test "spef and dspf send the corners to files too, and --triplet names spef's three slots" {
    // Oracle: docs/src/reference/pex/output.md (Process corners, P21):
    // `-o FILE` writes every corner alone to `FILE.<corner>` in any
    // parasitic format; `--triplet MIN,TYP,MAX` names the three corners
    // whose values fill SPEF's slots, in order.
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const spef = try parseLine(a, "pex t --deck d --format spef --triplet cbest,nominal,cworst -o t.spef");
    try testing.expectEqualStrings("t.spef", spef.output.?);
    const names = spef.triplet.?;
    for ([_][]const u8{ "cbest", "nominal", "cworst" }, names) |want, got| try testing.expectEqualStrings(want, got);
    try testing.expectEqualStrings("t.dspf", (try parseLine(a, "pex t --deck d --format dspf -o t.dspf")).output.?);
    try testing.expect((try parseLine(a, "pex t --deck d --format spef")).triplet == null);
}

test "lib takes its spec, directory and macro lef and runs no check" {
    // Oracle: docs/src/reference/cli.md (Commands, Options): `lib` reads its
    // spec, directory and macro LEF, and runs no check.
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const cli = try parseLine(arena.allocator(), "lib t --deck d --spec s.json --output-dir o --lef m.lef");
    try testing.expectEqualStrings("s.json", cli.command.lib.spec);
    try testing.expectEqualStrings("o", cli.command.lib.output_dir);
    try testing.expectEqualStrings("m.lef", cli.command.lib.lef.?);
    try testing.expectEqual(gpurify.Checks{}, cli.options.checks);
    try testing.expectEqual(0, cli.inputs.lef.len);
}

test "system takes its description and netlist" {
    // Oracle: docs/src/reference/cli.md (Synopsis, Options): the description is
    // the one positional file, the system netlist `--reference`, and no
    // single-die check runs.
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const cli = try parseLine(arena.allocator(), "system stack.json --reference sys.spice --format json");
    try testing.expectEqualStrings("stack.json", cli.command.system);
    try testing.expectEqualStrings("sys.spice", cli.inputs.reference[0]);
    try testing.expectEqual(Format.json, cli.format);
    try testing.expectEqual(gpurify.Checks{}, cli.options.checks);
    // The assembly's parasitics (PEX-015): SPEF or DSPF, one file.
    for ([_]Format{ .spef, .dspf }) |format| {
        const line = try std.fmt.allocPrint(arena.allocator(), "system stack.json --reference sys.spice --format {t}", .{format});
        try testing.expectEqual(format, (try parseLine(arena.allocator(), line)).format);
    }
}

test "xor takes its two layouts in order, and no other check has a second" {
    // Oracle: construct-from-answer, against docs/src/reference/cli.md
    // (Synopsis, Commands).
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const cli = try parseLine(a, "xor a.gds b.gds --deck d --format json");
    try testing.expectEqualStrings("a.gds", cli.inputs.layout);
    try testing.expectEqualStrings("b.gds", cli.command.xor);
    try testing.expectEqual(Format.json, cli.format);
    try testing.expectEqual(Command.check, (try parseLine(a, "drc a.gds --deck d")).command);
}

test "a def layout takes its lefs in order" {
    // Oracle: construct-from-answer, against docs/src/reference/cli.md
    // (Options, `--lef`).
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const cli = try parseLine(arena.allocator(), "pex top.def --deck d --lef tech.lef --lef cells.lef");
    try testing.expectEqualStrings("tech.lef", cli.inputs.lef[0]);
    try testing.expectEqualStrings("cells.lef", cli.inputs.lef[1]);
}

test "the defaults are text, auto and one thread per cpu" {
    // Oracle: docs/src/reference/cli.md (Options): --format defaults to text,
    // --backend to auto, --threads to one per CPU (null here), --hierarchy
    // to the deck's control (null here), flat without one.
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const cli = try parseLine(a, "drc t --deck d");
    try testing.expectEqual(Format.text, cli.format);
    try testing.expectEqual(Backend.auto, cli.backend);
    try testing.expectEqual(null, cli.threads);
    try testing.expectEqual(null, cli.options.drc_mode);
    const picked = try parseLine(a, "drc t --deck d --backend cuda --threads 8 --hierarchy hierarchical");
    try testing.expectEqual(Backend.cuda, picked.backend);
    try testing.expectEqual(8, picked.threads.?);
    try testing.expectEqual(gpurify.hier_drc.Mode.hierarchical, picked.options.drc_mode.?);
    try testing.expectEqual(null, cli.options.erc_mode);
    try testing.expectEqual(null, picked.options.erc_mode);
    // ERC takes --hierarchy as DRC does (tiled runs it flat), else the deck's.
    try testing.expectEqual(.hierarchical, (try parseLine(a, "erc t --deck d --hierarchy hierarchical")).options.erc_mode.?);
    try testing.expectEqual(.hierarchical, (try parseLine(a, "all t --deck d --hierarchy hierarchical")).options.erc_mode.?);
    try testing.expectEqual(.tiled, (try parseLine(a, "all t --deck d --hierarchy tiled")).options.erc_mode.?);
    try testing.expectEqual(null, (try parseLine(a, "erc t --deck d")).options.erc_mode);
    // PEX follows --hierarchy hierarchical alone, on pex and all.
    try testing.expect((try parseLine(a, "pex t --deck d --hierarchy hierarchical")).options.pex_hierarchical);
    try testing.expect((try parseLine(a, "all t --deck d --hierarchy hierarchical")).options.pex_hierarchical);
    try testing.expect(!(try parseLine(a, "pex t --deck d --hierarchy flat")).options.pex_hierarchical);
    try testing.expect(!(try parseLine(a, "erc t --deck d --hierarchy hierarchical")).options.pex_hierarchical);
}

test "an edit writes its second file and reports drc" {
    // Oracle: construct-from-answer, against docs/src/reference/cli.md
    // (Commands): `fill` and `enhance` take the layout and the file to write,
    // report DRC, and take no option of their own; without the output, or on a
    // DEF, they are refused.
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for ([_][]const u8{ "fill", "enhance" }, [_]Edit{ .fill, .enhance }) |word, edit| {
        const cli = try parseLine(a, try std.fmt.allocPrint(a, "{s} a.gds b.gds --deck d --format json", .{word}));
        try testing.expectEqual(edit, cli.command.edit.edit);
        try testing.expectEqualStrings("b.gds", cli.command.edit.output);
        try testing.expect(!cli.command.edit.eco);
        try testing.expectEqual(gpurify.Checks{ .drc = true }, cli.options.checks);
        try testing.expectEqual(Format.json, cli.format);
        inline for (.{ "{s} a.gds --deck d", "{s} a.def b.gds --deck d", "{s} a.gds b.gds --deck d --quasistatic n" }) |bad| {
            _ = try refusal(a, try std.fmt.allocPrint(a, bad, .{word}));
        }
    }
}

test "--eco is fill's alone" {
    // Oracle: construct-from-answer, against docs/src/reference/cli.md
    // (Options): a switch `fill` takes and `enhance` and `drc` refuse.
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try testing.expect((try parseLine(a, "fill a.gds b.gds --deck d --eco")).command.edit.eco);
    _ = try refusal(a, "enhance a.gds b.gds --deck d --eco");
    _ = try refusal(a, "drc a.gds --deck d --eco");
}

test "the marker outputs read back as given" {
    // Oracle: construct-from-answer, against docs/src/reference/cli.md
    // (Options, Marker outputs): every path and the window read back, and
    // the format defaults to lyrdb.
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const cli = try parseLine(a, "drc t.gds --deck d --rdb t.lyrdb --heatmap h.json --heatmap-window 2.5 --dump-layers d.gds");
    try testing.expectEqualStrings("t.lyrdb", cli.markers.rdb.?);
    try testing.expectEqual(RdbFormat.lyrdb, cli.markers.rdb_format);
    try testing.expectEqualStrings("h.json", cli.markers.heatmap.?);
    try testing.expectEqual(2.5, cli.markers.heatmap_window.?);
    try testing.expectEqualStrings("d.gds", cli.markers.dump_layers.?);
    try testing.expectEqual(RdbFormat.ascii, (try parseLine(a, "all t --deck d --rdb t.db --rdb-format ascii")).markers.rdb_format);
    try testing.expectEqual(Markers{}, (try parseLine(a, "drc t --deck d")).markers);
    // Only --rdb asks the run for markers.
    try testing.expect(cli.options.markers);
    try testing.expect(!(try parseLine(a, "drc t --deck d --heatmap h --dump-layers d.gds")).options.markers);
    try testing.expect(!(try parseLine(a, "drc t --deck d")).options.markers);
}

test "the lvs report and early flags read back as given" {
    // Oracle: construct-from-answer, against docs/src/reference/cli.md
    // (Options: --lvs-report, --early): the report's path and the run's
    // mode read back; early boxes every cell at load and isolates supply
    // shorts first unless --short-order says otherwise; both need a
    // reference, and --early takes no value.
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const cli = try parseLine(a, "lvs t.gds --deck d --reference r.sp --lvs-report r.json --early");
    try testing.expectEqualStrings("r.json", cli.lvs_report.?);
    try testing.expect(cli.options.lvs_report);
    try testing.expectEqual(.early, cli.options.lvs_mode);
    try testing.expect(cli.inputs.every_cell_a_box);
    try testing.expect(cli.options.shorts.supplies_first);
    const plain = try parseLine(a, "lvs t.gds --deck d --reference r.sp");
    try testing.expect(!plain.options.lvs_report and plain.lvs_report == null);
    try testing.expectEqual(.full, plain.options.lvs_mode);
    try testing.expect(!plain.inputs.every_cell_a_box);
    try testing.expect(!(try parseLine(a, "lvs t --deck d --reference r --early --short-order names")).options.shorts.supplies_first);
    _ = try refusal(a, "drc t --deck d --early");
    _ = try refusal(a, "all t --deck d --lvs-report r.txt");
    _ = try refusal(a, "lvs t --deck d --reference r --early=yes");
    _ = try refusal(a, "lvs t --deck d --reference r --early --early");
}

test "the early-rules switch and its budget read back as given" {
    // Oracle: construct-from-answer, against docs/src/reference/cli.md
    // (Options: --early-rules, --early-budget): the switch alone asks for
    // the subset with no budget, the budget reads back in work units, 0
    // included; a budget without the switch, a budget that is not a whole
    // number, the switch twice and either on a command other than drc are
    // refused.
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try testing.expectEqual(null, (try parseLine(a, "drc t --deck d")).options.early);
    try testing.expectEqual(null, (try parseLine(a, "drc t --deck d --early-rules")).options.early.?.budget);
    try testing.expectEqual(@as(?u64, 0), (try parseLine(a, "drc t --deck d --early-rules --early-budget 0")).options.early.?.budget);
    try testing.expectEqual(@as(?u64, 12345), (try parseLine(a, "drc t --deck d --early-budget=12345 --early-rules")).options.early.?.budget);
    _ = try refusal(a, "drc t --deck d --early-budget 10");
    _ = try refusal(a, "drc t --deck d --early-rules --early-budget -1");
    _ = try refusal(a, "drc t --deck d --early-rules --early-budget 1.5");
    _ = try refusal(a, "drc t --deck d --early-rules --early-rules");
    _ = try refusal(a, "drc t --deck d --early-rules=yes");
    _ = try refusal(a, "erc t --deck d --early-rules");
    _ = try refusal(a, "all t --deck d --early-rules");
}

test "every malformed command line is refused with its message" {
    // Oracle: the command line docs/src/reference/cli.md documents (Rust's
    // args.rs table, plus --backend and --threads): each line breaks one rule,
    // and the message names that rule.
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const cases = [_][2][]const u8{
        .{ "", "expected a subcommand: drc, erc, lvs, pex, all, lib, xor, fill, enhance, system, compare or deck" },
        .{ "dcr t --deck d", "unknown subcommand dcr; expected drc, erc, lvs, pex, all, lib, xor, fill, enhance, system, compare or deck" },
        .{ "system s.json --deck d --reference r", "system takes no --deck: each die names its deck in the system file" },
        .{ "system --reference r", "system needs a system description: system <system.json> --reference <netlist>" },
        .{ "system s.json", "system requires one system netlist (--reference)" },
        .{ "system s.json --reference a --reference b", "system requires one system netlist (--reference)" },
        .{ "system s.json --reference r --intent i", "system takes no --intent" },
        .{ "system s.json --reference r --format spice", "--format spice is not something this check produces" },
        .{ "system s.json --reference r --format gpdb", "--format gpdb is not something this check produces" },
        .{ "xor t --deck d", "xor compares two layout files: xor <layout> <other> --deck <deck>" },
        .{ "xor t u v --deck d", "two layout files, but a third was given: v" },
        .{ "xor t u --deck d --intent i", "xor takes no --intent" },
        .{ "xor t u --deck d --quasistatic n", "xor takes no --quasistatic" },
        .{ "xor t u --deck d --format spef", "--format spef is not something this check produces" },
        .{ "pex t --deck d --temperature 85", "unknown option --temperature" },
        .{ "lib t --deck d --output-dir o", "lib requires a macro spec (--spec)" },
        .{ "lib t --deck d --spec s", "lib requires --output-dir" },
        .{ "drc t --deck d --spec s", "drc takes no --spec" },
        .{ "drc t.gds --deck d --lef t.lef", "drc takes --lef only with a DEF layout (*.def)" },
        .{ "lib t.def --deck d --spec s --output-dir o", "lib reads a GDS layout and at most one macro --lef" },
        .{ "lib t --deck d --spec s --output-dir o --lef a --lef b", "lib reads a GDS layout and at most one macro --lef" },
        .{ "lib t --deck d --spec s --output-dir o --accuracy 2", "--accuracy is no longer an option: the macro spec's `accuracy` field says it now" },
        .{ "pex t --deck d --p2p VDD:1,2:3,4", "--p2p is no longer an option: the deck's `report p2p \"<net>\" at [(x, y), ..]` statement says it now" },
        .{ "pex t --deck d --coupling a:b", "--coupling is no longer an option: the deck's `report coupling \"<net>\" \"<net>\"` statement says it now" },
        .{ "drc t --deck d --cluster 2.5um", "--cluster is no longer an option: the deck's `report cluster <len>` statement says it now" },
        .{ "drc --deck d", "drc needs a layout file: drc <layout> --deck <deck>" },
        .{ "drc t", "--deck <deck> is required" },
        .{ "drc t u --deck d", "one layout file, but a second was given: u" },
        .{ "drc t --deck", "--deck wants a value" },
        .{ "drc t --deck d --nonsense", "unknown option --nonsense" },
        .{ "drc t --deck d --format gds", "unknown --format gds; expected text, json, spef, dspf, spice, gpdb or rail" },
        .{ "lvs t --deck d --reference r --format spice", "--format spice is not something this check produces" },
        .{ "pex t --deck d -o x", "-o names where --format spef, dspf or spice writes each corner, and the format is text" },
        .{ "pex t --deck d --format spice --triplet a,b,c", "--triplet names the corners of SPEF's min:typ:max slots, and the format is spice" },
        .{ "pex t --deck d --format spef --triplet a,b", "--triplet wants three corner names, min,typ,max, got a,b" },
        .{ "pex t --deck d --format spef --triplet a,b,c,d", "--triplet wants three corner names, min,typ,max, got a,b,c,d" },
        .{ "pex t --deck d --format spef --triplet a,,c", "--triplet wants three corner names, min,typ,max, got a,,c" },
        .{ "pex t --deck d --triplet a,b,c", "--triplet names the corners of SPEF's min:typ:max slots, and the format is text" },
        .{ "pex t --deck d --format spice -o", "-o wants a file name" },
        .{ "drc t --deck d --grid 1000", "unknown option --grid" },
        .{ "drc t --deck d --no-strict-layers", "unknown option --no-strict-layers" },
        .{ "drc t --deck d --output o", "unknown option --output" },
        .{ "drc t --deck d --check-determinism", "unknown option --check-determinism" },
        .{ "lib t --deck d --spec s --output-dir o --work w", "unknown option --work" },
        .{ "drc t --deck d --intent i", "drc takes no --intent" },
        .{ "erc t --deck d --esd-netlist e.sp", "--esd-netlist needs the design intent (--intent): the supplies a pin discharges into are the intent's" },
        .{ "drc t --deck d --esd-netlist e.sp", "drc takes no --esd-netlist" },
        .{ "erc t --deck d --reference r", "erc takes --reference only with --currents or --power, which LVS places through it" },
        .{ "erc --deck d --reference r --currents c", "erc on a netlist alone takes no --currents or --power: LVS places them on a layout" },
        .{ "erc --deck d --intent i.json", "erc needs a layout file: erc <layout> --deck <deck>" },
        .{ "erc t --deck d --currents c", "--currents needs the reference netlist (--reference): LVS is what places each simulated instance on a layout device" },
        .{ "lvs t --deck d --reference r --currents c", "lvs takes no --currents" },
        .{ "erc t --deck d --power p", "--power needs the reference netlist (--reference): LVS is what places each instance on a layout device" },
        .{ "lvs t --deck d --reference r --power p", "lvs takes no --power" },
        .{ "drc t --deck d --thermal-map m", "drc takes no --thermal-map" },
        .{ "erc t --deck d --vcd v", "--vcd and --windows need --currents: they name the simulated instances it places" },
        .{ "erc t --deck d --windows w", "--vcd and --windows need --currents: they name the simulated instances it places" },
        .{ "lvs t --deck d --reference r --vcd v", "lvs takes no --vcd" },
        .{ "drc t --deck d --dynamic-waves w", "drc takes no --dynamic-waves" },
        .{ "all t --deck d --quasistatic n", "all takes no --quasistatic" },
        .{ "drc t --deck d --random-walk 0.01", "drc takes no --random-walk" },
        .{ "pex t --deck d --random-walk 0.01", "--random-walk solves the --quasistatic nets, and none was named" },
        .{ "pex t --deck d --quasistatic n --random-walk 0", "--random-walk wants the target relative error, from 0.0001 to 0.5, got 0" },
        .{ "pex t --deck d --quasistatic n --random-walk nan", "--random-walk wants the target relative error, from 0.0001 to 0.5, got nan" },
        .{ "pex t --deck d --quasistatic n --random-walk 1%", "--random-walk wants the target relative error, from 0.0001 to 0.5, got 1%" },
        .{ "pex t --deck d --quasistatic-inductance", "unknown option --quasistatic-inductance" },
        .{ "lib t --deck d --spec s --output-dir o --format json", "lib writes its files under --output-dir and takes no --format" },
        .{ "lvs t --deck d", "lvs requires a reference netlist (--reference)" },
        .{ "drc t --deck d --format dspf", "--format dspf is not something this check produces" },
        .{ "pex t --deck d --format rail", "--format rail is not something this check produces" },
        .{ "drc t --deck d --backend metal", "unknown --backend metal; expected auto, cpu, cuda or hip" },
        .{ "drc t --deck d --threads 0", "--threads wants a count from 1 to 65535, got 0" },
        .{ "drc t --deck d --threads many", "--threads wants a count from 1 to 65535, got many" },
        .{ "drc t --deck d --rdb r --rdb-format xml", "unknown --rdb-format xml; expected lyrdb or ascii" },
        .{ "drc t --deck d --rdb-format ascii", "--rdb-format names the format of --rdb FILE, which was not given" },
        .{ "drc t --deck d --heatmap-window 5", "--heatmap-window sizes the windows of --heatmap FILE, which was not given" },
        .{ "drc t --deck d --heatmap h --heatmap-window -1", "--heatmap-window wants a positive length in um, got -1" },
        .{ "drc t --deck d --heatmap h --heatmap-window inf", "--heatmap-window wants a positive length in um, got inf" },
        .{ "xor t u --deck d --rdb r", "xor takes no --rdb, --heatmap or --dump-layers" },
        .{ "fill t u --deck d --heatmap h", "fill takes no --rdb, --heatmap or --dump-layers" },
        .{ "lib t --deck d --spec s --output-dir o --rdb r", "lib takes no --rdb, --heatmap or --dump-layers" },
        .{ "drc t.def --deck d --dump-layers x.gds", "--dump-layers adds the derived layers to a GDS layout, not a DEF" },
        .{ "drc t --deck d --hierarchy deep", "unknown --hierarchy deep; expected flat, hierarchical or tiled" },
        .{ "drc t --deck d --tile 5", "--tile sizes the tiles of --hierarchy tiled, which was not given" },
        .{ "drc t --deck d --hierarchy tiled --tile 0", "--tile wants a positive length in um, got 0" },
        .{ "drc t --deck d --checkpoint c --resume c", "--checkpoint and --resume were both given; a run starts a checkpoint directory or resumes one" },
        .{ "all t --deck d --resume c --checkpoint c", "--checkpoint and --resume were both given; a run starts a checkpoint directory or resumes one" },
        .{ "xor t u --deck d --resume c", "xor takes no --resume" },
        .{ "erc t --deck d --hierarchy tiled", "erc runs flat or hierarchical: --hierarchy tiled tiles DRC alone" },
        .{ "pex t --deck d --hierarchy tiled", "pex runs flat or hierarchical: --hierarchy tiled tiles DRC alone" },
        .{ "erc --reference r.sp --deck d --hierarchy flat", "--hierarchy reads a layout's cells, and erc on a netlist alone reads no layout" },
        .{ "xor t u --deck d --hierarchy hierarchical", "xor takes no --hierarchy" },
    };
    for (cases) |c| testing.expectEqualStrings(c[1], try refusal(a, c[0])) catch |err| {
        std.debug.print("command line: {s}\n", .{c[0]});
        return err;
    };
}

test "erc with a reference and no layout checks the netlist alone" {
    // Oracle: construct-from-answer, against the netlist-only row of
    // docs/src/reference/cli.md (report E02): no layout, the reference and
    // the intent read back as given, ERC alone selected.
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const cli = try parseLine(arena.allocator(), "erc --deck d --reference top.spice --intent i.json");
    try testing.expectEqualStrings("", cli.inputs.layout);
    try testing.expectEqualStrings("top.spice", cli.inputs.reference[0]);
    try testing.expectEqualStrings("i.json", cli.inputs.intent.?);
    try testing.expect(cli.command == .check and cli.options.checks.erc and !cli.options.checks.drc and !cli.options.checks.lvs);
}

test "erc reads a current file with its reference" {
    // Oracle: construct-from-answer, against the `--currents` row of
    // docs/src/reference/cli.md (Options; catalog ERC-E14): both paths read
    // back as given.
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const cli = try parseLine(arena.allocator(), "erc top.gds --deck d --reference top.spice --intent i.json --currents hot.emir.json");
    try testing.expectEqualStrings("hot.emir.json", cli.inputs.currents.?);
    try testing.expectEqualStrings("top.spice", cli.inputs.reference[0]);
    try testing.expect(cli.options.checks.erc and !cli.options.checks.lvs);
}

test "erc and all read a power table with its reference and the thermal map's path" {
    // Oracle: construct-from-answer, against the `--power` and
    // `--thermal-map` rows of docs/src/reference/cli.md (Options; catalog
    // ERC-E15): both paths read back as given, `--power` alone lets erc
    // read the reference, and the run is the ERC the command names.
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const cli = try parseLine(arena.allocator(), "erc top.gds --deck d --reference top.spice --power p.txt --thermal-map die.map");
    try testing.expectEqualStrings("p.txt", cli.inputs.power.?);
    try testing.expectEqualStrings("die.map", cli.thermal_map.?);
    try testing.expectEqualStrings("top.spice", cli.inputs.reference[0]);
    try testing.expect(cli.options.checks.erc and !cli.options.checks.lvs);
    const all = try parseLine(arena.allocator(), "all top.gds --deck d --thermal-map die.map");
    try testing.expectEqualStrings("die.map", all.thermal_map.?);
    try testing.expectEqual(null, all.inputs.power);
}

test "erc and all read the esd netlist's path with the intent" {
    // Oracle: construct-from-answer, against the `--esd-netlist` row of
    // docs/src/reference/cli.md (Options; catalog ERC-C15): the path reads
    // back as given, and the run is the ERC the command names.
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const cli = try parseLine(arena.allocator(), "erc top.gds --deck d --intent i.json --esd-netlist esd.sp");
    try testing.expectEqualStrings("esd.sp", cli.esd_netlist.?);
    try testing.expect(cli.options.checks.erc and !cli.options.checks.drc);
    const all = try parseLine(arena.allocator(), "all top.gds --deck d --intent i.json --esd-netlist esd.sp");
    try testing.expectEqualStrings("esd.sp", all.esd_netlist.?);
    try testing.expect((try parseLine(arena.allocator(), "erc top.gds --deck d")).esd_netlist == null);
}

test "erc and all write the supply grid with --format rail" {
    // Oracle: the `rail` row of docs/src/reference/cli.md (P39): ERC
    // builds the supply grid, so a run with ERC takes the format.
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    for ([_][]const u8{ "erc t.gds --deck d --intent i.json --format rail", "all t.gds --deck d --intent i.json --format rail" }) |line| {
        try testing.expectEqual(Format.rail, (try parseLine(arena.allocator(), line)).format);
    }
}

test "an empty value is refused" {
    // Oracle: args.rs: every valued option names a path, a net or a number,
    // so none is empty.
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var message: []const u8 = "";
    try testing.expectError(error.Usage, parse(arena.allocator(), &.{ "drc", "t", "--deck", "" }, &message));
    try testing.expectEqualStrings("--deck was given an empty value", message);
    try testing.expectError(error.Usage, parse(arena.allocator(), &.{ "drc", "", "--deck", "d" }, &message));
    try testing.expectEqualStrings("the layout file was given as an empty path", message);
}

test "erc and all read a dump and a window table with their currents, and the wave table's path" {
    // Oracle: construct-from-answer, against the `--vcd`, `--windows` and
    // `--dynamic-waves` rows of docs/src/reference/cli.md (Options; catalog
    // ERC-E11): every path reads back as given, and asking for the waves
    // asks the run for them.
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const cli = try parseLine(arena.allocator(), "erc top.gds --deck d --reference top.spice --currents c.txt --vcd top.vcd --windows w.txt --dynamic-waves waves.txt");
    try testing.expectEqualStrings("top.vcd", cli.inputs.vcd.?);
    try testing.expectEqualStrings("w.txt", cli.inputs.windows.?);
    try testing.expectEqualStrings("waves.txt", cli.dynamic_waves.?);
    try testing.expect(cli.options.dynamic_waves);
    const plain = try parseLine(arena.allocator(), "all top.gds --deck d");
    try testing.expect(!plain.options.dynamic_waves and plain.inputs.vcd == null and plain.dynamic_waves == null);
}
