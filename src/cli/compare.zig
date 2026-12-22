//! `gpurify compare <reference> <candidate> [--spec <compare.json>]`: two
//! parasitic netlists, SPEF or DSPF, from any two tools, compared net by net
//! with nets linked by name (PEX-009). In: the arguments after `compare`.
//! Out: the report and whether it passes. Ported from src/cli/compare.rs.
//!
//! The spec, JSON, states the tolerance a qualification passes at,
//! `{"tolerance": 5}` in percent; without one it is 5 %. An unknown key is
//! an error, so a misspelled one never leaves the default in force.
//!
//! Contents:
//! - `pub fn run(arena: Allocator, io: std.Io, dir: std.Io.Dir, argv: []const []const u8, out: *std.Io.Writer, why: *[]const u8) Error!bool`
//! - `pub const Error = error{ Refused, OutOfMemory, WriteFailed }`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const Writer = std.Io.Writer;
const foreign = @import("gpurify").foreign;
const options = @import("options.zig");

/// `Refused`: the arguments, the spec or a netlist; `why` says which.
pub const Error = error{Refused} || Allocator.Error || Writer.Error;

/// Rows whose reference and candidate are both under these are noise to a
/// qualification and not compared: 0.01 fF, 0.01 Ω, 0.01 fs.
const floor = 0.01;

/// One netlist, and whether GPurify wrote it: only its own `n<number>` is a
/// number, another tool's is the net's name.
const File = struct { net: foreign.Read, ours: bool };

/// Both files' nets on shared rows, names ascending: a net in both files is
/// one row, unless it is not one net (`split`), when each file has its own.
const Pairs = struct {
    name: std.ArrayList([]const u8) = .empty,
    /// Per row what the report says after the name: why a split net's rows
    /// are not one, how far a pair by number was checked; else empty.
    note: std.ArrayList([]const u8) = .empty,
    /// Per net of each file its row.
    row_reference: std.ArrayList(u32) = .empty,
    row_candidate: std.ArrayList(u32) = .empty,
    /// The rows paired by a number GPurify gave.
    by_number: std.ArrayList(u32) = .empty,

    fn add(p: *Pairs, arena: Allocator, name: []const u8, note: []const u8) Allocator.Error!u32 {
        assert(p.name.items.len == p.note.items.len and name.len > 0);
        try p.name.append(arena, name);
        try p.note.append(arena, note);
        return @intCast(p.name.items.len - 1);
    }
};

