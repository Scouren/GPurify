//! A `NET AREA RATIO` → `rule <id> antenna(<gate>, <collector>; ...)`,
//! when the nets it reads are GPurify's etch stage of its collector
//! (docs/src/reference/erc/antenna.md, ERC-A1): the conductors of the
//! `CONNECT`s it reads (those above it under `DRC INCREMENTAL CONNECT
//! YES`, else all) are exactly the translated stack up to the collector,
//! no `CONNECT` it does not read joins two of them, and its gate and diode
//! are among them. Then the two state one ratio: the collector's area on a
//! net over the gate area on it, a net reaching the diode left out, a ratio
//! at the limit passing. Otherwise the statement is refused with the
//! difference and its id leaves its rule check's list. In: the pass after
//! every statement. Out: lines, notes. Cites docs/src/reference/deck/
//! svrf.md (Antenna ratios).
//!
//! Contents:
//! - `pub fn write(pass: *Pass, r: Ratio) Allocator.Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const stmt = @import("stmt.zig");
const Pass = stmt.Pass;
const Ratio = stmt.Ratio;
const Connect = stmt.Connect;

/// Writes `r`'s rule line, or notes why its nets are no etch stage.
pub fn write(pass: *Pass, r: Ratio) Allocator.Error!void {
    const s = &pass.s;
    assert(r.id.len > 0 and r.collector.len > 0);
    if (try mismatch(s.arena, pass.connects.items, r)) |why| {
        const list = pass.blocks.getPtr(try std.ascii.allocLowerString(s.arena, r.base)).?;
        for (list.items, 0..) |id, k| if (std.mem.eql(u8, id, r.id)) {
            _ = list.orderedRemove(k);
            break;
        };
        return pass.note(r.owner, try std.fmt.allocPrint(s.arena, "NET AREA RATIO {s} ({s})", .{ r.collector, why }), .E3804);
    }
    if (r.comment) |c| try s.line(r.owner, "# {s}", .{c});
    try s.line(r.owner, "rule {s} antenna({s}, {s}; max_ratio: {s}, sidewall: none, diode: {s}, diode_area: none, diode_min: none)", .{ r.id, r.gate, r.collector, r.limit, r.diode orelse "none" });
}

// ---- private ----

/// Why the nets `r` reads are not GPurify's stage of its collector, or
/// null when they are.
fn mismatch(arena: Allocator, connects: []const Connect, r: Ratio) Allocator.Error!?[]const u8 {
    assert(r.connects == null or r.connects.? <= connects.len);
    assert(r.gate.len > 0);
    // The stack: every conductor in first-mention order, as `finish` writes it.
    var stack: std.ArrayList([]const u8) = .empty;
    for (connects) |c| for (c.layers) |l| if (!has(stack.items, l)) try stack.append(arena, l);
    var top: usize = 0;
    while (top < stack.items.len and !std.mem.eql(u8, stack.items[top], r.collector)) top += 1;
    if (top == stack.items.len) return try std.fmt.allocPrint(arena, "{s} is no conductor", .{r.collector});
    const stage = stack.items[0 .. top + 1];
    const read = connects[0 .. r.connects orelse connects.len];
    var seen: std.ArrayList([]const u8) = .empty;
    for (read) |c| for (c.layers) |l| if (!has(seen.items, l)) try seen.append(arena, l);
    const same = seen.items.len == stage.len and for (stage) |l| {
        if (!has(seen.items, l)) break false;
    } else true;
    if (!same) return try std.fmt.allocPrint(arena, "its nets join {s}; GPurify's {s} etch stage joins {s}", .{ try join(arena, seen.items), r.collector, try join(arena, stage) });
    for (connects[read.len..]) |c| for (c.layers[1..]) |other| {
        if (has(stage, c.layers[0]) and has(stage, other)) return try std.fmt.allocPrint(arena, "a later CONNECT joins {s} and {s}, which GPurify's {s} etch stage joins too", .{ c.layers[0], other, r.collector });
    };
    if (!has(stage, r.gate)) return try std.fmt.allocPrint(arena, "gate layer {s} is on none of its nets", .{r.gate});
    if (r.diode) |d| if (!has(stage, d)) return try std.fmt.allocPrint(arena, "diode layer {s} is on none of its nets", .{d});
    return null;
}

fn has(list: []const []const u8, name: []const u8) bool {
    for (list) |l| if (std.mem.eql(u8, l, name)) return true;
    return false;
}

fn join(arena: Allocator, list: []const []const u8) Allocator.Error![]const u8 {
    if (list.len == 0) return "nothing";
    return std.mem.join(arena, " ", list);
}
