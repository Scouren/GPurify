//! The ERC simulator driver (catalog ERC-H5, report E08): the simulated
//! rows' benches (check's `erc.sim.bench`) run one by one by an external
//! batch simulator, ngspice by default, found on PATH, each deck on its
//! standard input (`<program> -b`), its `print` lines read back. In: the
//! loaded deck and intent, the extracted design, the simulator, the rules
//! the run leaves out. Out: the values the judge reads (`erc.sim.Simulated`),
//! or null when the deck has no simulated row or no usable intent (the
//! rows then skip).
//!
//! Refused, naming the program and the rules, when the run has no
//! simulator or the program is not on PATH: a dynamic check the static
//! ones cannot settle is not passed by not running. A bench the program
//! fails on, or whose output lacks a value, refuses its row alone.
//!
//! Contents:
//! - `pub const Simulator = struct { io, dir, program, models }`
//! - `pub const Simulation = struct`, `deinit`
//! - `pub fn simulateInto(gpa: Allocator, loaded: *const Loaded, extracted: *const Extracted, simulator: ?Simulator, deselected: []const StrId, out: *Simulation, why: *[]const u8) error{ Refused, OutOfMemory }!?*const erc.sim.Simulated`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const StrId = geom.StrId;
const check = @import("check");
const erc = check.erc;
const sim = erc.sim;
const Loaded = @import("load.zig").Loaded;
const Extracted = @import("extracted.zig").Extracted;

/// The external simulator: how to run it and the models its benches read.
pub const Simulator = struct {
    io: std.Io,
    /// The directory it runs in: where a relative model path is read.
    dir: std.Io.Dir,
    /// Found on PATH.
    program: []const u8 = "ngspice",
    /// Each bench `.include`s these, in order: the device models.
    models: []const []const u8 = &.{},
};

/// One run's benches and answers; `simulated` points into it.
pub const Simulation = struct {
    plan: sim.bench.Plan = .{},
    value: std.ArrayList(f64) = .empty,
    answered: std.ArrayList(bool) = .empty,
    simulated: sim.Simulated = undefined,

    pub fn deinit(s: *Simulation, gpa: Allocator) void {
        s.plan.deinit(gpa);
        s.value.deinit(gpa);
        s.answered.deinit(gpa);
    }
};

/// Plans and runs every bench of a rule the run keeps; `why` (in `gpa`)
/// says why on `Refused`.
pub fn simulateInto(gpa: Allocator, loaded: *const Loaded, extracted: *const Extracted, simulator: ?Simulator, deselected: []const StrId, out: *Simulation, why: *[]const u8) error{ Refused, OutOfMemory }!?*const sim.Simulated {
    const t = &loaded.deck.erc.tables;
    const tabs: sim.bench.Tables = .{ .dc_path = &t.sim_dc_path, .floating_gate = &t.sim_floating_gate, .operating = &t.sim_operating };
    var kept: std.ArrayList(StrId) = .empty;
    defer kept.deinit(gpa);
    inline for (.{ tabs.dc_path, tabs.floating_gate, tabs.operating }) |table| {
        for (table.head.rule.items) |rule| if (std.mem.indexOfScalar(StrId, deselected, rule) == null) try kept.append(gpa, rule);
    }
    if (kept.items.len == 0) return null;
    const intent_doc: ?*const @import("ingest").intent.DesignIntent = if (loaded.intent) |*i| i else null;
    var intent: erc.facts.IntentMap = .{};
    defer intent.deinit(gpa);
    try erc.facts.resolveIntentInto(gpa, intent_doc, &extracted.ports, &extracted.nets, &intent);
    if (!intent.isUsable()) return null;
    const s = simulator orelse return refuse(gpa, why, "the simulated rules ({s}) need a circuit simulator, and this run has none", .{try names(gpa, loaded, kept.items)});
    var states: std.ArrayList(erc.facts.StateMap) = .empty;
    defer {
        for (states.items) |*st| st.deinit(gpa);
        states.deinit(gpa);
    }
    try erc.facts.resolveStatesInto(gpa, intent_doc, &extracted.ports, &extracted.nets, &states);
    const deck = &loaded.deck.deck;
    const unit_nm = deck.devices.netlist_scale_nm orelse 1e9;
    const design: erc.Design = .{ .store = &loaded.store, .nets = &extracted.nets, .devices = &extracted.devices };
    try sim.bench.planInto(gpa, design, &intent, states.items, tabs, .{
        .strings = &loaded.strings,
        .includes = s.models,
        .dbu_per_unit = unit_nm * @as(f64, @floatFromInt(loaded.grid.dbu_per_um)) / 1000.0,
        .scale_m = if (deck.devices.netlist_scale_nm) |nm| nm * 1e-9 else null,
    }, &out.plan);
    const plan = &out.plan;
    try out.value.appendNTimes(gpa, 0.0, plan.subject.items.len);
    try out.answered.appendNTimes(gpa, false, plan.len());
    for (0..plan.len()) |b_| {
        const b: u32 = @intCast(b_);
        if (std.mem.indexOfScalar(StrId, kept.items, ruleOf(t, plan, b)) == null) continue;
        const stdout = runOne(gpa, s, plan.textOf(b)) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            error.Missing => return refuse(gpa, why, "{s} is not on PATH, and the simulated rules ({s}) run it", .{ s.program, try names(gpa, loaded, kept.items) }),
        } orelse continue;
        defer gpa.free(stdout);
        const span = plan.probesOf(b);
        out.answered.items[b] = sim.bench.parseInto(plan, b, stdout, out.value.items[span[0]..span[1]]);
    }
    out.simulated = .{ .plan = plan, .value = out.value.items, .answered = out.answered.items };
    assert(out.answered.items.len == plan.len());
    return &out.simulated;
}

