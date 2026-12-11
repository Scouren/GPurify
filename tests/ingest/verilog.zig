//! Structural Verilog over a SPICE cell library (catalog LVS-075): each
//! construct of the subset against the SPICE hierarchy that states the same
//! connections, and the refusals. Ported from crates/ingest/tests/verilog.rs.

const std = @import("std");
const testing = std.testing;
const ingest = @import("ingest");
const geom = @import("geom");
const nl = ingest.netlist;
const Netlist = nl.Netlist;
const StrTable = geom.StrTable;
const gpa = testing.allocator;

/// The cell library: an inverter `INV A Y VDD VSS` and a cell with a bus
/// port, `REG D[1] D[0] Q VDD VSS`.
const cells =
    \\.subckt INV A Y VDD VSS
    \\M0 Y A VSS VSS nfet
    \\M1 Y A VDD VDD pfet
    \\.ends
    \\.subckt REG D[1] D[0] Q VDD VSS
    \\M0 Q D[1] VSS VSS nfet
    \\M1 Q D[0] VDD VDD pfet
    \\.ends
    \\
;

/// A flattened netlist as text: port names in order, and every device as
/// its model then terminal net names, sorted.
const Flat = struct {
    arena: std.heap.ArenaAllocator,
    ports: []const []const u8,
    devices: []const []const u8,

    fn deinit(f: *Flat) void {
        f.arena.deinit();
    }

    fn expectSame(f: *const Flat, g: *const Flat) !void {
        try testing.expectEqual(f.ports.len, g.ports.len);
        for (f.ports, g.ports) |a, b| try testing.expectEqualStrings(a, b);
        try testing.expectEqual(f.devices.len, g.devices.len);
        for (f.devices, g.devices) |a, b| try testing.expectEqualStrings(a, b);
    }
};

// ---- private ----

/// `n` flattened below `top`.
fn flat(n: *const Netlist, top: ?nl.SubcktId, strings: *StrTable, diag: *nl.Diagnostic) nl.Error!Flat {
    var f: Flat = .{ .arena = .init(gpa), .ports = &.{}, .devices = &.{} };
    errdefer f.arena.deinit();
    const a = f.arena.allocator();
    var flattened = try nl.flattenTop(gpa, n, top.?, strings, diag);
    defer flattened.deinit(gpa);
    const ports = try a.alloc([]const u8, flattened.port_net.items.len);
    for (flattened.port_net.items, ports) |p, *s| s.* = try a.dupe(u8, strings.resolve(flattened.net_name.items[@backingInt(p)]));
    const devices = try a.alloc([]const u8, flattened.device_model.items.len);
    for (devices, 0..) |*d, row| {
        var text: std.ArrayList(u8) = .empty;
        try text.appendSlice(a, strings.resolve(flattened.device_model.items[row]));
        for (flattened.terminalsOf(@intCast(row))) |t| try text.print(a, " {s}", .{strings.resolve(flattened.net_name.items[@backingInt(t)])});
        d.* = text.items;
    }
    std.mem.sort([]const u8, devices, {}, lessText);
    f.ports = ports;
    f.devices = devices;
    return f;
}

fn lessText(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.order(u8, a, b) == .lt;
}

/// `text` read over the library, flattened.
fn fromVerilog(text: []const u8, diag: *nl.Diagnostic) nl.Error!Flat {
    return fromVerilogOver(cells, text, .{}, diag);
}

/// `text` read over `library` with `options`, flattened.
fn fromVerilogOver(library: []const u8, text: []const u8, options: nl.Options, diag: *nl.Diagnostic) nl.Error!Flat {
    var strings: StrTable = .empty;
    defer strings.deinit(gpa);
    var n = try nl.readSpice(gpa, library, &strings, &.{}, diag);
    defer n.deinit(gpa);
    const rows = try nl.readVerilogInto(gpa, &.{text}, &strings, &n, options, diag);
    return flat(&n, try n.topIn(gpa, rows[0], rows[1]), &strings, diag);
}

/// `top`, SPICE `X` cards over the library, flattened.
fn fromSpice(top: []const u8) !Flat {
    return fromSpiceOver(cells, top);
}

