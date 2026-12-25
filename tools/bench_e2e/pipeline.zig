//! One end-to-end GPurify DRC run on a file, timed phase by phase, as
//! `gpurify drc <layout> --deck <deck>` runs it (gpurify/load.zig's
//! `loadFrom`, then `extract`, `runChecks` and the text report). In: a
//! directory holding `synth.gds` and `synth.deck`, a thread count, the DRC
//! mode, whether the findings' markers are asked for (as `--rdb` asks). Out: the
//! wall time of each phase, the process's peak resident memory over the
//! run, and every finding (rule id and point), copied out of the run.
//!
//! Phases: `read` is the file read, the GDSII parse and the deck compile;
//! `flatten` the flattening, derived layers and labels, or, for a
//! hierarchical run that reads no flat store, the hierarchy alone;
//! `nets` connectivity extraction (every flat check reads it); `check` the
//! DRC rules; `report` the text report written to `report.txt`.
//!
//! Contents:
//! - `pub const Phase = enum`, `pub const Timed = struct`, `pub const Error`
//! - `pub fn run(gpa: Allocator, found_arena: Allocator, io: Io, dir: Io.Dir, threads: u16, mode: gpurify.hier_drc.Mode, markers: bool) Error!Timed`
//! - `pub fn peakRss(io: Io) ?u64`, `pub fn resetPeakRss(io: Io) bool`

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const assert = std.debug.assert;
const geom = @import("geom");
const ingest = @import("ingest");
const check = @import("check");
const gpurify = @import("gpurify");
const answer = @import("testgen").synth.answer;

/// The timed phases, in run order.
pub const Phase = enum(u8) { read, flatten, nets, check, report };

/// One run: ms per phase, the resident set after each phase and the peak
/// over the run (null where the kernel does not say), the flat store's
/// column bytes, why the flat store was built, and what it found, in
/// `found_arena`.
pub const Timed = struct {
    ms: [std.enums.values(Phase).len]f64,
    rss: [std.enums.values(Phase).len]?u64 = @splat(null),
    peak_rss: ?u64,
    store_bytes: u64 = 0,
    /// Why a hierarchical run built the flat store; null when it did not
    /// (or the run is flat: `.flat_mode`).
    flat_need: ?gpurify.hier_drc.need.Need = null,
    found: answer.Found,
};

/// Every way a run can stop: a reader's refusal (the flat cap is
/// `error.TooManyPolygons`), memory, a check, or the report file.
pub const Error = ingest.gds.Error || check.deck.compile.Error || ingest.LabelError ||
    gpurify.ExtractError || gpurify.CheckError || Io.Dir.ReadFileAllocError || Io.File.OpenError || Io.Writer.Error;

