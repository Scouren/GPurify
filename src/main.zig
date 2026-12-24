//! gpurify, the command line: argv and the working directory → the report
//! on stdout, errors on stderr, and exit 0 only on a pass. Ported from
//! src/bin/gpurify/main.rs and src/cli/mod.rs (`main_with`, `write_edit`,
//! `render`, `write_checks`, `header`, `reports`, `liberty`, `fail`).
//!
//! `gpurify <drc|erc|lvs|pex|all|lib> <layout> --deck <deck> [options]`,
//! `xor <layout> <other>`, `<fill|enhance> <layout> <output.gds|output.oas>`,
//! `system <system.json> --reference <netlist>`, `compare <reference>
//! <candidate>`, `deck <deck> --format json`, `characterise <deck>` or `lvs
//! --xref <file.lvsdb>` (cli/args.zig, cli/compare.zig, cli/deck.zig,
//! cli/characterise.zig, cli/xref.zig), or `serve --deck <deck>`, a
//! resident process answering JSON requests on stdin (cli/serve/). `--deck` names a deck file
//! or a shipped deck (`sky130`, `gf180mcu`, `ihp_sg13g2`, `asap7`, or `generic_finfet`, asap7's old name).
//! Every refusal is decided before the report's first byte, so a refused
//! run leaves stdout empty. The text and JSON reports are then written to
//! stdout through its 64 KiB buffer as they are rendered, never held whole
//! (S15); a netlist, whose writers can refuse midway, is rendered whole
//! first. A write that fails midway leaves a prefix and exits 1.
//!
//! Contents:
//! - `pub fn main(init: std.process.Init) u8`

const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const gpurify = @import("gpurify");
const float = gpurify.float;
const args = @import("cli/args.zig");
const compare = @import("cli/compare.zig");
const deck_cli = @import("cli/deck.zig");
const characterise_cli = @import("cli/characterise.zig");
const errors = @import("cli/errors.zig");
const replaceFile = @import("cli/files.zig").replace;
const help = @import("cli/help.zig");
const loops = @import("cli/loops.zig");
const markers = @import("cli/markers.zig");
const debug_cli = @import("cli/debug.zig");
const lvs_report = @import("cli/lvs_report.zig");
const xref_cli = @import("cli/xref.zig");
const edit_cli = @import("cli/edit.zig");
const options = @import("cli/options.zig");
const parasitics = @import("cli/parasitics.zig");
const select = @import("cli/select.zig");
const incremental = @import("cli/incremental.zig");
const serve = @import("cli/serve/session.zig");

/// Written into every report header and printed by `--version`: the
/// package version build.zig.zon states (Rust's `CARGO_PKG_VERSION`, which
/// the goldens carry), embedded by the build.
const tool_version = @import("build_info").version;

/// What the CLI runs against: everything a run reads besides argv.
const Env = struct { gpa: Allocator, io: std.Io, dir: std.Io.Dir, environ: *const std.process.Environ.Map };

/// One run's results, from `gpurify.run` or `gpurify.xor.run` (no `extracted`).
const Ran = struct { loaded: *const gpurify.Loaded, extracted: ?*const gpurify.Extracted, outputs: *const gpurify.Outputs, summary: gpurify.Summary };

/// `Reported`: the error is already on stderr.
const Failure = error{ Reported, OutOfMemory, WriteFailed };

pub fn main(init: std.process.Init) u8 {
    const arena = init.arena.allocator();
    const raw = init.minimal.args.toSlice(arena) catch return 1;
    const argv = arena.alloc([]const u8, raw.len -| 1) catch return 1;
    for (argv, 1..) |*a, k| a.* = raw[k];
    var out_buf: [64 * 1024]u8 = undefined;
    var err_buf: [4096]u8 = undefined;
    var out = std.Io.File.stdout().writer(init.io, &out_buf);
    var err = std.Io.File.stderr().writer(init.io, &err_buf);
    const env: Env = .{ .gpa = init.gpa, .io = init.io, .dir = std.Io.Dir.cwd(), .environ = init.environ_map };
    const code = finish(cli(env, argv, &out.interface, &err.interface), &out.interface, &err.interface);
    err.interface.flush() catch {};
    return code;
}

// ---- private ----

