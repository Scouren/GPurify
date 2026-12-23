//! The conductor layers of an extraction as a stack of slabs, what the
//! plates (overlap.zig) and the strips beside a wire (fringe.zig) look up
//! and down through. In: the deck's conductors, its stack, which layers
//! hold a rectangle. Out: `Level`s, lowest bottom first.
//!
//! Contents:
//! - `pub const Level = struct { layer: LayerId, bottom: f64, top: f64, k: f64, priced: bool }`
//! - `pub fn levelsInto(gpa: Allocator, rects: *const RectStore, problem: Problem, out: *std.ArrayList(Level)) Allocator.Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const LayerId = @import("geom").LayerId;
const stack_mod = @import("stack.zig");
const RectStore = @import("rects.zig").RectStore;
const pattern = @import("pattern/root.zig");
const Problem = @import("analytical.zig").Problem;

/// One conductor layer in the stack: bottom and top, nm, the permittivity
/// above it, and whether the closed forms price it.
pub const Level = struct {
    layer: LayerId,
    bottom: f64,
    top: f64,
    k: f64,
    priced: bool,

    fn less(_: void, a: Level, b: Level) bool {
        if (a.bottom != b.bottom) return a.bottom < b.bottom;
        if (a.top != b.top) return a.top < b.top;
        return @backingInt(a.layer) < @backingInt(b.layer);
    }
};

/// Every conductor layer with a finite height and thickness and a
/// rectangle on it, once, into `out` (cleared), by bottom, then top.
pub fn levelsInto(gpa: Allocator, rects: *const RectStore, problem: Problem, out: *std.ArrayList(Level)) Allocator.Error!void {
    out.clearRetainingCapacity();
    for (problem.conductors, 0..) |layer, i| {
        if (std.mem.findScalar(LayerId, problem.conductors[0..i], layer) != null) continue;
        const row = @backingInt(layer);
        if (row >= problem.stack.sheet_res_ohm_sq.len) continue;
        const bottom = stack_mod.value(problem.stack.height_nm, row);
        const top = bottom + stack_mod.value(problem.stack.thickness_nm, row);
        if (!std.math.isFinite(bottom) or !std.math.isFinite(top) or rects.store.polysOnLayer(layer).len() == 0) continue;
        const k = stack_mod.value(problem.stack.dielectric_k, row);
        try out.append(gpa, .{ .layer = layer, .bottom = bottom, .top = top, .k = k, .priced = !pattern.covers(problem.patterns, layer) });
    }
    std.mem.sortUnstable(Level, out.items, {}, Level.less);
    assert(out.items.len <= problem.conductors.len);
}
