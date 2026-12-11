//! A measured name list → held to its record file `tests/xcheck/<file>`,
//! line by line: each measured line the record lacks and each recorded
//! line no longer measured is a named problem. With `-Dupdate-goldens` the
//! record is rewritten instead (its `#` header kept) and that is a problem
//! too, so the change is reviewed.
//!
//! Contents:
//! - `pub fn heldInto(arena: Allocator, rel: []const u8, what: []const u8, measured: [][]const u8, problems: *Problems) !void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const testing = std.testing;
const paths = @import("paths");
const Problems = @import("ledger.zig").Problems;
const io = testing.io;

/// Holds `measured` (sorted here) to the record at `rel` under the
/// repository root; `what` names one line in messages.
pub fn heldInto(arena: Allocator, rel: []const u8, what: []const u8, measured: [][]const u8, problems: *Problems) !void {
    std.mem.sort([]const u8, measured, {}, lessText);
    const path = try std.fmt.allocPrint(arena, "{s}/{s}", .{ paths.root, rel });
    const text = std.Io.Dir.cwd().readFileAlloc(io, path, arena, .unlimited) catch |err| switch (err) {
        error.FileNotFound => "",
        else => return err,
    };
    var recorded: std.ArrayList([]const u8) = .empty;
    var header: std.ArrayList(u8) = .empty;
    var lines = std.mem.tokenizeScalar(u8, text, '\n');
    while (lines.next()) |line| if (line[0] == '#') {
        try header.print(arena, "{s}\n", .{line});
    } else try recorded.append(arena, line);
    std.mem.sort([]const u8, recorded.items, {}, lessText);
    if (paths.update_goldens) {
        for (measured) |line| try header.print(arena, "{s}\n", .{line});
        try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = header.items });
        try problems.append(arena, try std.fmt.allocPrint(arena, "{s}: rewritten (-Dupdate-goldens); review it", .{rel}));
        return;
    }
    var i: usize = 0;
    var j: usize = 0;
    while (i < measured.len or j < recorded.items.len) {
        const order: std.math.Order = if (i == measured.len) .gt else if (j == recorded.items.len) .lt else std.mem.order(u8, measured[i], recorded.items[j]);
        switch (order) {
            .eq => {
                i += 1;
                j += 1;
            },
            .lt => {
                try problems.append(arena, try std.fmt.allocPrint(arena, "{s}: unrecorded {s}: {s}", .{ rel, what, measured[i] }));
                i += 1;
            },
            .gt => {
                try problems.append(arena, try std.fmt.allocPrint(arena, "{s}: recorded {s} gone: {s}", .{ rel, what, recorded.items[j] }));
                j += 1;
            },
        }
    }
    assert(i == measured.len and j == recorded.items.len);
}

// ---- private ----

fn lessText(_: void, x: []const u8, y: []const u8) bool {
    return std.mem.order(u8, x, y) == .lt;
}
