//! What the early-subset tests share (root.zig, classes.zig):
//! seeded rectangles over a deck's drawn layers, a GDS of them, a DRC run
//! of a layout file, and one rule's report bytes.
//!
//! Contents:
//! - `pub const Rect`, `pub fn randomRects(a: Allocator, deck: []const u8, seed: u64, per_layer: u32, x0: i32) ![]const Rect`,
//!   `pub const Field = struct { span, side }`, `pub fn randomRectsIn(a: Allocator, deck: []const u8, seed: u64, per_layer: u32, x0: i32, field: Field) ![]const Rect`
//! - `pub const Poly`, `pub fn gdsOf(a: Allocator, rects: []const Rect) ![]const u8`, `pub fn gdsWith(a: Allocator, rects: []const Rect, polys: []const Poly) ![]const u8`
//! - `pub fn runDrc(run_arena: Allocator, dir: std.Io.Dir, layout: []const u8, deck: []const u8, options: gpurify.RunOptions) !gpurify.Run`
//! - `pub fn ruleBytes(a: Allocator, r: *const gpurify.Run, rule: geom.StrId) ![]const u8`
//! - `pub fn names(a: Allocator, r: *const gpurify.Run, asked: bool) ![]const []const u8`

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const geom = @import("geom");
const check = @import("check");
const ingest = @import("ingest");
const gpurify = @import("gpurify");
const testgen = @import("testgen");
const gpa = testing.allocator;
const io = testing.io;

/// One rectangle: GDS layer, datatype, and its box in nm.
pub const Rect = std.meta.Elem(@FieldType(testgen.gds.Structure, "rects"));

/// One polygon: GDS layer, datatype, and its vertices in nm.
pub const Poly = std.meta.Elem(@FieldType(testgen.gds.Structure, "polys"));

/// Where `randomRectsIn` draws, nm: lower-left corners in a `span` square,
/// sides from 20 to `side`.
pub const Field = struct { span: i32 = 12_000, side: i32 = 2_000 };

/// `per_layer` seeded rectangles on every drawn layer of `deck` (a
/// shipped deck's name or a deck's text), 20 nm to 2 um a side, their
/// lower-left corners in the 12 um square whose left side is at `x0`.
pub fn randomRects(a: Allocator, deck: []const u8, seed: u64, per_layer: u32, x0: i32) ![]const Rect {
    return randomRectsIn(a, deck, seed, per_layer, x0, .{});
}

/// `randomRects` in `field`.
pub fn randomRectsIn(a: Allocator, deck: []const u8, seed: u64, per_layer: u32, x0: i32, field: Field) ![]const Rect {
    const text = for (gpurify.pdks.all) |d| (if (std.mem.eql(u8, d.name, deck)) break d.text) else deck;
    var strings: geom.StrTable = .empty;
    var diag: ingest.deck.Diag = .{};
    const d = try ingest.deck.parseDeck(a, a, text, try .init(1000), &strings, &diag);
    var prng: std.Random.DefaultPrng = .init(seed);
    const random = prng.random();
    var rects: std.ArrayList(Rect) = .empty;
    for (0..d.layers.len()) |l| {
        const layer: geom.LayerId = @fromBackingInt(@as(u16, @intCast(l)));
        if (d.layers.isDerived(layer)) continue;
        const stream = d.layers.streamOf(layer);
        for (0..per_layer) |_| {
            const x = x0 + random.intRangeLessThan(i32, 0, field.span);
            const y = random.intRangeLessThan(i32, 0, field.span);
            const w = random.intRangeLessThan(i32, 20, field.side);
            const h = random.intRangeLessThan(i32, 20, field.side);
            try rects.append(a, .{ stream[0], stream[1], .{ x, y, x + w, y + h } });
        }
    }
    return rects.items;
}

/// A one-cell GDS (`TOP`, 1 nm units) of `rects`.
pub fn gdsOf(a: Allocator, rects: []const Rect) ![]const u8 {
    return gdsWith(a, rects, &.{});
}

/// A one-cell GDS (`TOP`, 1 nm units) of `rects`, then `polys`.
pub fn gdsWith(a: Allocator, rects: []const Rect, polys: []const Poly) ![]const u8 {
    var bytes: std.ArrayList(u8) = .empty;
    try testgen.gds.writeLibrary(a, &.{.{ .name = "TOP", .rects = rects, .polys = polys }}, &bytes);
    return bytes.items;
}

/// A DRC run of `layout` in `dir` against `deck` (a shipped deck's name or
/// a path in `dir`) under `options`, its checks DRC alone. Lives in
/// `run_arena`.
pub fn runDrc(run_arena: Allocator, dir: std.Io.Dir, layout: []const u8, deck: []const u8, options: gpurify.RunOptions) !gpurify.Run {
    var o = options;
    o.checks = .{ .drc = true };
    var diag: gpurify.RunDiagnostic = .{};
    return gpurify.run(gpa, run_arena, io, dir, .{ .layout = layout, .deck = deck }, o, &gpurify.pdks.decks, &diag);
}

/// Rule `rule`'s run record and findings as the text report prints them:
/// what an early report must hold byte for byte for a rule it ran.
pub fn ruleBytes(a: Allocator, r: *const gpurify.Run, rule: geom.StrId) ![]const u8 {
    const text = gpurify.@"export".text;
    var out: std.Io.Writer.Allocating = .init(a);
    var runs: std.ArrayList(check.report.RuleRun) = .empty;
    for (r.outputs.runs.items) |run| if (run.rule == rule) try runs.append(a, run);
    try text.writeRuns(&out.writer, &r.loaded.strings, runs.items, r.outputs.refusals.items, r.outputs.spared.items);
    var mine: check.report.Violations = .{};
    var none: check.report.Violations = .{};
    for (r.outputs.violations.rule.items, 0..) |id, row| if (id == rule) try mine.pushRow(a, &r.outputs.violations, @intCast(row));
    for (r.outputs.waived.rule.items, 0..) |id, row| if (id == rule) try none.pushRow(a, &r.outputs.waived, @intCast(row));
    try text.writeViolations(&out.writer, &r.loaded.strings, &r.loaded.deck.deck.layers, r.loaded.grid, &mine, &none);
    return out.written();
}

/// The names of `r`'s rule records the run was asked to check (`gpurify.asked`)
/// or not, sorted.
pub fn names(a: Allocator, r: *const gpurify.Run, asked: bool) ![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    for (r.outputs.runs.items) |run| if (gpurify.asked(run.outcome) == asked) try out.append(a, r.loaded.strings.resolve(run.rule));
    std.mem.sort([]const u8, out.items, {}, lessName);
    return out.items;
}

// ---- private ----

fn lessName(_: void, x: []const u8, y: []const u8) bool {
    return std.mem.order(u8, x, y) == .lt;
}
