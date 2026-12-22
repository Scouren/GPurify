//! The KLayout DRC script reader's equivalence ledgers (report F09): each
//! public script of `tests/xcheck/klayout_decks.tsv` that translates to
//! rules, translated by GPurify and run by GPurify, against the script
//! itself run by KLayout on the same layouts, rule by rule through
//! `tests/xcheck/klayout_<deck>.tsv`, in the foundry-ledger row format and
//! statuses (tests/foundry/ledger.zig).
//!
//! The layouts: the PDK's own test or library layouts, and a seeded random
//! layout of rectangles on every drawn layer of the translation. Markers
//! are compared by place, normalised so the two tools' different marker
//! shapes compare: KLayout's marker boxes for a row's categories are
//! clustered where they touch, GPurify's violation points for the row's
//! rule ids are taken as they are; a point no KLayout box holds (each box
//! grown by `slack` database units) is one of ours too many, and a
//! cluster holding no point is one of theirs. Magic draws a distance
//! error where the missing distance lies: a line 100 wide under a 140
//! rule is a box from 100 to 140, past the shape, so a point (the middle
//! of the measured span, or the edge an edge rule measures from) also
//! matches a Magic box within that part of its own measured distance
//! (`Mark.reach`). Per `agrees` or `differs`
//! row and layout, a row with either is a difference, `<layout> <ids>
//! ours <n> theirs <m>`. An `agrees` row has none; a `differs` row has
//! some, each line `tests/xcheck/klayout_<deck>.differences.tsv` records,
//! its cause in the row's note. A row not compared on a layout because
//! GPurify refused one of its rules there is a line of
//! `tests/xcheck/klayout_<deck>.refused.tsv`. Every translated rule has one
//! row, and so has every category the tool reports, its spaces written `_`.
//! Magic reports only what fires: a rule it never fired has a row too. A
//! rule that leaves out a place of Magic's must be one the translation
//! says can (E3824), but for a forbidden shape, which Magic marks in
//! pieces and GPurify once.
//! Built only with `-Dcomparison-tests=true`; a missing `klayout` fails,
//! never skips.
//!
//! Contents: tests only.

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const testing = std.testing;
const geom = @import("geom");
const ingest = @import("ingest");
const gpurify = @import("gpurify");
const testgen = @import("testgen");
const gds = testgen.gds;
const ledger_ = @import("../foundry/ledger.zig");
const Ledger = ledger_.Ledger;
const Problems = ledger_.Problems;
const klayout = @import("../foundry/klayout.zig");
const magic = @import("../foundry/drc_magic.zig");
const Rect = klayout.Rect;
const pins = @import("../foundry/pins.zig");
const record = @import("../foundry/record.zig");
const sources = @import("../ingest/foreign/klayout/sources.zig");
const io = testing.io;

/// How far, in database units, a GPurify point may lie outside a KLayout
/// marker box and still be in it: an edge's point lies on the box's side.
const slack = 2;

/// The random layout: this many rectangles per drawn layer in a square
/// field this many 5 nm steps wide, each side 2 to 240 steps.
const random_rects = 24;
const field_steps = 2400;
const random_seed = 0x6b6c6179;

/// The most text-only stream pairs one layout may add to a deck's ignores.
const max_text_pairs = 64;

/// One layout both tools check, with the `-rd` switches that name the
/// report for the scripts that read their own.
const Case = struct { name: []const u8, gds: []const u8 };

/// One flagged point, and how far from it a box may lie and still be the
/// same finding: for Magic the measured distance, halved where the point is
/// the middle of the span; else 0.
const Mark = struct { at: [2]i64, reach: i64 = 0 };

/// One rule on one layout: whether it ran, and every point it flagged.
const Got = struct { ran: bool, at: std.ArrayList(Mark) = .empty };

/// Per ledger row: layouts compared, and each difference's key.
const Tally = struct { compared: u32 = 0, flagged: u32 = 0, differences: std.ArrayList([]const u8) = .empty };

/// What the test does for one script: the row of klayout_decks.tsv, the
/// tool that runs the file itself, and for KLayout the switch through
/// which the script reads its report path.
const Plan = struct { deck: []const u8, tool: Tool = .klayout, report_switch: ?[]const u8 = null, extra: []const [2][]const u8 = &.{} };

/// The tool that runs the source file: KLayout a DRC script, Magic a
/// technology file.
const Tool = enum { klayout, magic };

