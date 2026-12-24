//! Waivers keyed by what a finding is about (report E41): `waive <rule>
//! net "<glob>"`, `device "<glob>"` and `path (x, y) (x, y)`, beside the
//! layer-keyed `waive <rule> <layer>`. In: a run's loaded layout, its
//! extraction and a finding row. Out: whether a key covers the row, and a
//! waiver's own deck line, which names it when it covers nothing.
//!
//! What a finding is about. Its net: the name its subject gives (a netlist
//! run), else every label name of the net of either of its shapes. Its
//! device: the name its subject gives, else the layout name of the device
//! whose marker is either of its shapes, as the extracted netlist names it
//! when no reference does (`M3`, `R0`; subckt_build.layoutName). Its path:
//! its two shapes, one point on each, in either order. A finding with no
//! net, device or second shape is covered by no key of that kind.
//!
//! Contents:
//! - `pub const Waiver = union(enum) { layer, key }`
//! - `pub const Keys = struct`, `matches(k, gpa: Allocator, v: *const Violations, row: u32, key: WaiverKey) Allocator.Error!bool`
//! - `pub fn writeLines(w: *std.Io.Writer, gpa: Allocator, k: *Keys, v: *const Violations) (std.Io.Writer.Error || Allocator.Error)!u32`
//! - `pub fn lineOf(arena: Allocator, loaded: *const Loaded, rule: StrId, waiver: Waiver) Allocator.Error![]const u8`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Point = geom.Point;
const PolyId = geom.PolyId;
const StrId = geom.StrId;
const ingest = @import("ingest");
const globMatches = ingest.globMatches;
const WaiverKey = ingest.deck.WaiverKey;
const check = @import("check");
const report = check.report;
const Violations = report.Violations;
const Loaded = @import("load.zig").Loaded;
const Extracted = @import("extracted.zig").Extracted;
const layoutName = @import("subckt_build.zig").layoutName;

/// A waiver as `lineOf` prints it: layer-keyed or keyed.
pub const Waiver = union(enum) { layer: geom.LayerId, key: WaiverKey };

/// What a run's keys read, built once per run; the device names on first
/// use.
pub const Keys = struct {
    loaded: *const Loaded,
    extracted: *const Extracted,
    /// Each device marker's device, and each device's layout name.
    marker_device: std.AutoHashMapUnmanaged(PolyId, u32) = .empty,
    device_name: std.ArrayList([]const u8) = .empty,
    named: bool = false,

    /// Whether `key` covers finding `row` of `v`. Allocates the device
    /// names in `gpa` on first use (an arena: they are never freed).
    pub fn matches(k: *Keys, gpa: Allocator, v: *const Violations, row: u32, key: WaiverKey) Allocator.Error!bool {
        const shapes = [2]PolyId{ k.stored(v.shape_a.items[row]), k.stored(v.shape_b.items[row]) };
        const subject = v.subjectOf(row);
        switch (key) {
            .net => |glob| {
                if (subject) |s| return s.what == .net and globMatches(glob, k.loaded.strings.resolve(s.name));
                const nets = &k.extracted.nets;
                for (shapes) |p| {
                    if (@backingInt(p) >= nets.poly_net.items.len) continue;
                    const net = nets.netOf(p);
                    if (@backingInt(net) >= nets.netCount()) continue;
                    for (k.extracted.ports.namesOf(net)) |n| if (globMatches(glob, k.loaded.strings.resolve(n))) return true;
                }
                return false;
            },
            .device => |glob| {
                if (subject) |s| return s.what == .device and globMatches(glob, k.loaded.strings.resolve(s.name));
                try k.nameDevices(gpa);
                for (shapes) |p| {
                    const d = k.marker_device.get(p) orelse continue;
                    if (globMatches(glob, k.device_name.items[d])) return true;
                }
                return false;
            },
            .path => |ends| {
                const store = &k.loaded.store;
                for (shapes) |p| if (@backingInt(p) >= store.polyCount()) return false;
                const e: [2]Point = .{ .{ .x = ends[0][0], .y = ends[0][1] }, .{ .x = ends[1][0], .y = ends[1][1] } };
                const straight = store.polyContainsPoint(shapes[0], e[0]) and store.polyContainsPoint(shapes[1], e[1]);
                const crossed = store.polyContainsPoint(shapes[0], e[1]) and store.polyContainsPoint(shapes[1], e[0]);
                return straight or crossed;
            },
        }
    }

    /// The name a waiver file keys finding `row` by, or null.
    fn nameOf(k: *Keys, gpa: Allocator, v: *const Violations, row: u32) Allocator.Error!?Named {
        // A label on no shape is on no net a waiver could name.
        if (v.subjectOf(row)) |s| return if (s.what == .label) null else .{ .what = s.what, .name = k.loaded.strings.resolve(s.name) };
        const nets = &k.extracted.nets;
        const a = k.stored(v.shape_a.items[row]);
        if (@backingInt(a) < nets.poly_net.items.len) {
            const net = nets.netOf(a);
            if (@backingInt(net) < nets.netCount()) {
                const names = k.extracted.ports.namesOf(net);
                if (names.len > 0) return .{ .what = .net, .name = k.loaded.strings.resolve(names[0]) };
            }
        }
        try k.nameDevices(gpa);
        for ([_]PolyId{ a, k.stored(v.shape_b.items[row]) }) |p| if (k.marker_device.get(p)) |d| return .{ .what = .device, .name = k.device_name.items[d] };
        return null;
    }

    /// The store's row of a finding's shape, which nets and markers go by.
    fn stored(k: *const Keys, shape: PolyId) PolyId {
        return if (k.loaded.early) |*e| e.stored(&k.loaded.store, shape) else shape;
    }

    fn nameDevices(k: *Keys, gpa: Allocator) Allocator.Error!void {
        if (k.named) return;
        k.named = true;
        const devices = &k.extracted.devices;
        for (devices.marker.items, devices.kind.items, devices.model.items, 0..) |m, kind, model, d| {
            try k.marker_device.put(gpa, m, @intCast(d));
            const pins = devices.terminalsOf(@fromBackingInt(@as(u32, @intCast(d)))).nets.len;
            try k.device_name.append(gpa, try layoutName(gpa, kind, k.loaded.deck.deck.devices.calls(model), pins, d));
        }
        assert(k.device_name.items.len == devices.marker.items.len);
    }
};

