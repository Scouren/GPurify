//! Pegasus PVL tokens → `Program` rows. A statement ends at `;`, or at a
//! line's end outside brackets when the next line does not open a `[`
//! block (the public decks leave `;` off some lines). Read: `layer_def`,
//! `layer_map`, `input_scale`, `unit -length u`, `text_layer`, `attach`,
//! the two-input `and`, `or` and `not`, `extent`, `select` with one relation,
//! `connect` with or without `-by`, `device` (device.zig), the LVS
//! supply, port, gate, text depth and device type options, and
//! `lvs_check_property` and `lvs_reduce_device` (compare.zig). Every other command is a `not_lowered`
//! row under its own name. Command and layer names are read in any case:
//! the PROBE3.0 deck declares `Gcut` and reads `GCut`. Cites
//! docs/src/reference/deck/svrf.md (PVL).
//!
//! Contents:
//! - `pub fn read(arena: Allocator, lines: []const Line, prog: *Program) Allocator.Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const program = @import("program.zig");
const Program = program.Program;
const Where = program.Where;
const Node = program.Node;
const Select = program.Select;
const none = program.none;
const lex = @import("lex.zig");
const Tokens = lex.Tokens;
const Line = @import("lines.zig").Line;
const cursor = @import("cursor.zig");
const Cursor = cursor.Cursor;
const Vars = cursor.Vars;
const Code = @import("code.zig").Code;
const layerName = @import("svrf/expr.zig").layerName;
const lvs = @import("svrf/lvs.zig");
const device = @import("device.zig");
const compare = @import("compare.zig");

/// Commands that set how a run reports: they change no check.
const run_control = [_][]const u8{ "mask_svdb_dir", "lvs_report_file", "lvs_report_max", "lvs_report_option" };

/// Commands that name layers and set none: refused, they lose no layer.
/// The first four connect; `lvs_` and `erc_` commands are the same.
const setless = [_][]const u8{ "connect", "sconnect", "soft_connect", "disconnect", "attach", "text_layer", "text_depth", "port", "device", "virtual_connect" };

/// Reads every statement of `lines` into `prog`.
pub fn read(arena: Allocator, lines: []const Line, prog: *Program) Allocator.Error!void {
    var toks: Tokens = .{};
    try lex.lex(arena, .pvl, lines, &toks);
    // A variable's value is never read: what names one is refused.
    var vars: Vars = .{};
    for (0..toks.len()) |i| if (i + 1 < toks.len() and std.ascii.eqlIgnoreCase(toks.text(@intCast(i)), "variable")) {
        try vars.map.put(arena, try std.ascii.allocLowerString(arena, toks.text(@intCast(i + 1))), null);
    };
    var start: u32 = 0;
    var steps: u32 = 0;
    while (start < toks.len()) : (steps += 1) {
        assert(steps <= toks.len());
        const end = statementEnd(&toks, start);
        assert(end > start);
        var last = end;
        if (isPunct(&toks, last - 1, ";")) last -= 1;
        var c: Cursor = .{ .toks = &toks, .lines = lines, .at = start, .end = last, .fold = true, .vars = &vars };
        if (last > start) try next(arena, &c, prog);
        start = end;
    }
}

// ---- private ----

fn statementEnd(toks: *const Tokens, start: u32) u32 {
    var depth: i32 = 0;
    var i = start;
    while (i < toks.len()) : (i += 1) {
        if (i > start and depth == 0 and toks.lines.items[i] != toks.lines.items[i - 1] and !isPunct(toks, i, "[")) return i;
        if (isPunct(toks, i, "[")) depth += 1;
        if (isPunct(toks, i, "]")) depth -= 1;
        if (depth == 0 and isPunct(toks, i, ";")) return i + 1;
    }
    return i;
}

fn isPunct(toks: *const Tokens, i: u32, p: []const u8) bool {
    return toks.tags.items[i] == .punct and std.mem.eql(u8, toks.text(i), p);
}

