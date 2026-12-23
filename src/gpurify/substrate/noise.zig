//! The `substrate_noise` rows' answers (reports E30, P31): the substrate
//! network PEX writes, driven by each row's aggressor currents, read at its
//! victims. In: the loaded deck's substrate model and `substrate_noise`
//! table, the layout and its nets, the label ports that name them. Out:
//! each row's victims' worst noise for `erc.substrate_noise`, a reason per
//! row refused, and on request a CSV of each row's transfer impedances,
//! noise voltages and the top face's noise map. New in GPurify.
//!
//! One solve serves every row: the deck's substrate under the die, every
//! net on a port layer or a junction a port (no PEX network: every net
//! counts). A row names nets by label; each frequency (0 for DC) is one
//! circuit solve, its aggressors' currents (µA) superposed, its quiet nets
//! at 0 V. A row refuses when the deck has no `pex_substrate`, the solve is
//! refused, a name labels no one net, an aggressor or victim net touches
//! no port, or a node has no path to a quiet net or a grounded backside.
//!
//! The CSV, one record a line, `kind,rule,MHz,...`:
//! - `transfer,rule,MHz,aggressor,victim,|Z| Ω,phase °`
//! - `noise,rule,MHz,victim,|V| mV`
//! - `map,rule,MHz,x µm,y µm,|V| mV`: every top-face grid node, at the
//!   frequency of the row's worst victim.
//!
//! Contents:
//! - `pub const Answered = struct { inputs, map }`
//! - `pub fn answersInto(scratch: Allocator, run_arena: Allocator, loaded: *const Loaded, extracted: *const Extracted, die: Bbox, want_map: bool, refusals: *std.ArrayList(Refusal)) Allocator.Error!Answered`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Bbox = geom.Bbox;
const StrId = geom.StrId;
const check = @import("check");
const noise_rows = check.erc.substrate_noise;
const Answer = noise_rows.Answer;
const extract = @import("extract");
const sub = extract.substrate;
const noise = sub.noise;
const Complex = noise.Complex;
const Loaded = @import("../load.zig").Loaded;
const Extracted = @import("../extracted.zig").Extracted;
const substrate = @import("root.zig");
const Refusal = @import("../run.zig").Refusal;
const unplaced = @import("../unplaced.zig");

/// The rows' answers and, when asked and any row solved, the CSV (in the
/// run arena; empty otherwise).
pub const Answered = struct { inputs: noise_rows.Inputs, map: []const u8 };

const RowError = error{ Refused, WriteFailed } || Allocator.Error;

/// Every `substrate_noise` row's answer (module doc), refusals with their
/// reason appended to `refusals`, all in `run_arena` but the solve's
/// scratch.
pub fn answersInto(scratch: Allocator, run_arena: Allocator, loaded: *const Loaded, extracted: *const Extracted, die: Bbox, want_map: bool, refusals: *std.ArrayList(Refusal)) Allocator.Error!Answered {
    const t = &loaded.deck.erc.tables.substrate_noise;
    const n = t.head.len();
    if (n == 0) return .{ .inputs = .{}, .map = "" };
    assert(t.max.items.len == n);
    const model = try substrate.modelOf(scratch, loaded) orelse return refuseAll(run_arena, t, "substrate_noise: the deck states no pex_substrate, so there is no substrate to couple through", refusals);
    var solved: sub.Solved = .empty;
    defer solved.deinit(scratch);
    var refusal: sub.Refusal = .{};
    const threads: u16 = @intCast(@min(std.Thread.getCpuCount() catch 1, 64));
    sub.solveInto(scratch, threads, &loaded.store, extracted.nets.netColumn(), model, die, loaded.grid, null, want_map, &solved, &refusal) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => |e| return refuseAll(run_arena, t, try substrate.refusalText(run_arena, e, refusal), refusals),
    };
    var circuit: noise.Circuit = .empty;
    defer circuit.deinit(scratch);
    try noise.circuitInto(scratch, &solved, &circuit);
    var csv: std.Io.Writer.Allocating = .init(run_arena);
    const answers = try run_arena.alloc(?Answer, n);
    for (answers, 0..) |*a, row| {
        var why: []const u8 = "";
        a.* = rowAnswer(scratch, run_arena, loaded, extracted, &solved, &circuit, @intCast(row), if (want_map) &csv.writer else null, &why) catch |err| switch (err) {
            error.OutOfMemory, error.WriteFailed => return error.OutOfMemory,
            error.Refused => blk: {
                try refusals.append(run_arena, .{ .rule = t.head.rule.items[row], .why = why });
                break :blk null;
            },
        };
    }
    assert(answers.len == n);
    return .{ .inputs = .{ .answers = answers }, .map = csv.written() };
}