/// Parses `argv`, runs, prints, and returns the exit code.
fn cli(env: Env, argv: []const []const u8, out: *Writer, err: *Writer) u8 {
    var arena_state: std.heap.ArenaAllocator = .init(env.gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    return dispatch(env, arena, argv, out, err) catch |e| switch (e) {
        error.Reported => 1,
        error.OutOfMemory => fail(err, "out of memory", .{}),
        // A text held in memory fails the same way as standard output
        // does; only the second is still failing, and `finish` says so.
        error.WriteFailed => if (out.flush()) |_| fail(err, "out of memory", .{}) else |_| 1,
    };
}

fn dispatch(env: Env, arena: Allocator, argv: []const []const u8, out: *Writer, err: *Writer) Failure!u8 {
    // `--help`, `-h` or `--version`: the answer on stdout, and nothing run.
    if (help.requestOf(argv)) |request| {
        try help.write(out, request, tool_version);
        return 0;
    }
    // Two netlists and no layout or deck: its own command line.
    if (argv.len > 0 and std.mem.eql(u8, argv[0], "compare")) {
        var why: []const u8 = "";
        var text: Writer.Allocating = .init(arena);
        const passed = compare.run(arena, env.io, env.dir, argv[1..], &text.writer, &why) catch |e| switch (e) {
            error.Refused => return fail(err, "{s}", .{why}),
            error.OutOfMemory, error.WriteFailed => |x| return x,
        };
        try out.writeAll(text.written());
        return @intFromBool(!passed);
    }
    // A cross-reference database and nothing else: the query.
    if (argv.len > 0 and std.mem.eql(u8, argv[0], "lvs") and xref_cli.asked(argv[1..])) return xref_cli.run(arena, env.io, env.dir, argv[1..], out, err);
    // One deck and no layout: the deck dump.
    if (argv.len > 0 and std.mem.eql(u8, argv[0], "deck")) return deck_cli.run(arena, env.io, env.dir, argv[1..], out, err);
    // A deck held resident, and one request a line on standard input.
    if (argv.len > 0 and std.mem.eql(u8, argv[0], "serve")) {
        const buffer = try env.gpa.alloc(u8, serve.max_line);
        defer env.gpa.free(buffer);
        var in = std.Io.File.stdin().reader(env.io, buffer);
        return serve.run(env.gpa, env.io, env.dir, argv[1..], &in.interface, out, err, tool_version);
    }
    // One deck and no layout: its pattern capacitance tables.
    if (argv.len > 0 and std.mem.eql(u8, argv[0], "characterise")) return characterise_cli.run(arena, env.io, env.dir, argv[1..], cpuThreads(), out, err);
    var message: []const u8 = "";
    var parsed = args.parse(arena, argv, &message) catch |e| switch (e) {
        error.Usage => return fail(err, "{s}", .{message}),
        error.OutOfMemory => return error.OutOfMemory,
    };
    const backend = try backendOf(parsed.backend, err);
    const threads = parsed.threads orelse cpuThreads();
    parsed.options.device = .{ .backend = backend, .min_work = minWork(env.gpa, env.io, parsed.backend, backend, threads), .threads = threads };
    switch (parsed.command) {
        .lib => |lib| return liberty(env, arena, parsed.inputs, lib, out, err),
        .system => |path| return system(env, arena, &parsed, path, out, err),
        // An edit writes its layout, then reports DRC on what it wrote.
        .edit => |edit| {
            try edit_cli.write(env.gpa, env.io, env.dir, arena, parsed.inputs, edit.edit, edit.output, .{ .threads = parsed.options.device.threads, .eco = edit.eco }, err);
            parsed.inputs.layout = edit.output;
        },
        .check, .xor => {},
    }
    const summary = render(env, arena, &parsed, out, err) catch |e| switch (e) {
        error.Reported => return e,
        // Every stage before the report says for itself that it ran out.
        error.OutOfMemory => {
            try errors.writeMemory(err, .report);
            return error.Reported;
        },
        error.WriteFailed => {
            if (out.flush()) |_| try errors.writeMemory(err, .report) else |_| {} // `finish` says so
            return error.Reported;
        },
    };
    return @intFromBool(!summary.passed());
}

/// `auto`: the first GPU backend that runs here, else the CPU. A named GPU
/// backend that does not run here is refused rather than quietly dropped.
fn backendOf(choice: args.Backend, err: *Writer) Failure!gpurify.Device.Backend {
    const named: gpurify.Device.Backend = switch (choice) {
        .auto => return for ([_]gpurify.Device.Backend{ .cuda, .hip }) |b| (if (gpurify.Device.available(b)) break b) else .cpu,
        .cpu => .cpu,
        .cuda => .cuda,
        .hip => .hip,
    };
    if (!gpurify.Device.available(named)) {
        _ = fail(err, "--backend {t}: this build carries no {t} kernels, or no {t} driver or device loads here", .{ named, named, named });
        return error.Reported;
    }
    return named;
}

/// A named GPU backend runs every kernel call there (it was asked for);
/// `auto` on a GPU sends a call there only from its class's crossover,
/// measured here and now (gpurify/calibrate.zig), and keeps everything on
/// the CPU when the calibration itself fails. Where a call runs never
/// changes its result.
fn minWork(gpa: Allocator, io: std.Io, choice: args.Backend, backend: gpurify.Device.Backend, threads: u16) gpurify.Device.MinWork {
    return switch (choice) {
        .cpu, .cuda, .hip => .always,
        .auto => if (backend == .cpu) .always else blk: {
            const fits = gpurify.calibrate.measure(gpa, io, backend, threads) catch break :blk .never;
            break :blk gpurify.calibrate.minWork(fits);
        },
    };
}

fn cpuThreads() u16 {
    return @intCast(@min(std.Thread.getCpuCount() catch 1, std.math.maxInt(u16)));
}

/// `system`: several dies and their netlist, checked as one assembly. A
/// system has no one deck or layout, so the header names the system file
/// for both; the text report is its violations and summary (src/cli/mod.rs).
fn system(env: Env, arena: Allocator, cli_: *const args.Cli, path: []const u8, out: *Writer, err: *Writer) Failure!u8 {
    var diag: gpurify.system.Diagnostic = .{};
    // SPEF and DSPF carry the assembly's network (PEX-015).
    var assembly: gpurify.system.pex.Assembly = .{};
    const pex_request: ?gpurify.system.Pex = if (cli_.format == .spef or cli_.format == .dspf) .{ .device = cli_.options.device, .out = &assembly } else null;
    const ran = gpurify.system.run(env.gpa, arena, env.io, env.dir, path, cli_.inputs.reference[0], pex_request, &diag) catch |e| {
        try errors.writeSystem(err, e, &diag);
        return error.Reported;
    };
    const o = &ran.outputs;
    // No one deck: every system row is on `report.no_layer`.
    const no_layers: gpurify.@"export".LayerTable = .{};
    switch (cli_.format) {
        .json => {
            const header: gpurify.@"export".Header = .{ .tool_version = tool_version, .deck_path = path, .layout_path = path };
            gpurify.@"export".json.writeReport(out, &header, &ran.strings, &no_layers, ran.grid, &o.violations, &o.waived, o.runs.items, o.run_domain.items, o.refusals.items, ran.summary) catch |e| switch (e) {
                error.Unrepresentable => return fail(err, "json: a value the report cannot represent", .{}),
                error.WriteFailed => return error.WriteFailed,
            };
        },
        .spef, .dspf => {
            const ex = gpurify.@"export";
            const header: ex.Header = .{ .tool_version = tool_version, .deck_path = path, .layout_path = path, .notes = assembly.notes.items };
            // Held whole: a refusal writes nothing to standard output.
            var held: Writer.Allocating = .init(arena);
            var wd: ex.Diagnostic = .{};
            const written = if (cli_.format == .spef)
                ex.spef.writeSpef(&held.writer, arena, &assembly.network, .{ .ports = &assembly.ports, .strings = &ran.strings, .pin_node = assembly.pin_node }, &header, &wd)
            else
                ex.dspf.writeDspf(&held.writer, arena, &assembly.network, &assembly.ports, &ran.strings, assembly.pin_node, &header, &wd);
            written catch |e| switch (e) {
                error.OutOfMemory, error.WriteFailed => |x| return x,
                else => return fail(err, "{t}: {t}: {s} net {d}", .{ cli_.format, e, wd.what, wd.net }),
            };
            try out.writeAll(held.written());
        },
        .text, .spice, .gpdb, .rail => {
            try gpurify.@"export".text.writeRuns(out, &ran.strings, o.runs.items, o.refusals.items, o.spared.items);
            try gpurify.@"export".text.writeViolations(out, &ran.strings, &no_layers, ran.grid, &o.violations, &o.waived);
            try gpurify.@"export".text.writeSummary(out, ran.summary);
        },
    }
    return @intFromBool(!ran.summary.passed());
}

/// One whole run, written in the requested format to `out`: what can
/// refuse (the deck's report lines, the JSON values, a netlist writer, the
/// marker files) first, then the report as it is rendered.
fn render(env: Env, arena: Allocator, cli_: *const args.Cli, out: *Writer, err: *Writer) Failure!gpurify.Summary {
    const decks = &gpurify.pdks.decks;
    const inputs = cli_.inputs;
    var run: gpurify.Run = undefined;
    var xor: gpurify.xor.Xor = undefined;
    // `--whatif`: the report is the edited run's, these rows beside it.
    var whatif_rows: []const gpurify.whatif.Row = &.{};
    const ran: Ran = switch (cli_.command) {
        .xor => |other| blk: {
            var diag: gpurify.xor.Diagnostic = .{};
            xor = gpurify.xor.run(env.gpa, arena, env.io, env.dir, inputs, other, decks, &diag) catch |e| {
                if (e == error.GridMismatch) {
                    _ = fail(err, "the two layouts' UNITS differ: {d} and {d} database units per um", .{ diag.grids[0], diag.grids[1] });
                } else try errors.writeLoad(err, e, &diag.load);
                return error.Reported;
            };
            break :blk .{ .loaded = &xor.loaded, .extracted = null, .outputs = &xor.outputs, .summary = xor.summary };
        },
        .check, .edit => blk: {
            run = try selectedRun(env, arena, cli_, err);
            if (try debug_cli.whatIf(env.gpa, env.io, env.dir, arena, cli_, &run, err)) |edited| {
                whatif_rows = edited.rows;
                run = edited.run;
            }
            break :blk .{ .loaded = &run.loaded, .extracted = &run.extracted, .outputs = &run.outputs, .summary = run.summary };
        },
        .lib, .system => unreachable, // dispatched before a run
    };
    const header: gpurify.@"export".Header = .{ .tool_version = tool_version, .deck_path = inputs.deck, .layout_path = inputs.layout };
    const strings = &ran.loaded.strings;
    const o = ran.outputs;
    // What can refuse, before the first byte: the deck's report lines (a
    // few per cluster or pair, held), the JSON values, a netlist (written to
    // nowhere first).
    var held: Writer.Allocating = .init(arena);
    const text = &held.writer;
    var netlist: parasitics.Text = undefined;
    switch (cli_.format) {
        .text => {
            var why: []const u8 = "";
            reports(arena, env.gpa, cli_.options.checks.pex, ran, text, &why) catch |e| switch (e) {
                error.Refused => {
                    _ = fail(err, "{s}", .{why});
                    return error.Reported;
                },
                error.OutOfMemory, error.WriteFailed => |x| return x,
            };
        },
        .json => if (!gpurify.@"export".json.representable(&o.violations, &o.waived)) {
            _ = fail(err, "json: a value the report cannot represent", .{});
            return error.Reported;
        },
        .spef, .dspf, .spice, .gpdb => {
            const request: parasitics.Request = .{ .io = env.io, .dir = env.dir, .format = cli_.format, .output = cli_.output, .triplet = cli_.triplet, .inputs = inputs, .tool_version = tool_version };
            try parasitics.prepareInto(env.gpa, arena, request, .{ .loaded = ran.loaded, .extracted = ran.extracted.?, .outputs = ran.outputs }, &netlist, err);
        },
        .rail => {
            var why: []const u8 = "";
            gpurify.rail_grid.writeRail(arena, ran.loaded, ran.extracted.?, text, &why) catch |e| switch (e) {
                error.Refused => {
                    _ = fail(err, "--format rail: {s}", .{why});
                    return error.Reported;
                },
                error.OutOfMemory, error.WriteFailed => |x| return x,
            };
        },
    }
    if (cli_.command == .check) try markers.writeMarkers(env.io, env.dir, arena, cli_, ran.loaded, ran.outputs, err);
    if (cli_.command == .check) try lvs_report.writeLvsReport(env.io, env.dir, arena, cli_, ran.loaded, ran.extracted, ran.outputs, err);
    if (cli_.command == .check) try markers.writeEsdNetlist(env.io, env.dir, arena, cli_, ran.loaded, ran.extracted, &header, err);
    if (cli_.command == .check) try markers.writeThermalMap(env.io, env.dir, arena, cli_, ran.outputs, err);
    if (cli_.command == .check) try markers.writeNoiseMap(env.io, env.dir, cli_, ran.outputs, err);
    if (cli_.command == .check) try markers.writeDynamicWaves(env.io, env.dir, arena, cli_, ran.loaded, ran.outputs, err);
    try debug_cli.writeWaivers(env.io, env.dir, arena, cli_, ran.loaded, ran.extracted, ran.outputs, err);
    // The loop lines join the held report lines; its files refuse here,
    // still before the first byte.
    try loops.writeLoops(env.io, env.dir, arena, cli_.loop_files, if (cli_.format == .text) text else null, ran.loaded, ran.outputs, err);
    switch (cli_.format) {
        .text => {
            try writeText(out, ran);
            try out.writeAll(held.written());
            try gpurify.whatif.writeText(out, strings, whatif_rows);
        },
        .json => gpurify.@"export".json.writeReportExtra(out, &header, strings, &ran.loaded.deck.deck.layers, ran.loaded.grid, &o.violations, &o.waived, o.runs.items, o.run_domain.items, o.refusals.items, ran.summary, .{ .spared = o.spared.items, .thermal = &o.thermal, .dynamic = &o.dynamic, .debug = &o.debug, .stale_waivers = o.stale_waivers.items, .whatif = whatif_rows, .pex_notes = o.left_out, .lvs_notes = o.lvs_notes }) catch |e| switch (e) {
            // Checked above, before the marker files.
            error.Unrepresentable => unreachable,
            error.WriteFailed => return error.WriteFailed,
        },
        .spef, .dspf, .spice, .gpdb => try netlist.writeTo(env.gpa, out, err),
        .rail => try out.writeAll(held.written()),
    }
    return ran.summary;
}

/// `gpurify.run` with the command line's selection (cli/select.zig) between
/// its steps: the rules not selected and the `--area` window are refused or
/// resolved after the load and before any check, and the findings outside
/// the window are withdrawn after every check, before the report. Under
/// `--incremental` the state is read before the load and written after the
/// checks (cli/incremental.zig).
fn selectedRun(env: Env, arena: Allocator, cli_: *const args.Cli, err: *Writer) Failure!gpurify.Run {
    var diag: gpurify.RunDiagnostic = .{ .at = .load };
    var out: gpurify.Run = undefined;
    // `--incremental` with `--checkpoint` or `--resume`: refused first.
    if (cli_.checkpoint) |ck| if (cli_.incremental != null) {
        var refusal: gpurify.checkpoint.Refusal = undefined;
        gpurify.checkpoint.refuseIncremental(arena, ck.dir, &refusal) catch |e| return selectRefusal(e, refusal.text, err);
    };
    // `--incremental`: the previous state, refused before anything runs
    // when it is another deck's or another option set's.
    const opened = if (cli_.incremental != null) try incremental.open(arena, env.io, env.dir, cli_, tool_version, err) else null;
    var run_options = cli_.options;
    if (opened) |o| run_options.incremental = o.session;
    // Load may leave out the flat store when nothing in the run reads it.
    var inputs = cli_.inputs;
    inputs.request = gpurify.requestOf(run_options);
    if (cli_.checkpoint == null) inputs.groups = gpurify.groupsOf(run_options);
    if (inputs.request.?.select) |*sel| {
        sel.rules = cli_.selection.rules;
        sel.skip_rules = cli_.selection.skip_rules;
    }
    out.loaded = gpurify.load(env.gpa, arena, env.io, env.dir, inputs, &gpurify.pdks.decks, &diag.load) catch |e| {
        try errors.writeRun(err, e, &diag);
        return error.Reported;
    };
    // A layout that defines a cell name twice says which names, and how
    // the deck has them read.
    if (out.loaded.duplicate_cells.len != 0) {
        try err.print("note: layout: cells defined more than once, read by `layout duplicate_cells {t}`:", .{out.loaded.deck.deck.layout.duplicate_cells});
        for (out.loaded.duplicate_cells) |name| try err.print(" {s}", .{out.loaded.strings.resolve(name)});
        try err.writeAll("\n");
    }
    // A layout that places cells magnified says which: each is read at
    // the whole scaling its placements state (catalog DRC-124).
    if (out.loaded.magnified.len != 0) {
        try err.writeAll("note: layout: cells placed magnified, read at the scaling each placement states:");
        for (out.loaded.magnified) |name| try err.print(" {s}", .{out.loaded.strings.resolve(name)});
        try err.writeAll("\n");
    }
    // A hierarchical run that had to build the flat layout says why.
    if (out.loaded.flat_need) |need| if (need.why != .flat_mode) {
        try err.writeAll("note: hierarchy: the flat layout is built: ");
        try need.write(err, &out.loaded.deck.drc, &out.loaded.strings);
        if (out.loaded.erc_cells_because) |because| try err.print(": {s}", .{because});
        try err.writeAll("\n");
    };
    var why: []const u8 = "";
    const area = cli_.selection.area_um;
    const window = if (area) |a| select.windowOf(arena, out.loaded.grid, a, &why) catch |e| return selectRefusal(e, why, err) else null;
    // The simulated ERC rows run ngspice from PATH in the working directory.
    run_options.simulator = .{ .io = env.io, .dir = env.dir, .models = cli_.sim_models };
    run_options.deselected = select.deselectedOf(arena, &out.loaded, run_options.checks, cli_.selection, &why) catch |e| return selectRefusal(e, why, err);
    select.checkRecipe(arena, &out.loaded, run_options.recipe, cli_.selection.rules, &why) catch |e| return selectRefusal(e, why, err);
    // Without a flat store there is nothing to extract, and nothing reads it.
    diag.at = .nets;
    out.extracted = if (out.loaded.hierarchy != null) .{} else gpurify.extract(env.gpa, arena, &out.loaded, &diag.extract) catch |e| {
        try errors.writeRun(err, e, &diag);
        return error.Reported;
    };
    gpurify.deriveByNet(arena, &out.loaded, &out.extracted) catch |e| {
        try errors.writeRun(err, e, &diag);
        return error.Reported;
    };
    // `--checkpoint` or `--resume`: refused before any check runs, its
    // notes on stderr whether the checks finish or fail.
    var session: ?gpurify.checkpoint.Session = null;
    defer if (session) |*s| s.close();
    if (cli_.checkpoint) |ck| {
        var refusal: gpurify.checkpoint.Refusal = undefined;
        session = gpurify.checkpoint.begin(arena, env.io, env.dir, ck.dir, ck.mode, tool_version, inputs, &gpurify.pdks.decks, &out.loaded, &run_options, &refusal) catch |e| switch (e) {
            error.Refused => return selectRefusal(error.Refused, refusal.text, err),
            error.OutOfMemory => return error.OutOfMemory,
        };
        run_options.checkpoint = &session.?;
    }
    out.outputs = .{};
    run_options.stage = &diag.at;
    out.summary = gpurify.runChecks(env.gpa, arena, &out.loaded, &out.extracted, run_options, &out.outputs) catch |e| {
        if (session) |*s| try s.writeNotes(err);
        try errors.writeRun(err, e, &diag);
        return error.Reported;
    };
    if (session) |*s| try s.writeNotes(err);
    // A hierarchical ERC or PEX run that had to run flat says why.
    for ([_]?[]const u8{ out.outputs.erc_flat_because, out.outputs.pex_flat_because }, [_][]const u8{ "erc", "pex" }) |said, stage| if (said) |because| try err.print("note: hierarchy: {s} runs flat: {s}\n", .{ stage, because });
    // The other formats list no findings: a label on no shape is said here.
    if (cli_.format != .text and cli_.format != .json) for (out.loaded.provenance.unplaced.items) |l|
        try err.print("note: layout: the label {s} {s} lies on no shape, so it names no net\n", .{ out.loaded.strings.resolve(l.name), try gpurify.unplaced.whereOf(arena, &out.loaded, l) });
    // A --tile too small for the layout ran at a larger edge: say which.
    if (out.outputs.tile_raised) |r| {
        const per_um: f64 = @floatFromInt(out.loaded.grid.dbu_per_um);
        try err.print("note: tile: --tile {d} um raised to {d} um, the least edge that keeps the layout within {d} tiles per axis\n", .{ @as(f64, @floatFromInt(r[0])) / per_um, @as(f64, @floatFromInt(r[1])) / per_um, gpurify.tile.tiles.max_axis_tiles });
    }
    if (opened) |o| try incremental.save(arena, env.io, env.dir, &o, tool_version, err);
    const w = window orelse return out;
    const outside = try select.keepWindow(arena, &out.outputs, w);
    const s = out.summary;
    out.summary = try gpurify.summarize(arena, &out.outputs, .{ s.drc, s.erc, s.lvs, s.pex });
    out.summary.area_um = area;
    out.summary.violations_outside_area = outside;
    return out;
}

fn selectRefusal(e: select.Error, why: []const u8, err: *Writer) Failure {
    if (e == error.OutOfMemory) return error.OutOfMemory;
    _ = fail(err, "{s}", .{why});
    return error.Reported;
}

/// The text report: rule records, violations, the thermal map's wire
/// table, the dynamic IR drop tables, LVS merges and verdict, summary.
fn writeText(w: *Writer, ran: Ran) Writer.Error!void {
    const text = gpurify.@"export".text;
    const o = ran.outputs;
    const strings = &ran.loaded.strings;
    try text.writeRuns(w, strings, o.runs.items, o.refusals.items, o.spared.items);
    try text.writeViolations(w, strings, &ran.loaded.deck.deck.layers, ran.loaded.grid, &o.violations, &o.waived);
    try gpurify.@"export".thermal.writeText(w, strings, &ran.loaded.deck.deck.layers, &o.thermal);
    try gpurify.@"export".dynamic.writeText(w, strings, &o.dynamic);
    try gpurify.@"export".debug.writeText(w, strings, &ran.loaded.deck.deck.layers, ran.loaded.grid, &o.debug);
    try gpurify.@"export".stale.writeText(w, o.stale_waivers.items);
    try gpurify.@"export".notes.writeText(w, "pex", o.left_out);
    const none: @typeInfo(@TypeOf(o.lvs)).optional.child = .{};
    const traced = if (o.lvs) |*t| t else &none;
    const placements = if (ran.loaded.reference) |*r| r.placements.items else &.{};
    try text.writeMerges(w, strings, placements, o.lvs_unpaired.items, &traced.layout_merges, &traced.reference_merges);
    try text.writeVerdict(w, strings, if (o.lvs) |t| t.verdict else null, traced.found.items, o.lost, o.lvs_mode == .early);
    try gpurify.@"export".notes.writeText(w, "lvs", o.lvs_notes);
    try text.writeSummary(w, ran.summary);
}

/// The deck's `report` lines: `cluster`, one line per cluster, after any
/// check (FLOW-010), and, when PEX ran, `p2p` and `coupling`, one line per
/// pair (PEX-016). `why` says why on `Refused`.
fn reports(arena: Allocator, gpa: Allocator, pex: bool, ran: Ran, w: *Writer, why: *[]const u8) (error{Refused} || Allocator.Error || Writer.Error)!void {
    const loaded = ran.loaded;
    const wanted = &loaded.deck.deck.reports;
    const per_um: f64 = @floatFromInt(loaded.grid.dbu_per_um);
    if (wanted.cluster) |reach| {
        var clusters: gpurify.triage.Clusters = .{};
        defer clusters.deinit(gpa);
        try gpurify.triage.clusterInto(gpa, &ran.outputs.violations, reach, &clusters);
        for (0..clusters.len()) |k| {
            const lo = clusters.lo.items[k];
            const hi = clusters.hi.items[k];
            try w.print("cluster {s} {d} violations within ({d}, {d})-({d}, {d}) um\n", .{ loaded.strings.resolve(clusters.rule.items[k]), clusters.rowsOf(@intCast(k)).len, um(lo.x, per_um), um(lo.y, per_um), um(hi.x, per_um), um(hi.y, per_um) });
        }
    }
    // A deck serves every check; its PEX reports print when PEX ran.
    const extracted = ran.extracted orelse return;
    if (!pex) return;
    for (wanted.p2p.items) |p| {
        var pairs: std.ArrayList(gpurify.p2p.Pair) = .empty;
        try gpurify.p2p.resistanceInto(arena, arena, loaded, extracted, p.net, p.points, &pairs, why);
        for (pairs.items) |pair| {
            // Rust's `{}` for the points and `{:.6}` for the ohms, exactly.
            try w.print("p2p {s} ", .{p.net});
            try point(w, p.points[pair.i], per_um);
            try w.writeAll(" um to ");
            try point(w, p.points[pair.j], per_um);
            try w.writeAll(" um: ");
            try float.fixed6(w, pair.ohms);
            try w.writeAll(" ohm\n");
        }
        if (!p.transfer) continue;
        var transfer: std.ArrayList(gpurify.p2p.Pair) = .empty;
        try gpurify.p2p.transferInto(arena, pairs.items, @intCast(p.points.len), &transfer);
        for (transfer.items) |z| {
            try w.print("p2p {s} transfer ", .{p.net});
            try point(w, p.points[z.i], per_um);
            try w.writeAll(" um to ");
            try point(w, p.points[z.j], per_um);
            try w.writeAll(" um from ");
            try point(w, p.points[0], per_um);
            try w.writeAll(" um: ");
            try float.fixed6(w, z.ohms);
            try w.writeAll(" ohm\n");
        }
    }
    for (wanted.coupling.items) |c| {
        const network = if (ran.outputs.parasitics) |*n| n else {
            why.* = "report coupling needs a parasitic network, and PEX made none";
            return error.Refused;
        };
        const ff = try gpurify.p2p.coupling(arena, loaded, extracted, network, c.a, c.b, why);
        try w.print("coupling {s} {s}: ", .{ c.a, c.b });
        try float.fixed6(w, ff);
        try w.writeAll(" fF\n");
    }
}

/// `(x, y)` in µm, Rust's `{}` for each.
fn point(w: *Writer, at: [2]i64, per_um: f64) Writer.Error!void {
    try w.writeAll("(");
    try float.display(w, um(at[0], per_um));
    try w.writeAll(", ");
    try float.display(w, um(at[1], per_um));
    try w.writeAll(")");
}

fn um(d: i64, per_um: f64) f64 {
    return @as(f64, @floatFromInt(d)) / per_um;
}

/// `lib`: load and extract once, then generate every accuracy the spec asks
/// for; `"accuracy": "all"` writes each level under its own subdirectory.
fn liberty(env: Env, arena: Allocator, inputs: gpurify.Inputs, lib: args.Lib, out: *Writer, err: *Writer) Failure!u8 {
    const L = gpurify.liberty;
    const spec_text = env.dir.readFileAlloc(env.io, lib.spec, arena, .unlimited) catch |e| return fail(err, "{s}: {t}", .{ lib.spec, e });
    var sdiag: L.Diagnostic = .{};
    const spec = L.spec.parse(arena, spec_text, &sdiag) catch |e| return fail(err, "{s}: {t}: {s}", .{ lib.spec, e, sdiag.message });
    const lef: ?[]const u8 = if (lib.lef) |path| env.dir.readFileAlloc(env.io, path, arena, .unlimited) catch |e| return fail(err, "{s}: {t}", .{ path, e }) else null;
    var ldiag: gpurify.LoadDiagnostic = .{};
    var loaded = gpurify.load(env.gpa, arena, env.io, env.dir, inputs, &gpurify.pdks.decks, &ldiag) catch |e| {
        try errors.writeLoad(err, e, &ldiag);
        return 1;
    };
    var ediag: gpurify.ExtractDiagnostic = .none;
    const extracted = gpurify.extract(env.gpa, arena, &loaded, &ediag) catch |e| {
        try errors.writeExtract(err, e, &ediag);
        return 1;
    };
    // ngspice's own OpenMP threads would oversubscribe the worker pool.
    var environ = try env.environ.clone(arena);
    try environ.put("OMP_NUM_THREADS", "1");
    const levels = spec.accuracy.levels;
    for (levels) |accuracy| {
        const name = accuracy.name();
        const dir = if (levels.len > 1) try std.fs.path.join(arena, &.{ lib.output_dir, name }) else lib.output_dir;
        // Simulator decks and logs; kept only when a simulation fails, to debug it.
        // ponytail: under the output directory, where Rust used the temp dir.
        const work = try std.fs.path.join(arena, &.{ dir, ".gpurify-work" });
        const request: L.Request = .{ .spec = &spec, .accuracy = accuracy, .lef = lef, .work = work, .tool_version = tool_version, .env = .{ .gpa = env.gpa, .io = env.io, .dir = env.dir, .environ = &environ } };
        const started = std.Io.Timestamp.now(env.io, .awake);
        var gdiag: L.Diagnostic = .{};
        const generated = L.generate(arena, &loaded, &extracted, request, &gdiag) catch |e| {
            _ = fail(err, "{s} accuracy: {t}: {s}", .{ name, e, gdiag.message });
            if (env.dir.access(env.io, work, .{})) |_| try err.print("simulator decks and logs are kept in {s}\n", .{work}) else |_| {}
            return 1;
        };
        for (generated.files) |file| {
            const path = try std.fs.path.join(arena, &.{ dir, file.path });
            if (std.fs.path.dirname(path)) |parent| env.dir.createDirPath(env.io, parent) catch |e| return fail(err, "{s}: {t}", .{ parent, e });
            replaceFile(env.io, env.dir, path, file.text) catch |e| return fail(err, "{s}: {t}", .{ path, e });
            try out.print("{s}: wrote {s}\n", .{ name, path });
        }
        for (generated.notes) |note| try out.print("{s}: note: {s}\n", .{ name, note });
        const ns = started.untilNow(env.io, .awake).nanoseconds;
        try out.print("{s}: done in {d:.1} s\n", .{ name, @as(f64, @floatFromInt(ns)) / 1e9 });
        env.dir.deleteTree(env.io, work) catch {};
    }
    return 0;
}

/// The exit code of a run that ended with `code`, once what `out` still
/// holds is written: a report cut short is no pass, however the checks
/// ended.
fn finish(code: u8, out: *Writer, err: *Writer) u8 {
    out.flush() catch return fail(err, "standard output cannot be written: the report is not whole", .{});
    return code;
}

/// `error: ` and the message on stderr; the exit code of a failure.
fn fail(err: *Writer, comptime fmt: []const u8, a: anytype) u8 {
    err.print("error: " ++ fmt ++ "\n", a) catch {};
    return 1;
}

// ---- tests ----

/// A GDSII library on a 1 nm grid holding, in cell `top`, one rectangle
/// per entry: GDS layer, datatype, and `w` × `h` nm at the origin (sky130's
/// met1 is `gds(68, 20)`). For the CLI's test files too.
pub fn rectsGds(arena: Allocator, rects: []const struct { u16, u16, i32, i32 }) ![]const u8 {
    var b: std.ArrayList(u8) = .empty;
    const Rec = struct {
        fn put(list: *std.ArrayList(u8), a: Allocator, kind: u16, data: []const u8) !void {
            var head: [4]u8 = undefined;
            std.mem.writeInt(u16, head[0..2], @intCast(4 + data.len), .big);
            std.mem.writeInt(u16, head[2..4], kind, .big);
            try list.appendSlice(a, &head);
            try list.appendSlice(a, data);
        }
    };
    const dates: [24]u8 = @splat(0);
    // UNITS: 1e-3 user units and 1e-9 m per database unit, GDSII reals.
    const units = [_]u8{ 0x3e, 0x41, 0x89, 0x37, 0x4b, 0xc6, 0xa7, 0xf0, 0x39, 0x44, 0xb8, 0x2f, 0xa0, 0x9b, 0x5a, 0x54 };
    try Rec.put(&b, arena, 0x0002, &.{ 0x02, 0x58 });
    try Rec.put(&b, arena, 0x0102, &dates);
    try Rec.put(&b, arena, 0x0206, "lib\x00");
    try Rec.put(&b, arena, 0x0305, &units);
    try Rec.put(&b, arena, 0x0502, &dates);
    try Rec.put(&b, arena, 0x0606, "top\x00");
    for (rects) |r| {
        const layer, const datatype, const w, const h = r;
        var xy: [40]u8 = undefined;
        for ([_]i32{ 0, 0, w, 0, w, h, 0, h, 0, 0 }, 0..) |v, k| std.mem.writeInt(i32, xy[4 * k ..][0..4], v, .big);
        try Rec.put(&b, arena, 0x0800, "");
        try Rec.put(&b, arena, 0x0D02, std.mem.asBytes(&std.mem.nativeToBig(u16, layer)));
        try Rec.put(&b, arena, 0x0E02, std.mem.asBytes(&std.mem.nativeToBig(u16, datatype)));
        try Rec.put(&b, arena, 0x1003, &xy);
        try Rec.put(&b, arena, 0x1100, "");
    }
    try Rec.put(&b, arena, 0x0700, "");
    try Rec.put(&b, arena, 0x0400, "");
    return b.items;
}

/// Runs `argv` through `cli` in `dir`; the exit code, stdout and stderr.
/// For the CLI's test files too.
pub fn runIn(arena: Allocator, dir: std.Io.Dir, argv: []const []const u8) !struct { u8, []const u8, []const u8 } {
    const ran = try runWith(std.testing.allocator, arena, dir, argv);
    return .{ ran[0], ran[1], ran[2] };
}

/// `runIn` with the run's memory from `gpa`, its texts in `arena`.
pub fn runWith(gpa: Allocator, arena: Allocator, dir: std.Io.Dir, argv: []const []const u8) !struct { u8, []const u8, []const u8 } {
    var out: Writer.Allocating = .init(arena);
    var err: Writer.Allocating = .init(arena);
    const code = runInto(gpa, arena, dir, argv, &out.writer, &err.writer);
    return .{ code, out.written(), err.written() };
}

/// `runIn` under the environment `environ`.
pub fn runUnder(arena: Allocator, dir: std.Io.Dir, environ: *const std.process.Environ.Map, argv: []const []const u8) !struct { u8, []const u8, []const u8 } {
    var out: Writer.Allocating = .init(arena);
    var err: Writer.Allocating = .init(arena);
    const code = cli(.{ .gpa = std.testing.allocator, .io = std.testing.io, .dir = dir, .environ = environ }, argv, &out.writer, &err.writer);
    return .{ code, out.written(), err.written() };
}

/// `argv` run as `main` runs it, over any two writers.
pub fn runInto(gpa: Allocator, arena: Allocator, dir: std.Io.Dir, argv: []const []const u8, out: *Writer, err: *Writer) u8 {
    var environ: std.process.Environ.Map = .init(arena);
    return finish(cli(.{ .gpa = gpa, .io = std.testing.io, .dir = dir, .environ = &environ }, argv, out, err), out, err);
}

test {
    _ = args;
    _ = compare;
    _ = deck_cli;
    _ = errors;
    _ = help;
    _ = incremental;
    _ = loops;
    _ = markers;
    _ = options;
    _ = select;
    _ = serve;
    _ = @import("cli/files.zig");
    _ = @import("cli/tests/checkpoint.zig");
    _ = @import("cli/tests/corners.zig");
    _ = @import("cli/tests/debug.zig");
    _ = @import("cli/tests/dynamic.zig");
    _ = @import("cli/tests/edit.zig");
    _ = @import("cli/tests/examples.zig");
    _ = @import("cli/tests/foreign.zig");
    _ = @import("cli/tests/help.zig");
    _ = @import("cli/tests/hierarchy.zig");
    _ = @import("cli/tests/incremental.zig");
    _ = @import("cli/tests/label_ports.zig");
    _ = @import("cli/tests/loops.zig");
    _ = @import("cli/tests/magnified.zig");
    _ = @import("cli/tests/net_names.zig");
    _ = @import("cli/tests/netlists.zig");
    _ = @import("cli/tests/select.zig");
    _ = @import("cli/tests/serve.zig");
    if (@import("paths").comparison_tests) _ = @import("cli/tests/klayout_live.zig");
    _ = @import("cli/tests/shorts.zig");
    _ = @import("cli/tests/recipe.zig");
    _ = @import("cli/tests/syntax.zig");
    _ = @import("cli/tests/unfinished.zig");
    _ = @import("cli/tests/unplaced.zig");
    _ = @import("cli/tests/unwritten.zig");
    _ = @import("cli/tests/xref.zig");
}

test "the marker files add to the report and never change it" {
    // Oracle: three independent ones. The stdout report with every marker
    // option equals the report without (the files are additions). The
    // strip's width marker is hand-worked: its right side (100, 0) to
    // (100, 1000) and its left side (1000 down to 0 at x = 0), 100 apart.
    // The dumped `met1 and met2` (the strip itself), read back through the
    // real reader on the pair the map names, fails the same width rule with
    // the same 100 nm. One thread and eight write the same bytes.
    const testing = std.testing;
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "t.gds", .data = try rectsGds(arena, &.{ .{ 68, 20, 100, 1000 }, .{ 69, 20, 1000, 1000 } }) });
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "t.deck", .data = "grid 1nm\nlayer met1 = gds(68, 20)\nlayer met2 = gds(69, 20)\nlayer both = met1 and met2\nrule m1.w width(met1) >= 140nm\n" });
    const plain = try runIn(arena, tmp.dir, &.{ "drc", "t.gds", "--deck", "t.deck" });
    try testing.expectEqual(1, plain[0]);
    var files: [2][4][]const u8 = undefined;
    for ([_][]const u8{ "1", "8" }, &files) |threads, *got| {
        const marked = try runIn(arena, tmp.dir, &.{ "drc", "t.gds", "--deck", "t.deck", "--threads", threads, "--rdb", "t.db", "--rdb-format", "ascii", "--heatmap", "h.json", "--dump-layers", "d.gds" });
        try testing.expectEqual(plain[0], marked[0]);
        try testing.expectEqualStrings(plain[1], marked[1]);
        for (got, [_][]const u8{ "t.db", "h.json", "d.gds", "d.gds.map" }) |*bytes, name| bytes.* = try tmp.dir.readFileAlloc(testing.io, name, arena, .unlimited);
    }
    for (files[0], files[1]) |one, eight| try testing.expectEqualSlices(u8, one, eight);
    try testing.expect(std.mem.startsWith(u8, files[0][0], "top 1000\nm1.w\n1 1 1\n"));
    // The two sides in either order: which leads is the store's ring order.
    const pair = files[0][0];
    try testing.expect(std.mem.endsWith(u8, pair, "\ne 1 2\n100 0 100 1000\n0 1000 0 0\n") or std.mem.endsWith(u8, pair, "\ne 1 2\n0 1000 0 0\n100 0 100 1000\n"));
    try testing.expect(std.mem.indexOf(u8, files[0][1], "\"violations\":1,") != null);
    try testing.expectEqualStrings("70/0 : both\n", files[0][3]);
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "d.deck", .data = "grid 1nm\nlayer met1 = gds(68, 20)\nlayer met2 = gds(69, 20)\nlayer both = gds(70, 0)\nrule b.w width(both) >= 140nm\n" });
    const back = try runIn(arena, tmp.dir, &.{ "drc", "d.gds", "--deck", "d.deck" });
    try testing.expect(std.mem.indexOf(u8, back[1], "b.w error layer both at (50 nm, 500 nm) measured 100 nm against limit 140 nm") != null);
}

