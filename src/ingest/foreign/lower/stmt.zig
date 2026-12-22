//! One lowering pass over a `Program`'s statements, in order: drawn
//! layers to `layer x = gds(...)`, derived layers to `layer x = ...`, a
//! rule check's checks and outputs to `rule` lines, devices to `device`
//! lines, and the connectivity, text, group and LVS option statements
//! gathered for `finish` (lower/root.zig). A
//! statement that cannot be stated exactly becomes a note with its reason,
//! and the pass goes on. Cites docs/src/reference/deck/svrf.md (Lowering).
//!
//! Contents:
//! - `pub const Note`, `pub const Connect`, `pub const Label`, `pub const Group`, `pub const Option`, `pub const Ratio`, `pub const Lost`
//! - `pub const Pass`, `Pass.statement`, `Pass.attempt`, `Pass.note`
//! - `pub fn label(a: Allocator, p: *const Program, row: program.Stmt, rule: ?StrId, why: []const u8) Allocator.Error![]const u8`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const program = @import("../program.zig");
const Program = program.Program;
const Check = program.Check;
const StrId = program.StrId;
const none = program.none;
const Code = @import("../code.zig").Code;
const state = @import("state.zig");
const State = state.State;
const Layer = state.Layer;
const Fail = state.Fail;
const expr = @import("expr.zig");
const num = @import("num.zig");

/// A statement not lowered: refused (an `E` code) or noted (`N`).
pub const Note = struct { file: u16, line: u32, what: []const u8, code: Code };

/// A `CONNECT`: the first layer joined to each other one, through `via`
/// or, when null, where they overlap.
pub const Connect = struct { owner: u32, via: ?[]const u8, layers: []const []const u8 };
/// A text layer and the layer its texts name; `own` for `TEXT LAYER`.
pub const Label = struct { owner: u32, text: []const u8, names: []const u8, own: bool };
/// A rule group: its name and its rule-check names, as written.
pub const Group = struct { owner: u32, name: []const u8, members: []const u32 };
/// An LVS option's line, written after the text layers it may name.
pub const Option = struct { owner: u32, text: []const u8 };
/// A `NET AREA RATIO`, its id taken; `finish` writes it or refuses it
/// against the whole stack (antenna.zig). `connects`: how many `CONNECT`s
/// its nets read, null for all.
pub const Ratio = struct {
    owner: u32,
    id: []const u8,
    base: []const u8,
    comment: ?[]const u8,
    collectors: []const []const u8,
    gate: []const u8,
    diode: ?[]const u8,
    limit: []const u8,
    connects: ?u32,
};

/// What refused and unread statements leave unknown, but for the layer
/// names (`State.names`). Rule check and group names in lower case.
pub const Lost = struct {
    numbers: std.AutoHashMapUnmanaged(u32, void) = .empty,
    all_numbers: bool = false,
    unit: bool = false,
    precision: bool = false,
    /// A `CONNECT` was refused or not read: no net area is known.
    connect: bool = false,
    rules: std.StringHashMapUnmanaged(u32) = .empty,
    groups: std.StringHashMapUnmanaged(u32) = .empty,
};