/// The sky130 standard cells Magic checks.
const sky130_cells = [_][]const u8{ "inv_1", "nand2_1", "dfxtp_1", "mux2_1", "fa_1", "sdlclkp_1" };

/// One layout's measurement: KLayout's markers per category, GPurify's
/// points per rule.
const Measured = struct { name: []const u8, markers: klayout.Foundry, us: std.StringArrayHashMapUnmanaged(Got) };

// ---- private ----

/// The layouts of `plan`: its library or test layouts and the random one.
fn cases(a: Allocator, deck: []const u8, text: []const u8, dbu: u32, dir: []const u8) ![]const Case {
    var out: std.ArrayList(Case) = .empty;
    if (std.mem.eql(u8, deck, "sky130_mr")) {
        try out.append(a, .{ .name = "test_violators", .gds = try std.fmt.allocPrint(a, "{s}/sky130/klayout/test_violators.gds", .{try sources.checkout(a, "open_pdks")}) });
    } else if (std.mem.eql(u8, deck, "freepdk45")) {
        const lib = try std.fmt.allocPrint(a, "{s}/technology/freepdk45/gds_lib", .{try sources.checkout(a, "openram")});
        const names = [_][]const u8{ "cell_1rw", "cell_2rw", "dff", "dummy_cell_1rw", "dummy_cell_2rw", "replica_cell_1rw", "replica_cell_2rw", "sense_amp", "tri_gate", "write_driver" };
        for (names) |n| try out.append(a, .{ .name = n, .gds = try std.fmt.allocPrint(a, "{s}/{s}.gds", .{ lib, n }) });
    } else if (std.mem.eql(u8, deck, "sky130_magic")) {
        const lib = try std.fmt.allocPrint(a, "{s}/cells", .{try sources.checkout(a, "sky130_fd_sc_hd")});
        for (sky130_cells) |n| {
            const kind = n[0..std.mem.lastIndexOfScalar(u8, n, '_').?];
            try out.append(a, .{ .name = try std.fmt.allocPrint(a, "sky130_fd_sc_hd__{s}", .{n}), .gds = try std.fmt.allocPrint(a, "{s}/{s}/sky130_fd_sc_hd__{s}.gds", .{ lib, kind, n }) });
        }
    } else if (std.mem.eql(u8, deck, "asap7")) {
        const names = [_][]const u8{ "AOI21x1_ASAP7_75t_R", "BUFx2_ASAP7_75t_R", "INVx1_ASAP7_75t_R", "INVx2_ASAP7_75t_R", "NAND2x1_ASAP7_75t_R", "TIEHIx1_ASAP7_75t_R" };
        for (names) |n| try out.append(a, .{ .name = n, .gds = try std.fmt.allocPrint(a, "{s}/tests/fixtures/asap7/{s}.gds", .{ @import("paths").root, n }) });
    } else unreachable;
    try out.append(a, .{ .name = "random", .gds = try random(a, text, dbu, dir) });
    return out.items;
}

/// Writes `<dir>/random.gds`: `random_rects` seeded rectangles on every
/// `gds(l, d)` pair the translated deck `text` declares, on its grid.
fn random(a: Allocator, text: []const u8, dbu: u32, dir: []const u8) ![]const u8 {
    var rng = testgen.Rng.init(random_seed);
    const step: i32 = @intCast(dbu / 200);
    var rects: std.ArrayList(std.meta.Child(@FieldType(gds.Structure, "rects"))) = .empty;
    var lines = std.mem.tokenizeScalar(u8, text, '\n');
    while (lines.next()) |line| {
        const at = std.mem.indexOf(u8, line, "= gds(") orelse continue;
        var f = std.mem.tokenizeAny(u8, line[at + "= gds(".len ..], ", )");
        const l = try std.fmt.parseInt(u16, f.next().?, 10);
        const d = try std.fmt.parseInt(u16, f.next().?, 10);
        for (0..random_rects) |_| {
            const x: i32 = @intCast(rng.range(0, field_steps));
            const y: i32 = @intCast(rng.range(0, field_steps));
            const w: i32 = @intCast(rng.range(2, 240));
            const h: i32 = @intCast(rng.range(2, 240));
            try rects.append(a, .{ l, d, .{ x * step, y * step, (x + w) * step, (y + h) * step } });
        }
    }
    var lib: std.ArrayList(u8) = .empty;
    try gds.writeLibrary(a, &.{.{ .name = "TOP", .rects = rects.items }}, &lib);
    gds.setGrid(lib.items, dbu);
    const path = try std.fmt.allocPrint(a, "{s}/random.gds", .{dir});
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = lib.items });
    return path;
}

