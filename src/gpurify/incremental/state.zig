//! The incremental state (catalog FLOW-008, gap report S11): what one run
//! leaves for the next, in memory (`State`) and as bytes (`encode`,
//! `decode`). In: the keys of the run's inputs, one hash per polygon row of
//! its store, and per cached DRC rule its regions with their findings. Out:
//! the state file's bytes; and back, a `State` or why none can be used.
//!
//! A region is a union of whole clusters of one rule's rows (cache.zig):
//! its rows as indices into `rows` (the store's flat order, ascending), the
//! `examined` count the rule reported on the region alone, and its
//! findings with each shape column holding a row's place in the region
//! (`no_shape` for none). A rule that reads nets (cache.zig's
//! `net_regions` route) also holds each row's net class: the place in its
//! region of the first row on the same net, `no_class` for a row on no
//! net, so a region is reused only while its rows' nets part them the same
//! way. Nothing in a state names a path, a time, a
//! thread count or an interned id: the same inputs give the same bytes.
//!
//! The file, little-endian throughout: `magic`, the format (u32), the
//! tool version (u16 length, bytes), the deck, options and layout keys
//! (16 bytes each), the body's length (u64), a digest (16 bytes: BLAKE3
//! of every byte before it, then of the body), then the body: the row
//! hashes (u32 count, u128 each); the rules (u32 count), each its name
//! (u16 length, bytes), its reach (i64), whether it holds net classes (u8),
//! its region count (u32), the region offsets (count + 1, u32), the region
//! rows (u32), with net classes one more u32 per row, the `examined`
//! counts (u64),
//! the finding offsets (count + 1, u32), then the findings column by
//! column (layer u16, severity u8, measurement kind u8, point i64 x and y,
//! measured and limit i128, the two shapes u32) and their markers (u32
//! count; row u32, shape u8 and first point u32 each; u32 point count, i64
//! x and y each).
//!
//! `decode` reads nothing it has not bounded: a short file is `truncated`,
//! a digest, an offset, an enum or a value out of its range is `corrupt`,
//! another format or tool version is `stale`; each names why. The caller
//! compares the keys (cli/incremental.zig) and refuses another deck's or
//! another option set's state by name.
//!
//! Contents:
//! - `pub const magic`, `pub const format: u32`, `pub const Keys = struct { deck, options, layout }`, `pub const no_class`
//! - `pub const Rule = struct`, `Rule.init`, `Rule.regionCount`, `Rule.rowsOf`, `Rule.classesOf`, `Rule.foundOf`, `Rule.addRegion`
//! - `pub const State = struct { keys, rows, rules }`, `State.find(s, name) ?*const Rule`
//! - `pub const Decoded = union(enum) { ok, truncated, corrupt, stale }`
//! - `pub fn encode(arena: Allocator, state: *const State, tool_version: []const u8) Allocator.Error![]u8`
//! - `pub fn decode(arena: Allocator, bytes: []const u8, tool_version: []const u8) Allocator.Error!Decoded`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Point = geom.Point;
const PolyId = geom.PolyId;
const check = @import("check");
const report = check.report;
const Violations = report.Violations;
const keys = @import("keys.zig");
const Key = keys.Key;

/// The file's first bytes.
pub const magic = "gpurify incremental state\n";

/// The layout of the bytes after `magic`; a reader refuses any other.
pub const format: u32 = 2;

/// The net class of a row on no net.
pub const no_class: u32 = std.math.maxInt(u32);

/// What a state was written for: the deck, the options and the layout
/// (keys.zig).
pub const Keys = struct { deck: Key = @splat(0), options: Key = @splat(0), layout: Key = @splat(0) };

