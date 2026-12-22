//! What a statement the reader did not run could have changed. Ruby may
//! have run it: every variable and global it could assign, and every
//! layer or string it could change in place, by any of its names, reads
//! as refused from here on (E3807), so no later rule uses the value from
//! before. A name a kept block or a method body sets stays refused for
//! good: Ruby may run that body at any later line. A word that lets Ruby
//! change anything (`eval`, `load`, `send`, `alias`) ends the reading.
//!
//! A layer mentioned in unread text counts as unchanged only where every
//! use of it is one KLayout's DSL defines to leave its receiver alone:
//! a method of `pure`, an operator, or an argument of either. In: token
//! ranges. Out: the `Reader`'s names. Cites
//! docs/src/reference/deck/klayout.md (What a refusal takes with it).
//!
//! Contents:
//! - `pub const Scope`
//! - `pub fn spoil(r: *Reader, toks: *const Tokens, span: Span, scope: Scope) Allocator.Error!void`
//! - `pub fn strings(r: *Reader, toks: *const Tokens, span: Span) Allocator.Error!void`
//! - `pub fn unrun(r: *Reader, toks: *const Tokens, span: Span, scope: Scope) Allocator.Error!void`
//! - `pub fn within(toks: *const Tokens, span: Span, o: blocks.Open, outer: Scope) Scope`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const lex = @import("lex.zig");
const Tokens = lex.Tokens;
const Span = lex.Span;
const blocks = @import("blocks.zig");
const state = @import("state.zig");
const Reader = state.Reader;
const Value = state.Value;

/// Where a statement stands: whether the script's own variables are in
/// its reach, and whether Ruby may run it at any later line.
pub const Scope = struct { locals: bool = true, held: bool = false };

/// Methods of a layer, number or string that change nothing they are
/// called on or given (KLayout 0.30.12, `_drc_layer.rb`).
const pure = [_][]const u8{
    "abs",             "and",                "andnot",                    "area",                "area_ratio",        "bbox",                    "bbox_aspect_ratio",
    "bbox_height",     "bbox_max",           "bbox_min",                  "bbox_width",          "ceil",              "centers",                 "class",
    "corners",         "count",              "covering",                  "downcase",            "drc",               "dup",                     "edge_pairs?",
    "edges",           "edges?",             "empty?",                    "enc",                 "enclosed",          "enclosing",               "end_segments",
    "end_with?",       "evaluated",          "extended",                  "extended_in",         "extended_out",      "extent_refs",             "extents",
    "first_edges",     "floor",              "hier_count",                "holes",               "hulls",             "in",                      "in_and_out",
    "include?",        "inside",             "inside_outside_part",       "inside_part",         "inspect",           "interacting",             "intersections",
    "is_a?",           "is_box?",            "is_clean?",                 "is_deep?",            "is_empty?",         "is_merged?",              "is_raw?",
    "is_strict?",      "iso",                "isolated",                  "join",                "length",            "merged",                  "micron",
    "middle",          "minmax_count",       "mm",                        "moved",               "nets",              "nil?",                    "nm",
    "non_rectangles",  "non_rectilinear",    "non_squares",               "not",                 "not_covering",      "not_in",                  "not_inside",
    "not_interacting", "not_outside",        "not_overlapping",           "notch",               "odd_polygons",      "ongrid",                  "or",
    "output",          "outside",            "outside_part",              "overlap",             "overlapping",       "perimeter",               "polygons",
    "polygons?",       "pull_inside",        "pull_interacting",          "pull_overlapping",    "rectangles",        "rectilinear",             "relative_height",
    "respond_to?",     "rotated",            "round",                     "rounded_corners",     "scaled",            "second_edges",            "selected_if",
    "sep",             "separation",         "sized",                     "smoothed",            "snapped",           "space",                   "split",
    "split_covering",  "split_if",           "split_inside",              "split_interacting",   "split_outside",     "split_overlapping",       "squares",
    "start_segments",  "start_with?",        "strip",                     "texts",               "texts?",            "texts_not",               "to_f",
    "to_i",            "to_s",               "transformed",               "um",                  "upcase",            "width",                   "with_angle",
    "with_area",       "with_area_ratio",    "with_bbox_aspect_ratio",    "with_bbox_height",    "with_bbox_max",     "with_bbox_min",           "with_bbox_width",
    "with_density",    "with_distance",      "with_holes",                "with_length",         "with_perimeter",    "with_relative_height",    "without_angle",
    "without_area",    "without_area_ratio", "without_bbox_aspect_ratio", "without_bbox_height", "without_bbox_max",  "without_bbox_min",        "without_bbox_width",
    "without_density", "without_distance",   "without_holes",             "without_length",      "without_perimeter", "without_relative_height", "xor",
};