/// Reads one statement; what it could set is lost when it is refused or
/// not every line of it is read.
fn next(arena: Allocator, c: *Cursor, p: *Program) Allocator.Error!void {
    const start = c.*;
    const at = c.where(c.at);
    var seen: u32 = 0;
    for (c.toks.lines.items[c.at..c.end]) |l| seen += @intFromBool(c.lines[l].read);
    if (seen < c.end - c.at) {
        if (seen > 0) try p.refuse(arena, at, try std.fmt.allocPrint(arena, "`{s}`: part of it in a branch not read", .{try c.rest(arena)}), .E3809);
        return spoil(arena, start, p, at);
    }
    const before = p.stmts.len;
    try statement(arena, c, p);
    if (std.ascii.startsWithIgnoreCase(start.peek(), "lvs_")) for (start.at..start.end) |i| {
        const w = c.toks.text(@intCast(i));
        if (c.toks.tags.items[i] != .word or !c.vars.map.contains(try std.ascii.allocLowerString(arena, w))) continue;
        p.stmts.shrinkRetainingCapacity(before);
        try p.refuse(arena, at, try std.fmt.allocPrint(arena, "`{s}`: the variable {s}, whose value is not read", .{ try start.rest(arena), w }), .E3807);
        break;
    };
    for (p.stmts.items(.tag)[before..], p.stmts.items(.b)[before..]) |tag, b| {
        if (tag == .not_lowered and @as(Code, @fromBackingInt(@intCast(b))).refuses()) return spoil(arena, start, p, at);
    }
}

/// Appends a `lost` row for whatever a statement not read could set: its
/// output, which a command writes after its inputs, an option before or
/// after it; the layer of a `layer_def`; the units; what is connected.
fn spoil(arena: Allocator, c: Cursor, p: *Program, at: Where) Allocator.Error!void {
    assert(!c.done());
    const cmd = try std.ascii.allocLowerString(arena, c.peek());
    if (std.mem.eql(u8, cmd, "layer_map")) {
        const last = c.end - 1;
        const n = if (c.toks.tags.items[last] == .number) std.fmt.parseInt(u32, c.toks.text(last), 10) catch null else null;
        return p.stmt(arena, .lost, at, n orelse 0, @backingInt(if (n == null) program.Lost.numbers else .number));
    }
    if (std.mem.eql(u8, cmd, "input_scale")) return p.lose(arena, at, .precision, "");
    if (std.mem.eql(u8, cmd, "unit")) return p.lose(arena, at, .unit, "");
    for (setless, 0..) |s, k| if (std.mem.eql(u8, cmd, s)) return if (k < 4) p.lose(arena, at, .connect, "") else {};
    for ([_][]const u8{ "lvs_", "erc_" }) |s| if (std.mem.startsWith(u8, cmd, s)) return;
    // The last bare word, and the last of the run after the command.
    var run: ?u32 = null;
    var last: ?u32 = null;
    var in_run = true;
    for (c.at + 1..c.end) |i| {
        const bare = c.toks.tags.items[i] == .word and c.toks.text(@intCast(i))[0] != '-';
        if (bare) last = @intCast(i);
        if (bare and in_run) run = @intCast(i);
        if (!bare and run != null) in_run = false;
    }
    for ([_]?u32{ run, if (last != null and run != null and last.? == run.?) null else last }) |k| if (k) |i| {
        try p.lose(arena, at, .layer, p.name(try layerName(arena, p, c.toks.text(i))));
    };
}