// ---- private ----

fn refuse(gpa: Allocator, why: *[]const u8, comptime fmt: []const u8, args: anytype) error{ Refused, OutOfMemory } {
    why.* = try std.fmt.allocPrint(gpa, fmt, args);
    return error.Refused;
}

/// The rules, comma-separated.
fn names(gpa: Allocator, loaded: *const Loaded, rules: []const StrId) Allocator.Error![]const u8 {
    var out: std.Io.Writer.Allocating = .init(gpa);
    for (rules, 0..) |rule, i| out.writer.print("{s}{s}", .{ if (i > 0) ", " else "", loaded.strings.resolve(rule) }) catch return error.OutOfMemory;
    return out.written();
}

fn ruleOf(t: anytype, plan: *const sim.bench.Plan, b: u32) StrId {
    const row = plan.row.items[b];
    return switch (plan.kind.items[b]) {
        .dc_path => t.sim_dc_path.head.rule.items[row],
        .floating_gate => t.sim_floating_gate.head.rule.items[row],
        .operating => t.sim_operating.head.rule.items[row],
    };
}

/// The program's standard output on `deck`, owned by `gpa`; null when it
/// could not be run to a clean exit. `Missing`: it is not on PATH.
fn runOne(gpa: Allocator, s: Simulator, deck: []const u8) error{ Missing, OutOfMemory }!?[]u8 {
    assert(deck.len > 0);
    var child = std.process.spawn(s.io, .{
        .argv = &.{ s.program, "-b" },
        .cwd = .{ .dir = s.dir },
        .stdin = .pipe,
        .stdout = .pipe,
        .stderr = .pipe,
    }) catch |e| switch (e) {
        error.FileNotFound => return error.Missing,
        error.OutOfMemory => return error.OutOfMemory,
        else => return null,
    };
    defer child.kill(s.io);
    // The simulator reads its whole deck before it writes a line.
    const sent = if (child.stdin.?.writeStreamingAll(s.io, deck)) true else |_| false;
    child.stdin.?.close(s.io);
    child.stdin = null;
    if (!sent) return null;
    var buffer: std.Io.File.MultiReader.Buffer(2) = undefined;
    var reader: std.Io.File.MultiReader = undefined;
    reader.init(gpa, s.io, buffer.toStreams(), &.{ child.stdout.?, child.stderr.? });
    defer reader.deinit();
    while (reader.fill(64, .none)) |_| {} else |e| switch (e) {
        error.EndOfStream => {},
        else => return null,
    }
    reader.checkAnyError() catch return null;
    const term = child.wait(s.io) catch return null;
    if (!term.success()) return null;
    return reader.toOwnedSlice(0) catch return error.OutOfMemory;
}