/// GPurify's run of `deck` on `gds_path`, every stream pair of `pairs` the
/// deck does not declare ignored: per rule id, its outcome and points.
fn ours(gpa: Allocator, a: Allocator, tool: Tool, deck: []const u8, dbu: u32, gds_path: []const u8, pairs: []const [2]u16, dir: []const u8) !std.StringArrayHashMapUnmanaged(Got) {
    var strings: geom.StrTable = .empty;
    var diag: ingest.deck.Diag = .{};
    const parsed = try ingest.deck.parseDeck(a, a, deck, try .init(dbu), &strings, &diag);
    var text: std.ArrayList(u8) = .empty;
    try text.appendSlice(a, deck);
    for (pairs) |p| if (parsed.layers.ofStream(p[0], p[1]) == null and !parsed.layers.isIgnored(p[0], p[1])) {
        try text.print(a, "ignore gds({d}, {d})\n", .{ p[0], p[1] });
    };
    var cwd = try std.Io.Dir.cwd().openDir(io, dir, .{});
    defer cwd.close(io);
    // A pair holding only texts is not in `pairs`: ignore each the load names.
    const r = for (0..max_text_pairs) |_| {
        try cwd.writeFile(io, .{ .sub_path = "ours.deck", .data = text.items });
        var run_diag: gpurify.RunDiagnostic = .{};
        break gpurify.run(gpa, a, io, cwd, .{ .layout = gds_path, .deck = "ours.deck" }, .{ .checks = .{ .drc = true } }, &.{}, &run_diag) catch |err| {
            if (err == error.UnknownLayer) {
                try text.print(a, "ignore gds({d}, {d})\n", .{ run_diag.load.gds.stream[0], run_diag.load.gds.stream[1] });
                continue;
            }
            for (run_diag.load.deck.deck.diagnostics) |m| std.debug.print("{s}: deck line {d}: {s}\n", .{ gds_path, m.line, m.message });
            return err;
        };
    } else return error.TestTooManyTextPairs;
    var found: std.StringArrayHashMapUnmanaged(Got) = .empty;
    for (r.outputs.runs.items) |run| try found.put(a, try a.dupe(u8, r.loaded.strings.resolve(run.rule)), .{ .ran = run.outcome == .ran });
    const v = &r.outputs.violations;
    for (v.rule.items, v.at.items, v.kind.items, v.measured.items) |rule, at, kind, measured| {
        const id = r.loaded.strings.resolve(rule);
        const part: i32 = if (fromEdge(deck, id)) 1 else 2;
        const reach: i64 = if (tool == .magic and kind == .length) @intCast(@divFloor(measured + part - 1, part)) else 0;
        try found.getPtr(id).?.at.append(a, .{ .at = .{ at.x, at.y }, .reach = reach });
    }
    return found;
}

/// Whether rule `id` of `deck` measures an enclosure from edges alone: its
/// points lie on the edge, not in the middle of the span.
fn fromEdge(deck: []const u8, id: []const u8) bool {
    var lines = std.mem.tokenizeScalar(u8, deck, '\n');
    while (lines.next()) |line| {
        if (!std.mem.startsWith(u8, line, "rule ")) continue;
        const rest = line["rule ".len..];
        if (!std.mem.startsWith(u8, rest, id) or !std.mem.startsWith(u8, rest[id.len..], " ")) continue;
        return std.mem.startsWith(u8, rest[id.len..], " enclosure(") and std.mem.indexOf(u8, rest, ".edges().inside_part(") != null;
    }
    return false;
}

/// Whether the translation's notes say one of `ids` reports fewer places.
fn toldShort(notes: []const ingest.foreign.Note, ids: []const []const u8) bool {
    for (notes) |n| if (n.code == .E3824) for (ids) |id| {
        if (std.mem.startsWith(u8, n.what, "rule ") and std.mem.startsWith(u8, n.what["rule ".len..], id) and std.mem.startsWith(u8, n.what["rule ".len + id.len ..], " reports fewer")) return true;
    };
    return false;
}

/// `r` grown by `slack` and `reach` on every side.
fn grown(r: Rect, reach: i64) Rect {
    const by = slack + reach;
    return .{ r[0] - by, r[1] - by, r[2] + by, r[3] + by };
}

