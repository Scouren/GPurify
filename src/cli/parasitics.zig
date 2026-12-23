//! The parasitic formats on the command line: a run's network → `--format
//! spef|dspf|spice` on standard output, and with `-o FILE` each process
//! corner as its own file, `FILE.<corner>` (P21: a corner is one physical
//! state). Moved from main.zig (`writeNetlist`, `build`, `writerRefusal`);
//! the per-corner SPEF and DSPF files and `--triplet` are new.
//!
//! Standard output: SPEF with process corners writes every value as a
//! `min:typ:max` triplet, the envelope over the nominal and every corner,
//! or with `--triplet MIN,TYP,MAX` those three corners' own values (the
//! IEEE 1481 reading; `nominal` names the nominal stack); DSPF and SPICE
//! write the nominal stack. Each corner file holds that corner's network
//! alone, every value from its own stack, temperature and geometry, with
//! its name, temperature and notes in the header.
//!
//! `--format gpdb` writes the nominal network and every corner's into one
//! binary database (P40, export/gpdb.zig) on standard output.
//!
//! After `--hierarchy hierarchical` (P35) standard output holds the
//! hierarchical netlist (export/hier_spef.zig, hier_netlist.zig): SPEF a
//! document per cell master then the top's, DSPF and SPICE a `.subckt`
//! per master and the top's with its instance calls; `-o FILE` adds the
//! same run's flat netlist as `FILE.flat`, and the corner files are flat.
//! A SPEF reader takes one document a file, so `-o FILE` writes each
//! master's to `FILE.cell.<master>` and the top's alone goes to standard
//! output. A design with a device no master can hold once is written flat.
//!
//! With the deck's `pex_reduce pi` (P32), SPEF writes each net a device
//! terminal sits on as an `*R_NET` (export/rnet.zig), its loads the
//! terminals under the names DSPF gives them.
//!
//! Contents:
//! - `pub const Failure = error{ Reported, OutOfMemory, WriteFailed }`
//! - `pub const Request = struct { io, dir, format, output, triplet, inputs, tool_version }`
//! - `pub const Ran = struct { loaded, extracted, outputs }`
//! - `pub fn write(arena: Allocator, r: Request, ran: Ran, text: *std.Io.Writer, err: *std.Io.Writer) Failure!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const Writer = std.Io.Writer;
const gpurify = @import("gpurify");
const ex = @import("gpurify").@"export";
const ParasiticNetwork = gpurify.foreign.ParasiticNetwork;
const NodeId = gpurify.foreign.NodeId;
const args = @import("args.zig");

/// `Reported`: the error is already on stderr.
pub const Failure = error{ Reported, OutOfMemory, WriteFailed };

/// What the command line asked of the write, and where files go.
pub const Request = struct {
    io: std.Io,
    dir: std.Io.Dir,
    /// `spef`, `dspf` or `spice`.
    format: args.Format,
    /// `-o FILE`: each corner to `FILE.<corner>`.
    output: ?[]const u8,
    /// `--triplet`: the corners of SPEF's three slots.
    triplet: ?[3][]const u8,
    inputs: gpurify.Inputs,
    tool_version: []const u8,
};

/// The run the network came from.
pub const Ran = struct { loaded: *const gpurify.Loaded, extracted: *const gpurify.Extracted, outputs: *const gpurify.Outputs };

