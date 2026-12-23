//! What-if runs (report E42): a resistance or current check re-run with
//! stated edits, the layout file untouched, and its findings beside the
//! unedited run's. In: a run's inputs and options and a list of edits,
//! read from a side file (`parseEdits`). Out: the edited `Run`, and per
//! rule the old and new finding count and worst value (`compareInto`).
//!
//! An edit is a layer's sheet resistance in place of the deck's `pex`
//! value, a rectangle drawn on a drawn layer in the top cell (a strap,
//! one via of an array), or a rectangle cut out of the top cell's shapes
//! on a drawn layer (carve.zig). The cuts, then the rectangles, are
//! written into a copy of the layout's bytes (ingest.gds.edit), which is
//! loaded as the file would be, so the edited run is the run of a layout
//! with the edit drawn in, byte for byte; the sheet values replace the
//! loaded stack's before the checks. Refused by name: an edit on a
//! derived or unknown layer, a DEF layout, an OASIS layout to cut, and a
//! cut that leaves a shape under its rectangle (a placed cell's, a path).
//! The command line's `--whatif <file>` reads the side file
//! (src/cli/debug.zig); the JSON report carries the rows (`writeJson`).
//!
//! The side file, one edit per line, `#` a comment:
//! - `sheet <layer> <value>ohm`
//! - `add <layer> (<x>, <y>) (<x>, <y>)`, the corners in `um` or `nm`
//! - `remove <layer> (<x>, <y>) (<x>, <y>)`, the same
//!
//! Contents:
//! - `pub const Edit = union(enum) { sheet, add, remove }`, `pub const Error`
//! - `pub fn parseEdits(arena: Allocator, text: []const u8, dbu_per_um: i64, why: *[]const u8) Error![]const Edit`
//! - `pub fn editedRun(gpa: Allocator, run_arena: Allocator, io: std.Io, dir: std.Io.Dir, inputs: Inputs, options: RunOptions, decks: []const NamedDeck, edits: []const Edit, why: *[]const u8, diag: *Diagnostic) Error!Run`
//! - `pub const Row = struct`, `pub fn compareInto(arena: Allocator, before: *const Outputs, after: *const Outputs, out: *std.ArrayList(Row)) Allocator.Error!void`
//! - `pub fn writeText(w: *std.Io.Writer, strings: *const StrTable, rows: []const Row) std.Io.Writer.Error!void`
//! - `pub fn writeJson(w: *std.Io.Writer, strings: *const StrTable, grid: Grid, rows: []const Row) std.Io.Writer.Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Bbox = geom.Bbox;
const Dbu = geom.Dbu;
const StrId = geom.StrId;
const StrTable = geom.StrTable;
const Grid = geom.Grid;
const ingest = @import("ingest");
const check = @import("check");
const Measurement = check.report.Measurement;
const load_ = @import("load.zig");
const Inputs = load_.Inputs;
const NamedDeck = load_.NamedDeck;
const extracted_ = @import("extracted.zig");
const run_ = @import("run.zig");
const Run = run_.Run;
const RunOptions = run_.RunOptions;
const Outputs = run_.Outputs;
const Diagnostic = run_.Diagnostic;
const json = @import("export/json.zig");
const carve = @import("carve.zig");
const StreamBox = ingest.gds.edit.StreamBox;

/// One edit, as the side file states it.
pub const Edit = union(enum) {
    sheet: struct { layer: []const u8, ohm_sq: f64 },
    add: struct { layer: []const u8, box: Bbox },
    /// Cut before any `add` is drawn, whatever the file order.
    remove: struct { layer: []const u8, box: Bbox },
};

/// `Refused`, with `why` set: a malformed edit, or one the run cannot
/// apply; or the run's own errors.
pub const Error = error{Refused} || run_.RunError;

/// One rule's findings before and after the edits.
pub const Row = struct { rule: StrId, before: u32, after: u32, worst_before: ?Measurement, worst_after: ?Measurement };

/// One rule's count and worst finding in one run.
const Tally = struct { count: u32, worst: ?Measurement };