/// Methods that leave a string alone and a layer not.
const string_pure = [_][]const u8{ "size", "chars", "gsub", "sub", "tr", "match", "scan", "to_sym" };

/// Operators that change neither side.
const operators = [_][]const u8{ "+", "-", "*", "/", "&", "|", "^", "==", "!=", "<", ">", "<=", ">=", "=~", "!~", "%", "..", "..." };

const assigns = [_][]const u8{ "=", "||=", "&&=", "+=", "-=", "*=", "/=", "|=", "&=", "**=", "<<=", ">>=", "%=", "^=" };

/// Words after which nothing the reader holds is known: each lets Ruby run
/// text, or change a method or name, that the script does not show.
const unknowable = [_][]const u8{
    "eval", "instance_eval", "class_eval", "module_eval", "instance_exec", "class_exec", "module_exec", "binding", "instance_variable_set", "global_transform",
};
/// The same, called on no object of its own.
const unknowable_calls = [_][]const u8{
    "load", "require", "require_relative", "send", "public_send", "__send__", "alias", "alias_method", "undef", "undef_method", "remove_method", "prepend", "refine", "using", "extend", "trace_var", "set_trace_func",
};
/// Ruby's own libraries, which a `require` may name.
const libraries = [_][]const u8{ "json", "logger", "time", "date", "fileutils", "set", "csv", "yaml", "pathname", "optparse", "ostruct", "tempfile", "tmpdir", "etc", "open3", "erb", "English", "securerandom", "digest", "socket", "forwardable" };

/// Methods that run the block they are given before they return.
const immediate = [_][]const u8{ "each", "each_with_index", "each_pair", "each_key", "each_value", "map", "collect", "select", "reject", "times", "upto", "downto", "step", "inject", "sum", "find", "tap" };

/// The DRC engine's own variables: assigning one changes what later calls do.
const engine = [_][]const u8{ "@dbu", "@dbu_read", "@def_layout", "@def_cell", "@def_path", "@def_source", "@layout_sources", "@deep", "@output_layers", "@netter", "@max_area_ratio", "@sparse_array_limit" };