/// Writes the nominal network (SPEF: the triplet when there are corners)
/// to `text`; with `-o`, each corner to `FILE.<corner>`, and the deck's
/// sensitivities to `FILE.sensitivity.spef` (SPEF with `*SC`) and
/// `FILE.sensitivity.tsv` (the table). A refusal goes to `err` as one
/// `error:` line and returns `Reported`; each file written goes there as
/// `wrote <path>: <what>`.
pub fn write(arena: Allocator, r: Request, ran: Ran, text: *Writer, err: *Writer) Failure!void {
    assert(r.format == .spef or r.format == .dspf or r.format == .spice or r.format == .gpdb);
    if (r.triplet != null) assert(r.format == .spef);
    const o = ran.outputs;
    // An empty netlist would read as a design with no parasitics.
    const network = if (o.parasitics) |*n| n else return fail(err, "--format {t} asked for a parasitic network, but extraction produced none, and an empty netlist would read as a design with no parasitics", .{r.format});
    const strings = &ran.loaded.strings;
    if (r.format == .gpdb) return writeDatabase(arena, ran, network, text);
    const reference: ?[]const u8 = if (r.inputs.reference.len > 0) r.inputs.reference[0] else null;
    // The nominal file says which engine gave each net's capacitance, and
    // which layer's process table was read off its grid.
    const head: ex.Header = .{ .tool_version = r.tool_version, .deck_path = r.inputs.deck, .layout_path = r.inputs.layout, .reference_path = reference, .notes = try std.mem.concat(arena, []const u8, &.{ o.engine_notes, o.pex_notes, o.left_out }) };
    if (r.format != .spef and reference == null) try err.writeAll("warning: no --reference, so devices are named by layout index and pins come in label order: this netlist cannot be back-annotated\n");
    if (r.format == .dspf or r.format == .spice) try warnTied(ran, err);
    var diag: ex.Diagnostic = .{};
    var s: ex.subckt.Subckt = .{};
    // SPEF's port nodes, shared by every corner (they share the nodes).
    const pins = try arena.alloc(NodeId, ran.extracted.nets.netCount());
    gpurify.subckt_build.pinNodesInto(arena, ran.loaded, ran.extracted, o, network, pins) catch |e| switch (e) {
        error.Refused => return fail(err, "--format {t}: a label's layer is not valid geometry, so no port node can be placed on it", .{r.format}),
        error.OutOfMemory => return error.OutOfMemory,
    };
    // SPEF names the nets as DSPF and SPICE do, but needs no match.
    var nets: ex.spef.Nets = .{ .ports = &ran.extracted.ports, .strings = strings, .pin_node = pins };
    if (r.format == .spef) {
        var why: []const u8 = "";
        gpurify.subckt_build.buildAnywayInto(arena, ran.loaded, ran.extracted, o, true, r.inputs.layout, network, &s, &why) catch |e| switch (e) {
            error.Refused => return fail(err, "--format spef: {s}", .{why}),
            error.OutOfMemory => return error.OutOfMemory,
        };
        nets.subckt = &s;
        // A reference's pin may be paired with a net no label is on.
        for (pins, s.pin_node.items) |*pin, port| if (pin.* == .ground) {
            pin.* = port;
        };
    }
    var cards: gpurify.hier_pex.cards.Cards = .{};
    if (try placedByCell(arena, ran, &cards, err)) {
        const hp = &o.pex_hier.?;
        if (r.triplet != null) return fail(err, "--triplet writes the flat SPEF's slots, and --hierarchy hierarchical writes a hierarchical one; drop one of them", .{});
        try writeHier(arena, r, ran, hp, &cards, &head, text, err);
        // The flat network of the same run beside it.
        if (r.output) |file| {
            var bytes: Writer.Allocating = .init(arena);
            var state = head;
            state.temperature_k = if (ran.loaded.deck.deck.temperature) |t| t.raw else null;
            try writeOne(arena, r, ran, network, "nominal", &state, &s, &nets, &bytes.writer, err);
            const path = try std.fmt.allocPrint(arena, "{s}.flat", .{file});
            r.dir.writeFile(r.io, .{ .sub_path = path, .data = bytes.written() }) catch |e| return fail(err, "{s}: {t}", .{ path, e });
            try err.print("wrote {s}: the flat network\n", .{path});
        }
    } else switch (r.format) {
        .spef => if (r.triplet) |names| {
            var slots: [3]*const ParasiticNetwork = undefined;
            for (names, &slots) |name, *slot| slot.* = networkNamed(ran, name) orelse
                return fail(err, "--triplet names corner {s}, and the deck states no corner of that name; nominal names the nominal stack", .{name});
            try refusal(err, r.format, ex.spef.writeSpefTriplet(text, arena, slots, names, nets, &head, &diag), &diag);
        } else if (ran.loaded.deck.deck.pex_models.reduction.pi) {
            // The deck refuses `pi` beside corners and sensitivities.
            assert(o.corners.items.len == 0 and o.variations.items.len == 0);
            try writeReduced(arena, r, ran, network, &s, &nets, &head, text, err);
        } else {
            const corners = try arena.alloc(*const ParasiticNetwork, o.corners.items.len);
            for (o.corners.items, corners) |*c, *p| p.* = &c.network;
            try refusal(err, r.format, ex.spef.writeSpefCorners(text, arena, network, corners, nets, &head, &diag), &diag);
        },
        .dspf, .spice => {
            var state = head;
            state.temperature_k = if (ran.loaded.deck.deck.temperature) |t| t.raw else null;
            try writeOne(arena, r, ran, network, "nominal", &state, &s, &nets, text, err);
        },
        .text, .json, .gpdb, .rail => unreachable, // asserted above; gpdb returned
    }
    const file = r.output orelse return;
    for (o.corners.items) |*c| {
        const corner = strings.resolve(c.name);
        var state = head;
        state.corner = corner;
        state.temperature_k = c.temperature_k;
        state.notes = c.notes;
        var bytes: Writer.Allocating = .init(arena);
        try writeOne(arena, r, ran, &c.network, corner, &state, &s, &nets, &bytes.writer, err);
        const path = try std.fmt.allocPrint(arena, "{s}.{s}", .{ file, corner });
        r.dir.writeFile(r.io, .{ .sub_path = path, .data = bytes.written() }) catch |e| return fail(err, "{s}: {t}", .{ path, e });
        try err.print("wrote {s}: corner {s}\n", .{ path, corner });
    }
    if (o.variations.items.len > 0) try writeSensitivities(arena, r, ran, network, &head, &nets, file, err);
}

