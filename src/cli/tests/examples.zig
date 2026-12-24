//! The documentation's example runs, made again: every block of a page
//! that prints a finding on a shape, or an LVS mismatch, is held to what
//! `gpurify` prints now, so a page cannot keep a line the program no longer
//! writes.
//!
//! A page `docs/src/<page>.md` states the deck, the command and the
//! report; `docs/examples/<page>.txt` states the layout the page only
//! describes, and which block is the report. One line each, blank lines
//! and `#` lines aside:
//!
//! - `entry <heading>`: the page's section, by the start of its heading.
//! - `expect <n>`: one run; the section's fenced block `n`, from 0, is its
//!   report. Each of its lines is printed, in order, stderr after stdout;
//!   `...` and blank lines aside, and lines between them are free.
//! - `run <arguments>`: the command, else the last `gpurify` line of the
//!   last `sh` block before the report, else (no such block) `drc
//!   layout.gds --deck example.deck`, the deck the last block before the
//!   report that declares a grid or a layer.
//! - `file <name> [of [<page.md>] <heading>] block <n>`: a file, a block
//!   of this section or of another; `file <name> tree <path>`: a file of
//!   the repository; `file <name> <text>`: the text itself, `\n` a line
//!   end. `add` appends the same to a file; `swap <name> <old> => <new>`
//!   and `drop <name> <start>` (the lines so starting) change one.
//! - `layout <name>`: a GDSII file on a 1 nm grid; `cell <name>`: a cell
//!   of it. Before the first `entry`, a cell any layout may place; `use
//!   <file>` takes another example file's. `top <name>`: such a cell as
//!   the layout's own.
//! - `rect <layer> <x0> <y0> <x1> <y1> [<columns> <rows> <dx> <dy>]`,
//!   `ring <layer> <x0> <y0> <x1> <y1> <width>`, `poly <layer> <x y>...`,
//!   `text <layer> <x> <y> <text>`, `place <cell> <x> <y> [<degrees>]`:
//!   nm; a layer by the name a deck of the run gives it, or as
//!   `layer/datatype`.
//! - `needs ngspice`: the run calls ngspice (made with the comparisons).
//!
//! `docs/examples/unrun.tsv` lists every other block that shows what a run
//! prints: page, heading, block. A block in neither place fails, and so
//! does a row of one that is run or gone.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const paths = @import("paths");
const testgen = @import("testgen");
const gds = testgen.gds;
const main = @import("../../main.zig");
const io = testing.io;

const Rings = @typeInfo(@FieldType(gds.Structure, "polys")).pointer.child;
const Texts = @typeInfo(@FieldType(gds.Structure, "texts")).pointer.child;

const Block = struct { lang: []const u8, text: []const u8 };
const Section = struct { heading: []const u8, blocks: []const Block };
const File = struct { name: []const u8, text: []const u8 };
/// A cell as written: its element lines, drawn once the decks are known.
const Cell = struct { name: []const u8, lines: std.ArrayList([]const u8) = .empty };
const Layout = struct { name: []const u8, cells: std.ArrayList(Cell) = .empty };
const Run = struct {
    section: *const Section,
    want: usize,
    argv: ?[]const []const u8 = null,
    files: std.ArrayList(File) = .empty,
    layouts: std.ArrayList(Layout) = .empty,
    ngspice: bool = false,
};
/// One example file read: its runs and the cells any layout may place.
const Example = struct { path: []const u8, runs: std.ArrayList(Run) = .empty, library: std.ArrayList(Cell) = .empty };

// ---- private ----

fn has(text: []const u8, start: []const u8) bool {
    return std.mem.startsWith(u8, text, start);
}

fn trim(line: []const u8) []const u8 {
    return std.mem.trim(u8, line, " ");
}

