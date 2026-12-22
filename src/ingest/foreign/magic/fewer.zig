//! Why a translated Magic rule can report fewer places than Magic does,
//! read from the rule's form and its types, never from its name. Three
//! causes: Magic reaches a corner with a square where GPurify measures
//! straight across, so every rule with a distance misses the corners
//! between the two; Magic keeps one type a point of a plane, so a type
//! another one covers is cut and its pieces checked, where GPurify keeps
//! both; and Magic makes a type of its own (a gate) wherever it paints two
//! others over each other, also where that type's GDS layers say none. In: `Tech` with its types defined. Out: the words for the rule's
//! note and comment, or none. Cites docs/src/reference/deck/magic.md.
//!
//! Contents:
//! - `pub fn causes(t: *const Tech, set: Set, distance: bool) Allocator.Error!?[]const u8`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const program = @import("../program.zig");
const NodeId = program.NodeId;
const Program = program.Program;
const tech_ = @import("tech.zig");
const Tech = tech_.Tech;
const Set = tech_.Set;

/// How many types a cause names before it counts the rest.
const max_named = 3;

/// The causes for a rule over the types of `set`, `distance` when it
/// measures one; null when nothing in its form makes it report fewer.
pub fn causes(t: *const Tech, set: Set, distance: bool) Allocator.Error!?[]const u8 {
    assert(set.bit_length == t.type_names.items.len);
    var out: std.ArrayList(u8) = .empty;
    if (distance) try out.appendSlice(t.arena, "Magic also marks a corner within the distance along x and y but not straight across");
    const plane = t.samePlane(set);
    const contacts = allContacts(t, set);
    var found: u32 = 0;
    for (0..t.type_names.items.len) |k| {
        const u: u16 = @intCast(k);
        if (set.isSet(u) or t.defs.items[u] == .empty or !cuts(t, u, set, plane, contacts)) continue;
        found += 1;
        if (found > max_named) continue;
        const sep = if (found > 1) ", " else if (distance) "; Magic cuts these types where " else "Magic cuts these types where ";
        try out.print(t.arena, "{s}{s}", .{ sep, t.type_names.items[u] });
    }
    if (found > max_named) try out.print(t.arena, " and {d} more", .{found - max_named});
    if (found > 0) try out.appendSlice(t.arena, " covers them, and checks the pieces");
    var made: u32 = 0;
    var it = set.iterator(.{});
    while (it.next()) |k| {
        if (!t.composed.isSet(k)) continue;
        made += 1;
        if (made > max_named) continue;
        try out.print(t.arena, "{s}{s}", .{ if (made > 1) ", " else if (out.items.len > 0) "; Magic makes " else "Magic makes ", t.type_names.items[k] });
    }
    if (made > max_named) try out.print(t.arena, " and {d} more", .{made - max_named});
    if (made > 0) try out.appendSlice(t.arena, " wherever it paints the types of a `compose` line over each other");
    return if (out.items.len == 0) null else out.items;
}

// ---- private ----

/// Whether every type of `set` a GDS layer is read into is a contact.
fn allContacts(t: *const Tech, set: Set) bool {
    var it = set.iterator(.{});
    while (it.next()) |k| if (t.defs.items[k] == .node and t.residues.items[k].len == 0) return false;
    return true;
}

/// Whether type `u` can cover a piece of a type of `set`: it lies on the
/// plane the whole set does (else on that type's own) or, among contacts
/// alone, on any plane that type has an image on, and nothing says their
/// layers never meet.
fn cuts(t: *const Tech, u: u16, set: Set, whole: ?u8, contacts: bool) bool {
    assert(!set.isSet(u));
    const stacks = contacts and t.residues.items[u].len > 0;
    var it = set.iterator(.{});
    while (it.next()) |k| {
        if (t.defs.items[k] != .node) continue;
        const meets = for (0..t.planes.count()) |p| {
            const plane: u8 = @intCast(p);
            const holds = if (stacks) t.onPlane(@intCast(k), plane) else (whole orelse t.type_plane.items[k]) == plane;
            if (holds and t.onPlane(u, plane)) break true;
        } else false;
        if (meets and (t.defs.items[u] != .node or !apart(t.prog, t.defs.items[k].node, t.defs.items[u].node))) return true;
    }
    return false;
}

/// Whether the expressions alone show `a` and `b` share no area.
fn apart(p: *const Program, a: NodeId, b: NodeId) bool {
    return excludes(p, a, b) or excludes(p, b, a);
}

/// Whether `a` takes away, in every branch, a layer that holds all of `b`.
/// A node's operands come before it, so the recursion ends.
fn excludes(p: *const Program, a: NodeId, b: NodeId) bool {
    const n = p.nodes.get(@backingInt(a));
    return switch (n.tag) {
        .not => within(p, b, @fromBackingInt(@intCast(n.b))) or excludes(p, @fromBackingInt(@intCast(n.a)), b),
        .@"and" => excludes(p, @fromBackingInt(@intCast(n.a)), b) or excludes(p, @fromBackingInt(@intCast(n.b)), b),
        .@"or" => excludes(p, @fromBackingInt(@intCast(n.a)), b) and excludes(p, @fromBackingInt(@intCast(n.b)), b),
        else => false,
    };
}

/// Whether all of `b` lies in `whole`, by the expressions alone.
fn within(p: *const Program, b: NodeId, whole: NodeId) bool {
    if (b == whole) return true;
    const w = p.nodes.get(@backingInt(whole));
    if (w.tag == .@"or" and (within(p, b, @fromBackingInt(@intCast(w.a))) or within(p, b, @fromBackingInt(@intCast(w.b))))) return true;
    const n = p.nodes.get(@backingInt(b));
    return switch (n.tag) {
        .not => within(p, @fromBackingInt(@intCast(n.a)), whole),
        .@"and" => within(p, @fromBackingInt(@intCast(n.a)), whole) or within(p, @fromBackingInt(@intCast(n.b)), whole),
        .@"or" => within(p, @fromBackingInt(@intCast(n.a)), whole) and within(p, @fromBackingInt(@intCast(n.b)), whole),
        else => false,
    };
}
