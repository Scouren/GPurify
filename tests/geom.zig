//! geom suite, ported from crates/geom/tests (units and core).
const std = @import("std");

test "the testing allocator records no stack traces unless asked" {
    // Oracle: std.heap.SafeAllocator's own setting, against the edit
    // build.zig makes to Zig's test runner. If a new Zig words its runner
    // differently the edit misses, every suite pays a stack unwind per
    // allocation again (three to ten times the run time), and this fails.
    const recorded = std.testing.allocator_instance.stack_trace_size != 0;
    try std.testing.expect(@import("paths").alloc_traces or !recorded);
}

test {
    _ = @import("geom/units.zig");
    _ = @import("geom/bbox_laws.zig");
    _ = @import("geom/connectivity_components.zig");
    _ = @import("geom/store_layout.zig");
    _ = @import("geom/view_validation.zig");
    _ = @import("geom/hole_binding.zig");
    _ = @import("geom/ops_predicates.zig");
    _ = @import("geom/index_pairs.zig");
    _ = @import("geom/rects_decomposition.zig");
    _ = @import("geom/boolean_laws.zig");
    _ = @import("geom/boolean_random.zig");
    _ = @import("geom/boolean_rectilinear.zig");
    _ = @import("geom/boolean_skew.zig");
    _ = @import("geom/boolean_octilinear.zig");
    _ = @import("geom/boolean_anyangle.zig");
    _ = @import("geom/boolean_memory.zig");
    _ = @import("geom/corner_model.zig");
    _ = @import("geom/width_pairs.zig");
    _ = @import("geom/notch_corners.zig");
    _ = @import("geom/derive_ops.zig");
    _ = @import("geom/sizing.zig");
    _ = @import("geom/gaps.zig");
    _ = @import("geom/width_anyangle.zig");
    _ = @import("geom/derive_anyangle.zig");
    _ = @import("geom/decompose.zig");
    _ = @import("geom/tracks.zig");
}