/// The state of one pass, beyond the text.
pub const Pass = struct {
    s: State,
    /// Statement index → the reason an earlier pass refused it.
    forced: *const std.AutoHashMapUnmanaged(u32, state.Why),
    /// Number → (GDS layer, datatype) pairs, from `LAYER MAP`.
    maps: *const std.AutoHashMapUnmanaged(u32, []const [2]u32),
    /// Layer numbers whose map a refused statement may change; `all_numbers`:
    /// any of them.
    lost: *const Lost,
    /// (GDS layer << 16 | datatype) → the GPurify layer declaring it.
    pairs: std.AutoHashMapUnmanaged(u32, []const u8) = .empty,
    /// GPurify rule ids taken.
    ids: std.StringHashMapUnmanaged(void) = .empty,
    /// Lower-cased rule-check name → the rule ids it became.
    blocks: std.StringHashMapUnmanaged(std.ArrayList([]const u8)) = .empty,
    notes: std.ArrayList(Note) = .empty,
    connects: std.ArrayList(Connect) = .empty,
    labels: std.ArrayList(Label) = .empty,
    groups: std.ArrayList(Group) = .empty,
    options: std.ArrayList(Option) = .empty,
    ratios: std.ArrayList(Ratio) = .empty,
    /// The open rule check: its name, comment, outputs so far, and whether
    /// it was refused whole.
    rule: ?StrId = null,
    comment: u32 = none,
    outputs: u32 = 0,
    rule_refused: bool = false,
    /// A `CONNECT` was refused, by the reader or here.
    connect_lost: bool = false,

    /// Appends a note for statement `i`.
    pub fn note(pass: *Pass, i: u32, what: []const u8, code: Code) Allocator.Error!void {
        const p = pass.s.prog;
        assert(i < p.stmts.len);
        try pass.notes.append(pass.s.arena, .{ .file = p.stmts.items(.file)[i], .line = p.stmts.items(.line)[i], .what = what, .code = code });
    }

    /// Lowers statement `i`, or notes why not.
    pub fn statement(pass: *Pass, i: u32) Allocator.Error!void {
        const done = try pass.attempt(i, true);
        assert(done);
    }

    /// Lowers statement `i`, or notes why not; unless `final`, a statement
    /// that names a layer not declared yet is left for a later attempt
    /// (false), nothing noted: an SVRF deck may name a layer before the
    /// statement that declares it.
    pub fn attempt(pass: *Pass, i: u32, final: bool) Allocator.Error!bool {
        if (try pass.lowerOrNote(i, final)) return true;
        assert(!final);
        return false;
    }

    fn lowerOrNote(pass: *Pass, i: u32, final: bool) Allocator.Error!bool {
        const p = pass.s.prog;
        const row = p.stmts.get(i);
        if (row.tag == .not_lowered) {
            try pass.note(i, p.name(@fromBackingInt(@intCast(row.a))), @fromBackingInt(@intCast(row.b)));
            return true;
        }
        if (row.tag == .lost) return true;
        if (row.tag == .rule_end) {
            pass.rule = null;
            pass.s.scope = 0;
            pass.s.local.clearRetainingCapacity();
            return true;
        }
        if (pass.rule != null and pass.rule_refused) return true;
        if (pass.forced.get(i)) |why| {
            if (row.tag == .rule_begin) pass.open(i, row, true);
            if (row.tag == .connect) pass.connect_lost = true;
            // The k-th check of a rule check keeps its id whichever are refused.
            if (row.tag == .check or row.tag == .output or row.tag == .ratio) pass.outputs += 1;
            try pass.note(i, why.what, why.code);
            return true;
        }
        pass.lowerOne(i, row) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.Refused => {
                if (!final and pass.s.why.code == .E3807) return false;
                if (row.tag == .rule_begin) {
                    if (pass.rule == null) pass.open(i, row, true) else pass.rule_refused = true;
                }
                if (row.tag == .connect) pass.connect_lost = true;
                try pass.note(i, try label(pass.s.arena, p, row, pass.rule, pass.s.why.what), pass.s.why.code);
            },
        };
        return true;
    }

    fn open(pass: *Pass, i: u32, row: program.Stmt, refused: bool) void {
        assert(pass.rule == null);
        pass.rule = @fromBackingInt(@intCast(row.a));
        pass.s.scope = i + 1;
        pass.comment = row.b;
        pass.outputs = 0;
        pass.rule_refused = refused;
    }

    fn lowerOne(pass: *Pass, i: u32, row: program.Stmt) Fail!void {
        const s = &pass.s;
        const p = s.prog;
        switch (row.tag) {
            .precision, .layer_map, .rule_end, .lost, .not_lowered => {},
            .layer => {
                var list: std.ArrayList([2]u32) = .empty;
                for (p.items(row.b)) |n| {
                    if (pass.lost.all_numbers or pass.lost.numbers.contains(n)) return s.refuse(try std.fmt.allocPrint(s.arena, "layer number {d}, a map of it refused", .{n}), .E3807);
                    if (pass.maps.get(n)) |mapped| {
                        try list.appendSlice(s.arena, mapped);
                    } else {
                        if (n > std.math.maxInt(u16)) return s.refuse(try std.fmt.allocPrint(s.arena, "layer number {d} with no LAYER MAP", .{n}), .E3804);
                        try list.append(s.arena, .{ n, 0 });
                    }
                }
                return pass.drawn(i, @fromBackingInt(@intCast(row.a)), list.items);
            },
            .assign => {
                const flat = p.items(row.b);
                var list: std.ArrayList([2]u32) = .empty;
                var k: usize = 0;
                while (k + 1 < flat.len) : (k += 2) try list.append(s.arena, .{ flat[k], flat[k + 1] });
                return pass.drawn(i, @fromBackingInt(@intCast(row.a)), list.items);
            },
            .derived => return pass.derived(i, @fromBackingInt(@intCast(row.a)), @fromBackingInt(@intCast(row.b))),
            .rule_begin => {
                const name = p.name(@fromBackingInt(@intCast(row.a)));
                pass.open(i, row, false);
                if (!State.spellable(name, true)) return s.refuse("its name is no GPurify rule id", .E3805);
                const key = try std.ascii.allocLowerString(s.arena, name);
                if (pass.lost.rules.get(key).? > 1 or pass.blocks.contains(key)) return s.refuse("declared twice", .E3811);
                try pass.blocks.put(s.arena, key, .empty);
            },
            .check, .output => return pass.ruleLine(i, row),
            .ratio => return pass.ratio(i, row),
            .connect => {
                var layers: std.ArrayList([]const u8) = .empty;
                for (p.items(row.b)) |id| try layers.append(s.arena, (try pass.conductor(@fromBackingInt(@intCast(id)))).gp);
                const via: ?[]const u8 = if (row.a == none) null else (try pass.conductor(@fromBackingInt(@intCast(row.a)))).gp;
                try pass.connects.append(s.arena, .{ .owner = i, .via = via, .layers = layers.items });
            },
            .label => {
                const t = try s.lookup(@fromBackingInt(@intCast(row.a)));
                const l = try pass.conductor(@fromBackingInt(@intCast(row.b)));
                try pass.labels.append(s.arena, .{ .owner = i, .text = t.gp, .names = l.gp, .own = row.a == row.b });
            },
            .group => try pass.groups.append(s.arena, .{ .owner = i, .name = p.name(@fromBackingInt(@intCast(row.a))), .members = p.items(row.b) }),
            .device => return pass.device(i, row),
            .control => try pass.options.append(s.arena, .{ .owner = i, .text = try pass.option(row) }),
        }
    }

    /// A `NET AREA RATIO`: its layers and id now, its line in `finish`.
    fn ratio(pass: *Pass, i: u32, row: program.Stmt) Fail!void {
        const s = &pass.s;
        const p = s.prog;
        if (pass.rule == null) return s.refuse("a check outside a rule check", .E3802);
        pass.outputs += 1;
        const items = p.items(row.b);
        assert(items.len >= 4 and items[0] <= 1);
        const names = try s.arena.alloc(?[]const u8, items.len - 1);
        for (items[1..], names) |n, *name| {
            name.* = null;
            if (n == none) continue;
            var text: std.ArrayList(u8) = .empty;
            if (try expr.print(s, @fromBackingInt(@intCast(n)), &text) != .polygon) return s.refuse("NET AREA RATIO on an edge layer", .E3804);
            name.* = text.items;
        }
        const collectors = try s.arena.alloc([]const u8, names.len - 2);
        for (names[2..], collectors) |name, *out| out.* = name.?;
        const base = p.name(pass.rule.?);
        const id = if (pass.outputs == 1) base else try std.fmt.allocPrint(s.arena, "{s}.{d}", .{ base, pass.outputs });
        if (pass.ids.contains(id)) return s.refuse(try std.fmt.allocPrint(s.arena, "rule id {s} taken twice", .{id}), .E3811);
        try pass.ids.put(s.arena, id, {});
        try pass.blocks.getPtr(try std.ascii.allocLowerString(s.arena, base)).?.append(s.arena, id);
        const comment = if (pass.outputs == 1 and pass.comment != none) p.name(@fromBackingInt(@intCast(pass.comment))) else null;
        const connects: ?u32 = if (items[0] == 1) @intCast(pass.connects.items.len) else null;
        try pass.ratios.append(s.arena, .{ .owner = i, .id = id, .base = base, .comment = comment, .collectors = collectors, .gate = names[0].?, .diode = names[1], .limit = try num.text(s.arena, p.num(@fromBackingInt(@intCast(row.a)))), .connects = connects });
    }

    /// `device mos seed model "m" terminals [g, s, d(, b)]`.
    fn device(pass: *Pass, i: u32, row: program.Stmt) Fail!void {
        const s = &pass.s;
        const p = s.prog;
        const v = p.items(row.b);
        assert(v.len == 6 and v[0] == @backingInt(program.DeviceKind.mos));
        const model = p.name(@fromBackingInt(@intCast(v[1])));
        if (!quotable(model)) return s.refuse(try std.fmt.allocPrint(s.arena, "model {s} GPurify cannot quote", .{model}), .E3805);
        const seed = try pass.conductor(@fromBackingInt(@intCast(row.a)));
        var pins: std.ArrayList(u8) = .empty;
        for (v[2..], 0..) |id, k| {
            assert(id != none or k == 3);
            if (id == none) continue;
            if (k > 0) try pins.appendSlice(s.arena, ", ");
            try pins.appendSlice(s.arena, (try pass.conductor(@fromBackingInt(@intCast(id)))).gp);
        }
        try s.line(i, "device mos {s} model \"{s}\" terminals [{s}]", .{ seed.gp, model, pins.items });
    }

    /// The `lvs` line of a `control` row.
    fn option(pass: *Pass, row: program.Stmt) Fail![]const u8 {
        const s = &pass.s;
        const p = s.prog;
        const v = p.items(row.b);
        const which: program.Control = @fromBackingInt(@intCast(row.a));
        assert(v.len > 0);
        var text: std.ArrayList(u8) = .empty;
        switch (which) {
            .power, .ground => {
                try text.print(s.arena, "lvs {s}", .{@tagName(which)});
                for (v) |id| {
                    const net = p.name(@fromBackingInt(@intCast(id)));
                    if (!quotable(net)) return s.refuse(try std.fmt.allocPrint(s.arena, "net {s} GPurify cannot quote", .{net}), .E3805);
                    try text.print(s.arena, " \"{s}\"", .{net});
                }
            },
            .reduce_parallel, .reduce_series, .reduce_semi_series => {
                assert(v.len == 1 and v[0] <= 1);
                try text.print(s.arena, "lvs reduce mos {s}{s}", .{ @tagName(which)["reduce_".len..], if (v[0] == 0) " off" else "" });
            },
            .recognize_gates, .ignore_ports, .abort_on_supply_error => {
                assert(v.len == 1 and v[0] == 1);
                try text.print(s.arena, "lvs {s}", .{@tagName(which)});
            },
            .port_text => {
                try text.appendSlice(s.arena, "lvs port_text");
                for (v) |id| try text.print(s.arena, " {s}", .{(try s.lookup(@fromBackingInt(@intCast(id)))).gp});
            },
            .trace, .reduce_model, .merge => {
                assert(v.len >= 3);
                const model = p.name(@fromBackingInt(@intCast(v[0])));
                if (!quotable(model)) return s.refuse(try std.fmt.allocPrint(s.arena, "model {s} GPurify cannot quote", .{model}), .E3805);
                const law: []const u8 = if (v[1] == 0) "parallel" else "series";
                const name = struct {
                    fn of(q: *const program.Program, id: u32) []const u8 {
                        return q.name(@fromBackingInt(@intCast(id)));
                    }
                }.of;
                switch (which) {
                    .trace => try text.print(s.arena, "lvs trace \"{s}\" {s} {s} relative 0", .{ model, name(p, v[1]), name(p, v[2]) }),
                    .merge => try text.print(s.arena, "lvs merge \"{s}\" {s} {s} = {s}", .{ model, law, name(p, v[2]), name(p, v[3]) }),
                    else => {
                        try text.print(s.arena, "lvs reduce \"{s}\" {s}{s}", .{ model, law, if (v[2] == 0) " off" else "" });
                        if (v.len > 3) try text.appendSlice(s.arena, " tolerance");
                        for (v[3..]) |param| try text.print(s.arena, " {s} 0", .{name(p, param)});
                    },
                }
            },
        }
        assert(std.mem.startsWith(u8, text.items, "lvs "));
        return text.items;
    }

    fn conductor(pass: *Pass, id: StrId) Fail!Layer {
        const l = try pass.s.lookup(id);
        if (l.kind != .polygon) return pass.s.refuse(try std.fmt.allocPrint(pass.s.arena, "{s} is an edge layer", .{pass.s.prog.name(id)}), .E3804);
        return l;
    }

    /// A drawn layer over (GDS layer, datatype) pairs: one pair new is the
    /// layer itself; more, or one declared before, are OR'ed.
    fn drawn(pass: *Pass, i: u32, id: StrId, list: []const [2]u32) Fail!void {
        const s = &pass.s;
        const name = s.prog.name(id);
        assert(list.len > 0);
        if (!State.spellable(name, false)) return s.refuse("its name is no GPurify layer name", .E3805);
        if (s.names.get(.{ .scope = 0, .name = id }).? > 1) return s.refuse("declared twice", .E3811);
        for (list) |pair| if (pair[0] > std.math.maxInt(u16) or pair[1] > std.math.maxInt(u16)) return s.refuse("a GDS number above 65535", .E3804);
        const key = struct {
            fn of(pair: [2]u32) u32 {
                return pair[0] << 16 | pair[1];
            }
        }.of;
        if (list.len == 1 and !pass.pairs.contains(key(list[0]))) {
            const gp = try s.fresh(name);
            try s.line(i, "layer {s} = gds({d}, {d})", .{ gp, list[0][0], list[0][1] });
            try pass.pairs.put(s.arena, key(list[0]), gp);
            return s.declare(name, .{ .gp = gp, .kind = .polygon }, false);
        }
        var parts: std.ArrayList(u8) = .empty;
        for (list, 0..) |pair, k| {
            const gp = pass.pairs.get(key(pair)) orelse blk: {
                const fresh = try s.fresh(try std.fmt.allocPrint(s.arena, "{s}_{d}_{d}", .{ name, pair[0], pair[1] }));
                try s.line(i, "layer {s} = gds({d}, {d})", .{ fresh, pair[0], pair[1] });
                try pass.pairs.put(s.arena, key(pair), fresh);
                break :blk fresh;
            };
            if (k > 0) try parts.appendSlice(s.arena, " or ");
            try parts.appendSlice(s.arena, gp);
        }
        const gp = try s.fresh(name);
        if (list.len == 1) try parts.appendSlice(s.arena, ".sized(0um)");
        try s.line(i, "layer {s} = {s}", .{ gp, parts.items });
        return s.declare(name, .{ .gp = gp, .kind = .polygon }, false);
    }

    /// `name = expression`; inside a rule check the layer is the check's own.
    fn derived(pass: *Pass, i: u32, id: StrId, n: program.NodeId) Fail!void {
        const s = &pass.s;
        const name = s.prog.name(id);
        const local = pass.rule != null;
        if (!State.spellable(name, false)) return s.refuse("its name is no GPurify layer name", .E3805);
        if (s.names.get(.{ .scope = s.scope, .name = id }).? > 1) return s.refuse("declared twice", .E3811);
        var text: std.ArrayList(u8) = .empty;
        const kind = try expr.print(s, n, &text);
        // A bare copy: GPurify needs an operation, which changes nothing here.
        if (s.prog.nodes.items(.tag)[@backingInt(n)] == .layer) {
            const copy = try s.arena.dupe(u8, text.items);
            if (kind == .polygon) try text.appendSlice(s.arena, ".sized(0um)") else try text.print(s.arena, " or {s}", .{copy});
        }
        const base = if (local) try std.fmt.allocPrint(s.arena, "{s}_{s}", .{ try mangle(s.arena, s.prog.name(pass.rule.?)), name }) else name;
        const gp = try s.fresh(base);
        try s.line(i, "layer {s} = {s}", .{ gp, text.items });
        return s.declare(name, .{ .gp = gp, .kind = kind }, local);
    }

    /// A check or an output of the open rule check: one `rule` line, two
    /// for a one-layer space (GPurify measures a notch apart).
    fn ruleLine(pass: *Pass, i: u32, row: program.Stmt) Fail!void {
        const s = &pass.s;
        const p = s.prog;
        if (pass.rule == null) return s.refuse("a check outside a rule check", .E3802);
        pass.outputs += 1;
        const base = p.name(pass.rule.?);
        const id = if (pass.outputs == 1) base else try std.fmt.allocPrint(s.arena, "{s}.{d}", .{ base, pass.outputs });
        var lines: [2][]const u8 = .{ "", "" };
        if (row.tag == .output) {
            var text: std.ArrayList(u8) = .empty;
            _ = try expr.print(s, @fromBackingInt(@intCast(row.a)), &text);
            lines[0] = try std.fmt.allocPrint(s.arena, "forbidden({s})", .{text.items});
        } else {
            const items = p.items(row.b);
            assert(items.len == 3);
            var a: std.ArrayList(u8) = .empty;
            const ka = try expr.print(s, @fromBackingInt(@intCast(items[0])), &a);
            var b: std.ArrayList(u8) = .empty;
            const kb: ?state.Kind = if (items[1] == none) null else try expr.print(s, @fromBackingInt(@intCast(items[1])), &b);
            const check: Check = @fromBackingInt(@intCast(row.a));
            const limit = p.num(@fromBackingInt(@intCast(items[2])));
            const v = switch (check) {
                .area => try s.area(limit),
                // A pitch in database units: that many grid steps.
                .off_grid => blk: {
                    const g = num.gridOf(s.precision).?;
                    const m = std.math.mul(i128, limit.m, g.m) catch return s.refuse("OFFGRID (a grid too large)", .E3804);
                    break :blk try s.length(.{ .m = m, .e = limit.e + g.e });
                },
                else => try s.length(limit),
            };
            if (check != .space and check != .facing_space and check != .edge_width and (ka != .polygon or (kb != null and kb.? != .polygon))) return s.refuse(try std.fmt.allocPrint(s.arena, "{s} on an edge layer", .{@tagName(check)}), .E3804);
            lines[0] = switch (check) {
                .width => try std.fmt.allocPrint(s.arena, "width({s}) >= {s}", .{ a.items, v }),
                .space => try std.fmt.allocPrint(s.arena, "space({s}) >= {s}", .{ a.items, v }),
                .space2 => if (ka == .polygon and kb.? == .polygon) blk: {
                    // Exterior-facing edges only: where the layers overlap neither has one.
                    var oa: std.ArrayList(u8) = .empty;
                    _ = try expr.operand(s, @fromBackingInt(@intCast(items[0])), &oa);
                    var ob: std.ArrayList(u8) = .empty;
                    _ = try expr.operand(s, @fromBackingInt(@intCast(items[1])), &ob);
                    break :blk try std.fmt.allocPrint(s.arena, "space({s}.edges().outside_part({s}), {s}.edges().outside_part({s})) >= {s}", .{ oa.items, ob.items, ob.items, oa.items, v });
                } else try std.fmt.allocPrint(s.arena, "space({s}, {s}) >= {s}", .{ a.items, b.items, v }),
                .enclosure => blk: {
                    // The edges of `a` inside `b`, each measured straight out to `b`'s edge.
                    var inner: std.ArrayList(u8) = .empty;
                    _ = try expr.operand(s, @fromBackingInt(@intCast(items[0])), &inner);
                    break :blk try std.fmt.allocPrint(s.arena, "enclosure({s}.edges().inside_part({s}), {s}) >= {s}", .{ inner.items, b.items, b.items, v });
                },
                .enclosure_opposite => try std.fmt.allocPrint(s.arena, "enclosure({s}, {s}, opposite) >= {s}", .{ a.items, b.items, v }),
                .area => try std.fmt.allocPrint(s.arena, "area({s}) >= {s}", .{ a.items, v }),
                .off_grid => try std.fmt.allocPrint(s.arena, "off_grid({s}; pitch: {s})", .{ a.items, v }),
                .notch => try std.fmt.allocPrint(s.arena, "notch({s}) >= {s}", .{ a.items, v }),
                .isolated => try std.fmt.allocPrint(s.arena, "space({s}) >= {s}", .{ a.items, v }),
                .enclosed_euclidean => try std.fmt.allocPrint(s.arena, "enclosure({s}, {s}, euclidean) >= {s}", .{ a.items, b.items, v }),
                .enclosing_euclidean => try std.fmt.allocPrint(s.arena, "enclosure({s}, {s}, euclidean_outer) >= {s}", .{ a.items, b.items, v }),
                .overlap => try std.fmt.allocPrint(s.arena, "overlap({s}, {s}) >= {s}", .{ a.items, b.items, v }),
                .space_projection => try std.fmt.allocPrint(s.arena, "space({s}, {s}, projection) >= {s}", .{ a.items, b.items, v }),
                .enclosure_all => try std.fmt.allocPrint(s.arena, "enclosure({s}, {s}) >= {s}", .{ a.items, b.items, v }),
                .extension => try std.fmt.allocPrint(s.arena, "extension({s}, {s}) >= {s}", .{ a.items, b.items, v }),
                .space_touch => try std.fmt.allocPrint(s.arena, "space({s}, {s}) >= {s}", .{ a.items, b.items, v }),
                .facing_space, .edge_width => blk: {
                    var e: std.ArrayList(u8) = .empty;
                    if (try expr.operand(s, @fromBackingInt(@intCast(items[0])), &e) == .polygon) try e.appendSlice(s.arena, ".edges()");
                    break :blk try std.fmt.allocPrint(s.arena, "{s}({s}) >= {s}", .{ if (check == .facing_space) "facing_space" else "width", e.items, v });
                },
            };
            if (check == .space and ka == .polygon) lines[1] = try std.fmt.allocPrint(s.arena, "notch({s}) >= {s}", .{ a.items, v });
        }
        const ids = [2][]const u8{ id, try std.fmt.allocPrint(s.arena, "{s}.notch", .{id}) };
        for (lines, ids) |l, rid| if (l.len > 0 and pass.ids.contains(rid)) return s.refuse(try std.fmt.allocPrint(s.arena, "rule id {s} taken twice", .{rid}), .E3811);
        if (pass.outputs == 1 and pass.comment != none) try s.line(i, "# {s}", .{p.name(@fromBackingInt(@intCast(pass.comment)))});
        const list = pass.blocks.getPtr(try std.ascii.allocLowerString(s.arena, base)).?;
        for (lines, ids) |l, rid| if (l.len > 0) {
            try s.line(i, "rule {s} {s}", .{ rid, l });
            try pass.ids.put(s.arena, rid, {});
            try list.append(s.arena, rid);
        };
    }
};

