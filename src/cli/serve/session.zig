//! `gpurify serve --deck <deck> [--threads <count>]` (catalog FLOW-005,
//! gap report S14 and F12): a long-lived process that reads one JSON
//! request per line on standard input and writes one JSON answer per
//! line on standard output, flushed as it is written. In: the arguments
//! after `serve`, then the request stream. Out: a `ready` line, one answer
//! per request in order, exit 0 at `shutdown` or the end of the stream;
//! exit 1, with the refusal on stderr, only when the deck cannot be read.
//!
//! The deck is read and validated once and kept (gpurify/serve/). A
//! request that cannot be read or done answers `"ok": false` with its
//! code (request.zig) and what is wrong, and the process reads the next
//! one: nothing a request holds outlives its own arena but the resident's
//! layout and states and the last check's findings. A check's `report` is
//! the JSON report `gpurify drc` or `gpurify erc --format json` writes on
//! a file holding the same bytes, byte for byte; a check with a `window`
//! is `drc --area` over it, in database units. The protocol is
//! docs/src/reference/serve.md's.
//!
//! Contents:
//! - `pub const max_line`
//! - `pub fn run(gpa: Allocator, io: std.Io, dir: std.Io.Dir, argv: []const []const u8, in: *std.Io.Reader, out: *std.Io.Writer, err: *std.Io.Writer, version: []const u8) std.Io.Writer.Error!u8`

const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const assert = std.debug.assert;
const gpurify = @import("gpurify");
const geom = @import("geom");
const errors = @import("../errors.zig");
const options = @import("../options.zig");
const select = @import("../select.zig");
const request = @import("request.zig");
const answer_ = @import("answer.zig");
const replaceFile = @import("../files.zig").replace;
const Code = request.Code;
const Finding = answer_.Finding;

/// The longest request line read, in bytes; a longer one is refused
/// (E4801) and skipped to its end.
pub const max_line = 16 << 20;

const usage_line = "serve --deck <file|name> [--threads <count>]";

/// What a request handler could not do: `Refused` with the session's
/// `refusal` set; `OutOfMemory` answered as E4807 or E4805 by the caller.
const Failure = error{ Refused, OutOfMemory, WriteFailed };

const Session = struct {
    gpa: Allocator,
    io: std.Io,
    dir: std.Io.Dir,
    threads: u16,
    version: []const u8,
    resident: gpurify.serve.Resident,
    /// The last check's findings, in `results_arena`; null before any.
    results: ?[]const Finding = null,
    results_arena: std.heap.ArenaAllocator,
    /// No load or edit since the last check.
    current: bool = false,
    refusal: struct { code: Code, message: []const u8 } = .{ .code = .E4801, .message = "" },

    fn refuse(s: *Session, arena: Allocator, code: Code, comptime fmt: []const u8, a: anytype) Failure {
        s.refusal = .{ .code = code, .message = try std.fmt.allocPrint(arena, fmt, a) };
        return error.Refused;
    }
};

/// Serves the requests `in` delivers (module doc), each answer flushed to
/// `out`; returns the exit code. `in` should buffer at least `max_line`
/// bytes: a line its buffer cannot hold is refused as too long.
pub fn run(gpa: Allocator, io: std.Io, dir: std.Io.Dir, argv: []const []const u8, in: *std.Io.Reader, out: *Writer, err: *Writer, version: []const u8) Writer.Error!u8 {
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var deck: ?[]const u8 = null;
    var threads: u16 = @intCast(@min(std.Thread.getCpuCount() catch 1, std.math.maxInt(u16)));
    var message: []const u8 = "";
    const args = options.conventional(arena, argv, &message) catch |e| switch (e) {
        error.Usage => return fail(err, "{s}", .{message}),
        error.OutOfMemory => return fail(err, "out of memory", .{}),
    };
    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        const arg = args[i];
        if (std.mem.eql(u8, arg, "--deck") or std.mem.eql(u8, arg, "--threads")) {
            if (i + 1 == args.len) return fail(err, "{s} wants a value", .{arg});
            i += 1;
            if (arg[2] == 'd') {
                deck = args[i];
            } else threads = std.fmt.parseInt(u16, args[i], 10) catch 0;
            if (threads == 0) return fail(err, "--threads {s}: want a whole number from 1 to 65535", .{args[i]});
        } else return fail(err, "serve takes no {s}: " ++ usage_line, .{arg});
    }
    const name = deck orelse return fail(err, "serve needs --deck: " ++ usage_line, .{});
    var diag: gpurify.LoadDiagnostic = .{};
    var s: Session = .{
        .gpa = gpa,
        .io = io,
        .dir = dir,
        .threads = threads,
        .version = version,
        .resident = gpurify.serve.Resident.open(gpa, io, dir, name, &gpurify.pdks.decks, &diag) catch |e| {
            try errors.writeLoad(err, e, &diag);
            return 1;
        },
        .results_arena = .init(gpa),
    };
    defer s.resident.deinit(gpa);
    defer s.results_arena.deinit();
    try out.print("{{\"ok\":true,\"op\":\"ready\",\"deck\":", .{});
    try gpurify.@"export".json.writeString(out, name);
    try out.writeAll(",\"version\":");
    try gpurify.@"export".json.writeString(out, version);
    try out.writeAll("}\n");
    try out.flush();
    // One request a pass; the stream bounds the loop.
    while (true) {
        var request_arena: std.heap.ArenaAllocator = .init(gpa);
        defer request_arena.deinit();
        const a = request_arena.allocator();
        const line = in.takeDelimiter('\n') catch |e| switch (e) {
            error.ReadFailed => return fail(err, "standard input cannot be read", .{}),
            error.StreamTooLong => {
                try answer_.refusal(out, .none, .E4801, "the line is longer than serve reads");
                try out.flush();
                _ = in.discardDelimiterInclusive('\n') catch return 0;
                continue;
            },
        } orelse return 0;
        if (std.mem.trim(u8, line, " \t\r").len == 0) continue;
        if (line.len > max_line) {
            try answer_.refusal(out, .none, .E4801, "the line is longer than serve reads");
            try out.flush();
            continue;
        }
        const stop = try serveOne(&s, a, line, out);
        try out.flush();
        if (stop) return 0;
    }
}