/// How many of `points` no box of `boxes` holds, and how many clusters of
/// touching boxes hold none of `points`.
fn unmatched(a: Allocator, points: []const Mark, boxes: []const Rect) !struct { ours: u32, theirs: u32 } {
    var extra: u32 = 0;
    const hit = try a.alloc(bool, boxes.len);
    @memset(hit, false);
    for (points) |p| {
        var inside = false;
        for (boxes, hit) |b, *h| if (klayout.holds(grown(b, p.reach), p.at)) {
            inside = true;
            h.* = true;
        };
        extra += @intFromBool(!inside);
    }
    // Clusters: union-find over touching boxes.
    const parent = try a.alloc(u32, boxes.len);
    for (parent, 0..) |*p, i| p.* = @intCast(i);
    for (boxes, 0..) |b, i| for (boxes[i + 1 ..], i + 1..) |c, j| if (klayout.touches(b, c)) {
        const ri = root(parent, @intCast(i));
        const rj = root(parent, @intCast(j));
        parent[ri] = rj;
    };
    const any = try a.alloc(bool, boxes.len);
    @memset(any, false);
    for (hit, 0..) |h, i| if (h) {
        any[root(parent, @intCast(i))] = true;
    };
    var missed: u32 = 0;
    for (parent, 0..) |_, i| if (root(parent, @intCast(i)) == i and !any[i]) {
        missed += 1;
    };
    return .{ .ours = extra, .theirs = missed };
}

fn root(parent: []u32, i: u32) u32 {
    var k = i;
    var steps: usize = 0;
    while (parent[k] != k) : (steps += 1) {
        assert(steps <= parent.len);
        parent[k] = parent[parent[k]];
        k = parent[k];
    }
    return k;
}

/// Each rule of `deck` in no row or in several, each row id the deck
/// lacks, each KLayout category in no row or in several, and each row
/// category KLayout never reported.
fn gapsInto(a: Allocator, path: []const u8, deck: []const u8, ledger: *const Ledger, categories: []const []const u8, problems: *Problems) !void {
    var rules: std.StringArrayHashMapUnmanaged(u32) = .empty;
    var lines = std.mem.tokenizeScalar(u8, deck, '\n');
    while (lines.next()) |line| if (std.mem.startsWith(u8, line, "rule ")) {
        var f = std.mem.tokenizeScalar(u8, line, ' ');
        _ = f.next();
        try rules.put(a, f.next().?, 0);
    };
    var checks: std.StringArrayHashMapUnmanaged(u32) = .empty;
    for (categories) |c| try checks.put(a, c, 0);
    for (ledger.items(.ours), ledger.items(.checks), ledger.items(.line)) |ids, cs, n| {
        for (ids) |id| if (rules.getPtr(id)) |k| {
            k.* += 1;
        } else try problems.append(a, try std.fmt.allocPrint(a, "{s}:{d}: the translation has no rule {s}", .{ path, n, id }));
        for (cs) |c| if (checks.getPtr(c)) |k| {
            k.* += 1;
        } else try problems.append(a, try std.fmt.allocPrint(a, "{s}:{d}: the tool reported no category {s}", .{ path, n, c }));
    }
    for (rules.keys(), rules.values()) |id, k| if (k != 1) try problems.append(a, try std.fmt.allocPrint(a, "{s}: rule {s} is in {d} rows, not 1", .{ path, id, k }));
    for (checks.keys(), checks.values()) |c, k| if (k != 1) try problems.append(a, try std.fmt.allocPrint(a, "{s}: the tool's category {s} is in {d} rows, not 1", .{ path, c, k }));
}

/// An output category as the reader writes it as a rule id
/// (src/ingest/foreign/klayout/layer.zig `category`).
fn idOf(a: Allocator, category: []const u8) ![]const u8 {
    const out = try a.dupe(u8, if (category.len == 0) "_" else category);
    for (out) |*ch| if (!(std.ascii.isAlphanumeric(ch.*) or ch.* == '_' or ch.* == '.')) {
        ch.* = '_';
    };
    if (out[0] == '.') return std.fmt.allocPrint(a, "r_{s}", .{out});
    return out;
}

