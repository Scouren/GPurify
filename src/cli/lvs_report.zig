//! `--lvs-report FILE`: the structured LVS report (gap report L31, catalog
//! LVS-080) beside the stdout report, JSON for a `.json` file, else text.
//! In: the run's loaded design and outputs. Out: the file, written whole,
//! or a refusal on stderr when the comparison made no report. The stdout
//! report is unchanged by it.
//!
//! Contents:
//! - `pub const Error = error{ Reported, OutOfMemory, WriteFailed }`
//! - `pub fn writeLvsReport(io: std.Io, dir: std.Io.Dir, arena: Allocator, cli_: *const args.Cli, loaded: *const gpurify.Loaded, outputs: *const gpurify.Outputs, err: *Writer) Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const assert = std.debug.assert;
const gpurify = @import("gpurify");
const args = @import("args.zig");

/// `Reported`: the refusal is already on stderr.
pub const Error = error{ Reported, OutOfMemory, WriteFailed };

/// Writes `cli_.lvs_report`'s file; nothing when it names none.
pub fn writeLvsReport(io: std.Io, dir: std.Io.Dir, arena: Allocator, cli_: *const args.Cli, loaded: *const gpurify.Loaded, outputs: *const gpurify.Outputs, err: *Writer) Error!void {
    const path = cli_.lvs_report orelse return;
    assert(cli_.command == .check and cli_.options.lvs_report);
    const r = if (outputs.lvs_report) |*r| r else return refuse(err, "--lvs-report: no comparison concluded, so there is no LVS report to write; the stdout report says why", .{});
    assert(path.len > 0);
    const ex = gpurify.@"export".lvs_report;
    const header: ex.Header = .{ .layout = cli_.inputs.layout, .reference = cli_.inputs.reference[0] };
    var bytes: Writer.Allocating = .init(arena);
    if (std.mem.endsWith(u8, path, ".json")) {
        try ex.writeJson(&bytes.writer, header, r, &loaded.strings);
    } else {
        try ex.writeText(&bytes.writer, header, r, &loaded.strings);
    }
    dir.writeFile(io, .{ .sub_path = path, .data = bytes.written() }) catch |e| return refuse(err, "{s}: {t}", .{ path, e });
    try err.print("wrote {s}\n", .{path});
}

// ---- private ----

fn refuse(err: *Writer, comptime fmt: []const u8, a: anytype) Error {
    err.print("error: " ++ fmt ++ "\n", a) catch return error.WriteFailed;
    return error.Reported;
}