fn statement(arena: Allocator, c: *Cursor, p: *Program) Allocator.Error!void {
    const at = c.where(c.at);
    if (try c.bad(arena)) |what| return p.refuse(arena, at, what, .E3801);
    const head = c.word() orelse return p.refuse(arena, at, try c.rest(arena), .E3802);
    const cmd = try std.ascii.allocLowerString(arena, head);
    for (run_control) |r| if (std.mem.eql(u8, r, cmd)) return p.refuse(arena, at, cmd, .N3851);
    if (std.mem.eql(u8, cmd, "layer_def")) {
        const name = c.word() orelse return p.refuse(arena, at, cmd, .E3802);
        const n = whole(c) orelse return p.refuse(arena, at, cmd, .E3802);
        if (!c.done()) return p.refuse(arena, at, cmd, .E3802);
        return p.stmt(arena, .layer, at, @backingInt(try layerName(arena, p, name)), try p.list(arena, &.{n}));
    }
    if (std.mem.eql(u8, cmd, "layer_map")) {
        const g = whole(c) orelse return p.refuse(arena, at, cmd, .E3804);
        if (!(c.eat("-datatype") or c.eat("-texttype"))) return p.refuse(arena, at, cmd, .E3804);
        const d = whole(c) orelse return p.refuse(arena, at, cmd, .E3804);
        const n = whole(c) orelse return p.refuse(arena, at, cmd, .E3802);
        if (!c.done() or g > std.math.maxInt(u16) or d > std.math.maxInt(u16)) return p.refuse(arena, at, cmd, .E3802);
        return p.stmt(arena, .layer_map, at, n, try p.list(arena, &.{ g, d }));
    }
    if (std.mem.eql(u8, cmd, "input_scale")) {
        const n = try c.number(arena, p) orelse return p.refuse(arena, at, cmd, .E3802);
        if (!c.done()) return p.refuse(arena, at, cmd, .E3802);
        return p.stmt(arena, .precision, at, @backingInt(n), 0);
    }
    if (std.mem.eql(u8, cmd, "unit")) {
        if (c.eat("-length") and c.eat("u") and c.done()) return p.refuse(arena, at, "unit -length u", .N3854);
        return p.refuse(arena, at, "unit (other than -length u)", .E3804);
    }
    if (std.mem.eql(u8, cmd, "text_layer")) {
        if (c.done()) return p.refuse(arena, at, cmd, .E3802);
        while (c.word()) |w| {
            if (w[0] == '-') return p.refuse(arena, at, try std.fmt.allocPrint(arena, "text_layer {s}", .{w}), .E3804);
            const id = @backingInt(try layerName(arena, p, w));
            try p.stmt(arena, .label, at, id, id);
        }
        return if (c.done()) {} else p.refuse(arena, at, cmd, .E3802);
    }
    if (std.mem.eql(u8, cmd, "attach")) {
        const t = c.word() orelse return p.refuse(arena, at, cmd, .E3802);
        const l = c.word() orelse return p.refuse(arena, at, cmd, .E3802);
        if (!c.done()) return p.refuse(arena, at, cmd, .E3802);
        return p.stmt(arena, .label, at, @backingInt(try layerName(arena, p, t)), @backingInt(try layerName(arena, p, l)));
    }
    if (std.mem.eql(u8, cmd, "and") or std.mem.eql(u8, cmd, "or") or std.mem.eql(u8, cmd, "not")) {
        const tag: Node.Tag = if (cmd[0] == 'a') .@"and" else if (cmd[0] == 'o') .@"or" else .not;
        return boolean(arena, c, p, at, cmd, tag);
    }
    if (std.mem.eql(u8, cmd, "extent")) {
        // `extent OUT;`: the layout's extent, as SVRF's bare `EXTENT`.
        const out = c.word() orelse return p.refuse(arena, at, cmd, .E3802);
        if (!c.done() or out[0] == '-') return p.refuse(arena, at, "extent (other than one output)", .E3804);
        const n = try p.node(arena, .{ .tag = .extent, .a = 0, .b = 0 });
        return p.stmt(arena, .derived, at, @backingInt(try layerName(arena, p, out)), @backingInt(n));
    }
    if (std.mem.eql(u8, cmd, "select")) return select(arena, c, p, at);
    if (std.mem.eql(u8, cmd, "connect")) return connect(arena, c, p, at);
    if (std.mem.eql(u8, cmd, "device")) return device.read(arena, c, p, at, cmd);
    if (std.mem.eql(u8, cmd, "lvs_power_name")) return lvs.supplies(arena, c, p, at, cmd, .power);
    if (std.mem.eql(u8, cmd, "lvs_ground_name")) return lvs.supplies(arena, c, p, at, cmd, .ground);
    if (std.mem.eql(u8, cmd, "lvs_check_property")) return compare.checkProperty(arena, c, p, at, cmd);
    if (std.mem.eql(u8, cmd, "lvs_reduce_device")) return compare.reduceDevice(arena, c, p, at, cmd);
    if (std.mem.eql(u8, cmd, "lvs_ignore_ports") or std.mem.eql(u8, cmd, "lvs_recognize_gates")) return lvsSwitch(arena, c, p, at, cmd);
    if (std.mem.eql(u8, cmd, "port")) return port(arena, c, p, at);
    if (std.mem.eql(u8, cmd, "text_depth")) {
        // `-primary`: the top cell's texts alone, GPurify's `layout text_depth top`.
        if (c.eat("-primary") and c.done()) return p.refuse(arena, at, "text_depth -primary", .N3855);
        return p.refuse(arena, at, "text_depth (other than -primary)", .E3804);
    }
    if (std.mem.eql(u8, cmd, "lvs_device_type")) return deviceType(arena, c, p, at);
    return p.refuse(arena, at, cmd, .E3803);
}

