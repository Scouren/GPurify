//! Netlist text → tokens grouped into cards, each card tagged with the
//! dialect it is written in: comments dropped, `+` (SPICE) and trailing `\`
//! (Spectre) continuations folded into the card they continue, Spectre's
//! net-list parentheses read as separators, a quoted or braced expression
//! (`'a + b'`, `{a + b}`) one token, CDL's `$` extensions (`$[model]`,
//! `$SUB=net`, `$W=7u`, `$PINS`) kept as tokens where any other `$` starts
//! a comment, a CDL `*.` directive a card of its own, and `simulator
//! lang=spice|spectre` switching the dialect of the lines after it. Also
//! the token-level readers every card shares: the split of a card into
//! positional tokens and `name=value` pairs, terminal counts per device
//! family and Spectre's primitive masters. Ported from
//! crates/ingest/src/netlist.rs (`lex`, `strip_comment`, `split_params`,
//! `split_terminals`, `spectre_primitive`); the CDL directives follow
//! Calibre's and Dracula's CDL conventions (manuals not public), the `$`
//! comment ngspice's (manual §2.1: a `$` comment follows white space).
//!
//! Contents:
//! - `pub const Dialect`, `pub const Tok`, `pub const Cards`, `Cards.deinit(c: *Cards, gpa: Allocator) void`,
//!   `Cards.count(c: *const Cards) usize`, `Cards.card(c: *const Cards, k: usize) []const Tok`
//! - `pub const cdl_directives`
//! - `pub fn lex(gpa: Allocator, source: []const u8, file: u16, dialect: Dialect, diag: *Diagnostic) Error!Cards`
//! - `pub const Pair`, `pub const Split`, `pub fn splitParams(gpa: Allocator, card: []const Tok, diag: *Diagnostic) Error!Split`
//! - `pub fn splitTerminals(kind: DeviceKind, positional: []const Tok, head: Tok, diag: *Diagnostic) Error![2][]const Tok`
//! - `pub fn splitCallTerminals(kind: DeviceKind, positional: []const Tok, head: Tok, diag: *Diagnostic) Error![2][]const Tok`
//! - `pub fn spectrePrimitive(master: []const u8) ?DeviceKind`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const DeviceKind = @import("../deck/tables.zig").DeviceKind;
const netlist = @import("root.zig");
const Error = netlist.Error;
const Diagnostic = netlist.Diagnostic;

/// Which surface syntax a card is written in.
pub const Dialect = enum(u1) { spice, spectre };

/// One token, its 1-based line and the row of the file it is in.
pub const Tok = struct { text: []const u8, line: u32, file: u16 };

/// Tokens, a CSR column of card starts, and each card's dialect.
pub const Cards = struct {
    toks: std.ArrayList(Tok) = .empty,
    start: std.ArrayList(u32) = .empty,
    dialect: std.ArrayList(Dialect) = .empty,

    pub fn deinit(c: *Cards, gpa: Allocator) void {
        c.toks.deinit(gpa);
        c.start.deinit(gpa);
        c.dialect.deinit(gpa);
    }

    pub fn count(c: *const Cards) usize {
        assert(c.start.items.len == c.dialect.items.len + 1);
        return c.dialect.items.len;
    }

    pub fn card(c: *const Cards, k: usize) []const Tok {
        return c.toks.items[c.start.items[k]..c.start.items[k + 1]];
    }
};

/// The CDL `*.` lines read as cards; any other `*` line is a comment.
pub const cdl_directives = [_][]const u8{ "PININFO", "CONNECT", "EQUIV", "BIPOLAR", "RESI", "CAPA", "DIODE", "SCALE", "MEGA", "RESVAL", "CAPVAL", "DIOPERI", "DIOAREA", "EQUATION" };

/// One `name=value` of a card: `w=1u`, `w = 1u` and `w= 1u` alike.
pub const Pair = struct { key: Tok, value: Tok };

/// A card's tail as positional tokens then `name=value` pairs.
pub const Split = struct { head: []const Tok, pairs: []const Pair };

