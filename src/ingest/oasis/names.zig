//! OASIS name tables (SEMI P39 §15-§19): each `CELLNAME`, `TEXTSTRING`,
//! `PROPNAME` or `PROPSTRING` record → one row of its table, keyed by its
//! reference number: implicit (counted from 0 in file order, records 3, 5,
//! 7, 9) or explicit (records 4, 6, 8, 10). One table never mixes the two
//! forms nor numbers one name twice (§15.3); either is refused. A table may
//! sit anywhere in the file, before or after what refers to it, so the
//! reader resolves references once the whole file is read.
//!
//! Contents:
//! - `pub fn Table(comptime V: type) type`, `Table.define(t: *Self, gpa: Allocator, explicit: ?u64, v: V) DefineError!void`,
//!   `Table.get(t: *const Self, refnum: u64) ?V`, `Table.deinit(t: *Self, gpa: Allocator) void`
//! - `pub const DefineError`
//! - `pub const Name = union(enum) { id, refnum }`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const StrId = @import("geom").StrId;

/// `Conflict`: an implicit record in an explicit table or the reverse, or a
/// reference number defined twice.
pub const DefineError = error{Conflict} || Allocator.Error;

/// A name as a record states it: the string itself, interned, or a
/// reference number into its table.
pub const Name = union(enum) { id: StrId, refnum: u64 };

/// One name table: reference number → `V`. The axis: what a table holds
/// (an interned name, a property-name flag, a property string's bytes);
/// four tables use it today.
pub fn Table(comptime V: type) type {
    return struct {
        const Self = @This();

        map: std.AutoHashMapUnmanaged(u64, V) = .empty,
        /// Which form the first record used; every later one must match.
        form: enum { none, implicit, explicit } = .none,
        /// The next implicit reference number.
        next: u64 = 0,

        /// Defines `v` at `explicit`, or at the next implicit number.
        pub fn define(t: *Self, gpa: Allocator, explicit: ?u64, v: V) DefineError!void {
            const form: @TypeOf(t.form) = if (explicit == null) .implicit else .explicit;
            if (t.form != .none and t.form != form) return error.Conflict;
            t.form = form;
            const refnum = explicit orelse blk: {
                defer t.next += 1;
                break :blk t.next;
            };
            const got = try t.map.getOrPut(gpa, refnum);
            if (got.found_existing) return error.Conflict;
            got.value_ptr.* = v;
            assert(t.map.count() > 0);
        }

        /// The value numbered `refnum`, or null when none is defined (yet).
        pub fn get(t: *const Self, refnum: u64) ?V {
            return t.map.get(refnum);
        }

        pub fn deinit(t: *Self, gpa: Allocator) void {
            t.map.deinit(gpa);
        }
    };
}

// ---- tests ----

test "implicit names count from zero, explicit ones keep their number, mixing is refused" {
    // Oracle: SEMI P39 §15.3: implicit reference numbers are 0, 1, 2 in
    // record order; a table is all implicit or all explicit; a number is
    // defined once.
    const gpa = std.testing.allocator;
    var implicit: Table(u8) = .{};
    defer implicit.deinit(gpa);
    try implicit.define(gpa, null, 'a');
    try implicit.define(gpa, null, 'b');
    try std.testing.expectEqual(@as(?u8, 'b'), implicit.get(1));
    try std.testing.expectEqual(@as(?u8, null), implicit.get(2));
    try std.testing.expectError(error.Conflict, implicit.define(gpa, 7, 'c'));
    var explicit: Table(u8) = .{};
    defer explicit.deinit(gpa);
    try explicit.define(gpa, 7, 'c');
    try std.testing.expectEqual(@as(?u8, 'c'), explicit.get(7));
    try std.testing.expectError(error.Conflict, explicit.define(gpa, 7, 'd'));
    try std.testing.expectError(error.Conflict, explicit.define(gpa, null, 'd'));
}
