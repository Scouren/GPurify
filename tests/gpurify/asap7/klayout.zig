//! The asap7 deck against OpenROAD-flow-scripts' KLayout asap7 deck
//! (tests/fixtures/asap7/asap7.lydrc), rule by rule, on the fixture cells,
//! held to the ledger tests/xcheck/asap7.tsv. Built only with
//! `-Dcomparison-tests=true`, inside `nix develop .#comparison`; it fails,
//! never skips, when `klayout` is not on `PATH`.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const paths = @import("paths");
const geom = @import("geom");
const gpurify = @import("gpurify");
const testgen = @import("testgen");
const gpa = testing.allocator;
const io = testing.io;

const cells = [_][]const u8{
    "INVx1_ASAP7_75t_R", "INVx1_ASAP7_75t_L",   "INVx1_ASAP7_75t_SL",  "INVx1_ASAP7_75t_SRAM",
    "INVx2_ASAP7_75t_R", "NAND2x1_ASAP7_75t_R", "AOI21x1_ASAP7_75t_R", "TIEHIx1_ASAP7_75t_R",
    "BUFx2_ASAP7_75t_R",
};

/// One tip-to-tip case of M4.S.3/M4.S.4 (or M6's): its name, the metal,
/// the rectangles on it, and the verdict the DRM's figure gives S.2 (tips
/// on one track) and S.3/S.4 (tips on adjacent tracks).
const TipCase = struct { name: []const u8, metal: []const u8, rects: []const [4]i64, s2: bool, s34: bool };

/// One M4-M7 .W.3 case: its name, the metal, the rectangles on it, and
/// the verdict each side must give (the DRM's is in the test's oracle).
const WidthCase = struct { name: []const u8, metal: []const u8, rects: []const [4]i64, ours: bool, theirs: bool };

/// One ledger row: rule ids on each side, space separated, and its status.
const Row = struct { ours: []const u8, theirs: []const u8, status: []const u8 };

/// One side's findings on one cell: every id it has, and the count each found.
const Found = std.StringHashMapUnmanaged(u32);

// ---- private ----

fn ledger(a: Allocator) ![]const Row {
    const path = try std.fmt.allocPrint(a, "{s}/tests/xcheck/asap7.tsv", .{paths.root});
    const text = try std.Io.Dir.cwd().readFileAlloc(io, path, a, .unlimited);
    var rows: std.ArrayList(Row) = .empty;
    var lines = std.mem.splitScalar(u8, text, '\n');
    var header = true;
    while (lines.next()) |line| {
        if (line.len == 0 or line[0] == '#') continue;
        if (header) {
            header = false;
            continue;
        }
        var f = std.mem.splitScalar(u8, line, '\t');
        try rows.append(a, .{ .ours = f.next().?, .theirs = f.next().?, .status = f.next().? });
    }
    return rows.items;
}

/// A KLayout category as an id: its description cut off at " : ", and a
/// name the deck wrote twice (`"X" "X : ..."`) once.
fn categoryId(raw: []const u8) []const u8 {
    var n = std.mem.trim(u8, raw, " '");
    if (std.mem.indexOf(u8, n, " : ")) |at| n = std.mem.trim(u8, n[0..at], " ");
    const half = n.len / 2;
    if (n.len % 2 == 0 and std.mem.eql(u8, n[0..half], n[half..])) n = n[0..half];
    return n;
}

/// KLayout's report on `cell` (`<gds_dir>/<cell>.gds`): every category
/// it lists, and the items each holds.
fn theirs(a: Allocator, gds_dir: []const u8, cell: []const u8) !Found {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const deck = try std.fmt.allocPrint(a, "{s}/tests/fixtures/asap7/asap7.lydrc", .{paths.root});
    const layout = try std.fmt.allocPrint(a, "in_gds={s}/{s}.gds", .{ gds_dir, cell });
    // KLayout resolves a relative report path against the layout's directory.
    const report = try std.fmt.allocPrint(a, "report_file={s}/.zig-cache/tmp/{s}/report.lyrdb", .{ paths.root, tmp.sub_path });
    const ran = try std.process.run(a, io, .{ .argv = &.{ "klayout", "-b", "-r", deck, "-rd", layout, "-rd", report }, .cwd = .{ .dir = tmp.dir } });
    if (ran.term != .exited or ran.term.exited != 0) {
        std.debug.print("klayout on {s}:\n{s}\n", .{ cell, ran.stderr });
        return error.TestKLayoutFailed;
    }
    const text = try tmp.dir.readFileAlloc(io, "report.lyrdb", a, .unlimited);
    var out: Found = .empty;
    const listed = text[0 .. std.mem.indexOf(u8, text, "<cells>") orelse text.len];
    var names = std.mem.splitSequence(u8, listed, "<name>");
    _ = names.next();
    while (names.next()) |chunk| {
        // The cell list and an unnamed category name nothing to compare.
        const id = categoryId(chunk[0..std.mem.indexOf(u8, chunk, "</name>").?]);
        if (id.len != 0) try out.put(a, id, 0);
    }
    const items = text[std.mem.indexOf(u8, text, "<items>") orelse text.len ..];
    var tags = std.mem.splitSequence(u8, items, "<category>");
    _ = tags.next();
    while (tags.next()) |chunk| {
        const id = categoryId(chunk[0..std.mem.indexOf(u8, chunk, "</category>").?]);
        const slot = out.getPtr(id) orelse return error.TestUnlistedCategory;
        slot.* += 1;
    }
    return out;
}

