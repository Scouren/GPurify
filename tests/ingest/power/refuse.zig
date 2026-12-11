//! Every refusal the UPF and CPF readers give, by code: each row is a
//! source, the line it must point at, its code and its error. A reader
//! that skipped what it does not lower would return an intent here, and
//! the row would fail.

const std = @import("std");
const testing = std.testing;
const ingest = @import("ingest");
const geom = @import("geom");
const intent = ingest.intent;
const gpa = testing.allocator;

const Format = enum { upf, cpf };

const Row = struct { format: Format, source: []const u8, line: u32, code: u16, err: intent.Error };

/// A supply that lowers: what most UPF rows build on.
const vdd = "create_supply_net VDD\ncreate_supply_port VDD\nconnect_supply_net VDD -ports VDD\nadd_port_state VDD -state {on 1.8}\n";

/// A one-domain CPF design that lowers, rows append before `end_design`.
const cpf_head = "set_design top\ncreate_power_nets -nets VDD -voltage 1.8\ncreate_ground_nets -nets VSS\ncreate_power_domain -name PD -default\nupdate_power_domain -name PD -primary_power_net VDD -primary_ground_net VSS\n";

const rows = [_]Row{
    // The Tcl surface, 1xx.
    .{ .format = .upf, .source = "create_power_domain PD -elements {a\n", .line = 1, .code = 101, .err = error.Malformed },
    .{ .format = .upf, .source = "create_supply_net [get_name]\n", .line = 1, .code = 102, .err = error.Refused },
    .{ .format = .upf, .source = "# ok\ncreate_supply_net $x\n", .line = 2, .code = 103, .err = error.Malformed },
    .{ .format = .upf, .source = "proc f {} {}\n", .line = 1, .code = 104, .err = error.Refused },
    .{ .format = .upf, .source = "foreach n {a b} {create_supply_net $n}\n", .line = 1, .code = 104, .err = error.Refused },
    .{ .format = .upf, .source = "create_supply_net {a}b\n", .line = 1, .code = 105, .err = error.Malformed },
    .{ .format = .upf, .source = "create_power_domain PD -elements \"{a\"\n", .line = 1, .code = 106, .err = error.Malformed },
    // A command's shape, 2xx.
    .{ .format = .upf, .source = "create_logic_port p\n", .line = 1, .code = 201, .err = error.Refused },
    .{ .format = .upf, .source = "set_port_attributes -ports a -attribute {x 1}\n", .line = 1, .code = 301, .err = error.Refused },
    .{ .format = .upf, .source = "create_supply_net VDD -resolve parallel\n", .line = 1, .code = 202, .err = error.Refused },
    .{ .format = .upf, .source = "create_power_domain PD -elements\n", .line = 1, .code = 203, .err = error.Malformed },
    .{ .format = .upf, .source = "create_supply_set S -update -update\n", .line = 1, .code = 204, .err = error.Malformed },
    .{ .format = .upf, .source = vdd ++ "create_power_domain PD\nset_domain_supply_net PD -primary_power_net VDD\n", .line = 6, .code = 205, .err = error.Malformed },
    .{ .format = .upf, .source = "create_supply_net\n", .line = 1, .code = 206, .err = error.Malformed },
    .{ .format = .upf, .source = vdd ++ "add_port_state VDD -state {on}\n", .line = 5, .code = 207, .err = error.Malformed },
    .{ .format = .upf, .source = vdd ++ "add_port_state VDD -state {hi 1.8V}\n", .line = 5, .code = 207, .err = error.Malformed },
    // What the words mean, 3xx.
    .{ .format = .upf, .source = "set_scope u_core\n", .line = 1, .code = 301, .err = error.Refused },
    .{ .format = .upf, .source = "upf_version 4.0\n", .line = 1, .code = 301, .err = error.Refused },
    .{ .format = .upf, .source = vdd ++ "add_port_state VDD -state {lo 1.2}\n", .line = 0, .code = 301, .err = error.Refused },
    .{ .format = .upf, .source = vdd ++ "create_power_domain PD\nset_isolation i -domain PD -isolation_power_net VDD -isolation_signal {a b}\n", .line = 6, .code = 301, .err = error.Refused },
    .{ .format = .upf, .source = "connect_supply_net VDD -ports VDD\n", .line = 1, .code = 302, .err = error.Malformed },
    .{ .format = .upf, .source = vdd ++ "create_power_domain PD\nset_isolation i -domain PD -isolation_signal en\n", .line = 6, .code = 205, .err = error.Malformed },
    .{ .format = .upf, .source = "create_supply_net VDD\ncreate_supply_net VDD\n", .line = 2, .code = 303, .err = error.Malformed },
    .{ .format = .upf, .source = vdd ++ "create_supply_set S -function {power VDD} -function {ground VDD}\n", .line = 0, .code = 304, .err = error.Malformed },
    .{ .format = .upf, .source = "create_supply_net VDD\n", .line = 0, .code = 306, .err = error.Malformed },
    // CPF.
    .{ .format = .cpf, .source = "create_analysis_view -name v\n", .line = 1, .code = 201, .err = error.Refused },
    .{ .format = .cpf, .source = cpf_head ++ "set_design sub\n", .line = 6, .code = 301, .err = error.Refused },
    .{ .format = .cpf, .source = cpf_head, .line = 5, .code = 205, .err = error.Malformed },
    .{ .format = .cpf, .source = cpf_head ++ "create_nominal_condition -name s -voltage 1.8 -state standby\nend_design\n", .line = 6, .code = 301, .err = error.Refused },
    .{ .format = .cpf, .source = cpf_head ++ "create_power_domain -name P2\ncreate_nominal_condition -name on -voltage 1.8\ncreate_power_mode -name M -domain_conditions {PD@on}\nend_design\n", .line = 8, .code = 301, .err = error.Refused },
    .{ .format = .cpf, .source = cpf_head ++ "create_isolation_rule -name i -from PD -isolation_condition {a & b}\nend_design\n", .line = 6, .code = 301, .err = error.Refused },
    .{ .format = .cpf, .source = cpf_head ++ "create_state_retention_rule -name r -domain PD -save_edge s\nend_design\n", .line = 6, .code = 205, .err = error.Malformed },
    .{ .format = .cpf, .source = cpf_head ++ "create_isolation_rule -name i -from PD -isolation_condition en\nend_design\n", .line = 6, .code = 205, .err = error.Malformed },
    .{ .format = .cpf, .source = cpf_head ++ "create_power_nets -nets VDD\nend_design\n", .line = 6, .code = 303, .err = error.Malformed },
};