/// The edits of a side file, at `dbu_per_um` database units per µm.
pub fn parseEdits(arena: Allocator, text: []const u8, dbu_per_um: i64, why: *[]const u8) Error![]const Edit {
    var out: std.ArrayList(Edit) = .empty;
    var lines = std.mem.splitScalar(u8, text, '\n');
    var number: u32 = 0;
    while (lines.next()) |raw| {
        number += 1;
        const line = std.mem.trim(u8, raw[0 .. std.mem.indexOfScalar(u8, raw, '#') orelse raw.len], " \t\r");
        if (line.len == 0) continue;
        var words: [8][]const u8 = undefined;
        var n: usize = 0;
        var it = std.mem.tokenizeAny(u8, line, " \t(),");
        while (it.next()) |word| : (n += 1) {
            if (n == words.len) return refuse(arena, why, "line {d}: too many words", .{number});
            words[n] = word;
        }
        const verb = words[0];
        if (std.mem.eql(u8, verb, "sheet") and n == 3) {
            const v = try value(arena, why, number, words[2], "ohm");
            if (!(v > 0.0)) return refuse(arena, why, "line {d}: a sheet resistance is positive", .{number});
            try out.append(arena, .{ .sheet = .{ .layer = words[1], .ohm_sq = v } });
        } else if ((std.mem.eql(u8, verb, "add") or std.mem.eql(u8, verb, "remove")) and n == 6) {
            var c: [4]Dbu = undefined;
            for (words[2..6], &c) |word, *d| d.* = try length(arena, why, number, word, dbu_per_um);
            const box = Bbox{ .xlo = @min(c[0], c[2]), .ylo = @min(c[1], c[3]), .xhi = @max(c[0], c[2]), .yhi = @max(c[1], c[3]) };
            if (box.xlo == box.xhi or box.ylo == box.yhi) return refuse(arena, why, "line {d}: the rectangle has no area", .{number});
            for (c) |d| if (std.math.cast(i32, d) == null) return refuse(arena, why, "line {d}: {d} is past GDSII's 32-bit coordinates", .{ number, d });
            try out.append(arena, if (verb[0] == 'a') .{ .add = .{ .layer = words[1], .box = box } } else .{ .remove = .{ .layer = words[1], .box = box } });
        } else return refuse(arena, why, "line {d}: expected `sheet <layer> <value>ohm`, `add <layer> (x, y) (x, y)` or `remove <layer> (x, y) (x, y)`", .{number});
    }
    return out.items;
}