// ---- private ----

/// How many transistors' cards tie their bulk to the source because the
/// deck recognises them without one (check's topology/card.zig `Tied`): the
/// netlist names their models.
fn warnTied(ran: Ran, err: *Writer) Writer.Error!void {
    const devices = &ran.extracted.devices;
    var count: usize = 0;
    for (devices.kind.items, 0..) |kind, d| {
        const terminals = devices.terminalsOf(@fromBackingInt(@intCast(d))).nets.len;
        count += @intFromBool(ex.subckt.cardNodes(kind, terminals) != terminals);
    }
    assert(count <= devices.len());
    if (count > 0) try err.print("warning: bulk not in the deck's device line: tied to the source on {d} of {d} devices\n", .{ count, devices.len() });
}

/// Whether the run writes the hierarchical netlist, its devices then in
/// `cards`. Not when a device fits no cell master (hier_pex/cards.zig):
/// the run's flat network holds it, so that is written and `err` says why.
fn placedByCell(arena: Allocator, ran: Ran, cards: *gpurify.hier_pex.cards.Cards, err: *Writer) Failure!bool {
    if (ran.outputs.pex_hier == null) return false;
    var why: []const u8 = "";
    gpurify.hier_pex.cards.cardsInto(arena, ran.loaded, ran.extracted, ran.outputs, cards, &why) catch |e| switch (e) {
        error.Refused => {
            assert(why.len > 0);
            try err.print("note: hierarchy: the netlist is flat: {s}\n", .{why});
            return false;
        },
        error.OutOfMemory => return error.OutOfMemory,
    };
    return true;
}