/// `top`, SPICE `X` cards over `library` (two cells), flattened.
fn fromSpiceOver(library: []const u8, top: []const u8) !Flat {
    var strings: StrTable = .empty;
    defer strings.deinit(gpa);
    var diag: nl.Diagnostic = .{};
    const text = try std.mem.concat(gpa, u8, &.{ library, top });
    defer gpa.free(text);
    var n = try nl.readSpice(gpa, text, &strings, &.{}, &diag);
    defer n.deinit(gpa);
    return flat(&n, try n.topIn(gpa, 2, n.subcktCount()), &strings, &diag);
}

/// The error `text` is refused with, or null when it reads.
fn refusal(text: []const u8) ?nl.Error {
    var diag: nl.Diagnostic = .{};
    var f = fromVerilog(text, &diag) catch |err| return err;
    f.deinit();
    return null;
}

fn wrap(body: []const u8) ![]u8 {
    return std.fmt.allocPrint(gpa, "module TOP (a, y, VDD, VSS);\n{s}\nendmodule\n", .{body});
}

test "a Verilog top flattens as its SPICE twin" {
    // Oracle: the SPICE hierarchy stating the same connections (IEEE
    // 1364-2005 §12.3.6: a port connected by name takes that connection, by
    // position the one in its place). `assign y2 = y` makes one net, named by
    // the lesser name, so the twin's `y2` reads `y`.
    var diag: nl.Diagnostic = .{};
    var got = try fromVerilog(
        \\// a comment
        \\(* top *)
        \\module TOP (a, y, y2, d, VDD, VSS);
        \\  input a; output y, y2; input [1:0] d;
        \\  inout VDD, VSS;
        \\  wire m;
        \\  INV u1 (.Y(m), .VDD(VDD), .A(a), .VSS(VSS));
        \\  INV u2 (m, y, VDD, VSS); /* in order */
        \\  REG r1 (.D(d), .Q(q), .VDD(VDD), .VSS(VSS));
        \\  assign y2 = y;
        \\endmodule
        \\
    , &diag);
    defer got.deinit();
    var want = try fromSpice(
        \\.subckt TOP a y y d[1] d[0] VDD VSS
        \\Xu1 a m VDD VSS INV
        \\Xu2 m y VDD VSS INV
        \\Xr1 d[1] d[0] q VDD VSS REG
        \\.ends
        \\
    );
    defer want.deinit();
    try got.expectSame(&want);
}

test "ports in place, concatenations and open ports read as written" {
    // Oracle: IEEE 1364-2005 (ports declared in place §12.3.4; a part select
    // and a concatenation §5.2.1, §5.1.14; an escaped identifier §3.7.1; an
    // unconnected port §12.3.6) against the SPICE twin.
    var diag: nl.Diagnostic = .{};
    var got = try fromVerilog(
        \\module TOP (input [1:0] d, output \q , inout VDD, VSS);
        \\  wire [1:0] x;
        \\  REG r1 (.D({d[0], d[1]}), .Q(x[1]), .VDD(VDD), .VSS(VSS));
        \\  INV u1 (.A(x[1]), .Y(q), .VDD(VDD), .VSS());
        \\endmodule
        \\
    , &diag);
    defer got.deinit();
    var want = try fromSpice(
        \\.subckt TOP d[1] d[0] q VDD VSS
        \\Xr1 d[0] d[1] x[1] VDD VSS REG
        \\Xu1 x[1] q VDD u1.VSS INV
        \\.ends
        \\
    );
    defer want.deinit();
    try got.expectSame(&want);
}

