//! Partition refinement: the matching algorithm, the iterative graph
//! labelling of C. Ebeling, "GeminiII: a second generation layout validation
//! program", ICCAD 1988, doi:10.1109/ICCAD.1988.122520. In: the two reduced
//! graphs. Out: a class per layout node and per-class tallies in a
//! `Partition`. Classes split by a hash of their neighbours' classes until
//! stable (partition.zig), then by sizes no tolerance bridges (sizes.zig),
//! then by the connected part a node lies in (parts.zig); a balanced stall is
//! broken by a trial pairing (trial.zig), and refinement resumes. Ported from
//! crates/check/src/lvs/refine.rs (`refine_into`, `publish`).
//!
//! Contents:
//! - `pub const Partition`, `pub const Sides`
//! - `pub fn refineInto(gpa: Allocator, layout: *const Graph, reference: *const Graph, max_rounds: u32, tolerance: f64, names: ParamNames, controls: *const LvsControls, seeds: []const u32, models_aside: bool, out: *Partition) Allocator.Error!bool`
//! - `pub const partition` (partition.zig): the refinement partition over both graphs
//! - `pub const trial` (trial.zig): breaking a stall, and its bounds

const std = @import("std");
const Allocator = std.mem.Allocator;
const LvsControls = @import("ingest").deck.LvsControls;
const graph = @import("../graph.zig");
const Graph = graph.Graph;
const no_net = graph.no_net;
const ParamNames = @import("../reduce/root.zig").law.ParamNames;
const part = @import("partition.zig");
const parts = @import("parts.zig");
const sizes = @import("sizes.zig");
pub const trial = @import("trial.zig");
pub const partition = part;

pub const Partition = part.Partition;
pub const Sides = part.Sides;

/// Refines until stable into `out`. False when more than `max_rounds`
/// passes in a row split a class without settling, which says nothing about
/// whether the graphs match; the count restarts at each tie-break and each
/// trial, so the number of symmetries does not spend it. `tolerance` and
/// `controls` are the verdict's, which a trial's devices must meet. Nets
/// sharing a `seeds` entry (by node, layout first) start in a class of
/// their own; with `models_aside` devices start one class per kind.
pub fn refineInto(gpa: Allocator, layout: *const Graph, reference: *const Graph, max_rounds: u32, tolerance: f64, names: ParamNames, controls: *const LvsControls, seeds: []const u32, models_aside: bool, out: *Partition) Allocator.Error!bool {
    const split = layout.deviceCount() + layout.netCount();
    const sides: Sides = .{ .layout = layout, .reference = reference, .split = split, .names = names, .controls = controls, .seeds = seeds, .models_aside = models_aside };
    try out.seed(gpa, sides);
    var pass_no: u32 = 0;
    var cursor: u32 = 0;
    if (!try trial.settle(out, gpa, sides, max_rounds, &pass_no)) return false;
    var uneven: std.ArrayList(u32) = .empty;
    defer uneven.deinit(gpa);
    if (!try sizes.splitBySize(out, gpa, sides, max_rounds, tolerance, &pass_no, &uneven)) return false;
    out.apart = uneven.items.len != 0 or !trial.agreed(out, sides, tolerance);
    // A size too many on one side: the devices of that size that do have a
    // partner take it first, so the one without is what is left.
    var without: usize = 0;
    for (uneven.items) |node| {
        if (without == trial.tries) break;
        if (!trial.stalled(out, node)) continue;
        if (!try trial.resolve(out, gpa, node, sides, max_rounds, tolerance, &pass_no)) return false;
        without += @intFromBool(trial.stalled(out, node));
    }
    switch (try parts.splitByPart(out, gpa, sides)) {
        .none => {},
        .some => if (!try trial.settle(out, gpa, sides, max_rounds, &pass_no)) return false,
        .apart => out.apart = true,
    }
    while (true) {
        while (cursor < split and trial.settled(out, cursor)) cursor += 1;
        const node = for (cursor..split) |n| (if (trial.stalled(out, @intCast(n))) break @as(u32, @intCast(n))) else {
            try publish(gpa, out, split);
            return true;
        };
        const classes = out.start.items.len;
        if (!try trial.resolve(out, gpa, node, sides, max_rounds, tolerance, &pass_no)) return false;
        if (out.start.items.len != classes) continue;
        // No partner tried fits, and there may be more than are tried. The
        // class with the fewest leaves the least out, and what a pair there
        // brings may settle this one.
        const other = trial.fewest(out);
        if (!try trial.resolve(out, gpa, other, sides, max_rounds, tolerance, &pass_no)) return false;
        if (out.start.items.len != classes) continue;
        if (!try trial.giveUp(out, gpa, node, sides, max_rounds, &pass_no)) return false;
    }
}

// ---- private ----

/// Per-class tallies and the layout classes, as the verdict reads them.
fn publish(gpa: Allocator, p: *Partition, split: u32) Allocator.Error!void {
    p.assertValid(split);
    p.layout_tally.clearRetainingCapacity();
    try p.layout_tally.appendSlice(gpa, p.layout_size.items);
    p.ref_tally.clearRetainingCapacity();
    for (p.size.items, p.layout_size.items) |all, layout| try p.ref_tally.append(gpa, all - layout);
    p.ref_first.clearRetainingCapacity();
    try p.ref_first.appendNTimes(gpa, no_net, p.start.items.len);
    for (p.class.items[split..], split..) |class, node| {
        if (class == part.no_class) continue;
        p.ref_first.items[class] = @min(p.ref_first.items[class], @as(u32, @intCast(node)) - split);
    }
    p.layout_class.clearRetainingCapacity();
    try p.layout_class.appendSlice(gpa, p.class.items[0..split]);
}