/// The run of `inputs` with `edits` applied, as `run_.run` would run the
/// layout with them drawn in. The unedited load names the layers.
pub fn editedRun(gpa: Allocator, run_arena: Allocator, io: std.Io, dir: std.Io.Dir, inputs: Inputs, options: RunOptions, decks: []const NamedDeck, edits: []const Edit, why: *[]const u8, diag: *Diagnostic) Error!Run {
    if (load_.isDef(inputs.layout)) return refuse(run_arena, why, "a what-if run edits a GDSII or OASIS layout; {s} is DEF", .{inputs.layout});
    var asked = inputs;
    asked.request = run_.requestOf(options);
    const first = try load_.load(gpa, run_arena, io, dir, asked, decks, &diag.load);
    const layers = &first.deck.deck.layers;
    // Removals cut the drawn layout first; additions draw on what is left.
    var boxes: std.ArrayList(StreamBox) = .empty;
    var cuts: std.ArrayList(StreamBox) = .empty;
    for (edits) |e| {
        const name = switch (e) {
            inline else => |x| x.layer,
        };
        const id = layers.id(&first.strings, name) orelse return refuse(run_arena, why, "what-if: the deck has no layer {s}", .{name});
        const stream = layers.streams.items[@backingInt(id)];
        const box = switch (e) {
            .sheet => continue,
            inline .add, .remove => |x| x.box,
        };
        if (std.meta.eql(stream, @TypeOf(layers.*).derived_stream)) return refuse(run_arena, why, "what-if: {s} is a derived layer; add or remove shapes on a drawn layer", .{name});
        try (if (e == .add) &boxes else &cuts).append(run_arena, .{ .stream = stream, .box = box });
    }
    const bytes = ingest.gds.readGdsBytes(run_arena, io, dir, inputs.layout) catch |e| return refuse(run_arena, why, "what-if: {s}: {t}", .{ inputs.layout, e });
    var gdiag: ingest.gds.Diagnostic = .{};
    const cut = if (cuts.items.len == 0) bytes else carve.withoutBoxes(run_arena, bytes, cuts.items, &gdiag) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.NotRectilinear => return refuse(run_arena, why, "what-if: remove: a shape a removed rectangle overlaps has a diagonal edge; remove cuts rectilinear shapes", .{}),
        error.UnknownFormat => return refuse(run_arena, why, "what-if: remove edits a GDSII layout; {s} is not one", .{inputs.layout}),
        else => return refuse(run_arena, why, "what-if: {s}: {t}", .{ inputs.layout, e }),
    };
    const edited = if (boxes.items.len == 0) cut else ingest.gds.edit.withBoxesIn(run_arena, cut, null, boxes.items, &gdiag) catch |e| return refuse(run_arena, why, "what-if: {s}: {t}", .{ inputs.layout, e });
    var out: Run = undefined;
    var staged = options;
    staged.stage = &diag.at;
    diag.at = .load;
    out.loaded = try load_.loadBytes(gpa, run_arena, io, dir, asked, edited, decks, &diag.load);
    for (edits) |e| if (e == .remove) try refuseLeft(run_arena, &out.loaded, e.remove.layer, e.remove.box, why);
    const stack = &out.loaded.deck.deck.stack;
    for (edits) |e| if (e == .sheet) {
        if (stack.sheet_res_ohm_sq.len == 0) return refuse(run_arena, why, "what-if: sheet {s}: the deck states no `pex` stack", .{e.sheet.layer});
        const id = out.loaded.deck.deck.layers.id(&out.loaded.strings, e.sheet.layer).?;
        stack.sheet_res_ohm_sq = try run_arena.dupe(f64, stack.sheet_res_ohm_sq);
        stack.sheet_res_ohm_sq[@backingInt(id)] = e.sheet.ohm_sq;
    };
    if (out.loaded.hierarchy != null or out.loaded.netlist_only) {
        out.extracted = .{};
    } else {
        diag.at = .nets;
        out.extracted = try extracted_.extract(gpa, run_arena, &out.loaded, &diag.extract);
        try extracted_.deriveByNet(run_arena, &out.loaded, &out.extracted);
    }
    out.outputs = .{};
    out.summary = try run_.runChecks(gpa, run_arena, &out.loaded, &out.extracted, staged, &out.outputs);
    return out;
}

/// Per rule of `before` (canonical order), its finding count and worst
/// value there and in `after`; the worst is the largest measured value.
/// Asserts both ran the same rules.
pub fn compareInto(arena: Allocator, before: *const Outputs, after: *const Outputs, out: *std.ArrayList(Row)) Allocator.Error!void {
    assert(before.runs.items.len == after.runs.items.len);
    for (before.runs.items, after.runs.items) |b, a| {
        assert(b.rule == a.rule);
        const old = tally(before, b.rule);
        const new = tally(after, a.rule);
        try out.append(arena, .{ .rule = b.rule, .before = old.count, .after = new.count, .worst_before = old.worst, .worst_after = new.worst });
    }
}

/// One line per rule whose findings changed: `whatif <rule>: <n> -> <m>
/// violations, worst <a> -> <b>` (`none` where a run has none).
pub fn writeText(w: *std.Io.Writer, strings: *const StrTable, rows: []const Row) std.Io.Writer.Error!void {
    for (rows) |r| {
        if (r.before == r.after and sameWorst(r.worst_before, r.worst_after)) continue;
        try w.print("whatif {s}: {d} -> {d} violations, worst ", .{ strings.resolve(r.rule), r.before, r.after });
        if (r.worst_before) |m| try w.print("{f}", .{m}) else try w.writeAll("none");
        try w.writeAll(" -> ");
        if (r.worst_after) |m| try w.print("{f}", .{m}) else try w.writeAll("none");
        try w.writeByte('\n');
    }
}

