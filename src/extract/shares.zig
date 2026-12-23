//! What the closed forms give each region and each pair of regions, summed
//! as it is found: every coupling and the ground capacitance another
//! conductor takes away. In: amounts, from the sidewalls (lateral.zig), the
//! strips beside them (fringe.zig) and the plates (overlap.zig). Out: one
//! coupling element per pair, and per region what its ground C loses.
//!
//! One slot per pair, not one entry per facing: the memory grows with the
//! neighbours a region has, not with how often they meet.
//!
//! Contents:
//! - `pub const Shares = struct { found, taken }`, `init(gpa: Allocator, regions: usize) Allocator.Error!Shares`, `deinit`,
//!   `add(s: *Shares, gpa: Allocator, rects: *const RectStore, rows: [2]u32, ff: f64) Allocator.Error!void`,
//!   `groundOf(s: *const Shares, region: usize, full_ff: f64) f64`,
//!   `couplingsInto(s: *const Shares, gpa: Allocator, rects: *const RectStore, out: *ParasiticNetwork) Allocator.Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const RectStore = @import("rects.zig").RectStore;
const none = @import("stack.zig").none;
const ParasiticNetwork = @import("network.zig").ParasiticNetwork;

/// The couplings and the ground C taken, found so far.
pub const Shares = struct {
    found: std.AutoHashMapUnmanaged([2]u32, Coupled) = .empty,
    /// Per region, the fF of its ground C other conductors take.
    taken: []f64,

    /// Nothing found yet over `regions` regions.
    pub fn init(gpa: Allocator, regions: usize) Allocator.Error!Shares {
        const taken = try gpa.alloc(f64, regions);
        @memset(taken, 0.0);
        return .{ .taken = taken };
    }

    pub fn deinit(s: *Shares, gpa: Allocator) void {
        s.found.deinit(gpa);
        gpa.free(s.taken);
    }

    /// Adds `ff` between the regions of two rows of different nets.
    pub fn add(s: *Shares, gpa: Allocator, rects: *const RectStore, rows: [2]u32, ff: f64) Allocator.Error!void {
        assert(!rects.sameNet(rows[0], rows[1]));
        if (ff == 0.0) return;
        var key = [2]u32{ rects.region.items[rows[0]], rects.region.items[rows[1]] };
        var by = rows;
        assert(key[0] != none and key[1] != none);
        if (key[0] > key[1]) {
            std.mem.swap(u32, &key[0], &key[1]);
            std.mem.swap(u32, &by[0], &by[1]);
        }
        const slot = try s.found.getOrPut(gpa, key);
        if (!slot.found_existing) slot.value_ptr.* = .{ .regions = key, .rows = by, .ff = 0.0 };
        slot.value_ptr.ff += ff;
    }

    /// What `region` keeps of its ground C of `full_ff`, unshielded.
    pub fn groundOf(s: *const Shares, region: usize, full_ff: f64) f64 {
        assert(region < s.taken.len);
        return if (full_ff > s.taken[region]) full_ff - s.taken[region] else @min(full_ff, 0.0);
    }

    /// Appends one element per pair, regions ascending; a pair whose sum is
    /// not positive and finite is left out.
    pub fn couplingsInto(s: *const Shares, gpa: Allocator, rects: *const RectStore, out: *ParasiticNetwork) Allocator.Error!void {
        const sorted = try gpa.alloc(Coupled, s.found.count());
        defer gpa.free(sorted);
        var it = s.found.valueIterator();
        for (sorted) |*f| f.* = it.next().?.*;
        std.mem.sortUnstable(Coupled, sorted, {}, Coupled.less);
        for (sorted) |f| try rects.couple(gpa, f.rows, f.ff, out);
    }
};

/// Two regions' coupling so far, fF, and a row of each.
const Coupled = struct {
    regions: [2]u32,
    rows: [2]u32,
    ff: f64,

    fn less(_: void, a: Coupled, b: Coupled) bool {
        return a.regions[0] < b.regions[0] or (a.regions[0] == b.regions[0] and a.regions[1] < b.regions[1]);
    }
};