/// The page's sections in order, each with its fenced blocks, every block
/// without the indentation of its fence.
fn sectionsOf(arena: Allocator, page: []const u8) ![]const Section {
    var out: std.ArrayList(Section) = .empty;
    var blocks: std.ArrayList(Block) = .empty;
    var text: std.ArrayList(u8) = .empty;
    var heading: []const u8 = "";
    var fence: ?struct { indent: usize, lang: []const u8 } = null;
    var lines = std.mem.splitScalar(u8, page, '\n');
    while (lines.next()) |line| {
        const at = std.mem.trimStart(u8, line, " ");
        if (fence) |f| {
            if (has(at, "```")) {
                try blocks.append(arena, .{ .lang = f.lang, .text = try text.toOwnedSlice(arena) });
                fence = null;
            } else {
                try text.appendSlice(arena, line[@min(f.indent, line.len - at.len)..]);
                try text.append(arena, '\n');
            }
        } else if (has(at, "```")) {
            fence = .{ .indent = line.len - at.len, .lang = at[3..] };
        } else if (has(line, "#")) {
            try out.append(arena, .{ .heading = heading, .blocks = try blocks.toOwnedSlice(arena) });
            heading = std.mem.trimStart(u8, line, "# ");
        }
    }
    try testing.expect(fence == null);
    try out.append(arena, .{ .heading = heading, .blocks = try blocks.toOwnedSlice(arena) });
    return out.items;
}

fn sectionBy(sections: []const Section, start: []const u8) !*const Section {
    for (sections) |*s| if (has(s.heading, start)) return s;
    std.debug.print("no section starts `{s}`\n", .{start});
    return error.TestNoSection;
}

fn readTree(arena: Allocator, root: std.Io.Dir, path: []const u8) ![]const u8 {
    return root.readFileAlloc(io, path, arena, .unlimited) catch |err| {
        std.debug.print("{s}: {t}\n", .{ path, err });
        return err;
    };
}

fn pageOf(arena: Allocator, root: std.Io.Dir, page: []const u8) ![]const Section {
    return sectionsOf(arena, try readTree(arena, root, try std.fmt.allocPrint(arena, "docs/src/{s}", .{page})));
}

/// What a `file` or `add` line gives its file (module doc).
fn givenText(arena: Allocator, root: std.Io.Dir, sections: []const Section, here: *const Section, rest: []const u8) ![]const u8 {
    if (has(rest, "tree ")) return readTree(arena, root, rest["tree ".len..]);
    const at = std.mem.lastIndexOf(u8, rest, "block ") orelse return std.mem.concat(arena, u8, &.{ try std.mem.replaceOwned(u8, arena, rest, "\\n", "\n"), "\n" });
    const n = try std.fmt.parseInt(usize, rest[at + "block ".len ..], 10);
    if (!has(rest, "of ")) return here.blocks[n].text;
    var heading = trim(rest["of ".len..at]);
    var from = sections;
    if (std.mem.indexOf(u8, heading, ".md ")) |md| {
        from = try pageOf(arena, root, heading[0 .. md + 3]);
        heading = heading[md + 4 ..];
    }
    return (try sectionBy(from, heading)).blocks[n].text;
}

fn withoutLines(arena: Allocator, text: []const u8, start: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var lines = std.mem.splitScalar(u8, std.mem.trimEnd(u8, text, "\n"), '\n');
    while (lines.next()) |l| if (!has(l, start)) try out.print(arena, "{s}\n", .{l});
    try testing.expect(out.items.len < text.len);
    return out.items;
}

/// Reads the example file `path` (from docs/examples).
fn readExample(arena: Allocator, root: std.Io.Dir, path: []const u8) !Example {
    var ex: Example = .{ .path = path };
    const sections = try pageOf(arena, root, try std.fmt.allocPrint(arena, "{s}.md", .{path[0 .. path.len - ".txt".len]}));
    var section: ?*const Section = null;
    var lines = std.mem.splitScalar(u8, try readTree(arena, root, try std.fmt.allocPrint(arena, "docs/examples/{s}", .{path})), '\n');
    while (lines.next()) |line| {
        if (line.len == 0 or line[0] == '#') continue;
        errdefer std.debug.print("{s}: {s}\n", .{ path, line });
        const cut = std.mem.indexOfScalar(u8, line, ' ') orelse return error.TestExampleLine;
        const word, const rest = .{ line[0..cut], line[cut + 1 ..] };
        const run: ?*Run = if (ex.runs.items.len == 0) null else &ex.runs.items[ex.runs.items.len - 1];
        if (std.mem.eql(u8, word, "entry")) {
            section = try sectionBy(sections, rest);
        } else if (std.mem.eql(u8, word, "use")) {
            try ex.library.appendSlice(arena, (try readExample(arena, root, rest)).library.items);
        } else if (std.mem.eql(u8, word, "expect")) {
            try ex.runs.append(arena, .{ .section = section.?, .want = try std.fmt.parseInt(usize, rest, 10) });
        } else if (section == null) {
            if (std.mem.eql(u8, word, "cell")) {
                try ex.library.append(arena, .{ .name = rest });
            } else try ex.library.items[ex.library.items.len - 1].lines.append(arena, line);
        } else try runLine(arena, root, sections, &ex, run.?, word, rest, line);
    }
    return ex;
}

