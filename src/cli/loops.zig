//! The `--loop` solve on the command line: its frequency list (`--frequency`,
//! `--sweep`) read from text, and what a run writes from its result: each
//! signal's R and L per frequency after the text report, its ladders as
//! SPICE subcircuits (`--ladder`) and its S-parameters as Touchstone
//! (`--touchstone`), nominal and then each process corner's. A refused solve refuses the PEX stage before any of
//! this runs, so nothing here is written from a fallback.
//!
//! Contents:
//! - `pub const max_frequencies: usize`, `pub const default_frequency_hz: f64`
//! - `pub const Files = struct { ladder, touchstone }`
//! - `pub const Error = error{ Reported, OutOfMemory, WriteFailed }`
//! - `pub fn frequencyOf(text: []const u8) ?f64`
//! - `pub fn sweepInto(arena: Allocator, text: []const u8, out: *std.ArrayList(f64)) Allocator.Error!bool`
//! - `pub fn ascending(list: []f64) []f64`
//! - `pub fn writeLoops(io: std.Io, dir: std.Io.Dir, arena: Allocator, files: Files, text_report: ?*Writer, loaded: *const gpurify.Loaded, outputs: *const gpurify.Outputs, err: *Writer) Error!void`
//! - `pub fn cornerPath(arena: Allocator, path: []const u8, corner: []const u8) Allocator.Error![]const u8`

const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const assert = std.debug.assert;
const gpurify = @import("gpurify");
const replaceFile = @import("files.zig").replace;

/// The most frequencies one solve takes, `--frequency` and `--sweep`
/// together: each is a dense solve in the sub-filaments.
pub const max_frequencies: usize = 1000;

/// The frequency of a `--loop` solve given none: the partial solve's.
pub const default_frequency_hz: f64 = 1e6;

/// The files `--ladder` and `--touchstone` name.
pub const Files = struct { ladder: ?[]const u8 = null, touchstone: ?[]const u8 = null };

/// `Reported`: the refusal is already on stderr.
pub const Error = error{ Reported, OutOfMemory, WriteFailed };

/// `text` as a positive, finite frequency in Hz, or null.
pub fn frequencyOf(text: []const u8) ?f64 {
    const f = std.fmt.parseFloat(f64, text) catch return null;
    if (!(f > 0.0 and std.math.isFinite(f))) return null;
    assert(f > 0.0);
    return f;
}

/// Appends `start:stop:per-decade`'s frequencies to `out`: `start ·
/// 10^(k/per)` up to `stop`, and `stop` itself; false (nothing appended)
/// when the text is not that, `start` is past `stop`, `per` is not 1 to
/// 100, or the list would pass `max_frequencies`.
pub fn sweepInto(arena: Allocator, text: []const u8, out: *std.ArrayList(f64)) Allocator.Error!bool {
    var parts = std.mem.splitScalar(u8, text, ':');
    const start = frequencyOf(parts.next().?) orelse return false;
    const stop = frequencyOf(parts.next() orelse return false) orelse return false;
    const per = std.fmt.parseInt(u32, parts.next() orelse return false, 10) catch return false;
    if (parts.next() != null or !(start <= stop) or per < 1 or per > 100) return false;
    // Steps whole decades exactly: k/per of a decade, the last at or
    // under `stop` (a hair of slack for `stop` an exact step).
    const steps: usize = @intFromFloat(@floor(@as(f64, @floatFromInt(per)) * std.math.log10(stop / start) + 1e-9));
    if (out.items.len + steps + 2 > max_frequencies) return false;
    const before = out.items.len;
    for (0..steps + 1) |k| {
        const f = start * std.math.pow(f64, 10.0, @as(f64, @floatFromInt(k)) / @as(f64, @floatFromInt(per)));
        // A step within rounding of `stop` is `stop`, not a second point
        // a few ulps under it.
        try out.append(arena, if (f >= stop * (1.0 - 1e-9)) stop else f);
    }
    if (out.items[out.items.len - 1] < stop) try out.append(arena, stop);
    assert(out.items.len > before);
    return true;
}