/// `port -text_layer A ...`: as SVRF `PORT LAYER TEXT A ...`.
fn port(arena: Allocator, c: *Cursor, p: *Program, at: Where) Allocator.Error!void {
    if (!c.eat("-text_layer")) return p.refuse(arena, at, "port (other than -text_layer)", .E3804);
    var layers: std.ArrayList(u32) = .empty;
    while (c.word()) |w| {
        if (w[0] == '-') return p.refuse(arena, at, try std.fmt.allocPrint(arena, "port -text_layer ... {s}", .{w}), .E3804);
        try layers.append(arena, @backingInt(try layerName(arena, p, w)));
    }
    if (!c.done() or layers.items.len == 0) return p.refuse(arena, at, "port", .E3802);
    assert(layers.items.len > 0);
    return p.stmt(arena, .control, at, @backingInt(program.Control.port_text), try p.list(arena, layers.items));
}

/// `lvs_device_type NMOS|PMOS M|MN|MP`: the element is a transistor, which
/// is how `device` already reads it (device.zig), so noted (N3854). Any
/// other type or element is refused by name.
fn deviceType(arena: Allocator, c: *Cursor, p: *Program, at: Where) Allocator.Error!void {
    const kind = c.word() orelse return p.refuse(arena, at, "lvs_device_type", .E3802);
    const element = c.word() orelse return p.refuse(arena, at, "lvs_device_type", .E3802);
    if (!c.done()) return p.refuse(arena, at, "lvs_device_type", .E3802);
    const what = try std.fmt.allocPrint(arena, "lvs_device_type {s} {s}", .{ try std.ascii.allocUpperString(arena, kind), try std.ascii.allocUpperString(arena, element) });
    const mos = std.ascii.eqlIgnoreCase(kind, "NMOS") or std.ascii.eqlIgnoreCase(kind, "PMOS");
    const transistor = for ([_][]const u8{ "M", "MN", "MP" }) |e| {
        if (std.ascii.eqlIgnoreCase(element, e)) break true;
    } else false;
    assert(what.len > 0);
    return p.refuse(arena, at, what, if (mos and transistor) .N3854 else .E3804);
}

/// `lvs_ignore_ports yes|no` and `lvs_recognize_gates -all|-none`, as
/// SVRF's `LVS IGNORE PORTS` and `LVS RECOGNIZE GATES`: the value GPurify
/// takes without it is noted (N3855).
fn lvsSwitch(arena: Allocator, c: *Cursor, p: *Program, at: Where, cmd: []const u8) Allocator.Error!void {
    assert(cmd.len > 0);
    const value = try std.ascii.allocLowerString(arena, c.word() orelse "");
    if (!c.done()) return p.refuse(arena, at, cmd, .E3802);
    const ports = cmd[4] == 'i';
    const on = if (ports) std.mem.eql(u8, value, "yes") else std.mem.eql(u8, value, "-all");
    const off = if (ports) std.mem.eql(u8, value, "no") else std.mem.eql(u8, value, "-none");
    const what = try std.fmt.allocPrint(arena, "{s} {s}", .{ cmd, value });
    if (off) return p.refuse(arena, at, what, .N3855);
    if (!on) return p.refuse(arena, at, what, .E3804);
    const control: program.Control = if (ports) .ignore_ports else .recognize_gates;
    return p.stmt(arena, .control, at, @backingInt(control), try p.list(arena, &.{1}));
}