test "a layout with several top cells is refused, naming at most eight, until --top names one" {
    // Oracle: docs/src/reference/cli.md (Top cell): a layout with more than
    // one top cell names no one design, so every check of it is refused,
    // naming the tops, before any marker file is written; `--top top`
    // checks the strip, and the results database names `top`. Hand-built:
    // the strip in `top`, then ten empty cells no cell places, `c0` to
    // `c9`, eleven tops in file order.
    const testing = std.testing;
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const one = try rectsGds(arena, &.{.{ 68, 20, 100, 1000 }});
    // Drop ENDLIB, add the ten cells, close the library again.
    var many: std.ArrayList(u8) = .empty;
    try many.appendSlice(arena, one[0 .. one.len - 4]);
    for (0..10) |k| {
        const name = [2]u8{ 'c', '0' + @as(u8, @intCast(k)) };
        try many.appendSlice(arena, &([_]u8{ 0, 28, 0x05, 0x02 } ++ @as([24]u8, @splat(0))));
        try many.appendSlice(arena, &([_]u8{ 0, 6, 0x06, 0x06 } ++ name));
        try many.appendSlice(arena, &.{ 0, 4, 0x07, 0x00 });
    }
    try many.appendSlice(arena, &.{ 0, 4, 0x04, 0x00 });
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "t.gds", .data = many.items });
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "t.deck", .data = "grid 1nm\nlayer met1 = gds(68, 20)\nrule m1.w width(met1) >= 140nm\n" });
    for ([_][]const u8{ "--rdb", "--heatmap" }) |flag| {
        const refused = try runIn(arena, tmp.dir, &.{ "drc", "t.gds", "--deck", "t.deck", flag, "t.out" });
        try testing.expectEqual(1, refused[0]);
        try testing.expectEqualStrings("", refused[1]);
        try testing.expectEqualStrings("error: layout t.gds has 11 top cells (top, c0, c1, c2, c3, c4, c5, c6 and 3 more); name the one to check with --top <cell>\n", refused[2]);
        try testing.expectError(error.FileNotFound, tmp.dir.access(testing.io, "t.out", .{}));
    }
    const named = try runIn(arena, tmp.dir, &.{ "drc", "t.gds", "--deck", "t.deck", "--top", "top", "--rdb", "t.db", "--rdb-format", "ascii" });
    try testing.expectEqual(1, named[0]);
    try testing.expectEqualStrings("wrote t.db\n", named[2]);
    try testing.expect(std.mem.startsWith(u8, try tmp.dir.readFileAlloc(testing.io, "t.db", arena, .unlimited), "top 1000\nm1.w\n"));
}

