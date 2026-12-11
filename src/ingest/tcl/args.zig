//! One command's words → its positional words and its options, for the
//! power-intent readers. In: the words after the command name and a
//! comptime option table (an enum of option names, each a flag, a value
//! or a repeatable value). Out: `Args`, or the first word the table does
//! not allow. IEEE 1801-2015 clause 6.1 and the CPF 1.1 reference write
//! every command this way: `-name` options in any order around positional
//! arguments, a value the word after its option whatever it looks like.
//!
//! Contents:
//! - `pub const Arity = enum { flag, value, repeated }`
//! - `pub fn Args(comptime Opt: type) type`, `one`, `all`, `has`
//! - `pub const Bad = struct { code: Code, word: []const u8 }`
//! - `pub fn parse(comptime Opt: type, arity: std.EnumArray(Opt, Arity), arena: Allocator, words: []const []const u8, out: *Args(Opt), bad: *Bad) error{ Bad, OutOfMemory }!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const Code = @import("root.zig").Code;

/// How an option takes its value.
pub const Arity = enum {
    /// No value; given at most once.
    flag,
    /// The next word; given at most once.
    value,
    /// The next word; given any number of times, kept in order.
    repeated,
};

/// The word `parse` stopped at, and why.
pub const Bad = struct { code: Code = .unknown_option, word: []const u8 = "" };

/// A command's arguments: positional words in order, and per option every
/// value given (a flag's value is the empty word).
pub fn Args(comptime Opt: type) type {
    return struct {
        positional: []const []const u8 = &.{},
        given: std.EnumArray(Opt, []const []const u8) = .initFill(&.{}),

        const Self = @This();

        /// The option's value, null when not given.
        pub fn one(a: *const Self, o: Opt) ?[]const u8 {
            const v = a.given.get(o);
            return if (v.len == 0) null else v[0];
        }

        /// Every value given for the option, in order.
        pub fn all(a: *const Self, o: Opt) []const []const u8 {
            return a.given.get(o);
        }

        /// Whether the option (a flag, say) was given.
        pub fn has(a: *const Self, o: Opt) bool {
            return a.given.get(o).len > 0;
        }
    };
}

/// Reads `words` into `out`. A word naming no option of `Opt` after its
/// `-` is `unknown_option` (a refusal: the reader does not read it); an
/// option last with no value `missing_value`; a flag or single value given
/// twice `repeated_option`.
pub fn parse(comptime Opt: type, arity: std.EnumArray(Opt, Arity), arena: Allocator, words: []const []const u8, out: *Args(Opt), bad: *Bad) error{ Bad, OutOfMemory }!void {
    var positional: std.ArrayList([]const u8) = .empty;
    var given: std.EnumArray(Opt, std.ArrayList([]const u8)) = .initFill(.empty);
    var i: usize = 0;
    while (i < words.len) : (i += 1) {
        const w = words[i];
        if (w.len < 2 or w[0] != '-' or std.ascii.isDigit(w[1]) or w[1] == '.') {
            try positional.append(arena, w);
            continue;
        }
        const o = std.meta.stringToEnum(Opt, w[1..]) orelse return fail(bad, .unknown_option, w);
        const list = given.getPtr(o);
        const kind = arity.get(o);
        if (kind != .repeated and list.items.len > 0) return fail(bad, .repeated_option, w);
        if (kind == .flag) {
            try list.append(arena, "");
            continue;
        }
        if (i + 1 >= words.len) return fail(bad, .missing_value, w);
        i += 1;
        try list.append(arena, words[i]);
    }
    out.positional = positional.items;
    for (std.enums.values(Opt)) |o| out.given.set(o, given.get(o).items);
    assert(out.positional.len <= words.len);
}

// ---- private ----

fn fail(bad: *Bad, code: Code, word: []const u8) error{Bad} {
    bad.* = .{ .code = code, .word = word };
    return error.Bad;
}

// ---- tests ----

test "options read in any order around positional words" {
    // Oracle: construct-from-answer, IEEE 1801-2015 6.1's argument form.
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const Opt = enum { domain, state, update };
    const arity: std.EnumArray(Opt, Arity) = .init(.{ .domain = .value, .state = .repeated, .update = .flag });
    var a: Args(Opt) = .{};
    var bad: Bad = .{};
    try parse(Opt, arity, arena_state.allocator(), &.{ "-state", "{ON 1}", "NAME", "-update", "-domain", "-1.0", "-state", "{OFF off}" }, &a, &bad);
    try std.testing.expectEqual(1, a.positional.len);
    try std.testing.expectEqualStrings("NAME", a.positional[0]);
    try std.testing.expectEqualStrings("-1.0", a.one(.domain).?);
    try std.testing.expectEqual(2, a.all(.state).len);
    try std.testing.expect(a.has(.update));
    const cases = [_]struct { []const []const u8, Code }{
        .{ &.{ "-domain", "a", "-domain", "b" }, .repeated_option },
        .{ &.{"-domain"}, .missing_value },
        .{ &.{"-no_isolation"}, .unknown_option },
    };
    for (cases) |c| {
        var b: Args(Opt) = .{};
        try std.testing.expectError(error.Bad, parse(Opt, arity, arena_state.allocator(), c[0], &b, &bad));
        try std.testing.expectEqual(c[1], bad.code);
    }
}