/// Lexes `source`, file row `file`, starting in `dialect`; tokens slice
/// into `source`. Refuses a `simulator` line naming anything but `lang`
/// and a quote or brace left open at the end of its line.
pub fn lex(gpa: Allocator, source: []const u8, file: u16, dialect: Dialect, diag: *Diagnostic) Error!Cards {
    var c: Cards = .{};
    errdefer c.deinit(gpa);
    var d = dialect;
    var fold_next = false;
    var lines = std.mem.splitScalar(u8, source, '\n');
    var line: u32 = 0;
    while (lines.next()) |raw_line| {
        line += 1;
        // `str::lines` drops a final empty line and a trailing `\r`.
        if (lines.index == null and raw_line.len == 0) break;
        const raw = std.mem.trimEnd(u8, raw_line, "\r");
        if (try simulatorLang(raw, line, diag)) |next| {
            d = next;
            fold_next = false;
            continue;
        }
        var rest = stripComment(raw, d);
        var continues = fold_next;
        fold_next = false;
        switch (d) {
            .spice => {
                const lead = std.mem.trimStart(u8, rest, &std.ascii.whitespace);
                if (lead.len > 0 and lead[0] == '+') {
                    rest = lead[1..];
                    continues = true;
                }
            },
            .spectre => {
                const trimmed = std.mem.trimEnd(u8, rest, &std.ascii.whitespace);
                if (trimmed.len > 0 and trimmed[trimmed.len - 1] == '\\') {
                    fold_next = true;
                    rest = trimmed[0 .. trimmed.len - 1];
                } else rest = trimmed;
            },
        }
        var first = true;
        var at: usize = 0;
        while (at < rest.len) {
            while (at < rest.len and isSeparator(rest[at], d)) at += 1;
            const begin = at;
            at = try tokenEnd(rest, at, d, line, diag);
            if (at == begin) continue;
            if (first and (!continues or c.start.items.len == 0)) {
                try c.start.append(gpa, @intCast(c.toks.items.len));
                try c.dialect.append(gpa, d);
            }
            first = false;
            try c.toks.append(gpa, .{ .text = rest[begin..at], .line = line, .file = file });
        }
    }
    try c.start.append(gpa, @intCast(c.toks.items.len));
    assert(c.start.items.len == c.dialect.items.len + 1);
    return c;
}

/// Splits a card's tail; a positional token after a parameter is refused,
/// never read as a terminal. `pairs` is allocated with `gpa` (an arena).
pub fn splitParams(gpa: Allocator, card: []const Tok, diag: *Diagnostic) Error!Split {
    const tail = card[1..];
    var at: usize = 0;
    while (at < tail.len and !startsPair(tail, at)) at += 1;
    var pairs: std.ArrayList(Pair) = .empty;
    var k = at;
    while (k < tail.len) {
        const t = tail[k];
        const eq = std.mem.indexOfScalar(u8, t.text, '=');
        if (eq) |e| {
            const key = t.text[0..e];
            if (key.len == 0) return failTok(diag, t, error.Unexpected);
            if (e + 1 < t.text.len) {
                try pairs.append(gpa, .{ .key = sub(t, key), .value = sub(t, t.text[e + 1 ..]) });
                k += 1;
            } else {
                // `w= 1u`
                if (k + 1 >= tail.len) return failTok(diag, t, error.Unexpected);
                try pairs.append(gpa, .{ .key = sub(t, key), .value = tail[k + 1] });
                k += 2;
            }
        } else if (k + 1 < tail.len and tail[k + 1].text.len > 0 and tail[k + 1].text[0] == '=') {
            // `w =1u` or `w = 1u`
            const eq_tok = tail[k + 1];
            if (eq_tok.text.len > 1) {
                try pairs.append(gpa, .{ .key = t, .value = sub(eq_tok, eq_tok.text[1..]) });
                k += 2;
            } else {
                if (k + 2 >= tail.len) return failTok(diag, eq_tok, error.Unexpected);
                try pairs.append(gpa, .{ .key = t, .value = tail[k + 2] });
                k += 3;
            }
        } else return failTok(diag, t, error.Unexpected);
    }
    return .{ .head = tail[0..at], .pairs = pairs.items };
}

/// A device card's positional tokens as its terminals and its model,
/// refusing a terminal count its family does not have.
pub fn splitTerminals(kind: DeviceKind, positional: []const Tok, head: Tok, diag: *Diagnostic) Error![2][]const Tok {
    const want: u32 = switch (kind) {
        .mos => 4,
        .bjt => 3,
        .resistor, .capacitor, .diode, .inductor => 2,
        // Never a card's kind: a black box's arity is its subcircuit's.
        .cell => std.math.maxInt(u32),
    };
    const got: u32 = @intCast(positional.len -| 1);
    // A `Q` card's substrate terminal is optional; nothing else is.
    if (!(got == want or (kind == .bjt and got == 4))) {
        diag.set(head.line, "{s}", .{head.text});
        diag.file = head.file;
        diag.got = got;
        diag.want = want;
        return error.TerminalCount;
    }
    return .{ positional[0 .. positional.len - 1], positional[positional.len - 1 ..] };
}

