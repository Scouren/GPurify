//! The memory of loading and of the DRC stage. A rule's working memory is
//! released, or kept for reuse, before the next rule runs, so the stage's
//! peak is its largest rule's and not the sum over the deck; loading leaves
//! the flat store in its arena and not the rows it was sorted from.
//! Measured with an allocator that counts bytes, on the synthetic benchmark
//! layout.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const Alignment = std.mem.Alignment;
const geom = @import("geom");
const gpurify = @import("gpurify");
const synth = @import("testgen").synth;
const io = testing.io;

/// The benchmark deck's layers, with no rules.
const head =
    \\grid 1nm
    \\layer m1 = gds(1, 0)
    \\layer v1 = gds(2, 0)
    \\layer boundary = gds(3, 0)
    \\
;

/// Live, peak and ever-requested bytes of every allocation made through
/// it, over a child.
const Counting = struct {
    child: Allocator,
    live: usize = 0,
    peak: usize = 0,
    /// Every byte requested, frees not subtracted: what an arena child keeps.
    asked: usize = 0,

    fn allocator(c: *Counting) Allocator {
        return .{ .ptr = c, .vtable = &.{ .alloc = alloc, .resize = resize, .remap = remap, .free = free } };
    }

    fn grew(c: *Counting, old: usize, new: usize) void {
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
        c.child.rawFree(memory, alignment, ret);
        c.grew(memory.len, 0);
    }
};

// ---- private ----

/// The bytes `store`'s columns hold, spare capacity included.
fn storeBytes(store: *const geom.GeometryStore) usize {
    var sum: usize = 0;
    inline for (@typeInfo(geom.GeometryStore).@"struct".field_names) |name| sum += @field(store, name).capacity * @sizeOf(@TypeOf(@field(store, name).items[0]));
    return sum;
}

/// The peak bytes `runChecks` holds through its `gpa` for a DRC of the
/// 20,000-shape synthetic layout under `deck`.
fn drcPeak(deck: []const u8) !usize {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const s = try synth.generate(arena, .{ .seed = 1, .shapes = 20_000 });
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "synth.deck", .data = deck });
    var bytes: std.ArrayList(u8) = .empty;
    try synth.writeGds(arena, &s, &bytes);
    var diag: gpurify.LoadDiagnostic = .{};
    const loaded = try gpurify.loadBytes(testing.allocator, arena, io, tmp.dir, .{ .layout = "synth.gds", .deck = "synth.deck" }, bytes.items, &.{}, &diag);
    var ediag: gpurify.ExtractDiagnostic = .none;
    const extracted = try gpurify.extract(arena, &loaded, &ediag);
    var counting: Counting = .{ .child = testing.allocator };
    var out: gpurify.Outputs = .{};
    const summary = try gpurify.runChecks(counting.allocator(), arena, &loaded, &extracted, .{ .checks = .{ .drc = true } }, &out);
    try testing.expectEqual(0, counting.live);
    try testing.expectEqual(0, summary.rules_skipped);
    return counting.peak;
}

test "a second rule's run does not raise the DRC stage's peak memory" {
    // Oracle: a count of live bytes, not RSS. The same width rule run once
    // and then twice under two names: the second run needs nothing the
    // first did not, so the peak may grow only by the second rule's own
    // findings and run row, far under a tenth. Working memory kept until
    // the stage ends instead doubles it; a third and a fourth rule over the
    // same layer must not raise it either.
    const once = try drcPeak(head ++ "rule a width(m1) >= 100nm\n");
    const twice = try drcPeak(head ++ "rule a width(m1) >= 100nm\nrule b width(m1) >= 100nm\n");
    const mixed = try drcPeak(head ++ "rule a width(m1) >= 100nm\nrule b area(m1) >= 40000nm2\nrule c width(m1) >= 100nm\nrule d area(m1) >= 40000nm2\n");
    const two_kinds = try drcPeak(head ++ "rule a width(m1) >= 100nm\nrule b area(m1) >= 40000nm2\n");
    try testing.expect(once > 0);
    try testing.expect(twice <= once + once / 10);
    try testing.expect(mixed <= two_kinds + two_kinds / 10);
}

test "loading keeps the flat store in its arena, not the rows it was sorted from" {
    // Oracle: a count of the bytes requested from the load arena, which an
    // arena keeps, against the bytes the loaded store's columns hold. The
    // store is sorted by layer from unsorted rows of about its size: rows
    // grown in the arena leave about one and a half stores behind, which
    // this bound refuses; the library, the deck, the strings and the sort's
    // permutation of this layout are under a tenth of the store, so the
    // store plus a quarter covers them.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    var counted: Counting = .{ .child = arena_state.allocator() };
    const arena = counted.allocator();
    var gen_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer gen_state.deinit();
    const s = try synth.generate(gen_state.allocator(), .{ .seed = 1, .shapes = 20_000 });
    var bytes: std.ArrayList(u8) = .empty;
    try synth.writeGds(gen_state.allocator(), &s, &bytes);
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "synth.deck", .data = head });
    var diag: gpurify.LoadDiagnostic = .{};
    const loaded = try gpurify.loadBytes(testing.allocator, arena, io, tmp.dir, .{ .layout = "synth.gds", .deck = "synth.deck" }, bytes.items, &.{}, &diag);
    const store = storeBytes(&loaded.store);
    try testing.expect(loaded.store.polyCount() >= 10_000);
    try testing.expect(counted.asked <= store + store / 4);
}
