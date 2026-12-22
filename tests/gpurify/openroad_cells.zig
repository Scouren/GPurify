//! An extracted circuit as OpenROAD's inputs: a Verilog module that places
//! one cell per device, and the LEF and liberty of those cells. In: a
//! `Subckt` (gpurify.subckt_build). Out: three texts, so `link_design`
//! gives every device terminal a pin for a SPEF file to annotate.
//!
//! Contents:
//! - `pub const Files = struct { verilog, lef, lib }`
//! - `pub const Joined = enum { every_net, portless_nets }`
//! - `pub fn filesOf(a: Allocator, s: *const Subckt, top: []const u8, ports: []const u32, direction: []const u8, joined: Joined) !Files`

const std = @import("std");
const Allocator = std.mem.Allocator;
const ex = @import("gpurify").@"export";
const Subckt = ex.subckt.Subckt;

pub const Files = struct { verilog: []const u8, lef: []const u8, lib: []const u8 };

/// Which nets' device terminals the module connects: every net's, or only
/// those of the nets with no port, the ones a `*D_NET` lists pins for (the
/// flat SPEF of a net with a port lists the port alone).
pub const Joined = enum { every_net, portless_nets };

/// Module `top` of `s`, its nets `ports` input ports; a cell per device
/// model, each terminal a pin of 0 fF and liberty direction `direction`.
pub fn filesOf(a: Allocator, s: *const Subckt, top: []const u8, ports: []const u32, direction: []const u8, joined: Joined) !Files {
    var v: std.Io.Writer.Allocating = .init(a);
    var cell_lef: std.Io.Writer.Allocating = .init(a);
    var cell_lib: std.Io.Writer.Allocating = .init(a);
    try v.writer.print("module {s} (", .{top});
    for (ports, 0..) |id, k| try v.writer.print("{s}{s}", .{ if (k > 0) ", " else "", s.net_name.items[id].? });
    try v.writer.writeAll(");\n");
    for (ports) |id| try v.writer.print("  input {s};\n", .{s.net_name.items[id].?});
    try cell_lef.writer.writeAll("VERSION 5.8 ;\nUNITS\n  DATABASE MICRONS 1000 ;\nEND UNITS\nLAYER met1\n  TYPE ROUTING ;\n  DIRECTION HORIZONTAL ;\n  PITCH 0.34 ;\n  WIDTH 0.14 ;\nEND met1\n");
    try cell_lib.writer.writeAll("library (cells) {\n  delay_model : table_lookup;\n  time_unit : \"1ns\";\n  voltage_unit : \"1V\";\n  current_unit : \"1mA\";\n  pulling_resistance_unit : \"1kohm\";\n  leakage_power_unit : \"1nW\";\n  capacitive_load_unit (1,ff);\n");
    for (0..s.deviceCount()) |d| {
        const model = s.device_model.items[d];
        try v.writer.print("  {s} {s} (", .{ model, s.device_name.items[d] });
        for (s.terminalsOf(d).nets, 0..) |n, position| {
            const name = if (joined == .every_net or s.pin_node.items[n] == .ground) s.net_name.items[n].? else "";
            try v.writer.print("{s}.{s}({s})", .{ if (position > 0) ", " else "", try pinOf(a, s, d, position), name });
        }
        try v.writer.writeAll(");\n");
        // One cell per model, its first device's pins.
        const seen = for (0..d) |e| {
            if (std.mem.eql(u8, s.device_model.items[e], model)) break true;
        } else false;
        if (seen) continue;
        try cell_lef.writer.print("MACRO {s}\n  CLASS CORE ;\n  SIZE 1 BY 1 ;\n", .{model});
        try cell_lib.writer.print("  cell ({s}) {{\n    area : 1;\n", .{model});
        for (0..s.terminalsOf(d).nets.len) |position| {
            const pin = try pinOf(a, s, d, position);
            try cell_lef.writer.print("  PIN {s}\n    DIRECTION INOUT ;\n    PORT\n      LAYER met1 ;\n        RECT 0 0 0.1 0.1 ;\n    END\n  END {s}\n", .{ pin, pin });
            try cell_lib.writer.print("    pin ({s}) {{ direction : {s}; capacitance : 0; }}\n", .{ pin, direction });
        }
        try cell_lef.writer.print("END {s}\n", .{model});
        try cell_lib.writer.writeAll("  }\n");
    }
    try v.writer.writeAll("endmodule\n");
    try cell_lef.writer.writeAll("END LIBRARY\n");
    try cell_lib.writer.writeAll("}\n");
    return .{ .verilog = v.written(), .lef = cell_lef.written(), .lib = cell_lib.written() };
}

// ---- private ----

fn pinOf(a: Allocator, s: *const Subckt, d: usize, position: usize) ![]const u8 {
    var pin: std.Io.Writer.Allocating = .init(a);
    try ex.subckt.writePin(&pin.writer, s.device_kind.items[d], @intCast(position));
    return pin.written();
}
