//! A KLayout DRC or LVS script → program rows. The script is Ruby; this
//! reads the part of it that is the DSL's call chains: assignments of
//! layers and numbers to variables, `if`/`elsif`/`else`/`unless` blocks
//! over the `$` globals `-rd name=value` sets, postfix conditions, and
//! statements whose chain ends in `output`. A Ruby construct around them
//! (`def`, `class`, a block, a loop) is refused with every line up to its
//! `end` (E3820); a condition the reader cannot evaluate refuses both its
//! branches (E3822); run control is noted (N3851). In: the script and
//! the files its `# %include` lines name (include.zig), and the `-rd`
//! values. Out: rows appended to a `Program`. Cites
//! docs/src/reference/deck/klayout.md.
//!
//! Contents:
//! - `pub const Options`, `pub const Mode`
//! - `pub fn read(arena: Allocator, files: []const File, prog: *Program, options: Options) Allocator.Error!?[]const u8`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const program = @import("../program.zig");
const Program = program.Program;
const Code = @import("../code.zig").Code;
const Dec = @import("../../deck/units.zig").Dec;
const num = @import("../lower/num.zig");
const File = @import("../lines.zig").File;
const include = @import("include.zig");
const lex = @import("lex.zig");
const Tokens = lex.Tokens;
const Span = lex.Span;
const state = @import("state.zig");
const Reader = state.Reader;
const Value = state.Value;
const Fail = state.Fail;
const Eval = @import("eval.zig").Eval;

pub const Mode = state.Mode;

/// What the caller gives the reader beyond the text.
pub const Options = struct {
    mode: Mode,
    /// Database units per micrometre unless the script says `dbu`.
    precision: Dec,
    /// `name=value` pairs: the globals `$name` as KLayout's `-rd` sets them, strings.
    defines: []const []const u8 = &.{},
};

const max_depth = 64;

/// The statement words that open a block closed by `end`.
const openers = [_][]const u8{ "if", "unless", "while", "until", "case", "def", "class", "module", "begin", "for" };

/// One open block: an `if` (its branch taken so far, the one being read)
/// or a construct skipped whole.
const Frame = struct { file: u16, line: u32, skip: bool, outer: bool, taken: bool, on: bool };