test "--dump-layers writes the format its file's name asks for, as fill does" {
    // Oracle: docs/src/reference/cli.md (Marker outputs, and `fill`'s
    // rule): an OASIS layout dumped to `d.oas` opens with the OASIS magic
    // and, read back on the layer the map names, fails the width rule as
    // the derived strip does (100 nm); a GDSII layout dumped to `g.oas` is
    // OASIS too and reads back the same; an OASIS layout dumped to a `.gds`
    // name is one error line and no file. `--rdb` on the OASIS layout
    // writes the bytes it writes on the GDSII one.
    const testing = std.testing;
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const gds = try rectsGds(arena, &.{ .{ 68, 20, 100, 1000 }, .{ 69, 20, 1000, 1000 } });
    var diag: gpurify.@"export".rdb.GdsDiagnostic = .{};
    const oas = try gpurify.layout_file.encode(arena, gds, "t.oas", &diag);
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "t.gds", .data = gds });
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "t.oas", .data = oas });
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "t.deck", .data = "grid 1nm\nlayer met1 = gds(68, 20)\nlayer met2 = gds(69, 20)\nlayer both = met1 and met2\nrule m1.w width(met1) >= 140nm\n" });
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "d.deck", .data = "grid 1nm\nlayer met1 = gds(68, 20)\nlayer met2 = gds(69, 20)\nlayer both = gds(70, 0)\nrule b.w width(both) >= 140nm\n" });
    var rdbs: [2][]const u8 = undefined;
    for ([_][]const u8{ "t.oas", "t.gds" }, [_][]const u8{ "d.oas", "g.oas" }, &rdbs) |layout, dumped, *db| {
        const ran = try runIn(arena, tmp.dir, &.{ "drc", layout, "--deck", "t.deck", "--dump-layers", dumped, "--rdb", "r.db", "--rdb-format", "ascii" });
        try testing.expectEqual(1, ran[0]);
        db.* = try tmp.dir.readFileAlloc(testing.io, "r.db", arena, .unlimited);
        try testing.expect(std.mem.startsWith(u8, try tmp.dir.readFileAlloc(testing.io, dumped, arena, .unlimited), "%SEMI-OASIS\r\n"));
        try testing.expectEqualStrings("70/0 : both\n", try tmp.dir.readFileAlloc(testing.io, try std.fmt.allocPrint(arena, "{s}.map", .{dumped}), arena, .unlimited));
        const back = try runIn(arena, tmp.dir, &.{ "drc", dumped, "--deck", "d.deck" });
        try testing.expect(std.mem.indexOf(u8, back[1], "b.w error layer both at (50 nm, 500 nm) measured 100 nm against limit 140 nm") != null);
    }
    try testing.expectEqualStrings(rdbs[1], rdbs[0]);
    const refused = try runIn(arena, tmp.dir, &.{ "drc", "t.oas", "--deck", "t.deck", "--dump-layers", "d.gds" });
    try testing.expectEqual(1, refused[0]);
    try testing.expectEqualStrings("error: d.gds: the layout is OASIS, so the dump is written as OASIS: name it *.oas\n", refused[2]);
    try testing.expectError(error.FileNotFound, tmp.dir.access(testing.io, "d.gds", .{}));
}

