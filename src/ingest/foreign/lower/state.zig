//! What one lowering pass holds: the translated deck's lines, which
//! statement each came from, the layers declared so far by their foreign
//! name and their GPurify name, and the refusal of the statement being
//! lowered. In: a `Program` and its precision. Out: the text and the
//! owners, read by lower/root.zig. Cites docs/src/reference/deck/svrf.md
//! (Lowering).
//!
//! Contents:
//! - `pub const Kind`, `pub const Layer`, `pub const Fail`, `pub const Why`
//! - `pub const State`, `State.refuse`, `State.line`, `State.lookup`, `State.fresh`, `State.declare`,
//!   `State.length`, `State.area`, `State.spellable`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const program = @import("../program.zig");
const Program = program.Program;
const StrId = program.StrId;
const Code = @import("../code.zig").Code;
const Dec = @import("../../deck/units.zig").Dec;
const num = @import("num.zig");

/// What a layer holds: shapes, or the edges of shapes.
pub const Kind = enum(u8) { polygon, edge };

/// A layer the translated deck declares.
pub const Layer = struct { gp: []const u8, kind: Kind };

/// A statement's lowering stops: `State.why` says why.
pub const Fail = error{Refused} || Allocator.Error;

/// The reason the statement being lowered is refused.
pub const Why = struct { what: []const u8, code: Code };

/// One lowering pass.
pub const State = struct {
    arena: Allocator,
    prog: *const Program,
    /// Database units per micrometre.
    precision: Dec,
    /// Layers by foreign name; `local` holds a rule check's own layers.
    global: std.StringHashMapUnmanaged(Layer) = .empty,
    local: std.StringHashMapUnmanaged(Layer) = .empty,
    /// GPurify names taken, layers and rule ids alike.
    used: std.StringHashMapUnmanaged(void) = .empty,
    /// The text, and per line the statement index it came from (`none`
    /// for a line no statement owns).
    out: std.ArrayList(u8) = .empty,
    owners: std.ArrayList(u32) = .empty,
    why: Why = .{ .what = "", .code = .E3803 },

    pub fn refuse(s: *State, what: []const u8, code: Code) error{Refused} {
        assert(code.refuses());
        s.why = .{ .what = what, .code = code };
        return error.Refused;
    }

    /// Appends one line of the translated deck, owned by statement `owner`.
    pub fn line(s: *State, owner: u32, comptime fmt: []const u8, args: anytype) Allocator.Error!void {
        const before = s.out.items.len;
        try s.out.print(s.arena, fmt ++ "\n", args);
        assert(std.mem.count(u8, s.out.items[before..], "\n") == 1);
        try s.owners.append(s.arena, owner);
    }

    /// The layer a foreign name refers to: the rule check's own first.
    pub fn lookup(s: *State, id: StrId) Fail!Layer {
        const name = s.prog.name(id);
        if (s.local.get(name)) |l| return l;
        if (s.global.get(name)) |l| return l;
        return s.refuse(try std.fmt.allocPrint(s.arena, "layer {s}", .{name}), .E3807);
    }

    /// A GPurify name built from `base` that nothing has taken yet.
    pub fn fresh(s: *State, base: []const u8) Allocator.Error![]const u8 {
        var name = base;
        var k: u32 = 2;
        while (s.used.contains(name)) : (k += 1) {
            assert(k < 1 << 20);
            name = try std.fmt.allocPrint(s.arena, "{s}_{d}", .{ base, k });
        }
        try s.used.put(s.arena, name, {});
        return name;
    }

    /// Declares foreign layer `name` as GPurify layer `gp`; local inside a
    /// rule check. A name declared twice in one scope is refused.
    pub fn declare(s: *State, name: []const u8, layer: Layer, local: bool) Fail!void {
        const map = if (local) &s.local else &s.global;
        if (map.contains(name)) return s.refuse(try std.fmt.allocPrint(s.arena, "layer {s} (declared twice)", .{name}), .E3811);
        try map.put(s.arena, name, layer);
        assert(s.used.contains(layer.gp));
    }

    /// A length in micrometres as GPurify writes it, on the grid.
    pub fn length(s: *State, d: Dec) Fail![]const u8 {
        const t = try num.text(s.arena, d);
        if (!num.onGrid(d, s.precision, 1)) return s.refuse(try std.fmt.allocPrint(s.arena, "{s} um is off the database grid", .{t}), .E3806);
        return std.fmt.allocPrint(s.arena, "{s}um", .{t});
    }

    /// An area in square micrometres as GPurify writes it, on the grid.
    pub fn area(s: *State, d: Dec) Fail![]const u8 {
        const t = try num.text(s.arena, d);
        if (!num.onGrid(d, s.precision, 2)) return s.refuse(try std.fmt.allocPrint(s.arena, "{s} um2 is off the database grid", .{t}), .E3806);
        return std.fmt.allocPrint(s.arena, "{s}um2", .{t});
    }

    /// Whether GPurify can spell `name` as a layer (a letter or `_`, then
    /// letters, digits and `_`) or, with `dots`, a rule id (letters,
    /// digits, `_` and `.` in any order).
    pub fn spellable(name: []const u8, dots: bool) bool {
        if (name.len == 0 or !(dots or std.ascii.isAlphabetic(name[0]) or name[0] == '_')) return false;
        for (name) |c| if (!(std.ascii.isAlphanumeric(c) or c == '_' or (dots and c == '.'))) return false;
        return true;
    }
};