/// One cached rule: its regions, CSR. Invariant: `start` and `found_start`
/// hold one offset more than there are regions, starting at 0; every
/// region's rows ascend; `found`'s shape columns hold places in the region
/// or `no_shape`; `found` carries no sparse column but markers.
pub const Rule = struct {
    /// The rule's deck id, as text.
    name: []const u8,
    /// The reach its regions were clustered at; a region is reused only
    /// under the same reach.
    halo: i64,
    /// Whether `net_class` holds one class per row of `rows`.
    nets: bool = false,
    start: std.ArrayList(u32) = .empty,
    rows: std.ArrayList(u32) = .empty,
    net_class: std.ArrayList(u32) = .empty,
    examined: std.ArrayList(u64) = .empty,
    found_start: std.ArrayList(u32) = .empty,
    /// The findings; `rule` holds a placeholder the reader overwrites.
    found: Violations = .{},

    /// A rule with no region yet.
    pub fn init(arena: Allocator, name: []const u8, halo: i64, nets: bool) Allocator.Error!Rule {
        assert(halo >= 0);
        var r: Rule = .{ .name = try arena.dupe(u8, name), .halo = halo, .nets = nets };
        try r.start.append(arena, 0);
        try r.found_start.append(arena, 0);
        return r;
    }

    /// How many regions the rule holds.
    pub fn regionCount(r: *const Rule) u32 {
        assert(r.start.items.len == r.found_start.items.len);
        return @intCast(r.start.items.len - 1);
    }

    /// Region `k`'s rows, as state row indices, ascending.
    pub fn rowsOf(r: *const Rule, k: u32) []const u32 {
        assert(k < r.regionCount());
        return r.rows.items[r.start.items[k]..r.start.items[k + 1]];
    }

    /// Region `k`'s net classes, one per row; asserts the rule holds them.
    pub fn classesOf(r: *const Rule, k: u32) []const u32 {
        assert(r.nets and k < r.regionCount());
        return r.net_class.items[r.start.items[k]..r.start.items[k + 1]];
    }

    /// Region `k`'s findings: rows `[0]` to `[1]` of `found`.
    pub fn foundOf(r: *const Rule, k: u32) [2]u32 {
        assert(k < r.regionCount());
        return .{ r.found_start.items[k], r.found_start.items[k + 1] };
    }

    /// Appends a region: `rows` (ascending), with nets their classes, its
    /// `examined` count and rows `from[0]..from[1]` of `found_in`, whose
    /// shapes are places in `rows`. Asserts each shape names a place or
    /// none, and classes given exactly when the rule holds them.
    pub fn addRegion(r: *Rule, arena: Allocator, rows: []const u32, classes: ?[]const u32, examined: u64, found_in: *const Violations, from: [2]u32) Allocator.Error!void {
        assert(rows.len > 0);
        assert(r.nets == (classes != null));
        for (rows[1..], rows[0 .. rows.len - 1]) |b, a| assert(a < b);
        if (classes) |c| {
            assert(c.len == rows.len);
            try r.net_class.appendSlice(arena, c);
        }
        try r.rows.appendSlice(arena, rows);
        try r.start.append(arena, @intCast(r.rows.items.len));
        try r.examined.append(arena, examined);
        for (from[0]..from[1]) |row| {
            for ([_]PolyId{ found_in.shape_a.items[row], found_in.shape_b.items[row] }) |s| assert(s == report.no_shape or @backingInt(s) < rows.len);
            try r.found.pushRow(arena, found_in, @intCast(row));
        }
        try r.found_start.append(arena, r.found.len());
    }
};

/// One run's state, in an arena.
pub const State = struct {
    keys: Keys = .{},
    /// One hash per polygon row of the store (keys.row), in flat order.
    rows: std.ArrayList(u128) = .empty,
    rules: std.ArrayList(Rule) = .empty,

    /// The cached rule named `name`, or null.
    pub fn find(s: *const State, name: []const u8) ?*const Rule {
        for (s.rules.items) |*r| if (std.mem.eql(u8, r.name, name)) return r;
        return null;
    }
};

/// What `decode` made of a file: a state, or why there is none.
pub const Decoded = union(enum) {
    ok: State,
    /// Shorter than its header says.
    truncated,
    /// Not a state file, or its bytes do not match their digest, or a
    /// value lies outside its range: the reason.
    corrupt: []const u8,
    /// Written by another format or another GPurify version: which.
    stale: []const u8,
};

/// A placeholder rule id for findings held in a state.
const held_rule: geom.StrId = @fromBackingInt(0);

/// The longest header past `magic`: format, version, keys, length, digest.
const header_fixed = 4 + 2 + 3 * 16 + 8 + 16;

