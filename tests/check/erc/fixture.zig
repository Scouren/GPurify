//! A deck-and-layout fixture run through the engine's own path: the deck
//! parsed and compiled, the layout drawn in memory, layers derived, labels
//! bound, nets and devices extracted, and `erc.check` run as the engine
//! does after reading GDSII. The fixtures state what each run must report;
//! nothing here states an answer. Ported from
//! crates/check/tests/erc/fixture.rs (and the flat, ERC-only part of
//! tests/exhaustive/harness.rs).
//!
//! Everything a fixture holds lives in the caller's arena.
//!
//! Contents:
//! - `pub const Shape = struct`, `pub const Text = struct`, `pub const Row = struct`, `pub const Found = struct`, `pub const Prop = struct`
//! - `pub const Layout = struct`, `rect(l, arena, layer, xlo, ylo, xhi, yhi) !void`, `polygon(l, arena, layer, points) !void`,
//!   `label(l, arena, layer, x, y, text) !void`, `transformed(l, arena, s: Symmetry, dx, dy) !Layout`
//! - `pub const Symmetry = struct { turns: u8, mirror: bool }`, `Symmetry.identity`, `apply(s, p: [2]i64) [2]i64`
//! - `pub const Want = enum { ran, skipped, refused }`, `pub const Finding = struct`, `pub const Expect = struct`
//! - `pub const Fixture = struct`, `transformed(f, arena, s: Symmetry, dx, dy) !Fixture`
//! - `pub const SimLoad = struct`, `pub const Built = struct`, `deinit`, `design`, `process`
//! - `pub fn build(arena: Allocator, f: *const Fixture, out: *Built) !void`, `pub fn placed(arena: Allocator, b: *Built, loads: []const SimLoad) !erc.TerminalCurrents`
//! - `pub const Ran = struct`, `pub fn run(arena: Allocator, f: *const Fixture) !Ran`
//! - `pub fn brokenInto(arena: Allocator, f: *const Fixture, ran: anyerror!Ran, out: *std.ArrayList([]const u8)) !void`
//! - `pub fn unusedInto(arena: Allocator, f: *const Fixture, ran: anyerror!Ran, out: *std.ArrayList([]const u8)) !void`
//! - `pub fn bodied(arena: Allocator, f: *const Fixture) !?Fixture`, `pub fn bodiedInto(arena: Allocator, f: *const Fixture, ran: anyerror!Ran, out: *std.ArrayList([]const u8)) !void`
//! - `pub fn checkAll(fixtures: []const Fixture) !void`
//! - `pub fn same(a: Measurement, b: Measurement) bool`

const std = @import("std");
const Allocator = std.mem.Allocator;
const testing = std.testing;
const geom = @import("geom");
const ingest = @import("ingest");
const check = @import("check");
const testgen = @import("testgen");
const paths = @import("paths");
const Bbox = geom.Bbox;
const StrTable = geom.StrTable;
const GeometryStore = geom.GeometryStore;
const report = check.report;
const Measurement = report.Measurement;
const Outcome = report.Outcome;
const topology = check.topology;
const erc = check.erc;

const gpa = testing.allocator;

/// One polygon on a deck layer name, counter-clockwise, in nanometres.
pub const Shape = struct { layer: []const u8, xs: []const i64, ys: []const i64 };

/// A text label naming the net under it.
pub const Text = struct { layer: []const u8, x: i64, y: i64, text: []const u8 };