test "what the subset leaves out is refused" {
    // Oracle: the module docs' refusals, each stated by construction: a
    // file include, a constant with no tie nets named, a parameter, an
    // instance array connection neither one port wide nor the array's
    // width, an undefined macro, an unclosed `ifdef, behavioural code,
    // a cell defined nowhere, a port the cell lacks, a bus of the wrong width,
    // a port connected twice, too few ordered connections, and a module named
    // as a cell it does not merely declare; an empty stub declaring a library
    // cell is read.
    const cases = [_]struct { []const u8, bool, nl.Error }{
        .{ "`include \"cells.v\"", false, error.Unsupported },
        .{ "INV u1 (.A(1'b0), .Y(y), .VDD(VDD), .VSS(VSS));", true, error.Unsupported },
        .{ "INV #(1) u1 (a, y, VDD, VSS);", true, error.Unsupported },
        .{ "INV u1 [1:0] ({a, a, a}, y, VDD, VSS);", true, error.Unexpected },
        .{ "INV u1 (`NOPE, y, VDD, VSS);", true, error.Unexpected },
        .{ "`ifdef USE_POWER_PINS\nINV u1 (a, y, VDD, VSS);", true, error.Unexpected },
        .{ "reg r;", true, error.Unsupported },
        .{ "always @(a) y = a;", true, error.Unsupported },
        .{ "NAND u1 (a, y, VDD, VSS);", true, error.UndefinedSubckt },
        .{ "INV u1 (.B(a), .Y(y), .VDD(VDD), .VSS(VSS));", true, error.Unexpected },
        .{ "wire [2:0] w;\nREG r1 (.D(w), .Q(y), .VDD(VDD), .VSS(VSS));", true, error.Unexpected },
        .{ "INV u1 (.A(a), .A(y), .VDD(VDD), .VSS(VSS));", true, error.Unexpected },
        .{ "INV u1 (a, y, VDD);", true, error.TerminalCount },
    };
    for (cases) |c| {
        const text = if (c[1]) try wrap(c[0]) else try gpa.dupe(u8, c[0]);
        defer gpa.free(text);
        const got = refusal(text);
        if (got == null or got.? != c[2]) {
            std.debug.print("{s}: {?}\n", .{ text, got });
            return error.TestUnexpectedResult;
        }
    }
    const top = try wrap("INV u1 (a, y, VDD, VSS);");
    defer gpa.free(top);
    const redefined = try std.mem.concat(gpa, u8, &.{ "module INV (A, Y, VDD, VSS);\nassign Y = A;\nendmodule\n", top });
    defer gpa.free(redefined);
    try testing.expectEqual(@as(?nl.Error, error.Redefined), refusal(redefined));
    const stub = try std.mem.concat(gpa, u8, &.{ "module INV (A, Y, VDD, VSS);\ninput A;\nendmodule\n", top });
    defer gpa.free(stub);
    var diag: nl.Diagnostic = .{};
    var f = try fromVerilog(stub, &diag);
    defer f.deinit();
    try testing.expectEqual(2, f.devices.len);
}

test "`ifdef USE_POWER_PINS and a macro read as their defines select" {
    // Oracle: IEEE 1364-2005 §19.4 (`ifdef selects the group whose macro is
    // defined, `else the other) and §19.3.1 (a macro's text replaces its
    // use), against SPICE twins written for each selection by hand: with the
    // define, the power pins connect; without, they are open ports.
    const text =
        \\`define WIDTH 1
        \\module TOP (a, y,
        \\`ifdef USE_POWER_PINS
        \\  VDD, VSS,
        \\`endif
        \\  d);
        \\  input [`WIDTH:0] d;
        \\  INV u1 (.A(a), .Y(y)
        \\`ifdef USE_POWER_PINS
        \\    , .VDD(VDD), .VSS(VSS)
        \\`elsif NEVER
        \\    , .VDD(NEVER)
        \\`endif
        \\  );
        \\`ifndef USE_POWER_PINS
        \\  REG r1 (.D(d), .Q(q));
        \\`else
        \\  REG r1 (.D(d), .Q(q), .VDD(VDD), .VSS(VSS));
        \\`endif
        \\endmodule
        \\
    ;
    var diag: nl.Diagnostic = .{};
    var powered = try fromVerilogOver(cells, text, .{ .defines = &.{.{ .name = "USE_POWER_PINS" }} }, &diag);
    defer powered.deinit();
    var want_powered = try fromSpice(
        \\.subckt TOP a y VDD VSS d[1] d[0]
        \\Xu1 a y VDD VSS INV
        \\Xr1 d[1] d[0] q VDD VSS REG
        \\.ends
        \\
    );
    defer want_powered.deinit();
    try powered.expectSame(&want_powered);
    var bare = try fromVerilogOver(cells, text, .{}, &diag);
    defer bare.deinit();
    var want_bare = try fromSpice(
        \\.subckt TOP a y d[1] d[0]
        \\Xu1 a y u1.VDD u1.VSS INV
        \\Xr1 d[1] d[0] q r1.VDD r1.VSS REG
        \\.ends
        \\
    );
    defer want_bare.deinit();
    try bare.expectSame(&want_bare);
}