// ---- private ----

/// Answers one line; true after `shutdown`. The answer is written whole
/// or, on any refusal, replaced by the refusal: never a part of each.
fn serveOne(s: *Session, arena: Allocator, line: []const u8, out: *Writer) Writer.Error!bool {
    var why: request.Rejection = undefined;
    const req = request.parse(arena, line, &why) catch |e| switch (e) {
        error.Rejected => {
            try answer_.refusal(out, why.id, why.code, why.message);
            return false;
        },
        error.OutOfMemory => {
            try answer_.refusal(out, .none, .E4801, "out of memory reading the request");
            return false;
        },
    };
    var held: Writer.Allocating = .init(arena);
    handle(s, arena, req, &held.writer) catch |e| switch (e) {
        error.Refused => {
            try answer_.refusal(out, req.id, s.refusal.code, s.refusal.message);
            return false;
        },
        error.OutOfMemory, error.WriteFailed => {
            try answer_.refusal(out, req.id, codeOf(req.op), "out of memory; nothing was changed but what the answer before said");
            return false;
        },
    };
    try out.writeAll(held.written());
    return req.op == .shutdown;
}

/// The code a request's own failure answers with.
fn codeOf(op: request.Op) Code {
    return switch (op) {
        .load => .E4805,
        .edit => .E4806,
        .check, .net, .results => .E4807,
        .save => .E4809,
        .shutdown => .E4801,
    };
}

fn handle(s: *Session, arena: Allocator, req: request.Request, w: *Writer) Failure!void {
    if (req.op != .load and req.op != .shutdown and req.op != .results and !s.resident.loaded())
        return s.refuse(arena, .E4804, "{t}: load a layout first", .{req.op});
    try answer_.open(w, req.id, @tagName(req.op));
    switch (req.op) {
        .load => |path| {
            var diag: gpurify.LoadDiagnostic = .{};
            const grid = s.resident.load(s.gpa, s.io, s.dir, path, &diag) catch |e| switch (e) {
                error.OutOfMemory => return error.OutOfMemory,
                error.Def => return s.refuse(arena, .E4805, "{s}: a DEF needs its LEF files; serve reads GDSII or OASIS", .{path}),
                else => return s.refuse(arena, .E4805, "{s}", .{try captured(arena, e, &diag, errors.writeLoad)}),
            };
            s.results = null;
            s.current = false;
            _ = s.results_arena.reset(.free_all);
            try w.writeAll(",\"layout\":");
            try gpurify.@"export".json.writeString(w, path);
            try w.print(",\"dbu_per_um\":{d}", .{grid.dbu_per_um});
        },
        .edit => |e| try edit(s, arena, e, w),
        .check => |c| try check(s, arena, c, w),
        .results => {
            const found = s.results orelse return s.refuse(arena, .E4810, "results: no check yet", .{});
            try w.print(",\"current\":{},\"findings\":", .{s.current});
            try answer_.findings(w, found);
        },
        .net => |q| {
            var diag: gpurify.RunDiagnostic = .{};
            const net = s.resident.netAt(s.gpa, arena, s.io, s.dir, q.layer, q.at, &diag) catch |e| switch (e) {
                error.OutOfMemory => return error.OutOfMemory,
                error.UnknownLayer => return s.refuse(arena, .E4808, "layer: not a layer of the deck", .{}),
                else => return s.refuse(arena, .E4807, "{s}", .{try captured(arena, e, &diag, errors.writeRun)}),
            };
            try answer_.net(w, net);
        },
        .save => |path| {
            const bytes = s.resident.bytes();
            replaceFile(s.io, s.dir, path, bytes) catch |e| return s.refuse(arena, .E4809, "{s}: {t}", .{ path, e });
            try w.writeAll(",\"layout\":");
            try gpurify.@"export".json.writeString(w, path);
            try w.print(",\"bytes\":{d}", .{bytes.len});
        },
        .shutdown => {},
    }
    try w.writeAll("}\n");
}