/// `splitTerminals` for a call of a deck model (an `X` card or a Spectre
/// instance): a resistor or capacitor may also name its body, a PDK
/// model's third pin (`r0 r1 b`, report id L15). A primitive `R` or `C`
/// card may not, since its third token is its value (card.zig reads the one
/// whose model takes none).
pub fn splitCallTerminals(kind: DeviceKind, positional: []const Tok, head: Tok, diag: *Diagnostic) Error![2][]const Tok {
    assert(positional.len > 0);
    const bodied = (kind == .resistor or kind == .capacitor) and positional.len == 4;
    if (!bodied) return splitTerminals(kind, positional, head, diag);
    assert(positional.len - 1 == 3);
    return .{ positional[0..3], positional[3..] };
}

/// The Spectre primitive masters this subset reads, case-sensitive.
pub fn spectrePrimitive(master: []const u8) ?DeviceKind {
    const table = [_]struct { DeviceKind, []const []const u8 }{
        .{ .resistor, &.{ "resistor", "res" } },
        .{ .capacitor, &.{ "capacitor", "cap" } },
        .{ .diode, &.{"diode"} },
        .{ .inductor, &.{"inductor"} },
        .{ .bjt, &.{ "bjt", "npn", "pnp", "vbic", "hicum", "mextram" } },
        .{ .mos, &.{ "mos", "nmos", "pmos", "mos0", "mos1", "mos2", "mos3", "mos9", "bsim1", "bsim2", "bsim3", "bsim3v3", "bsim4", "bsim4v5", "bsimsoi", "bsimcmg", "hisim", "hisim2", "hisimhv", "psp", "ekv" } },
    };
    for (table) |row| for (row[1]) |name| if (std.mem.eql(u8, name, master)) return row[0];
    return null;
}

// ---- private ----

fn failTok(diag: *Diagnostic, t: Tok, err: Error) Error {
    diag.set(t.line, "{s}", .{t.text});
    diag.file = t.file;
    return err;
}

/// `t` narrowed to `text`, a slice of it.
fn sub(t: Tok, text: []const u8) Tok {
    return .{ .text = text, .line = t.line, .file = t.file };
}

/// Whether a `name=value` pair starts at `tail[at]`.
fn startsPair(tail: []const Tok, at: usize) bool {
    if (std.mem.indexOfScalar(u8, tail[at].text, '=') != null) return true;
    return at + 1 < tail.len and tail[at + 1].text.len > 0 and tail[at + 1].text[0] == '=';
}

/// The new dialect a `simulator lang=...` line sets, or null for any
/// other line.
fn simulatorLang(raw: []const u8, line: u32, diag: *Diagnostic) Error!?Dialect {
    var words = std.mem.tokenizeAny(u8, raw, &std.ascii.whitespace);
    const head = words.next() orelse return null;
    if (!std.mem.eql(u8, head, "simulator")) return null;
    var lang: ?Dialect = null;
    while (words.next()) |w| {
        if (std.mem.startsWith(u8, w, "//")) break;
        if (std.mem.eql(u8, w, "lang=spice")) lang = .spice else if (std.mem.eql(u8, w, "lang=spectre")) lang = .spectre else {
            diag.set(line, "simulator {s}", .{w});
            return error.Unsupported;
        }
    }
    return lang orelse {
        diag.set(line, "simulator", .{});
        return error.Unexpected;
    };
}

/// A card's comment dropped; the text left to lex, maybe empty.
fn stripComment(raw: []const u8, dialect: Dialect) []const u8 {
    const lead = std.mem.trimStart(u8, raw, &std.ascii.whitespace);
    if (std.mem.startsWith(u8, lead, "*")) return if (directive(lead) != null) lead else "";
    if (dialect == .spectre and std.mem.startsWith(u8, lead, "//")) return "";
    return switch (dialect) {
        .spice => raw[0..spiceCommentAt(raw)],
        .spectre => if (std.mem.indexOf(u8, raw, "//")) |at| raw[0..at] else raw,
    };
}

/// Where a SPICE line's trailing comment starts: a `;` anywhere, or a `$`
/// that begins a word and is no CDL extension.
fn spiceCommentAt(raw: []const u8) usize {
    var quote: u8 = 0;
    for (raw, 0..) |ch, at| {
        if (quote != 0) {
            if (ch == quote) quote = 0;
            continue;
        }
        switch (ch) {
            '\'' => quote = '\'',
            '{' => quote = '}',
            ';' => return at,
            '$' => if ((at == 0 or std.ascii.isWhitespace(raw[at - 1])) and !cdlExtension(raw[at..])) return at,
            else => {},
        }
    }
    return raw.len;
}

