//! A deck with layers nothing reads and no shape is on. No rule can say
//! anything about them, so a report may not change by one: the oracle for
//! a table indexed by layer that is too short, overwritten or misread.
//!
//! Contents:
//! - `pub const counts: [5]u16`, `pub fn countsFor(name: []const u8, all: bool) []const u16`
//! - `pub fn padded(arena: Allocator, deck: []const u8, count: u16) Allocator.Error![]const u8`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;

/// How many layers to add: both parities, a layer id of its own size in
/// bytes, and past a cache line or a machine word of flags.
pub const counts = [_]u16{ 1, 2, 3, 7, 64 };

/// `counts` when `all`, else one of them, the same for the same name: a
/// suite of many cases runs each once more and meets every count.
pub fn countsFor(name: []const u8, all: bool) []const u16 {
    return if (all) &counts else counts[std.hash.Wyhash.hash(0, name) % counts.len ..][0..1];
}

/// `deck` with `count` empty drawn layers more. Drawn layers are numbered by
/// name, and these sort before a lower-case one, so its id and every derived
/// layer's grow by `count`. Asserts the deck has a `grid` line,
/// and no layer on the streams from 30000 on.
pub fn padded(arena: Allocator, deck: []const u8, count: u16) Allocator.Error![]const u8 {
    var at: usize = 0;
    while (!std.mem.startsWith(u8, deck[at..], "grid ")) at = 1 + (std.mem.findScalarPos(u8, deck, at, '\n') orelse @panic("the deck has no grid line"));
    at = 1 + (std.mem.findScalarPos(u8, deck, at, '\n') orelse @panic("nothing follows the grid line"));
    assert(std.mem.find(u8, deck, "gds(3000") == null);
    var out: std.ArrayList(u8) = .empty;
    try out.appendSlice(arena, deck[0..at]);
    for (0..count) |k| try out.print(arena, "layer A_unused_{d} = gds({d}, 0)\n", .{ k, 30_000 + k });
    try out.appendSlice(arena, deck[at..]);
    return out.items;
}
