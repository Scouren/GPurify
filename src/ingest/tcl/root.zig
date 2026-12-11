//! The Tcl surface the UPF and CPF readers share. In: an intent file, by
//! path or as bytes. Out: each command's words handed to the reader in
//! file order, a file the reader asks to include read in its place, and
//! every refusal as a coded diagnostic with its file and line. Codes are
//! one catalogue (`Code`): 1xx the Tcl surface, 2xx a command's shape,
//! 3xx what the words mean; never renumbered or reused. Cites Tcl(n)
//! rules 1-11 (lex.zig) and IEEE 1801-2015 6.1 (args.zig).
//!
//! Contents:
//! - `pub const Code = enum(u16)`, `pub fn errorOf(code: Code) Error`
//! - `pub const Where = struct { file: []const u8, line: u32 }`
//! - `pub fn fail(diag: *Diagnostic, code: Code, where: Where, comptime fmt: []const u8, args: anytype) Error`
//! - `pub fn millivolts(word: []const u8) ?f64`
//! - `pub const max_include_depth`, `pub const Input = union(enum)`
//! - `pub fn runScript(arena: Allocator, files: Files, vars: *Vars, input: Input, depth: u8, diag: *Diagnostic, reader: anytype) Error!void`
//! - `pub const Script`, `pub const Vars`, `pub const lex`, `pub const list` (lex.zig)
//! - `pub const Arity`, `pub const Args`, `pub const Bad`, `pub const parse` (args.zig)

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const intent = @import("../intent/root.zig");
const Error = intent.Error;
const Diagnostic = intent.Diagnostic;
const Files = intent.Files;
const lex_ = @import("lex.zig");
const args_ = @import("args.zig");

/// Every diagnostic the power-intent readers give, by number.
pub const Code = enum(u16) {
    /// A brace or quote that never closes.
    unbalanced = 101,
    /// `[...]`: a command's result, which the readers cannot compute.
    command_substitution = 102,
    /// `$name` of a variable no earlier `set` gave a literal.
    unset_variable = 103,
    /// A Tcl command that computes (`proc`, `if`, `foreach`, `set x`, ...).
    tcl_command = 104,
    /// Characters right after a closing brace or quote.
    extra_after_close = 105,
    /// A list value whose braces or quotes do not balance.
    bad_list = 106,
    /// A command outside the subset the reader lowers.
    unknown_command = 201,
    /// An option of a known command that the reader does not lower.
    unknown_option = 202,
    /// An option last on its command, with no value.
    missing_value = 203,
    /// A single-valued option or a flag given twice.
    repeated_option = 204,
    /// A required option left out.
    missing_option = 205,
    /// The wrong number of positional words.
    positional = 206,
    /// A value of the wrong form (a number, a keyword, a pair).
    bad_value = 207,
    /// A form of a known command that the reader reads but does not lower.
    not_lowered = 301,
    /// A reference to an object the file never declared.
    undeclared = 302,
    /// An object declared twice.
    redeclared = 303,
    /// Two statements that contradict.
    contradiction = 304,
    /// Files included deeper than `max_include_depth`.
    too_deep = 305,
    /// A power supply with no ON voltage stated anywhere.
    no_voltage = 306,
};

/// Where a diagnostic points.
pub const Where = struct { file: []const u8, line: u32 };

/// How deep `load_upf` and `include` may nest.
pub const max_include_depth = 16;

/// A file to run: by path under the readers' `Files`, or bytes with a name.
pub const Input = union(enum) {
    path: []const u8,
    bytes: struct { name: []const u8, text: []const u8 },
};

pub const Script = lex_.Script;
pub const Vars = lex_.Vars;
pub const lex = lex_.lex;
pub const list = lex_.list;
pub const Arity = args_.Arity;
pub const Args = args_.Args;
pub const Bad = args_.Bad;
pub const parse = args_.parse;

