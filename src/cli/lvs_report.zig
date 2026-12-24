//! `--lvs-report FILE`: the structured LVS report (gap report L31, catalog
//! LVS-080) beside the stdout report, JSON for a `.json` file, else text;
//! `--l2n FILE` and `--lvsdb FILE`: KLayout's cross-reference databases
//! (gap report L32, catalog LVS-083) from the same table. In: the run's
//! loaded design and outputs. Out: each file, written whole, or a refusal
//! on stderr when the comparison made no report. The stdout report is
//! unchanged by them.
//!
//! Contents:
//! - `pub const Error = error{ Reported, OutOfMemory, WriteFailed }`
//! - `pub fn writeLvsReport(io: std.Io, dir: std.Io.Dir, arena: Allocator, cli_: *const args.Cli, loaded: *const gpurify.Loaded, extracted_kept: ?*const gpurify.Extracted, outputs: *const gpurify.Outputs, err: *Writer) Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const assert = std.debug.assert;
const gpurify = @import("gpurify");
const args = @import("args.zig");
const replaceFile = @import("files.zig").replace;
const xref = gpurify.xref.write;

/// `Reported`: the refusal is already on stderr.
pub const Error = error{ Reported, OutOfMemory, WriteFailed };

/// Writes the files `cli_.lvs_report`, `cli_.l2n` and `cli_.lvsdb` name;
/// nothing when they name none.
pub fn writeLvsReport(io: std.Io, dir: std.Io.Dir, arena: Allocator, cli_: *const args.Cli, loaded: *const gpurify.Loaded, extracted_kept: ?*const gpurify.Extracted, outputs: *const gpurify.Outputs, err: *Writer) Error!void {
    if (cli_.lvs_report == null and cli_.l2n == null and cli_.lvsdb == null) return;
    assert(cli_.command == .check and cli_.options.lvs_report);
    const r = if (outputs.lvs_report) |*r| r else return refuse(err, "--lvs-report, --l2n, --lvsdb: no comparison concluded, so there is no LVS report to write; the stdout report says why", .{});
    if (cli_.l2n != null or cli_.lvsdb != null) {
        const extracted = extracted_kept orelse return refuse(err, "--l2n, --lvsdb: the run kept no extraction to write", .{});
        const input: xref.Input = .{ .loaded = loaded, .extracted = extracted, .report = r };
        if (cli_.l2n) |path| {
            var bytes: Writer.Allocating = .init(arena);
            try xref.writeL2n(&bytes.writer, arena, input);
            try save(io, dir, path, bytes.written(), err);
        }
        if (cli_.lvsdb) |path| {
            var bytes: Writer.Allocating = .init(arena);
            try xref.writeLvsdb(&bytes.writer, arena, input);
            try save(io, dir, path, bytes.written(), err);
        }
    }
    const path = cli_.lvs_report orelse return;
    assert(path.len > 0);
    const ex = gpurify.@"export".lvs_report;
    const header: ex.Header = .{ .layout = cli_.inputs.layout, .reference = cli_.inputs.reference[0] };
    var bytes: Writer.Allocating = .init(arena);
    if (std.mem.endsWith(u8, path, ".json")) {
        try ex.writeJson(&bytes.writer, header, r, &loaded.strings);
    } else {
        try ex.writeText(&bytes.writer, header, r, &loaded.strings);
    }
    try save(io, dir, path, bytes.written(), err);
}

// ---- private ----

fn save(io: std.Io, dir: std.Io.Dir, path: []const u8, data: []const u8, err: *Writer) Error!void {
    assert(path.len > 0);
    replaceFile(io, dir, path, data) catch |e| return refuse(err, "{s}: {t}", .{ path, e });
    try err.print("wrote {s}\n", .{path});
}

fn refuse(err: *Writer, comptime fmt: []const u8, a: anytype) Error {
    err.print("error: " ++ fmt ++ "\n", a) catch return error.WriteFailed;
    return error.Reported;
}
