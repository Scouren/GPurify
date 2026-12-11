//! Quasi-static inductance: selected nets in, per-net series L and R and
//! the mutual inductance between nets out. Ported from
//! crates/extract/src/field/henry.rs.
//!
//! `network.zig` builds the filaments: a lone rectangle is one filament, a
//! region of several a grid of cells (`grid.zig`) whose corner square reads
//! close to the 0.559 squares of Hall's conformal map (*Thin Solid Films*
//! 1(4), 1967), vias filaments between their landings. One port per net
//! runs between its two electrical ends, the rectangle ends farthest apart
//! along the conductor (`port.zig`). Out: `InductMatrix`, the port
//! impedance matrix at 1 MHz (`solve.zig`): each net's `L = Im(Z_ii)/ω`
//! and `R = Re(Z_ii)`, and `M_ij = Im(Z_ij)/ω`, the open-circuit mutual
//! inductance (Ruehli 1972; Kamon, Tsuk & White 1994). Each port's current
//! enters at the lower of its two ends in node order (`x`, then `y`, then
//! layer) and leaves at the other, so two parallel wires drawn side by side
//! read a positive `M`.
//!
//! `extractPortsInto` (ports.zig) solves the same ports, or loops closed
//! through return nets, over a list of frequencies with every filament cut
//! for skin and proximity effect (skin.zig); `ladder.zig` fits a port's
//! R(f) and L(f) with a passive SPICE ladder, and `sparams.zig` checks a
//! sweep's reciprocity and passivity and turns it into S-parameters.
//!
//! Contents:
//! - `pub const frequency_hz: f64`
//! - `pub const InductMatrix = struct`, `InductMatrix.empty`, `deinit`
//! - `pub const Error`, `pub const Refusal`, `pub const Problem` (network.zig)
//! - `pub const Loop`, `pub const Options`, `pub const PortMatrix`, `pub const PortsError`, `pub const extractPortsInto` (ports.zig)
//! - `pub const skin`, `pub const ladder`, `pub const sparams`, `pub const Complex`
//! - `pub fn extractInductanceInto(gpa: Allocator, threads: u16, problem: Problem, selected: []const u32, out: *InductMatrix, refusal: *Refusal) Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const network = @import("network.zig");
const Builder = network.Builder;
const henry_solve = @import("solve.zig");
const ports = @import("ports.zig");
/// The skin rule (skin.zig).
pub const skin = @import("skin.zig");
/// R(f) and L(f) as a SPICE ladder (ladder.zig).
pub const ladder = @import("ladder.zig");
/// Reciprocity, passivity and S from Z (sparams.zig).
pub const sparams = @import("sparams.zig");

/// Why an inductance solve was refused; `Refusal` names the layer or net.
pub const Error = network.Error;
/// The layer or net a refusal names.
pub const Refusal = network.Refusal;
/// What the solve reads: the store and its nets, the deck's global layers
/// and vias, its stack and the grid.
pub const Problem = network.Problem;

/// The loop's return nets and search distance (ports.zig).
pub const Loop = ports.Loop;
/// What `extractPortsInto` solves (ports.zig).
pub const Options = ports.Options;
/// `Z(f)` between ports (ports.zig).
pub const PortMatrix = ports.PortMatrix;
/// Why `extractPortsInto` refused (ports.zig).
pub const PortsError = ports.Error;
/// Port impedance over frequency, alone or as loops (ports.zig).
pub const extractPortsInto = ports.extractPortsInto;
/// Complex arithmetic of the solve (solve.zig).
pub const Complex = henry_solve.Complex;

/// The one frequency the impedance is extracted at: 1 MHz, where skin effect
/// is negligible on chip and ωL is still well above round-off next to R.
pub const frequency_hz: f64 = 1e6;

/// Per-net self inductance (H) and series resistance (Ω), one row per
/// selected net in ascending order, and the inductance matrix between them.
pub const InductMatrix = struct {
    net: std.ArrayList(u32) = .empty,
    /// Series inductance between the net's port terminals.
    l_henry: std.ArrayList(f64) = .empty,
    /// Row-major `n × n`: `Im(Z_ij)/ω`, the voltage across net `i`'s port per
    /// unit current through net `j`'s, every other port open. The diagonal is
    /// `l_henry`. Reciprocal to round-off; signed by the ports' orientation.
    m_henry: std.ArrayList(f64) = .empty,
    /// Series resistance between the port terminals: at 1 MHz and one
    /// filament across each rectangle's width, the DC resistance.
    r_ohm: std.ArrayList(f64) = .empty,

    pub const empty: InductMatrix = .{};

    pub fn deinit(m: *InductMatrix, gpa: Allocator) void {
        m.net.deinit(gpa);
        m.l_henry.deinit(gpa);
        m.m_henry.deinit(gpa);
        m.r_ohm.deinit(gpa);
    }
};

/// Solves per-net L and R, and the mutual inductance between every pair, for
/// `selected` in one magnetoquasistatic solve into `out` (cleared), one row
/// per net in ascending order. Shapes on a global layer carry no modelled
/// current: they are left out and need no stack row, so a net whose pieces
/// join only through one is not one circuit. Nets are checked in ascending
/// order, each net's layers ascending. `Zb`'s rows are assembled on
/// `threads` host threads.
pub fn extractInductanceInto(gpa: Allocator, threads: u16, problem: Problem, selected: []const u32, out: *InductMatrix, refusal: *Refusal) Error!void {
    out.net.clearRetainingCapacity();
    out.l_henry.clearRetainingCapacity();
    out.m_henry.clearRetainingCapacity();
    out.r_ohm.clearRetainingCapacity();
    const order = try gpa.dupe(u32, selected);
    defer gpa.free(order);
    std.mem.sortUnstable(u32, order, {}, std.sort.asc(u32));

    var b: Builder = .init(gpa, problem, refusal);
    defer b.deinit();
    const keep = try gpa.alloc(bool, problem.store.layerCount());
    defer gpa.free(keep);
    network.keepInto(problem, keep);
    for (order) |net| {
        try b.addNet(net, keep, .signal);
        try out.net.append(gpa, net);
    }

    try b.checkCircuits();
    const nodes: u32 = @intCast(b.nodes.items.len);
    const n = b.port_a.items.len;
    const z = try gpa.alloc(Complex, n * n);
    defer gpa.free(z);
    try henry_solve.portImpedanceInto(gpa, threads, &b.set, nodes, b.port_a.items, b.port_b.items, frequency_hz, z);
    const w = 2.0 * std.math.pi * frequency_hz;
    for (0..n) |p| {
        try out.l_henry.append(gpa, z[p * n + p].im / w);
        try out.r_ohm.append(gpa, z[p * n + p].re);
    }
    for (z) |zqp| try out.m_henry.append(gpa, zqp.im / w);
}

// ---- tests ----

test {
    _ = @import("port.zig");
    _ = skin;
    _ = ladder;
    _ = sparams;
}