// ---- private ----

/// Every row refused for `why`, with nothing solved.
fn refuseAll(run_arena: Allocator, t: *const noise_rows.SubstrateNoiseTable, why: []const u8, refusals: *std.ArrayList(Refusal)) Allocator.Error!Answered {
    for (t.head.rule.items) |rule| try refusals.append(run_arena, .{ .rule = rule, .why = why });
    assert(t.head.len() > 0);
    return .{ .inputs = .{}, .map = "" };
}

/// The node of the net `name` labels, refused (into `why`) when it labels
/// no one net or the net touches no port.
fn nodeOf(run_arena: Allocator, loaded: *const Loaded, extracted: *const Extracted, circuit: *const noise.Circuit, name: StrId, why: *[]const u8) RowError!u32 {
    const text = loaded.strings.resolve(name);
    const net = extracted.ports.netOf(name) orelse {
        why.* = try std.fmt.allocPrint(run_arena, "substrate_noise: \"{s}\" labels no one net{s}", .{ text, if (extracted.ports.netsOf(name).len == 0) try unplaced.clause(run_arena, loaded, text) else "" });
        return error.Refused;
    };
    return circuit.nodeOf(@backingInt(net)) orelse {
        why.* = try std.fmt.allocPrint(run_arena, "substrate_noise: net \"{s}\" touches no substrate port", .{text});
        return error.Refused;
    };
}

/// Row `row`'s victims' worst noise, and its CSV records into `csv`.
fn rowAnswer(scratch: Allocator, run_arena: Allocator, loaded: *const Loaded, extracted: *const Extracted, solved: *const sub.Solved, circuit: *const noise.Circuit, row: u32, csv: ?*std.Io.Writer, why: *[]const u8) RowError!Answer {
    const t = &loaded.deck.erc.tables.substrate_noise;
    const r = t.rowOf(row);
    assert(r.current.len == r.aggressor.len and r.frequency.len > 0);
    const drive = try scratch.alloc(u32, r.aggressor.len);
    defer scratch.free(drive);
    for (r.aggressor, drive) |name, *d| d.* = try nodeOf(run_arena, loaded, extracted, circuit, name, why);
    const victim = try scratch.alloc(u32, r.victim.len);
    defer scratch.free(victim);
    for (r.victim, victim) |name, *v| v.* = try nodeOf(run_arena, loaded, extracted, circuit, name, why);
    var quiet: std.ArrayList(u32) = .empty;
    defer quiet.deinit(scratch);
    for (r.quiet) |name| {
        const net = extracted.ports.netOf(name) orelse {
            // A quiet net the deck lists and the layout lacks holds nothing;
            // one whose label missed its shape would hold a node.
            if (extracted.ports.netsOf(name).len == 0 and unplaced.labelOf(loaded, loaded.strings.resolve(name)) != null) _ = try nodeOf(run_arena, loaded, extracted, circuit, name, why);
            continue;
        };
        if (circuit.nodeOf(@backingInt(net))) |node| try quiet.append(scratch, node);
    }
    const nodes = circuit.nodeCount();
    var z: std.ArrayList(Complex) = .empty;
    defer z.deinit(scratch);
    const volts = try scratch.alloc(Complex, nodes);
    defer scratch.free(volts);
    const net = try run_arena.alloc(u32, victim.len);
    for (victim, net) |node, *out| out.* = circuit.nets.items[netNode(circuit, node)];
    const worst = try run_arena.alloc(f64, victim.len);
    @memset(worst, 0.0);
    var peak: f64 = -1.0;
    var peak_mhz: f64 = 0.0;
    const rule = loaded.strings.resolve(t.head.rule.items[row]);
    for (r.frequency) |mhz| {
        var singular: u32 = 0;
        noise.responseInto(scratch, solved, circuit, quiet.items, drive, 2.0 * std.math.pi * mhz * 1e6, &z, &singular) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.Singular => {
                why.* = try std.fmt.allocPrint(run_arena, "substrate_noise: at {d} MHz net \"{s}\" has no path to a quiet net or a grounded backside", .{ mhz, netName(loaded, extracted, circuit, singular) });
                return error.Refused;
            },
        };
        superpose(z.items, r.current, nodes, volts);
        for (victim, worst, r.victim) |node, *w, name| {
            const mv = volts[node].magnitude() * 1e3;
            if (mv > w.*) w.* = mv;
            if (mv > peak) {
                peak = mv;
                peak_mhz = mhz;
            }
            if (csv) |out| {
                try out.print("noise,{s},{d},{s},{e}\n", .{ rule, mhz, loaded.strings.resolve(name), mv });
                for (drive, r.aggressor, 0..) |_, a, k| {
                    const zk = z.items[k * nodes + node];
                    try out.print("transfer,{s},{d},{s},{s},{e},{d:.3}\n", .{ rule, mhz, loaded.strings.resolve(a), loaded.strings.resolve(name), zk.magnitude(), std.math.radiansToDegrees(std.math.atan2(zk.im, zk.re)) });
                }
            }
        }
    }
    if (csv) |out| try mapInto(scratch, solved, circuit, quiet.items, drive, r.current, peak_mhz, rule, out);
    return .{ .net = net, .worst_mv = worst };
}