/// A flat layout, its slices in the caller's arena.
pub const Layout = struct {
    shapes: std.ArrayList(Shape) = .empty,
    labels: std.ArrayList(Text) = .empty,

    pub fn rect(l: *Layout, arena: Allocator, layer: []const u8, xlo: i64, ylo: i64, xhi: i64, yhi: i64) !void {
        std.debug.assert(xlo < xhi and ylo < yhi);
        try l.polygon(arena, layer, &.{ .{ xlo, ylo }, .{ xhi, ylo }, .{ xhi, yhi }, .{ xlo, yhi } });
    }

    pub fn polygon(l: *Layout, arena: Allocator, layer: []const u8, points: []const [2]i64) !void {
        const xs = try arena.alloc(i64, points.len);
        const ys = try arena.alloc(i64, points.len);
        for (points, xs, ys) |p, *x, *y| {
            x.* = p[0];
            y.* = p[1];
        }
        try l.shapes.append(arena, .{ .layer = layer, .xs = xs, .ys = ys });
    }

    pub fn label(l: *Layout, arena: Allocator, layer: []const u8, x: i64, y: i64, text: []const u8) !void {
        try l.labels.append(arena, .{ .layer = layer, .x = x, .y = y, .text = text });
    }

    /// The layout under `s`, then moved by `(dx, dy)`; outlines stay
    /// counter-clockwise.
    pub fn transformed(l: *const Layout, arena: Allocator, s: Symmetry, dx: i64, dy: i64) !Layout {
        var out: Layout = .{};
        for (l.shapes.items) |sh| {
            const n = sh.xs.len;
            const xs = try arena.alloc(i64, n);
            const ys = try arena.alloc(i64, n);
            for (0..n) |i| {
                const from = if (s.mirror) n - 1 - i else i;
                const p = s.apply(.{ sh.xs[from], sh.ys[from] });
                xs[i] = p[0] + dx;
                ys[i] = p[1] + dy;
            }
            try out.shapes.append(arena, .{ .layer = sh.layer, .xs = xs, .ys = ys });
        }
        for (l.labels.items) |t| {
            const p = s.apply(.{ t.x, t.y });
            try out.labels.append(arena, .{ .layer = t.layer, .x = p[0] + dx, .y = p[1] + dy, .text = t.text });
        }
        return out;
    }
};

/// One of the eight symmetries of the square: counter-clockwise quarter
/// turns, then an optional mirror of x.
pub const Symmetry = struct {
    turns: u8,
    mirror: bool,

    pub const identity: Symmetry = .{ .turns = 0, .mirror = false };

    pub fn apply(s: Symmetry, p: [2]i64) [2]i64 {
        var x = p[0];
        var y = p[1];
        for (0..s.turns) |_| {
            const nx = -y;
            y = x;
            x = nx;
        }
        if (s.mirror) x = -x;
        return .{ x, y };
    }
};

/// What a rule's row must say.
pub const Want = enum { ran, skipped, refused };

/// One finding a rule must report: its measured value (exact for lengths,
/// areas and counts) and its marker in nanometres, either unpinned.
pub const Finding = struct {
    measured: ?Measurement = null,
    at: ?[2]i64 = null,
};

/// One claim about a rule's row: its outcome, exactly these findings in
/// any order, and (when stated) its examined count.
pub const Expect = struct {
    id: []const u8,
    outcome: Want = .ran,
    findings: []const Finding = &.{},
    examined: ?u64 = null,
};

/// One ERC run's inputs and what it must report.
pub const Fixture = struct {
    /// Unique and path-like.
    name: []const u8,
    /// The whole deck.
    deck: []const u8,
    layout: Layout = .{},
    /// Design intent for the intent-gated rules, spelled `intent_format`.
    intent: ?[]const u8 = null,
    intent_format: ingest.intent.Format = .json,
    /// Simulated terminal currents in place of the intent's budgets.
    currents: []const SimLoad = &.{},
    expect: []const Expect = &.{},

    /// The fixture under `s` and a translation; every pinned marker moves
    /// with it (a rule's numbers are invariant under these).
    pub fn transformed(f: *const Fixture, arena: Allocator, s: Symmetry, dx: i64, dy: i64) !Fixture {
        var out = f.*;
        out.name = try std.fmt.allocPrint(arena, "{s}/{s}{d}+({d},{d})", .{ f.name, if (s.mirror) "m" else "r", @as(u32, s.turns) * 90, dx, dy });
        out.layout = try f.layout.transformed(arena, s, dx, dy);
        const expect = try arena.dupe(Expect, f.expect);
        for (expect) |*e| {
            const findings = try arena.dupe(Finding, e.findings);
            for (findings) |*fd| if (fd.at) |at| {
                const p = s.apply(at);
                fd.at = .{ p[0] + dx, p[1] + dy };
            };
            e.findings = findings;
        }
        out.expect = expect;
        return out;
    }
};