/// What a note says of the refused statement `row`, inside rule check
/// `rule`: its kind, its name and `why`.
pub fn label(a: Allocator, p: *const Program, row: program.Stmt, rule: ?StrId, why: []const u8) Allocator.Error![]const u8 {
    return switch (row.tag) {
        .layer, .assign => std.fmt.allocPrint(a, "LAYER {s}: {s}", .{ p.name(@fromBackingInt(@intCast(row.a))), why }),
        .derived => std.fmt.allocPrint(a, "{s} = ...: {s}", .{ p.name(@fromBackingInt(@intCast(row.a))), why }),
        .rule_begin => std.fmt.allocPrint(a, "rule check {s}: {s}", .{ p.name(@fromBackingInt(@intCast(row.a))), why }),
        .check, .output, .ratio => std.fmt.allocPrint(a, "rule check {s}: {s}", .{ if (rule) |r| p.name(r) else "?", why }),
        .connect => std.fmt.allocPrint(a, "CONNECT: {s}", .{why}),
        .label => std.fmt.allocPrint(a, "TEXT LAYER or ATTACH: {s}", .{why}),
        .group => std.fmt.allocPrint(a, "GROUP {s}: {s}", .{ p.name(@fromBackingInt(@intCast(row.a))), why }),
        .device => std.fmt.allocPrint(a, "DEVICE {s}: {s}", .{ p.name(@fromBackingInt(@intCast(row.a))), why }),
        .control => std.fmt.allocPrint(a, "LVS option {s}: {s}", .{ @tagName(@as(program.Control, @fromBackingInt(@intCast(row.a)))), why }),
        .layer_map, .precision, .rule_end, .lost, .not_lowered => why,
    };
}

// ---- private ----

/// Whether GPurify can write `name` in double quotes.
fn quotable(name: []const u8) bool {
    if (name.len == 0) return false;
    for (name) |c| if (c == '"' or c == '\\' or !std.ascii.isPrint(c)) return false;
    return true;
}

/// A rule-check name as part of a layer name: every character GPurify
/// does not spell in a layer name becomes `_`.
fn mangle(arena: Allocator, name: []const u8) Allocator.Error![]const u8 {
    const out = try std.ascii.allocLowerString(arena, name);
    for (out) |*c| if (!(std.ascii.isAlphanumeric(c.*) or c.* == '_')) {
        c.* = '_';
    };
    if (out.len > 0 and std.ascii.isDigit(out[0])) return std.fmt.allocPrint(arena, "r_{s}", .{out});
    return out;
}