test "a named gpu takes every call; auto on the cpu calibrates nothing" {
    // Oracle: the selection rule of docs/src/explanation/cpu-and-gpu.md (How
    // `--backend auto` decides): `--backend cuda|hip` is the user's order,
    // every class at 0; `auto` that resolved to the CPU has no GPU to measure,
    // and its backend sends nothing there.
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const always: gpurify.Device.MinWork = .always;
    try std.testing.expectEqual(always, minWork(gpa, io, .cuda, .cuda, 4));
    try std.testing.expectEqual(always, minWork(gpa, io, .hip, .hip, 4));
    try std.testing.expectEqual(always, minWork(gpa, io, .auto, .cpu, 4));
}

test "drc on the shipped sky130 deck passes a 1 um met1 square and fails a 100 nm strip on m1.1" {
    // Oracle: the SkyWater SKY130 periphery rules, m1.1: met1 width at least
    // 0.140 um. A 1 x 1 um square is clean (exit 0); a 0.1 um wide strip is one
    // m1.1 error measured at its 100 nm width (exit 1). The shipped deck is
    // named, not read from a file.
    const testing = std.testing;
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "square.gds", .data = try rectsGds(arena, &.{.{ 68, 20, 1000, 1000 }}) });
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "strip.gds", .data = try rectsGds(arena, &.{.{ 68, 20, 100, 1000 }}) });

    const square = try runIn(arena, tmp.dir, &.{ "drc", "square.gds", "--deck", "sky130", "--backend", "auto" });
    try testing.expectEqualStrings("", square[2]);
    try testing.expectEqual(0, square[0]);
    try testing.expect(std.mem.indexOf(u8, square[1], "violations: 0\nsummary:\n  drc: ran\n  erc: not selected\n") != null);
    try testing.expect(std.mem.endsWith(u8, square[1], "  0 rules skipped\n  375 rules clean\n  0 violations: 0 errors, 0 warnings\n"));

    const strip = try runIn(arena, tmp.dir, &.{ "drc", "strip.gds", "--deck", "sky130", "--threads", "2" });
    try testing.expectEqual(1, strip[0]);
    try testing.expect(std.mem.indexOf(u8, strip[1], "  m1.1: ran, examined 1 shapes, found 1 violations\n") != null);
    try testing.expect(std.mem.indexOf(u8, strip[1], "violations: 1\n  m1.1 error layer met1 at (50 nm, 500 nm) measured 100 nm against limit 140 nm on shape 0\n") != null);
}

