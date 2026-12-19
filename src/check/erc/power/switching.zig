//! When and how hard each load switches, as current pulses on a posed
//! grid (catalog ERC-E11, report E22). In: the grid, the intent's
//! `dynamic` entries and, optionally, an `Activity` (timing windows or a
//! value change dump placed on the grid's instances). Out: each node's
//! decap and the pulses added to a `Posed` circuit, and the window to walk.
//!
//! Every load on a net whose limits state `dynamic` moves, per switching
//! event, the charge `Q = I T / α` (its current times the clock period over
//! the toggle rate), as a triangle: its pulse. A load is one simulated
//! terminal where the grid has them (its instance names it), else one
//! node's budget share. Where the activity names the load's instance it
//! places the pulses: a window puts one triangle over `[start, start +
//! width]`; a dump puts one `rise_time_ps` wide at each toggle. Every other
//! load switches once at time 0 with the rest: the worst phase, the
//! vectorless walk's. Each node holds the net's `decap_pf` in proportion
//! to its share of the net's switching current.
//!
//! `placeInto` names the activity's instances: a dump variable belongs to
//! the instance its scope path names (`u1.out` to `u1`; a variable of the
//! top scope, with no instance, is not read), and the instance switches at
//! each distinct time any of its variables toggles; a window row names its
//! instance, or a glob (`*`, `?`) names every instance it matches, the
//! first row naming an instance placing it. An instance named by both
//! reads the dump. A name that is no
//! instance of the grid's loads is refused, coded: E4007 a dump scope,
//! E4008 a window row (a glob matching none).
//!
//! Contents:
//! - `pub const Activity = struct`, `rowOf(a, instance: StrId) ?usize`, `pub const Mode = enum(u8) { window, toggles }`
//! - `pub const Unplaced = struct { code: []const u8, name: []const u8 }`
//! - `pub fn placeInto(arena: Allocator, strings: *const StrTable, loads: []const Load, dump: ?*const Dump, windows: ?*const Windows, out: *Activity,
//!   unplaced: *Unplaced) error{ Unplaced, OutOfMemory }!void`
//! - `pub fn decapInto(gpa: Allocator, grid: *const PowerGrid, intent: *const IntentMap, out: *std.ArrayList(f64)) Allocator.Error!void`
//! - `pub fn pulsesInto(gpa: Allocator, grid: *const PowerGrid, intent: *const IntentMap, activity: ?*const Activity, posed: *Posed) Allocator.Error!f64`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const StrId = geom.StrId;
const StrTable = geom.StrTable;
const ingest = @import("ingest");
const Dump = ingest.vcd.Dump;
const Windows = ingest.windows.Windows;
const IntentMap = @import("../facts.zig").IntentMap;
const grid_ = @import("grid.zig");
const PowerGrid = grid_.PowerGrid;
const Load = @import("../../report.zig").Load;
const Posed = @import("package.zig").Posed;

/// Switching activity on the grid's instances, rows ascending by
/// `instance`: a window (`start`, `width`, ps) or a run of toggle times
/// (CSR). Its slices are the caller's.
pub const Activity = struct {
    instance: []const StrId = &.{},
    mode: []const Mode = &.{},
    start_ps: []const f64 = &.{},
    width_ps: []const f64 = &.{},
    toggle_start: []const u32 = &.{0},
    toggle_ps: []const f64 = &.{},
    /// The dump's last time, ps (0 without a dump).
    end_ps: f64 = 0.0,

    /// The row naming `instance`, if any.
    pub fn rowOf(a: *const Activity, instance: StrId) ?usize {
        const k = std.sort.lowerBound(StrId, a.instance, instance, orderId);
        return if (k < a.instance.len and a.instance[k] == instance) k else null;
    }
};

/// How an instance's pulses are placed.
pub const Mode = enum(u8) { window, toggles };

/// The name `placeInto` could not place, and its code (module doc).
pub const Unplaced = struct { code: []const u8 = "", name: []const u8 = "" };

