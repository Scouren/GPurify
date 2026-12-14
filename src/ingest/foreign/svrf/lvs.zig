//! SVRF's LVS option statements → `control` rows: the supply names, the
//! reduction laws, gate recognition, ports, the supply-error abort, the
//! component type and subtype properties and the name case, each
//! where GPurify's own LVS control states it (docs/src/reference/deck/
//! lvs-controls.md names the Calibre statement it follows). An option set
//! to what GPurify does without it is noted (N3855); a value GPurify has no
//! control for is refused by name (E3804). Cites
//! docs/src/reference/deck/svrf.md (LVS options).
//!
//! Contents:
//! - `pub fn read(arena: Allocator, c: *Cursor, p: *Program, at: Where, name: []const u8) Allocator.Error!bool`
//! - `pub fn supplies(arena: Allocator, c: *Cursor, p: *Program, at: Where, name: []const u8, control: Control) Allocator.Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const program = @import("../program.zig");
const Program = program.Program;
const Where = program.Where;
const Control = program.Control;
const Cursor = @import("../cursor.zig").Cursor;
const layerName = @import("expr.zig").layerName;

/// An option that is on or off: its control, and whether GPurify's default
/// is on (then `YES` is the default, else `NO`).
const Switch = struct { name: []const u8, control: Control, default_on: bool };

const switches = [_]Switch{
    .{ .name = "LVS REDUCE PARALLEL MOS", .control = .reduce_parallel, .default_on = true },
    .{ .name = "LVS REDUCE SERIES MOS", .control = .reduce_series, .default_on = true },
    .{ .name = "LVS REDUCE SEMI SERIES MOS", .control = .reduce_semi_series, .default_on = false },
    .{ .name = "LVS IGNORE PORTS", .control = .ignore_ports, .default_on = false },
    .{ .name = "LVS ABORT ON SUPPLY ERROR", .control = .abort_on_supply_error, .default_on = false },
};

/// Reads statement `name` when it is an LVS option this file lowers, its
/// keywords consumed; false, nothing appended, when it is not.
pub fn read(arena: Allocator, c: *Cursor, p: *Program, at: Where, name: []const u8) Allocator.Error!bool {
    assert(name.len > 0);
    const rows_before = p.stmts.len;
    const known = try one(arena, c, p, at, name);
    assert(known == (p.stmts.len > rows_before));
    return known;
}

/// `LVS POWER NAME a b ...` and `LVS GROUND NAME` (PVL `lvs_power_name`,
/// `lvs_ground_name`): names, quoted or bare; a pattern (`?`, `*`) is
/// refused, as GPurify names a supply in full.
pub fn supplies(arena: Allocator, c: *Cursor, p: *Program, at: Where, name: []const u8, control: Control) Allocator.Error!void {
    assert(name.len > 0);
    var names: std.ArrayList(u32) = .empty;
    var turns: u32 = 0;
    while (!c.done()) : (turns += 1) {
        assert(turns < c.end);
        const t = c.toks.text(c.at);
        const text = switch (c.toks.tags.items[c.at]) {
            .word, .number => t,
            .string => t[1 .. t.len - 1],
            else => return p.refuse(arena, at, name, .E3802),
        };
        c.at += 1;
        if (text.len == 0 or std.mem.indexOfAny(u8, text, "?*\"") != null) return p.refuse(arena, at, try std.fmt.allocPrint(arena, "{s} {s} (a pattern)", .{ name, text }), .E3804);
        try names.append(arena, @backingInt(try p.intern(arena, text)));
    }
    if (names.items.len == 0) return p.refuse(arena, at, name, .E3802);
    return p.stmt(arena, .control, at, @backingInt(control), try p.list(arena, names.items));
}

// ---- private ----