test "a constant's bits are the tie nets, one global net below the top" {
    // Oracle: IEEE 1364-2005 §3.5.1 (2'b10 is 1 then 0) with 0 tied to VSS
    // and 1 to VDD, against a SPICE twin passing VDD and VSS down by port by
    // hand; a constant of a polarity with no tie net, and an x bit, are
    // refused.
    const text =
        \\module SUB (a, y);
        \\  INV u1 (.A(a), .Y(y), .VDD(1'b1), .VSS(1'b0));
        \\endmodule
        \\module TOP (a, y, q, VDD, VSS);
        \\  SUB s1 (.a(a), .y(y));
        \\  REG r1 (.D(2'b10), .Q(q), .VDD(VDD), .VSS(VSS));
        \\endmodule
        \\
    ;
    var diag: nl.Diagnostic = .{};
    var got = try fromVerilogOver(cells, text, .{ .tie_low = "VSS", .tie_high = "VDD" }, &diag);
    defer got.deinit();
    var want = try fromSpice(
        \\.subckt SUB a y VDD VSS
        \\Xu1 a y VDD VSS INV
        \\.ends
        \\.subckt TOP a y q VDD VSS
        \\Xs1 a y VDD VSS SUB
        \\Xr1 VDD VSS q VDD VSS REG
        \\.ends
        \\
    );
    defer want.deinit();
    try got.expectSame(&want);
    try testing.expectError(error.Unsupported, fromVerilogOver(cells, text, .{ .tie_low = "VSS" }, &diag));
    try testing.expectEqual(2, diag.line);
    const x = try wrap("INV u1 (.A(1'bx), .Y(y), .VDD(VDD), .VSS(VSS));");
    defer gpa.free(x);
    try testing.expectError(error.Unsupported, fromVerilogOver(cells, x, .{ .tie_low = "VSS", .tie_high = "VDD" }, &diag));
}

test "an instance array is one instance per index, its wide connections split" {
    // Oracle: IEEE 1364-2005 §12.1.3.3 worked by hand: `INV u [1:0]` over
    // 2-bit d and q places u[1] on d[1], q[1] and u[0] on d[0], q[0], a
    // 1-bit connection going to both; `REG r [0:1]` over 4-bit w gives r[0]
    // the most significant pair w[3], w[2]. Against the SPICE twin and the
    // instance names read back.
    const text =
        \\module TOP (d, q, w, z, VDD, VSS);
        \\  input [1:0] d; output [1:0] q, z; input [3:0] w;
        \\  INV u [1:0] (.A(d), .Y(q), .VDD(VDD), .VSS(VSS));
        \\  REG r [0:1] (w, z, VDD, VSS);
        \\endmodule
        \\
    ;
    var diag: nl.Diagnostic = .{};
    var got = try fromVerilog(text, &diag);
    defer got.deinit();
    var want = try fromSpice(
        \\.subckt TOP d[1] d[0] q[1] q[0] w[3] w[2] w[1] w[0] z[1] z[0] VDD VSS
        \\Xu1 d[1] q[1] VDD VSS INV
        \\Xu0 d[0] q[0] VDD VSS INV
        \\Xr0 w[3] w[2] z[1] VDD VSS REG
        \\Xr1 w[1] w[0] z[0] VDD VSS REG
        \\.ends
        \\
    );
    defer want.deinit();
    try got.expectSame(&want);
    var strings: StrTable = .empty;
    defer strings.deinit(gpa);
    var n = try nl.readSpice(gpa, cells, &strings, &.{}, &diag);
    defer n.deinit(gpa);
    _ = try nl.readVerilogInto(gpa, &.{text}, &strings, &n, .{}, &diag);
    // Each element by name, and the nets on its own ports.
    const placed = [_]struct { []const u8, []const []const u8 }{
        .{ "u[1]", &.{ "d[1]", "q[1]", "VDD", "VSS" } },
        .{ "u[0]", &.{ "d[0]", "q[0]", "VDD", "VSS" } },
        .{ "r[0]", &.{ "w[3]", "w[2]", "z[1]", "VDD", "VSS" } },
        .{ "r[1]", &.{ "w[1]", "w[0]", "z[0]", "VDD", "VSS" } },
    };
    try testing.expectEqual(placed.len, n.instance_name.items.len);
    for (placed, n.instance_name.items, 0..) |p, id, row| {
        try testing.expectEqualStrings(p[0], strings.resolve(id));
        const nets = n.instance_net.items[n.instance_net_start.items[row]..n.instance_net_start.items[row + 1]];
        try testing.expectEqual(p[1].len, nets.len);
        for (p[1], nets) |want_net, net| try testing.expectEqualStrings(want_net, strings.resolve(n.net_name.items[@backingInt(net)]));
    }
}

test "angle bus notation meets a library written d<1>" {
    // Oracle: the stated mapping `a[3]` to `a<3>`: a bus read in angle
    // notation names its bits d<1>, d<0>, so it meets a SPICE library whose
    // bus pins are D<1>, D<0>, against a SPICE twin written in angles; in
    // square notation the same top keeps d[1], d[0].
    const angle_cells =
        \\.subckt INV A Y VDD VSS
        \\M0 Y A VSS VSS nfet
        \\M1 Y A VDD VDD pfet
        \\.ends
        \\.subckt REG D<1> D<0> Q VDD VSS
        \\M0 Q D<1> VSS VSS nfet
        \\M1 Q D<0> VDD VDD pfet
        \\.ends
        \\
    ;
    const text =
        \\module TOP (d, q, VDD, VSS);
        \\  input [1:0] d;
        \\  REG r1 (.D(d), .Q(q), .VDD(VDD), .VSS(VSS));
        \\endmodule
        \\
    ;
    var diag: nl.Diagnostic = .{};
    var got = try fromVerilogOver(angle_cells, text, .{ .bus = .angle }, &diag);
    defer got.deinit();
    var want = try fromSpiceOver(angle_cells,
        \\.subckt TOP d<1> d<0> q VDD VSS
        \\Xr1 d<1> d<0> q VDD VSS REG
        \\.ends
        \\
    );
    defer want.deinit();
    try got.expectSame(&want);
    var square = try fromVerilogOver(angle_cells, text, .{}, &diag);
    defer square.deinit();
    try testing.expectEqualStrings("d[1]", square.ports[0]);
}

test "a macro that names far more than the text holds is TooLarge, not memory" {
    // Oracle: construct-from-answer, the bytes counted by hand: `a0` is 2
    // tokens and each `a<k>` twice `a<k-1>`, so `a15` is 2^16 tokens of
    // 32 B, 2 MiB; forty uses are 80 MiB of tokens from under 1 KiB of
    // text, past `verilogArenaBudget` (64 MiB and 512 B a byte). One use
    // (2 MiB) is within it, and reads to the subset's own refusal of `x`.
    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(gpa);
    try text.appendSlice(gpa, "`define a0 x x\n");
    for (1..16) |k| try text.print(gpa, "`define a{d} `a{d} `a{d}\n", .{ k, k - 1, k - 1 });
    const defines = text.items.len;
    try text.appendSlice(gpa, "module TOP (a);\ninput a;\nendmodule\n");
    for (0..40) |_| try text.appendSlice(gpa, "`a15 ");
    try testing.expect(nl.verilogArenaBudget(text.items.len) < 40 * (1 << 16) * 32);
    var diag: nl.Diagnostic = .{};
    try testing.expectError(error.TooLarge, fromVerilogOver(cells, text.items, .{}, &diag));
    const once = try std.mem.concat(gpa, u8, &.{ text.items[0..defines], "module TOP (a);\ninput a;\nendmodule\n`a15\n" });
    defer gpa.free(once);
    try testing.expectError(error.Unexpected, fromVerilogOver(cells, once, .{}, &diag));
}