/// Fills `out`, in `arena`, with the activity `dump` and `windows` place
/// on the instances `loads` name (the simulated terminals'; module doc).
pub fn placeInto(arena: Allocator, strings: *const StrTable, loads: []const Load, dump: ?*const Dump, windows: ?*const Windows, out: *Activity, unplaced: *Unplaced) error{ Unplaced, OutOfMemory }!void {
    assert(dump != null or windows != null);
    var known: std.AutoArrayHashMapUnmanaged(StrId, void) = .empty;
    for (loads) |load| try known.put(arena, load.instance, {});
    var times: std.AutoArrayHashMapUnmanaged(StrId, std.ArrayList(f64)) = .empty;
    if (dump) |d| for (d.name, 0..) |name, v| {
        const dot = std.mem.lastIndexOfScalar(u8, name, '.') orelse continue;
        const id = try instanceNamed(strings, &known, name[0..dot], "E4007", unplaced);
        const row = try times.getOrPut(arena, id);
        if (!row.found_existing) row.value_ptr.* = .empty;
        try row.value_ptr.appendSlice(arena, d.togglesOf(@intCast(v)));
    };
    var window: std.AutoArrayHashMapUnmanaged(StrId, [2]f64) = .empty;
    if (windows) |w| for (w.name, w.start_ps, w.width_ps) |name, start, width| {
        if (std.mem.indexOfAny(u8, name, "*?") == null) {
            const row = try window.getOrPut(arena, try instanceNamed(strings, &known, name, "E4008", unplaced));
            if (!row.found_existing) row.value_ptr.* = .{ start, width };
            continue;
        }
        var matched = false;
        for (known.keys()) |id| if (ingest.globMatches(name, strings.resolve(id))) {
            matched = true;
            const row = try window.getOrPut(arena, id);
            if (!row.found_existing) row.value_ptr.* = .{ start, width };
        };
        if (!matched) {
            unplaced.* = .{ .code = "E4008", .name = name };
            return error.Unplaced;
        }
    };
    var ids: std.ArrayList(StrId) = .empty;
    try ids.appendSlice(arena, times.keys());
    for (window.keys()) |id| if (!times.contains(id)) try ids.append(arena, id);
    std.mem.sort(StrId, ids.items, {}, lessId);
    const n = ids.items.len;
    const mode = try arena.alloc(Mode, n);
    const start = try arena.alloc(f64, n);
    const width = try arena.alloc(f64, n);
    var toggle_start: std.ArrayList(u32) = .empty;
    try toggle_start.append(arena, 0);
    var toggle_ps: std.ArrayList(f64) = .empty;
    for (ids.items, mode, start, width) |id, *m, *s, *w| {
        m.*, s.*, w.* = .{ .toggles, 0.0, 0.0 };
        if (times.getPtr(id)) |list| {
            std.mem.sort(f64, list.items, {}, std.sort.asc(f64));
            for (list.items, 0..) |t, k| if (k == 0 or t != list.items[k - 1]) try toggle_ps.append(arena, t);
        } else {
            const at = window.get(id).?;
            m.*, s.*, w.* = .{ .window, at[0], at[1] };
        }
        try toggle_start.append(arena, @intCast(toggle_ps.items.len));
    }
    out.* = .{ .instance = ids.items, .mode = mode, .start_ps = start, .width_ps = width, .toggle_start = toggle_start.items, .toggle_ps = toggle_ps.items, .end_ps = if (dump) |d| d.end_ps else 0.0 };
    assert(out.toggle_start.len == n + 1);
}

/// Each node's decap, pF: its net's `decap_pf` times its share of the
/// net's switching current; zero off a `dynamic` net.
pub fn decapInto(gpa: Allocator, grid: *const PowerGrid, intent: *const IntentMap, out: *std.ArrayList(f64)) Allocator.Error!void {
    const nodes = grid.nodeCount();
    out.clearRetainingCapacity();
    try out.appendNTimes(gpa, 0.0, nodes);
    var nets: std.AutoArrayHashMapUnmanaged(@TypeOf(grid.node_net.items[0]), f64) = .empty;
    defer nets.deinit(gpa);
    for (grid.node_net.items, grid.node_load.items) |net, load| {
        if (intent.limitsOf(net).dynamic == null) continue;
        const got = try nets.getOrPutValue(gpa, net, 0.0);
        got.value_ptr.* += @abs(load.raw);
    }
    for (grid.node_net.items, grid.node_load.items, out.items) |net, load, *pf| {
        const s = intent.limitsOf(net).dynamic orelse continue;
        const total = nets.get(net).?;
        if (total > 0.0) pf.* = s.decap_pf * @abs(load.raw) / total;
    }
    assert(out.items.len == nodes);
}

