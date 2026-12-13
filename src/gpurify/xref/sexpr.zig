//! KLayout's database text (`.l2n`, `.lvsdb`) → a tree. In: the file's
//! bytes. Out: a `Tree`, one row per node: a word or quoted string (an
//! atom), or a list, `head(...)` or `(...)` (head empty), its children
//! linked first-child, next-sibling. `#` starts a comment to the end of
//! the line. The reader (read.zig) walks it.
//!
//! Contents:
//! - `pub const none: u32`, `pub const max_depth`
//! - `pub const Tree = struct`, `Tree.children(t: *const Tree, node: u32) Children`, `Tree.len(t: *const Tree) u32`
//! - `pub const Children = struct`, `Children.next(c: *Children) ?u32`
//! - `pub const Error = error{ Malformed, OutOfMemory }`
//! - `pub fn parse(arena: Allocator, text: []const u8) Error!Tree`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;

/// No node.
pub const none: u32 = std.math.maxInt(u32);

/// The deepest nesting read; KLayout's own files nest five deep.
pub const max_depth = 64;

/// The nodes: row 0 is the file, a list with no head.
pub const Tree = struct {
    is_list: []const bool,
    /// An atom's text, unescaped; a list's head, empty for `(...)`.
    text: []const []const u8,
    first: []const u32,
    next: []const u32,

    pub fn len(t: *const Tree) u32 {
        return @intCast(t.text.len);
    }

    /// `node`'s children in order.
    pub fn children(t: *const Tree, node: u32) Children {
        assert(t.is_list[node]);
        return .{ .tree = t, .at = t.first[node] };
    }
};

/// A walk over one list's children.
pub const Children = struct {
    tree: *const Tree,
    at: u32,

    pub fn next(c: *Children) ?u32 {
        if (c.at == none) return null;
        const here = c.at;
        c.at = c.tree.next[here];
        return here;
    }
};

/// `Malformed`: an unbalanced parenthesis, an unclosed string, or nesting
/// past `max_depth`.
pub const Error = error{ Malformed, OutOfMemory };

/// Parses `text` whole.
pub fn parse(arena: Allocator, text: []const u8) Error!Tree {
    var is_list: std.ArrayList(bool) = .empty;
    var words: std.ArrayList([]const u8) = .empty;
    var first: std.ArrayList(u32) = .empty;
    var next: std.ArrayList(u32) = .empty;
    // Per open list: itself and its last child.
    var open: [max_depth][2]u32 = undefined;
    var depth: usize = 1;
    open[0] = .{ 0, none };
    try is_list.append(arena, true);
    try words.append(arena, "");
    try first.append(arena, none);
    try next.append(arena, none);
    var i: usize = 0;
    while (i < text.len) {
        const c = text[i];
        if (std.ascii.isWhitespace(c)) {
            i += 1;
            continue;
        }
        if (c == '#') {
            i = std.mem.findScalarPos(u8, text, i, '\n') orelse text.len;
            continue;
        }
        if (c == ')') {
            if (depth == 1) return error.Malformed;
            depth -= 1;
            i += 1;
            continue;
        }
        var word: []const u8 = "";
        var list = c == '(';
        if (c == '\'' or c == '"') {
            word, i = try quotedAt(arena, text, i);
        } else if (!list) {
            const start = i;
            while (i < text.len and !std.ascii.isWhitespace(text[i]) and std.mem.indexOfScalar(u8, "()'\"#", text[i]) == null) i += 1;
            word = text[start..i];
            list = i < text.len and text[i] == '(';
        }
        if (list) i += 1; // past `(`
        const node: u32 = @intCast(words.items.len);
        try is_list.append(arena, list);
        try words.append(arena, word);
        try first.append(arena, none);
        try next.append(arena, none);
        const parent = &open[depth - 1];
        if (parent[1] == none) first.items[parent[0]] = node else next.items[parent[1]] = node;
        parent[1] = node;
        if (list) {
            if (depth == max_depth) return error.Malformed;
            open[depth] = .{ node, none };
            depth += 1;
        }
    }
    if (depth != 1) return error.Malformed;
    assert(words.items.len == next.items.len);
    return .{ .is_list = is_list.items, .text = words.items, .first = first.items, .next = next.items };
}

// ---- private ----

/// The string opening at `text[at]`, unescaped, and the index past it.
fn quotedAt(arena: Allocator, text: []const u8, at: usize) Error!struct { []const u8, usize } {
    const quote = text[at];
    assert(quote == '\'' or quote == '"');
    var out: std.ArrayList(u8) = .empty;
    var i = at + 1;
    while (i < text.len) : (i += 1) {
        const c = text[i];
        if (c == quote) return .{ out.items, i + 1 };
        if (c == '\\') {
            i += 1;
            if (i == text.len) break;
        }
        try out.append(arena, text[i]);
    }
    return error.Malformed;
}

// ---- tests ----

test "a list, a word, a quoted string and an empty list read back as nodes" {
    // Oracle: a spec example of KLayout's notation, the tree worked by hand.
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const t = try parse(arena_state.allocator(), "# c\nnet(3 name('a\\'b') ())\n");
    var top = t.children(0);
    const net = top.next().?;
    try std.testing.expect(top.next() == null);
    try std.testing.expectEqualStrings("net", t.text[net]);
    var kids = t.children(net);
    try std.testing.expectEqualStrings("3", t.text[kids.next().?]);
    const name = kids.next().?;
    try std.testing.expectEqualStrings("a'b", t.text[t.first[name]]);
    const empty = kids.next().?;
    try std.testing.expect(t.is_list[empty] and t.first[empty] == none and t.text[empty].len == 0);
    try std.testing.expectError(error.Malformed, parse(arena_state.allocator(), "net(1"));
    try std.testing.expectError(error.Malformed, parse(arena_state.allocator(), "a)"));
}
