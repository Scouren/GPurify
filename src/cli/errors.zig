//! An engine error → the lines the CLI prints on stderr: `error: ` and what
//! failed, then the fields of its `Diagnostic` that locate it. Ported from
//! src/cli/format.rs (`write_error`): a Zig error has no cause chain, so
//! the diagnostic's fields stand in for Rust's `caused by:` lines.
//!
//! Contents:
//! - `pub fn writeLoad(w: *std.Io.Writer, err: anyerror, d: *const gpurify.LoadDiagnostic) std.Io.Writer.Error!void`
//! - `pub fn writeRun(w: *std.Io.Writer, err: anyerror, d: *const gpurify.RunDiagnostic) std.Io.Writer.Error!void`
//! - `pub fn writeMemory(w: *std.Io.Writer, at: ?gpurify.RunStage) std.Io.Writer.Error!void`
//! - `pub fn writeExtract(w: *std.Io.Writer, err: anyerror, d: *const gpurify.ExtractDiagnostic) std.Io.Writer.Error!void`
//! - `pub fn writeSystem(w: *std.Io.Writer, err: anyerror, d: *const gpurify.system.Diagnostic) std.Io.Writer.Error!void`

const std = @import("std");
const Writer = std.Io.Writer;
const gpurify = @import("gpurify");

/// The most root cells a refusal names; the rest are counted.
const max_named_roots = 8;

/// A load failure: the input at fault, then its reader's detail.
pub fn writeLoad(w: *Writer, err: anyerror, d: *const gpurify.LoadDiagnostic) Writer.Error!void {
    if (err == error.OutOfMemory) return writeMemory(w, if (d.gds.deriving) .layers else .load);
    if (inSet(gpurify.top_cell.Error, err)) return writeTop(w, err, d);
    if (err == error.UnknownLayer and d.unknown.len > 0) return writeUnknown(w, d);
    try w.print("error: {t} {s}: {t}\n", .{ d.stage, d.path, err });
    if (err == error.Unreadable) return;
    switch (d.stage) {
        .layout => try w.print("  gds: {any}\n", .{d.gds}),
        .deck => {
            for (d.deck.deck.diagnostics) |m| try w.print("  line {d}:{d}: {s}\n", .{ m.line, m.col, m.message });
            if (d.deck.deck.malformed.len > 0) try w.print("  {s}\n", .{d.deck.deck.malformed});
            if (d.deck.deck.diagnostics.len == 0 and d.deck.deck.malformed.len == 0) try w.print("  rule: {any}\n", .{d.deck.rule});
        },
        .reference => {
            try w.print("  line {d}: {s}\n", .{ d.netlist.line, d.netlist.token() });
            if (d.netlist.has().len > 0) try w.print("  the deck has: {s}\n", .{d.netlist.has()});
        },
        .intent => try w.print("  {s}\n", .{d.intent.text()}),
        .currents => try w.print("  {s}\n", .{d.currents.text()}),
        .lefdef => try w.print("  {s} line {d}: {s}\n", .{ d.lefdef.file, d.lefdef.line, d.lefdef.message() }),
        .labels => try w.print("  line {d}{s}\n", .{ d.line, if (err == error.Unplaced) ": the label lies on no shape of its layer" else "" }),
        // The power, VCD and window tables are read as text; only
        // `Unreadable` stops them here.
        .power, .vcd, .windows => {},
    }
}

/// A run failure: loading, extracting, or the checks themselves.
pub fn writeRun(w: *Writer, err: anyerror, d: *const gpurify.RunDiagnostic) Writer.Error!void {
    if (err == error.OutOfMemory) return writeMemory(w, if (d.at == .load and d.load.gds.deriving) .layers else d.at);
    if (inSet(gpurify.LoadError, err)) return writeLoad(w, err, &d.load);
    if (inSet(gpurify.ExtractError, err)) return writeExtract(w, err, &d.extract);
    try w.print("error: checks: {t}\n", .{err});
}

/// A run out of memory and, where known, the stage it was in.
pub fn writeMemory(w: *Writer, at: ?gpurify.RunStage) Writer.Error!void {
    const stage = at orelse return w.writeAll("error: out of memory\n");
    try w.print("error: out of memory: {s}\n", .{switch (stage) {
        .load => "load",
        .layers => "layers",
        .nets => "nets",
        .drc => "DRC",
        .erc => "ERC",
        .lvs => "LVS",
        .pex => "PEX",
        .report => "report",
    }});
}

/// An extraction failure and the channel or geometry at fault.
pub fn writeExtract(w: *Writer, err: anyerror, d: *const gpurify.ExtractDiagnostic) Writer.Error!void {
    try w.print("error: extract: {t}\n", .{err});
    if (d.* != .none) try w.print("  {any}\n", .{d.*});
}

