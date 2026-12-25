//! The KLayout side of the foundry-ledger harness: one layout → its test
//! structures, its stream pairs and the copy without odd polygons
//! (`prepare`), then the foundry deck's categories and markers on it
//! (`foundry`). KLayout decides no verdict here; `xcheck.rb` reads what the
//! foundry drew and what its deck reported. Ported from tests/foundry/main.rs
//! (`prepare`, `foundry`, `labels`, `klayout`).
//!
//! Every coordinate is in the layout's database units; every path is
//! absolute, since KLayout resolves a relative one against the layout.
//!
//! Contents:
//! - `pub const Style = enum` (`Style.written`), `pub const Run = struct`, `pub const Layout = struct`: what to check, how.
//! - `pub const Rect`, `touches(a: Rect, b: Rect) bool`, `holds(r: Rect, p: [2]i64) bool`.
//! - `pub const Kind = enum`, `pub const Region = struct`, `pub const Prepared = struct`: the structures.
//! - `pub const Foundry = struct`: every category the foundry deck ran, the boxes it marked under each.
//! - `pub fn prepare(arena: Allocator, layout: *const Layout, dir: []const u8) !Prepared`
//! - `pub fn foundry(arena: Allocator, layout: *const Layout, dir: []const u8) !Foundry`
//! - `pub fn labels(arena: Allocator, text: []const u8) Allocator.Error![]const []const u8`: IHP's compound rule texts.
//! - `pub fn klayout(arena: Allocator, script: []const u8, args: []const []const u8, dir: []const u8) !void`: one script run, which must succeed.

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const testing = std.testing;
const paths = @import("paths");
const oracle = @import("testgen").oracle;
const io = testing.io;

/// How `xcheck.rb` finds a layout's structures (its header says each).
pub const Style = enum {
    gf,
    ihp,
    pass,
    fail,
    whole,
    cells,
    devices,
    drawn,

    /// Whether `prepare` writes the layout (`Layout.gds`) first.
    pub fn written(s: Style) bool {
        return switch (s) {
            .cells, .devices, .drawn => true,
            .gf, .ihp, .pass, .fail, .whole => false,
        };
    }
};

/// One foundry KLayout deck run: the script and its `-rd` switches; the
/// harness adds `input` (the layout) and `report`, which every deck reads.
pub const Run = struct { script: []const u8, switches: []const [2][]const u8 };

/// One layout both tools check.
pub const Layout = struct {
    /// For messages: the file the structures came from, or the library.
    name: []const u8,
    /// The layout, or the sheet `prepare` writes there (`Style.written`).
    gds: []const u8,
    style: Style,
    /// The structure's rule, for the `pass` and `fail` styles; the Ruby
    /// file of sheets for `drawn`, and which of them.
    label: []const u8 = "",
    sheet: []const u8 = "",
    /// The GDS files whose top cells a `cells` or `devices` sheet places.
    cells: []const []const u8 = &.{},
    runs: []const Run,
};

/// A closed box: x1, y1, x2, y2.
pub const Rect = [4]i64;

/// What a structure must show: `pass` and `cell` clean under every rule,
/// `fail` flagged by its rule, `foundry` whatever the foundry deck finds.
pub const Kind = enum { pass, fail, cell, foundry };

pub const Region = struct {
    kind: Kind,
    /// The rule ids the structure tests, as its text names them.
    labels: []const []const u8,
    at: Rect,
    /// It overlaps a polygon GPurify refuses (an edge off the axes, no
    /// area, a self-crossing boundary).
    odd: bool,
};

/// What `prepare` found; the copy without odd polygons is `<dir>/manhattan.gds`.
pub const Prepared = struct { pairs: []const [2]u16, regions: []const Region };

/// Category names in report order (`keys`), each with the boxes it marked.
pub const Foundry = struct { markers: std.StringArrayHashMapUnmanaged(std.ArrayList(Rect)) = .empty };

/// One deck run's wall-clock bound; the largest sheet takes minutes.
const limit_s = 3600;
/// Bound on helper output lines (a cell sheet writes one per cell and pair).
const max_lines = 1 << 22;

