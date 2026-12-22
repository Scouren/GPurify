//! The sensitivity table: every resistance and capacitance's derivative by
//! each named parameter, as tab-separated text. In: the nominal network and
//! each parameter's networks at `+step` and `−step`. Out: one header line,
//! then one line per parameter and element, parameters in deck order and
//! elements in the aligned canonical order (envelope.zig
//! `derivativesInto`). New (P23).
//!
//! Columns: `parameter`, `step`, `kind` (`R` or `C`), `node`, `far` (`0`
//! for ground), `nominal` (Ω or fF), `derivative` (per nm, or per unit of
//! relative permittivity). A linear model of any corner that moves only
//! these parameters is `nominal + Σ derivative·Δparameter`, good to second
//! order in the moves; a statistical corner is one such combination.
//!
//! Contents:
//! - `pub fn writeTable(w: *std.Io.Writer, gpa: Allocator, nominal: *const ParasiticNetwork, parameters: []const Parameter, ends: []const [2]*const ParasiticNetwork, nets: Nets, diag: *Diagnostic) Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const Writer = std.Io.Writer;
const geom = @import("geom");
const float = geom.float;
const network_mod = @import("extract").network;
const ParasiticNetwork = network_mod.ParasiticNetwork;
const NodeId = network_mod.NodeId;
const header = @import("header.zig");
const Error = header.Error;
const Diagnostic = header.Diagnostic;
const net = @import("network.zig");
const envelope = @import("envelope.zig");
const spef = @import("spef.zig");
const Parameter = spef.Parameter;
const Nets = spef.Nets;

/// Writes the table over `nominal` and `ends` (`+step`, `−step` per
/// parameter), each node named as SPEF names it over the same `nets`. Refused as
/// spef.zig's `writeSpefSensitivity` refuses.
pub fn writeTable(w: *Writer, gpa: Allocator, nominal: *const ParasiticNetwork, parameters: []const Parameter, ends: []const [2]*const ParasiticNetwork, nets: Nets, diag: *Diagnostic) Error!void {
    assert(parameters.len == ends.len);
    try net.checkCanonical(nominal, diag);
    for (ends) |pair| for (pair) |n| {
        try net.checkCanonical(n, diag);
        if (!std.mem.eql(u32, n.node_net.items, nominal.node_net.items)) {
            diag.what = "sensitivity networks whose nodes differ from the nominal's";
            return error.Unrepresentable;
        }
    };
    const steps = try gpa.alloc(f64, parameters.len);
    defer gpa.free(steps);
    for (steps, parameters) |*h, p| h.* = p.step;
    const out = try gpa.alloc(ParasiticNetwork, ends.len + 1);
    defer gpa.free(out);
    @memset(out, .empty);
    defer for (out) |*n| n.deinit(gpa);
    try envelope.derivativesInto(gpa, nominal, ends, steps, out, diag);
    const base = &out[0];
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const names: net.Names = .{ .net_name = (try nets.given(arena.allocator(), nominal)).name, .spelling = .dspf, .pin_node = nets.pin_node };
    try w.writeAll("parameter\tstep\tkind\tnode\tfar\tnominal\tderivative\n");
    for (parameters, out[1..]) |p, *d| {
        assert(d.elementCount() == base.elementCount());
        for (base.kind.items, base.from.items, base.to.items, 0..) |kind, from, to, row| {
            const letter: u8 = switch (kind) {
                .resistance => 'R',
                .ground_cap, .coupling_cap => 'C',
                .inductance, .mutual_inductance, .substrate_resistance, .junction_cap => continue,
            };
            try w.print("{s}\t", .{p.name});
            try float.display(w, p.step);
            try w.print("\t{c}\t", .{letter});
            try net.writeNodeAs(w, base, from, names, diag);
            try w.writeByte('\t');
            if (to == .ground) try w.writeByte('0') else try net.writeNodeAs(w, base, to, names, diag);
            try w.writeByte('\t');
            try float.display(w, base.value.items[row]);
            try w.writeByte('\t');
            try float.display(w, d.value.items[row]);
            try w.writeByte('\n');
        }
    }
}