/// One line of the run `run`.
fn runLine(arena: Allocator, root: std.Io.Dir, sections: []const Section, ex: *const Example, run: *Run, word: []const u8, rest: []const u8, line: []const u8) !void {
    const Word = enum { run, needs, file, add, swap, drop, layout, cell, top, rect, ring, poly, text, place };
    const cells = if (run.layouts.items.len == 0) null else &run.layouts.items[run.layouts.items.len - 1].cells;
    switch (std.meta.stringToEnum(Word, word) orelse return error.TestExampleLine) {
        .run => run.argv = try wordsOf(arena, rest),
        .needs => {
            try testing.expectEqualStrings("ngspice", rest);
            run.ngspice = true;
        },
        .file, .add, .swap, .drop => |what| {
            const cut = std.mem.indexOfScalar(u8, rest, ' ').?;
            const name, const given = .{ rest[0..cut], rest[cut + 1 ..] };
            if (what == .file) return run.files.append(arena, .{ .name = name, .text = try givenText(arena, root, sections, run.section, given) });
            const f = for (run.files.items) |*f| {
                if (std.mem.eql(u8, f.name, name)) break f;
            } else return error.TestNoFile;
            f.text = switch (what) {
                .add => try std.mem.concat(arena, u8, &.{ f.text, try givenText(arena, root, sections, run.section, given) }),
                .drop => try withoutLines(arena, f.text, given),
                else => blk: {
                    const mid = std.mem.indexOf(u8, given, " => ").?;
                    try testing.expect(std.mem.indexOf(u8, f.text, given[0..mid]) != null);
                    break :blk try std.mem.replaceOwned(u8, arena, f.text, given[0..mid], given[mid + 4 ..]);
                },
            };
        },
        .layout => try run.layouts.append(arena, .{ .name = rest }),
        .cell => try cells.?.append(arena, .{ .name = rest }),
        .top => {
            var own: Cell = .{ .name = rest };
            try own.lines.appendSlice(arena, (try cellBy(ex.library.items, rest)).lines.items);
            try cells.?.append(arena, own);
        },
        .rect, .ring, .poly, .text, .place => {
            // A run that names no layout draws `TOP` in the default file.
            if (cells == null) {
                try run.layouts.append(arena, .{ .name = "layout.gds" });
                try run.layouts.items[0].cells.append(arena, .{ .name = "TOP" });
            }
            const into = run.layouts.items[run.layouts.items.len - 1].cells.items;
            try into[into.len - 1].lines.append(arena, line);
        },
    }
}

fn cellBy(cells: []const Cell, name: []const u8) !Cell {
    for (cells) |c| if (std.mem.eql(u8, c.name, name)) return c;
    return error.TestNoCell;
}

fn wordsOf(arena: Allocator, text: []const u8) ![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    var it = std.mem.tokenizeScalar(u8, text, ' ');
    while (it.next()) |w| try out.append(arena, w);
    return out.items;
}

/// `name`'s stream pair: as `layer/datatype`, or as one of `files` (the
/// run's decks) declares it.
fn pairOf(files: []const File, name: []const u8) ![2]u16 {
    if (std.mem.indexOfScalar(u8, name, '/')) |s| return .{ try std.fmt.parseInt(u16, name[0..s], 10), try std.fmt.parseInt(u16, name[s + 1 ..], 10) };
    for (files) |f| {
        var lines = std.mem.splitScalar(u8, f.text, '\n');
        while (lines.next()) |line| {
            var it = std.mem.tokenizeAny(u8, line, " =(,)");
            if (!std.mem.eql(u8, it.next() orelse continue, "layer")) continue;
            if (!std.mem.eql(u8, it.next() orelse continue, name)) continue;
            if (!std.mem.eql(u8, it.next() orelse continue, "gds")) continue;
            return .{ try std.fmt.parseInt(u16, it.next().?, 10), try std.fmt.parseInt(u16, it.next().?, 10) };
        }
    }
    std.debug.print("no deck of the run declares `{s}`\n", .{name});
    return error.TestNoLayer;
}

