//! The PEX stage's loop solve (`--loop`): named signal nets' loops through
//! named return nets over frequency, the skin effect included. In: the
//! inductance problem on the nominal stack and `LoopOptions`. Out:
//! `Loops` in the run arena, `Z(f)` between the signals' ports and, when
//! asked, each port's ladder; or a refusal naming the net, distance,
//! frequency or bound at fault.
//!
//! A refused solve refuses the stage, so the run exits non-zero: a name on
//! no net or on several, a return named as a signal, a signal end with no
//! return in reach, a singular system, a model that is not reciprocal and
//! passive (`henry.sparams`), a ladder past `henry.ladder.fit_bound`.
//! Nothing falls back to the 1 MHz partial value.
//!
//! Contents:
//! - `pub fn solveInto(scratch: Allocator, run_arena: Allocator, threads: u16, problem: extract.henry.Problem, loaded: *const Loaded, extracted: *const Extracted, o: LoopOptions, out: *?Loops, why: *[]const u8) Allocator.Error!bool`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const extract = @import("extract");
const henry = extract.henry;
const Loaded = @import("load.zig").Loaded;
const Extracted = @import("extracted.zig").Extracted;
const run_ = @import("run.zig");
const unplaced = @import("unplaced.zig");
const LoopOptions = run_.LoopOptions;
const Loops = run_.Loops;

/// The signals' and returns' net ids beside the names the user gave them.
const Named = struct {
    ids: []const u32,
    names: []const []const u8,
    return_ids: []const u32,
    return_names: []const []const u8,

    /// The name a net was given; a net named nowhere (the solve's own
    /// refusal of an id it was not given) reads as "a net not named".
    fn nameOf(n: Named, net: u32) []const u8 {
        for (n.ids, n.names) |id, name| if (id == net) return name;
        for (n.return_ids, n.return_names) |id, name| if (id == net) return name;
        return "a net not named";
    }
};

/// Where a ladder fit failed: the frequency's index, and whether it was
/// for want of a positive R or L.
const Miss = struct { index: usize, positive: bool };

/// Solves `o`'s loops into `out` (in `run_arena`) and returns true; on a
/// refusal returns false with `why` (in `run_arena`) saying which net,
/// distance, frequency or bound refused. Asserts there is a signal and a
/// frequency.
pub fn solveInto(scratch: Allocator, run_arena: Allocator, threads: u16, problem: henry.Problem, loaded: *const Loaded, extracted: *const Extracted, o: LoopOptions, out: *?Loops, why: *[]const u8) Allocator.Error!bool {
    assert(o.signals.len > 0 and o.frequencies_hz.len > 0);
    assert(o.search_m > 0.0);
    const signals = try scratch.alloc(u32, o.signals.len);
    for (o.signals, signals) |name, *id| id.* = try netNamed(run_arena, loaded, extracted, name, "--loop", why) orelse return false;
    const returns = try scratch.alloc(u32, o.returns.len);
    for (o.returns, returns) |name, *id| id.* = try netNamed(run_arena, loaded, extracted, name, "--return", why) orelse return false;
    const named: Named = .{ .ids = signals, .names = o.signals, .return_ids = returns, .return_names = o.returns };
    var m: henry.PortMatrix = .empty;
    var refusal: henry.Refusal = .{};
    const options: henry.Options = .{ .frequencies_hz = o.frequencies_hz, .loop = .{ .returns = returns, .search_m = o.search_m } };
    henry.extractPortsInto(scratch, threads, problem, signals, options, &m, &refusal) catch |err| {
        why.* = try solveRefusal(run_arena, err, refusal, named, o.search_m);
        return false;
    };
    const n = m.net.items.len;
    var worst: henry.sparams.Worst = .{};
    henry.sparams.checkInto(scratch, m.z.items, n, &worst) catch |err| {
        const f = o.frequencies_hz[worst.frequency];
        why.* = switch (err) {
            error.NotReciprocal => try std.fmt.allocPrint(run_arena, "the loop model is not reciprocal at {e} Hz: |Z_ij - Z_ji| is {e} of the largest |Z|", .{ f, worst.value }),
            error.NotPassive => try std.fmt.allocPrint(run_arena, "the loop model is not passive at {e} Hz: Re Z has the eigenvalue {e} ohm", .{ f, worst.value }),
            error.Singular => try std.fmt.allocPrint(run_arena, "the loop model is singular at {e} Hz", .{f}),
            error.OutOfMemory => return error.OutOfMemory,
        };
        return false;
    };
    const names = try run_arena.alloc([]const u8, n);
    for (m.net.items, names) |net, *name| name.* = named.nameOf(net);
    const ladders = try run_arena.alloc(henry.ladder.Ladder, if (o.ladder) n else 0);
    // No ladders without `--ladder`: only the fitted ports' names.
    for (ladders, names[0..ladders.len], 0..) |*l, name, q| {
        if (try fitPort(scratch, run_arena, &m, q, l)) |at| {
            const f = o.frequencies_hz[at.index];
            why.* = if (at.positive)
                try std.fmt.allocPrint(run_arena, "--ladder: no passive ladder fits loop {s}: its R or L is not positive at {e} Hz", .{ name, f })
            else
                try std.fmt.allocPrint(run_arena, "--ladder: the best passive ladder for loop {s} errs by {e} in R and {e} in L at {e} Hz, past the {e} bound", .{ name, l.error_r.items[at.index], l.error_l.items[at.index], f, henry.ladder.fit_bound });
            return false;
        }
    }
    var ports: henry.PortMatrix = .{ .filaments = m.filaments, .sub_filaments = m.sub_filaments };
    try ports.net.appendSlice(run_arena, m.net.items);
    try ports.frequency_hz.appendSlice(run_arena, m.frequency_hz.items);
    try ports.z.appendSlice(run_arena, m.z.items);
    out.* = .{ .ports = ports, .names = names, .ladders = ladders };
    assert(ports.z.items.len == o.frequencies_hz.len * n * n);
    return true;
}