/// A system failure: the description itself, a die's or the netlist's load
/// or extraction (naming which), or dies that make no one assembly.
pub fn writeSystem(w: *Writer, err: anyerror, d: *const gpurify.system.Diagnostic) Writer.Error!void {
    if (err == error.OutOfMemory) return w.writeAll("error: out of memory\n");
    if (d.system.len > 0) return w.print("error: system: {t}\n  {s}\n", .{ err, d.system.text() });
    if (err == error.SeveralRoots) {
        // A die names its layout, not a cell of it: --top has no place here.
        try w.print("error: system: {s}: its layout has {d} top cells (", .{ d.what, d.load.top.roots.len });
        try writeNames(w, d.load.top.roots);
        return w.writeAll("); a die is one design and the system file names no cell, so give the die a layout file with one top cell\n");
    }
    if (inSet(gpurify.LoadError, err)) {
        try w.print("error: system: {s}\n", .{d.what});
        return writeLoad(w, err, &d.load);
    }
    if (inSet(gpurify.ExtractError, err)) {
        try w.print("error: system: {s}\n", .{d.what});
        return writeExtract(w, err, &d.extract);
    }
    try w.print("error: system: {t}\n", .{err});
    if (d.why.len > 0) try w.print("  {s}\n", .{d.why});
}

// ---- private ----

/// A layout drawing on layers its deck does not know: each pair, what is on
/// it and where, then the deck lines that would accept them.
fn writeUnknown(w: *Writer, d: *const gpurify.LoadDiagnostic) Writer.Error!void {
    const n = d.unknown.len;
    try w.print("error: layout {s} draws on {d} GDS layer{s} the deck neither declares nor ignores\n", .{ d.path, n, if (n == 1) "" else "s" });
    for (d.unknown) |row| {
        try w.print("  gds({d}, {d}): {d} shapes and {d} texts, in cell {s}", .{ row.stream[0], row.stream[1], row.shapes, row.texts, row.cell });
        if (row.cells > 1) try w.print(" and {d} more", .{row.cells - 1});
        try w.writeAll("\n");
    }
    try w.writeAll("No rule of the deck reads them. Declare each layer that carries a rule or a device; to drop one that carries neither, add to the deck:\n");
    for (d.unknown) |row| try w.print("  ignore gds({d}, {d})\n", .{ row.stream[0], row.stream[1] });
}

/// A layout whose checked cell is not one cell: the roots it has (at most
/// `max_named_roots` named), or the name that is no cell or no root.
fn writeTop(w: *Writer, err: anyerror, d: *const gpurify.LoadDiagnostic) Writer.Error!void {
    const t = &d.top;
    switch (err) {
        error.SeveralRoots => {
            std.debug.assert(t.roots.len > 1);
            try w.print("error: layout {s} has {d} top cells (", .{ d.path, t.roots.len });
            try writeNames(w, t.roots);
            try w.writeAll("); name the one to check with --top <cell>\n");
        },
        error.UnknownCell => try w.print("error: layout {s} has no cell named {s}\n", .{ d.path, t.cell }),
        error.NotARoot => try w.print("error: layout {s}: --top {s}: {s} places it, so it is no top cell; --cell {s} checks it alone\n", .{ d.path, t.cell, t.placed_by, t.cell }),
        else => unreachable, // writeLoad sends only top_cell.Error here, OutOfMemory before
    }
}

/// At most `max_named_roots` names, then how many more.
fn writeNames(w: *Writer, names: []const []const u8) Writer.Error!void {
    std.debug.assert(names.len > 1);
    const shown = names[0..@min(names.len, max_named_roots)];
    for (shown, 0..) |name, k| try w.print("{s}{s}", .{ if (k == 0) "" else ", ", name });
    if (names.len > shown.len) try w.print(" and {d} more", .{names.len - shown.len});
}

fn inSet(comptime E: type, err: anyerror) bool {
    inline for (@typeInfo(E).error_set.error_names.?) |name| if (err == @field(anyerror, name)) return true;
    return false;
}

// ---- tests ----

test "a load error names the input and the reader's detail" {
    // Oracle: construct-from-answer: a deck diagnostic at line 3, column 5
    // reads back as `line 3:5: <message>` under the deck's path.
    var buf: Writer.Allocating = .init(std.testing.allocator);
    defer buf.deinit();
    const Line = std.meta.Elem(@FieldType(@FieldType(@FieldType(gpurify.LoadDiagnostic, "deck"), "deck"), "diagnostics"));
    const lines = [_]Line{.{ .message = "unknown layer `m9`", .line = 3, .col = 5, .start = 0, .end = 0 }};
    var d: gpurify.LoadDiagnostic = .{ .stage = .deck, .path = "my.deck" };
    d.deck.deck.diagnostics = &lines;
    try writeRun(&buf.writer, error.Invalid, &.{ .load = d });
    try std.testing.expectEqualStrings("error: deck my.deck: Invalid\n  line 3:5: unknown layer `m9`\n", buf.written());
}
