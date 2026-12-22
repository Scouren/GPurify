//! Why a deck was refused, as data: located parse diagnostics or the first
//! contradiction between statements, and their `file:line:col` rendering.
//! In: byte spans into the deck text. Out: `Diagnostic` rows, rendered once
//! at the end. Ported from crates/ingest/src/deck/{mod.rs (`DeckError`),
//! parse.rs (`Diagnostic`, `locate`, `render`)}.
//!
//! Contents:
//! - `pub const Error`, `pub const Diag`, `pub const Diagnostic`, `pub const Code`,
//!   `Code.title(c: Code) []const u8`
//! - `pub fn locate(d: *Diagnostic, source: []const u8) void`
//! - `pub fn render(w: *std.Io.Writer, file: []const u8, diagnostics: []const Diagnostic) std.Io.Writer.Error!void`

const std = @import("std");

/// Why a deck was rejected; `Diag` carries the detail.
pub const Error = error{
    /// The text did not parse: `Diag.diagnostics` holds every error found,
    /// at most 50, in source order of detection.
    Invalid,
    /// Statements that parse alone but contradict each other:
    /// `Diag.malformed` says which.
    Malformed,
    OutOfMemory,
};

/// The detail of a refusal, allocated in the caller's arena.
pub const Diag = struct {
    diagnostics: []const Diagnostic = &.{},
    malformed: []const u8 = "",
};

/// The stable code of a deck error in the measure language, `include` or
/// `hierarchy` (docs/src/reference/deck/measure.md, include.md): never
/// renumbered or reused; tests pin the code, not the message. The thousands
/// digit is the deck reader (3), the hundreds the statement family: 0
/// `fill`, 1 the measure language, 2 `include`, 3 `hierarchy`. `none`: a
/// diagnostic from before the codes, rendered as it always was.
pub const Code = enum(u16) {
    none = 0,
    E3001 = 3001,
    E3002 = 3002,
    E3003 = 3003,
    E3004 = 3004,
    E3005 = 3005,
    E3006 = 3006,
    E3007 = 3007,
    E3008 = 3008,
    E3009 = 3009,
    E3101 = 3101,
    E3102 = 3102,
    E3103 = 3103,
    E3104 = 3104,
    E3105 = 3105,
    E3106 = 3106,
    E3107 = 3107,
    E3108 = 3108,
    E3109 = 3109,
    E3110 = 3110,
    E3111 = 3111,
    E3112 = 3112,
    E3201 = 3201,
    E3202 = 3202,
    E3203 = 3203,
    E3204 = 3204,
    E3301 = 3301,
    E3302 = 3302,
    E3303 = 3303,
    E3401 = 3401,
    E3402 = 3402,
    E3403 = 3403,
    E3404 = 3404,
    E3405 = 3405,
    E3501 = 3501,
    E3502 = 3502,
    E3503 = 3503,
    E3504 = 3504,
    E3601 = 3601,
    E3602 = 3602,
    E3603 = 3603,
    E3604 = 3604,
    E3701 = 3701,
    E3702 = 3702,
    E3901 = 3901,
    E3902 = 3902,
    E3903 = 3903,
    E3904 = 3904,
    E3905 = 3905,
    E3906 = 3906,
    E3907 = 3907,

    /// What the code means, one line; the message adds the particulars.
    pub fn title(c: Code) []const u8 {
        return switch (c) {
            .none => "",
            .E3001 => "a `fill` length out of its range",
            .E3002 => "a `fill` density target out of its range",
            .E3003 => "`fill` sizes that do not strictly decrease",
            .E3004 => "a `keep_by` layer not on the line's `avoid` list, or given twice",
            .E3005 => "a timing-aware `fill` key without the key it needs",
            .E3006 => "timing-aware `fill` in a deck without the stack its coupling estimate reads",
            .E3007 => "a malformed `masks` list, or a mask key without the other",
            .E3008 => "a grounded `fill` key without the keys it needs, or a tie its squares cannot hold",
            .E3009 => "grounded `fill` in a deck with no via that joins the fill to another conductor",
            .E3101 => "unknown name in an expression",
            .E3102 => "the two sides have different dimensions",
            .E3103 => "a number where a condition is needed",
            .E3104 => "a condition where a number is needed",
            .E3105 => "a unit the measure language does not read",
            .E3106 => "unknown function, or the wrong number of arguments",
            .E3107 => "`require` is not one comparison",
            .E3108 => "unknown measure source, or its layers or modifier",
            .E3109 => "a column the source cannot measure here",
            .E3110 => "a `measure` rule part is missing or given twice",
            .E3111 => "a quantity past the dimensions the language carries",
            .E3112 => "an expression nested or sized past its bound",
            .E3201 => "an included file that cannot be read",
            .E3202 => "an include cycle",
            .E3203 => "includes nested past their bound",
            .E3204 => "a malformed include statement",
            .E3301 => "a hierarchy statement naming no rule of the deck",
            .E3302 => "a hierarchy control stated twice",
            .E3303 => "a malformed hierarchy statement",
            .E3401 => "a recipe entry naming no rule of the deck",
            .E3402 => "a recipe, or a recipe entry, stated twice",
            .E3403 => "a malformed recipe statement",
            .E3404 => "a run selecting a recipe the deck does not state",
            .E3405 => "an early run over a rule two class recipes name",
            .E3501 => "a layer map that cannot be read, or is not one",
            .E3502 => "a layer name or GDS pair given two different ways",
            .E3503 => "a layer neither declared nor in the deck's layer maps",
            .E3504 => "a malformed layermap statement",
            .E3601 => "extraction reading a layer selected by net",
            .E3602 => "a selection by net on a layer that carries no net",
            .E3603 => "a touching selection reading a layer selected by net",
            .E3604 => "a supply selection in a deck with no `lvs supply` names",
            .E3701 => "a malformed pattern statement",
            .E3702 => "a pattern named twice",
            .E3901 => "a property program reading a layer or terminal its device does not",
            .E3902 => "properties of a program that refer to each other in a cycle",
            .E3903 => "a property program dividing by a constant zero",
            .E3904 => "an unknown property macro, or the wrong number of layers for it",
            .E3905 => "a malformed property program, or a name given twice",
            .E3906 => "a geometry function given the wrong kind of argument",
            .E3907 => "a property of a type no device states, or replacing a fixed measure of another dimension",
        };
    }
};