const Runner = struct {
    r: *Reader,
    toks: *const Tokens,
    frames: [max_depth]Frame = undefined,
    depth: u32 = 0,

    fn on(run: *const Runner) bool {
        return run.depth == 0 or run.frames[run.depth - 1].on;
    }

    fn word(run: *const Runner, at: u32, w: []const u8) bool {
        return run.toks.tags.items[at] == .word and std.mem.eql(u8, run.toks.text(at), w);
    }

    fn statement(run: *Runner, span: Span) Allocator.Error!void {
        const r = run.r;
        assert(span.end > span.start);
        r.line = run.toks.lines.items[span.start];
        r.file = run.toks.files.items[span.start];
        r.last_drawn = null;
        const head = run.toks.text(span.start);
        const is_word = run.toks.tags.items[span.start] == .word;
        if (is_word and std.mem.eql(u8, head, "end")) {
            if (run.depth == 0) return r.note("an `end` with no block", .E3802);
            run.depth -= 1;
            return;
        }
        if (is_word and (std.mem.eql(u8, head, "elsif") or std.mem.eql(u8, head, "else"))) {
            if (run.depth == 0) return r.note("`elsif` or `else` with no `if`", .E3802);
            const f = &run.frames[run.depth - 1];
            if (f.skip or !f.outer or f.taken) {
                f.on = false;
                return;
            }
            const yes = if (std.mem.eql(u8, head, "else")) true else try run.condition(.{ .start = span.start + 1, .end = span.end }, false) orelse blk: {
                // Unreadable: this branch and every later one go unread.
                f.taken = true;
                break :blk false;
            };
            f.on = yes;
            f.taken = f.taken or yes;
            return;
        }
        const block = is_word and isOpener(head);
        const opens = block or run.hasDo(span);
        // `if c then x end` on one line opens nothing.
        const closed = opens and run.word(span.end - 1, "end");
        if (opens and !closed) {
            if (run.depth == max_depth) return r.note("blocks nested deeper than 64", .E3812);
            const outer = run.on();
            var f: Frame = .{ .file = r.file, .line = r.line, .skip = true, .outer = outer, .taken = true, .on = false };
            if (outer and block and (std.mem.eql(u8, head, "if") or std.mem.eql(u8, head, "unless"))) {
                const negate = std.mem.eql(u8, head, "unless");
                if (try run.condition(.{ .start = span.start + 1, .end = span.end }, negate)) |yes| {
                    f = .{ .file = r.file, .line = r.line, .skip = false, .outer = true, .taken = yes, .on = yes };
                }
            } else if (outer) {
                try r.note(try std.fmt.allocPrint(r.arena, "`{s}` and its lines up to `end`", .{try run.label(span)}), .E3820);
            }
            run.frames[run.depth] = f;
            run.depth += 1;
            return;
        }
        if (!run.on()) return;
        if (closed) return r.note(try std.fmt.allocPrint(r.arena, "`{s}` on one line", .{try run.label(span)}), .E3820);
        // `x if c` / `x unless c`: the condition first.
        var depth: i32 = 0;
        var k = span.start;
        while (k < span.end) : (k += 1) {
            const t = run.toks.text(k);
            if (run.toks.tags.items[k] == .punct) {
                if (std.mem.indexOfAny(u8, t, "([{") != null and t.len == 1) depth += 1;
                if (std.mem.indexOfAny(u8, t, ")]}") != null and t.len == 1) depth -= 1;
            }
            if (depth == 0 and k > span.start and (run.word(k, "if") or run.word(k, "unless"))) {
                const yes = try run.condition(.{ .start = k + 1, .end = span.end }, run.word(k, "unless")) orelse return;
                if (!yes) return;
                return run.simple(.{ .start = span.start, .end = k });
            }
        }
        return run.simple(span);
    }

    fn isOpener(head: []const u8) bool {
        for (openers) |o| if (std.mem.eql(u8, head, o)) return true;
        return false;
    }

    /// Whether the statement passes a `do ... end` block.
    fn hasDo(run: *const Runner, span: Span) bool {
        var k = span.start;
        while (k < span.end) : (k += 1) if (run.word(k, "do")) return true;
        return false;
    }

    /// The statement's first words, to name it.
    fn label(run: *const Runner, span: Span) Allocator.Error![]const u8 {
        var out: std.ArrayList(u8) = .empty;
        var k = span.start;
        while (k < span.end and out.items.len < 40) : (k += 1) {
            if (k > span.start and run.toks.tags.items[k] == .word and run.toks.tags.items[k - 1] == .word) try out.append(run.r.arena, ' ');
            const quoted = run.toks.tags.items[k] == .string or run.toks.tags.items[k] == .dstring or run.toks.tags.items[k] == .interp;
            if (quoted) try out.append(run.r.arena, '"');
            try out.appendSlice(run.r.arena, run.toks.text(k));
            if (quoted) try out.append(run.r.arena, '"');
        }
        if (k < span.end) try out.appendSlice(run.r.arena, " ...");
        return out.items;
    }

    /// A condition's truth, `then` ignored; null when it cannot be read
    /// (noted E3822 for the statement).
    fn condition(run: *Runner, span: Span, negate: bool) Allocator.Error!?bool {
        const r = run.r;
        var end = span.end;
        if (end > span.start and run.word(end - 1, "then")) end -= 1;
        var e: Eval = .{ .r = r, .toks = run.toks, .at = span.start, .end = end };
        const yes = blk: {
            if (span.start >= end) break :blk r.refuse("a condition with nothing in it", .{}, .E3822);
            const v = e.expression() catch |err| break :blk err;
            if (e.at != end) break :blk r.refuse("`{s}` in a condition", .{e.peek()}, .E3822);
            break :blk e.truthy(v);
        } catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.Refused => {
                try r.note(try std.fmt.allocPrint(r.arena, "the condition `{s}`: {s}", .{ try run.label(.{ .start = span.start, .end = end }), r.why.what }), .E3822);
                return null;
            },
        };
        return yes != negate;
    }

    /// A statement with no block: an assignment, run control or a chain.
    fn simple(run: *Runner, span: Span) Allocator.Error!void {
        const r = run.r;
        run.attempt(span) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.Refused => {
                try r.note(try std.fmt.allocPrint(r.arena, "`{s}`: {s}", .{ try run.label(span), r.why.what }), r.why.code);
                // A variable whose value was refused refuses what reads it.
                if (run.target(span)) |name| try r.vars.put(r.arena, name, .{ .refused = name });
                if (run.pair(span)) |p| for (p.names) |name| try r.vars.put(r.arena, name, .{ .refused = name });
            },
        };
    }

    /// The variable an assignment statement writes, if it is one.
    fn target(run: *const Runner, span: Span) ?[]const u8 {
        if (span.end - span.start < 3 or run.toks.tags.items[span.start] != .word) return null;
        const op = run.toks.text(span.start + 1);
        if (run.toks.tags.items[span.start + 1] != .punct) return null;
        if (!std.mem.eql(u8, op, "=") and !std.mem.eql(u8, op, "||=")) return null;
        return run.toks.text(span.start);
    }

    /// `a, b = x` or `(a, b) = x`: the two names and where `x` starts.
    fn pair(run: *const Runner, span: Span) ?struct { names: [2][]const u8, rhs: u32 } {
        const toks = run.toks;
        var k = span.start;
        const paren = toks.tags.items[k] == .punct and std.mem.eql(u8, toks.text(k), "(");
        if (paren) k += 1;
        if (k + 4 >= span.end) return null;
        if (toks.tags.items[k] != .word or !std.mem.eql(u8, toks.text(k + 1), ",") or toks.tags.items[k + 2] != .word) return null;
        var at = k + 3;
        if (paren) {
            if (!std.mem.eql(u8, toks.text(at), ")")) return null;
            at += 1;
        }
        if (at >= span.end or toks.tags.items[at] != .punct or !std.mem.eql(u8, toks.text(at), "=")) return null;
        return .{ .names = .{ toks.text(k), toks.text(k + 2) }, .rhs = at + 1 };
    }

    fn attempt(run: *Runner, span: Span) Fail!void {
        const r = run.r;
        const first = run.toks.text(span.start);
        const tag = run.toks.tags.items[span.start];
        if (tag == .word) for (state.control) |c| if (std.mem.eql(u8, first, c)) {
            return r.note(try std.fmt.allocPrint(r.arena, "`{s}`", .{try run.label(span)}), .N3851);
        };
        if (tag == .word and std.mem.eql(u8, first, "dbu")) return run.dbu(span);
        const two = span.end - span.start >= 3 and run.toks.tags.items[span.start + 1] == .punct;
        const op = if (two) run.toks.text(span.start + 1) else "";
        if (two and (tag == .word or tag == .global) and (std.mem.eql(u8, op, "=") or std.mem.eql(u8, op, "||="))) {
            const name = if (tag == .global) first[1..] else first;
            const map = if (tag == .global) &r.globals else &r.vars;
            if (std.mem.eql(u8, op, "||=")) if (map.get(name)) |old| if (old != .nil and !(old == .boolean and !old.boolean)) return;
            var e: Eval = .{ .r = r, .toks = run.toks, .at = span.start + 2, .end = span.end };
            const v = try e.expression();
            if (e.at != span.end) return r.refuse("`{s}` after an expression", .{e.peek()}, .E3802);
            return run.assign(map, name, tag == .word, v);
        }
        if (two and std.mem.endsWith(u8, op, "=") and op.len == 2 and std.mem.indexOfScalar(u8, "+-*/|&", op[0]) != null) return r.refuse("the compound assignment `{s}`", .{op}, .E3820);
        if (run.pair(span)) |p| {
            var e: Eval = .{ .r = r, .toks = run.toks, .at = p.rhs, .end = span.end };
            const v = try e.expression();
            if (e.at != span.end) return r.refuse("`{s}` after an expression", .{e.peek()}, .E3802);
            if (v != .split) return r.refuse("a multiple assignment of {s}", .{@tagName(v)}, .E3820);
            for (p.names, v.split) |name, l| try run.assign(&r.vars, name, true, .{ .layer = l });
            return;
        }
        if (tag == .word and span.end - span.start >= 2 and run.toks.tags.items[span.start + 1] == .punct and std.mem.eql(u8, run.toks.text(span.start + 1), ",")) return r.refuse("a multiple assignment", .{}, .E3820);
        var e: Eval = .{ .r = r, .toks = run.toks, .at = span.start, .end = span.end };
        const v = try e.expression();
        if (e.at != span.end) return r.refuse("`{s}` after an expression", .{e.peek()}, .E3802);
        switch (v) {
            .ruby => |what| return r.refuse("{s}", .{what}, .E3820),
            .refused => |name| return r.refuse("{s}, whose assignment is refused", .{name}, .E3807),
            .pairs => return r.note("a check with no output", .N3851),
            else => {},
        }
    }

    fn assign(run: *Runner, map: *std.StringHashMapUnmanaged(Value), name: []const u8, local: bool, v: Value) Fail!void {
        const r = run.r;
        switch (v) {
            .ruby => |what| return r.refuse("{s}", .{what}, .E3820),
            .layer => |l| if (local) {
                const tags = r.prog.nodes.items(.tag);
                if (r.last_drawn) |d| if (d.node == l.node) {
                    // `m1 = input(68, 20)`: the drawn layer takes the variable's name.
                    const id = try r.fresh(name);
                    r.prog.stmts.items(.a)[d.row] = @backingInt(id);
                    r.prog.nodes.items(.a)[@backingInt(l.node)] = @backingInt(id);
                    return map.put(r.arena, name, v);
                };
                if (tags[@backingInt(l.node)] != .layer) {
                    const id = try r.fresh(name);
                    try r.prog.stmt(r.arena, .derived, r.where(), @backingInt(id), @backingInt(l.node));
                    return map.put(r.arena, name, .{ .layer = .{ .node = try r.layerNode(id), .edges = l.edges } });
                }
            },
            else => {},
        }
        assert(run.depth <= max_depth);
        return map.put(r.arena, name, v);
    }

    /// `dbu 0.001`: the database unit, as the precision.
    fn dbu(run: *Runner, span: Span) Fail!void {
        const r = run.r;
        var e: Eval = .{ .r = r, .toks = run.toks, .at = span.start + 1, .end = span.end };
        const v = try e.expression();
        if (v != .number or e.at != span.end) return r.refuse("dbu other than a number", .{}, .E3802);
        const p = reciprocal(v.number.d) orelse return r.refuse("dbu with no whole number of units per micrometre", .{}, .E3806);
        if (num.gridOf(p) == null) return r.refuse("dbu with no finite decimal grid", .{}, .E3806);
        r.precision = p;
        try r.prog.stmt(r.arena, .precision, r.where(), @backingInt(try r.prog.number(r.arena, p)), 0);
    }
};