/// GPurify's DRC and ERC on `cell`: every rule it ran, and what each found.
fn ours(a: Allocator, dir: std.Io.Dir, cell: []const u8) !Found {
    var diag: gpurify.RunDiagnostic = .{};
    const layout = try std.fmt.allocPrint(a, "{s}.gds", .{cell});
    const r = try gpurify.run(gpa, a, io, dir, .{ .layout = layout, .deck = "asap7" }, .{ .checks = .{ .drc = true, .erc = true } }, &gpurify.pdks.decks, &diag);
    var out: Found = .empty;
    for (r.outputs.runs.items) |rr| {
        const slot = try out.getOrPutValue(a, r.loaded.strings.resolve(rr.rule), 0);
        slot.value_ptr.* += rr.violations;
    }
    return out;
}

/// Whether any of `ids` found something; every id must be in `found`.
fn flagged(found: *const Found, ids: []const u8, side: []const u8) !bool {
    if (std.mem.eql(u8, ids, "-")) return false;
    var any = false;
    var it = std.mem.tokenizeScalar(u8, ids, ' ');
    while (it.next()) |id| {
        const n = found.get(id) orelse {
            std.debug.print("ledger names {s} id {s}, which that side does not have\n", .{ side, id });
            return error.TestUnknownId;
        };
        any = any or n > 0;
    }
    return any;
}

fn ledgered(rows: []const Row, side: enum { ours, theirs }, id: []const u8) bool {
    for (rows) |row| {
        var it = std.mem.tokenizeScalar(u8, if (side == .ours) row.ours else row.theirs, ' ');
        while (it.next()) |x| if (std.mem.eql(u8, x, id)) return true;
    }
    return false;
}

/// The tip cases on a metal `w` wide on a `pitch` track grid: line A on
/// track 0 ends at x = 500; line B starts `dx` past it on the next track
/// (39 and 40 apart, with and without a third line on track 2 running
/// under both, which merges the lines KLayout grows 48 across the track),
/// shares a run with A, sits on A's own track, or two tracks off.
fn tipCasesInto(a: Allocator, metal: []const u8, w: i64, pitch: i64, out: *std.ArrayList(TipCase)) !void {
    const line_a = [4]i64{ 0, 0, 500, w };
    for ([_]i64{ 39, 40 }) |dx| for ([_]bool{ false, true }) |bridged| {
        const b = [4]i64{ 500 + dx, pitch, 1000 + dx, pitch + w };
        const rects: []const [4]i64 = if (bridged) try a.dupe([4]i64, &.{ line_a, b, .{ 0, 2 * pitch, 1000 + dx, 2 * pitch + w } }) else try a.dupe([4]i64, &.{ line_a, b });
        try out.append(a, .{ .name = try std.fmt.allocPrint(a, "{s}_tips_{d}{s}", .{ metal, dx, if (bridged) "_bridged" else "" }), .metal = metal, .rects = rects, .s2 = false, .s34 = dx < 40 });
    };
    try out.append(a, .{ .name = try std.fmt.allocPrint(a, "{s}_shared_run", .{metal}), .metal = metal, .rects = try a.dupe([4]i64, &.{ line_a, .{ 400, pitch, 900, pitch + w } }), .s2 = false, .s34 = false });
    try out.append(a, .{ .name = try std.fmt.allocPrint(a, "{s}_same_track", .{metal}), .metal = metal, .rects = try a.dupe([4]i64, &.{ line_a, .{ 539, 0, 1039, w } }), .s2 = true, .s34 = false });
    try out.append(a, .{ .name = try std.fmt.allocPrint(a, "{s}_two_tracks", .{metal}), .metal = metal, .rects = try a.dupe([4]i64, &.{ line_a, .{ 539, 2 * pitch, 1039, 2 * pitch + w } }), .s2 = false, .s34 = false });
}

