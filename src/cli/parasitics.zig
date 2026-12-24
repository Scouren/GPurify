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
//! No text is held in memory: a netlist's is several times the network it
//! spells. The nominal one is written twice, first to nowhere, which finds
//! every refusal of it before a file is touched or a byte is out, then to its
//! place. A corner's goes to its temporary file, renamed once whole.
//!
//! Contents:
//! - `pub const Failure = error{ Reported, OutOfMemory, WriteFailed }`
//! - `pub const Request = struct { io, dir, format, output, triplet, inputs, tool_version }`
//! - `pub const Ran = struct { loaded, extracted, outputs }`
//! - `pub const Text = struct`, `pub fn writeTo(t: *const Text, gpa: Allocator, w: *std.Io.Writer, err: *std.Io.Writer) Failure!void`
//! - `pub fn prepareInto(gpa: Allocator, arena: Allocator, r: Request, ran: Ran, text: *Text, err: *std.Io.Writer) Failure!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const Writer = std.Io.Writer;
const gpurify = @import("gpurify");
const ex = @import("gpurify").@"export";
const ParasiticNetwork = gpurify.foreign.ParasiticNetwork;
const NodeId = gpurify.foreign.NodeId;
const args = @import("args.zig");
const Replacement = @import("files.zig").Replacement;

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

/// One text of the run, borrowed from it and from the arena it was built
/// in: what to write, not the bytes.
pub const Text = struct {
    format: args.Format,
    form: Form,
    network: *const ParasiticNetwork,
    nets: ex.spef.Nets,
    /// The devices and names of DSPF, SPICE and a reduced SPEF.
    circuit: *const ex.subckt.Subckt,
    head: ex.Header,

    const Form = union(enum) {
        /// SPEF over the nominal network and these (none: its own values).
        corners: []const *const ParasiticNetwork,
        triplet: struct { slots: [3]*const ParasiticNetwork, names: [3][]const u8 },
        reduced: ex.rnet.Reduced,
        sensitivity: Variations,
        sensitivity_table: Variations,
        /// DSPF or SPICE of one corner.
        cards: []const u8,
        hier: Hier,
        database: struct { net_name: []const ?[]const u8, entries: []const ex.gpdb.Entry },
    };

    /// The text to `w`; a refusal goes to `err` as one `error:` line and
    /// returns `Reported`. `gpa` holds what the writing needs meanwhile.
    pub fn writeTo(t: *const Text, gpa: Allocator, w: *Writer, err: *Writer) Failure!void {
        var diag: ex.Diagnostic = .{};
        const spelling: ex.network.Spelling = if (t.format == .dspf) .dspf else .spice;
        const written: ex.Error!void = switch (t.form) {
            .corners => |corners| ex.spef.writeSpefCorners(w, gpa, t.network, corners, t.nets, &t.head, &diag),
            .triplet => |x| ex.spef.writeSpefTriplet(w, gpa, x.slots, x.names, t.nets, &t.head, &diag),
            .reduced => |*table| ex.spef.writeSpefReduced(w, gpa, t.network, .{ .table = table, .subckt = t.circuit }, t.nets, &t.head, &diag),
            .sensitivity => |v| ex.spef.writeSpefSensitivity(w, gpa, t.network, v.parameters, v.ends, t.nets, &t.head, &diag),
            .sensitivity_table => |v| ex.variation.writeTable(w, gpa, t.network, v.parameters, v.ends, t.nets, &diag),
            .cards => |corner| switch (spelling) {
                .dspf => ex.dspf.writeDspfSubckt(w, gpa, t.network, t.circuit, &t.head, &diag),
                .spice => ex.netlist.writeSpice(w, gpa, t.network, t.circuit, corner, &t.head, &diag),
            },
            .hier => |*h| if (t.format != .spef)
                ex.hier_netlist.writeHierNetlist(w, gpa, h.pex, h.plan, h.cards, spelling, &t.head, &diag)
            else switch (h.part) {
                .all => ex.hier_spef.writeHierSpef(w, gpa, h.pex, h.flat, h.plan, h.cards, h.ports, &t.head, &diag),
                .top => ex.hier_spef.writeTopSpef(w, gpa, h.pex, h.flat, h.plan, h.cards, h.ports, &t.head, &diag),
                .master => |k| ex.hier_spef.writeMasterSpef(w, gpa, h.pex, h.plan, h.cards, k, &t.head, &diag),
            },
            .database => |d| ex.gpdb.write(w, d.net_name, d.entries, t.head.notes),
        };
        written catch |e| switch (e) {
            error.OutOfMemory, error.WriteFailed => |x| return x,
            else => return fail(err, "{t}: {t}: {s} net {d}", .{ t.format, e, diag.what, diag.net }),
        };
    }

    /// The text to nowhere: `writeTo`'s refusals, and no byte out.
    fn check(t: *const Text, gpa: Allocator, err: *Writer) Failure!void {
        var buffer: [4096]u8 = undefined;
        var nowhere: Writer.Discarding = .init(&buffer);
        try t.writeTo(gpa, &nowhere.writer, err);
    }

    /// The text to the file `path`, whole or not there (files.zig), and
    /// `wrote <path>: <what>` to `err`.
    fn writeFile(t: *const Text, gpa: Allocator, r: Request, path: []const u8, what: []const u8, err: *Writer) Failure!void {
        const buffer = try gpa.alloc(u8, 64 * 1024);
        defer gpa.free(buffer);
        var file: Replacement = undefined;
        file.open(r.io, r.dir, path, buffer) catch |e| return fail(err, "{s}: {t}", .{ path, e });
        defer file.close();
        t.writeTo(gpa, &file.writer.interface, err) catch |e| switch (e) {
            error.WriteFailed => return fail(err, "{s}: {t}", .{ path, file.writer.err.? }),
            error.Reported, error.OutOfMemory => |x| return x,
        };
        file.commit() catch |e| return fail(err, "{s}: {t}", .{ path, e });
        try err.print("wrote {s}: {s}\n", .{ path, what });
    }
};

