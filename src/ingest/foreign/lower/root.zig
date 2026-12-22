//! A `Program` → GPurify deck text. Passes over the statements in order
//! (lower/stmt.zig), then writes the connectivity, the antenna ratios
//! (lower/antenna.zig) and the recipes, then
//! reads the text back with GPurify's own deck parser: a line it rejects
//! refuses the statement that wrote it (E3813) and the pass runs again
//! without it, so the text returned always parses and every statement it
//! leaves out is a note with its line. In: the rows a reader appended, a
//! precision when the deck states none. Out: `Lowered`. Cites
//! docs/src/reference/deck/svrf.md (Lowering).
//!
//! Contents:
//! - `pub const Note`, `pub const Options`, `pub const Lowered`
//! - `pub fn lower(arena: Allocator, gpa: Allocator, prog: *const Program, options: Options) Allocator.Error!Lowered`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const program = @import("../program.zig");
const Program = program.Program;
const StrId = program.StrId;
const none = program.none;
const Code = @import("../code.zig").Code;
const Dec = @import("../../deck/units.zig").Dec;
const state = @import("state.zig");
const State = state.State;
const stmt = @import("stmt.zig");
const Pass = stmt.Pass;
const num = @import("num.zig");
const antenna = @import("antenna.zig");
const parse = @import("../../deck/parse/root.zig");
const Diag = @import("../../deck/diagnostic.zig").Diag;
const Grid = @import("geom").Grid;

pub const Note = stmt.Note;

/// What the caller adds to the deck.
pub const Options = struct {
    /// Database units per micrometre, for a deck that states none.
    precision: ?Dec = null,
    /// Text not read that the caller says sets nothing the deck reads: the
    /// deck's first lines name it.
    assumed: []const program.Unread = &.{},
};

/// The translated deck and every statement it does not carry.
pub const Lowered = struct {
    /// Null when nothing could be written: no precision, or a translated
    /// line no statement owns that GPurify rejects (`notes` says which).
    text: ?[]const u8,
    /// In statement order, the finishing statements last.
    notes: []const Note,
    /// The precision the text was written for.
    precision: ?Dec,
};

const Setters = struct { names: state.Names = .empty, lost: stmt.Lost = .{} };

/// Lowers `prog`. Allocates the result in `arena`; `gpa` is the deck
/// parser's scratch.
pub fn lower(arena: Allocator, gpa: Allocator, prog: *const Program, options: Options) Allocator.Error!Lowered {
    const n: u32 = @intCast(prog.stmts.len);
    var precision: ?Dec = null;
    var maps: std.AutoHashMapUnmanaged(u32, []const [2]u32) = .empty;
    var forced: std.AutoHashMapUnmanaged(u32, state.Why) = .empty;
    for (0..n) |k| {
        const row = prog.stmts.get(k);
        if (row.tag == .precision) {
            const d = prog.num(@fromBackingInt(@intCast(row.a)));
            if (precision != null and !std.meta.eql(precision.?, d)) try forced.put(arena, @intCast(k), .{ .what = "PRECISION (a second, different value)", .code = .E3811 });
            if (precision == null) precision = d;
        }
        if (row.tag == .layer_map) {
            const pair = prog.items(row.b);
            const old = maps.get(row.a) orelse &.{};
            const grown = try std.mem.concat(arena, [2]u32, &.{ old, &.{.{ pair[0], pair[1] }} });
            try maps.put(arena, row.a, grown);
        }
    }
    try unreadReach(arena, prog, &forced);
    const read = try setters(arena, prog);
    // A `PRECISION` refused or not read: the caller's is the one known.
    if (precision == null or read.lost.precision) precision = options.precision;
    const p = precision orelse return noText(arena, prog, "PRECISION (the deck states none and none was given)", .E3806);
    _ = num.gridOf(p) orelse return noText(arena, prog, "PRECISION (one database unit is no finite decimal of a micrometre)", .E3806);
    const dbu = std.math.cast(i64, p.integer().?) orelse return noText(arena, prog, "PRECISION (too large)", .E3806);
    const grid = Grid.init(dbu) catch return noText(arena, prog, "PRECISION (zero or negative)", .E3806);
    const top = try topLayers(arena, prog);
    // Each round refuses at least one more statement, so n + 1 rounds end it.
    var round: u32 = 0;
    while (round <= n) : (round += 1) {
        var pass: Pass = .{
            .s = .{ .arena = arena, .prog = prog, .precision = p, .names = &read.names, .unit_lost = read.lost.unit },
            .forced = &forced,
            .maps = &maps,
            .lost = &read.lost,
            .connect_lost = read.lost.connect,
        };
        if (options.assumed.len > 0) try pass.s.line(none, "# Assumed (--assume-unread-unrelated): this text, not read, sets nothing the deck reads:", .{});
        for (options.assumed) |u| try pass.s.line(none, "#   {s}", .{u.what});
        try pass.s.line(none, "grid {s}um", .{try num.text(arena, num.gridOf(p).?)});
        try layersFirst(arena, &pass, top);
        for (0..n) |k| if (!top[k]) try pass.statement(@intCast(k));
        try finish(&pass);
        var diag: Diag = .{};
        var scratch: std.heap.ArenaAllocator = .init(gpa);
        defer scratch.deinit();
        _ = parse.parseSource(scratch.allocator(), gpa, pass.s.out.items, grid, &diag) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.Malformed => {
                const what = try std.fmt.allocPrint(arena, "the translated deck: {s}", .{diag.malformed});
                return noText(arena, prog, what, .E3813);
            },
            error.Invalid => {
                const before = forced.count();
                for (diag.diagnostics) |d| {
                    const owner = if (d.line >= 1 and d.line <= pass.s.owners.items.len) pass.s.owners.items[d.line - 1] else none;
                    if (owner == none) return noText(arena, prog, try std.fmt.allocPrint(arena, "the translated deck, line {d}: {s}", .{ d.line, d.message }), .E3813);
                    if (forced.contains(owner)) continue;
                    const what = try std.fmt.allocPrint(arena, "translated as `{s}`, which GPurify rejects: {s}", .{ d.text, d.message });
                    try forced.put(arena, owner, .{ .what = what, .code = .E3813 });
                }
                assert(forced.count() > before);
                continue;
            },
        };
        return .{ .text = pass.s.out.items, .notes = pass.notes.items, .precision = p };
    }
    unreachable;
}

