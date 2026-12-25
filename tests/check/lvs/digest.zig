//! Byte-identity lock on the whole comparison: every verdict of a seeded
//! corpus, folded into two FNV-1a hashes: who is whose partner with the rows
//! as listed, and each report's lines sorted. Class numbering orders only
//! the `ClassImbalance` rows, which the first leaves out, as it does a net
//! with nothing on it, so a renumbering moves neither; a change in what is
//! reported moves the second. Ported from crates/check/tests/lvs/digest.rs
//! and common/mod.rs (`seeded_corpus`): 320 random graphs against a permuted
//! twin, every other one perturbed, then chains and a differential pair
//! against themselves. The second hash was Rust's until nets that need no
//! partner left the classes: 13 imbalance rows about them went and no
//! verdict, pair or other row changed. 186 of 325 verdicts match. They lock
//! refinement's own report, so the search near the error is off; a second
//! comparison with it on must reach the same verdict in no more rows.

const std = @import("std");
const testing = std.testing;
const Rng = @import("testgen").Rng;
const Graph = @import("check").lvs.Graph;
const common = @import("common.zig");
const gpa = testing.allocator;

const Digests = struct { paired: u64, canonical: u64, verdicts: u32 };

// ---- private ----

fn fnv(hash: *u64, text: []const u8) void {
    for (text) |byte| hash.* = (hash.* ^ byte) *% 0x100_0000_01b3;
}

fn fold(d: *Digests, reference: *const Graph, r: *const common.Result) !void {
    var buf: std.Io.Writer.Allocating = .init(gpa);
    defer buf.deinit();
    try buf.writer.print("{t}", .{r.verdict});
    const devices = r.reference_row_start.items.len - 1;
    for (r.foundMate(), 0..) |mate, node| {
        if (node >= devices and reference.terminalsOn(r.reference_net_origin.items[node - devices]).devices.len == 0) continue;
        try buf.writer.print(" {d}", .{mate});
    }
    for (r.found.items) |row| if (row != .class_imbalance) try common.writeDiscrepancy(&buf.writer, row);
    fnv(&d.paired, buf.written());
    buf.clearRetainingCapacity();
    try common.writeCanonical(&buf.writer, r);
    fnv(&d.canonical, buf.written());
    d.verdicts += 1;
}

fn run(d: *Digests, layout: *const Graph, reference: *const Graph) !void {
    var r = try common.compare(layout, reference, .{ .max_sweeps = 0 });
    defer r.deinit(gpa);
    try fold(d, reference, &r);
    var near = try common.compare(layout, reference, .{});
    defer near.deinit(gpa);
    try testing.expectEqual(r.verdict, near.verdict);
    try testing.expect(near.found.items.len <= r.found.items.len and !near.spread);
    try testing.expectEqual(r.found.items.len == 0, near.found.items.len == 0);
}

/// Every verdict of the seeded corpus, folded as Rust's `seeded_corpus`
/// orders them.
fn seededCorpus() !Digests {
    var d: Digests = .{ .paired = 0xcbf2_9ce4_8422_2325, .canonical = 0xcbf2_9ce4_8422_2325, .verdicts = 0 };
    var rng = Rng.init(0x5eed);
    for (0..320) |round| {
        const scale: u64 = if (round < 300) 40 else 400;
        const devices: u32 = 1 + @as(u32, @intCast(rng.below(scale)));
        const nets: u32 = 1 + @as(u32, @intCast(rng.below(scale * 3 / 4)));
        var g = try common.randomGraph(&rng, devices, nets);
        defer g.deinit(gpa);
        const dm = try common.perm(&rng, g.deviceCount());
        defer gpa.free(dm);
        const nm = try common.perm(&rng, g.netCount());
        defer gpa.free(nm);
        var twin = try common.permute(&g, dm, nm);
        defer twin.deinit(gpa);
        if (round % 2 == 0) {
            var other = try common.perturbed(&rng, &twin);
            defer other.deinit(gpa);
            try run(&d, &g, &other);
        } else try run(&d, &g, &twin);
    }
    for ([_]u32{ 1, 2, 7, 40 }) |len| {
        var c = try common.chain(len);
        defer c.deinit(gpa);
        try run(&d, &c, &c);
    }
    var pair = try common.differentialPair();
    defer pair.deinit(gpa);
    try run(&d, &pair, &pair);
    return d;
}

test "the seeded corpus verdicts are unchanged" {
    // Oracle: golden, digest.rs over the same corpus, last moved after
    // a separate search for a match by definition agreed with all 325
    // verdicts. Who is whose partner, and what each report says.
    const d = try seededCorpus();
    try testing.expectEqual(@as(u32, 325), d.verdicts);
    try testing.expectEqual(@as(u64, 9_792_559_013_036_891_059), d.paired);
    try testing.expectEqual(@as(u64, 9_450_828_150_092_790_147), d.canonical);
}
