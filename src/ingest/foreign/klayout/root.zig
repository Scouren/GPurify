//! A KLayout DRC or LVS script → program rows. The script is Ruby; this
//! reads the part of it that is the DSL's call chains: assignments of
//! layers and numbers to variables, `if`/`elsif`/`else`/`unless` blocks
//! over the `$` globals `-rd name=value` sets, postfix conditions, and
//! statements whose chain ends in `output`. A Ruby construct around them
//! (`def`, `class`, a block, a loop) is refused with every line up to its
//! `end` (E3820); a condition the reader cannot evaluate refuses both its
//! branches (E3822); run control is noted (N3851). Whatever a statement
//! not run could have changed is refused from there on (taint.zig), so a
//! rule never takes a value the script no longer holds. In: the script and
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
const blocks = @import("blocks.zig");
const taint = @import("taint.zig");
const Scope = taint.Scope;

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

/// Whether Ruby runs a statement: yes, no, or the reader cannot tell.
const Live = enum { on, off, maybe };

/// One open block: an `if`, its branches chosen one after another, or a
/// construct refused whole. `live` is the state of the lines being read.
const Frame = struct {
    file: u16,
    line: u32,
    branch: bool,
    outer: Live,
    live: Live,
    /// A branch was taken; `unsure`: a condition could not be read, so any
    /// branch from it on may be.
    taken: bool = false,
    unsure: bool = false,
    scope: Scope,
};

/// Words that end the script where they stand.
const enders = [_][]const u8{ "exit", "exit!", "abort", "raise", "fail", "return", "throw" };