/// Writes the report to `out` and returns whether every metric's every
/// compared row is within the tolerance and both files hold the same nets.
pub fn run(arena: Allocator, io: std.Io, dir: std.Io.Dir, argv_given: []const []const u8, out: *Writer, why: *[]const u8) Error!bool {
    var files: std.ArrayList([]const u8) = .empty;
    var spec: ?[]const u8 = null;
    const argv = options.conventional(arena, argv_given, why) catch |e| return if (e == error.Usage) error.Refused else error.OutOfMemory;
    var i: usize = 0;
    var ended = false;
    while (i < argv.len) : (i += 1) {
        const arg = argv[i];
        if (!ended and std.mem.eql(u8, arg, "--")) {
            ended = true;
        } else if (ended) {
            try files.append(arena, arg);
        } else if (std.mem.eql(u8, arg, "--spec")) {
            i += 1;
            if (i == argv.len) return refuse(arena, why, "--spec wants a value", .{});
            spec = argv[i];
        } else if (std.mem.eql(u8, arg, "--tolerance")) {
            return refuse(arena, why, "--tolerance is no longer an option: the compare spec's `tolerance` field (--spec <file>) says it now", .{});
        } else if (std.mem.startsWith(u8, arg, "-")) {
            return refuse(arena, why, "unknown option {s}", .{arg});
        } else try files.append(arena, arg);
    }
    if (files.items.len != 2) return refuse(arena, why, "compare takes two parasitic netlists: compare <reference> <candidate>", .{});
    const reference = files.items[0];
    const candidate = files.items[1];
    const tolerance = if (spec) |path| try readTolerance(arena, io, dir, path, why) else 5.0;
    const a = try read(arena, io, dir, reference, why);
    const b = try read(arena, io, dir, candidate, why);

    var pairs: Pairs = .{};
    try pairInto(arena, &a, &b, &pairs);
    const names = pairs.name;
    var na: foreign.ParasiticNetwork = .empty;
    var nb: foreign.ParasiticNetwork = .empty;
    try a.net.onRowsInto(arena, pairs.row_reference.items, &na);
    try b.net.onRowsInto(arena, pairs.row_candidate.items, &nb);
    var result: foreign.Comparison = .empty;
    try foreign.compareInto(arena, &na, &nb, &result);

    const only_r = result.only_reference.items;
    const only_c = result.only_candidate.items;
    try out.print("reference {s}\ncandidate {s}\n", .{ reference, candidate });
    try out.print("nets: {d} in both, {d} in the reference only, {d} in the candidate only\n", .{ names.items.len - only_r.len - only_c.len, only_r.len, only_c.len });
    for (only_r) |net| try out.print("  only in the reference: {s}{s}\n", .{ names.items[net], pairs.note.items[net] });
    for (only_c) |net| try out.print("  only in the candidate: {s}{s}\n", .{ names.items[net], pairs.note.items[net] });
    for (pairs.by_number.items) |net| try out.print("  paired by number: {s}{s}\n", .{ names.items[net], pairs.note.items[net] });
    if (pairs.by_number.items.len > 0) try out.writeAll("  (gpurify numbers a net with no label: a number names one net only within one layout and deck)\n");
    try out.print("tolerance {d}%, rows under {d} in both not compared\n", .{ tolerance, floor });
    try out.writeAll("metric            unit  rows  within  worst%      mean%     rms%      worst row\n");
    const fraction = tolerance / 100.0;
    var passed = only_r.len == 0 and only_c.len == 0;
    const per_net = [_]struct { []const u8, []const u8, *const @TypeOf(result.total_cap) }{
        .{ "total_cap", "fF", &result.total_cap },
        .{ "ground_cap", "fF", &result.ground_cap },
        .{ "pin_to_pin_res", "ohm", &result.resistance },
        .{ "elmore_delay", "fs", &result.delay },
    };
    for (per_net) |m| {
        const e = foreign.errors(m[2].reference.items, m[2].candidate.items, fraction, floor);
        const at: ?[]const u8 = if (e.worst_row) |r| names.items[m[2].key.items[r]] else null;
        passed = try row(out, m[0], m[1], e, at) and passed;
    }
    const coupling = &result.coupling;
    const e = foreign.errors(coupling.reference.items, coupling.candidate.items, fraction, floor);
    const at: ?[]const u8 = if (e.worst_row) |r| try std.fmt.allocPrint(arena, "{s}/{s}", .{ names.items[coupling.key.items[r][0]], names.items[coupling.key.items[r][1]] }) else null;
    passed = try row(out, "coupling_cap", "fF", e, at) and passed;
    try out.print("{s}\n", .{if (passed) "pass" else "fail"});
    return passed;
}

// ---- private ----

fn pairInto(arena: Allocator, reference: *const File, candidate: *const File, out: *Pairs) Allocator.Error!void {
    const r = &reference.net;
    const c = &candidate.net;
    assert(out.name.items.len == 0);
    var i: u32 = 0;
    var j: u32 = 0;
    while (i < r.nameCount() or j < c.nameCount()) {
        const order: std.math.Order = if (j == c.nameCount()) .lt else if (i == r.nameCount()) .gt else std.mem.order(u8, r.name(i), c.name(j));
        const name = if (order == .gt) c.name(j) else r.name(i);
        const by_r = order != .gt and numbered(reference, i);
        const by_c = order != .lt and numbered(candidate, j);
        var note: []const u8 = "";
        var split = false;
        if (order == .eq and (by_r or by_c)) {
            const here = r.terminals(i);
            const there = c.terminals(j);
            if (here.len > 0 and there.len > 0) {
                split = !std.mem.eql(u8, here, there);
                note = if (split) try differs(arena, here, there) else ", the same device terminals in both";
            } else if (by_r != by_c and reference.ours and candidate.ours) {
                split = true;
                note = if (by_r) " (a number in the reference, a label in the candidate)" else " (a label in the reference, a number in the candidate)";
            } else note = ", not checked: no device terminals to compare";
        }
        const row_ = try out.add(arena, name, note);
        if (order != .gt) try out.row_reference.append(arena, row_);
        if (order != .lt) try out.row_candidate.append(arena, if (split) try out.add(arena, name, note) else row_);
        if (order == .eq and (by_r or by_c) and !split) try out.by_number.append(arena, row_);
        i += @intFromBool(order != .gt);
        j += @intFromBool(order != .lt);
    }
    assert(out.row_reference.items.len == r.nameCount() and out.row_candidate.items.len == c.nameCount());
}

