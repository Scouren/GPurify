//! An allocator that hands out at most a fixed number of bytes in all,
//! for a reader whose input can name far more than it holds (a macro that
//! doubles at every level, a range or instance array 2^16 wide): past the
//! budget a request fails and `exceeded` says why, so the reader can
//! refuse the input as too large rather than run out of memory.
//!
//! Contents:
//! - `pub const Budget`, `Budget.allocator(b: *Budget) Allocator`

const std = @import("std");
const Allocator = std.mem.Allocator;
const Alignment = std.mem.Alignment;

/// `child`, refusing any request that would take more than `left` bytes
/// beyond what has been freed; a freed or shrunk block is given back.
pub const Budget = struct {
    child: Allocator,
    left: usize,
    /// Whether a request was refused for the budget, not by `child`.
    exceeded: bool = false,

    /// The budgeted allocator; `b` must outlive it.
    pub fn allocator(b: *Budget) Allocator {
        return .{ .ptr = b, .vtable = &.{ .alloc = alloc, .resize = resize, .remap = remap, .free = free } };
    }

    fn take(b: *Budget, n: usize) bool {
        std.debug.assert(n > 0);
        if (n > b.left) {
            b.exceeded = true;
            return false;
        }
        b.left -= n;
        return true;
    }

    /// The budget change of `old` bytes becoming `new`: taken when it
    /// grows; false when the budget refuses.
    fn grow(b: *Budget, old: usize, new: usize) bool {
        return new <= old or b.take(new - old);
    }

    /// Undoes `grow` when the child refused, or gives back a shrink.
    fn settle(b: *Budget, old: usize, new: usize, done: bool) void {
        if (done and new < old) b.left += old - new;
        if (!done and new > old) b.left += new - old;
    }

    fn alloc(ctx: *anyopaque, len: usize, alignment: Alignment, ret_addr: usize) ?[*]u8 {
        const b: *Budget = @ptrCast(@alignCast(ctx));
        if (!b.take(len)) return null;
        const got = b.child.rawAlloc(len, alignment, ret_addr);
        if (got == null) b.left += len;
        return got;
    }

    fn resize(ctx: *anyopaque, memory: []u8, alignment: Alignment, new_len: usize, ret_addr: usize) bool {
        const b: *Budget = @ptrCast(@alignCast(ctx));
        if (!b.grow(memory.len, new_len)) return false;
        const done = b.child.rawResize(memory, alignment, new_len, ret_addr);
        b.settle(memory.len, new_len, done);
        return done;
    }

    fn remap(ctx: *anyopaque, memory: []u8, alignment: Alignment, new_len: usize, ret_addr: usize) ?[*]u8 {
        const b: *Budget = @ptrCast(@alignCast(ctx));
        if (!b.grow(memory.len, new_len)) return null;
        const got = b.child.rawRemap(memory, alignment, new_len, ret_addr);
        b.settle(memory.len, new_len, got != null);
        return got;
    }

    fn free(ctx: *anyopaque, memory: []u8, alignment: Alignment, ret_addr: usize) void {
        const b: *Budget = @ptrCast(@alignCast(ctx));
        b.left += memory.len;
        b.child.rawFree(memory, alignment, ret_addr);
    }
};

// ---- tests ----

test "a budget refuses past its bytes, gives back what is freed, and says why it refused" {
    // Oracle: construct-from-answer: 100 bytes allow 60 then 40, not one
    // more; freeing the 60 allows 60 again; a child's own refusal is not
    // the budget's.
    var b: Budget = .{ .child = std.testing.allocator, .left = 100 };
    const a = b.allocator();
    const x = try a.alloc(u8, 60);
    const y = try a.alloc(u8, 40);
    try std.testing.expectError(error.OutOfMemory, a.alloc(u8, 1));
    try std.testing.expect(b.exceeded);
    a.free(x);
    const z = try a.alloc(u8, 60);
    a.free(z);
    a.free(y);
    try std.testing.expectEqual(100, b.left);
    var failing: Budget = .{ .child = std.testing.failing_allocator, .left = 100 };
    try std.testing.expectError(error.OutOfMemory, failing.allocator().alloc(u8, 1));
    try std.testing.expect(!failing.exceeded);
    try std.testing.expectEqual(100, failing.left);
}
