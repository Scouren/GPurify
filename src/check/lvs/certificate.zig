//! Whether a pairing of two graphs is whole: with nothing left to report
//! about any pair (interpret.zig, `matesInto`), a whole pairing shows that
//! the graphs are one circuit, wherever the pairing comes from. In: the two
//! graphs, each node's partner and the seeds. Out: yes or no, the same in
//! every build, since a match may rest on it. It asserts nothing about the
//! pairing: a wrong one is an answer here.
//!
//! Contents:
//! - `pub fn holds(layout: *const Graph, reference: *const Graph, layout_mate: []const u32, ref_mate: []const u32, seeds: []const u32) bool`

const std = @import("std");
const graph = @import("graph.zig");
const Graph = graph.Graph;
const no_net = graph.no_net;
const verdict = @import("verdict.zig");

/// One graph, its nodes' partners and its first node among all.
const Half = struct { side: verdict.Side, g: *const Graph, mate: []const u32, base: usize };

/// Whether `layout_mate` and `ref_mate`, each a node's partner on the other
/// side (devices, then nets; a number past the last for none), are one
/// pairing, one to one, of devices with devices and nets with nets, that
/// covers every device and every net that needs one
/// (`verdict.needsPartner`) of both graphs, each net's partner of its own seed (`seeds` by node, layout
/// first; `no_net`, or a node past the end, has none).
pub fn holds(layout: *const Graph, reference: *const Graph, layout_mate: []const u32, ref_mate: []const u32, seeds: []const u32) bool {
    const sides = [2]Half{ .{ .side = .layout, .g = layout, .mate = layout_mate, .base = 0 }, .{ .side = .reference, .g = reference, .mate = ref_mate, .base = layout_mate.len } };
    return halfHolds(sides[0], sides[1], seeds) and halfHolds(sides[1], sides[0], seeds);
}

// ---- private ----

/// `holds` for the nodes of `a`. Each partner names its node back, so no
/// two nodes of `a` have one.
fn halfHolds(a: Half, b: Half, seeds: []const u32) bool {
    const devices = a.g.deviceCount();
    if (a.mate.len != @as(usize, devices) + a.g.netCount()) return false;
    for (a.mate, 0..) |mate, node| {
        if (mate >= b.mate.len) {
            if (node < devices) return false;
            if (verdict.needsPartner(a.side, a.g, @intCast(node - devices))) return false;
            continue;
        }
        if (b.mate[mate] != node) return false;
        if ((node < devices) != (mate < b.g.deviceCount())) return false;
        if (seedOf(seeds, a.base + node) != seedOf(seeds, b.base + mate)) return false;
    }
    return true;
}

fn seedOf(seeds: []const u32, node: usize) u32 {
    return if (node < seeds.len) seeds[node] else no_net;
}