/// Whether GPurify gave net `net` its name: `n<number>`, `_` after it at
/// most, in its own file, and no port of that name, which a label has.
fn numbered(file: *const File, net: u32) bool {
    const name = file.net.name(net);
    if (!file.ours or name.len < 2 or name[0] != 'n' or file.net.isPort(net)) return false;
    const digits = std.mem.trimEnd(u8, name[1..], "_");
    for (digits) |d| if (!std.ascii.isDigit(d)) return false;
    return digits.len > 0;
}

/// Two lists of terminals (`foreign.Read.terminals`) that differ, told by
/// the first one only one of them has.
fn differs(arena: Allocator, reference: []const u8, candidate: []const u8) Allocator.Error![]const u8 {
    assert(!std.mem.eql(u8, reference, candidate));
    var r = std.mem.splitScalar(u8, reference, ' ');
    var c = std.mem.splitScalar(u8, candidate, ' ');
    while (true) {
        const a = r.peek();
        const b = c.peek();
        const order: std.math.Order = if (b == null) .lt else if (a == null) .gt else std.mem.order(u8, a.?, b.?);
        if (order != .eq) return std.fmt.allocPrint(arena, " (another net of that number: device terminal {s} is on it in the {s} only)", if (order == .lt) .{ a.?, "reference" } else .{ b.?, "candidate" });
        _ = r.next();
        _ = c.next();
    }
}

fn refuse(arena: Allocator, why: *[]const u8, comptime fmt: []const u8, args: anytype) Error {
    why.* = try std.fmt.allocPrint(arena, fmt, args);
    return error.Refused;
}

/// The tolerance, percent, a spec file states.
fn readTolerance(arena: Allocator, io: std.Io, dir: std.Io.Dir, path: []const u8, why: *[]const u8) Error!f64 {
    const text = dir.readFileAlloc(io, path, arena, .unlimited) catch |err| return refuse(arena, why, "{s}: {t}", .{ path, err });
    const spec = std.json.parseFromSliceLeaky(struct { tolerance: f64 }, arena, text, .{}) catch |err|
        return refuse(arena, why, "{s}: {t}", .{ path, err });
    if (!std.math.isFinite(spec.tolerance) or spec.tolerance < 0) return refuse(arena, why, "{s}: tolerance {d} is not a percentage", .{ path, spec.tolerance });
    return spec.tolerance;
}

/// One netlist, its dialect told by its first non-blank line (`*SPEF` or
/// `*|DSPF`), else by its extension.
fn read(arena: Allocator, io: std.Io, dir: std.Io.Dir, path: []const u8, why: *[]const u8) Error!File {
    const text = dir.readFileAlloc(io, path, arena, .unlimited) catch |err| return refuse(arena, why, "{s}: {t}", .{ path, err });
    var lines = std.mem.splitScalar(u8, text, '\n');
    const first = while (lines.next()) |l| (if (std.mem.trim(u8, l, " \t\r").len > 0) break l) else "";
    const ext = std.fs.path.extension(path);
    const spef = std.mem.startsWith(u8, first, "*SPEF") or (!std.mem.startsWith(u8, first, "*|") and std.ascii.eqlIgnoreCase(ext, ".spef"));
    const dspf = !spef and (std.mem.startsWith(u8, first, "*|DSPF") or std.ascii.eqlIgnoreCase(ext, ".dspf"));
    if (!spef and !dspf) return refuse(arena, why, "{s}: neither SPEF (*SPEF) nor DSPF (*|DSPF)", .{path});
    var out: foreign.Read = .empty;
    var diag: foreign.Diagnostic = .{};
    const read_ = if (spef) foreign.readSpefInto(arena, text, &out, &diag) else foreign.readDspfInto(arena, text, &out, &diag);
    read_ catch |err| {
        if (err == error.OutOfMemory) return error.OutOfMemory;
        return refuse(arena, why, "{s}: line {d}: {t} at `{s}`", .{ path, diag.line, err, diag.token });
    };
    // The first `*PROGRAM` (SPEF) or `*|PROGRAM` (DSPF) line, in the header.
    const program = std.mem.find(u8, text, "PROGRAM ");
    return .{ .net = out, .ours = if (program) |at| std.mem.startsWith(u8, text[at..], "PROGRAM \"gpurify\"") else false };
}

