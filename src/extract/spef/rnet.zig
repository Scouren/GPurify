//! A SPEF file's reduced nets (IEEE 1481 `*R_NET`, P32) read into a table:
//! per net its total capacitance, driver, pi model and loads with their
//! delays. In: the file's text. Out: those values in fF, Ω and fs. New;
//! foreign.zig's reader, which builds a network, refuses `*R_NET`.
//!
//! Read: `*C_UNIT`, `*R_UNIT`, `*T_UNIT`, and each `*R_NET`
//! block's `*DRIVER`, `*C2_R1_C1` and `*RC` lines (`*CELL` is skipped, so
//! are a load's pole-residue terms after its delay); every other line,
//! `*D_NET` blocks included, is skipped. A `min:typ:max` triplet reads as
//! its typical value. Names are unescaped once; a `*NAME_MAP` index is
//! refused (`Unsupported`), not resolved.
//!
//! Contents:
//! - `pub const ReducedRead = struct`, `deinit`, `text`, `loadsOf`
//! - `pub fn readReducedInto(gpa: Allocator, text: []const u8, out: *ReducedRead, diag: *Diagnostic) Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const foreign = @import("../foreign.zig");
const Error = foreign.Error;
const Diagnostic = foreign.Diagnostic;

/// Every `*R_NET` of a file, in file order; the loads CSR by `load_start`
/// (one longer than the nets). Names live in `bytes`, as `[start, end)`.
pub const ReducedRead = struct {
    bytes: std.ArrayList(u8) = .empty,
    net_name: std.ArrayList([2]u32) = .empty,
    driver: std.ArrayList([2]u32) = .empty,
    total_ff: std.ArrayList(f64) = .empty,
    /// `C2` (at the driver), `R1`, `C1`: fF, Ω, fF.
    pi: std.ArrayList([3]f64) = .empty,
    load_start: std.ArrayList(u32) = .empty,
    load_pin: std.ArrayList([2]u32) = .empty,
    load_elmore_fs: std.ArrayList(f64) = .empty,

    pub fn deinit(r: *ReducedRead, gpa: Allocator) void {
        inline for (@typeInfo(ReducedRead).@"struct".field_names) |f| @field(r, f).deinit(gpa);
    }

    /// The text of a name a column holds.
    pub fn text(r: *const ReducedRead, span: [2]u32) []const u8 {
        return r.bytes.items[span[0]..span[1]];
    }

    /// Net `row`'s loads: pin names and delays.
    pub fn loadsOf(r: *const ReducedRead, row: usize) struct { pin: []const [2]u32, elmore_fs: []const f64 } {
        const from = r.load_start.items[row];
        const to = r.load_start.items[row + 1];
        return .{ .pin = r.load_pin.items[from..to], .elmore_fs = r.load_elmore_fs.items[from..to] };
    }
};

const max_tokens = 8;

/// Reads `text`'s reduced nets into `out` (cleared). Errors: foreign.zig's
/// `Error`, with the line and token in `diag`: `Malformed` for a block
/// missing its driver or pi model, a line of the wrong length or a load
/// outside `*LOADS`; `NoNets` for a file with no `*R_NET`.
pub fn readReducedInto(gpa: Allocator, text: []const u8, out: *ReducedRead, diag: *Diagnostic) Error!void {
    inline for (@typeInfo(ReducedRead).@"struct".field_names) |f| @field(out, f).clearRetainingCapacity();
    try out.load_start.append(gpa, 0);
    var cap_unit: f64 = 1e3;
    var res_unit: f64 = 1.0;
    var time_unit: f64 = 1e6;
    // Inside an `*R_NET`: whether its driver and pi model came, and
    // whether `*LOADS` began.
    var open = false;
    var seen_driver = false;
    var seen_pi = false;
    var in_loads = false;
    var lines = std.mem.splitScalar(u8, text, '\n');
    var line: u32 = 0;
    while (lines.next()) |raw| {
        line += 1;
        diag.* = .{ .line = line };
        const body = if (std.mem.find(u8, raw, "//")) |cut| raw[0..cut] else raw;
        var tokens_buf: [max_tokens][]const u8 = undefined;
        var it = std.mem.tokenizeAny(u8, body, " \t\r");
        var count: usize = 0;
        while (it.next()) |t| : (count += 1) {
            if (count < max_tokens) tokens_buf[count] = t;
        }
        if (count == 0) continue;
        const tokens = tokens_buf[0..@min(count, max_tokens)];
        const head = tokens[0];
        diag.token = head;
        if (eql(head, "*C_UNIT")) {
            cap_unit = try unit(tokens, count, &.{ .{ "PF", 1e3 }, .{ "FF", 1.0 } }, diag);
        } else if (eql(head, "*R_UNIT")) {
            res_unit = try unit(tokens, count, &.{ .{ "OHM", 1.0 }, .{ "KOHM", 1e3 } }, diag);
        } else if (eql(head, "*T_UNIT")) {
            time_unit = try unit(tokens, count, &.{ .{ "NS", 1e6 }, .{ "PS", 1e3 } }, diag);
        } else if (eql(head, "*R_NET")) {
            if (open or count < 3) return error.Malformed;
            try out.net_name.append(gpa, try name(gpa, out, tokens[1], diag));
            try out.total_ff.append(gpa, try value(tokens[2], cap_unit, diag));
            open = true;
            seen_driver = false;
            seen_pi = false;
            in_loads = false;
        } else if (!open) {
            continue;
        } else if (eql(head, "*DRIVER")) {
            if (count != 2 or seen_driver) return error.Malformed;
            try out.driver.append(gpa, try name(gpa, out, tokens[1], diag));
            seen_driver = true;
        } else if (eql(head, "*CELL")) {
            if (count != 2) return error.Malformed;
        } else if (eql(head, "*C2_R1_C1")) {
            if (count != 4 or seen_pi) return error.Malformed;
            try out.pi.append(gpa, .{ try value(tokens[1], cap_unit, diag), try value(tokens[2], res_unit, diag), try value(tokens[3], cap_unit, diag) });
            seen_pi = true;
        } else if (eql(head, "*LOADS")) {
            if (count != 1 or in_loads) return error.Malformed;
            in_loads = true;
        } else if (eql(head, "*RC")) {
            if (count < 3 or !in_loads) return error.Malformed;
            try out.load_pin.append(gpa, try name(gpa, out, tokens[1], diag));
            try out.load_elmore_fs.append(gpa, try value(tokens[2], time_unit, diag));
        } else if (eql(head, "*END")) {
            if (!seen_driver or !seen_pi) return error.Malformed;
            try out.load_start.append(gpa, @intCast(out.load_pin.items.len));
            open = false;
        } else return error.Malformed;
    }
    if (open) return error.Malformed;
    diag.* = .{};
    if (out.net_name.items.len == 0) return error.NoNets;
    assert(out.driver.items.len == out.net_name.items.len and out.pi.items.len == out.net_name.items.len);
}

