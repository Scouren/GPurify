//! gf180mcu's rules on the foundry's own test structures, without the
//! foundry's checkout: for each check, one structure that breaks it and one
//! that just passes, cut from the unit layouts to the layers the rule reads
//! (tests/fixtures/gf180mcu_rules.tsv).
//!
//! The structures stand in rows on one layout, further apart than any rule
//! reaches, so one run answers for every rule. The run takes the first
//! structure of each check and verdict, less the LDMOS checks' passing ones,
//! which cost more than all the rest; `-Dslow-tests` takes the whole table.
//!
//! Contents:
//! - `pub fn writeSheet(a: Allocator, cases: *std.ArrayList(Case), bytes: *std.ArrayList(u8), marks: bool) !void`:
//!   the layout; `marks` adds the verdict boxes and labels with which
//!   tests/foundry/decks.zig gives it to the foundry's deck.
//! - `pub const Case = struct`

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const geom = @import("geom");
const ingest = @import("ingest");
const testgen = @import("testgen");
const gpurify = @import("gpurify");
const paths = @import("paths");
const gpa = testing.allocator;
const io = testing.io;

/// One structure: which of our rules answer for it, its verdict, where it
/// stands on the sheet.
pub const Case = struct {
    line: u32,
    check: []const u8,
    ours: []const u8,
    fails: bool,
    box: [4]i32,
};

const table = @embedFile("../fixtures/gf180mcu_rules.tsv");

/// Free space between two structures, nm: DPF.11 reaches 29.7 um, the
/// furthest of the rules the table holds.
const apart = 40_000;
/// A row of structures ends past this, nm.
const row_width = 2_000_000;

/// From a structure to its verdict box, nm.
const margin = 500;

const Poly = @typeInfo(@FieldType(testgen.gds.Structure, "polys")).pointer.child;

/// The table's structures as one GDSII layout; under `marks`, all, each inside
/// its verdict box (2/222 pass, 3/222 fail) with its check's name (11/222),
/// as the foundry's unit layouts mark theirs.
pub fn writeSheet(a: Allocator, cases: *std.ArrayList(Case), bytes: *std.ArrayList(u8), marks: bool) !void {
    var strings: geom.StrTable = .empty;
    var diag: ingest.deck.Diag = .{};
    const d = try ingest.deck.parseDeck(a, a, gpurify.pdks.gf180mcu, try .init(1000), &strings, &diag);
    var polys: std.ArrayList(Poly) = .empty;
    try readInto(a, &d.layers, &strings, cases, &polys, marks or paths.slow_tests);
    const Box = @typeInfo(@FieldType(testgen.gds.Structure, "rects")).pointer.child;
    const Text = @typeInfo(@FieldType(testgen.gds.Structure, "texts")).pointer.child;
    const boxes = try a.alloc(Box, cases.items.len);
    const texts = try a.alloc(Text, cases.items.len);
    for (cases.items, boxes, texts) |c, *b, *t| {
        const m = margin;
        b.* = .{ if (c.fails) 3 else 2, 222, .{ c.box[0] - m, c.box[1] - m, c.box[2] + m, c.box[3] + m } };
        t.* = .{ 11, 222, c.box[0] - m / 2, c.box[1] - m / 2, c.check };
    }
    try testgen.gds.writeLibrary(a, &.{.{ .name = "TOP", .rects = if (marks) boxes else &.{}, .polys = polys.items, .texts = if (marks) texts else &.{} }}, bytes);
}

// ---- private ----

/// Reads the table and places its structures, under `every` all, else those
/// the header says: the cases, the shapes.
fn readInto(a: Allocator, layers: *const ingest.deck.LayerTable, strings: *const geom.StrTable, cases: *std.ArrayList(Case), polys: *std.ArrayList(Poly), every: bool) !void {
    var seen: std.StringHashMapUnmanaged(void) = .empty;
    var lines = std.mem.splitScalar(u8, table, '\n');
    var x: i32 = 0;
    var y: i32 = 0;
    var row_height: i32 = 0;
    var line: u32 = 0;
    while (lines.next()) |text| {
        line += 1;
        if (text.len == 0 or text[0] == '#') continue;
        const shapes_at = std.mem.findScalarLast(u8, text, '\t').?;
        if ((try seen.getOrPut(a, text[0..shapes_at])).found_existing and !every) continue;
        if (!every and std.mem.startsWith(u8, text, "MD") and std.mem.endsWith(u8, text[0..shapes_at], "\tpass")) continue;
        var fields = std.mem.splitScalar(u8, text, '\t');
        const check = fields.next().?;
        const ours = fields.next().?;
        const verdict = fields.next().?;
        const fails = std.mem.eql(u8, verdict, "fail");
        try testing.expect(fails or std.mem.eql(u8, verdict, "pass"));
        if (x > row_width) {
            x = 0;
            y += row_height + apart;
            row_height = 0;
        }
        var width: i32 = 0;
        var height: i32 = 0;
        var shapes = std.mem.splitScalar(u8, fields.next().?, ' ');
        while (shapes.next()) |shape| {
            const colon = std.mem.findScalar(u8, shape, ':').?;
            const pair = layers.streamOf(layers.id(strings, shape[0..colon]) orelse return error.TestNoLayer);
            const points = try pointsOf(a, shape[colon + 1 ..]);
            for (points) |*p| {
                width = @max(width, p[0]);
                height = @max(height, p[1]);
                p.* = .{ p[0] + x, p[1] + y };
            }
            try polys.append(a, .{ pair[0], pair[1], points });
        }
        try cases.append(a, .{ .line = line, .check = check, .ours = ours, .fails = fails, .box = .{ x, y, x + width, y + height } });
        x += width + apart;
        row_height = @max(row_height, height);
    }
}