/// Appends little-endian values to a byte list.
const Out = struct {
    arena: Allocator,
    out: *std.ArrayList(u8),

    fn int(o: Out, comptime T: type, v: T) Allocator.Error!void {
        var buf: [@sizeOf(T)]u8 = undefined;
        std.mem.writeInt(T, &buf, v, .little);
        try o.out.appendSlice(o.arena, &buf);
    }

    fn ints(o: Out, comptime T: type, vs: []const T) Allocator.Error!void {
        try o.out.ensureUnusedCapacity(o.arena, vs.len * @sizeOf(T));
        for (vs) |v| try o.int(T, v);
    }
};

/// Reads little-endian values, never past the end.
const In = struct {
    bytes: []const u8,
    at: usize,

    const Error = error{ Short, Range };

    fn take(i: *In, n: usize) Error![]const u8 {
        if (i.bytes.len - i.at < n) return error.Short;
        defer i.at += n;
        return i.bytes[i.at..][0..n];
    }

    fn int(i: *In, comptime T: type) Error!T {
        return std.mem.readInt(T, (try i.take(@sizeOf(T)))[0..@sizeOf(T)], .little);
    }

    /// `n` values of `T`, bounded by the bytes left before allocating.
    fn ints(i: *In, arena: Allocator, comptime T: type, n: usize) (Error || Allocator.Error)![]T {
        if ((i.bytes.len - i.at) / @sizeOf(T) < n) return error.Short;
        const out = try arena.alloc(T, n);
        for (out) |*v| v.* = try i.int(T);
        return out;
    }
};

/// `state` as the file's bytes (module doc), in `arena`.
pub fn encode(arena: Allocator, state: *const State, tool_version: []const u8) Allocator.Error![]u8 {
    assert(tool_version.len <= std.math.maxInt(u16));
    var body: std.ArrayList(u8) = .empty;
    const w: Out = .{ .arena = arena, .out = &body };
    try w.int(u32, @intCast(state.rows.items.len));
    try w.ints(u128, state.rows.items);
    try w.int(u32, @intCast(state.rules.items.len));
    for (state.rules.items) |*r| {
        assert(r.found.fix_row.items.len == 0 and r.found.prop_row.items.len == 0 and r.found.label_row.items.len == 0);
        assert(r.found.load_row.items.len == 0 and r.found.subject_row.items.len == 0);
        try w.int(u16, @intCast(r.name.len));
        try body.appendSlice(arena, r.name);
        try w.int(i64, r.halo);
        try w.int(u8, @intFromBool(r.nets));
        try w.int(u32, r.regionCount());
        try w.ints(u32, r.start.items);
        try w.ints(u32, r.rows.items);
        if (r.nets) try w.ints(u32, r.net_class.items);
        try w.ints(u64, r.examined.items);
        try w.ints(u32, r.found_start.items);
        try writeFound(w, &r.found);
    }
    var file: std.ArrayList(u8) = .empty;
    const f: Out = .{ .arena = arena, .out = &file };
    try file.appendSlice(arena, magic);
    try f.int(u32, format);
    try f.int(u16, @intCast(tool_version.len));
    try file.appendSlice(arena, tool_version);
    for ([_]Key{ state.keys.deck, state.keys.options, state.keys.layout }) |k| try file.appendSlice(arena, &k);
    try f.int(u64, body.items.len);
    try file.appendSlice(arena, &digestOf(file.items, body.items));
    try file.appendSlice(arena, body.items);
    assert(file.items.len == magic.len + header_fixed + tool_version.len + body.items.len);
    return file.items;
}