/// What a waiver file keys a finding by.
const Named = struct { what: report.Subject.What, name: []const u8 };

/// A waiver file for every finding of `v`: one `waive` line per finding,
/// keyed by its device when it names one, else by its net (its subject's,
/// else its first shape's net's first name), else by the device whose
/// marker it lies on; each line once, in row order. Returns how many
/// findings no key names (no net or device, or a name with `*`, `?` or
/// `"`, which a glob in quotes cannot state), which the file leaves out.
/// The file is deck text: `include` it, or append it to the deck.
pub fn writeLines(w: *std.Io.Writer, gpa: Allocator, k: *Keys, v: *const Violations) (std.Io.Writer.Error || Allocator.Error)!u32 {
    var seen: std.StringHashMapUnmanaged(void) = .empty;
    defer seen.deinit(gpa);
    var left: u32 = 0;
    for (0..v.len()) |i| {
        const row: u32 = @intCast(i);
        const id = k.loaded.strings.resolve(v.rule.items[row]);
        const named = try k.nameOf(gpa, v, row) orelse {
            left += 1;
            continue;
        };
        if (std.mem.indexOfAny(u8, named.name, "*?\"") != null) {
            left += 1;
            continue;
        }
        const line = try std.fmt.allocPrint(gpa, "waive {s} {s} \"{s}\"\n", .{ id, @tagName(named.what), named.name });
        if ((try seen.getOrPut(gpa, line)).found_existing) continue;
        try w.writeAll(line);
    }
    return left;
}

/// The deck line that states `waiver` of `rule`, as print writes it, a
/// path's points in nm.
pub fn lineOf(arena: Allocator, loaded: *const Loaded, rule: StrId, waiver: Waiver) Allocator.Error![]const u8 {
    const id = loaded.strings.resolve(rule);
    return switch (waiver) {
        .layer => |l| std.fmt.allocPrint(arena, "waive {s} {s}", .{ id, loaded.strings.resolve(loaded.deck.deck.layers.name(l)) }),
        .key => |key| switch (key) {
            .net => |g| std.fmt.allocPrint(arena, "waive {s} net \"{s}\"", .{ id, g }),
            .device => |g| std.fmt.allocPrint(arena, "waive {s} device \"{s}\"", .{ id, g }),
            .path => |e| std.fmt.allocPrint(arena, "waive {s} path ({d}nm, {d}nm) ({d}nm, {d}nm)", .{ id, nm(loaded, e[0][0]), nm(loaded, e[0][1]), nm(loaded, e[1][0]), nm(loaded, e[1][1]) }),
        },
    };
}

// ---- private ----

fn nm(loaded: *const Loaded, d: geom.Dbu) f64 {
    return loaded.grid.toLength(d).raw;
}