// ---- private ----

/// Refuses each statement after an `everything` row that reads a name or a
/// setting: the text not read may have set it.
fn unreadReach(arena: Allocator, prog: *const Program, forced: *std.AutoHashMapUnmanaged(u32, state.Why)) Allocator.Error!void {
    var by: ?[]const u8 = null;
    var rule: ?StrId = null;
    for (0..prog.stmts.len) |k| {
        const row = prog.stmts.get(k);
        if (row.tag == .rule_begin) rule = @fromBackingInt(@intCast(row.a));
        if (row.tag == .rule_end) rule = null;
        switch (row.tag) {
            .lost => if (row.b == @backingInt(program.Lost.everything) and by == null) {
                by = try std.fmt.allocPrint(arena, "`{s}`, not read, may set what it reads", .{prog.name(@fromBackingInt(@intCast(row.a)))});
            },
            .layer_map, .precision, .rule_end, .not_lowered => {},
            .layer, .assign, .derived, .rule_begin, .check, .output, .ratio, .connect, .label, .group, .device, .control => {
                const why = by orelse continue;
                try forced.put(arena, @intCast(k), .{ .what = try stmt.label(arena, prog, row, rule, why), .code = .E3807 });
            },
        }
    }
}

/// How many statements set each name, and what the refused ones leave
/// unknown: known before the first line is written, as a value set twice is
/// no more the first statement's than the second's.
fn setters(arena: Allocator, prog: *const Program) Allocator.Error!Setters {
    var out: Setters = .{};
    var scope: u32 = 0;
    for (0..prog.stmts.len) |k| {
        const row = prog.stmts.get(k);
        const kind: program.Lost = if (row.tag == .lost) @fromBackingInt(@intCast(row.b)) else .layer;
        const by: u32 = if (row.tag == .lost) state.lost_by else 1;
        switch (row.tag) {
            .rule_begin => scope = @intCast(k + 1),
            .rule_end => scope = 0,
            else => {},
        }
        const map: ?*std.StringHashMapUnmanaged(u32) = switch (row.tag) {
            .rule_begin => &out.lost.rules,
            .group => &out.lost.groups,
            .lost => switch (kind) {
                .rule => &out.lost.rules,
                .group => &out.lost.groups,
                else => null,
            },
            else => null,
        };
        if (map) |m| {
            const got = try m.getOrPutValue(arena, try std.ascii.allocLowerString(arena, prog.name(@fromBackingInt(@intCast(row.a)))), 0);
            got.value_ptr.* += by;
        }
        const declares = row.tag == .layer or row.tag == .assign or row.tag == .derived;
        if (declares or (row.tag == .lost and kind == .layer)) {
            const got = try out.names.getOrPutValue(arena, .{ .scope = if (row.tag == .derived or row.tag == .lost) scope else 0, .name = @fromBackingInt(@intCast(row.a)) }, 0);
            got.value_ptr.* += by;
        }
        if (row.tag == .lost) switch (kind) {
            .number => try out.lost.numbers.put(arena, row.a, {}),
            .numbers => out.lost.all_numbers = true,
            .unit => out.lost.unit = true,
            .precision => out.lost.precision = true,
            .connect => out.lost.connect = true,
            .layer, .rule, .group, .word, .everything => {},
        };
    }
    return out;
}

/// Per statement, whether it declares a layer outside every rule check.
/// Such statements are lowered first, as SVRF reads its layers in any order.
fn topLayers(arena: Allocator, prog: *const Program) Allocator.Error![]const bool {
    const tags = prog.stmts.items(.tag);
    const out = try arena.alloc(bool, tags.len);
    var in_rule = false;
    for (tags, out) |tag, *top| {
        switch (tag) {
            .rule_begin => in_rule = true,
            .rule_end => in_rule = false,
            else => {},
        }
        top.* = !in_rule and (tag == .layer or tag == .assign or tag == .derived);
    }
    assert(out.len == prog.stmts.len);
    return out;
}