/// The markers with each category one word, as a ledger column holds it:
/// each space `_`, no text at all `_`.
fn worded(a: Allocator, found: *const klayout.Foundry) !klayout.Foundry {
    var out: klayout.Foundry = .{};
    for (found.markers.keys(), found.markers.values()) |name, boxes| {
        const word = try a.dupe(u8, if (name.len == 0) "_" else name);
        std.mem.replaceScalar(u8, word, ' ', '_');
        const g = try out.markers.getOrPut(a, word);
        if (!g.found_existing) g.value_ptr.* = .empty;
        try g.value_ptr.appendSlice(a, boxes.items);
    }
    return out;
}

/// Adds the rules of `deck` no category names: Magic lists a rule only
/// where it fires, so a rule absent from its list found nothing there. A
/// rule's first id is its name; the readers' suffixes follow it.
fn silent(a: Allocator, deck: []const u8, categories: *std.StringArrayHashMapUnmanaged(void)) !void {
    var lines = std.mem.tokenizeScalar(u8, deck, '\n');
    while (lines.next()) |line| if (std.mem.startsWith(u8, line, "rule ")) {
        var f = std.mem.tokenizeScalar(u8, line, ' ');
        _ = f.next();
        const id = f.next().?;
        for (categories.keys()) |c| {
            if (owns(try idOf(a, c), id)) break;
        } else try categories.put(a, id, {});
    };
}

/// The rows measurement proposes: per KLayout category, the rule ids the
/// translation wrote for it (the id, its `.notch` twin, `._2`... for a
/// category written twice), `ours_missing` when none.
fn proposed(a: Allocator, deck: []const u8, tool: Tool, categories: []const []const u8) !Ledger {
    // One row per rule id the categories name; categories sharing it share the row.
    var bases: std.StringArrayHashMapUnmanaged(std.ArrayList([]const u8)) = .empty;
    for (categories) |c| {
        // Magic's categories are already rule names (foundry/drc_magic.zig).
        assert(tool == .klayout or std.mem.indexOfScalar(u8, c, ' ') == null);
        const base = try idOf(a, c);
        const g = try bases.getOrPut(a, try std.ascii.allocLowerString(a, base));
        if (!g.found_existing) g.value_ptr.* = .empty;
        try g.value_ptr.append(a, c);
    }
    const ids = try a.alloc(std.ArrayList([]const u8), bases.count());
    @memset(ids, .empty);
    var lines = std.mem.tokenizeScalar(u8, deck, '\n');
    while (lines.next()) |line| if (std.mem.startsWith(u8, line, "rule ")) {
        var f = std.mem.tokenizeScalar(u8, line, ' ');
        _ = f.next();
        const id = f.next().?;
        // The longest id that owns it: `m1.2` before `m1`.
        var best: ?usize = null;
        for (bases.keys(), 0..) |base, k| if (owns(base, id) and (best == null or base.len > bases.keys()[best.?].len)) {
            best = k;
        };
        if (best) |k| try ids[k].append(a, id);
    };
    var rows: Ledger = .empty;
    for (bases.values(), ids, 0..) |cs, mine, n| {
        try rows.append(a, .{ .ours = mine.items, .foundry = cs.items, .checks = cs.items, .status = if (mine.items.len == 0) .ours_missing else .agrees, .line = @intCast(n + 1) });
    }
    return rows;
}

/// Whether the translation wrote rule `id` for the category whose id is
/// `base`: `base` itself, or `base` and the suffixes the readers add (a
/// notch twin `.notch`, a second output `.2`, a second category `._2`).
fn owns(base: []const u8, id: []const u8) bool {
    if (id.len < base.len or !std.ascii.eqlIgnoreCase(id[0..base.len], base)) return false;
    var rest = id[base.len..];
    var steps: u32 = 0;
    while (rest.len > 0) : (steps += 1) {
        assert(steps <= id.len);
        if (std.mem.startsWith(u8, rest, ".notch")) {
            rest = rest[".notch".len..];
            continue;
        }
        if (rest[0] != '.') return false;
        const digits = if (rest.len > 1 and rest[1] == '_') rest[2..] else rest[1..];
        const n = for (digits, 0..) |c, k| {
            if (!std.ascii.isDigit(c)) break k;
        } else digits.len;
        if (n == 0) return false;
        rest = digits[n..];
    }
    return true;
}

