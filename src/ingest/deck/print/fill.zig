//! Prints a `fill` line back as deck text: the required keys, then each
//! optional key the line states, in the order the parser reads them
//! (parse/fill.zig). In: one `FillSpec`. Out: one line the parser reads
//! back to the same row.
//!
//! Contents:
//! - `pub fn fill(p: *const Printer, f: FillSpec, out: *std.ArrayList(u8)) PrintError!void`

const std = @import("std");
const assert = std.debug.assert;
const print_layers = @import("layers.zig");
const Printer = print_layers.Printer;
const PrintError = print_layers.PrintError;
const FillSpec = @import("../tables.zig").FillSpec;

/// `f` as one `fill` line, newline included.
pub fn fill(p: *const Printer, f: FillSpec, out: *std.ArrayList(u8)) PrintError!void {
    assert(f.sizes.len >= 1);
    assert(f.space > 0 and f.keep >= 0);
    const a = p.arena;
    const sizes = try a.alloc([]const u8, f.sizes.len);
    for (f.sizes, sizes) |s, *text| text.* = try p.dbu(s);
    const size = if (sizes.len == 1) sizes[0] else try std.fmt.allocPrint(a, "[{s}]", .{try std.mem.join(a, ", ", sizes)});
    try out.print(a, "fill {s} for {s} size {s} space {s} keep {s} avoid [{s}]", .{ f.layer, f.density, size, try p.dbu(f.space), try p.dbu(f.keep), try std.mem.join(a, ", ", f.avoid) });
    if (f.keep_by.len > 0) {
        const pairs = try a.alloc([]const u8, f.keep_by.len);
        for (f.keep_by, pairs) |k, *text| text.* = try std.fmt.allocPrint(a, "({s}, {s})", .{ k.layer, try p.dbu(k.keep) });
        try out.print(a, " keep_by [{s}]", .{try std.mem.join(a, ", ", pairs)});
    }
    if (f.stagger > 0) try out.print(a, " stagger {s}", .{try p.dbu(f.stagger)});
    if (f.cover_density) |v| try out.print(a, " cover_density {s}", .{try p.number(v)});
    if (f.density_balance) |v| try out.print(a, " density_balance {s}", .{try p.number(v)});
    if (f.density_cmp) |v| try out.print(a, " density_cmp {s}", .{try p.number(v)});
    if (f.critical) |c| {
        try out.print(a, " critical {s} critical_keep {s}", .{ try p.quoted(c.net), try p.dbu(c.keep) });
        if (c.max_coupling_af) |af| try out.print(a, " max_coupling {s}aF", .{try p.number(af)});
    }
    if (f.masks.len > 0) {
        const pairs = try a.alloc([]const u8, f.masks.len);
        for (f.masks, pairs) |m, *text| text.* = try std.fmt.allocPrint(a, "({s}, {s})", .{ m.layer, m.fill });
        try out.print(a, " masks [{s}] mask_space {s}", .{ try std.mem.join(a, ", ", pairs), try p.dbu(f.mask_space) });
    }
    if (f.ground) |g| {
        try out.print(a, " ground {s} tie {s} tie_size {s} tie_enclosure {s} tie_space {s}", .{ try p.quoted(g.net), g.tie, try p.dbu(g.size), try p.dbu(g.enclosure), try p.dbu(g.space) });
        if (g.link) |w| try out.print(a, " link {s}", .{try p.dbu(w)});
    }
    try out.append(a, '\n');
}