/// `list` sorted ascending with repeats dropped (exactly equal values),
/// in place; the solve wants its frequencies strictly ascending.
pub fn ascending(list: []f64) []f64 {
    std.mem.sort(f64, list, {}, std.sort.asc(f64));
    var kept: usize = 0;
    for (list) |f| {
        if (kept > 0 and list[kept - 1] == f) continue;
        list[kept] = f;
        kept += 1;
    }
    assert(kept <= list.len);
    return list[0..kept];
}

/// Writes what the run's loop solve gave: each port's `R` and `L` per
/// frequency on `text_report` (null for a report in another format), then
/// the files `files` names; then each corner's, its report lines under
/// `loops, corner <name>:` and its files named by `cornerPath`. Nothing
/// when no loop was solved.
pub fn writeLoops(io: std.Io, dir: std.Io.Dir, arena: Allocator, files: Files, text_report: ?*Writer, loaded: *const gpurify.Loaded, outputs: *const gpurify.Outputs, err: *Writer) Error!void {
    const solved = if (outputs.loops) |*l| l else return;
    try writeSolved(io, dir, arena, files, text_report, "loops:\n", solved, err);
    for (outputs.corners.items) |*c| {
        // A run that solved the nominal loops solved every corner's.
        const corner_loops = &c.loops.?;
        const corner = loaded.strings.resolve(c.name);
        const at: Files = .{
            .ladder = if (files.ladder) |path| try cornerPath(arena, path, corner) else null,
            .touchstone = if (files.touchstone) |path| try cornerPath(arena, path, corner) else null,
        };
        const heading = try std.fmt.allocPrint(arena, "loops, corner {s}:\n", .{corner});
        try writeSolved(io, dir, arena, at, text_report, heading, corner_loops, err);
    }
}

/// Where a corner's loop file goes: `corner` before `path`'s extension,
/// so a Touchstone reader still finds its `.sNp` (`t.s2p` → `t.hot.s2p`),
/// or after a name with none (`ladder` → `ladder.hot`).
pub fn cornerPath(arena: Allocator, path: []const u8, corner: []const u8) Allocator.Error![]const u8 {
    assert(path.len > 0 and corner.len > 0);
    const ext = std.fs.path.extension(std.fs.path.basename(path));
    const stem = path[0 .. path.len - ext.len];
    const out = try std.fmt.allocPrint(arena, "{s}.{s}{s}", .{ stem, corner, ext });
    assert(out.len == path.len + corner.len + 1);
    return out;
}

// ---- private ----

/// One state's loops: its report lines under `heading`, then its files.
fn writeSolved(io: std.Io, dir: std.Io.Dir, arena: Allocator, files: Files, text_report: ?*Writer, heading: []const u8, solved: *const gpurify.Loops, err: *Writer) Error!void {
    const m = &solved.ports;
    const n = m.net.items.len;
    assert(n == solved.names.len and n > 0);
    if (text_report) |text| {
        try text.writeAll(heading);
        for (solved.names, 0..) |name, q| for (m.frequency_hz.items, 0..) |f, k| {
            const z = m.at(k, q, q);
            try text.print("  {s} at {e} Hz: R {e} ohm, L {e} H\n", .{ name, f, z.re, z.im / (2.0 * std.math.pi * f) });
        };
    }
    if (files.ladder) |path| {
        assert(solved.ladders.len == n);
        var bytes: Writer.Allocating = .init(arena);
        try bytes.writer.print("* R(f) and L(f) of {d} loop(s) as passive ladders, fitted at {d} frequencies from {e} to {e} Hz\n", .{ n, m.frequency_hz.items.len, m.frequency_hz.items[0], m.frequency_hz.items[m.frequency_hz.items.len - 1] });
        for (solved.names, solved.ladders) |name, *l| try gpurify.henry.ladder.writeSpice(&bytes.writer, name, l);
        try save(io, dir, path, bytes.written(), err);
    }
    if (files.touchstone) |path| {
        const ts = gpurify.@"export".touchstone;
        var bytes: Writer.Allocating = .init(arena);
        var worst: gpurify.henry.sparams.Worst = .{};
        ts.write(arena, &bytes.writer, .{ .frequencies_hz = m.frequency_hz.items, .z = m.z.items, .ports = n, .names = solved.names }, &worst) catch |e| switch (e) {
            error.OutOfMemory, error.WriteFailed => |x| return x,
            else => return refuse(err, "--touchstone: {t} at {e} Hz", .{ e, m.frequency_hz.items[worst.frequency] }),
        };
        try save(io, dir, path, bytes.written(), err);
    }
}