/// One rule row of a run, names resolved.
pub const Row = struct { id: []const u8, outcome: Outcome, examined: u64 };

/// One finding of a run, names resolved, the marker in nanometres; its
/// layer's deck name and its limit.
/// `load`: the simulated instance loading it most, or empty; `fix` its fix
/// hint; `props` its named properties, in the order the rule added them.
pub const Found = struct { id: []const u8, measured: Measurement, at: [2]i64, layer: []const u8 = "", limit: ?Measurement = null, load: []const u8 = "", fix: ?Measurement = null, props: []const Prop = &.{} };

/// One named property of a finding.
pub const Prop = struct { name: []const u8, value: Measurement };

/// What a run produced, in the caller's arena.
pub const Ran = struct { rows: []const Row, findings: []const Found };

/// One simulated terminal current (catalog ERC-E14): on terminal
/// `terminal` of the device whose marker holds `at` (nm), `ua` µA drawn
/// (avg, EM average, RMS and peak alike), named `instance` in reports.
pub const SimLoad = struct { at: [2]i64, terminal: u8 = 0, ua: f64, instance: []const u8 = "x" };

/// A fixture's design built as the engine builds it, in `gpa` memory its
/// `deinit` frees (the intent and the compiled deck's slices in the
/// caller's arena).
pub const Built = struct {
    strings: StrTable = .empty,
    store: GeometryStore = .empty,
    provenance: ingest.Provenance = .{},
    /// Valid once `compiled`.
    cd: check.deck.compile.CompiledDeck = undefined,
    compiled: bool = false,
    nets: topology.NetTable = .{},
    devices: topology.DeviceTable = .{},
    ports: topology.PortTable = .{},
    intent: ?ingest.intent.DesignIntent = null,
    grid: geom.Grid = undefined,

    pub fn deinit(b: *Built) void {
        b.ports.deinit(gpa);
        b.devices.deinit(gpa);
        b.nets.deinit(gpa);
        if (b.compiled) b.cd.deinit(gpa);
        b.provenance.deinit(gpa);
        b.store.deinit(gpa);
        b.strings.deinit(gpa);
    }

    pub fn design(b: *const Built) erc.Design {
        return .{ .store = &b.store, .nets = &b.nets, .devices = &b.devices };
    }

    pub fn process(b: *const Built) erc.power_grid.Process {
        return .{ .grid = b.grid, .stack = &b.cd.deck.stack, .connectivity = &b.cd.deck.connectivity };
    }
};

/// The conductor layer `bodied` draws bodies on.
const body_layer = "zz_body";