/// Rewrites the ledger at `path` from `rows` and their tallies, keeping
/// each row's note from `old` (keyed by category) and its header.
fn rewrite(a: Allocator, path: []const u8, old: []const u8, rows: *const Ledger, tallies: []const Tally) !void {
    var notes: std.StringHashMapUnmanaged([]const u8) = .empty;
    var out: std.ArrayList(u8) = .empty;
    var lines = std.mem.splitScalar(u8, old, '\n');
    while (lines.next()) |line| {
        if (line.len == 0) continue;
        if (line[0] == '#') {
            try out.print(a, "{s}\n", .{line});
            continue;
        }
        var f = std.mem.splitScalar(u8, line, '\t');
        var col: [5][]const u8 = .{ "", "", "", "", "" };
        for (&col) |*c| c.* = f.next() orelse "";
        try notes.put(a, std.mem.sliceTo(col[2], ' '), col[4]);
    }
    try out.appendSlice(a, "ours\tfoundry\tcheck\tstatus\tnote\n");
    for (rows.items(.ours), rows.items(.checks), rows.items(.status), tallies) |ids, cs, status, t| {
        const now: ledger_.Status = if (status == .ours_missing) .ours_missing else if (t.differences.items.len > 0) .differs else .agrees;
        const note = notes.get(cs[0]) orelse "";
        const checks = try std.mem.join(a, " ", cs);
        try out.print(a, "{s}\t{s}\t{s}\t{t}\t{s}\n", .{ if (ids.len == 0) "-" else try std.mem.join(a, " ", ids), checks, checks, now, note });
    }
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = out.items });
}