/// `and A B OUT`: two inputs, then the output.
fn boolean(arena: Allocator, c: *Cursor, p: *Program, at: Where, cmd: []const u8, tag: Node.Tag) Allocator.Error!void {
    var words: [3][]const u8 = undefined;
    for (&words) |*w| w.* = c.word() orelse return p.refuse(arena, at, try std.fmt.allocPrint(arena, "{s} (other than two inputs and an output)", .{cmd}), .E3804);
    if (!c.done()) return p.refuse(arena, at, try std.fmt.allocPrint(arena, "{s} (other than two inputs and an output)", .{cmd}), .E3804);
    for (words) |w| if (w[0] == '-') return p.refuse(arena, at, try std.fmt.allocPrint(arena, "{s} {s}", .{ cmd, w }), .E3804);
    const a = try leaf(arena, p, words[0]);
    const b = try leaf(arena, p, words[1]);
    const n = try p.node(arena, .{ .tag = tag, .a = @backingInt(a), .b = @backingInt(b) });
    return p.stmt(arena, .derived, at, @backingInt(try layerName(arena, p, words[2])), @backingInt(n));
}

/// `select -interact [-not] A B OUT`, or `-inside`, `-outside`, `-enclose`.
fn select(arena: Allocator, c: *Cursor, p: *Program, at: Where) Allocator.Error!void {
    var how: ?Select = null;
    var negate = false;
    var words: [3][]const u8 = undefined;
    var n: usize = 0;
    while (c.word()) |w| {
        if (w[0] != '-') {
            if (n == words.len) return p.refuse(arena, at, "select (more than two inputs and an output)", .E3804);
            words[n] = w;
            n += 1;
            continue;
        }
        const option = try std.ascii.allocLowerString(arena, w);
        const table = [_]struct { []const u8, Select }{ .{ "-interact", .interact }, .{ "-inside", .inside }, .{ "-outside", .outside }, .{ "-enclose", .enclose } };
        const found = for (table) |row| {
            if (std.mem.eql(u8, row[0], option)) break row[1];
        } else null;
        if (found) |s| {
            if (how != null) return p.refuse(arena, at, "select (two relations)", .E3804);
            how = s;
        } else if (std.mem.eql(u8, option, "-not")) {
            negate = true;
        } else return p.refuse(arena, at, try std.fmt.allocPrint(arena, "select {s}", .{option}), .E3804);
    }
    if (!c.done() or n != 3 or how == null) return p.refuse(arena, at, "select", .E3802);
    const a = try leaf(arena, p, words[0]);
    const b = try leaf(arena, p, words[1]);
    const extra = try p.list(arena, &.{ @backingInt(how.?), @intFromBool(negate), @backingInt(b) });
    const node = try p.node(arena, .{ .tag = .select, .a = @backingInt(a), .b = extra });
    return p.stmt(arena, .derived, at, @backingInt(try layerName(arena, p, words[2])), @backingInt(node));
}

/// `connect A B [-by V]`.
fn connect(arena: Allocator, c: *Cursor, p: *Program, at: Where) Allocator.Error!void {
    var layers: std.ArrayList(u32) = .empty;
    var via: u32 = none;
    while (c.word()) |w| {
        if (std.ascii.eqlIgnoreCase(w, "-by")) {
            const v = c.word() orelse return p.refuse(arena, at, "connect", .E3802);
            via = @backingInt(try layerName(arena, p, v));
            continue;
        }
        if (w[0] == '-') return p.refuse(arena, at, try std.fmt.allocPrint(arena, "connect {s}", .{w}), .E3804);
        try layers.append(arena, @backingInt(try layerName(arena, p, w)));
    }
    if (!c.done() or layers.items.len != 2) return p.refuse(arena, at, "connect", .E3802);
    return p.stmt(arena, .connect, at, via, try p.list(arena, layers.items));
}

fn leaf(arena: Allocator, p: *Program, word: []const u8) Allocator.Error!program.NodeId {
    return p.node(arena, .{ .tag = .layer, .a = @backingInt(try layerName(arena, p, word)), .b = 0 });
}

fn whole(c: *Cursor) ?u32 {
    if (c.done() or c.toks.tags.items[c.at] != .number) return null;
    const v = std.fmt.parseInt(u32, c.toks.text(c.at), 10) catch return null;
    c.at += 1;
    return v;
}