/// Builds a fixture's design into `out` (`.{}` on entry; `deinit` it even
/// on error). A stage that refuses the inputs is an error, its cause printed.
pub fn build(arena: Allocator, f: *const Fixture, out: *Built) !void {
    out.grid = try geom.Grid.init(1000);
    const grid = out.grid;
    const strings = &out.strings;
    var diag: check.deck.compile.Diag = .{};
    const parsed = ingest.deck.parseDeck(arena, gpa, f.deck, grid, strings, &diag.deck) catch |e| {
        for (diag.deck.diagnostics) |d| std.debug.print("{s}: deck: {s}\n", .{ f.name, d.message });
        if (diag.deck.malformed.len > 0) std.debug.print("{s}: deck: {s}\n", .{ f.name, diag.deck.malformed });
        return e;
    };
    var lb = testgen.shapes.LayoutBuilder.init(@intCast(parsed.layers.len()));
    defer lb.deinit(gpa);
    for (f.layout.shapes.items) |sh| {
        const id = parsed.layers.id(strings, sh.layer) orelse {
            std.debug.print("{s}: layout: {s} is not a deck layer\n", .{ f.name, sh.layer });
            return error.UnknownLayer;
        };
        _ = try lb.push(gpa, @backingInt(id), sh.xs, sh.ys);
    }
    var ids: testgen.shapes.Ids = .{};
    defer ids.deinit(gpa);
    try lb.finish(gpa, &out.store, &ids);
    for (f.layout.labels.items) |t| {
        const id = parsed.layers.id(strings, t.layer) orelse {
            std.debug.print("{s}: layout: {s} is not a deck layer\n", .{ f.name, t.layer });
            return error.UnknownLayer;
        };
        try out.provenance.placeLabel(gpa, .{ .x = t.x, .y = t.y, .layer = id, .name = try strings.intern(gpa, t.text) });
    }
    try ingest.layout.deriveLayersInto(gpa, &out.store, &parsed.layers, &out.provenance, strings, &.{});
    try ingest.resolveLabels(gpa, &out.provenance, &out.store, &parsed.connectivity);
    if (out.provenance.unplaced.items.len > 0) {
        std.debug.print("{s}: a label on no shape\n", .{f.name});
        return error.Unplaced;
    }
    var intent_diag: ingest.intent.Diagnostic = .{};
    out.intent = if (f.intent) |text| (switch (f.intent_format) {
        .json => ingest.intent.parseIntent(arena, gpa, text, strings, &intent_diag),
        .upf => ingest.upf.parseUpf(arena, gpa, text, strings, &intent_diag),
        .cpf => ingest.cpf.parseCpf(arena, gpa, text, strings, &intent_diag),
    }) catch |e| {
        std.debug.print("{s}: intent: {t} {s}\n", .{ f.name, e, intent_diag.text() });
        return e;
    } else null;
    _ = try strings.intern(gpa, erc.check_.budget_unused_id);
    out.cd = check.deck.compile.fromDeck(gpa, parsed, grid, strings, &diag) catch |e| {
        std.debug.print("{s}: compile: {t} rule {s} param {s} {s}\n", .{ f.name, e, if (@backingInt(diag.rule.rule) != std.math.maxInt(u32)) strings.resolve(diag.rule.rule) else "?", diag.rule.param, diag.rule.why });
        return e;
    };
    out.compiled = true;

    var channel_diag: topology.channel.ChannelDiagnostic = undefined;
    try topology.refuseConductingChannels(gpa, &out.store, &out.cd.deck.connectivity, &out.cd.deck.devices, &channel_diag);
    try topology.extractNetsInto(gpa, gpa, &out.store, &out.cd.deck.connectivity, &out.nets);
    try topology.recogniseInto(gpa, gpa, &out.store, &out.nets, &out.cd.deck.devices, &out.devices);
    try topology.bindPortsInto(gpa, &out.nets, out.provenance.labels(), &out.ports);
    if (out.intent != null and out.ports.shortedNet() != null) {
        std.debug.print("{s}: erc: one net carries two labels\n", .{f.name});
        return error.ShortedLabels;
    }
}

/// `loads` placed on `b`'s devices, ascending by net then device, in
/// `arena`: what LVS hands ERC (gpurify/currents.zig), without the LVS.
pub fn placed(arena: Allocator, b: *Built, loads: []const SimLoad) !erc.TerminalCurrents {
    const Placed = struct { net: topology.NetId, device: topology.DeviceId, ua: f64, name: report.Load };
    const rows = try arena.alloc(Placed, loads.len);
    for (rows, loads) |*r, l| {
        const device: u32 = for (0..b.devices.len()) |d| {
            const box = b.store.polyBbox(b.devices.marker.items[d]);
            if (box.xlo <= l.at[0] and l.at[0] <= box.xhi and box.ylo <= l.at[1] and l.at[1] <= box.yhi) break @intCast(d);
        } else return error.NoDeviceThere;
        r.* = .{
            .net = b.devices.terminalsOf(@fromBackingInt(device)).nets[l.terminal],
            .device = @fromBackingInt(device),
            .ua = l.ua,
            .name = .{ .instance = try b.strings.intern(gpa, l.instance), .terminal = try b.strings.intern(gpa, "t") },
        };
    }
    std.mem.sort(Placed, rows, {}, struct {
        fn less(_: void, x: Placed, y: Placed) bool {
            if (x.net != y.net) return @backingInt(x.net) < @backingInt(y.net);
            return @backingInt(x.device) < @backingInt(y.device);
        }
    }.less);
    const net = try arena.alloc(topology.NetId, rows.len);
    const device = try arena.alloc(topology.DeviceId, rows.len);
    const ua = try arena.alloc(f64, rows.len);
    const name = try arena.alloc(report.Load, rows.len);
    for (rows, net, device, ua, name) |r, *n, *d, *u, *m| {
        n.* = r.net;
        d.* = r.device;
        u.* = r.ua;
        m.* = r.name;
    }
    return .{ .net = net, .device = device, .avg = ua, .em = ua, .rms = ua, .peak = ua, .name = name };
}