fn one(arena: Allocator, c: *Cursor, p: *Program, at: Where, name: []const u8) Allocator.Error!bool {
    if (std.mem.eql(u8, name, "LVS POWER NAME") or std.mem.eql(u8, name, "LVS GROUND NAME")) {
        try supplies(arena, c, p, at, name, if (name[4] == 'P') .power else .ground);
        return true;
    }
    if (std.mem.eql(u8, name, "PORT LAYER TEXT")) {
        var layers: std.ArrayList(u32) = .empty;
        while (c.word()) |w| try layers.append(arena, @backingInt(try layerName(arena, p, w)));
        if (!c.done() or layers.items.len == 0) try p.refuse(arena, at, name, .E3802) else try p.stmt(arena, .control, at, @backingInt(Control.port_text), try p.list(arena, layers.items));
        return true;
    }
    if (std.mem.eql(u8, name, "LVS RECOGNIZE GATES")) {
        const value = c.word() orelse "";
        if (!c.done()) {
            try p.refuse(arena, at, name, .E3802);
        } else if (std.ascii.eqlIgnoreCase(value, "ALL")) {
            try p.stmt(arena, .control, at, @backingInt(Control.recognize_gates), try p.list(arena, &.{1}));
        } else if (std.ascii.eqlIgnoreCase(value, "NONE")) {
            try p.refuse(arena, at, "LVS RECOGNIZE GATES NONE", .N3855);
        } else try p.refuse(arena, at, try std.fmt.allocPrint(arena, "{s} {s}", .{ name, value }), .E3804);
        return true;
    }
    if (std.mem.eql(u8, name, "LVS COMPONENT TYPE PROPERTY") or std.mem.eql(u8, name, "LVS COMPONENT SUBTYPE PROPERTY")) {
        // A device's kind from its element and its model from the model
        // name, as GPurify's `device` rows state them: the default.
        const value = c.word() orelse "";
        const default = if (name["LVS COMPONENT ".len] == 'T') "element" else "model";
        const what = try std.fmt.allocPrint(arena, "{s} {s}", .{ name, value });
        if (!c.done()) try p.refuse(arena, at, name, .E3802) else if (std.ascii.eqlIgnoreCase(value, default)) try p.refuse(arena, at, what, .N3855) else try p.refuse(arena, at, what, .E3804);
        return true;
    }
    if (std.mem.eql(u8, name, "LVS FILTER UNUSED MOS")) {
        const value = c.word() orelse "";
        // Which options `YES` applies is not public; `NO` filters nothing.
        if (!c.done()) try p.refuse(arena, at, name, .E3802) else if (std.ascii.eqlIgnoreCase(value, "NO")) try p.refuse(arena, at, "LVS FILTER UNUSED MOS NO", .N3855) else try p.refuse(arena, at, try std.fmt.allocPrint(arena, "{s} {s}", .{ name, value }), .E3804);
        return true;
    }
    if (std.mem.eql(u8, name, "LAYOUT CASE") or std.mem.eql(u8, name, "SOURCE CASE")) {
        // `YES`: names compared with their case, as GPurify compares them;
        // `NO` is the run's `--case insensitive`, which no deck line sets.
        const value = c.word() orelse "";
        const what = try std.fmt.allocPrint(arena, "{s} {s}", .{ name, try std.ascii.allocUpperString(arena, value) });
        if (!c.done()) try p.refuse(arena, at, name, .E3802) else if (std.ascii.eqlIgnoreCase(value, "YES")) try p.refuse(arena, at, what, .N3855) else try p.refuse(arena, at, what, .E3804);
        return true;
    }
    for (switches) |s| if (std.mem.eql(u8, name, s.name)) {
        const value = c.word() orelse "";
        const yes = std.ascii.eqlIgnoreCase(value, "YES");
        if (!c.done() or !(yes or std.ascii.eqlIgnoreCase(value, "NO"))) {
            try p.refuse(arena, at, name, .E3802);
        } else if (yes == s.default_on and s.control != .reduce_parallel and s.control != .reduce_series) {
            try p.refuse(arena, at, try std.fmt.allocPrint(arena, "{s} {s}", .{ name, if (yes) "YES" else "NO" }), .N3855);
        } else try p.stmt(arena, .control, at, @backingInt(s.control), try p.list(arena, &.{@intFromBool(yes)}));
        return true;
    };
    return false;
}
