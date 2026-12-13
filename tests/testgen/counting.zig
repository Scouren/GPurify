//! An allocator that counts: live, peak and ever-requested bytes of every
//! allocation made through it, over a child. For tests that bound memory
//! by bytes, not RSS. Split out of tests/gpurify/drc_memory.zig at its
//! second user (tests/geom/boolean_memory.zig). Safe to share between
//! threads when its child is: the counts update under a spin lock, so
//! `peak` is the live total over every thread's allocations.
//!
//! Contents:
//! - `pub const Counting = struct { child, live, peak, asked }`, `Counting.allocator(c: *Counting) Allocator`

const std = @import("std");
const Allocator = std.mem.Allocator;
const Alignment = std.mem.Alignment;

/// Live, peak and ever-requested bytes of every allocation made through
/// it, over a child.
pub const Counting = struct {
    child: Allocator,
    live: usize = 0,
    peak: usize = 0,
    /// Every byte requested, frees not subtracted: what an arena child keeps.
    asked: usize = 0,
    lock: std.atomic.Mutex = .unlocked,

    pub fn allocator(c: *Counting) Allocator {
        return .{ .ptr = c, .vtable = &.{ .alloc = alloc, .resize = resize, .remap = remap, .free = free } };
    }

    fn grew(c: *Counting, old: usize, new: usize) void {
        while (!c.lock.tryLock()) std.atomic.spinLoopHint();
        defer c.lock.unlock();
        c.live = c.live - old + new;
        c.peak = @max(c.peak, c.live);
        c.asked += new -| old;
    }

    fn alloc(ctx: *anyopaque, len: usize, alignment: Alignment, ret: usize) ?[*]u8 {
        const c: *Counting = @ptrCast(@alignCast(ctx));
        const p = c.child.rawAlloc(len, alignment, ret) orelse return null;
        c.grew(0, len);
        return p;
    }

    fn resize(ctx: *anyopaque, memory: []u8, alignment: Alignment, new_len: usize, ret: usize) bool {
        const c: *Counting = @ptrCast(@alignCast(ctx));
        if (!c.child.rawResize(memory, alignment, new_len, ret)) return false;
        c.grew(memory.len, new_len);
        return true;
    }

    fn remap(ctx: *anyopaque, memory: []u8, alignment: Alignment, new_len: usize, ret: usize) ?[*]u8 {
        const c: *Counting = @ptrCast(@alignCast(ctx));
        const p = c.child.rawRemap(memory, alignment, new_len, ret) orelse return null;
        c.grew(memory.len, new_len);
        return p;
    }

    fn free(ctx: *anyopaque, memory: []u8, alignment: Alignment, ret: usize) void {
        const c: *Counting = @ptrCast(@alignCast(ctx));
        // Counted out first: another thread may take the bytes at once.
        c.grew(memory.len, 0);
        c.child.rawFree(memory, alignment, ret);
    }
};
