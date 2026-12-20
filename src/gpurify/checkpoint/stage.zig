//! The ERC, LVS and PEX stages as checkpoint units. In: the run's
//! `Outputs` before and after one stage, and the stage's status. Out: the
//! unit `stage.<name>` (`store`), or the stage's effect on `Outputs` and
//! its status from the unit (`restore`).
//!
//! A unit holds what the stage added, not the whole outputs: each list of
//! `Outputs` (an `ArrayList`, the findings tables) only past its length
//! before the stage, every other field whole (a stage sets the fields it
//! owns, and the rest hold what the earlier stages left, equal on a
//! resume). Restoring appends the lists' tails and sets the other fields:
//! a stage only appends to the lists while it runs (asserted at `store`),
//! and a resumed run reaches the stage with the same outputs as a whole
//! one, so the outputs after it are the same. A field added to `Outputs`
//! is in the unit with no edit here.
//!
//! Contents:
//! - `pub const Stage = enum { erc, lvs, pex }`, `Stage.name(s) []const u8`
//! - `pub const Lengths`, `pub fn lengths(out: *const Outputs) Lengths`
//! - `pub fn restore(session: *Session, run_arena: Allocator, stage: Stage, out: *Outputs) Allocator.Error!?StageStatus`
//! - `pub fn store(session: *Session, gpa: Allocator, stage: Stage, out: *const Outputs, before: Lengths, status: StageStatus) Allocator.Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const check = @import("check");
const Violations = check.report.Violations;
const run = @import("../run.zig");
const Outputs = run.Outputs;
const StageStatus = run.StageStatus;
const Session = @import("root.zig").Session;

/// A stage that is one unit.
pub const Stage = enum {
    erc,
    lvs,
    pex,

    /// The unit's name.
    pub fn name(s: Stage) []const u8 {
        return switch (s) {
            inline else => |t| "stage." ++ @tagName(t),
        };
    }
};

/// Each field of `Outputs`' length, a list's, or 0.
pub const Lengths = [fields.len]usize;

const fields = @typeInfo(Outputs).@"struct".field_names;

/// A stage's unit: its status, and an `Outputs` holding what it added.
const Unit = struct { status: StageStatus, added: Outputs };

/// The lists' lengths in `out`, taken before a stage runs.
pub fn lengths(out: *const Outputs) Lengths {
    var l: Lengths = @splat(0);
    inline for (fields, 0..) |f, k| l[k] = lengthOf(@FieldType(Outputs, f), &@field(out.*, f));
    return l;
}

/// Applies stage `stage`'s unit to `out` and returns its status, when the
/// session holds it whole; null when the stage must run.
pub fn restore(session: *Session, run_arena: Allocator, stage: Stage, out: *Outputs) Allocator.Error!?StageStatus {
    const unit = try session.restore(run_arena, stage.name(), @tagName(stage), Unit) orelse return null;
    inline for (fields) |f| {
        const F = @FieldType(Outputs, f);
        const added = &@field(unit.added, f);
        const into = &@field(out.*, f);
        if (F == Violations) {
            try into.extend(run_arena, added);
        } else if (comptime isList(F)) {
            try into.appendSlice(run_arena, added.items);
        } else into.* = added.*;
    }
    return unit.status;
}

/// Writes stage `stage`'s unit: what it added to `out` since `before`, and
/// its status. Asserts the stage only appended to the lists.
pub fn store(session: *Session, gpa: Allocator, stage: Stage, out: *const Outputs, before: Lengths, status: StageStatus) Allocator.Error!void {
    var unit: Unit = .{ .status = status, .added = out.* };
    var tables: [fields.len]Violations = @splat(.{});
    defer for (&tables) |*t| t.deinit(gpa);
    inline for (fields, 0..) |f, k| {
        const F = @FieldType(Outputs, f);
        const now = &@field(out.*, f);
        assert(lengthOf(F, now) >= before[k]);
        if (F == Violations) {
            for (before[k]..now.len()) |row| try tables[k].pushRow(gpa, now, @intCast(row));
            @field(unit.added, f) = tables[k];
        } else if (comptime isList(F)) {
            @field(unit.added, f) = .fromOwnedSlice(now.items[before[k]..]);
        }
    }
    session.store(gpa, stage.name(), @tagName(stage), Unit, &unit);
}

// ---- private ----

fn isList(comptime F: type) bool {
    return @typeInfo(F) == .@"struct" and @hasField(F, "items") and @hasField(F, "capacity");
}

fn lengthOf(comptime F: type, v: *const F) usize {
    if (F == Violations) return v.len();
    if (comptime isList(F)) return v.items.len;
    return 0;
}
