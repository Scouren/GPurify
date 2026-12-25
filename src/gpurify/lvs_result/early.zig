//! Early LVS (catalog LVS-082; gap report L33): before the blocks are
//! done, compare what is: the blocks by name and pins (load boxed every
//! placed cell) and how the top connects them. In: one side's graph as
//! the comparison is given it. Out: the same graph with no device
//! parameter and no bulk terminal, so neither is compared.
//!
//! Contents:
//! - `pub fn strip(gpa: Allocator, g: *lvs.Graph) Allocator.Error!void`
//! - private `DropAll`: its `rewrite` is `pub` only because `graph.rewriteParams` looks it up at comptime

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const lvs = @import("check").lvs;

/// Appends no parameter: every device's go.
const DropAll = struct {
    pub fn rewrite(_: DropAll, _: Allocator, _: *const lvs.Graph, _: u32, _: *std.ArrayList(lvs.Param)) Allocator.Error!void {}
};

/// Drops every parameter and every bulk terminal of `g`; nets stay.
pub fn strip(gpa: Allocator, g: *lvs.Graph) Allocator.Error!void {
    const devices = g.deviceCount();
    try lvs.graph.rewriteParams(gpa, g, DropAll{});
    assert(g.param.items.len == 0);
    // `dropUnextractedBulk` drops a side's bulks when the layout it is
    // given has none: an empty graph has none.
    const no_bulk: lvs.Graph = .{};
    var dropped: std.ArrayList(lvs.Bodiless) = .empty;
    try lvs.prepare.dropUnextractedBulk(gpa, &no_bulk, g, &dropped);
    assert(dropped.items.len == 0); // of no model it holds
    for (g.terminal_role.items) |role| assert(role != .bulk);
    assert(g.deviceCount() == devices);
}