/// The intent error a code reads as: a refusal for what is read but not
/// lowered (or cannot be computed), malformed for everything else.
pub fn errorOf(code: Code) Error {
    return switch (code) {
        .command_substitution, .tcl_command, .unknown_command, .unknown_option, .not_lowered, .too_deep => error.Refused,
        .unbalanced, .unset_variable, .extra_after_close, .bad_list, .missing_value, .repeated_option, .missing_option, .positional, .bad_value, .undeclared, .redeclared, .contradiction, .no_voltage => error.Malformed,
    };
}

/// Sets `diag` to `file:line: E<code> <message>` and its code; returns
/// the code's error.
pub fn fail(diag: *Diagnostic, code: Code, where: Where, comptime fmt: []const u8, args: anytype) Error {
    diag.set("{s}:{d}: E{d} " ++ fmt, .{ where.file, where.line, @backingInt(code) } ++ args);
    diag.code = @backingInt(code);
    assert(diag.code != 0);
    return errorOf(code);
}

/// A voltage written in volts, as mV rounded once from the decimal (so
/// `1.001` is exactly 1001, where 1.001 * 1000 is 1000.9999999999999);
/// null unless a finite number.
pub fn millivolts(word: []const u8) ?f64 {
    var buf: [64]u8 = undefined;
    const scaled = std.mem.indexOfAny(u8, word, "eExXpP_") == null and word.len + 2 <= buf.len;
    const text = if (scaled) std.fmt.bufPrint(&buf, "{s}e3", .{word}) catch unreachable else word;
    const v = std.fmt.parseFloat(f64, text) catch return null;
    const mv = if (scaled) v else v * 1000.0;
    if (!std.math.isFinite(mv)) return null;
    assert(!std.math.isNan(mv));
    return mv;
}

/// Lexes `input` and hands each command's words to
/// `reader.command(words, where) Error!?[]const u8`, in order; a non-null
/// result is a file to include, relative to the including file's
/// directory, run in place at `depth + 1` (refused past
/// `max_include_depth`). `vars` is shared by every included file.
pub fn runScript(arena: Allocator, files: Files, vars: *Vars, input: Input, depth: u8, diag: *Diagnostic, reader: anytype) Error!void {
    assert(depth <= max_include_depth);
    const name, const text = switch (input) {
        .path => |p| .{ p, try files.read(arena, p, diag) },
        .bytes => |b| .{ b.name, b.text },
    };
    var script: Script = .{};
    var refusal: lex_.Refusal = .{};
    lex(arena, text, vars, &script, &refusal) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Refused => return fail(diag, refusal.code, .{ .file = name, .line = refusal.line }, "{s}", .{refusal.what}),
    };
    for (0..script.count()) |c| {
        const where: Where = .{ .file = name, .line = script.line.items[c] };
        const include = try reader.command(script.words(@intCast(c)), where) orelse continue;
        if (depth == max_include_depth) return fail(diag, .too_deep, where, "{s}: files nest deeper than {d}", .{ include, max_include_depth });
        const dir = if (input == .path) std.fs.path.dirname(name) else null;
        const path = if (dir == null or std.fs.path.isAbsolute(include)) include else try std.fs.path.join(arena, &.{ dir.?, include });
        try runScript(arena, files, vars, .{ .path = path }, depth + 1, diag, reader);
    }
}

// ---- tests ----

test {
    _ = lex_;
    _ = args_;
}

test "millivolts rounds once from the decimal" {
    // Oracle: spec example, the decimals written in mV by hand.
    try std.testing.expectEqual(@as(?f64, 1100), millivolts("1.1"));
    try std.testing.expectEqual(@as(?f64, 1001), millivolts("1.001"));
    try std.testing.expectEqual(@as(?f64, 4095), millivolts("4.095"));
    try std.testing.expectEqual(@as(?f64, 900), millivolts("0.9"));
    try std.testing.expectEqual(@as(?f64, 1800), millivolts("1.8e0"));
    try std.testing.expectEqual(@as(?f64, null), millivolts("inf"));
    try std.testing.expectEqual(@as(?f64, null), millivolts("high"));
}
