//! Prints the `pattern` statements back as deck text: each pattern on its
//! own lines, one part per line, a chain's body indented under it. In:
//! the table (parse/pattern.zig's or a decompiled deck's). Out: text the
//! parser reads back to the same table.
//!
//! Contents:
//! - `pub fn patterns(p: *const Printer, t: *const Patterns, out: *std.ArrayList(u8)) PrintError!void`

const std = @import("std");
const assert = std.debug.assert;
const print_layers = @import("layers.zig");
const Printer = print_layers.Printer;
const PrintError = print_layers.PrintError;
const pat = @import("../pattern.zig");
const Patterns = pat.Patterns;

/// Appends every pattern of `t` to `out`, in table order.
pub fn patterns(p: *const Printer, t: *const Patterns, out: *std.ArrayList(u8)) PrintError!void {
    const arena = p.arena;
    for (0..t.count()) |i| {
        const nets = t.netsOf(i);
        const outer = t.outer.items[i];
        const open = t.open.items[i];
        assert(@as(usize, outer) + open <= nets.len);
        try out.print(arena, "pattern {s}({s})", .{ t.name.items[i], try std.mem.join(arena, ", ", nets[0..outer]) });
        if (open > 0) try out.print(arena, " open ({s})", .{try std.mem.join(arena, ", ", nets[outer .. outer + open])});
        try out.appendSlice(arena, " [\n");
        const from, const to = t.partsOf(i);
        const chain = t.chain.items[i];
        var chain_open = false;
        for (from..to) |part| {
            const in_chain = t.part_in_chain.items[part];
            if (in_chain and !chain_open) {
                try out.print(arena, "    chain {d} to {d} ({s}, {s}) [\n", .{ chain.lo, chain.hi, nets[chain.from], nets[chain.to] });
                chain_open = true;
            } else if (!in_chain and chain_open) {
                try out.appendSlice(arena, "    ],\n");
                chain_open = false;
            }
            try out.appendSlice(arena, if (in_chain) "        " else "    ");
            try partText(p, t, nets, part, out);
            try out.appendSlice(arena, ",\n");
        }
        if (chain_open) try out.appendSlice(arena, "    ],\n");
        try out.appendSlice(arena, "]\n");
    }
}

// ---- private ----

/// `<kind> "<glob>" (<net>, ..)` and its bounds.
fn partText(p: *const Printer, t: *const Patterns, nets: []const []const u8, part: usize, out: *std.ArrayList(u8)) PrintError!void {
    const arena = p.arena;
    const terms = t.termsOf(part);
    const names = try arena.alloc([]const u8, terms.len);
    for (terms, names) |net, *n| n.* = nets[net];
    try out.print(arena, "{t} {s} ({s})", .{ t.part_kind.items[part], try p.quoted(t.part_model.items[part]), try std.mem.join(arena, ", ", names) });
    const b_from, const b_to = t.boundsOf(part);
    for (t.bound_param.items[b_from..b_to], t.bound_sense.items[b_from..b_to], t.bound_value.items[b_from..b_to]) |param, sense, value| {
        const text = switch (param) {
            .w, .l => try p.dbu(value),
            .area => try p.area(value),
            .nf => try std.fmt.allocPrint(arena, "{d}", .{value}),
        };
        try out.print(arena, " {t} {s} {s}", .{ param, if (sense == .at_least) ">=" else "<=", text });
    }
}
