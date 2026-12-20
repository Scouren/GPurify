//! Which engine kinds take edge layers, and in which layer slots: the deck
//! reader's one table for it, beside kinds.zig's rows. In: nothing
//! (comptime table). Out: `edgeSlots`, read where a rule's layers are
//! checked. Split out of kinds.zig, which ports crates/ingest/src/deck/kinds.rs.
//!
//! Contents:
//! - `pub const EdgeKind`, `pub const edge_kinds: []const EdgeKind`, `pub fn edgeSlots(engine: []const u8) []const ?bool`

const std = @import("std");

/// An engine kind whose layer arguments may be edge layers, and what each
/// engine layer slot takes: `true` edges, `false` polygons, null either.
pub const EdgeKind = struct { engine: []const u8, slots: []const ?bool };

/// Every other kind refuses an edge layer when the deck is read. A kind named
/// `edge_*` takes only edges, so a polygon argument picks its polygon twin.
pub const edge_kinds: []const EdgeKind = &.{
    .{ .engine = "forbidden", .slots = &.{null} },
    .{ .engine = "edge_min_length", .slots = &.{true} },
    .{ .engine = "edge_spacing", .slots = &.{ true, true } },
    .{ .engine = "edge_enclosure", .slots = &.{ true, false } },
    .{ .engine = "edge_enclosure_euclidean", .slots = &.{ true, false } },
    .{ .engine = "edge_enclosure_round", .slots = &.{ true, false } },
    .{ .engine = "edge_width", .slots = &.{true} },
    .{ .engine = "edge_facing_space", .slots = &.{true} },
};

/// The slots `engine` takes layers in; empty for a kind that takes polygons only.
pub fn edgeSlots(engine: []const u8) []const ?bool {
    for (edge_kinds) |k| if (std.mem.eql(u8, k.engine, engine)) return k.slots;
    return &.{};
}