/// Reads the script `files[0]` and what it includes into `prog`; or
/// answers the path of an included file to read first.
pub fn read(arena: Allocator, files: []const File, prog: *Program, options: Options) Allocator.Error!?[]const u8 {
    assert(num.gridOf(options.precision) != null);
    var toks: Tokens = .{};
    if (try include.gather(arena, files, prog, &toks)) |need| return need;
    const spans = try lex.statements(arena, &toks);
    var r: Reader = .{ .arena = arena, .prog = prog, .mode = options.mode, .file = 0, .precision = options.precision };
    for (options.defines) |d| {
        const eq = std.mem.indexOfScalar(u8, d, '=');
        const name = if (eq) |i| d[0..i] else d;
        const value = if (eq) |i| d[i + 1 ..] else "";
        try r.globals.put(arena, name, .{ .string = .{ .text = value, .interp = false } });
    }
    var run: Runner = .{ .r = &r, .toks = &toks };
    for (spans) |span| try run.statement(span);
    if (run.depth > 0) {
        r.line = run.frames[run.depth - 1].line;
        r.file = run.frames[run.depth - 1].file;
        try r.note("a block with no `end`", .E3802);
    }
    assert(run.depth == 0 or prog.stmts.len > 0);
    return null;
}

// ---- private ----

/// `1 / d` when it is a whole number.
fn reciprocal(d: Dec) ?Dec {
    if (d.m <= 0 or d.e > 0) return null;
    const scale = std.math.powi(i128, 10, @intCast(-d.e)) catch return null;
    if (@rem(scale, d.m) != 0) return null;
    return .{ .m = @divExact(scale, d.m), .e = 0 };
}

// ---- tests ----

test "dbu 0.001 is a precision of 1000 units per micrometre" {
    // Oracle: hand-derived: 1 / 0.001 = 1000 and 1 / 0.0005 = 2000; 0.003 has no whole reciprocal.
    try std.testing.expectEqual(@as(i128, 1000), reciprocal(.{ .m = 1, .e = -3 }).?.integer().?);
    try std.testing.expectEqual(@as(i128, 2000), reciprocal(.{ .m = 5, .e = -4 }).?.integer().?);
    try std.testing.expectEqual(null, reciprocal(.{ .m = 3, .e = -3 }));
}