/// Adds every load's pulses to `posed` (module doc) and lists each feed's;
/// returns the window to walk, ps: the longest clock period of a
/// switching net, the dump's end, or the last pulse's end.
pub fn pulsesInto(gpa: Allocator, grid: *const PowerGrid, intent: *const IntentMap, activity: ?*const Activity, posed: *Posed) Allocator.Error!f64 {
    var window: f64 = if (activity) |a| a.end_ps else 0.0;
    const simulated = grid.term_node.items.len > 0;
    const loads = if (simulated) grid.term_node.items.len else grid.nodeCount();
    for (0..loads) |row| {
        const node: u32 = if (simulated) grid.term_node.items[row] else @intCast(row);
        const load = if (simulated) grid.term_load.items[row].raw else grid.node_load.items[row].raw;
        const s = intent.limitsOf(grid.node_net.items[node]).dynamic orelse continue;
        window = @max(window, s.clock_period_ps);
        if (load == 0.0) continue;
        // µA · ps: the charge per event, signed as the load.
        const charge = load * s.clock_period_ps / s.toggle_rate;
        const placed: ?usize = if (simulated and activity != null) activity.?.rowOf(grid.term_name.items[row].instance) else null;
        const at = placed orelse {
            window = @max(window, try triangle(gpa, posed, node, 0.0, s.rise_time_ps, charge));
            continue;
        };
        const a = activity.?;
        switch (a.mode[at]) {
            .window => window = @max(window, try triangle(gpa, posed, node, a.start_ps[at], a.width_ps[at], charge)),
            .toggles => for (a.toggle_ps[a.toggle_start[at]..a.toggle_start[at + 1]]) |t| {
                window = @max(window, try triangle(gpa, posed, node, t, s.rise_time_ps, charge));
            },
        }
    }
    try posed.indexPulses(gpa);
    assert(window >= 0.0 and std.math.isFinite(window));
    return window;
}

// ---- private ----

/// One triangle carrying `charge` over `[start, start + base]`; its end.
fn triangle(gpa: Allocator, posed: *Posed, node: u32, start: f64, base: f64, charge: f64) Allocator.Error!f64 {
    assert(base > 0.0);
    try posed.addPulse(gpa, node, start, base / 2.0, 0.0, base / 2.0, 2.0 * charge / base);
    return start + base;
}

/// `name`'s id, if an instance of the grid's loads carries it; else
/// refused with `code`.
fn instanceNamed(strings: *const StrTable, known: *const std.AutoArrayHashMapUnmanaged(StrId, void), name: []const u8, code: []const u8, unplaced: *Unplaced) error{Unplaced}!StrId {
    assert(name.len > 0 and code.len == 5);
    const id = strings.get(name);
    if (id == null or !known.contains(id.?)) {
        unplaced.* = .{ .code = code, .name = name };
        return error.Unplaced;
    }
    return id.?;
}

fn lessId(_: void, a: StrId, b: StrId) bool {
    return @backingInt(a) < @backingInt(b);
}

fn orderId(a: StrId, b: StrId) std.math.Order {
    return std.math.order(@backingInt(a), @backingInt(b));
}

// ---- tests ----

test "every activity code this file spells is in the shared list" {
    // Oracle: ingest/vcd.zig `activity_codes`, the list its test checks
    // against the deck's diagnostic codes.
    try std.testing.expectEqual(@as(?[]const u8, null), ingest.vcd.unlistedCode(@embedFile("switching.zig")));
}