/// `x0,y0,x1,y1` is a rectangle; more numbers are a polygon's vertices.
fn pointsOf(a: Allocator, text: []const u8) ![][2]i32 {
    var numbers: std.ArrayList(i32) = .empty;
    var it = std.mem.splitScalar(u8, text, ',');
    while (it.next()) |n| try numbers.append(a, try std.fmt.parseInt(i32, n, 10));
    const v = numbers.items;
    try testing.expect(v.len >= 4 and v.len % 2 == 0);
    if (v.len == 4) return a.dupe([2]i32, &.{ .{ v[0], v[1] }, .{ v[2], v[1] }, .{ v[2], v[3] }, .{ v[0], v[3] } });
    const out = try a.alloc([2]i32, v.len / 2);
    for (out, 0..) |*p, i| p.* = .{ v[2 * i], v[2 * i + 1] };
    return out;
}

// ---- tests ----

test "each gf180mcu rule flags the foundry's failing structure and passes the passing one" {
    // Oracle: foundry example, the labels of gf180mcu_fd_pv's unit layouts
    // (pinned in tests/foundry/pdks.tsv) and, for the tables they do not
    // cover (CUP, GR, MSLOT, the dummy fill), structures drawn at the limit
    // and one 5 nm grid step inside it; the foundry's KLayout deck gives
    // the verdict written here, but for 11 structures the table names (Mn.2b,
    // DE.3), where the manual does and tests/xcheck/gf180mcu.tsv says why.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var cases: std.ArrayList(Case) = .empty;
    var bytes: std.ArrayList(u8) = .empty;
    try writeSheet(a, &cases, &bytes, false);
    try testing.expect(cases.items.len >= @as(usize, if (paths.slow_tests) 1785 else 650));
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "top.gds", .data = bytes.items });
    var rdiag: gpurify.RunDiagnostic = .{};
    const r = try gpurify.run(gpa, a, io, tmp.dir, .{ .layout = "top.gds", .deck = "gf180mcu" }, .{ .checks = .{ .drc = true } }, &gpurify.pdks.decks, &rdiag);

    // Per case, whether one of its rules has a finding inside its box.
    const found = try a.alloc(bool, cases.items.len);
    @memset(found, false);
    var wrong: u32 = 0;
    const v = &r.outputs.violations;
    for (v.rule.items, v.at.items) |rule, at| {
        const id = r.loaded.strings.resolve(rule);
        for (cases.items, found) |c, *f| {
            if (at.x < c.box[0] or at.x > c.box[2] or at.y < c.box[1] or at.y > c.box[3]) continue;
            if (names(c.ours, id)) f.* = true;
            // A case that names a spacing rule and not its `.corner` twin is
            // two figures apart: no point where they meet.
            const stem = std.mem.cutSuffix(u8, id, ".corner") orelse continue;
            if (names(c.ours, id) or !names(c.ours, stem)) continue;
            std.debug.print("gf180mcu_rules.tsv:{d}: {s} flags two figures apart\n", .{ c.line, id });
            wrong += 1;
        }
    }
    for (cases.items, found) |c, f| if (f != c.fails) {
        wrong += 1;
        std.debug.print("gf180mcu_rules.tsv:{d}: {s} ({s}) is {s}, found {s}\n", .{ c.line, c.check, c.ours, if (c.fails) "fail" else "pass", if (f) "fail" else "pass" });
    };
    for (r.outputs.runs.items) |rr| if (rr.outcome != .ran) {
        const id = r.loaded.strings.resolve(rr.rule);
        for (cases.items) |c| if (names(c.ours, id)) {
            wrong += 1;
            std.debug.print("{s} did not run\n", .{id});
            break;
        };
    };
    try testing.expectEqual(0, wrong);
}

fn names(list: []const u8, id: []const u8) bool {
    var it = std.mem.splitScalar(u8, list, ' ');
    while (it.next()) |one| if (std.mem.eql(u8, one, id)) return true;
    return false;
}