const Spoiler = struct {
    r: *Reader,
    toks: *const Tokens,
    span: Span,

    fn isPunct(s: *const Spoiler, k: u32, t: []const u8) bool {
        return k >= s.span.start and k < s.span.end and s.toks.tags.items[k] == .punct and eql(s.toks.text(k), t);
    }

    fn run(s: *Spoiler, outer: Scope) Allocator.Error!void {
        const r = s.r;
        const toks = s.toks;
        var scope = outer;
        // The open braces: whether each one's text is held.
        var braces: std.ArrayList(bool) = .empty;
        var k = s.span.start;
        while (k < s.span.end) : (k += 1) {
            if (r.stopped) return;
            const t = toks.text(k);
            switch (toks.tags.items[k]) {
                .interp, .literal => try interpolated(r, t, scope),
                .ivar => if (among(t, &engine) and (isAssign(toks, k + 1, s.span.end) or !s.harmless(k))) return r.stop(t),
                .global => try s.name(k, scope),
                .punct => {
                    if (eql(t, "{")) {
                        try braces.append(r.arena, scope.held);
                        scope.held = scope.held or !among(blocks.callee(toks, s.span.start, k), &immediate);
                    } else if (eql(t, "}")) {
                        scope.held = braces.pop() orelse scope.held;
                    } else if (eql(t, "=")) {
                        try s.several(k, scope);
                    } else if (eql(t, "=>") and !s.inBrackets(k)) {
                        // `rescue => e`, `value => pattern`.
                        try s.every(k + 1, scope);
                    } else if (eql(t, "->")) scope.held = true;
                },
                .word => {
                    if (try s.keyword(k, &scope)) return;
                    try s.name(k, scope);
                },
                .symbol, .number, .string, .dstring, .newline, .soft, .bad => {},
            }
        }
    }

    /// A word that changes how the rest reads; true when the reading ends.
    fn keyword(s: *Spoiler, k: u32, scope: *Scope) Allocator.Error!bool {
        const r = s.r;
        const t = s.toks.text(k);
        const dotted = blocks.afterDot(s.toks, s.span.start, k);
        const own = !dotted or among(s.toks.text(k -| 2), &.{ "self", "Kernel" });
        if (among(t, &unknowable) or (own and among(t, &unknowable_calls) and !s.library(k))) {
            try r.stop(t);
            return true;
        }
        // `dbu 0.005`, `self.dbu = 0.005`; `dbu = 0.005` sets a variable.
        const set = isAssign(s.toks, k + 1, s.span.end);
        if (own and eql(t, "dbu") and (if (dotted) set or s.isPunct(k + 1, "(") else !set and !s.atEnd(k + 1))) r.units_lost = true;
        if (dotted) return false;
        if (eql(t, "def")) {
            var n = k + 1;
            while (s.isPunct(n + 1, ".")) n += 2;
            if (n < s.span.end) try r.redefined.put(r.arena, s.toks.text(n), {});
        }
        if (eql(t, "define_method") or eql(t, "define_singleton_method")) {
            const n = if (s.isPunct(k + 1, "(")) k + 2 else k + 1;
            if (n >= s.span.end or s.toks.tags.items[n] != .symbol) {
                try r.stop(t);
                return true;
            }
            try r.redefined.put(r.arena, s.toks.text(n)[1..], {});
        }
        if (among(t, &.{ "def", "class", "module" })) scope.* = .{ .locals = false, .held = true };
        if (eql(t, "do") and !s.loops(k)) scope.held = scope.held or !among(blocks.callee(s.toks, s.span.start, k), &immediate);
        const loop = eql(s.toks.text(s.span.start), "for");
        if (eql(t, "in") and !loop) try s.every(k + 1, scope.*);
        if (eql(t, "for")) {
            var n = k + 1;
            while (n < s.span.end and !eql(s.toks.text(n), "in")) : (n += 1) try s.reassigned(n, scope.*);
        }
        return false;
    }

    /// Whether the statement ends at `k`, or an operator that reads does.
    fn atEnd(s: *const Spoiler, k: u32) bool {
        if (k >= s.span.end) return true;
        const tag = s.toks.tags.items[k];
        const t = s.toks.text(k);
        if (tag == .soft or tag == .newline) return true;
        if (tag == .word) return among(t, &.{ "if", "unless", "and", "or", "then", "do" });
        return tag == .punct and !eql(t, "(") and !isAssign(s.toks, k, s.span.end);
    }

    /// Whether the `do` at `k` is a loop's own.
    fn loops(s: *const Spoiler, k: u32) bool {
        for (s.span.start..k) |j| {
            if (s.toks.tags.items[j] == .word and among(s.toks.text(@intCast(j)), &.{ "while", "until", "for" })) return true;
        }
        return false;
    }

    /// Whether the `require` at `k` names one of Ruby's own libraries.
    fn library(s: *const Spoiler, k: u32) bool {
        if (!eql(s.toks.text(k), "require")) return false;
        const n = if (s.isPunct(k + 1, "(")) k + 2 else k + 1;
        if (n >= s.span.end) return false;
        const tag = s.toks.tags.items[n];
        return (tag == .string or tag == .dstring) and among(s.toks.text(n), &libraries);
    }

    /// Whether the token at `k` lies inside brackets the span opened.
    fn inBrackets(s: *const Spoiler, k: u32) bool {
        var depth: i32 = 0;
        for (s.span.start..k) |j| {
            if (s.toks.tags.items[j] != .punct) continue;
            const t = s.toks.text(@intCast(j));
            if (t.len != 1) continue;
            if (std.mem.indexOfScalar(u8, "([{", t[0]) != null) depth += 1;
            if (std.mem.indexOfScalar(u8, ")]}", t[0]) != null) depth -= 1;
        }
        return depth > 0;
    }

    /// `a, *b, (c, d) = x`: with a comma or `*` before the `=` at `k`, every name back
    /// to the statement's start is assigned.
    fn several(s: *Spoiler, k: u32, scope: Scope) Allocator.Error!void {
        var start = k;
        var many = false;
        while (start > s.span.start) : (start -= 1) {
            const j = start - 1;
            const tag = s.toks.tags.items[j];
            if (tag == .soft or (tag == .word and among(s.toks.text(j), &.{ "do", "then", "else" })) or s.isPunct(j, "{")) break;
            if (s.isPunct(j, ",") or s.isPunct(j, "*")) many = true;
        }
        if (many) for (start..k) |j| try s.reassigned(@intCast(j), scope);
    }

    /// Every name from `k` to the end of the statement, reassigned: a pattern.
    fn every(s: *Spoiler, k: u32, scope: Scope) Allocator.Error!void {
        for (k..@max(k, s.span.end)) |j| try s.reassigned(@intCast(j), scope);
    }

    fn reassigned(s: *Spoiler, k: u32, scope: Scope) Allocator.Error!void {
        const tag = s.toks.tags.items[k];
        if ((tag != .word and tag != .global) or blocks.afterDot(s.toks, s.span.start, k)) return;
        return s.refuse(k, scope);
    }

    /// The name at `k` now reads as refused; for good when `scope` holds it.
    fn refuse(s: *Spoiler, k: u32, scope: Scope) Allocator.Error!void {
        const r = s.r;
        const t = s.toks.text(k);
        const global = s.toks.tags.items[k] == .global;
        if (!global and !scope.locals) return;
        const key = if (global) t[1..] else t;
        const names = if (global) &r.globals else &r.vars;
        // Ruby may not have run this either: the name may still hold what it held.
        if (names.get(key)) |old| switch (old) {
            .layer, .split, .pairs, .string => {
                const got = try r.was.getOrPutValue(r.arena, t, .empty);
                try got.value_ptr.append(r.arena, old);
            },
            .refused => |n| if (!eql(n, t)) if (r.was.get(n)) |held| {
                const got = try r.was.getOrPutValue(r.arena, t, .empty);
                try got.value_ptr.appendSlice(r.arena, held.items);
            },
            else => {},
        };
        try names.put(r.arena, key, .{ .refused = t });
        if (scope.held) try (if (global) &r.held_globals else &r.held_vars).put(r.arena, key, {});
    }

    /// The name at `k`: assigned, changed in place, or only read.
    fn name(s: *Spoiler, k: u32, scope: Scope) Allocator.Error!void {
        const r = s.r;
        if (blocks.afterDot(s.toks, s.span.start, k)) return;
        if (isAssign(s.toks, k + 1, s.span.end)) return s.refuse(k, scope);
        const t = s.toks.text(k);
        const global = s.toks.tags.items[k] == .global;
        if (!global and !scope.locals) return;
        const old = (if (global) r.globals.get(t[1..]) else r.vars.get(t)) orelse {
            // A global a body reaches: another line may set it before Ruby runs the body.
            if (global and scope.held and !s.harmless(k)) try s.refuse(k, scope);
            return;
        };
        switch (old) {
            .layer, .split, .pairs, .string, .refused => {},
            .nil, .boolean, .number, .range, .word, .angle, .source, .ruby => {
                if (scope.held and !s.harmless(k)) try s.refuse(k, scope);
                return;
            },
        }
        if (s.harmless(k) or (old == .string and s.isPunct(k + 1, ".") and k + 2 < s.span.end and among(s.toks.text(k + 2), &string_pure))) return;
        if (old != .refused) {
            try r.spoilValue(old);
        } else if (r.was.get(old.refused)) |held| {
            for (held.items) |v| try r.spoilValue(v);
        }
        try s.refuse(k, scope);
    }

    /// Whether the use of a name at `k` leaves what it holds as it was, and
    /// hands it to nothing that could change it later.
    fn harmless(s: *const Spoiler, k: u32) bool {
        const toks = s.toks;
        const n = k + 1;
        if (s.isPunct(n, ".") or s.isPunct(n, "&.")) {
            if (n + 1 >= s.span.end or toks.tags.items[n + 1] != .word) return false;
            return s.pureCall(n + 1) and !isAssign(toks, n + 2, s.span.end);
        }
        if (s.isPunct(n, "[") or s.isPunct(n, "<<") or s.isPunct(n, "::")) return false;
        for (operators) |o| if (s.isPunct(n, o)) return !s.r.redefined.contains(o);
        if (k == s.span.start) return n == s.span.end;
        // A condition on the name's truth: `if a && b`.
        const tests = [_][]const u8{ "if", "unless", "elsif", "while", "until", "and", "or", "not", "&&", "||", "!" };
        if (among(toks.text(s.span.start), tests[0..5]) and among(toks.text(k - 1), &tests) and (n == s.span.end or among(toks.text(n), &.{ "and", "or", "&&", "||", "then" }))) return true;
        // The right side of an operator between two values.
        for (operators) |o| if (s.isPunct(k - 1, o)) {
            if (s.r.redefined.contains(o) or k - 1 == s.span.start) return false;
            const before = toks.text(k - 2);
            return toks.tags.items[k - 2] != .punct or among(before, &.{ ")", "]", "}" });
        };
        // An argument alone between its commas.
        if (!(s.isPunct(k - 1, "(") or s.isPunct(k - 1, ","))) return false;
        if (!(s.isPunct(n, ")") or s.isPunct(n, ","))) return false;
        const j = blocks.opening(toks, s.span.start, k) orelse return false;
        if (!s.isPunct(j, "(") or j == s.span.start or toks.tags.items[j - 1] != .word) return false;
        if (blocks.afterDot(toks, s.span.start, j - 1)) return s.pureCall(j - 1);
        const callee = toks.text(j - 1);
        if (s.r.redefined.contains(callee)) return s.spares(callee, s.position(j, k) orelse return false);
        return among(callee, &state.control) or among(callee, &.{ "connect", "connect_global", "soft_connect" });
    }

    /// Which argument the name at `k` is of the call whose `(` is at `open`;
    /// null after a splat, which may be any number of them.
    fn position(s: *const Spoiler, open_at: u32, k: u32) ?u32 {
        var depth: u32 = 0;
        var n: u32 = 0;
        for (open_at + 1..k) |i| {
            const j: u32 = @intCast(i);
            if (s.toks.tags.items[j] != .punct) continue;
            const t = s.toks.text(j);
            if (among(t, &.{ "(", "[", "{" })) depth += 1;
            if (among(t, &.{ ")", "]", "}" })) depth -= 1;
            if (depth > 0) continue;
            if (eql(t, ",")) n += 1;
            if (among(t, &.{ "*", "**" }) and among(s.toks.text(j - 1), &.{ "(", "," })) return null;
        }
        return n;
    }

    /// Whether the script's one function `name` leaves its argument `n` as
    /// it was and keeps no hold of it: every use of the parameter in its
    /// body reads it, or gives the parameter another value, which is the
    /// function's own business.
    fn spares(s: *const Spoiler, name_: []const u8, n: u32) bool {
        const toks = s.toks;
        var at: ?u32 = null;
        for (toks.tags.items, 0..) |tag, i| {
            const k: u32 = @intCast(i);
            const t = toks.text(k);
            // `define_method(:name)`: another body of it.
            if (tag == .symbol and eql(t[1..], name_)) return false;
            if (tag != .word or !eql(t, name_) or k == 0 or !eql(toks.text(k - 1), "def")) continue;
            if (at != null) return false;
            at = k;
        }
        const def = at orelse return false;
        const end = blocks.closing(toks, def - 1) orelse return false;
        const param = blocks.parameter(toks, def, n) orelse return false;
        var line = param + 1;
        for (param + 1..end) |i| {
            const k: u32 = @intCast(i);
            const t = toks.text(k);
            switch (toks.tags.items[k]) {
                .newline, .soft => line = k + 1,
                .interp, .literal => if (std.mem.indexOf(u8, t, toks.text(param)) != null) return false,
                .word => {
                    // `super` hands every parameter on.
                    if (eql(t, "super")) return false;
                    if (!eql(t, toks.text(param)) or blocks.afterDot(toks, param, k)) continue;
                    if (eql(toks.text(k + 1), "=")) continue;
                    if (!eql(toks.text(k + 1), ".") and !among(toks.text(k - 1), &.{ "(", "," })) return false;
                    const body: Spoiler = .{ .r = s.r, .toks = toks, .span = .{ .start = line, .end = end } };
                    // A call of a function is not followed further.
                    if (!body.reads(k)) return false;
                },
                else => {},
            }
        }
        return true;
    }

    /// Whether the use at `k` calls a method that reads, or is an argument of one.
    fn reads(s: *const Spoiler, k: u32) bool {
        if (s.isPunct(k + 1, ".")) return s.toks.tags.items[k + 2] == .word and s.pureCall(k + 2) and !isAssign(s.toks, k + 3, s.span.end);
        if (!(s.isPunct(k + 1, ")") or s.isPunct(k + 1, ","))) return false;
        const j = blocks.opening(s.toks, s.span.start, k) orelse return false;
        return s.isPunct(j, "(") and j > s.span.start and blocks.afterDot(s.toks, s.span.start, j - 1) and s.pureCall(j - 1);
    }

    fn pureCall(s: *const Spoiler, k: u32) bool {
        const m = s.toks.text(k);
        return among(m, &pure) and !s.r.redefined.contains(m);
    }
};