test "--esd-netlist refuses before the first byte when the deck has no esd_path row" {
    // Oracle: docs/src/reference/cli.md (`--esd-netlist`, catalog ERC-C15):
    // a deck with no esd_path rule has no network to write, so the run is
    // one error line naming why, nothing on stdout and no file.
    const testing = std.testing;
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "t.gds", .data = try rectsGds(arena, &.{.{ 68, 20, 1000, 1000 }}) });
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "t.deck", .data = "grid 1nm\nlayer met1 = gds(68, 20)\nconnect conductors [met1]\n" });
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "i.json", .data = "{\"domains\":{\"a\":{\"voltage_mv\":1800}},\"supplies\":[{\"net\":\"VSS\",\"domain\":\"a\",\"role\":\"ground\"}]}" });
    const r = try runIn(arena, tmp.dir, &.{ "erc", "t.gds", "--deck", "t.deck", "--intent", "i.json", "--esd-netlist", "e.sp" });
    try testing.expectEqual(1, r[0]);
    try testing.expectEqualStrings("", r[1]);
    try testing.expectEqualStrings("error: --esd-netlist: the deck states no esd_path rule, which names the pad layer, the clamps and the current of the network written\n", r[2]);
    try testing.expectError(error.FileNotFound, tmp.dir.access(testing.io, "e.sp", .{}));
}