/// The W.3 cases on `metal`, `w` its minimum width, its tracks horizontal
/// or (transposed) vertical: a minimum-width wire, wires two widths wide
/// 300 nm and 1000 nm long, one three widths wide, a 44 nm stub two widths
/// wide, and a square four widths wide.
fn widthCasesInto(a: Allocator, metal: []const u8, w: i64, vertical: bool, out: *std.ArrayList(WidthCase)) !void {
    const cases = [_]struct { []const u8, [4]i64, bool, bool }{
        .{ "min", .{ 0, 0, 1000, w }, false, false },
        .{ "even_short", .{ 0, 0, 300, 2 * w }, true, true },
        .{ "odd", .{ 0, 0, 300, 3 * w }, false, false },
        .{ "even_long", .{ 0, 0, 1000, 2 * w }, true, false },
        .{ "stub", .{ 0, 0, 44, 2 * w }, false, true },
        .{ "square", .{ 0, 0, 4 * w, 4 * w }, true, true },
    };
    for (cases) |c| {
        const r = c[1];
        const rect: [4]i64 = if (vertical) .{ r[1], r[0], r[3], r[2] } else r;
        try out.append(a, .{ .name = try std.fmt.allocPrint(a, "{s}_w3_{s}", .{ metal, c[0] }), .metal = metal, .rects = try a.dupe([4]i64, &.{rect}), .ours = c[2], .theirs = c[3] });
    }
}

/// Writes `rects` on the asap7 deck's layer `metal` as `<dir>/<name>.gds`.
fn writeCase(a: Allocator, dir: std.Io.Dir, name: []const u8, metal: []const u8, rects: []const [4]i64) !void {
    var strings: geom.StrTable = .empty;
    var diag: @import("ingest").deck.Diag = .{};
    const d = try @import("ingest").deck.parseDeck(a, a, gpurify.pdks.asap7, try .init(1000), &strings, &diag);
    var lb: testgen.shapes.LayoutBuilder = .init(@intCast(d.layers.len()));
    const layer = @backingInt(d.layers.id(&strings, metal).?);
    for (rects) |r| _ = try lb.rect(a, layer, r[0], r[1], r[2], r[3]);
    var store: geom.GeometryStore = .empty;
    var ids: testgen.shapes.Ids = .{};
    try lb.finish(a, &store, &ids);
    var bytes: std.ArrayList(u8) = .empty;
    try testgen.gds.writeStore(a, &store, &d.layers, name, &bytes);
    try dir.writeFile(io, .{ .sub_path = try std.fmt.allocPrint(a, "{s}.gds", .{name}), .data = bytes.items });
}

// ---- tests ----

test "asap7 against KLayout's asap7 deck: every ledger row holds on every fixture cell" {
    // Oracle: differential against KLayout running OpenROAD-flow-scripts'
    // asap7.lydrc on the same cells. A row marked `agrees` gives the same
    // verdict (flagged or clean) on every cell; `differs` another verdict
    // on at least one, which its note explains; every id either side has,
    // and every one that fires, is in the ledger.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const rows = try ledger(a);
    const path = try std.fmt.allocPrint(a, "{s}/tests/fixtures/asap7", .{paths.root});
    var dir = try std.Io.Dir.cwd().openDir(io, path, .{});
    defer dir.close(io);
    const differed = try a.alloc(bool, rows.len);
    @memset(differed, false);
    var broken: usize = 0;
    for (cells) |cell| {
        const o = try ours(a, dir, cell);
        const t = try theirs(a, path, cell);
        var oi = o.iterator();
        while (oi.next()) |e| if (!ledgered(rows, .ours, e.key_ptr.*)) {
            std.debug.print("{s}: our rule {s} has no ledger row\n", .{ cell, e.key_ptr.* });
            broken += 1;
        };
        var ti = t.iterator();
        while (ti.next()) |e| if (!ledgered(rows, .theirs, e.key_ptr.*)) {
            std.debug.print("{s}: KLayout's {s} has no ledger row\n", .{ cell, e.key_ptr.* });
            broken += 1;
        };
        for (rows, differed) |row, *d| {
            const ours_flag = try flagged(&o, row.ours, "our");
            const theirs_flag = try flagged(&t, row.theirs, "KLayout's");
            if (ours_flag != theirs_flag) d.* = true;
            if (std.mem.eql(u8, row.status, "agrees") and ours_flag != theirs_flag) {
                std.debug.print("{s}: {s} / {s} marked agrees: ours {}, KLayout {}\n", .{ cell, row.ours, row.theirs, ours_flag, theirs_flag });
                broken += 1;
            }
        }
    }
    for (rows, differed) |row, d| if (std.mem.eql(u8, row.status, "differs") and !d) {
        std.debug.print("{s} / {s} marked differs, but agreed on every cell\n", .{ row.ours, row.theirs });
        broken += 1;
    };
    try testing.expectEqual(@as(usize, 0), broken);
}