/// One error, located in the deck text.
pub const Diagnostic = struct {
    /// What is wrong, prefixed with the rule id when inside a rule.
    message: []const u8,
    /// The code, for the errors that carry one.
    code: Code = .none,
    /// The file the span is in when it is not the deck file itself (an
    /// included file), as the `include` statement names it; empty for the
    /// deck file.
    file: []const u8 = "",
    /// 1-based line of `start`.
    line: u32 = 0,
    /// 1-based column of `start`, counted in code points, not bytes.
    col: u32 = 0,
    /// The source line, for the caret display.
    text: []const u8 = "",
    /// Byte offset of the offending text's start.
    start: u32,
    /// Byte offset just past its end.
    end: u32,
};

/// Fills line, column and line text from the span.
pub fn locate(d: *Diagnostic, source: []const u8) void {
    const start: usize = d.start;
    const line_start = if (std.mem.lastIndexOfScalar(u8, source[0..start], '\n')) |at| at + 1 else 0;
    const line_end = if (std.mem.indexOfScalarPos(u8, source, start, '\n')) |at| at else source.len;
    d.line = @intCast(std.mem.count(u8, source[0..line_start], "\n") + 1);
    d.col = @intCast(codePoints(source[line_start..start]) + 1);
    d.text = std.mem.trimEnd(u8, source[line_start..line_end], "\r");
}

/// `file:line:col: message`, the line, and a caret under the span, per
/// diagnostic, without a trailing newline; `file` is the diagnostic's own
/// file when it is in an included one, and a coded diagnostic's message
/// follows its code (`E3102: `).
pub fn render(w: *std.Io.Writer, file: []const u8, diagnostics: []const Diagnostic) std.Io.Writer.Error!void {
    for (diagnostics, 0..) |d, i| {
        const room = @max(d.text.len -| (d.col - 1), 1);
        const width = std.math.clamp(d.end -| d.start, 1, room);
        if (i > 0) try w.writeByte('\n');
        const where = if (d.file.len > 0) d.file else file;
        if (d.code == .none) {
            try w.print("{s}:{d}:{d}: {s}\n{s}\n", .{ where, d.line, d.col, d.message, d.text });
        } else {
            try w.print("{s}:{d}:{d}: {t}: {s}\n{s}\n", .{ where, d.line, d.col, d.code, d.message, d.text });
        }
        try w.splatByteAll(' ', d.col - 1);
        try w.splatByteAll('^', width);
    }
}

// ---- private ----

fn codePoints(bytes: []const u8) usize {
    var n: usize = 0;
    for (bytes) |b| n += @intFromBool(b & 0xC0 != 0x80);
    return n;
}