// ---- private ----

fn eql(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}

/// A `*X_UNIT <number> <name>` line's scale to fF, Ω or fs.
fn unit(tokens: []const []const u8, count: usize, scales: []const struct { []const u8, f64 }, diag: *Diagnostic) Error!f64 {
    if (count != 3) return error.Malformed;
    diag.token = tokens[2];
    const scale = for (scales) |s| {
        if (std.ascii.eqlIgnoreCase(s[0], tokens[2])) break s[1];
    } else return error.UnknownUnit;
    diag.token = tokens[1];
    return (foreign.number(tokens[1]) orelse return error.BadNumber) * scale;
}

/// A value, or a triplet's typical one, times `scale`.
fn value(token: []const u8, scale: f64, diag: *Diagnostic) Error!f64 {
    diag.token = token;
    var parts = std.mem.splitScalar(u8, token, ':');
    const first = parts.first();
    const typical = if (parts.next()) |typ| blk: {
        _ = parts.next() orelse return error.Malformed;
        break :blk typ;
    } else first;
    return (foreign.number(typical) orelse return error.BadNumber) * scale;
}

/// A name, unescaped, appended to `out.bytes`; a name-map index refused.
fn name(gpa: Allocator, out: *ReducedRead, raw: []const u8, diag: *Diagnostic) Error![2]u32 {
    diag.token = raw;
    if (raw.len > 0 and raw[0] == '*') return error.Unsupported;
    var scratch: std.heap.ArenaAllocator = .init(gpa);
    defer scratch.deinit();
    const plain = try foreign.unescape(scratch.allocator(), raw);
    const start: u32 = @intCast(out.bytes.items.len);
    try out.bytes.appendSlice(gpa, plain);
    return .{ start, @intCast(out.bytes.items.len) };
}

// ---- tests ----

test "a reduced net reads in fF, ohms and fs, a triplet as its typical value" {
    // Oracle: the IEEE 1481 `*R_NET` grammar (r_net, driver_reduc,
    // pi_model, load_desc) worked by hand: 1 PF is 1000 fF, 1 KOHM 1000 Ω,
    // 1 PS 1000 fs; a `*D_NET` beside it is skipped; a block without its
    // pi model is Malformed at its `*END`.
    const gpa = std.testing.allocator;
    const text =
        \\*C_UNIT 1 PF
        \\*R_UNIT 1 KOHM
        \\*T_UNIT 1 PS
        \\*D_NET B 0.5
        \\*CAP
        \\1 B 0.5
        \\*END
        \\*R_NET A 0.003
        \\*DRIVER A
        \\*CELL PORT
        \\*C2_R1_C1 0.001 0.04 0.002:0.002:0.0025
        \\*LOADS
        \\*RC M0:g 0.5
        \\*RC M1:g 1.5 // a comment
        \\*END
        \\
    ;
    var r: ReducedRead = .{};
    defer r.deinit(gpa);
    var diag: Diagnostic = .{};
    try readReducedInto(gpa, text, &r, &diag);
    try std.testing.expectEqual(1, r.net_name.items.len);
    try std.testing.expectEqualStrings("A", r.text(r.net_name.items[0]));
    try std.testing.expectEqualStrings("A", r.text(r.driver.items[0]));
    try std.testing.expectApproxEqRel(3.0, r.total_ff.items[0], 1e-15);
    try std.testing.expectApproxEqRel(1.0, r.pi.items[0][0], 1e-15);
    try std.testing.expectApproxEqRel(40.0, r.pi.items[0][1], 1e-15);
    try std.testing.expectApproxEqRel(2.0, r.pi.items[0][2], 1e-15);
    const loads = r.loadsOf(0);
    try std.testing.expectEqualStrings("M1:g", r.text(loads.pin[1]));
    try std.testing.expectApproxEqRel(500.0, loads.elmore_fs[0], 1e-15);
    try std.testing.expectApproxEqRel(1500.0, loads.elmore_fs[1], 1e-15);
    const missing = try std.mem.replaceOwned(u8, gpa, text, "*C2_R1_C1 0.001 0.04 0.002:0.002:0.0025\n", "");
    defer gpa.free(missing);
    try std.testing.expectError(error.Malformed, readReducedInto(gpa, missing, &r, &diag));
    try std.testing.expectEqualStrings("*END", diag.token);
}
