//! `unwritten <id> <layer> rules|devices ["..", ..]`: what the deck knows
//! it leaves out, by the layer it belongs to (gap F30). In: the statements
//! as parse/unwritten.zig reads them, by name. Out: the same rows by id,
//! which a run holds against the layers a layout draws
//! (src/gpurify/unwritten.zig). No Rust source.
//!
//! Contents:
//! - `pub const Unwritten = struct`, `pub const What = enum(u8) { rules, devices }`
//! - `pub const UnwrittenSource = struct`
//! - `pub fn lower(c: Ctx, doc: *const DeckSource, layers: *const LayerTable) Error![]const Unwritten`

const std = @import("std");
const assert = std.debug.assert;
const geom = @import("geom");
const LayerId = geom.LayerId;
const StrId = geom.StrId;
const LayerTable = @import("layers.zig").LayerTable;
const DeckSource = @import("source.zig").DeckSource;
const Error = @import("diagnostic.zig").Error;
const Ctx = @import("lower/root.zig").Ctx;

/// What a line leaves out: rules a DRC run would check, or devices the
/// extraction would recognise.
pub const What = enum(u8) { rules, devices };

/// One `unwritten` statement: `names` are the foundry's rules, or the
/// devices, that belong to shapes on `layers` and that no line of the deck
/// checks or recognises. A run on a layout drawing one of `layers` reports
/// `id` refused, naming them. Invariant: `layers` drawn, neither list
/// empty, `id` no rule's and no other row's.
pub const Unwritten = struct { id: StrId, layers: []const LayerId, what: What, names: []const []const u8 };

/// One `unwritten` statement as written, its layers by name.
pub const UnwrittenSource = struct { id: []const u8, layers: []const []const u8, what: What, names: []const []const u8 };

/// The rows by id, in deck order. `Malformed` for an id a rule or an
/// earlier line has, a derived or unknown layer, or an empty list.
pub fn lower(c: Ctx, doc: *const DeckSource, layers: *const LayerTable) Error![]const Unwritten {
    const out = try c.arena.alloc(Unwritten, doc.unwritten.items.len);
    for (doc.unwritten.items, out, 0..) |u, *o, at| {
        for (doc.rules.items) |r| if (std.mem.eql(u8, r.id, u.id)) return c.malformed("unwritten {s}: a rule of the deck has that id", .{u.id});
        for (doc.unwritten.items[0..at]) |e| if (std.mem.eql(u8, e.id, u.id)) return c.malformed("unwritten {s}: stated twice", .{u.id});
        if (u.layers.len == 0 or u.names.len == 0) return c.malformed("unwritten {s}: no layer or no name", .{u.id});
        const user = try std.fmt.allocPrint(c.arena, "unwritten {s}", .{u.id});
        const ids = try c.arena.alloc(LayerId, u.layers.len);
        for (u.layers, ids) |name, *id| {
            id.* = try c.layerOf(layers, name, user);
            if (layers.isDerived(id.*)) return c.malformed("{s}: {s} is derived; only a drawn layer is unwritten", .{ user, name });
        }
        assert(ids.len > 0);
        o.* = .{ .id = try c.strings.intern(c.gpa, u.id), .layers = ids, .what = u.what, .names = u.names };
    }
    return out;
}
