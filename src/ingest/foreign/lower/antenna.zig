//! A `NET AREA RATIO` → `rule <id> antenna(<gate>, <collectors>; ...)`,
//! when the nets it reads are one GPurify etch stage (docs/src/reference/
//! erc/antenna.md, ERC-A1, `stage:`): the conductors of the `CONNECT`s it
//! reads (those above it under `DRC INCREMENTAL CONNECT YES`, else all) are
//! exactly the translated stack up to the highest of them, no `CONNECT` it
//! does not read joins two of them, and its collectors, gate and diode are
//! among them. Then the two state one ratio: the summed collector area on
//! a net at that stage over the gate area on it, a net reaching the diode
//! left out, a ratio at the limit passing. The row names the stage with
//! `stage:` unless its one collector is the stage, GPurify's default.
//! Otherwise the statement is refused with the difference and its id
//! leaves its rule check's list. In: the pass after every statement. Out:
//! lines, notes. Cites docs/src/reference/deck/svrf.md (Antenna ratios).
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

/// The conductor whose etch stage the nets `r` reads are, or why they are
/// none.
const Found = union(enum) { stage: []const u8, why: []const u8 };

/// Writes `r`'s rule line, or notes why its nets are no etch stage.
pub fn write(pass: *Pass, r: Ratio) Allocator.Error!void {
    const s = &pass.s;
    assert(r.id.len > 0 and r.collectors.len > 0);
    const collectors = try join(s.arena, r.collectors, ", ");
    const found: Found = if (pass.connect_lost) .{ .why = "a CONNECT is refused, so its nets are not known" } else try stageOf(s.arena, pass.connects.items, r);
    const stage = switch (found) {
        .stage => |l| l,
        .why => |why| {
            const list = pass.blocks.getPtr(try std.ascii.allocLowerString(s.arena, r.base)).?;
            for (list.items, 0..) |id, k| if (std.mem.eql(u8, id, r.id)) {
                _ = list.orderedRemove(k);
                break;
            };
            return pass.note(r.owner, try std.fmt.allocPrint(s.arena, "NET AREA RATIO {s} ({s})", .{ try join(s.arena, r.collectors, " "), why }), .E3804);
        },
    };
    const own = r.collectors.len == 1 and std.mem.eql(u8, r.collectors[0], stage);
    const named = if (own) "" else try std.fmt.allocPrint(s.arena, ", stage: {s}", .{stage});
    if (r.comment) |c| try s.line(r.owner, "# {s}", .{c});
    try s.line(r.owner, "rule {s} antenna({s}, {s}; max_ratio: {s}, sidewall: none, diode: {s}, diode_area: none, diode_min: none{s})", .{ r.id, r.gate, collectors, r.limit, r.diode orelse "none", named });
}

// ---- private ----

fn stageOf(arena: Allocator, connects: []const Connect, r: Ratio) Allocator.Error!Found {
    assert(r.connects == null or r.connects.? <= connects.len);
    assert(r.gate.len > 0);
    // The stack: every conductor in first-mention order, as `finish` writes it.
    var stack: std.ArrayList([]const u8) = .empty;
    for (connects) |c| for (c.layers) |l| if (!has(stack.items, l)) try stack.append(arena, l);
    const read = connects[0 .. r.connects orelse connects.len];
    var seen: std.ArrayList([]const u8) = .empty;
    for (read) |c| for (c.layers) |l| if (!has(seen.items, l)) try seen.append(arena, l);
    if (seen.items.len == 0) return .{ .why = "it reads no CONNECT" };
    // The highest conductor it reads; the stage is the stack up to it.
    var top: usize = 0;
    for (stack.items, 0..) |l, k| {
        if (has(seen.items, l)) top = k;
    }
    const stage = stack.items[0 .. top + 1];
    const at = stack.items[top];
    if (seen.items.len != stage.len) return .{ .why = try std.fmt.allocPrint(arena, "its nets join {s}; GPurify's {s} etch stage joins {s}", .{ try join(arena, seen.items, " "), at, try join(arena, stage, " ") }) };
    for (connects[read.len..]) |c| for (c.layers[1..]) |other| {
        if (has(stage, c.layers[0]) and has(stage, other)) return .{ .why = try std.fmt.allocPrint(arena, "a later CONNECT joins {s} and {s}, which GPurify's {s} etch stage joins too", .{ c.layers[0], other, at }) };
    };
    for (r.collectors) |l| if (!has(stage, l)) return .{ .why = try std.fmt.allocPrint(arena, "collector {s} is on none of its nets", .{l}) };
    if (!has(stage, r.gate)) return .{ .why = try std.fmt.allocPrint(arena, "gate layer {s} is on none of its nets", .{r.gate}) };
    if (r.diode) |d| if (!has(stage, d)) return .{ .why = try std.fmt.allocPrint(arena, "diode layer {s} is on none of its nets", .{d}) };
    return .{ .stage = at };
}

fn has(list: []const []const u8, name: []const u8) bool {
    for (list) |l| if (std.mem.eql(u8, l, name)) return true;
    return false;
}

fn join(arena: Allocator, list: []const []const u8, sep: []const u8) Allocator.Error![]const u8 {
    if (list.len == 0) return "nothing";
    return std.mem.join(arena, sep, list);
}