/// Runs DRC on `dir`'s `synth.gds` with `synth.deck` on `threads` CPU
/// threads, flat or per cell (`mode`; module doc). The peak is reset
/// first, so it is this run's.
pub fn run(gpa: Allocator, found_arena: Allocator, io: Io, dir: Io.Dir, threads: u16, mode: gpurify.hier_drc.Mode, markers: bool) Error!Timed {
    assert(threads > 0);
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var out: Timed = .{ .ms = undefined, .peak_rss = null, .found = undefined };
    const reset = resetPeakRss(io);
    var clock = Io.Timestamp.now(io, .awake);

    var gds_diag: ingest.gds.Diagnostic = .{};
    var loaded: gpurify.Loaded = .{ .strings = .empty, .grid = undefined, .deck = undefined, .store = .empty, .provenance = .{}, .reference = null, .intent = null, .design = null };
    const lib = blk: {
        const deck_text = try dir.readFileAlloc(io, "synth.deck", arena, .unlimited);
        const lib = try ingest.gds.readFile(gpa, arena, io, dir, "synth.gds", .refuse, &loaded.strings, &gds_diag);
        loaded.grid = try lib.grid(&gds_diag);
        var deck_diag: check.deck.compile.Diag = .{};
        loaded.deck = try check.deck.compile.compile(arena, arena, deck_text, loaded.grid, &loaded.strings, &deck_diag);
        break :blk lib;
    };
    out.ms[@backingInt(Phase.read)] = lap(io, &clock);
    out.rss[@backingInt(Phase.read)] = rssNow(io);

    // A hierarchical run leaves out the flat store when nothing reads it,
    // as `gpurify.load` decides it.
    if (mode == .hierarchical) try gpurify.loadHierarchy(arena, &lib, .{ .others = false, .mode = mode }, &loaded);
    out.flat_need = loaded.flat_need;
    if (loaded.hierarchy == null) {
        const layers = &loaded.deck.deck.layers;
        var work: geom.GeometryStore = .empty;
        defer work.deinit(gpa);
        var cell_tags: std.ArrayList(u64) = .empty;
        defer cell_tags.deinit(gpa);
        try ingest.layout.drawnInto(gpa, arena, &lib, layers, &loaded.strings, .reject, .top, &work, &loaded.provenance, &cell_tags, &gds_diag);
        try ingest.layout.derivedInto(gpa, arena, layers, &loaded.strings, &loaded.provenance, cell_tags.items, &work, &loaded.store, &gds_diag);
        var unplaced: ingest.provenance.PlacedLabel = undefined;
        try ingest.resolveLabels(arena, &loaded.provenance, &loaded.store, &loaded.deck.deck.connectivity, &unplaced);
    }
    try gpurify.internReportIds(arena, &loaded.strings);
    loaded.library = lib;
    out.ms[@backingInt(Phase.flatten)] = lap(io, &clock);
    out.rss[@backingInt(Phase.flatten)] = rssNow(io);
    out.store_bytes = storeBytes(&loaded.store);

    var extract_diag: gpurify.ExtractDiagnostic = .none;
    const extracted: gpurify.Extracted = if (loaded.hierarchy != null) .{} else try gpurify.extract(gpa, arena, &loaded, &extract_diag);
    out.ms[@backingInt(Phase.nets)] = lap(io, &clock);
    out.rss[@backingInt(Phase.nets)] = rssNow(io);

    var outputs: gpurify.Outputs = .{};
    const device: geom.Device = .{ .backend = .cpu, .min_work = .never, .threads = threads };
    const summary = try gpurify.runChecks(gpa, arena, &loaded, &extracted, .{ .checks = .{ .drc = true }, .device = device, .drc_mode = mode, .markers = markers }, &outputs);
    out.ms[@backingInt(Phase.check)] = lap(io, &clock);
    out.rss[@backingInt(Phase.check)] = rssNow(io);

    {
        const text = gpurify.@"export".text;
        const file = try dir.createFile(io, "report.txt", .{});
        defer file.close(io);
        var buf: [64 * 1024]u8 = undefined;
        var fw = file.writer(io, &buf);
        const w = &fw.interface;
        try text.writeRuns(w, &loaded.strings, outputs.runs.items);
        try text.writeViolations(w, &loaded.strings, &loaded.deck.deck.layers, loaded.grid, &outputs.violations, &outputs.waived);
        try text.writeSummary(w, summary);
        try w.flush();
    }
    out.ms[@backingInt(Phase.report)] = lap(io, &clock);
    out.peak_rss = if (reset) peakRss(io) else null;

    // A rule that did not run would read as a clean one: name it as a stray.
    const v = &outputs.violations;
    var rules: std.ArrayList([]const u8) = .empty;
    var at: std.ArrayList([2]i64) = .empty;
    for (v.rule.items, v.at.items) |id, p| {
        try rules.append(found_arena, try found_arena.dupe(u8, loaded.strings.resolve(id)));
        try at.append(found_arena, .{ p.x, p.y });
    }
    for (outputs.runs.items) |r| if (r.outcome != .ran) {
        try rules.append(found_arena, try std.fmt.allocPrint(found_arena, "{s} (did not run)", .{loaded.strings.resolve(r.rule)}));
        try at.append(found_arena, .{ 0, 0 });
    };
    out.found = .{ .rule = rules.items, .at = at.items };
    return out;
}

/// This process's peak resident set in bytes (`VmHWM`), or null when
/// `/proc` does not say.
pub fn peakRss(io: Io) ?u64 {
    return statusKb(io, "VmHWM:");
}

/// Resets the peak to the current resident set (Linux `clear_refs` 5);
/// false when the kernel refuses, so a later peak would include earlier runs.
pub fn resetPeakRss(io: Io) bool {
    Io.Dir.cwd().writeFile(io, .{ .sub_path = "/proc/self/clear_refs", .data = "5" }) catch return false;
    return true;
}

// ---- private ----

/// This process's resident set now, in bytes (`VmRSS`).
fn rssNow(io: Io) ?u64 {
    return statusKb(io, "VmRSS:");
}

/// A `/proc/self/status` field given in kB, in bytes.
fn statusKb(io: Io, field: []const u8) ?u64 {
    var buf: [4096]u8 = undefined;
    const status = Io.Dir.cwd().readFile(io, "/proc/self/status", &buf) catch return null;
    const at = std.mem.indexOf(u8, status, field) orelse return null;
    var fields = std.mem.tokenizeAny(u8, status[at + field.len ..], " \t\n");
    const kb = std.fmt.parseInt(u64, fields.next() orelse return null, 10) catch return null;
    return kb * 1024;
}

/// The bytes the flat store's columns hold.
fn storeBytes(store: *const geom.GeometryStore) u64 {
    var bytes: u64 = 0;
    inline for (@typeInfo(geom.GeometryStore).@"struct".field_names) |name| {
        const col = @field(store, name);
        bytes += col.capacity * @sizeOf(@TypeOf(col.items[0]));
    }
    return bytes;
}

/// Milliseconds since `clock`, which moves to now.
fn lap(io: Io, clock: *Io.Timestamp) f64 {
    const now = Io.Timestamp.now(io, .awake);
    const ns = clock.durationTo(now).nanoseconds;
    clock.* = now;
    return @as(f64, @floatFromInt(ns)) / std.time.ns_per_ms;
}