/// One script's ledger, measured on its layouts.
fn held(gpa: Allocator, a: Allocator, plan: Plan, problems: *Problems) !void {
    const paths = @import("paths");
    const d = try sources.named(a, plan.deck);
    const t = try sources.translate(a, d);
    const deck = t.text orelse return error.TestNothingTranslated;
    const dbu: u32 = @intCast(t.precision.?.integer().?);
    const script = try sources.path(a, d);
    const ledger_path = try std.fmt.allocPrint(a, "tests/xcheck/klayout_{s}.tsv", .{plan.deck});
    const full_path = try std.fmt.allocPrint(a, "{s}/{s}", .{ paths.root, ledger_path });
    const text = std.Io.Dir.cwd().readFileAlloc(io, full_path, a, .unlimited) catch |err| switch (err) {
        error.FileNotFound => if (paths.update_goldens) "" else return err,
        else => return err,
    };

    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try tmp.dir.realPathFileAlloc(io, ".", a);
    var measured: std.ArrayList(Measured) = .empty;
    var categories: std.StringArrayHashMapUnmanaged(void) = .empty;
    for (try cases(a, plan.deck, deck, dbu, dir)) |c| {
        const sub = try std.fmt.allocPrint(a, "{s}/{s}", .{ dir, c.name });
        try std.Io.Dir.cwd().createDirPath(io, sub);
        const report = try std.fmt.allocPrint(a, "{s}/foundry0.lyrdb", .{sub});
        var switches: std.ArrayList([2][]const u8) = .empty;
        if (plan.tool == .klayout) for (d.defines) |def| {
            const eq = std.mem.indexOfScalar(u8, def, '=').?;
            try switches.append(a, .{ def[0..eq], def[eq + 1 ..] });
        };
        if (plan.report_switch) |s| try switches.append(a, .{ s, report });
        for (plan.extra) |e| try switches.append(a, .{ e[0], if (e[1].len == 0) c.gds else e[1] });
        const layout: klayout.Layout = .{ .name = c.name, .gds = c.gds, .style = .whole, .runs = &.{.{ .script = script, .switches = switches.items }} };
        var kl = switch (plan.tool) {
            .klayout => try klayout.foundry(a, &layout, sub),
            .magic => try magic.drc(a, .{ .tech = script, .preproc = try pins.need(a, try pins.checkout(a, "open_pdks_magic"), "common/preproc.py"), .defines = d.defines, .gds = c.gds, .cell = if (std.mem.eql(u8, c.name, "random")) "TOP" else c.name, .dbu = dbu }, sub),
        };
        const pairs = switch (plan.tool) {
            .klayout => (try klayout.prepare(a, &layout, sub)).pairs,
            .magic => &.{},
        };
        kl = try worded(a, &kl);
        for (kl.markers.keys()) |k| try categories.put(a, k, {});
        try measured.append(a, .{ .name = c.name, .markers = kl, .us = try ours(gpa, a, plan.tool, deck, dbu, c.gds, pairs, sub) });
    }
    if (plan.tool == .magic) try silent(a, deck, &categories);
    const ledger = if (paths.update_goldens) try proposed(a, deck, plan.tool, categories.keys()) else try ledger_.read(a, ledger_path, text, problems);
    if (!paths.update_goldens) try ledger_.statusesDefinedInto(a, ledger_path, text, problems);
    const tallies = try a.alloc(Tally, ledger.len);
    @memset(tallies, .{});
    var refusals: std.ArrayList([]const u8) = .empty;
    for (measured.items) |m| for (ledger.items(.ours), ledger.items(.checks), ledger.items(.status), tallies) |ids, cs, status, *tally| {
        if (status != .agrees and status != .differs) continue;
        var points: std.ArrayList(Mark) = .empty;
        var refused = false;
        for (ids) |id| {
            const got = m.us.get(id) orelse return error.TestRuleNotRun;
            if (!got.ran) try refusals.append(a, try std.fmt.allocPrint(a, "{s}\t{s}", .{ m.name, id }));
            refused = refused or !got.ran;
            try points.appendSlice(a, got.at.items);
        }
        if (refused) continue;
        var boxes: std.ArrayList(Rect) = .empty;
        for (cs) |k| if (m.markers.markers.get(k)) |list| try boxes.appendSlice(a, list.items);
        tally.compared += 1;
        tally.flagged += @intFromBool(boxes.items.len + points.items.len > 0);
        const u = try unmatched(a, points.items, boxes.items);
        if (u.ours == 0 and u.theirs == 0) continue;
        const once = u.ours > 0 and ids.len == 1 and std.mem.indexOf(u8, deck, try std.fmt.allocPrint(a, "\nrule {s} forbidden(", .{ids[0]})) != null;
        if (plan.tool == .magic and u.theirs > 0 and !once and !toldShort(t.notes, ids)) try problems.append(a, try std.fmt.allocPrint(a, "{s}: {s} leaves {d} of Magic's places, and no note of the translation says it can", .{ m.name, ids[0], u.theirs }));
        try tally.differences.append(a, try std.fmt.allocPrint(a, "{s}\t{s}\tours {d}\ttheirs {d}", .{ m.name, try std.mem.join(a, " ", ids), u.ours, u.theirs }));
    };
    if (paths.update_goldens) {
        try rewrite(a, full_path, text, &ledger, tallies);
        try problems.append(a, try std.fmt.allocPrint(a, "{s}: rewritten (-Dupdate-goldens); review it", .{ledger_path}));
    } else try gapsInto(a, ledger_path, deck, &ledger, categories.keys(), problems);
    var differences: std.ArrayList([]const u8) = .empty;
    var counts: [5]u32 = @splat(0);
    var flagged: u32 = 0;
    for (ledger.items(.status), ledger.items(.line), tallies) |status, n, tally| {
        const now: ledger_.Status = if (paths.update_goldens and status == .agrees and tally.differences.items.len > 0) .differs else status;
        counts[@backingInt(now)] += 1;
        flagged += @intFromBool(now == .agrees and tally.flagged > 0);
        switch (now) {
            .agrees => for (tally.differences.items) |diff| try problems.append(a, try std.fmt.allocPrint(a, "{s}:{d} agrees, but: {s}", .{ ledger_path, n, diff })),
            .differs => {
                if (tally.differences.items.len == 0) try problems.append(a, try std.fmt.allocPrint(a, "{s}:{d} differs, but no layout shows it", .{ ledger_path, n }));
                try differences.appendSlice(a, tally.differences.items);
            },
            else => {},
        }
    }
    std.debug.print("{s}: {d} rows agree ({d} with markers on some layout), {d} differ, {d} ours_missing\n", .{ plan.deck, counts[0], flagged, counts[1], counts[2] });
    try record.heldInto(a, try std.fmt.allocPrint(a, "tests/xcheck/klayout_{s}.differences.tsv", .{plan.deck}), "difference", differences.items, problems);
    try record.heldInto(a, try std.fmt.allocPrint(a, "tests/xcheck/klayout_{s}.refused.tsv", .{plan.deck}), "refusal", refusals.items, problems);
}

/// Holds `plan`'s script to its ledger.
fn agree(plan: Plan) !void {
    const gpa = testing.allocator;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var problems: Problems = .empty;
    try held(gpa, arena.allocator(), plan, &problems);
    for (problems.items) |p| std.debug.print("{s}\n", .{p});
    try testing.expectEqual(0, problems.items.len);
}