/// The deck's sensitivities, each with the network a step above and below.
const Variations = struct { parameters: []const ex.spef.Parameter, ends: []const [2]*const ParasiticNetwork };

/// A hierarchical run's documents, and which of them a text holds.
const Hier = struct {
    pex: *const gpurify.hier_pex.HierPex,
    plan: *const ex.hier_spef.Plan,
    cards: *const gpurify.hier_pex.cards.Cards,
    ports: @FieldType(ex.spef.Nets, "ports"),
    /// The nominal flat network, then each corner's.
    flat: []const ParasiticNetwork = &.{},
    part: union(enum) { all, top, master: usize } = .all,
};

/// Fills `text` with what standard output gets, the nominal network (SPEF:
/// the triplet when there are corners), every refusal of it made; with
/// `-o`, writes each corner to `FILE.<corner>`, and the deck's
/// sensitivities to `FILE.sensitivity.spef` (SPEF with `*SC`) and
/// `FILE.sensitivity.tsv` (the table). A refusal goes to `err` as one
/// `error:` line and returns `Reported`; each file written goes there as
/// `wrote <path>: <what>`. What `text` borrows lives in `arena`.
pub fn prepareInto(gpa: Allocator, arena: Allocator, r: Request, ran: Ran, text: *Text, err: *Writer) Failure!void {
    assert(r.format == .spef or r.format == .dspf or r.format == .spice or r.format == .gpdb);
    if (r.triplet != null) assert(r.format == .spef);
    const o = ran.outputs;
    // An empty netlist would read as a design with no parasitics.
    const network = if (o.parasitics) |*n| n else return fail(err, "--format {t} asked for a parasitic network, but extraction produced none, and an empty netlist would read as a design with no parasitics", .{r.format});
    const strings = &ran.loaded.strings;
    const reference: ?[]const u8 = if (r.inputs.reference.len > 0) r.inputs.reference[0] else null;
    const circuit = try arena.create(ex.subckt.Subckt);
    circuit.* = .{};
    // SPEF's port nodes, shared by every corner (they share the nodes).
    const pins = try arena.alloc(NodeId, ran.extracted.nets.netCount());
    text.* = .{
        .format = r.format,
        .form = .{ .corners = &.{} },
        .network = network,
        // SPEF names the nets as DSPF and SPICE do, but needs no match.
        .nets = .{ .ports = &ran.extracted.ports, .strings = strings, .pin_node = pins },
        .circuit = circuit,
        .head = .{ .tool_version = r.tool_version, .deck_path = r.inputs.deck, .layout_path = r.inputs.layout, .reference_path = reference, .notes = o.left_out },
    };
    if (r.format == .gpdb) {
        text.form = try databaseOf(arena, ran, network);
        return;
    }
    // The nominal file says which engine gave each net's capacitance, and
    // which layer's process table was read off its grid.
    text.head.notes = try std.mem.concat(arena, []const u8, &.{ o.engine_notes, o.pex_notes, o.left_out });
    if (r.format != .spef and reference == null) try err.writeAll("warning: no --reference, so devices are named by layout index and pins come in label order: this netlist cannot be back-annotated\n");
    if (r.format == .dspf or r.format == .spice) try warnTied(ran, err);
    gpurify.subckt_build.pinNodesInto(arena, ran.loaded, ran.extracted, o, network, pins) catch |e| switch (e) {
        error.Refused => return fail(err, "--format {t}: a label's layer is not valid geometry, so no port node can be placed on it", .{r.format}),
        error.OutOfMemory => return error.OutOfMemory,
    };
    if (r.format == .spef) {
        var why: []const u8 = "";
        gpurify.subckt_build.buildAnywayInto(arena, ran.loaded, ran.extracted, o, true, r.inputs.layout, network, circuit, &why) catch |e| switch (e) {
            error.Refused => return fail(err, "--format spef: {s}", .{why}),
            error.OutOfMemory => return error.OutOfMemory,
        };
        text.nets.subckt = circuit;
        // A reference's pin may be paired with a net no label is on.
        for (pins, circuit.pin_node.items) |*pin, port| if (pin.* == .ground) {
            pin.* = port;
        };
    }
    var one = text.*;
    one.head.temperature_k = if (ran.loaded.deck.deck.temperature) |t| t.raw else null;
    const cards = try arena.create(gpurify.hier_pex.cards.Cards);
    cards.* = .{};
    if (try placedByCell(arena, ran, cards, err)) {
        if (r.triplet != null) return fail(err, "--triplet writes the flat SPEF's slots, and --hierarchy hierarchical writes a hierarchical one; drop one of them", .{});
        try hierInto(gpa, arena, r, ran, cards, text, err);
        try text.check(gpa, err);
        // The flat network of the same run beside it.
        if (r.output) |file| {
            try circuitInto(arena, r, ran, &one, "nominal", circuit, err);
            try one.writeFile(gpa, r, try std.fmt.allocPrint(arena, "{s}.flat", .{file}), "the flat network", err);
        }
    } else {
        switch (r.format) {
            .spef => if (r.triplet) |names| {
                var slots: [3]*const ParasiticNetwork = undefined;
                for (names, &slots) |name, *slot| slot.* = networkNamed(ran, name) orelse
                    return fail(err, "--triplet names corner {s}, and the deck states no corner of that name; nominal names the nominal stack", .{name});
                text.form = .{ .triplet = .{ .slots = slots, .names = names } };
            } else if (ran.loaded.deck.deck.pex_models.reduction.pi) {
                // The deck refuses `pi` beside corners and sensitivities.
                assert(o.corners.items.len == 0 and o.variations.items.len == 0);
                text.form = try reducedOf(arena, r, ran, text, circuit, err);
            } else {
                const corners = try arena.alloc(*const ParasiticNetwork, o.corners.items.len);
                for (o.corners.items, corners) |*c, *p| p.* = &c.network;
                text.form = .{ .corners = corners };
            },
            .dspf, .spice => {
                try circuitInto(arena, r, ran, &one, "nominal", circuit, err);
                text.* = one;
            },
            .text, .json, .gpdb, .rail => unreachable, // asserted above; gpdb returned
        }
        try text.check(gpa, err);
    }
    const file = r.output orelse return;
    var at_corner: ex.subckt.Subckt = .{};
    for (o.corners.items) |*c| {
        const corner = strings.resolve(c.name);
        one.network = &c.network;
        one.head.corner = corner;
        one.head.temperature_k = c.temperature_k;
        one.head.notes = c.notes;
        try circuitInto(arena, r, ran, &one, corner, &at_corner, err);
        try one.writeFile(gpa, r, try std.fmt.allocPrint(arena, "{s}.{s}", .{ file, corner }), try std.fmt.allocPrint(arena, "corner {s}", .{corner}), err);
    }
    if (o.variations.items.len > 0) try writeSensitivities(gpa, arena, r, ran, text, file, err);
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

/// Makes `text` the hierarchical netlist (export hier_spef.zig,
/// hier_netlist.zig) of a `--hierarchy hierarchical` run, and under `-o`
/// writes each master's SPEF to its own file.
fn hierInto(gpa: Allocator, arena: Allocator, r: Request, ran: Ran, cards: *const gpurify.hier_pex.cards.Cards, text: *Text, err: *Writer) Failure!void {
    const o = ran.outputs;
    const hp = &o.pex_hier.?;
    const plan = try arena.create(ex.hier_spef.Plan);
    plan.* = .{};
    gpurify.hier_pex.planInto(arena, ran.loaded, ran.extracted, o, plan) catch |e| switch (e) {
        error.Refused => return fail(err, "--format {t}: a label's layer is not valid geometry, so no port node can be placed on it", .{r.format}),
        error.OutOfMemory => return error.OutOfMemory,
    };
    text.form = .{ .hier = .{ .pex = hp, .plan = plan, .cards = cards, .ports = &ran.extracted.ports } };
    if (r.format != .spef) return;
    const flat = try arena.alloc(ParasiticNetwork, hp.top.len);
    flat[0] = o.parasitics.?;
    for (flat[1..], o.corners.items) |*n, *c| n.* = c.network;
    text.form.hier.flat = flat;
    const file = r.output orelse {
        try err.print("note: hierarchy: {d} SPEF documents in one stream, which a SPEF reader refuses; -o FILE writes each cell's apart\n", .{hp.masters.len + 1});
        return;
    };
    for (hp.masters, 0..) |*m, k| {
        if (std.mem.findScalar(u8, m.name, '/') != null) return fail(err, "cell {s}: its SPEF cannot be a file of that name", .{m.name});
        text.form.hier.part = .{ .master = k };
        try text.writeFile(gpa, r, try std.fmt.allocPrint(arena, "{s}.cell.{s}", .{ file, m.name }), try std.fmt.allocPrint(arena, "cell {s}", .{m.name}), err);
    }
    text.form.hier.part = .top;
}

/// `--triplet`'s name → its network: `nominal` or a deck corner; null for
/// a name the deck does not state.
fn networkNamed(ran: Ran, name: []const u8) ?*const ParasiticNetwork {
    if (std.mem.eql(u8, name, "nominal")) return &ran.outputs.parasitics.?;
    for (ran.outputs.corners.items) |*c| if (std.mem.eql(u8, ran.loaded.strings.resolve(c.name), name)) return &c.network;
    return null;
}

/// The deck's sensitivities to `file.sensitivity.spef` and
/// `file.sensitivity.tsv`, each parameter named `<layer>_<parameter>`,
/// under the nominal `text`'s names and header.
fn writeSensitivities(gpa: Allocator, arena: Allocator, r: Request, ran: Ran, text: *const Text, file: []const u8, err: *Writer) Failure!void {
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
    var one = text.*;
    // A refusal names SPEF, whose names and values both files hold.
    one.format = .spef;
    one.head.temperature_k = null;
    one.form = .{ .sensitivity = .{ .parameters = parameters, .ends = ends } };
    try one.writeFile(gpa, r, try std.fmt.allocPrint(arena, "{s}.sensitivity.spef", .{file}), "sensitivity SPEF", err);
    one.form = .{ .sensitivity_table = .{ .parameters = parameters, .ends = ends } };
    try one.writeFile(gpa, r, try std.fmt.allocPrint(arena, "{s}.sensitivity.tsv", .{file}), "sensitivity table", err);
}

/// Makes `text`, one network at `corner`, its format's flat, single-valued
/// file: SPEF over the nodes every corner shares; DSPF and SPICE in the
/// reference's terms (PEX-017) through `circuit`, built here for it.
fn circuitInto(arena: Allocator, r: Request, ran: Ran, text: *Text, corner: []const u8, circuit: *ex.subckt.Subckt, err: *Writer) Failure!void {
    if (r.format == .spef) {
        text.form = .{ .corners = &.{} };
        return;
    }
    var why: []const u8 = "";
    gpurify.subckt_build.buildInto(arena, ran.loaded, ran.extracted, ran.outputs, r.inputs.layout, text.network, circuit, &why) catch |e| switch (e) {
        error.Refused => return fail(err, "--format {t}: {s}", .{ r.format, why }),
        error.OutOfMemory => return error.OutOfMemory,
    };
    text.circuit = circuit;
    text.form = .{ .cards = corner };
}

/// SPEF with the nets that reduce as `*R_NET`, their loads named through
/// `circuit`, built here for `text`'s network.
fn reducedOf(arena: Allocator, r: Request, ran: Ran, text: *const Text, circuit: *ex.subckt.Subckt, err: *Writer) Failure!Text.Form {
    var why: []const u8 = "";
    gpurify.subckt_build.buildInto(arena, ran.loaded, ran.extracted, ran.outputs, r.inputs.layout, text.network, circuit, &why) catch |e| switch (e) {
        error.Refused => return fail(err, "--format spef with pex_reduce pi names each load by its device: {s}", .{why}),
        error.OutOfMemory => return error.OutOfMemory,
    };
    var table: ex.rnet.Reduced = .{};
    try ex.rnet.reducedInto(arena, text.network, text.nets.pin_node, circuit, &table);
    return .{ .reduced = table };
}

/// The nominal network and every corner's as one GPDB file (P40), each
/// net under its label (unlabelled: no name), the corners in deck order.
fn databaseOf(arena: Allocator, ran: Ran, nominal: *const ParasiticNetwork) Allocator.Error!Text.Form {
    const o = ran.outputs;
    const net_name = try arena.alloc(?[]const u8, ran.extracted.nets.netCount());
    for (net_name, 0..) |*name, n| name.* = if (ran.extracted.ports.nameOf(@fromBackingInt(@intCast(n)))) |id| ran.loaded.strings.resolve(id) else null;
    const entries = try arena.alloc(ex.gpdb.Entry, 1 + o.corners.items.len);
    const operating: ?f64 = if (ran.loaded.deck.deck.temperature) |t| t.raw else null;
    entries[0] = .{ .name = "nominal", .temperature_k = operating, .network = nominal };
    for (o.corners.items, entries[1..]) |*c, *e| e.* = .{ .name = ran.loaded.strings.resolve(c.name), .temperature_k = c.temperature_k, .network = &c.network };
    return .{ .database = .{ .net_name = net_name, .entries = entries } };
}

/// `error: <message>` on stderr; always `Reported`.
fn fail(err: *Writer, comptime fmt: []const u8, a: anytype) Failure {
    try err.print("error: " ++ fmt ++ "\n", a);
    return error.Reported;
}