/// Refuses every name `span` could have changed; the script may have run it.
pub fn spoil(r: *Reader, toks: *const Tokens, span: Span, scope: Scope) Allocator.Error!void {
    assert(span.end >= span.start);
    var s: Spoiler = .{ .r = r, .toks = toks, .span = span };
    return s.run(scope);
}

/// Spoils what the `#{...}` of a statement's strings could change: the
/// rest of the statement was read, their Ruby was not.
pub fn strings(r: *Reader, toks: *const Tokens, span: Span) Allocator.Error!void {
    for (span.start..span.end) |k| switch (toks.tags.items[k]) {
        .interp, .literal => try interpolated(r, toks.text(@intCast(k)), .{}),
        else => {},
    };
}

/// Notes the names a statement Ruby did not run assigns: Ruby makes them
/// variables all the same, `nil` until something sets them.
pub fn unrun(r: *Reader, toks: *const Tokens, span: Span, scope: Scope) Allocator.Error!void {
    assert(span.end >= span.start);
    if (!scope.locals or scope.held) return;
    var k = span.start;
    while (k + 1 < span.end) : (k += 1) {
        const t = toks.text(k);
        if (toks.tags.items[k] == .punct and eql(t, "{")) return;
        if (toks.tags.items[k] != .word) continue;
        for ([_][]const u8{ "def", "class", "module", "do" }) |w| if (eql(t, w)) return;
        const local = std.ascii.isLower(t[0]) or t[0] == '_';
        if (!local or blocks.afterDot(toks, span.start, k) or !isAssign(toks, k + 1, span.end) or r.vars.contains(t)) continue;
        try r.vars.put(r.arena, t, .nil);
    }
}