// ---- tests ----

test "every refusal names its code, its line and its error" {
    // Oracle: spec example per code, the line counted by hand in each row;
    // the expected code is the catalogue's (tcl/root.zig `Code`).
    for (rows, 0..) |row, k| {
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        var strings: geom.StrTable = .empty;
        defer strings.deinit(gpa);
        var diag: intent.Diagnostic = .{};
        const got = switch (row.format) {
            .upf => ingest.upf.parseUpf(arena.allocator(), gpa, row.source, &strings, &diag),
            .cpf => ingest.cpf.parseCpf(arena.allocator(), gpa, row.source, &strings, &diag),
        };
        if (got) |_| {
            std.debug.print("row {d} read without a refusal\n", .{k});
            return error.TestExpectedRefusal;
        } else |e| {
            errdefer std.debug.print("row {d}: {s}\n", .{ k, diag.text() });
            try testing.expectEqual(row.err, e);
            try testing.expectEqual(row.code, diag.code);
            const name = if (row.format == .upf) "<upf>" else "<cpf>";
            const head = try std.fmt.allocPrint(arena.allocator(), "{s}:{d}: E{d} ", .{ name, row.line, row.code });
            try testing.expect(std.mem.startsWith(u8, diag.text(), head));
        }
    }
}

test "a set variable substitutes, an unset one is refused" {
    // Oracle: spec example (Tcl(n) rule 8 for a literal `set`).
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var strings: geom.StrTable = .empty;
    defer strings.deinit(gpa);
    var diag: intent.Diagnostic = .{};
    const got = try ingest.upf.parseUpf(arena.allocator(), gpa, "set n VDD\n" ++ vdd[0.."create_supply_net VDD\n".len] ++ "create_supply_port P\nconnect_supply_net ${n} -ports P\nadd_port_state P -state {on 0.9}\n", &strings, &diag);
    try testing.expectEqual(@as(usize, 1), got.supply.len);
    try testing.expectEqual(@as(f64, 900), got.domainVoltage(got.supply[0].domain).raw);
}

test "more supply voltages than voltage domains is refused, the limit itself reads" {
    // Oracle: construct-from-answer; intent.max_domains voltages are the
    // most the intent holds, one more is E301 at line 0 (the lowering).
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    for ([_]usize{ intent.max_domains, intent.max_domains + 1 }) |n| {
        var text: std.ArrayList(u8) = .empty;
        for (0..n) |k| try text.print(a, "create_supply_net V{d}\ncreate_supply_port V{d}\nconnect_supply_net V{d} -ports V{d}\nadd_port_state V{d} -state {{on {d}}}\n", .{ k, k, k, k, k, k + 1 });
        var strings: geom.StrTable = .empty;
        defer strings.deinit(gpa);
        var diag: intent.Diagnostic = .{};
        const got = ingest.upf.parseUpf(a, gpa, text.items, &strings, &diag);
        if (n == intent.max_domains) {
            try testing.expectEqual(n, (try got).supply.len);
        } else {
            try testing.expectError(error.Refused, got);
            try testing.expect(std.mem.startsWith(u8, diag.text(), "<upf>:0: E301 "));
        }
    }
}

test "load_upf and include need a directory" {
    // Oracle: construct-from-answer; bytes have no directory to read from.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var strings: geom.StrTable = .empty;
    defer strings.deinit(gpa);
    var diag: intent.Diagnostic = .{};
    try testing.expectError(error.Io, ingest.upf.parseUpf(arena.allocator(), gpa, "load_upf other.upf\n", &strings, &diag));
    try testing.expectEqualStrings("io: other.upf: no file system to read it from", diag.text());
    try testing.expectError(error.Io, ingest.cpf.parseCpf(arena.allocator(), gpa, "include other.cpf\n", &strings, &diag));
}
