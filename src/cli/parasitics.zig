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
/// to `text`, and each corner to `FILE.<corner>` with `-o`. A refusal goes
/// to `err` as one `error:` line and returns `Reported`; a corner file
/// written goes there as `wrote FILE.<corner>: corner <corner>`.
pub fn write(arena: Allocator, r: Request, ran: Ran, text: *Writer, err: *Writer) Failure!void {
    assert(r.format == .spef or r.format == .dspf or r.format == .spice);
    if (r.triplet != null) assert(r.format == .spef);
    const o = ran.outputs;
    // An empty netlist would read as a design with no parasitics.
    const network = if (o.parasitics) |*n| n else return fail(err, "--format {t} asked for a parasitic network, but extraction produced none, and an empty netlist would read as a design with no parasitics", .{r.format});
    const strings = &ran.loaded.strings;
    const reference: ?[]const u8 = if (r.inputs.reference.len > 0) r.inputs.reference[0] else null;
    const head: ex.Header = .{ .tool_version = r.tool_version, .deck_path = r.inputs.deck, .layout_path = r.inputs.layout, .reference_path = if (r.format == .spef) null else reference };
    if (r.format != .spef and reference == null) try err.writeAll("warning: no --reference, so devices are named by layout index and pins come in label order: this netlist cannot be back-annotated\n");
    var diag: ex.Diagnostic = .{};
    var s: ex.subckt.Subckt = .{};
    switch (r.format) {
        .spef => if (r.triplet) |names| {
            var slots: [3]*const ParasiticNetwork = undefined;
            for (names, &slots) |name, *slot| slot.* = networkNamed(ran, name) orelse
                return fail(err, "--triplet names corner {s}, and the deck states no corner of that name; nominal names the nominal stack", .{name});
            try refusal(err, r.format, ex.spef.writeSpefTriplet(text, arena, slots, names, &ran.extracted.ports, strings, &head, &diag), &diag);
        } else {
            const corners = try arena.alloc(*const ParasiticNetwork, o.corners.items.len);
            for (o.corners.items, corners) |*c, *p| p.* = &c.network;
            try refusal(err, r.format, ex.spef.writeSpefCorners(text, arena, network, corners, &ran.extracted.ports, strings, &head, &diag), &diag);
        },
        .dspf, .spice => try writeOne(arena, r, ran, network, "nominal", &head, &s, text, err),
        .text, .json => unreachable, // asserted above
    }
    const file = r.output orelse return;
    for (o.corners.items) |*c| {
        const corner = strings.resolve(c.name);
        var state = head;
        state.corner = corner;
        state.temperature_k = c.temperature_k;
        state.notes = c.notes;
        var bytes: Writer.Allocating = .init(arena);
        try writeOne(arena, r, ran, &c.network, corner, &state, &s, &bytes.writer, err);
        const path = try std.fmt.allocPrint(arena, "{s}.{s}", .{ file, corner });
        r.dir.writeFile(r.io, .{ .sub_path = path, .data = bytes.written() }) catch |e| return fail(err, "{s}: {t}", .{ path, e });
        try err.print("wrote {s}: corner {s}\n", .{ path, corner });
    }
}

// ---- private ----

/// `--triplet`'s name → its network: `nominal` or a deck corner; null for
/// a name the deck does not state.
fn networkNamed(ran: Ran, name: []const u8) ?*const ParasiticNetwork {
    if (std.mem.eql(u8, name, "nominal")) return &ran.outputs.parasitics.?;
    for (ran.outputs.corners.items) |*c| if (std.mem.eql(u8, ran.loaded.strings.resolve(c.name), name)) return &c.network;
    return null;
}

/// One network in `r.format`, single-valued: SPEF over the labels, DSPF
/// and SPICE named in the reference's terms (PEX-017) through `s`, which
/// is rebuilt for this network.
fn writeOne(arena: Allocator, r: Request, ran: Ran, network: *const ParasiticNetwork, corner: []const u8, head: *const ex.Header, s: *ex.subckt.Subckt, w: *Writer, err: *Writer) Failure!void {
    var diag: ex.Diagnostic = .{};
    if (r.format == .spef) return refusal(err, .spef, ex.spef.writeSpef(w, arena, network, &ran.extracted.ports, &ran.loaded.strings, head, &diag), &diag);
    var why: []const u8 = "";
    gpurify.subckt_build.buildInto(arena, ran.loaded, ran.extracted, ran.outputs, r.inputs.layout, network, s, &why) catch |e| switch (e) {
        error.Refused => return fail(err, "--format {t}: {s}", .{ r.format, why }),
        error.OutOfMemory => return error.OutOfMemory,
    };
    if (r.format == .dspf) return refusal(err, .dspf, ex.dspf.writeDspfSubckt(w, arena, network, s, head, &diag), &diag);
    try refusal(err, .spice, ex.netlist.writeSpice(w, arena, network, s, corner, head, &diag), &diag);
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
