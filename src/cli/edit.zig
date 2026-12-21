//! `gpurify fill` and `gpurify enhance` (catalog FLOW-007, FLOW-009): the
//! edited layout written to its output in the input's format, and what was
//! added on stderr. In: the parsed inputs and the edit. Out: the file, one
//! `wrote` line, or one error line and `error.Reported`.
//!
//! Contents:
//! - `pub const Error = error{ Reported, OutOfMemory, WriteFailed }`
//! - `pub fn write(gpa, io, dir, arena, inputs, edit, output, threads, err) Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const gpurify = @import("gpurify");
const args = @import("args.zig");
const errors = @import("errors.zig");

/// `Reported`: the error line is written.
pub const Error = error{ Reported, OutOfMemory, WriteFailed };

/// `fill` or `enhance`: the edited layout written to `output`, and what was
/// added, on stderr (stdout carries the report).
pub fn write(gpa: Allocator, io: std.Io, dir: std.Io.Dir, arena: Allocator, inputs: gpurify.Inputs, edit: args.Edit, output: []const u8, threads: u16, err: *Writer) Error!void {
    const decks = &gpurify.pdks.decks;
    var note: []const u8 = undefined;
    const bytes = switch (edit) {
        .fill => blk: {
            var filled: std.ArrayList(gpurify.fill.Filled) = .empty;
            var diag: gpurify.fill.Diagnostic = .{};
            const bytes = gpurify.fill.fillGds(gpa, arena, io, dir, inputs, decks, .{ .threads = threads }, &filled, &diag) catch |e| {
                if (e == error.OutOfMemory) return error.OutOfMemory;
                if (e == error.NotRectilinear or e == error.NoDensityRule or e == error.TooManySites) {
                    fail(err, "fill {s}: layer {s}: {t}", .{ diag.fill, diag.layer, e });
                } else if (isExtractError(e)) {
                    try errors.writeExtract(err, e, &diag.extract);
                } else try errors.writeLoad(err, e, &diag.load);
                return error.Reported;
            };
            var total: u64 = 0;
            for (filled.items) |f| total += f.squares.len;
            note = try std.fmt.allocPrint(arena, "{d} fill squares", .{total});
            for (filled.items) |f| for (f.coupling) |c| {
                note = try std.fmt.allocPrint(arena, "{s}; {s}: {d:.6} fF coupling added", .{ note, c.net, c.added_ff });
            };
            break :blk bytes;
        },
        .enhance => blk: {
            var kept: gpurify.enhance.Enhanced = .{};
            var diag: gpurify.enhance.Diagnostic = .{};
            const bytes = gpurify.enhance.enhanceGds(gpa, arena, io, dir, inputs, decks, &kept, &diag) catch |e| {
                try errors.writeRun(err, e, &diag);
                return error.Reported;
            };
            note = try std.fmt.allocPrint(arena, "{d} redundant cuts, {d} strap sides widened", .{ kept.cuts, kept.sides });
            for (kept.redundancy) |v| note = try std.fmt.allocPrint(arena, "{s}; {s}: {d} of {d} vias with two cuts or more, rate {d:.4} before, {d} of {d}, rate {d:.4} after", .{ note, v.rule, v.before.multi, v.before.vias, v.before.rate(), v.after.multi, v.after.vias, v.after.rate() });
            break :blk bytes;
        },
    };
    // The output's name picks GDSII or OASIS; the edit is in its input's.
    var diag: gpurify.LoadDiagnostic = .{ .stage = .layout, .path = output };
    const data = gpurify.layout_file.encode(arena, bytes, output, &diag.gds) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.OasisAsGds => {
            fail(err, "{s}: the layout is OASIS, so the edit is written as OASIS: name the output *.oas", .{output});
            return error.Reported;
        },
        else => {
            try errors.writeLoad(err, e, &diag);
            return error.Reported;
        },
    };
    dir.writeFile(io, .{ .sub_path = output, .data = data }) catch |e| {
        fail(err, "{s}: {t}", .{ output, e });
        return error.Reported;
    };
    try err.print("wrote {s}: {s}\n", .{ output, note });
}

// ---- private ----

/// Whether `e` is an extraction error (a fill line's critical nets).
fn isExtractError(e: anyerror) bool {
    inline for (@typeInfo(gpurify.ExtractError).error_set.error_names.?) |name| if (e == @field(anyerror, name)) return true;
    return false;
}

/// `error: ` and the message on stderr.
fn fail(err: *Writer, comptime fmt: []const u8, a: anytype) void {
    err.print("error: " ++ fmt ++ "\n", a) catch {};
}