test "a refusal exits 1 with one error line and no report" {
    // Oracle: src/cli/mod.rs: every failure is `error: <why>` on stderr, exit
    // 1, and nothing on stdout; a missing system description or layout
    // names the input at fault.
    const testing = std.testing;
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const cases = [_]struct { []const []const u8, []const u8 }{
        .{ &.{ "drc", "t.gds" }, "error: --deck <deck> is required\n" },
        .{ &.{ "system", "s.json", "--reference", "r.spice" }, "error: system: " },
        .{ &.{ "compare", "a.spef" }, "error: compare takes two parasitic netlists: compare <reference> <candidate>\n" },
        .{ &.{ "drc", "missing.gds", "--deck", "sky130" }, "error: layout missing.gds: " },
        .{ &.{ "lib", "missing.gds", "--deck", "sky130", "--spec", "missing.json", "--output-dir", "o" }, "error: missing.json: " },
    };
    for (cases) |c| {
        const r = try runIn(arena, tmp.dir, c[0]);
        try testing.expectEqual(1, r[0]);
        try testing.expectEqualStrings("", r[1]);
        try testing.expect(std.mem.startsWith(u8, r[2], c[1]));
    }
}

test "deck refuses a deck that does not compile with drc's own diagnostics" {
    // Oracle: drc on a 1 nm layout, the run whose refusal `deck` promises to
    // repeat: the same stderr bytes, exit 1 and empty stdout, for a deck
    // naming an undeclared layer, a deck off its own grid, and a deck file
    // that is not there. The stderr also names the deck and the bad line.
    const testing = std.testing;
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "t.gds", .data = try rectsGds(arena, &.{.{ 68, 20, 1000, 1000 }}) });
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "layer.deck", .data = "grid 5nm\nlayer met1 = gds(68, 20)\nrule m1.1 width(met9) >= 140nm\n" });
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "grid.deck", .data = "grid 5nm\nlayer met1 = gds(68, 20)\nrule m1.1 width(met1) >= 142nm\n" });
    for ([_][]const u8{ "layer.deck", "grid.deck", "missing.deck" }) |deck| {
        const dumped = try runIn(arena, tmp.dir, &.{ "deck", deck, "--format", "json" });
        const checked = try runIn(arena, tmp.dir, &.{ "drc", "t.gds", "--deck", deck });
        try testing.expectEqual(1, dumped[0]);
        try testing.expectEqualStrings("", dumped[1]);
        try testing.expectEqual(checked[0], dumped[0]);
        try testing.expectEqualStrings(checked[1], dumped[1]);
        try testing.expectEqualStrings(checked[2], dumped[2]);
        try testing.expect(std.mem.startsWith(u8, dumped[2], try std.fmt.allocPrint(arena, "error: deck {s}: ", .{deck})));
    }
    const layer = try runIn(arena, tmp.dir, &.{ "deck", "layer.deck" });
    try testing.expect(std.mem.indexOf(u8, layer[2], "  line 3:") != null);
    const usage = try runIn(arena, tmp.dir, &.{ "deck", "sky130", "--format", "text" });
    try testing.expectEqual(1, usage[0]);
    try testing.expectEqualStrings("error: unknown --format text; deck writes json\n", usage[2]);
}