// ---- private ----

/// The one extracted net labelled `name`, or null with `why` set: no net
/// carries it, or it labels several (an open).
fn netNamed(run_arena: Allocator, loaded: *const Loaded, extracted: *const Extracted, name: []const u8, flag: []const u8, why: *[]const u8) Allocator.Error!?u32 {
    assert(name.len > 0);
    // `get`, never `intern`: a name the run never saw is not a net.
    const pieces = if (loaded.strings.get(name)) |id| extracted.ports.netsOf(id) else &.{};
    switch (pieces.len) {
        1 => return @backingInt(pieces[0]),
        0 => why.* = try std.fmt.allocPrint(run_arena, "{s} {s}: no extracted net is named {s}{s}", .{ flag, name, name, try unplaced.clause(run_arena, loaded, name) }),
        else => why.* = try std.fmt.allocPrint(run_arena, "{s} {s}: {s} labels {d} disconnected nets, an open, so no one net of that name carries a loop", .{ flag, name, name, pieces.len }),
    }
    assert(why.len > 0);
    return null;
}

/// Why `henry.extractPortsInto` refused, by the net's given name.
fn solveRefusal(run_arena: Allocator, err: henry.PortsError, refusal: henry.Refusal, named: Named, search_m: f64) Allocator.Error![]const u8 {
    const name = named.nameOf(refusal.net);
    return switch (err) {
        error.NoReturn => if (std.math.isInf(refusal.metres))
            std.fmt.allocPrint(run_arena, "loop {s}: no return conductor reaches its ends", .{name})
        else
            std.fmt.allocPrint(run_arena, "loop {s}: the nearest return is {d:.3} um from an end, past the {d:.3} um a return may be", .{ name, refusal.metres * 1e6, search_m * 1e6 }),
        error.ReturnIsSignal => std.fmt.allocPrint(run_arena, "{s} is named both as a --loop signal and as its --return", .{name}),
        error.NoSheetResistance => std.fmt.allocPrint(run_arena, "loop: layer {d} has no positive sheet resistance in the process stack", .{refusal.layer}),
        error.NoThickness => std.fmt.allocPrint(run_arena, "loop: layer {d} has no positive thickness in the process stack", .{refusal.layer}),
        error.EmptyNet => std.fmt.allocPrint(run_arena, "loop: net {s} has no geometry to build a filament from", .{name}),
        error.Singular => std.fmt.allocPrint(run_arena, "loop: the system is singular", .{}),
        error.InvalidGeometry => std.fmt.allocPrint(run_arena, "loop: layer {d} is not valid rectilinear geometry, so it cannot be cut into filaments", .{refusal.layer}),
        error.Disconnected => std.fmt.allocPrint(run_arena, "loop: net {s}'s shapes do not join into one circuit through shared edges and vias", .{name}),
        error.OutOfMemory => error.OutOfMemory,
    };
}

/// Fits port `q`'s R(f) and L(f) into `out` (in `run_arena`); null when it
/// fits, else where it missed.
fn fitPort(scratch: Allocator, run_arena: Allocator, m: *const henry.PortMatrix, q: usize, out: *henry.ladder.Ladder) Allocator.Error!?Miss {
    const freqs = m.frequency_hz.items;
    assert(freqs.len > 0 and q < m.net.items.len);
    const r = try scratch.alloc(f64, freqs.len);
    const l = try scratch.alloc(f64, freqs.len);
    for (freqs, r, l, 0..) |f, *ri, *li, k| {
        const z = m.at(k, q, q);
        ri.* = z.re;
        li.* = z.im / (2.0 * std.math.pi * f);
    }
    out.* = .empty;
    var worst: usize = 0;
    henry.ladder.fitInto(run_arena, freqs, r, l, out, &worst) catch |err| switch (err) {
        error.NotFittable => return .{ .index = worst, .positive = true },
        error.MissesBound => return .{ .index = worst, .positive = false },
        error.OutOfMemory => return error.OutOfMemory,
    };
    assert(out.section_r_ohm.items.len == out.section_l_henry.items.len);
    return null;
}