const Runner = struct {
    r: *Reader,
    toks: *const Tokens,
    frames: [max_depth]Frame = undefined,
    depth: u32 = 0,

    fn live(run: *const Runner) Live {
        return if (run.depth == 0) .on else run.frames[run.depth - 1].live;
    }

    fn scope(run: *const Runner) Scope {
        return if (run.depth == 0) .{} else run.frames[run.depth - 1].scope;
    }

    fn word(run: *const Runner, at: u32, w: []const u8) bool {
        return run.toks.tags.items[at] == .word and std.mem.eql(u8, run.toks.text(at), w);
    }

    fn statement(run: *Runner, span: Span) Allocator.Error!void {
        const r = run.r;
        assert(span.end > span.start);
        if (r.stopped) return;
        r.line = run.toks.lines.items[span.start];
        r.file = run.toks.files.items[span.start];
        r.last_drawn = null;
        if (run.word(span.start, "elsif") or run.word(span.start, "else")) return run.branch(span);
        const shape = try blocks.shape(r.arena, run.toks, span);
        if (run.word(span.start, "end") and span.end == span.start + 1) {
            if (run.depth == 0) return r.note("an `end` with no block", .E3802);
            run.depth -= 1;
            return;
        }
        const one = shape.opens.len == 1 and shape.closes == 0 and !shape.whole;
        if (one and shape.opens[0].at == span.start and shape.opens[0].kind == .branch) return run.open(span);
        if (shape.opens.len > 0 or shape.closes > 0 or shape.whole) return run.construct(span, shape);
        switch (run.live()) {
            .off => return taint.unrun(r, run.toks, span, run.scope()),
            .maybe => return taint.spoil(r, run.toks, span, run.scope()),
            .on => {},
        }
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
                const yes = try run.condition(.{ .start = k + 1, .end = span.end }, run.word(k, "unless")) orelse return taint.spoil(r, run.toks, span, .{});
                if (!yes) return taint.unrun(r, run.toks, span, .{});
                return run.simple(.{ .start = span.start, .end = k });
            }
        }
        return run.simple(span);
    }

    /// `if c` or `unless c`, its lines to follow.
    fn open(run: *Runner, span: Span) Allocator.Error!void {
        const r = run.r;
        const outer = run.live();
        var f: Frame = .{ .file = r.file, .line = r.line, .branch = true, .outer = outer, .live = outer, .scope = run.scope() };
        if (outer == .maybe) try taint.spoil(r, run.toks, span, f.scope);
        if (outer == .on) {
            if (try run.condition(.{ .start = span.start + 1, .end = span.end }, run.word(span.start, "unless"))) |yes| {
                f.live = if (yes) .on else .off;
                f.taken = yes;
            } else {
                f.live = .maybe;
                f.unsure = true;
                try taint.spoil(r, run.toks, span, f.scope);
            }
        }
        return run.push(f);
    }

    /// `elsif c` or `else`: the next branch of the open `if`.
    fn branch(run: *Runner, span: Span) Allocator.Error!void {
        const r = run.r;
        if (run.depth == 0) return r.note("`elsif` or `else` with no `if`", .E3802);
        const f = &run.frames[run.depth - 1];
        const last = run.word(span.start, "else");
        const rest: Span = .{ .start = span.start + 1, .end = span.end };
        if (f.branch and f.outer == .on) {
            if (f.taken) {
                f.live = .off;
            } else if (f.unsure) {
                f.live = .maybe;
            } else if (last) {
                f.live = .on;
            } else if (try run.condition(rest, false)) |yes| {
                f.live = if (yes) .on else .off;
                f.taken = yes;
                return;
            } else {
                // Unreadable: this branch and every later one may run.
                f.unsure = true;
                f.live = .maybe;
            }
        }
        if (last) return if (rest.end > rest.start) run.statement(rest) else {};
        if (f.live == .maybe) try taint.spoil(r, run.toks, span, f.scope);
    }

    /// A construct the reader does not read, whole on the line or with its
    /// lines to follow: named, and what it could change refused.
    fn construct(run: *Runner, span: Span, shape: blocks.Shape) Allocator.Error!void {
        const r = run.r;
        const now = run.live();
        const outer = run.scope();
        switch (now) {
            .off => try taint.unrun(r, run.toks, span, outer),
            .maybe => try taint.spoil(r, run.toks, span, outer),
            .on => {
                const how = if (shape.opens.len > 0) "`{s}` and its lines up to `end`" else if (shape.closes > 0) "`{s}`" else "`{s}` on one line";
                const text = try run.label(span);
                try r.note(try std.mem.replaceOwned(u8, r.arena, how, "{s}", text), .E3820);
                try taint.spoil(r, run.toks, span, outer);
            },
        }
        for (0..shape.closes) |_| {
            if (run.depth == 0) return r.note("an `end` with no block", .E3802);
            run.depth -= 1;
        }
        const live_now: Live = if (run.live() == .on) .maybe else run.live();
        for (shape.opens) |o| try run.push(.{
            .file = r.file,
            .line = r.line,
            .branch = false,
            .outer = run.live(),
            .live = live_now,
            .scope = taint.within(run.toks, span, o, run.scope()),
        });
    }

    fn push(run: *Runner, f: Frame) Allocator.Error!void {
        if (run.depth == max_depth) {
            // Which `end` closes what is lost, and every line after with it.
            try run.r.note("blocks nested deeper than 64: no line after it is read", .E3812);
            run.r.stopped = true;
            return;
        }
        run.frames[run.depth] = f;
        run.depth += 1;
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
                // Ruby runs it all the same: what it could change is refused.
                try taint.spoil(r, run.toks, span, .{});
                return run.ends(span, false);
            },
        };
        return taint.strings(r, run.toks, span);
    }

    /// `exit` or `raise` where Ruby runs it: no later line does.
    fn ends(run: *Runner, span: Span, said: bool) Allocator.Error!void {
        const r = run.r;
        for (enders) |w| if (run.word(span.start, w)) {
            if (!r.stopped and !said) try r.note(try std.fmt.allocPrint(r.arena, "`{s}`: the script ends here", .{w}), .N3851);
            r.stopped = true;
        };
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
        const two = span.end - span.start >= 3 and run.toks.tags.items[span.start + 1] == .punct;
        const op = if (two) run.toks.text(span.start + 1) else "";
        // `mode = 0.3` is a variable, whatever `mode(...)` does.
        const call = tag == .word and !std.mem.endsWith(u8, op, "=") and !std.mem.eql(u8, op, ",") and !r.vars.contains(first) and !r.redefined.contains(first);
        if (call) for (state.control) |c| if (std.mem.eql(u8, first, c)) {
            try r.note(try std.fmt.allocPrint(r.arena, "`{s}`", .{try run.label(span)}), .N3851);
            try taint.spoil(r, run.toks, span, .{});
            return run.ends(span, true);
        };
        if (call and std.mem.eql(u8, first, "dbu")) return run.dbu(span);
        if (two and (tag == .word or tag == .global) and (std.mem.eql(u8, op, "=") or std.mem.eql(u8, op, "||="))) {
            const name = if (tag == .global) first[1..] else first;
            const map = if (tag == .global) &r.globals else &r.vars;
            if (std.mem.eql(u8, op, "||=")) if (map.get(name)) |old| if (old != .nil and !(old == .boolean and !old.boolean)) return if (old == .refused) r.refuse("{s}, whose assignment is refused", .{old.refused}, .E3807) else {};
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
        const held = if (local) &r.held_vars else &r.held_globals;
        if (held.contains(name)) return r.refuse("{s}{s}, which a method or kept block the reader did not read may set at any line", .{ if (local) "" else "$", name }, .E3807);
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
    if (run.depth > 0 and !r.stopped) {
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
