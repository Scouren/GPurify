//! The memory of loading and of the DRC stage. A rule's working memory is
//! released before the next rule runs, so the stage's peak is its largest
//! rule's and not the sum over the deck; loading leaves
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

/// The bytes `store`'s rows need: its columns' lengths, not capacities.
fn storeBytes(store: *const geom.GeometryStore) usize {
    var sum: usize = 0;
    inline for (@typeInfo(geom.GeometryStore).@"struct".field_names) |name| sum += @field(store, name).items.len * @sizeOf(@TypeOf(@field(store, name).items[0]));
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

test "loading keeps the flat store in its arena and nothing it was built from" {
    // Oracle: a count of the bytes requested from the load arena, which an
    // arena keeps, against the bytes the loaded store's rows need (lengths,
    // not capacities). Left in the arena, the unsorted rows cost about one
    // store, a column's spare capacity up to half of one, the sort's
    // permutation 4 bytes a row (about a twenty-fifth), and a derived layer
    // appended past a full column a second copy of it; the deck derives one
    // layer, as large as the drawn ones, so that path is on the count. The
    // library, the deck, the strings and the labels of this layout are
    // about 21 kB, under a hundredth of the store; the bound allows a
    // fiftieth, under the permutation alone.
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
    try tmp.dir.writeFile(io, .{ .sub_path = "synth.deck", .data = head ++ "layer m1v1 = m1 or v1\n" });
    var diag: gpurify.LoadDiagnostic = .{};
    const loaded = try gpurify.loadBytes(testing.allocator, arena, io, tmp.dir, .{ .layout = "synth.gds", .deck = "synth.deck" }, bytes.items, &.{}, &diag);
    const store = storeBytes(&loaded.store);
    try testing.expect(loaded.store.polyCount() >= 10_000);
    try testing.expect(counted.asked <= store + store / 50);
}

test "the DRC stage's peak is its largest rule's: no rule's working memory outlives it" {
    // Oracle: a count of live bytes, not RSS. Each rule of the benchmark
    // deck alone, then the whole deck in one run: the run may hold only
    // the largest rule's working memory plus every rule's findings and run
    // rows, a few kilobytes, so its peak is at most the largest alone plus
    // a hundredth. A rule's buffers kept past it (released at the stage's
    // end, or kept for reuse by its kind) sit under the next kind's peak
    // and raise the run's by 4 to 14% on this layout.
    const rules = [_][]const u8{
        "rule m1.width width(m1) >= 100nm\n",
        "rule m1.space space(m1) >= 100nm\n",
        "rule v1.m1.enclosure enclosure(v1, m1) >= 20nm\n",
        "rule m1.area area(m1) >= 40000nm2\n",
        "rule m1.density.min density(m1, boundary; window: 100000nm, step: 100000nm) >= 0.08\n",
        "rule m1.density.max density(m1, boundary; window: 100000nm, step: 100000nm) <= 0.5\n",
    };
    var largest: usize = 0;
    var deck: std.ArrayList(u8) = .empty;
    defer deck.deinit(testing.allocator);
    try deck.appendSlice(testing.allocator, head);
    // The deck's order puts a smaller rule after a larger one's buffers,
    // and the enclosure, the largest, in the middle.
    for (rules) |rule| {
        var one: std.ArrayList(u8) = .empty;
        defer one.deinit(testing.allocator);
        try one.print(testing.allocator, "{s}{s}", .{ head, rule });
        largest = @max(largest, try drcPeak(one.items));
        try deck.appendSlice(testing.allocator, rule);
    }
    // The same rules again after the largest, area first: its buffers under
    // the width rule's peak.
    try deck.appendSlice(testing.allocator, "rule again.area area(m1) >= 40000nm2\nrule again.width width(m1) >= 100nm\n");
    const all = try drcPeak(deck.items);
    try testing.expect(largest > 0);
    try testing.expect(all <= largest + largest / 100);
}