/// The top-level layers, each retried while a layer it names is still to
/// come; a round that declares nothing new notes what is left.
fn layersFirst(arena: Allocator, pass: *Pass, top: []const bool) Allocator.Error!void {
    const n: u32 = @intCast(top.len);
    var pending: std.ArrayList(u32) = .empty;
    for (top, 0..) |t, k| if (t) try pending.append(arena, @intCast(k));
    var round: u32 = 0;
    while (pending.items.len > 0) : (round += 1) {
        assert(round <= n);
        var later: std.ArrayList(u32) = .empty;
        for (pending.items) |k| if (!try pass.attempt(k, false)) try later.append(arena, k);
        if (later.items.len == pending.items.len) {
            for (later.items) |k| try pass.statement(k);
            return;
        }
        pending = later;
    }
}

fn noText(arena: Allocator, prog: *const Program, what: []const u8, code: Code) Allocator.Error!Lowered {
    const notes = try arena.alloc(Note, 1);
    const line = if (prog.stmts.len > 0) prog.stmts.items(.line)[0] else 1;
    notes[0] = .{ .file = 0, .line = line, .what = what, .code = code };
    return .{ .text = null, .notes = notes, .precision = null };
}

/// The connectivity, the text layers, the LVS options and the recipes,
/// each line owned by the statement it came from.
fn finish(pass: *Pass) Allocator.Error!void {
    const s = &pass.s;
    var conductors: std.StringHashMapUnmanaged(void) = .empty;
    var any = false;
    for (pass.connects.items) |c| {
        var fresh: std.ArrayList(u8) = .empty;
        for (c.layers) |l| if (!conductors.contains(l)) {
            try conductors.put(s.arena, l, {});
            if (fresh.items.len > 0) try fresh.appendSlice(s.arena, ", ");
            try fresh.appendSlice(s.arena, l);
        };
        if (fresh.items.len > 0) try s.line(c.owner, "connect conductors [{s}]", .{fresh.items});
        any = true;
    }
    if (any) try s.line(none, "connect touch_within_layer", .{});
    for (pass.connects.items) |c| {
        assert(c.layers.len >= 2);
        for (c.layers[1..]) |other| {
            const via = c.via orelse blk: {
                // Overlapping shapes join: their overlap is the cut.
                const cut = try s.fresh(try std.fmt.allocPrint(s.arena, "{s}_{s}_overlap", .{ c.layers[0], other }));
                try s.line(c.owner, "layer {s} = {s} and {s}", .{ cut, c.layers[0], other });
                break :blk cut;
            };
            try s.line(c.owner, "connect via {s} [{s}, {s}]", .{ via, c.layers[0], other });
        }
    }
    for (pass.labels.items) |l| {
        if (l.own) {
            // `TEXT LAYER t` names `t`'s own shapes only when no `ATTACH` says otherwise.
            const attached = for (pass.labels.items) |o| {
                if (!o.own and std.mem.eql(u8, o.text, l.text)) break true;
            } else false;
            if (attached) continue;
        }
        try s.line(l.owner, "connect label {s} names {s}", .{ l.text, l.names });
    }
    for (pass.options.items) |o| try s.line(o.owner, "{s}", .{o.text});
    // Before the groups: a ratio refused here leaves its rule check's list.
    for (pass.ratios.items) |r| try antenna.write(pass, r);
    for (pass.groups.items) |g| try group(pass, g);
}

/// `GROUP name members` → `recipe name { ids }`: every rule id each member
/// rule check became. A member not lowered, or a wildcard, refuses it.
fn group(pass: *Pass, g: stmt.Group) Allocator.Error!void {
    const s = &pass.s;
    if (pass.lost.groups.get(try std.ascii.allocLowerString(s.arena, g.name)).? > 1) return pass.note(g.owner, try std.fmt.allocPrint(s.arena, "GROUP {s}: declared twice", .{g.name}), .E3811);
    if (!State.spellable(g.name, false)) return pass.note(g.owner, try std.fmt.allocPrint(s.arena, "GROUP {s}: its name is no GPurify recipe name", .{g.name}), .E3805);
    var ids: std.ArrayList(u8) = .empty;
    for (g.members) |m| {
        const member = s.prog.name(@fromBackingInt(@intCast(m)));
        if (std.mem.indexOfAny(u8, member, "?*") != null) return pass.note(g.owner, try std.fmt.allocPrint(s.arena, "GROUP {s}: member {s} is a pattern", .{ g.name, member }), .E3804);
        const list = pass.blocks.get(try std.ascii.allocLowerString(s.arena, member));
        if (list == null or list.?.items.len == 0) return pass.note(g.owner, try std.fmt.allocPrint(s.arena, "GROUP {s}: rule check {s} is not lowered", .{ g.name, member }), .E3804);
        for (list.?.items) |id| try ids.print(s.arena, " {s}", .{id});
    }
    try s.line(g.owner, "recipe {s} {{{s} }}", .{ g.name, ids.items });
}