/// The scope of the lines a block `o` of `span`, itself in `outer`, holds.
pub fn within(toks: *const Tokens, span: Span, o: blocks.Open, outer: Scope) Scope {
    assert(o.at >= span.start and o.at < span.end);
    return switch (o.kind) {
        .branch, .run => outer,
        .scope => .{ .locals = false, .held = true },
        .block => .{ .locals = outer.locals, .held = outer.held or !among(blocks.callee(toks, span.start, o.at), &immediate) },
    };
}

// ---- private ----

fn eql(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}

fn among(t: []const u8, list: []const []const u8) bool {
    for (list) |x| if (eql(t, x)) return true;
    return false;
}

fn isAssign(toks: *const Tokens, k: u32, end: u32) bool {
    return k < end and toks.tags.items[k] == .punct and among(toks.text(k), &assigns);
}

/// Spoils what the `#{...}`s of `text` could change. One that only names a
/// variable reads it.
fn interpolated(r: *Reader, text: []const u8, scope: Scope) Allocator.Error!void {
    var at: usize = 0;
    var turns: usize = 0;
    while (std.mem.indexOfPos(u8, text, at, "#{")) |open| : (turns += 1) {
        assert(turns <= text.len);
        var depth: u32 = 1;
        var k = open + 2;
        while (k < text.len) : (k += 1) {
            if (text[k] == '{') depth += 1;
            if (text[k] == '}') depth -= 1;
            if (depth == 0) break;
        }
        at = k;
        var toks: Tokens = .{};
        try lex.lex(r.arena, text[open + 2 .. k], &toks);
        const n = toks.len();
        // One name and the newline after it.
        if (n > 2) try spoil(r, &toks, .{ .start = 0, .end = n }, scope);
    }
}