test "deck dumps a shipped deck by name on stdout and exits 0" {
    // Oracle: the format's header (gpurify/export/deck/root.zig): sky130's
    // `grid 5nm`, its name as given, and m1.1 (met1 width >= 0.140 um,
    // SKY130 periphery rules) as a 140 nm `min_width` row on met1.
    const testing = std.testing;
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const r = try runIn(arena, tmp.dir, &.{ "deck", "sky130", "--format", "json" });
    try testing.expectEqualStrings("", r[2]);
    try testing.expectEqual(0, r[0]);
    try testing.expect(std.mem.startsWith(u8, r[1], "{\"format\":\"gpurify-deck/1\",\"deck\":\"sky130\",\"grid_nm\":5,\n\"layers\":[\n"));
    try testing.expect(std.mem.indexOf(u8, r[1], "{\"id\":\"m1.1\",\"kind\":\"min_width\",\"keyword\":\"width\",\"domain\":\"drc\",\"severity\":\"error\",\"layers\":[") != null);
    try testing.expect(std.mem.indexOf(u8, r[1], "\"params\":[{\"name\":\"limit\",\"value\":140,\"unit\":\"nm\"}]},\n") != null);
    try testing.expect(std.mem.endsWith(u8, r[1], "]}}\n"));
}

test "all on asap7 in json carries the text summary and each run's domain" {
    // Oracle: the text report of the same run, whose `summary:` block the
    // JSON summary restates field for field (here PEX refuses LISD, which
    // asap7 gives no sheet resistance, and LVS skips with no reference); and
    // `deck asap7`, whose dump gives every rule's domain, which each run's
    // `domain` must match. One LISD (17/0) and one M1 (19/0) rectangle.
    const testing = std.testing;
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "a7.gds", .data = try rectsGds(arena, &.{ .{ 17, 0, 1000, 1000 }, .{ 19, 0, 1000, 1000 } }) });
    const text = try runIn(arena, tmp.dir, &.{ "all", "a7.gds", "--deck", "asap7" });
    const json = try runIn(arena, tmp.dir, &.{ "all", "a7.gds", "--deck", "asap7", "--format", "json" });
    try testing.expectEqual(text[0], json[0]);
    const lvs_why = "no reference netlist was supplied, so no comparison was made";
    const pex_why = "layer LISD: no pex row gives this conductor a positive sheet resistance";
    try testing.expect(std.mem.indexOf(u8, text[1], "summary:\n  drc: ran\n  erc: ran\n  lvs: skipped, " ++ lvs_why ++ "\n  pex: refused, " ++ pex_why ++ "\n  1 rules skipped\n  247 rules clean\n  0 violations: 0 errors, 0 warnings\n") != null);
    try testing.expect(std.mem.endsWith(u8, json[1], ",\"summary\":{\"drc\":{\"status\":\"ran\"},\"erc\":{\"status\":\"ran\"},\"lvs\":{\"status\":\"skipped\",\"why\":\"" ++ lvs_why ++ "\"},\"pex\":{\"status\":\"refused\",\"why\":\"" ++ pex_why ++ "\"},\"rules_skipped\":1,\"rules_clean\":247,\"violations\":0,\"errors\":0,\"warnings\":0}}"));

    const dump = try runIn(arena, tmp.dir, &.{ "deck", "asap7", "--format", "json" });
    const deck = try std.json.parseFromSliceLeaky(std.json.Value, arena, dump[1], .{});
    const report = try std.json.parseFromSliceLeaky(std.json.Value, arena, json[1], .{});
    var domain_of: std.StringHashMapUnmanaged([]const u8) = .empty;
    for (deck.object.get("rules").?.array.items) |rule| try domain_of.put(arena, rule.object.get("id").?.string, rule.object.get("domain").?.string);
    const runs = report.object.get("runs").?.array.items;
    try testing.expectEqual(domain_of.count(), runs.len);
    for (runs) |run| try testing.expectEqualStrings(domain_of.get(run.object.get("rule").?.string).?, run.object.get("domain").?.string);
}

test "fill writes OASIS for an .oas output, checks it as the .gds one, and keeps OASIS OASIS" {
    // Oracle: docs/src/reference/cli.md (the layout paragraph), with the
    // GDSII output as the reference: `out.oas` opens with the OASIS magic
    // and its DRC run reports from `violations:` on what `out.gds` reports;
    // filling the OASIS file into a `.gds` name is one error line, exit 1,
    // and no file. A 10 um die (3/0) and a 2 um met1 strip (1/0).
    const testing = std.testing;
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "in.gds", .data = try rectsGds(arena, &.{ .{ 3, 0, 10_000, 10_000 }, .{ 1, 0, 2_000, 10_000 } }) });
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "f.deck", .data = "grid 1nm\nlayer met1 = gds(1, 0)\nlayer fill1 = gds(1, 1)\nlayer die = gds(3, 0)\nlayer m1all = met1 or fill1\nrule pd.min density(m1all, die; window: 10um, step: 10um) >= 0.3\nfill fill1 for m1all size 1um space 1um keep 1um avoid [met1]\n" });
    const gds = try runIn(arena, tmp.dir, &.{ "fill", "in.gds", "out.gds", "--deck", "f.deck" });
    const oas = try runIn(arena, tmp.dir, &.{ "fill", "in.gds", "out.oas", "--deck", "f.deck" });
    try testing.expect(std.mem.startsWith(u8, oas[2], "wrote out.oas: "));
    try testing.expectEqual(gds[0], oas[0]);
    const tail = std.mem.indexOf(u8, gds[1], "violations:").?;
    try testing.expectEqualStrings(gds[1][tail..], oas[1][std.mem.indexOf(u8, oas[1], "violations:").?..]);
    const written = try tmp.dir.readFileAlloc(testing.io, "out.oas", arena, .unlimited);
    try testing.expect(std.mem.startsWith(u8, written, "%SEMI-OASIS\r\n"));
    const refused = try runIn(arena, tmp.dir, &.{ "fill", "out.oas", "again.gds", "--deck", "f.deck" });
    try testing.expectEqual(1, refused[0]);
    try testing.expectEqualStrings("error: again.gds: the layout is OASIS, so the edit is written as OASIS: name the output *.oas\n", refused[2]);
    try testing.expectError(error.FileNotFound, tmp.dir.access(testing.io, "again.gds", .{}));
}

test "a report cut short by a failing stdout exits 1 and is a prefix, never a whole report" {
    // Oracle: the same run's whole report through an unbounded writer. A
    // stdout that fails after k bytes (a fixed writer of k bytes) leaves
    // exactly the report's first k bytes and exit 1 where the whole clean
    // report exits 0; a JSON prefix never parses, so a cut report cannot
    // read as a complete one. Cuts at the first byte, mid-report, inside
    // the summary and one byte short of the end.
    const testing = std.testing;
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "bars.gds", .data = try rectsGds(arena, &.{ .{ 1, 0, 2000, 1000 }, .{ 1, 0, 3000, 1000 } }) });
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "w.deck", .data = "grid 1nm\nlayer met1 = gds(1, 0)\nrule m.w width(met1) >= 1um\n" });
    var environ: std.process.Environ.Map = .init(arena);
    const env: Env = .{ .gpa = testing.allocator, .io = testing.io, .dir = tmp.dir, .environ = &environ };
    for ([_][]const []const u8{ &.{ "drc", "bars.gds", "--deck", "w.deck" }, &.{ "drc", "bars.gds", "--deck", "w.deck", "--format", "json" } }) |argv| {
        const whole = try runIn(arena, tmp.dir, argv);
        try testing.expectEqual(0, whole[0]);
        const json = argv.len > 4;
        if (json) _ = try std.json.parseFromSliceLeaky(std.json.Value, arena, whole[1], .{});
        const summary = std.mem.indexOf(u8, whole[1], "summary").?;
        for ([_]usize{ 0, 1, whole[1].len / 2, summary + 9, whole[1].len - 1 }) |k| {
            const buffer = try arena.alloc(u8, k);
            var out: Writer = .fixed(buffer);
            var err: Writer.Allocating = .init(arena);
            try testing.expectEqual(1, cli(env, argv, &out, &err.writer));
            try testing.expectEqualStrings(whole[1][0..k], out.buffered());
            if (json) try testing.expect(std.meta.isError(std.json.parseFromSliceLeaky(std.json.Value, arena, out.buffered(), .{})));
        }
    }
}