fn box(arena: Allocator, x0: i32, y0: i32, x1: i32, y1: i32) ![]const [2]i32 {
    return arena.dupe([2]i32, &.{ .{ x0, y0 }, .{ x1, y0 }, .{ x1, y1 }, .{ x0, y1 } });
}

/// `cell` as testgen writes it; its elements keep their order.
fn structureOf(arena: Allocator, files: []const File, cell: Cell) !gds.Structure {
    var polys: std.ArrayList(Rings) = .empty;
    var texts: std.ArrayList(Texts) = .empty;
    var refs: std.ArrayList(gds.Placement) = .empty;
    for (cell.lines.items) |line| {
        errdefer std.debug.print("{s}\n", .{line});
        const w = try wordsOf(arena, line);
        const named = w[0][0] == 't'; // `text` alone ends in a word
        const v = try arena.alloc(i32, w.len - 2 - @intFromBool(named));
        for (v, w[2..][0..v.len]) |*n, s| n.* = try std.fmt.parseInt(i32, s, 10);
        if (std.mem.eql(u8, w[0], "place")) {
            try refs.append(arena, .{ .cell = w[1], .at = .{ v[0], v[1] }, .quarter_turns = if (v.len > 2) @intCast(@divExact(v[2], 90)) else 0 });
            continue;
        }
        const l = try pairOf(files, w[1]);
        if (named) {
            try texts.append(arena, .{ l[0], l[1], v[0], v[1], w[4] });
        } else if (std.mem.eql(u8, w[0], "rect")) {
            const step: [4]i32 = if (v.len == 8) v[4..8].* else .{ 1, 1, 0, 0 };
            for (0..@intCast(step[1])) |row| for (0..@intCast(step[0])) |col| {
                const dx = step[2] * @as(i32, @intCast(col));
                const dy = step[3] * @as(i32, @intCast(row));
                try polys.append(arena, .{ l[0], l[1], try box(arena, v[0] + dx, v[1] + dy, v[2] + dx, v[3] + dy) });
            };
        } else if (std.mem.eql(u8, w[0], "ring")) {
            const k = v[4];
            const inner = [_][2]i32{ .{ v[0] + k, v[1] + k }, .{ v[0] + k, v[3] - k }, .{ v[2] - k, v[3] - k }, .{ v[2] - k, v[1] + k }, .{ v[0] + k, v[1] + k } };
            try polys.append(arena, .{ l[0], l[1], try std.mem.concat(arena, [2]i32, &.{ try box(arena, v[0], v[1], v[2], v[3]), &.{.{ v[0], v[1] }}, &inner }) });
        } else {
            const pts = try arena.alloc([2]i32, v.len / 2);
            for (pts, 0..) |*p, i| p.* = .{ v[2 * i], v[2 * i + 1] };
            try polys.append(arena, .{ l[0], l[1], pts });
        }
    }
    return .{ .name = cell.name, .polys = polys.items, .refs = refs.items, .texts = texts.items };
}

/// Writes `layout` into `dir`: its cells, after the library cells they
/// place, directly or not.
fn draw(arena: Allocator, dir: std.Io.Dir, files: []const File, library: []const Cell, layout: Layout) !void {
    var cells: std.ArrayList(Cell) = .empty;
    try cells.appendSlice(arena, layout.cells.items);
    // Grows while cells place cells not yet in it: at most the library.
    var at: usize = 0;
    while (at < cells.items.len) : (at += 1) for (cells.items[at].lines.items) |line| if (has(line, "place ")) {
        const name = (try wordsOf(arena, line))[1];
        for (cells.items) |c| {
            if (std.mem.eql(u8, c.name, name)) break;
        } else try cells.append(arena, try cellBy(library, name));
    };
    var out: std.ArrayList(gds.Structure) = .empty;
    for (cells.items) |c| try out.append(arena, try structureOf(arena, files, c));
    var bytes: std.ArrayList(u8) = .empty;
    try gds.writeLibrary(arena, out.items, &bytes);
    try dir.writeFile(io, .{ .sub_path = layout.name, .data = bytes.items });
}