/// Runs a fixture's ERC rows in memory. A stage that refuses the inputs
/// is an error, its cause printed.
pub fn run(arena: Allocator, f: *const Fixture) !Ran {
    var b: Built = .{};
    defer b.deinit();
    try build(arena, f, &b);
    const store = &b.store;
    const cd = &b.cd;
    const strings = &b.strings;
    const intent = b.intent;
    // The deck's `boundary`, as the engine reads it; else every drawn layer.
    var die = Bbox.empty;
    if (cd.deck.boundary) |bd| if (@backingInt(bd) < store.layerCount()) {
        for (store.layerBboxes(bd)) |box| die = die.merge(box);
    };
    if (die.isEmpty()) {
        die = Bbox.empty;
        for (0..store.layerCount()) |l| {
            const layer: geom.LayerId = @fromBackingInt(@as(u16, @intCast(l)));
            if (cd.deck.layers.isDerived(layer)) continue;
            for (store.layerBboxes(layer)) |box| die = die.merge(box);
        }
    }
    const temperature = (if (intent) |i| i.temperature else null) orelse cd.deck.temperature;
    const currents = if (f.currents.len > 0) try placed(arena, &b, f.currents) else null;
    var out: report.Violations = .{};
    defer out.deinit(gpa);
    var runs: std.ArrayList(report.RuleRun) = .empty;
    defer runs.deinit(gpa);
    try erc.check(gpa, gpa, &cd.erc, .{
        .design = b.design(),
        .ports = &b.ports,
        .intent = if (b.intent) |*i| i else null,
        .process = b.process(),
        .die = die,
        .temperature = temperature,
        .strings = strings,
        .currents = if (currents) |*c| c else null,
    }, &out, &runs);

    const rows = try arena.alloc(Row, runs.items.len);
    for (rows, runs.items) |*r, rr| r.* = .{ .id = try arena.dupe(u8, strings.resolve(rr.rule)), .outcome = rr.outcome, .examined = rr.examined };
    const found = try arena.alloc(Found, out.len());
    for (found, 0..) |*fd, i| {
        const v = out.get(@intCast(i));
        const load = if (out.loadOf(@intCast(i))) |l| try arena.dupe(u8, strings.resolve(l.instance)) else "";
        var props: std.ArrayList(Prop) = .empty;
        for (out.prop_row.items, out.props.items) |r, p| if (r == i) try props.append(arena, .{ .name = try arena.dupe(u8, strings.resolve(p.name)), .value = p.value });
        fd.* = .{ .id = try arena.dupe(u8, strings.resolve(v.rule)), .measured = v.measured, .at = .{ v.at.x, v.at.y }, .layer = if (@backingInt(v.layer) < cd.deck.layers.len()) try arena.dupe(u8, strings.resolve(cd.deck.layers.name(v.layer))) else "", .limit = v.limit, .load = load, .fix = out.fixOf(@intCast(i)), .props = props.items };
    }
    return .{ .rows = rows, .findings = found };
}

/// Two measurements agree: exactly for lengths, areas and counts, to a
/// relative 1e-9 for the floating kinds.
pub fn same(a: Measurement, b: Measurement) bool {
    if (a.kind != b.kind) return false;
    switch (a.kind) {
        .length, .area, .count => return a.raw == b.raw,
        .ratio, .voltage, .current, .resistance => {},
    }
    const x = a.float();
    const y = b.float();
    return @abs(x - y) <= 1e-9 * @max(@abs(x), @abs(y), 1e-30);
}