/// `$[model]`, `$PINS`, or `$name=`: a CDL extension, not a comment.
fn cdlExtension(text: []const u8) bool {
    assert(text.len > 0 and text[0] == '$');
    if (text.len > 1 and text[1] == '[') return true;
    var at: usize = 1;
    while (at < text.len and (std.ascii.isAlphanumeric(text[at]) or text[at] == '_')) at += 1;
    if (at == 1) return false;
    if (std.ascii.eqlIgnoreCase(text[1..at], "PINS") and (at == text.len or std.ascii.isWhitespace(text[at]))) return true;
    return at < text.len and text[at] == '=';
}

/// The directive a `*.` line names, when it is one this reader reads.
fn directive(lead: []const u8) ?[]const u8 {
    if (!std.mem.startsWith(u8, lead, "*.")) return null;
    var at: usize = 2;
    while (at < lead.len and std.ascii.isAlphabetic(lead[at])) at += 1;
    const word = lead[2..at];
    for (cdl_directives) |d| if (std.ascii.eqlIgnoreCase(word, d)) return d;
    return null;
}

/// The end of the token starting at `at`: a quoted or braced run is kept
/// whole, and in Spectre a parenthesised value after `=`.
fn tokenEnd(rest: []const u8, from: usize, d: Dialect, line: u32, diag: *Diagnostic) Error!usize {
    var at = from;
    var close: u8 = 0;
    var depth: u32 = 0;
    while (at < rest.len) : (at += 1) {
        const ch = rest[at];
        if (close != 0) {
            if (close == ')' and ch == '(') depth += 1;
            if (ch == close) {
                if (close == ')' and depth > 0) {
                    depth -= 1;
                    continue;
                }
                close = 0;
            }
            continue;
        }
        if (ch == '\'' or ch == '"') {
            close = ch;
        } else if (ch == '{') {
            close = '}';
        } else if (d == .spectre and ch == '(' and at > from and rest[at - 1] == '=') {
            close = ')';
        } else if (isSeparator(ch, d)) break;
    }
    if (close != 0) {
        diag.set(line, "{s}", .{rest[from..]});
        return error.Unexpected;
    }
    return at;
}

/// Spectre's parentheses carry no information past the lexer.
fn isSeparator(c: u8, dialect: Dialect) bool {
    return std.ascii.isWhitespace(c) or (dialect == .spectre and (c == '(' or c == ')'));
}

// ---- tests ----

test "a quoted expression is one token, a CDL extension no comment, a plain $ one" {
    // Oracle: hand-split cards. ngspice's `$ ` comment, HSPICE's quoted
    // expressions, CDL's `$[model]`, `$W=`, and a `*.` directive card.
    const gpa = std.testing.allocator;
    var diag: Diagnostic = .{};
    var c = try lex(gpa, "*.PININFO A:I\nR1 A B 'r0 * 2' $[rpoly] $W=7u $ a comment\n+ l = 2u\n* plain comment\n", 3, .spice, &diag);
    defer c.deinit(gpa);
    try std.testing.expectEqual(2, c.count());
    const want = [_][]const []const u8{ &.{ "*.PININFO", "A:I" }, &.{ "R1", "A", "B", "'r0 * 2'", "$[rpoly]", "$W=7u", "l", "=", "2u" } };
    for (want, 0..) |w, k| {
        const got = c.card(k);
        try std.testing.expectEqual(w.len, got.len);
        for (w, got) |a, b| try std.testing.expectEqualStrings(a, b.text);
        for (got) |t| try std.testing.expectEqual(3, t.file);
    }
}

test "simulator lang switches the dialect of the lines after it" {
    // Oracle: Spectre's `simulator lang=` statement: the SPICE line after
    // it lexes with SPICE rules (no parentheses split, `$` comment), the
    // Spectre line after the switch back with Spectre's.
    const gpa = std.testing.allocator;
    var diag: Diagnostic = .{};
    var c = try lex(gpa, "simulator lang=spice\nM1 d g s b nch $ c\nsimulator lang=spectre\nM2 (d g s b) nch\n", 0, .spectre, &diag);
    defer c.deinit(gpa);
    try std.testing.expectEqualSlices(Dialect, &.{ .spice, .spectre }, c.dialect.items);
    try std.testing.expectEqual(6, c.card(0).len);
    try std.testing.expectEqual(6, c.card(1).len);
    try std.testing.expectError(error.Unsupported, lex(gpa, "simulator lang=spice insensitive=yes\n", 0, .spectre, &diag));
}