pub fn touches(a: Rect, b: Rect) bool {
    return a[0] <= b[2] and b[0] <= a[2] and a[1] <= b[3] and b[1] <= a[3];
}

pub fn holds(r: Rect, p: [2]i64) bool {
    return r[0] <= p[0] and p[0] <= r[2] and r[1] <= p[1] and p[1] <= r[3];
}

/// Finds the structures of `layout` (writing the sheet first, `Style.written`),
/// its stream pairs, and `<dir>/manhattan.gds`. No structure is an error.
pub fn prepare(arena: Allocator, layout: *const Layout, dir: []const u8) !Prepared {
    const placed = layout.style == .cells or layout.style == .devices;
    assert(placed == (layout.cells.len != 0));
    assert((layout.style == .drawn) == (layout.sheet.len != 0));
    var args: std.ArrayList([]const u8) = .empty;
    const out = try std.fmt.allocPrint(arena, "{s}/prepared.tsv", .{dir});
    try rd(arena, &args, "mode", "prepare");
    try rd(arena, &args, "out", out);
    try rd(arena, &args, "gds", layout.gds);
    try rd(arena, &args, "style", @tagName(layout.style));
    try rd(arena, &args, "label", layout.label);
    try rd(arena, &args, "manhattan", try std.fmt.allocPrint(arena, "{s}/manhattan.gds", .{dir}));
    if (layout.style == .drawn) try rd(arena, &args, "sheet", layout.sheet);
    if (placed) {
        const list = try std.fmt.allocPrint(arena, "{s}/cells.txt", .{dir});
        try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = list, .data = try std.mem.join(arena, "\n", layout.cells) });
        try rd(arena, &args, "cells", list);
    }
    try klayout(arena, try helper(arena), args.items, dir);
    const text = try std.Io.Dir.cwd().readFileAlloc(io, out, arena, .unlimited);
    var pairs: std.ArrayList([2]u16) = .empty;
    var regions: std.ArrayList(Region) = .empty;
    var odd: std.ArrayList(Rect) = .empty;
    var lines = std.mem.tokenizeScalar(u8, text, '\n');
    var n: usize = 0;
    while (lines.next()) |line| : (n += 1) {
        assert(n < max_lines);
        var f = std.mem.splitScalar(u8, line, '\t');
        const tag = f.next().?;
        if (std.mem.eql(u8, tag, "layer")) {
            try pairs.append(arena, .{ try std.fmt.parseInt(u16, f.next().?, 10), try std.fmt.parseInt(u16, f.next().?, 10) });
        } else if (std.mem.eql(u8, tag, "region")) {
            const kind = std.meta.stringToEnum(Kind, f.next().?) orelse return error.TestHelperOutput;
            const label = f.next().?;
            const names = if (layout.style == .ihp) try labels(arena, label) else try arena.dupe([]const u8, &.{label});
            try regions.append(arena, .{ .kind = kind, .labels = names, .at = try rect(&f), .odd = false });
        } else if (std.mem.eql(u8, tag, "odd")) {
            try odd.append(arena, try rect(&f));
        } else return error.TestHelperOutput;
    }
    for (regions.items) |*r| for (odd.items) |a| if (touches(a, r.at)) {
        r.odd = true;
    };
    if (regions.items.len == 0) {
        std.debug.print("{s}: no structure found\n", .{layout.name});
        return error.TestNoStructure;
    }
    return .{ .pairs = pairs.items, .regions = regions.items };
}

