//! Prints the process-effect statements back as deck text: `pex_etch`,
//! `pex_sheet`, `pex_density`, `pex_colour`, `pex_profile` (table order),
//! then `pex_via`. In: `PexModels.effects` and `.via_effects`
//! (parse/process.zig). Out: lines the parser reads back to the same rows.
//!
//! Contents:
//! - `pub fn effects(p: *const Printer, models: *const PexModels, out: *std.ArrayList(u8)) PrintError!void`

const std = @import("std");
const assert = std.debug.assert;
const print_layers = @import("layers.zig");
const Printer = print_layers.Printer;
const PrintError = print_layers.PrintError;
const tables = @import("../tables.zig");
const PexModels = tables.PexModels;

/// Appends one line per process-effect row of `models` to `out`, each
/// value in its engine unit (nm, nm2, ohm, uA, or bare).
pub fn effects(p: *const Printer, models: *const PexModels, out: *std.ArrayList(u8)) PrintError!void {
    const a = p.arena;
    for (models.effects.items) |row| {
        try out.print(a, "{s} {s}", .{ row.effect.word(), row.layer });
        switch (row.effect) {
            .etch, .sheet => |t| try out.print(a, " widths {s} spacings {s} values {s}", .{
                try list(p, t.widths_nm, "nm"),
                try list(p, t.spacings_nm, "nm"),
                try list(p, t.values, if (row.effect == .sheet) "ohm" else "nm"),
            }),
            .density => |d| try out.print(a, " window {s}nm thickness {s}", .{ try p.number(d.window_nm), try points(p, d.points, "", "nm") }),
            .colour => |c| {
                try out.print(a, " masks [{s}, {s}] sheet [{s}ohm, {s}ohm]", .{ c.masks[0], c.masks[1], try p.number(c.sheet_ohm_sq[0]), try p.number(c.sheet_ohm_sq[1]) });
                if (c.shift_nm[0] != 0.0 or c.shift_nm[1] != 0.0) try out.print(a, " shift {s}nm {s}nm", .{ try p.number(c.shift_nm[0]), try p.number(c.shift_nm[1]) });
            },
            .profile => |f| {
                const other = f.air_gap_nm != 0.0 or f.damage_nm != 0.0;
                if (f.sidewall_deg != 90.0 or !other) try out.print(a, " sidewall {s}", .{try p.number(f.sidewall_deg)});
                if (f.air_gap_nm != 0.0) try out.print(a, " air_gap {s}nm", .{try p.number(f.air_gap_nm)});
                if (f.damage_nm != 0.0) try out.print(a, " damage {s}nm damage_k {s}", .{ try p.number(f.damage_nm), try p.number(f.damage_k) });
            },
        }
        try out.append(a, '\n');
    }
    for (models.via_effects.items) |row| {
        assert(row.area != null or row.coverage != null or row.current != null);
        try out.print(a, "pex_via {s}", .{row.layer});
        if (row.area) |t| try out.print(a, " area {s}", .{try points(p, t, "nm2", "ohm")});
        if (row.coverage) |t| try out.print(a, " coverage {s}", .{try points(p, t, "", "")});
        if (row.current) |t| try out.print(a, " current {s}", .{try points(p, t, "uA", "")});
        try out.append(a, '\n');
    }
}

// ---- private ----

/// `[v unit, ..]`.
fn list(p: *const Printer, xs: []const f64, unit: []const u8) PrintError![]const u8 {
    const texts = try p.arena.alloc([]const u8, xs.len);
    for (xs, texts) |x, *t| t.* = try std.fmt.allocPrint(p.arena, "{s}{s}", .{ try p.number(x), unit });
    return std.fmt.allocPrint(p.arena, "[{s}]", .{try std.mem.join(p.arena, ", ", texts)});
}

/// `[(x xu, y yu), ..]`.
fn points(p: *const Printer, xs: []const [2]f64, xu: []const u8, yu: []const u8) PrintError![]const u8 {
    const texts = try p.arena.alloc([]const u8, xs.len);
    for (xs, texts) |x, *t| t.* = try std.fmt.allocPrint(p.arena, "({s}{s}, {s}{s})", .{ try p.number(x[0]), xu, try p.number(x[1]), yu });
    return std.fmt.allocPrint(p.arena, "[{s}]", .{try std.mem.join(p.arena, ", ", texts)});
}