/// The run's command (module doc), and the default deck it needs.
fn commandOf(arena: Allocator, run: *Run) ![]const []const u8 {
    if (run.argv) |argv| return argv;
    var k = run.want;
    while (k > 0) : (k -= 1) if (std.mem.eql(u8, run.section.blocks[k - 1].lang, "sh")) {
        const text = run.section.blocks[k - 1].text;
        const from = std.mem.lastIndexOf(u8, text, "gpurify ") orelse return error.TestNoCommand;
        return wordsOf(arena, std.mem.sliceTo(text[from + "gpurify ".len ..], '\n'));
    };
    k = run.want;
    while (k > 0) : (k -= 1) {
        const text = run.section.blocks[k - 1].text;
        if (has(text, "grid ") or has(text, "layer ") or std.mem.indexOf(u8, text, "\nlayer ") != null) break;
    } else return error.TestNoDeck;
    if (run.files.items.len == 0) try run.files.append(arena, .{ .name = "example.deck", .text = run.section.blocks[k - 1].text });
    return wordsOf(arena, "drc layout.gds --deck example.deck");
}

/// Makes `run` and holds its section's block to what it prints; false,
/// with what differs on stderr, when a line is not there in its order.
fn holds(ex: *const Example, run: *Run, environ: *const std.process.Environ.Map) !bool {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    errdefer std.debug.print("{s}: {s}, block {d}\n", .{ ex.path, run.section.heading, run.want });
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const argv = try commandOf(arena, run);
    for (run.files.items) |f| try tmp.dir.writeFile(io, .{ .sub_path = f.name, .data = f.text });
    for (run.layouts.items) |l| try draw(arena, tmp.dir, run.files.items, ex.library.items, l);
    _, const report, const said = try main.runUnder(arena, tmp.dir, environ, argv);
    const printed = try std.mem.concat(arena, u8, &.{ report, said });
    var want = std.mem.splitScalar(u8, run.section.blocks[run.want].text, '\n');
    var got = std.mem.splitScalar(u8, printed, '\n');
    while (want.next()) |line| {
        if (trim(line).len == 0 or std.mem.eql(u8, trim(line), "...")) continue;
        while (got.next()) |g| {
            if (std.mem.eql(u8, g, line)) break;
        } else {
            std.debug.print("{s}: {s}, block {d}: not printed, or not in this order:\n{s}\nthe run printed:\n", .{ ex.path, run.section.heading, run.want, line });
            var all = std.mem.splitScalar(u8, printed, '\n');
            while (all.next()) |g| if (!std.mem.endsWith(u8, g, "found 0 violations")) std.debug.print("  {s}\n", .{g});
            return false;
        }
    }
    return true;
}

/// The files under docs/`sub` ending in `end`, by path from there, sorted.
fn filesUnder(arena: Allocator, root: std.Io.Dir, sub: []const u8, end: []const u8) ![]const []const u8 {
    var dir = try root.openDir(io, sub, .{ .iterate = true });
    defer dir.close(io);
    var walk = try dir.walk(arena);
    defer walk.deinit();
    var out: std.ArrayList([]const u8) = .empty;
    while (try walk.next(io)) |e| if (e.kind == .file and std.mem.endsWith(u8, e.path, end)) try out.append(arena, try arena.dupe(u8, e.path));
    std.mem.sort([]const u8, out.items, {}, struct {
        fn less(_: void, a: []const u8, b: []const u8) bool {
            return std.mem.lessThan(u8, a, b);
        }
    }.less);
    return out.items;
}

/// Every example run that needs ngspice, or every other; at least `least`.
fn runAll(ngspice: bool, least: u32) !void {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var root = try std.Io.Dir.cwd().openDir(io, paths.root, .{});
    defer root.close(io);
    const environ = if (ngspice) try testing.environ.createMap(arena) else std.process.Environ.Map.init(arena);
    var ran: u32 = 0;
    var wrong: u32 = 0;
    for (try filesUnder(arena, root, "docs/examples", ".txt")) |path| {
        var ex = try readExample(arena, root, path);
        for (ex.runs.items) |*run| if (run.ngspice == ngspice) {
            ran += 1;
            if (!try holds(&ex, run, &environ)) wrong += 1;
        };
    }
    try testing.expect(ran >= least);
    try testing.expectEqual(0, wrong);
}