/// Appends every claim of `f` its run `ran_in` breaks (or the run's error).
pub fn brokenInto(arena: Allocator, f: *const Fixture, ran_in: anyerror!Ran, out: *std.ArrayList([]const u8)) !void {
    const ran = ran_in catch |e| {
        try out.append(arena, try std.fmt.allocPrint(arena, "the run did not complete: {t}", .{e}));
        return;
    };
    for (f.expect) |e| {
        var hits: u32 = 0;
        var row: Row = undefined;
        for (ran.rows) |r| if (std.mem.eql(u8, r.id, e.id)) {
            hits += 1;
            row = r;
        };
        if (hits != 1) {
            try out.append(arena, try std.fmt.allocPrint(arena, "{s}: {d} rows", .{ e.id, hits }));
            continue;
        }
        const ok = switch (e.outcome) {
            .ran => row.outcome == .ran,
            .skipped => row.outcome == .skipped,
            .refused => row.outcome == .refused,
        };
        if (!ok) try out.append(arena, try std.fmt.allocPrint(arena, "{s}: outcome {any}, want {t}", .{ e.id, row.outcome, e.outcome }));
        if (e.examined) |want| if (want != row.examined) try out.append(arena, try std.fmt.allocPrint(arena, "{s}: examined {d}, want {d}", .{ e.id, row.examined, want }));
        var actual: std.ArrayList(Found) = .empty;
        for (ran.findings) |fd| if (std.mem.eql(u8, fd.id, e.id)) try actual.append(arena, fd);
        if (actual.items.len != e.findings.len) {
            try out.append(arena, try std.fmt.allocPrint(arena, "{s}: {d} findings, want {d}: {any}", .{ e.id, actual.items.len, e.findings.len, actual.items }));
            continue;
        }
        // Greedy one-to-one pairing; findings are few per rule.
        for (e.findings) |want| {
            const at = for (actual.items, 0..) |fd, k| {
                if (want.measured) |m| if (!same(m, fd.measured)) continue;
                if (want.at) |p| if (p[0] != fd.at[0] or p[1] != fd.at[1]) continue;
                break k;
            } else null;
            if (at) |k| {
                _ = actual.swapRemove(k);
            } else try out.append(arena, try std.fmt.allocPrint(arena, "{s}: no finding {any} among {any}", .{ e.id, want, actual.items }));
        }
    }
}

/// Appends whether `f`'s report, `ran_in`, changes when its deck declares
/// layers nothing reads (testgen's unused_layers.zig).
pub fn unusedInto(arena: Allocator, f: *const Fixture, ran_in: anyerror!Ran, out: *std.ArrayList([]const u8)) !void {
    const ran = ran_in catch return; // `brokenInto` says so
    for (testgen.unused_layers.countsFor(f.name, paths.slow_tests)) |count| {
        var padded = f.*;
        padded.deck = try testgen.unused_layers.padded(arena, f.deck, count);
        testing.expectEqualDeep(@as(anyerror!Ran, ran), run(arena, &padded)) catch {
            try out.append(arena, try std.fmt.allocPrint(arena, "{d} layers nothing reads change the report", .{count}));
        };
    }
}