/// The hierarchical netlist (export hier_spef.zig, hier_netlist.zig) of a
/// `--hierarchy hierarchical` run to `w`, and under `-o` each master's
/// SPEF to its own file.
fn writeHier(arena: Allocator, r: Request, ran: Ran, hp: *const gpurify.hier_pex.HierPex, cards: *const gpurify.hier_pex.cards.Cards, head: *const ex.Header, w: *Writer, err: *Writer) Failure!void {
    const o = ran.outputs;
    var plan: ex.hier_spef.Plan = .{};
    gpurify.hier_pex.planInto(arena, ran.loaded, ran.extracted, o, &plan) catch |e| switch (e) {
        error.Refused => return fail(err, "--format {t}: a label's layer is not valid geometry, so no port node can be placed on it", .{r.format}),
        error.OutOfMemory => return error.OutOfMemory,
    };
    var diag: ex.Diagnostic = .{};
    const ports = &ran.extracted.ports;
    switch (r.format) {
        .spef => {
            const flat = try arena.alloc(ParasiticNetwork, hp.top.len);
            flat[0] = o.parasitics.?;
            for (flat[1..], o.corners.items) |*n, *c| n.* = c.network;
            const file = r.output orelse {
                try err.print("note: hierarchy: {d} SPEF documents in one stream, which a SPEF reader refuses; -o FILE writes each cell's apart\n", .{hp.masters.len + 1});
                return refusal(err, .spef, ex.hier_spef.writeHierSpef(w, arena, hp, flat, &plan, cards, ports, head, &diag), &diag);
            };
            for (hp.masters, 0..) |*m, k| {
                if (std.mem.findScalar(u8, m.name, '/') != null) return fail(err, "cell {s}: its SPEF cannot be a file of that name", .{m.name});
                var bytes: Writer.Allocating = .init(arena);
                try refusal(err, .spef, ex.hier_spef.writeMasterSpef(&bytes.writer, arena, hp, &plan, cards, k, head, &diag), &diag);
                const path = try std.fmt.allocPrint(arena, "{s}.cell.{s}", .{ file, m.name });
                r.dir.writeFile(r.io, .{ .sub_path = path, .data = bytes.written() }) catch |e| return fail(err, "{s}: {t}", .{ path, e });
                try err.print("wrote {s}: cell {s}\n", .{ path, m.name });
            }
            try refusal(err, .spef, ex.hier_spef.writeTopSpef(w, arena, hp, flat, &plan, cards, ports, head, &diag), &diag);
        },
        .dspf, .spice => {
            const spelling: ex.network.Spelling = if (r.format == .dspf) .dspf else .spice;
            try refusal(err, r.format, ex.hier_netlist.writeHierNetlist(w, arena, hp, &plan, cards, spelling, head, &diag), &diag);
        },
        .text, .json, .gpdb, .rail => unreachable, // the caller's format
    }
}

/// `--triplet`'s name → its network: `nominal` or a deck corner; null for
/// a name the deck does not state.
fn networkNamed(ran: Ran, name: []const u8) ?*const ParasiticNetwork {
    if (std.mem.eql(u8, name, "nominal")) return &ran.outputs.parasitics.?;
    for (ran.outputs.corners.items) |*c| if (std.mem.eql(u8, ran.loaded.strings.resolve(c.name), name)) return &c.network;
    return null;
}

/// The deck's sensitivities to `file.sensitivity.spef` and
/// `file.sensitivity.tsv`, each parameter named `<layer>_<parameter>`.
fn writeSensitivities(arena: Allocator, r: Request, ran: Ran, nominal: *const ParasiticNetwork, head: *const ex.Header, nets: *const ex.spef.Nets, file: []const u8, err: *Writer) Failure!void {
    const variations = ran.outputs.variations.items;
    assert(variations.len > 0);
    const deck = &ran.loaded.deck.deck;
    const parameters = try arena.alloc(ex.spef.Parameter, variations.len);
    const ends = try arena.alloc([2]*const ParasiticNetwork, variations.len);
    for (variations, parameters, ends) |*v, *p, *e| {
        const layer = ran.loaded.strings.resolve(deck.layers.name(v.sensitivity.layer));
        p.* = .{ .name = try std.fmt.allocPrint(arena, "{s}_{t}", .{ layer, v.sensitivity.parameter }), .step = v.sensitivity.step };
        e.* = .{ &v.plus, &v.minus };
    }
    var diag: ex.Diagnostic = .{};
    const files = [2]struct { []const u8, []const u8 }{ .{ "spef", "sensitivity SPEF" }, .{ "tsv", "sensitivity table" } };
    for (files) |f| {
        var bytes: Writer.Allocating = .init(arena);
        const written = if (f[0][0] == 's')
            ex.spef.writeSpefSensitivity(&bytes.writer, arena, nominal, parameters, ends, nets.*, head, &diag)
        else
            ex.variation.writeTable(&bytes.writer, arena, nominal, parameters, ends, nets.*, &diag);
        try refusal(err, .spef, written, &diag);
        const path = try std.fmt.allocPrint(arena, "{s}.sensitivity.{s}", .{ file, f[0] });
        r.dir.writeFile(r.io, .{ .sub_path = path, .data = bytes.written() }) catch |e| return fail(err, "{s}: {t}", .{ path, e });
        try err.print("wrote {s}: {s}\n", .{ path, f[1] });
    }
}

