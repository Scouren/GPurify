//! LVS-070, LVS-075: the chain of two inverters `lvs_verilog.zig` draws,
//! against references that state it with the reading constructs a PDK or a
//! flow writes: an `.include`d cell library, a parameterised cell placed
//! with overrides, `.global` rails, CDL's `/ cell`, `$PINS` and
//! `*.PININFO`; and Verilog power pins under `` `ifdef USE_POWER_PINS ``
//! (the macro defined on the command line), constants tied to the rails,
//! and an instance array. Each reads to the same circuit, so each must give
//! the verdict the plain reference gives.
//!
//! Contents:
//! - `pub fn fixturesInto(arena: Allocator, depth: Depth, out: *std.ArrayList(Fixture)) !void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const harness = @import("harness.zig");
const Depth = harness.Depth;
const Fixture = harness.Fixture;
const circuit = @import("lvs_circuit.zig");
const Dev = circuit.Dev;
const Circuit = circuit.Circuit;
const oracle = @import("lvs_oracle.zig");
const lf = @import("lvs_fixture.zig");

/// The cell `BLK`, an inverter from `n0` to `n1` on rails `n2` and `n3`,
/// as `circuit.subcktInto` writes it (w 1000 nm, l 150 nm).
const blk =
    \\.subckt BLK n0 n1 n2 n3
    \\M0 n1 n0 n2 n2 nmos w=1000n l=150n
    \\M1 n1 n0 n3 n3 pmos w=1000n l=150n
    \\.ends
    \\
;

/// One reference: its SPICE text, the files it includes, its Verilog, and
/// how it is read.
const Case = struct {
    name: []const u8,
    spice: []const u8,
    files: []const harness.File = &.{},
    verilog: []const []const u8 = &.{},
    netlist: harness.NetlistOptions = .{},
};

const cases = [_]Case{
    .{ .name = "plain", .spice = blk ++
        \\.subckt TOP n0 n1 n2 n3
        \\X0 n0 m n2 n3 BLK
        \\X1 m n1 n2 n3 BLK
        \\.ends
        \\
    },
    .{ .name = "include", .spice =
    \\.include "cells/blk.spice"
    \\.subckt TOP n0 n1 n2 n3
    \\X0 n0 m n2 n3 BLK
    \\X1 m n1 n2 n3 BLK
    \\.ends
    \\
    , .files = &.{.{ .path = "cells/blk.spice", .text = blk }} },
    .{ .name = "param_overrides", .spice =
    \\.param wn=1000n
    \\.subckt BLK n0 n1 n2 n3 wd=5u
    \\M0 n1 n0 n2 n2 nmos w=wd l=150n
    \\M1 n1 n0 n3 n3 pmos w='wd' l={0.15u}
    \\.ends
    \\.subckt TOP n0 n1 n2 n3
    \\X0 n0 m n2 n3 BLK wd=wn
    \\X1 m n1 n2 n3 BLK wd='2*wn/2'
    \\.ends
    \\
    },
    .{ .name = "global_rails", .spice =
    \\.global n2 n3
    \\.subckt BLK n0 n1
    \\M0 n1 n0 n2 n2 nmos w=1000n l=150n
    \\M1 n1 n0 n3 n3 pmos w=1000n l=150n
    \\.ends
    \\.subckt TOP n0 n1 n2 n3
    \\X0 n0 m BLK
    \\X1 m n1 BLK
    \\.ends
    \\
    },
    .{ .name = "cdl", .spice =
    \\.SUBCKT BLK n0 n1 n2 n3
    \\*.PININFO n0:I n1:O n2:B n3:B
    \\M0 n1 n0 n2 n2 nmos W=1000n L=150n $X=0 $Y=0
    \\M1 n1 n0 n3 n3 pmos W=1000n
    \\+ L=150n $ the pull-up
    \\.ENDS
    \\.SUBCKT TOP n0 n1 n2 n3
    \\X0 n0 m n2 n3 / BLK
    \\X1 / BLK $PINS n1=n1 n0=m n3=n3 n2=n2
    \\.ENDS
    \\
    },
    .{ .name = "verilog_ifdef_define", .spice = blk, .verilog = &.{
        \\module TOP (n0, n1
        \\`ifdef USE_POWER_PINS
        \\  , n2, n3
        \\`endif
        \\);
        \\  inout n0, n1;
        \\`ifdef USE_POWER_PINS
        \\  inout n2, n3;
        \\`endif
        \\  wire m;
        \\  BLK u0 (.n0(n0), .n1(m)
        \\`ifdef USE_POWER_PINS
        \\    , .n2(n2), .n3(n3)
        \\`endif
        \\  );
        \\  BLK u1 (.n0(m), .n1(n1)
        \\`ifdef USE_POWER_PINS
        \\    , .n2(n2), .n3(n3)
        \\`endif
        \\  );
        \\endmodule
        \\
    }, .netlist = .{ .defines = &.{.{ .name = "USE_POWER_PINS" }} } },
    .{ .name = "verilog_tied_constants", .spice = blk, .verilog = &.{
        \\module TOP (n0, n1, n2, n3);
        \\  inout n0, n1, n2, n3;
        \\  wire m;
        \\  BLK u0 (.n0(n0), .n1(m), .n2(1'b0), .n3(1'b1));
        \\  BLK u1 (m, n1, 1'b0, 1'b1);
        \\endmodule
        \\
    }, .netlist = .{ .tie_low = "n2", .tie_high = "n3" } },
    .{ .name = "verilog_instance_array", .spice = blk, .verilog = &.{
        \\module TOP (n0, n1, n2, n3);
        \\  inout n0, n1, n2, n3;
        \\  wire m;
        \\  BLK u [0:1] (.n0({n0, m}), .n1({m, n1}), .n2(n2), .n3(n3));
        \\endmodule
        \\
    } },
};