/// `f` with a body under each two-terminal resistor its deck recognises: a
/// third terminal on a net of its own, drawn over each marker on a layer
/// nothing else is on. Null when the deck has no such row or no conductors
/// to list it with, or the layout no marker of one.
pub fn bodied(arena: Allocator, f: *const Fixture) !?Fixture {
    var deck: std.ArrayList(u8) = .empty;
    var markers: std.ArrayList([]const u8) = .empty;
    var listed = false;
    var lines = std.mem.splitScalar(u8, f.deck, '\n');
    while (lines.next()) |line| {
        var at: usize = line.len;
        if (std.mem.startsWith(u8, line, "device resistor ")) {
            const open = std.mem.indexOf(u8, line, "terminals [").? + "terminals [".len;
            const close = std.mem.indexOfScalarPos(u8, line, open, ']').?;
            if (std.mem.count(u8, line[open..close], ",") == 1) {
                var words = std.mem.tokenizeScalar(u8, line["device resistor ".len..], ' ');
                try markers.append(arena, words.next().?);
                at = close;
            }
        } else if (!listed and std.mem.startsWith(u8, line, "connect conductors [")) {
            at = std.mem.indexOfScalar(u8, line, ']').?;
            listed = true;
        }
        try deck.appendSlice(arena, line[0..at]);
        if (at < line.len) try deck.appendSlice(arena, ", " ++ body_layer);
        try deck.appendSlice(arena, line[at..]);
        try deck.append(arena, '\n');
        // Numbered by name, last, so no other layer's id moves.
        if (std.mem.startsWith(u8, line, "grid ")) try deck.appendSlice(arena, "layer " ++ body_layer ++ " = gds(251, 7)\n");
    }
    // A grid solve refuses a conductor of no stated resistance.
    if (std.mem.indexOf(u8, f.deck, "\npex ") != null) {
        if (deck.items[deck.items.len - 1] != '\n') try deck.append(arena, '\n');
        try deck.appendSlice(arena, "pex " ++ body_layer ++ " thickness 100nm height 1nm sheet 1000ohm dielectric 3.9 area_cap 1aF/um2 fringe_cap 1aF/um");
        if (std.mem.startsWith(u8, f.deck, "temperature ") or std.mem.indexOf(u8, f.deck, "\ntemperature ") != null) try deck.appendSlice(arena, " tc1 0/K tc2 0/K2");
        try deck.append(arena, '\n');
    }
    var out = f.*;
    out.deck = deck.items;
    out.layout.shapes = try f.layout.shapes.clone(arena);
    for (f.layout.shapes.items) |sh| for (markers.items) |m| if (std.mem.eql(u8, sh.layer, m)) {
        try out.layout.shapes.append(arena, .{ .layer = body_layer, .xs = sh.xs, .ys = sh.ys });
    };
    const drawn = out.layout.shapes.items.len > f.layout.shapes.items.len;
    return if (listed and drawn) out else null;
}

/// Appends whether `f`'s findings, `ran_in`'s, change when its resistors
/// have a body: it conducts to neither end, so only the body's own net can
/// say more, and what it says lies on `body_layer`.
pub fn bodiedInto(arena: Allocator, f: *const Fixture, ran_in: anyerror!Ran, out: *std.ArrayList([]const u8)) !void {
    const ran = ran_in catch return; // `brokenInto` says so
    const with = (try bodied(arena, f)) orelse return;
    const again = run(arena, &with) catch |e| {
        try out.append(arena, try std.fmt.allocPrint(arena, "with bodies the run did not complete: {t}", .{e}));
        return;
    };
    var others: std.ArrayList(Found) = .empty;
    for (again.findings) |fd| if (!std.mem.eql(u8, fd.layer, body_layer)) try others.append(arena, fd);
    testing.expectEqualDeep(ran.findings, @as([]const Found, others.items)) catch {
        try out.append(arena, "a body under its resistors changes the findings");
    };
    for (ran.rows, again.rows) |a, b| if (std.meta.activeTag(a.outcome) != std.meta.activeTag(b.outcome)) {
        try out.append(arena, try std.fmt.allocPrint(arena, "a body under its resistors changes the outcome of {s}", .{a.id}));
    };
}

/// Runs every fixture, again with unused layers in its deck, and again with
/// a body under its resistors; fails with every broken claim printed.
pub fn checkAll(fixtures: []const Fixture) !void {
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    for (fixtures, 0..) |a, i| for (fixtures[i + 1 ..]) |b| if (std.mem.eql(u8, a.name, b.name)) {
        std.debug.print("fixture name {s} repeats\n", .{a.name});
        return error.DuplicateFixture;
    };
    var failed: u32 = 0;
    for (fixtures) |*f| {
        var broken: std.ArrayList([]const u8) = .empty;
        const ran = run(arena, f);
        try brokenInto(arena, f, ran, &broken);
        try unusedInto(arena, f, ran, &broken);
        try bodiedInto(arena, f, ran, &broken);
        if (broken.items.len == 0) continue;
        failed += 1;
        std.debug.print("{s}:", .{f.name});
        for (broken.items) |b| std.debug.print(" {s};", .{b});
        std.debug.print("\n", .{});
    }
    if (failed > 0) {
        std.debug.print("{d} of {d} fixtures broke a claim\n", .{ failed, fixtures.len });
        return error.TestUnexpectedResult;
    }
}