/// Runs each of the layout's foundry decks on `layout.gds`, then reads every
/// report's categories and markers.
pub fn foundry(arena: Allocator, layout: *const Layout, dir: []const u8) !Foundry {
    assert(layout.runs.len != 0);
    var reports: std.ArrayList([]const u8) = .empty;
    for (layout.runs, 0..) |run, i| {
        const report = try std.fmt.allocPrint(arena, "{s}/foundry{d}.lyrdb", .{ dir, i });
        var args: std.ArrayList([]const u8) = .empty;
        try rd(arena, &args, "input", layout.gds);
        try rd(arena, &args, "report", report);
        for (run.switches) |s| try rd(arena, &args, s[0], s[1]);
        try klayout(arena, run.script, args.items, dir);
        std.Io.Dir.cwd().access(io, report, .{}) catch {
            std.debug.print("{s}: no report from {s}\n", .{ layout.name, run.script });
            return error.TestNoReport;
        };
        try reports.append(arena, report);
    }
    const out = try std.fmt.allocPrint(arena, "{s}/markers.tsv", .{dir});
    var args: std.ArrayList([]const u8) = .empty;
    try rd(arena, &args, "mode", "markers");
    try rd(arena, &args, "out", out);
    try rd(arena, &args, "gds", layout.gds);
    try rd(arena, &args, "rdbs", try std.mem.join(arena, ",", reports.items));
    try klayout(arena, try helper(arena), args.items, dir);
    var found: Foundry = .{};
    const text = try std.Io.Dir.cwd().readFileAlloc(io, out, arena, .unlimited);
    var lines = std.mem.tokenizeScalar(u8, text, '\n');
    var n: usize = 0;
    while (lines.next()) |line| : (n += 1) {
        assert(n < max_lines);
        var f = std.mem.splitScalar(u8, line, '\t');
        const tag = f.next().?;
        const slot = try found.markers.getOrPutValue(arena, f.next().?, .empty);
        if (std.mem.eql(u8, tag, "marker")) {
            try slot.value_ptr.append(arena, try rect(&f));
        } else if (!std.mem.eql(u8, tag, "category")) return error.TestHelperOutput;
    }
    return found;
}

/// A text naming several rules, as IHP writes them: `Act.a/b` is `Act.a`
/// and `Act.b`, `Cnt.g/1/2` is `Cnt.g`, `Cnt.g1` and `Cnt.g2`.
pub fn labels(arena: Allocator, text: []const u8) Allocator.Error![]const []const u8 {
    var parts = std.mem.splitScalar(u8, text, '/');
    const first = parts.next().?;
    const dot = std.mem.lastIndexOfScalar(u8, first, '.') orelse return arena.dupe([]const u8, &.{text});
    const base = first[0 .. dot + 1];
    const letters = std.mem.trimEnd(u8, first[dot + 1 ..], "0123456789");
    var out: std.ArrayList([]const u8) = .empty;
    try out.append(arena, first);
    while (parts.next()) |p| {
        const numbered = p.len != 0 and std.ascii.isDigit(p[0]);
        try out.append(arena, if (numbered)
            try std.mem.concat(arena, u8, &.{ base, letters, p })
        else
            try std.mem.concat(arena, u8, &.{ base, p }));
    }
    assert(out.items.len >= 1);
    return out.items;
}

/// `klayout -b -r script args...` in `dir`, through the one tool runner
/// (`testgen.oracle.run`: a missing, failed or overlong run is an error
/// after printing its output, and both streams stay in `dir`).
pub fn klayout(arena: Allocator, script: []const u8, args: []const []const u8, dir: []const u8) !void {
    var argv: std.ArrayList([]const u8) = .empty;
    try argv.appendSlice(arena, &.{ "klayout", "-b", "-r", script });
    try argv.appendSlice(arena, args);
    var cwd = try std.Io.Dir.cwd().openDir(io, dir, .{});
    defer cwd.close(io);
    var diag: oracle.Diagnostic = .{};
    _ = try oracle.run(arena, io, cwd, argv.items, limit_s, &diag);
    assert(diag.term != null);
}

// ---- private ----

fn rd(arena: Allocator, args: *std.ArrayList([]const u8), key: []const u8, value: []const u8) Allocator.Error!void {
    try args.append(arena, "-rd");
    try args.append(arena, try std.fmt.allocPrint(arena, "{s}={s}", .{ key, value }));
}

fn helper(arena: Allocator) Allocator.Error![]const u8 {
    return std.fmt.allocPrint(arena, "{s}/tests/foundry/xcheck.rb", .{paths.root});
}

/// Four integer fields: x1 y1 x2 y2.
fn rect(f: *std.mem.SplitIterator(u8, .scalar)) !Rect {
    var r: Rect = undefined;
    for (&r) |*c| c.* = try std.fmt.parseInt(i64, f.next() orelse return error.TestHelperOutput, 10);
    assert(r[0] <= r[2] and r[1] <= r[3]);
    return r;
}