test "asap7 M4/M6 tip to tip: GPurify's S.3 row flags what KLayout's S.3 and S.4 statements flag" {
    // Oracle: KLayout running OpenROAD-flow-scripts' asap7.lydrc, whose
    // M4.S.3 (`sized(0, 48).space(40, projection)`) and M4.S.4 (`notch`)
    // statements, and M6's, split one tip pair by whether the grown lines
    // merge; pdks/asap7.deck states both as one `corner_space` row. Per
    // case the verdicts must be equal, and equal to the DRM's: tips 39
    // apart on adjacent tracks flag S.3/S.4, 40 apart do not, nor do
    // lines sharing a run or two tracks apart; a pair on one track is S.2.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var cases: std.ArrayList(TipCase) = .empty;
    try tipCasesInto(a, "M4", 24, 48, &cases);
    try tipCasesInto(a, "M6", 32, 64, &cases);
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir_path = try std.fmt.allocPrint(a, "{s}/.zig-cache/tmp/{s}", .{ paths.root, tmp.sub_path });
    var broken: usize = 0;
    for (cases.items) |case| {
        try writeCase(a, tmp.dir, case.name, case.metal, case.rects);
        const o = try ours(a, tmp.dir, case.name);
        const t = try theirs(a, dir_path, case.name);
        const ids_s2 = try std.fmt.allocPrint(a, "{s}.S.2", .{case.metal});
        const ids_s3 = try std.fmt.allocPrint(a, "{s}.S.3", .{case.metal});
        const ids_s34 = try std.fmt.allocPrint(a, "{s}.S.3 {s}.S.4", .{ case.metal, case.metal });
        const got = [4]bool{ try flagged(&o, ids_s2, "our"), try flagged(&t, ids_s2, "KLayout's"), try flagged(&o, ids_s3, "our"), try flagged(&t, ids_s34, "KLayout's") };
        const want = [4]bool{ case.s2, case.s2, case.s34, case.s34 };
        if (!std.mem.eql(bool, &got, &want)) {
            std.debug.print("{s}: S.2 ours {} KLayout {}, S.3/S.4 ours {} KLayout {}; the DRM: S.2 {}, S.3/S.4 {}\n", .{ case.name, got[0], got[1], got[2], got[3], case.s2, case.s34 });
            broken += 1;
        }
    }
    try testing.expectEqual(@as(usize, 0), broken);
}

test "asap7 M4-M7 W.3: GPurify's width table flags what KLayout's W.3 statement flags, but for two shapes" {
    // Oracle: KLayout running OpenROAD-flow-scripts' asap7.lydrc, whose
    // M4.W.3 (`width(481.nm, projection).edges.with_angle(90)
    // .with_length(48.nm)` and so on to 480) flags a wire's ends when they
    // are 48 to 480 long in steps of 48 and closer than 481 (M6: 64 to
    // 640, closer than 641; M5 and M7 turned). The DRM ("vertical width
    // may not be an even integer multiple of its minimum width") flags a
    // wire two or four widths wide whatever its length: both sides flag
    // the short wire and the square and pass the minimum and three-width
    // wires; KLayout passes the 1000 nm wire, whose ends are too far apart
    // to pair; GPurify passes the 44 nm stub, shorter along the track than
    // across it and so no wire along the track (tests/xcheck/asap7.tsv).
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var cases: std.ArrayList(WidthCase) = .empty;
    try widthCasesInto(a, "M4", 24, false, &cases);
    try widthCasesInto(a, "M5", 24, true, &cases);
    try widthCasesInto(a, "M6", 32, false, &cases);
    try widthCasesInto(a, "M7", 32, true, &cases);
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir_path = try std.fmt.allocPrint(a, "{s}/.zig-cache/tmp/{s}", .{ paths.root, tmp.sub_path });
    var broken: usize = 0;
    for (cases.items) |case| {
        try writeCase(a, tmp.dir, case.name, case.metal, case.rects);
        const o = try ours(a, tmp.dir, case.name);
        const t = try theirs(a, dir_path, case.name);
        const id = try std.fmt.allocPrint(a, "{s}.W.3", .{case.metal});
        const got = [2]bool{ try flagged(&o, id, "our"), try flagged(&t, id, "KLayout's") };
        if (got[0] != case.ours or got[1] != case.theirs) {
            std.debug.print("{s}: ours {} (want {}), KLayout {} (want {})\n", .{ case.name, got[0], case.ours, got[1], case.theirs });
            broken += 1;
        }
    }
    try testing.expectEqual(@as(usize, 0), broken);
}