fn edit(s: *Session, arena: Allocator, e: request.Edit, w: *Writer) Failure!void {
    const add = try streamed(s, arena, e.add, "add");
    const remove = try streamed(s, arena, e.remove, "remove");
    var diag: gpurify.serve.EditDiagnostic = .{};
    s.resident.edit(s.gpa, e.cell, add, remove, &diag) catch |x| switch (x) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Oasis => return s.refuse(arena, .E4806, "edit: the layout is OASIS; serve edits GDSII", .{}),
        error.NoCell => return s.refuse(arena, .E4806, "cell: no cell of the layout is named \"{s}\"", .{e.cell}),
        error.NoMatch => return s.refuse(arena, .E4806, "remove[{d}]: no shape of cell \"{s}\" on its layer has these vertices", .{ diag.remove, e.cell }),
        error.Truncated => return s.refuse(arena, .E4806, "edit: the layout's bytes end inside a record", .{}),
    };
    s.current = false;
    try w.print(",\"added\":{d},\"removed\":{d}", .{ add.len, remove.len });
}

/// `shapes` on their GDS pairs, or E4806 naming the first layer the deck
/// does not map.
fn streamed(s: *Session, arena: Allocator, shapes: []const request.ShapeIn, name: []const u8) Failure![]const gpurify.serve.Shape {
    const out = try arena.alloc(gpurify.serve.Shape, shapes.len);
    for (shapes, out, 0..) |in, *o, k| {
        const stream = s.resident.streamOf(in.layer) orelse return s.refuse(arena, .E4806, "{s}[{d}]: not a drawn layer the deck maps", .{ name, k });
        o.* = .{ .stream = stream, .xs = in.xs, .ys = in.ys };
    }
    return out;
}

fn check(s: *Session, arena: Allocator, c: request.Check, w: *Writer) Failure!void {
    const run_options: gpurify.RunOptions = .{
        .checks = switch (c.domain) {
            .drc => .{ .drc = true },
            .erc => .{ .erc = true },
        },
        .device = .{ .backend = .cpu, .min_work = .always, .threads = s.threads },
        .markers = c.window != null,
        .simulator = .{ .io = s.io, .dir = s.dir, .models = &.{} },
    };
    var diag: gpurify.RunDiagnostic = .{};
    var checked = s.resident.check(s.gpa, arena, s.io, s.dir, run_options, &diag) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return s.refuse(arena, .E4807, "{s}", .{try captured(arena, e, &diag, errors.writeRun)}),
    };
    const ran = &checked.run;
    // `drc --area`: every rule ran whole; the findings off the window go.
    if (c.window) |window| {
        const outside = try select.keepWindow(arena, &ran.outputs, window);
        const was = ran.summary;
        ran.summary = try gpurify.summarize(arena, &ran.outputs, .{ was.drc, was.erc, was.lvs, was.pex });
        const per_um: f64 = @floatFromInt(ran.loaded.grid.dbu_per_um);
        ran.summary.area_um = .{ @as(f64, @floatFromInt(window.xlo)) / per_um, @as(f64, @floatFromInt(window.ylo)) / per_um, @as(f64, @floatFromInt(window.xhi)) / per_um, @as(f64, @floatFromInt(window.yhi)) / per_um };
        ran.summary.violations_outside_area = outside;
    }
    const o = &ran.outputs;
    if (!gpurify.@"export".json.representable(&o.violations, &o.waived)) return s.refuse(arena, .E4807, "json: a value the report cannot represent", .{});
    // The findings for `results`, kept in the session's own arena.
    _ = s.results_arena.reset(.free_all);
    s.results = try answer_.findingsOf(s.results_arena.allocator(), ran);
    s.current = true;
    try w.print(",\"passed\":{},\"reused\":{d},\"rechecked\":{d},\"report\":", .{ ran.summary.passed(), checked.reused, checked.rechecked });
    try answer_.report(w, s.version, s.resident.source.path, s.resident.layoutPath(), ran);
}

/// What `write` prints for `e`, without its `error: ` and last newline.
fn captured(arena: Allocator, e: anyerror, diag: anytype, comptime write: anytype) Allocator.Error![]const u8 {
    var text: Writer.Allocating = .init(arena);
    write(&text.writer, e, diag) catch return error.OutOfMemory;
    const got = std.mem.trimEnd(u8, text.written(), "\n");
    return if (std.mem.startsWith(u8, got, "error: ")) got["error: ".len..] else got;
}

/// `error: ` and the message on stderr; the exit code of a failure.
fn fail(err: *Writer, comptime fmt: []const u8, a: anytype) Writer.Error!u8 {
    try err.print("error: " ++ fmt ++ "\n", a);
    return 1;
}
