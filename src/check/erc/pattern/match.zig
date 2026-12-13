//! The pattern matcher: every placement of one variant's parts on the
//! device graph's groups, one group per part and one net per pattern net,
//! both one-to-one; a part fits a group of its kind and one of its models,
//! a MOS's source and drain and a two-pin device's pins (a diode's aside)
//! either way round, a body (a MOS bulk, a resistor's or capacitor's third
//! pin) only when the part names one. A pattern's
//! own net must hold exactly its pattern degree of terminals (nothing else
//! touches it), an open one at least that many; an outer net may hold
//! more, and may be pinned to a net or to a supply role. Matches are kept
//! once per group set and outer nets.
//!
//! Cost: parts are placed in an order that keeps each next part on a net
//! already bound, so its candidates are that net's groups, pruned by kind,
//! model and the degree of each new own net; only a first part with no
//! pinned net looks at every group. A search is bounded by `max_steps`
//! candidate tries and `max_matches` matches, past either `error.Bounded`:
//! the caller refuses the row rather than report a partial answer.
//!
//! Contents:
//! - `pub const max_steps`, `max_matches`, `pub const Role = enum(u8) { any, power, ground }`
//! - `pub const Pin = struct { net: u32, role: Role }`, `Pin.free`
//! - `pub const Matches = struct`, `deinit`, `clear(m, gpa)`, `len(m) u32`, `groupsOf(m, k) []const u32`, `outerOf(m, k) []const u32`
//! - `pub fn matchesInto(gpa: Allocator, nl: *const Netlist, lib: *const Library, variant: u32, pins: []const Pin, roles: []const Role, limit: u32, out: *Matches) (Allocator.Error || error{Bounded})!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const DeviceKind = @import("ingest").deck.DeviceKind;
const graph = @import("graph.zig");
const Netlist = graph.Netlist;
const Library = @import("library.zig").Library;
const pat = @import("ingest").deck.pattern;
const StrIdT = @import("geom").StrId;

/// Candidate tries one search may make.
pub const max_steps: u32 = 1 << 20;
/// Matches one search may keep.
pub const max_matches: u32 = 1 << 12;

/// The supply role an outer net must hold, per design net: none asked,
/// a declared power supply, a declared ground.
pub const Role = enum(u8) { any, power, ground };

/// What an outer net must bind to: net `net` (or any, `graph.none`) of
/// role `role`.
pub const Pin = struct {
    net: u32,
    role: Role,

    /// No requirement.
    pub const free: Pin = .{ .net = graph.none, .role = .any };
};

/// The matches of one search: per match its variant, its group per part
/// (CSR by `group_start`) and its design net per outer net (CSR by
/// `outer_start`), in the order found.
pub const Matches = struct {
    variant: std.ArrayList(u32) = .empty,
    group_start: std.ArrayList(u32) = .empty,
    group: std.ArrayList(u32) = .empty,
    outer_start: std.ArrayList(u32) = .empty,
    outer: std.ArrayList(u32) = .empty,
    /// Each match's key (its groups ascending, then its outer nets), to
    /// keep a match once.
    seen: std.StringHashMapUnmanaged(void) = .empty,
    keys: std.heap.ArenaAllocator.State = .{},

    /// Frees every column.
    pub fn deinit(m: *Matches, gpa: Allocator) void {
        m.variant.deinit(gpa);
        m.group_start.deinit(gpa);
        m.group.deinit(gpa);
        m.outer_start.deinit(gpa);
        m.outer.deinit(gpa);
        m.seen.deinit(gpa);
        m.keys.promote(gpa).deinit();
    }

    /// Empties `m`, keeping its memory.
    pub fn clear(m: *Matches, gpa: Allocator) void {
        m.variant.clearRetainingCapacity();
        m.group_start.clearRetainingCapacity();
        m.group.clearRetainingCapacity();
        m.outer_start.clearRetainingCapacity();
        m.outer.clearRetainingCapacity();
        m.seen.clearRetainingCapacity();
        var keys = m.keys.promote(gpa);
        _ = keys.reset(.retain_capacity);
        m.keys = keys.state;
    }

    /// How many matches.
    pub fn len(m: *const Matches) u32 {
        return @intCast(m.variant.items.len);
    }

    /// Match `k`'s group per part.
    pub fn groupsOf(m: *const Matches, k: u32) []const u32 {
        return m.group.items[m.group_start.items[k]..m.group_start.items[k + 1]];
    }

    /// Match `k`'s design net per outer net.
    pub fn outerOf(m: *const Matches, k: u32) []const u32 {
        return m.outer.items[m.outer_start.items[k]..m.outer_start.items[k + 1]];
    }
};