/// Whether `text` prints a finding on a shape or what an LVS mismatch lists.
fn printsLayout(text: []const u8) bool {
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |l| {
        if (has(trim(l), "lvs: mismatch, ")) return true;
        if (std.mem.indexOf(u8, l, " error ") == null and std.mem.indexOf(u8, l, " warning ") == null) continue;
        if (std.mem.indexOf(u8, l, " on ") != null and std.mem.indexOf(u8, l, "shape ") != null) return true;
    }
    return false;
}

/// Whether `text` shows what a run prints, a finding or not.
fn printsReport(text: []const u8) bool {
    const starts = [_][]const u8{ "violations: ", "summary:", "lvs: ", "pex: ", "drc: ", "erc: ", "error: ", "warning: " };
    const within = [_][]const u8{ ": ran, examined ", ": refused", ": skipped", " violations: " };
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |l| {
        for (starts) |s| if (has(trim(l), s)) return true;
        for (within) |h| if (std.mem.indexOf(u8, l, h) != null) return true;
    }
    return false;
}

// ---- tests ----

test "each example of the documentation prints the lines its page shows" {
    // Oracle: spec example: the page itself. The deck, the command and the
    // report are read from docs/src; only the layout, which the page
    // describes in words, is drawn from docs/examples.
    try runAll(false, 200);
}

/// Runs only with -Dcomparison-tests=true; a missing ngspice fails.
const simulated = struct {
    test "each simulated example of the documentation prints the lines its page shows" {
        // Oracle: spec example, as above, with the ngspice on PATH; without
        // one the run is refused and the page's lines are missing.
        try runAll(true, 1);
    }
};

test {
    if (paths.comparison_tests) _ = simulated;
}

test "every block of the documentation that shows a run is an example, or on the list of those not run" {
    // Oracle: the blocks themselves, listed from the pages, against the
    // examples' (section, block) pairs and unrun.tsv: each is in one of the
    // two, a finding on a shape or a mismatch always an example, and the
    // list names no other.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var root = try std.Io.Dir.cwd().openDir(io, paths.root, .{});
    defer root.close(io);
    var unrun: std.StringArrayHashMapUnmanaged(bool) = .empty;
    var rows = std.mem.splitScalar(u8, try readTree(arena, root, "docs/examples/unrun.tsv"), '\n');
    while (rows.next()) |row| if (row.len != 0 and row[0] != '#') {
        // The last column, why, is for the reader.
        const got = try unrun.getOrPut(arena, row[0 .. std.mem.lastIndexOfScalar(u8, row, '\t') orelse return error.TestUnrunRow]);
        if (got.found_existing) return error.TestUnrunRowTwice;
        got.value_ptr.* = false;
    };
    var blocks: u32 = 0;
    var wrong: u32 = 0;
    for (try filesUnder(arena, root, "docs/src", ".md")) |page| {
        const path = try std.fmt.allocPrint(arena, "{s}.txt", .{page[0 .. page.len - ".md".len]});
        const ex: ?Example = if (root.access(io, try std.fmt.allocPrint(arena, "docs/examples/{s}", .{path}), .{})) |_| try readExample(arena, root, path) else |_| null;
        for (try pageOf(arena, root, page)) |s| for (s.blocks, 0..) |b, k| {
            if (std.mem.eql(u8, b.lang, "sh") or !printsReport(b.text)) continue;
            blocks += 1;
            const run = if (ex) |x| for (x.runs.items) |r| {
                if (r.want == k and std.mem.eql(u8, r.section.heading, s.heading)) break true;
            } else false else false;
            const row = try std.fmt.allocPrint(arena, "{s}\t{s}\t{d}", .{ page, s.heading, k });
            const listed = unrun.getPtr(row);
            if (listed) |l| l.* = true;
            if (run == (listed != null) or (!run and printsLayout(b.text))) {
                std.debug.print("{s}: {s}\n", .{ if (run) "run and listed" else "no example in docs/examples", row });
                wrong += 1;
            }
        };
    }
    for (unrun.keys(), unrun.values()) |row, seen| if (!seen) {
        std.debug.print("listed, and no block that shows a run: {s}\n", .{row});
        wrong += 1;
    };
    try testing.expect(blocks > 300);
    try testing.expectEqual(0, wrong);
}