/// One network in `r.format`, single-valued: SPEF over `nets`, whose nodes
/// every corner shares; DSPF and SPICE in the reference's terms (PEX-017)
/// through `s`, rebuilt for this network.
fn writeOne(arena: Allocator, r: Request, ran: Ran, network: *const ParasiticNetwork, corner: []const u8, head: *const ex.Header, s: *ex.subckt.Subckt, nets: *const ex.spef.Nets, w: *Writer, err: *Writer) Failure!void {
    var diag: ex.Diagnostic = .{};
    if (r.format == .spef) return refusal(err, .spef, ex.spef.writeSpef(w, arena, network, nets.*, head, &diag), &diag);
    var why: []const u8 = "";
    gpurify.subckt_build.buildInto(arena, ran.loaded, ran.extracted, ran.outputs, r.inputs.layout, network, s, &why) catch |e| switch (e) {
        error.Refused => return fail(err, "--format {t}: {s}", .{ r.format, why }),
        error.OutOfMemory => return error.OutOfMemory,
    };
    if (r.format == .dspf) return refusal(err, .dspf, ex.dspf.writeDspfSubckt(w, arena, network, s, head, &diag), &diag);
    try refusal(err, .spice, ex.netlist.writeSpice(w, arena, network, s, corner, head, &diag), &diag);
}

/// SPEF with the nets that reduce as `*R_NET`, their loads named through
/// `s`, built here for `network`.
fn writeReduced(arena: Allocator, r: Request, ran: Ran, network: *const ParasiticNetwork, s: *ex.subckt.Subckt, nets: *const ex.spef.Nets, head: *const ex.Header, w: *Writer, err: *Writer) Failure!void {
    var why: []const u8 = "";
    gpurify.subckt_build.buildInto(arena, ran.loaded, ran.extracted, ran.outputs, r.inputs.layout, network, s, &why) catch |e| switch (e) {
        error.Refused => return fail(err, "--format spef with pex_reduce pi names each load by its device: {s}", .{why}),
        error.OutOfMemory => return error.OutOfMemory,
    };
    var table: ex.rnet.Reduced = .{};
    try ex.rnet.reducedInto(arena, network, nets.pin_node, s, &table);
    var diag: ex.Diagnostic = .{};
    try refusal(err, .spef, ex.spef.writeSpefReduced(w, arena, network, .{ .table = &table, .subckt = s }, nets.*, head, &diag), &diag);
}

/// The nominal network and every corner's as one GPDB file (P40), each
/// net under its label (unlabelled: no name), the corners in deck order.
fn writeDatabase(arena: Allocator, ran: Ran, nominal: *const ParasiticNetwork, w: *Writer) Failure!void {
    const o = ran.outputs;
    const net_name = try arena.alloc(?[]const u8, ran.extracted.nets.netCount());
    for (net_name, 0..) |*name, n| name.* = if (ran.extracted.ports.nameOf(@fromBackingInt(@intCast(n)))) |id| ran.loaded.strings.resolve(id) else null;
    const entries = try arena.alloc(ex.gpdb.Entry, 1 + o.corners.items.len);
    const operating: ?f64 = if (ran.loaded.deck.deck.temperature) |t| t.raw else null;
    entries[0] = .{ .name = "nominal", .temperature_k = operating, .network = nominal };
    for (o.corners.items, entries[1..]) |*c, *e| e.* = .{ .name = ran.loaded.strings.resolve(c.name), .temperature_k = c.temperature_k, .network = &c.network };
    try ex.gpdb.write(w, net_name, entries, o.left_out);
}

/// A writer's refusal on stderr, naming what it refused.
fn refusal(err: *Writer, format: args.Format, written: ex.Error!void, diag: *const ex.Diagnostic) Failure!void {
    written catch |e| switch (e) {
        error.OutOfMemory, error.WriteFailed => |x| return x,
        else => return fail(err, "{t}: {t}: {s} net {d}", .{ format, e, diag.what, diag.net }),
    };
}

/// `error: <message>` on stderr; always `Reported`.
fn fail(err: *Writer, comptime fmt: []const u8, a: anytype) Failure {
    try err.print("error: " ++ fmt ++ "\n", a);
    return error.Reported;
}