/// Each case against the drawn chain, claiming the oracle's verdict on the
/// drawing against the chain flat.
pub fn fixturesInto(arena: Allocator, depth: Depth, out: *std.ArrayList(Fixture)) !void {
    _ = depth;
    const block = try Circuit.init(arena, 4, &.{ Dev.mos(.n, 0, 2, 1), Dev.mos(.p, 0, 3, 1) });
    const top = try withNet(arena, try Circuit.init(arena, 4, &.{}), "m");
    const once = try circuit.flatten(arena, &top, &block, &.{ 0, 4, 2, 3 });
    const drawn = try circuit.flatten(arena, &once, &block, &.{ 4, 1, 2, 3 });
    const verdict = try oracle.equivalent(arena, &drawn, &drawn);
    for (cases) |case| {
        var f: Fixture = .init(try std.fmt.allocPrint(arena, "lvs/constructs/{s}", .{case.name}), &.{ "LVS-070", "LVS-075" }, circuit.full_deck, lf.lvs);
        f.layout = try circuit.draw(arena, &drawn);
        try f.claim(arena, .{ .lvs = verdict });
        f.reference = case.spice;
        f.files = case.files;
        f.verilog = case.verilog;
        f.netlist = case.netlist;
        try out.append(arena, f);
    }
}

// ---- private ----

/// `c` with one more net, `name`, not a port.
fn withNet(arena: Allocator, c: Circuit, name: []const u8) !Circuit {
    var out = try c.clone(arena);
    out.names = try std.mem.concat(arena, []const u8, &.{ c.names, &.{name} });
    out.ports = try std.mem.concat(arena, bool, &.{ c.ports, &.{false} });
    return out;
}

test "every reading construct gives the plain reference's verdict" {
    // Oracle: the LVS oracle's verdict on the drawn chain against itself
    // flat (a match), which the plain hierarchical reference also gets:
    // each construct reads to the same circuit, so the same verdict.
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var fixtures: std.ArrayList(Fixture) = .empty;
    try fixturesInto(arena.allocator(), .merge, &fixtures);
    try harness.checkAll(fixtures.items);
}