const Search = struct {
    gpa: Allocator,
    nl: *const Netlist,
    lib: *const Library,
    variant: u32,
    from: u32,
    count: u32 = 0,
    pins: []const Pin,
    roles: []const Role,
    degrees: []const u8 = &.{},
    /// How many own nets after the outer ones are open.
    open: u8 = 0,
    limit: u32,
    out: *Matches,
    steps: u32 = 0,
    order: [pat.max_expanded]u32 = undefined,
    group: [pat.max_expanded]u32 = undefined,
    /// Pattern net -> design net, `graph.none` while unbound.
    bound: [pat.max_expanded * pat.max_terminals]u32 = undefined,

    /// Breadth first from part `first` over the variant's shared nets.
    fn orderFrom(s: *Search, first: u32) void {
        var placed: [pat.max_expanded]bool = @splat(false);
        s.order[0] = first;
        placed[first] = true;
        var n: u32 = 1;
        var at: u32 = 0;
        while (at < n) : (at += 1) {
            const here = s.lib.termsOf(s.from + s.order[at]);
            for (0..s.count) |i| if (!placed[i]) {
                const shares = for (s.lib.termsOf(s.from + @as(u32, @intCast(i)))) |net| {
                    if (std.mem.indexOfScalar(u8, here, net) != null) break true;
                } else false;
                if (shares) {
                    s.order[n] = @intCast(i);
                    placed[i] = true;
                    n += 1;
                }
            };
        }
        // A pattern is connected (the deck refuses one that is not).
        assert(n == s.count);
    }

    fn place(s: *Search, depth: u32) (Allocator.Error || error{Bounded})!void {
        if (s.out.len() >= s.limit) return;
        if (depth == s.count) return s.record();
        const part = s.from + s.order[depth];
        const terms = s.lib.termsOf(part);
        // Candidates: the groups on a bound net of this part, else every group.
        const anchor: ?u32 = for (terms) |net| {
            if (s.bound[net] != graph.none) break s.bound[net];
        } else for (terms) |net| {
            if (net < s.pins.len and s.pins[net].net != graph.none) break s.pins[net].net;
        } else null;
        if (anchor) |a| {
            const on = s.nl.groupsOn(a);
            for (on, 0..) |g, i| {
                if (i > 0 and on[i - 1] == g) continue; // a group twice on one net
                try s.tryGroup(depth, part, g);
            }
        } else for (0..s.nl.len()) |g| try s.tryGroup(depth, part, @intCast(g));
    }

    fn tryGroup(s: *Search, depth: u32, part: u32, g: u32) (Allocator.Error || error{Bounded})!void {
        s.steps += 1;
        if (s.steps > max_steps) return error.Bounded;
        const kind = s.lib.kind.items[part];
        if (s.nl.kind.items[g] != kind) return;
        if (std.mem.indexOfScalar(StrIdT, s.lib.modelsOf(part), s.nl.model.items[g]) == null) return;
        for (s.order[0..depth]) |i| if (s.group[i] == g) return;
        const terms = s.lib.termsOf(part);
        const nets = s.nl.termsOf(g);
        const fits = switch (kind) {
            .mos => nets.len == terms.len or (terms.len == 3 and nets.len == 4),
            .resistor, .capacitor => nets.len == terms.len or (terms.len == 2 and nets.len == 3),
            else => nets.len == terms.len,
        };
        if (!fits) return;
        const swaps: bool = switch (kind) {
            .mos => nets[1] != nets[2],
            .resistor, .capacitor, .inductor => nets[0] != nets[1],
            .diode, .bjt, .cell => false,
        };
        for (0..@as(usize, 1) + @intFromBool(swaps)) |orient| {
            var newly: [pat.max_terminals]u8 = undefined;
            var n_new: usize = 0;
            const ok = for (terms, 0..) |pnet, j| {
                const at = position(kind, j, orient == 1);
                if (!s.bind(pnet, nets[at], &newly, &n_new)) break false;
            } else true;
            if (ok) {
                s.group[s.order[depth]] = g;
                try s.place(depth + 1);
            }
            for (newly[0..n_new]) |pnet| s.bound[pnet] = graph.none;
        }
    }

    /// Binds pattern net `pnet` to design net `dnet`, noting it in
    /// `newly`; false when it cannot be.
    fn bind(s: *Search, pnet: u8, dnet: u32, newly: *[pat.max_terminals]u8, n_new: *usize) bool {
        if (s.bound[pnet] != graph.none) return s.bound[pnet] == dnet;
        if (dnet == graph.none) return false;
        const outer = pnet < s.pins.len;
        const open = !outer and pnet < s.pins.len + s.open;
        if (outer) {
            const pin = s.pins[pnet];
            if (pin.net != graph.none and pin.net != dnet) return false;
            if (pin.role != .any and (dnet >= s.roles.len or s.roles[dnet] != pin.role)) return false;
        } else if (open) {
            if (s.nl.degree(dnet) < s.degrees[pnet]) return false;
        } else if (s.nl.degree(dnet) != s.degrees[pnet]) return false;
        // One-to-one: no other pattern net holds `dnet`.
        for (s.lib.degreesOf(s.variant), 0..) |_, other| if (s.bound[other] == dnet) return false;
        s.bound[pnet] = dnet;
        newly[n_new.*] = pnet;
        n_new.* += 1;
        return true;
    }

    fn record(s: *Search) (Allocator.Error || error{Bounded})!void {
        const out = s.out;
        const gpa = s.gpa;
        var keys = out.keys.promote(gpa);
        defer out.keys = keys.state;
        const outer = s.pins.len;
        const key = try keys.allocator().alloc(u32, s.count + outer);
        @memcpy(key[0..s.count], s.group[0..s.count]);
        std.mem.sort(u32, key[0..s.count], {}, std.sort.asc(u32));
        @memcpy(key[s.count..], s.bound[0..outer]);
        const got = try out.seen.getOrPut(gpa, std.mem.sliceAsBytes(key));
        if (got.found_existing) return;
        if (out.len() >= max_matches) return error.Bounded;
        try out.variant.append(gpa, s.variant);
        try out.group.appendSlice(gpa, s.group[0..s.count]);
        try out.group_start.append(gpa, @intCast(out.group.items.len));
        try out.outer.appendSlice(gpa, s.bound[0..outer]);
        try out.outer_start.append(gpa, @intCast(out.outer.items.len));
    }
};