/// `volts = Σ_k I_k · z[k]`, the currents in µA.
fn superpose(z: []const Complex, current: []const f64, nodes: usize, volts: []Complex) void {
    assert(z.len == current.len * nodes and volts.len == nodes);
    assert(current.len > 0);
    @memset(volts, .init(0.0, 0.0));
    for (current, 0..) |ua, k| {
        const amps = Complex.init(ua * 1e-6, 0.0);
        for (volts, z[k * nodes ..][0..nodes]) |*v, zk| v.* = v.add(zk.mul(amps));
    }
}

/// The top face's noise at `mhz` as `map` records.
fn mapInto(scratch: Allocator, solved: *const sub.Solved, circuit: *const noise.Circuit, quiet: []const u32, drive: []const u32, current: []const f64, mhz: f64, rule: []const u8, out: *std.Io.Writer) RowError!void {
    const nodes = circuit.nodeCount();
    var z: std.ArrayList(Complex) = .empty;
    defer z.deinit(scratch);
    var singular: u32 = 0;
    // The row solved at this frequency already: it cannot be singular now.
    noise.responseInto(scratch, solved, circuit, quiet, drive, 2.0 * std.math.pi * mhz * 1e6, &z, &singular) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Singular => unreachable,
    };
    const volts = try scratch.alloc(Complex, nodes);
    defer scratch.free(volts);
    superpose(z.items, current, nodes, volts);
    const xs = solved.lines.x.items;
    const ys = solved.lines.y.items;
    const face = try scratch.alloc(Complex, xs.len * ys.len);
    defer scratch.free(face);
    noise.faceInto(solved, circuit, volts, face);
    for (xs, 0..) |x, i| for (ys, 0..) |y, j| {
        try out.print("map,{s},{d},{d},{d},{e}\n", .{ rule, mhz, x, y, face[i * ys.len + j].magnitude() * 1e3 });
    };
    assert(face.len == xs.len * ys.len);
}

/// The net node a circuit node stands for: itself, or a junction's net.
fn netNode(circuit: *const noise.Circuit, node: u32) u32 {
    const nets = circuit.nets.items.len;
    assert(node < circuit.nodeCount());
    return if (node < nets) node else circuit.junction_net.items[node - nets];
}

/// A circuit node's net's label, or its number.
fn netName(loaded: *const Loaded, extracted: *const Extracted, circuit: *const noise.Circuit, node: u32) []const u8 {
    const net = circuit.nets.items[netNode(circuit, node)];
    const name = extracted.ports.nameOf(@fromBackingInt(net)) orelse return "(unlabelled)";
    assert(net < extracted.nets.netCount());
    return loaded.strings.resolve(name);
}