/// The state in `bytes`, in `arena`, or why there is none (module doc).
/// Fails only for memory.
pub fn decode(arena: Allocator, bytes: []const u8, tool_version: []const u8) Allocator.Error!Decoded {
    if (!std.mem.startsWith(u8, bytes, magic)) return .{ .corrupt = "not an incremental state (no header)" };
    var in: In = .{ .bytes = bytes, .at = magic.len };
    const got_format = in.int(u32) catch return .truncated;
    if (got_format != format) return .{ .stale = try std.fmt.allocPrint(arena, "state format {d}, this build reads format {d}", .{ got_format, format }) };
    const version_len = in.int(u16) catch return .truncated;
    const version = in.take(version_len) catch return .truncated;
    var state: State = .{};
    state.keys.deck = (in.take(16) catch return .truncated)[0..16].*;
    state.keys.options = (in.take(16) catch return .truncated)[0..16].*;
    state.keys.layout = (in.take(16) catch return .truncated)[0..16].*;
    const body_len = in.int(u64) catch return .truncated;
    const digest_at = in.at;
    const digest = in.take(16) catch return .truncated;
    if (bytes.len - in.at < body_len) return .truncated;
    if (bytes.len - in.at > body_len) return .{ .corrupt = "bytes past the end of the state" };
    if (!std.mem.eql(u8, digest, &digestOf(bytes[0..digest_at], bytes[in.at..]))) return .{ .corrupt = "the state's bytes do not match its digest" };
    if (!std.mem.eql(u8, version, tool_version)) return .{ .stale = try std.fmt.allocPrint(arena, "written by gpurify {s}, this is {s}", .{ version, tool_version }) };
    readBody(arena, &in, &state) catch |err| return switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        error.Short => .{ .corrupt = "a table runs past the end of the state" },
        error.Range => .{ .corrupt = "a value of the state lies outside its range" },
    };
    if (in.at != bytes.len) return .{ .corrupt = "bytes past the last table" };
    return .{ .ok = state };
}

// ---- private ----

fn digestOf(head: []const u8, body: []const u8) Key {
    var b3: std.crypto.hash.Blake3 = .init(.{});
    b3.update(head);
    b3.update(body);
    var out: Key = undefined;
    b3.final(&out);
    return out;
}

/// `v`'s columns (module doc).
fn writeFound(w: Out, v: *const Violations) Allocator.Error!void {
    const n = v.len();
    for (v.layer.items) |l| try w.int(u16, @backingInt(l));
    for (v.severity.items) |s| try w.int(u8, @backingInt(s));
    for (v.kind.items) |k| try w.int(u8, @backingInt(k));
    for (v.at.items) |p| {
        try w.int(i64, p.x);
        try w.int(i64, p.y);
    }
    try w.ints(i128, v.measured.items);
    try w.ints(i128, v.limit.items);
    for (v.shape_a.items) |s| try w.int(u32, @backingInt(s));
    for (v.shape_b.items) |s| try w.int(u32, @backingInt(s));
    assert(v.shape_b.items.len == n);
    try w.int(u32, @intCast(v.marker_row.items.len));
    try w.ints(u32, v.marker_row.items);
    for (v.marker_shape.items) |s| try w.int(u8, @backingInt(s));
    try w.ints(u32, v.marker_start.items);
    try w.int(u32, @intCast(v.marker_points.items.len));
    for (v.marker_points.items) |p| {
        try w.int(i64, p.x);
        try w.int(i64, p.y);
    }
}

/// The body after the header, into `state`, every offset and value checked.
fn readBody(arena: Allocator, in: *In, state: *State) (In.Error || Allocator.Error)!void {
    const row_count = try in.int(u32);
    state.rows = .fromOwnedSlice(try in.ints(arena, u128, row_count));
    const rule_count = try in.int(u32);
    // Each rule takes at least its 15 fixed bytes.
    if ((in.bytes.len - in.at) / 15 < rule_count) return error.Short;
    for (0..rule_count) |_| {
        const name = try in.take(try in.int(u16));
        const halo = try in.int(i64);
        if (halo < 0) return error.Range;
        const nets = try in.int(u8);
        if (nets > 1) return error.Range;
        var r = try Rule.init(arena, name, halo, nets == 1);
        const regions = try in.int(u32);
        if (regions == std.math.maxInt(u32)) return error.Range;
        r.start = .fromOwnedSlice(try in.ints(arena, u32, regions + 1));
        try offsets(r.start.items);
        r.rows = .fromOwnedSlice(try in.ints(arena, u32, r.start.items[regions]));
        if (r.nets) r.net_class = .fromOwnedSlice(try in.ints(arena, u32, r.start.items[regions]));
        r.examined = .fromOwnedSlice(try in.ints(arena, u64, regions));
        r.found_start = .fromOwnedSlice(try in.ints(arena, u32, regions + 1));
        try offsets(r.found_start.items);
        for (0..regions) |k| {
            const rows = r.rowsOf(@intCast(k));
            if (rows.len == 0) return error.Range;
            for (rows, 0..) |row, j| if (row >= row_count or (j > 0 and rows[j - 1] >= row)) return error.Range;
            // A class is the first place of its net: at or before its row's, and its own.
            if (r.nets) for (r.classesOf(@intCast(k)), 0..) |c, j| {
                if (c != no_class and (c > j or r.classesOf(@intCast(k))[c] != c)) return error.Range;
            };
        }
        try readFound(arena, in, &r);
        if (state.find(name) != null) return error.Range;
        try state.rules.append(arena, r);
    }
}