/// Appends to `out` every match of `variant` whose outer nets meet `pins`
/// (one per outer net), `roles` the supply role per design net, stopping
/// once `out` holds `limit`. `error.Bounded` past `max_steps` tries or
/// `max_matches` matches.
pub fn matchesInto(gpa: Allocator, nl: *const Netlist, lib: *const Library, variant: u32, pins: []const Pin, roles: []const Role, limit: u32, out: *Matches) (Allocator.Error || error{Bounded})!void {
    const from, const to = lib.partsOf(variant);
    assert(pins.len == lib.outer.items[variant]);
    assert(to - from <= pat.max_expanded);
    if (out.group_start.items.len == 0) {
        try out.group_start.append(gpa, 0);
        try out.outer_start.append(gpa, 0);
    }
    if (out.len() >= limit) return;
    var s: Search = .{ .gpa = gpa, .nl = nl, .lib = lib, .variant = variant, .from = from, .pins = pins, .roles = roles, .limit = limit, .out = out };
    s.count = to - from;
    @memset(&s.bound, graph.none);
    s.degrees = lib.degreesOf(variant);
    s.open = lib.open.items[variant];
    assert(pins.len + s.open <= s.degrees.len);
    // Order: a part on a pinned net first, else the part with the fewest
    // candidates; then breadth first over shared nets.
    var first: u32 = 0;
    var fewest: u32 = std.math.maxInt(u32);
    for (0..s.count) |i| {
        const part = from + @as(u32, @intCast(i));
        const pinned = for (lib.termsOf(part)) |net| {
            if (net < pins.len and pins[net].net != graph.none) break true;
        } else false;
        const n: u32 = if (pinned) 0 else candidates(nl, lib, part);
        if (n < fewest) {
            fewest = n;
            first = @intCast(i);
        }
    }
    s.orderFrom(first);
    try s.place(0);
}

// ---- private ----

/// The group's terminal position of a part's terminal `j`: a MOS's source
/// and drain, or a two-pin device's ends, crossed when `swapped`; a body
/// stays put.
fn position(kind: DeviceKind, j: usize, swapped: bool) usize {
    if (!swapped) return j;
    return switch (kind) {
        .mos => if (j == 1) 2 else if (j == 2) 1 else j,
        .resistor, .capacitor, .inductor => if (j < 2) 1 - j else j,
        .diode, .bjt, .cell => j,
    };
}

/// How many groups could hold part `part`: its kind and one of its models.
fn candidates(nl: *const Netlist, lib: *const Library, part: u32) u32 {
    var n: u32 = 0;
    for (nl.kind.items, nl.model.items) |k, m| {
        if (k == lib.kind.items[part] and std.mem.indexOfScalar(StrIdT, lib.modelsOf(part), m) != null) n += 1;
    }
    return n;
}