/// One metric's line; whether every compared row is within.
fn row(out: *Writer, label: []const u8, unit: []const u8, e: foreign.Errors, at: ?[]const u8) Writer.Error!bool {
    // Rust's `{:>+9.3}`: the sign always shown.
    var buf: [64]u8 = undefined;
    const worst = 100.0 * e.worst;
    const signed = std.fmt.bufPrint(&buf, "{s}{d:.3}", .{ if (worst < 0) "-" else "+", @abs(worst) }) catch unreachable;
    try out.print("{s:<17} {s:<5} {d:>4}  {d:>6}  {s:>9}  {d:>8.3}  {d:>8.3}  {s}\n", .{ label, unit, e.count, e.within, signed, 100.0 * e.mean, 100.0 * e.rms, at orelse "-" });
    return e.within == e.count;
}

// ---- tests ----

test "a ground cap ten percent off fails at five and passes at twenty" {
    // Oracle: hand-derived: the candidate's ground cap on `b` is 10 % over the
    // reference's (0.33 against 0.3 fF), so at the default 5 % one row of two
    // fails and the run fails; at a spec's 20 % every row is within and it
    // passes; a net in one file only fails it whatever the tolerance. The flag
    // that used to say it is refused.
    const testing = std.testing;
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const io = testing.io;
    const spef = "*SPEF \"IEEE 1481-2009\"\n*C_UNIT 1 FF\n*R_UNIT 1 OHM\n\n" ++
        "*D_NET a 1.0\n*CONN\n*P a I\n*CAP\n1 a:1 1.0\n*RES\n1 a a:1 10\n*END\n\n" ++
        "*D_NET b {s}\n*CONN\n*P b I\n*CAP\n1 b:1 {s}\n*RES\n1 b b:1 20\n*END\n{s}";
    const files = [_][2][]const u8{
        .{ "r.spef", try std.fmt.allocPrint(arena, spef, .{ "0.3", "0.3", "" }) },
        .{ "c.spef", try std.fmt.allocPrint(arena, spef, .{ "0.33", "0.33", "" }) },
        .{ "x.spef", try std.fmt.allocPrint(arena, spef, .{ "0.3", "0.3", "\n*D_NET c 0.5\n*CONN\n*P c I\n*CAP\n1 c:1 0.5\n*END\n" }) },
        .{ "20.json", "{\"tolerance\": 20}" },
        .{ "50.json", "{\"tolerance\": 50}" },
        .{ "typo.json", "{\"tolerence\": 20}" },
    };
    for (files) |f| try tmp.dir.writeFile(io, .{ .sub_path = f[0], .data = f[1] });
    var why: []const u8 = "";
    var text: Writer.Allocating = .init(arena);

    try testing.expect(!try run(arena, io, tmp.dir, &.{ "r.spef", "c.spef" }, &text.writer, &why));
    var lines = std.mem.splitScalar(u8, text.written(), '\n');
    const ground = while (lines.next()) |l| (if (std.mem.startsWith(u8, l, "ground_cap")) break l) else return error.TestUnexpectedResult;
    var words = std.mem.tokenizeScalar(u8, ground, ' ');
    for ([_][]const u8{ "ground_cap", "fF", "2", "1", "+10.000" }) |want| try testing.expectEqualStrings(want, words.next().?);

    text.clearRetainingCapacity();
    try testing.expect(try run(arena, io, tmp.dir, &.{ "r.spef", "c.spef", "--spec", "20.json" }, &text.writer, &why));
    text.clearRetainingCapacity();
    try testing.expect(!try run(arena, io, tmp.dir, &.{ "r.spef", "x.spef", "--spec", "50.json" }, &text.writer, &why));
    try testing.expect(std.mem.indexOf(u8, text.written(), "only in the candidate: c") != null);

    try testing.expectError(error.Refused, run(arena, io, tmp.dir, &.{"r.spef"}, &text.writer, &why));
    try testing.expectError(error.Refused, run(arena, io, tmp.dir, &.{ "r.spef", "c.spef", "--spec", "typo.json" }, &text.writer, &why));
    try testing.expectError(error.Refused, run(arena, io, tmp.dir, &.{ "r.spef", "c.spef", "--tolerance", "20%" }, &text.writer, &why));
    try testing.expectEqualStrings("--tolerance is no longer an option: the compare spec's `tolerance` field (--spec <file>) says it now", why);
}