/// Offsets from 0, never falling.
fn offsets(o: []const u32) In.Error!void {
    if (o[0] != 0) return error.Range;
    for (o[1..], o[0 .. o.len - 1]) |b, a| if (b < a) return error.Range;
}

/// `r`'s findings, each shape a place in its region or none.
fn readFound(arena: Allocator, in: *In, r: *Rule) (In.Error || Allocator.Error)!void {
    const n = r.found_start.items[r.found_start.items.len - 1];
    const layer = try in.ints(arena, u16, n);
    const severity = try in.ints(arena, u8, n);
    const kind = try in.ints(arena, u8, n);
    const xy = try in.ints(arena, i64, 2 * @as(usize, n));
    const measured = try in.ints(arena, i128, n);
    const limit = try in.ints(arena, i128, n);
    const shape_a = try in.ints(arena, u32, n);
    const shape_b = try in.ints(arena, u32, n);
    const v = &r.found;
    for (0..r.regionCount()) |k| {
        const places = r.rowsOf(@intCast(k)).len;
        const from = r.foundOf(@intCast(k));
        for (from[0]..from[1]) |row| {
            const m: report.Measurement = .{ .kind = std.enums.fromInt(report.Kind, kind[row]) orelse return error.Range, .raw = measured[row] };
            const lim: report.Measurement = .{ .kind = m.kind, .raw = limit[row] };
            if (!m.isFinite() or !lim.isFinite()) return error.Range;
            for ([_]u32{ shape_a[row], shape_b[row] }) |s| if (s != std.math.maxInt(u32) and s >= places) return error.Range;
            try v.push(arena, .{
                .rule = held_rule,
                .layer = @fromBackingInt(layer[row]),
                .severity = std.enums.fromInt(report.Severity, severity[row]) orelse return error.Range,
                .at = .{ .x = xy[2 * row], .y = xy[2 * row + 1] },
                .measured = m,
                .limit = lim,
                .shape_a = @fromBackingInt(shape_a[row]),
                .shape_b = @fromBackingInt(shape_b[row]),
            });
        }
    }
    const marks = try in.int(u32);
    const marker_row = try in.ints(arena, u32, marks);
    const marker_shape = try in.ints(arena, u8, marks);
    const marker_start = try in.ints(arena, u32, marks);
    const point_count = try in.int(u32);
    const points = try in.ints(arena, i64, 2 * @as(usize, point_count));
    if (marks == 0 and point_count != 0) return error.Range;
    for (0..marks) |k| {
        const end = if (k + 1 < marks) marker_start[k + 1] else point_count;
        if (marker_row[k] >= n or (k > 0 and marker_row[k - 1] >= marker_row[k])) return error.Range;
        if ((k == 0 and marker_start[0] != 0) or marker_start[k] >= end or end > point_count) return error.Range;
        const shape = std.enums.fromInt(report.MarkerShape, marker_shape[k]) orelse return error.Range;
        const pts = try arena.alloc(Point, end - marker_start[k]);
        for (pts, marker_start[k]..) |*p, j| p.* = .{ .x = points[2 * j], .y = points[2 * j + 1] };
        if (!shape.fits(pts.len)) return error.Range;
        if (shape == .box and (pts[0].x > pts[1].x or pts[0].y > pts[1].y)) return error.Range;
        try v.setMarker(arena, marker_row[k], .{ .shape = shape, .points = pts });
    }
}