// ---- tests ----

test "a Magic box past the edge matches the point of the same finding and no other" {
    // Oracle: spec example, Magic 8.3's own boxes on a drawn layout: met1
    // from x = 0 to 100 under the 140 rule (met1.1) is the box 100..140, and
    // met1 edges at 11000 and 11100 (met1.2) are 10960..11000 and
    // 11100..11140; GPurify's points are the spans' middles, 50 and 11050.
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const width = [_]Rect{.{ 100, 0, 140, 2000 }};
    const gap = [_]Rect{ .{ 10960, 0, 11000, 1000 }, .{ 11100, 0, 11140, 1000 } };
    try testing.expectEqual(0, (try unmatched(a, &.{.{ .at = .{ 50, 1000 }, .reach = 50 }}, &width)).ours);
    try testing.expectEqual(0, (try unmatched(a, &.{.{ .at = .{ 11050, 500 }, .reach = 50 }}, &gap)).theirs);
    // sky130's poly.7, a gate edge at y = 11480 with 160 of diffusion past
    // it under 250: Magic's box is 11640..11730, GPurify's point the edge.
    try testing.expectEqual(0, (try unmatched(a, &.{.{ .at = .{ 8440, 11480 }, .reach = 160 }}, &.{.{ 8145, 11640, 8485, 11730 }})).ours);
    try testing.expectEqual(1, (try unmatched(a, &.{.{ .at = .{ 8440, 11480 }, .reach = 80 }}, &.{.{ 8145, 11640, 8485, 11730 }})).ours);
    const edge = "rule a.1 enclosure(g.edges().inside_part(d or g), d or g) >= 1um\nrule a enclosure(g, d) >= 1um\n";
    try testing.expect(fromEdge(edge, "a.1") and !fromEdge(edge, "a") and !fromEdge(edge, "b"));
    // Without the reach neither side matches; beyond it, neither.
    const missed = try unmatched(a, &.{.{ .at = .{ 50, 1000 } }}, &width);
    try testing.expectEqual(1, missed.ours);
    try testing.expectEqual(1, missed.theirs);
    try testing.expectEqual(1, (try unmatched(a, &.{.{ .at = .{ 40, 1000 }, .reach = 50 }}, &width)).ours);
}

test "a rule Magic never fired still has a row, and a category is one word" {
    // Oracle: hand-derived: Magic's list named m1.1 alone, so m1.2 (with
    // its notch twin) is the one other rule to compare; a ledger column
    // splits at spaces, so a category's text holds none.
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var found: std.StringArrayHashMapUnmanaged(void) = .empty;
    try found.put(a, "m1.1", {});
    try silent(a, "layer m1 = gds(68, 20)\nrule m1.1 width(m1) >= 1um\nrule m1.2 space(m1) >= 1um\nrule m1.2.notch notch(m1) >= 1um\n", &found);
    try testing.expectEqual(2, found.count());
    try testing.expectEqualStrings("m1.2", found.keys()[1]);
    var raw: klayout.Foundry = .{};
    try raw.markers.put(a, "V1 must be inside", .empty);
    try testing.expectEqualStrings("V1_must_be_inside", (try worded(a, &raw)).markers.keys()[0]);
}

// Oracle, for the four ledgers below: a second implementation. The script
// itself runs in KLayout or Magic; the translation is run by GPurify's own
// engines; neither verdict is computed from the other. Each difference is a
// ledger row with its cause, each line of it recorded. One test per script,
// so that a filter runs one.

test "ledger sky130_magic: the translated sky130 technology file and Magic agree rule by rule" {
    // Oracle: Magic itself, as above.
    try agree(.{ .deck = "sky130_magic", .tool = .magic });
}

test "ledger freepdk45: the translated FreePDK45 script and KLayout agree rule by rule" {
    // Oracle: KLayout itself, as above.
    try agree(.{ .deck = "freepdk45", .report_switch = "output" });
}

test "ledger asap7: the translated ASAP7 script and KLayout agree rule by rule" {
    // Oracle: KLayout itself, as above.
    try agree(.{ .deck = "asap7", .report_switch = "report_file", .extra = &.{.{ "in_gds", "" }} });
}

test "ledger sky130_mr: the translated sky130 script and KLayout agree rule by rule" {
    // Oracle: KLayout itself, as above.
    try agree(.{ .deck = "sky130_mr" });
}