/// `,"whatif":[{"rule", "before", "after", "worst_before",
/// "worst_after"}]`, every row, each worst a measurement as a finding's
/// (`null` for none); nothing for no rows.
pub fn writeJson(w: *std.Io.Writer, strings: *const StrTable, grid: Grid, rows: []const Row) std.Io.Writer.Error!void {
    if (rows.len == 0) return;
    try w.writeAll(",\"whatif\":[");
    for (rows, 0..) |r, i| {
        if (i > 0) try w.writeByte(',');
        try w.writeAll("{\"rule\":");
        try json.writeString(w, strings.resolve(r.rule));
        try w.print(",\"before\":{d},\"after\":{d},\"worst_before\":", .{ r.before, r.after });
        if (r.worst_before) |m| try json.writeMeasurement(w, grid, m) else try w.writeAll("null");
        try w.writeAll(",\"worst_after\":");
        if (r.worst_after) |m| try json.writeMeasurement(w, grid, m) else try w.writeAll("null");
        try w.writeByte('}');
    }
    try w.writeByte(']');
}

// ---- private ----

/// Refuses a removal that left a shape of `layer` under `box`: one the
/// top cell does not draw as a boundary, which the cut does not reach.
fn refuseLeft(arena: Allocator, loaded: *const load_.Loaded, layer: []const u8, box: Bbox, why: *[]const u8) Error!void {
    if (loaded.hierarchy != null) return refuse(arena, why, "what-if: remove {s}: this run reads the layout by cell, and a cut is checked on the flat layout", .{layer});
    const id = loaded.deck.deck.layers.id(&loaded.strings, layer).?;
    switch (try carve.coveredUnder(arena, &loaded.store, id, box)) {
        .none => {},
        .shape => return refuse(arena, why, "what-if: remove {s}: a shape the top cell does not draw as a boundary (a placed cell's, or a path) is still under the rectangle", .{layer}),
        .not_rectilinear => return refuse(arena, why, "what-if: remove {s}: a shape with a diagonal edge comes within the rectangle", .{layer}),
    }
}

fn refuse(arena: Allocator, why: *[]const u8, comptime fmt: []const u8, args: anytype) Error {
    why.* = try std.fmt.allocPrint(arena, fmt, args);
    return error.Refused;
}

/// `<number><unit>` with `unit` its only unit.
fn value(arena: Allocator, why: *[]const u8, line: u32, word: []const u8, unit: []const u8) Error!f64 {
    if (!std.mem.endsWith(u8, word, unit)) return refuse(arena, why, "line {d}: {s} needs its unit, {s}", .{ line, word, unit });
    return std.fmt.parseFloat(f64, word[0 .. word.len - unit.len]) catch refuse(arena, why, "line {d}: {s} is not a number", .{ line, word });
}

/// `<number>um` or `<number>nm` in database units, which it must land on.
fn length(arena: Allocator, why: *[]const u8, line: u32, word: []const u8, dbu_per_um: i64) Error!Dbu {
    const per_um: f64 = @floatFromInt(dbu_per_um);
    const scale: f64 = if (std.mem.endsWith(u8, word, "um")) per_um else if (std.mem.endsWith(u8, word, "nm")) per_um / 1000.0 else return refuse(arena, why, "line {d}: {s} needs its unit, um or nm", .{ line, word });
    const v = std.fmt.parseFloat(f64, word[0 .. word.len - 2]) catch return refuse(arena, why, "line {d}: {s} is not a number", .{ line, word });
    const d = v * scale;
    if (!std.math.isFinite(d) or @abs(d) > 1e15 or d != @round(d)) return refuse(arena, why, "line {d}: {s} is off the layout's grid", .{ line, word });
    return @intFromFloat(d);
}

fn tally(o: *const Outputs, rule: StrId) Tally {
    var t: Tally = .{ .count = 0, .worst = null };
    for (o.violations.rule.items, 0..) |r, row| {
        if (r != rule) continue;
        t.count += 1;
        const m = o.violations.get(@intCast(row)).measured;
        if (t.worst == null or larger(m, t.worst.?)) t.worst = m;
    }
    return t;
}

fn larger(a: Measurement, b: Measurement) bool {
    if (a.kind.isFloat()) return a.float() > b.float();
    return a.exact() > b.exact();
}

fn sameWorst(a: ?Measurement, b: ?Measurement) bool {
    if (a == null or b == null) return a == null and b == null;
    return a.?.eql(b.?);
}