fn save(io: std.Io, dir: std.Io.Dir, path: []const u8, data: []const u8, err: *Writer) Error!void {
    assert(path.len > 0 and data.len > 0);
    replaceFile(io, dir, path, data) catch |e| return refuse(err, "{s}: {t}", .{ path, e });
    try err.print("wrote {s}\n", .{path});
}

fn refuse(err: *Writer, comptime fmt: []const u8, a: anytype) Error {
    err.print("error: " ++ fmt ++ "\n", a) catch return error.WriteFailed;
    return error.Reported;
}

// ---- tests ----

test "a sweep steps whole decades and keeps both ends" {
    // Oracle: hand-worked: 1e6:1e8:2 is 1e6, 10^6.5, 1e7, 10^7.5, 1e8;
    // 1e6:5e6:1 is 1e6 and its stop 5e6; a reversed range, a zero count
    // and a fourth field are refused and append nothing.
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var out: std.ArrayList(f64) = .empty;
    try std.testing.expect(try sweepInto(arena, "1e6:1e8:2", &out));
    const want = [_]f64{ 1e6, 3.1622776601683795e6, 1e7, 3.1622776601683795e7, 1e8 };
    try std.testing.expectEqual(want.len, out.items.len);
    for (want, out.items) |w, g| try std.testing.expect(@abs(g - w) <= 1e-12 * w);
    out.clearRetainingCapacity();
    try std.testing.expect(try sweepInto(arena, "1e6:5e6:1", &out));
    try std.testing.expectEqualSlices(f64, &.{ 1e6, 5e6 }, out.items);
    out.clearRetainingCapacity();
    // 1e6 * 10^(20/5) rounds a few ulps off 1e10: still 21 points, the
    // last exactly the stop.
    try std.testing.expect(try sweepInto(arena, "1e6:1e10:5", &out));
    try std.testing.expectEqual(21, out.items.len);
    try std.testing.expectEqual(1e10, out.items[20]);
    out.clearRetainingCapacity();
    for ([_][]const u8{ "1e8:1e6:2", "1e6:1e8:0", "1e6:1e8:2:1", "1e6:1e8", "0:1e8:2", "1e6:1e8:101" }) |bad| try std.testing.expect(!try sweepInto(arena, bad, &out));
    try std.testing.expectEqual(0, out.items.len);
}

test "frequencies merge ascending with repeats dropped" {
    // Oracle: hand-worked: {1e9, 1e6, 1e9, 1e8} is 1e6, 1e8, 1e9; a
    // frequency that is not positive and finite reads as none.
    var list = [_]f64{ 1e9, 1e6, 1e9, 1e8 };
    try std.testing.expectEqualSlices(f64, &.{ 1e6, 1e8, 1e9 }, ascending(&list));
    for ([_][]const u8{ "0", "-1e6", "inf", "nan", "1GHz" }) |bad| try std.testing.expectEqual(null, frequencyOf(bad));
    try std.testing.expectEqual(2.5e9, frequencyOf("2.5e9").?);
}
