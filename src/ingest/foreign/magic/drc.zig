//! A Magic `drc` section → rules. One style variant is read (`--rd
//! variant=<name>`, else the first the style lists). Each rule's reason
//! names it: the last `(...)` in the reason is its id. Distances are in
//! Magic units over the section's `scalefactor`, a Magic unit the
//! `cifinput` style's. `width`, `spacing`, `surround`, `overhang`, `area`
//! and `rect_only` are lowered; every other rule is refused by name. A
//! rule over types no `cifinput` layer reads can never fire on a layout
//! read from GDS and is noted (N3856); a rule whose form can report fewer
//! places than Magic says so in its note (E3824) and its comment. In: the section's lines and the
//! types `cif.zig` defined. Out: rows. Cites docs/src/reference/deck/magic.md.
//!
//! Contents:
//! - `pub fn read(t: *Tech, head: u32, body: []const Line) Allocator.Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const program = @import("../program.zig");
const NodeId = program.NodeId;
const Check = program.Check;
const none = program.none;
const tech_ = @import("tech.zig");
const Tech = tech_.Tech;
const Line = tech_.Line;
const Set = tech_.Set;
const Fail = tech_.Fail;
const Dec = @import("../../deck/units.zig").Dec;
const fewer = @import("fewer.zig");
const category = @import("../klayout/layer.zig").category;

/// Magic rules GPurify has no exact counterpart for, refused by name.
const unlowered = [_][]const u8{ "edge4way", "edge", "exact_overlap", "extend", "widespacing", "maxwidth", "angles", "notch", "off_grid", "no_overlap", "cifwidth", "cifspacing", "cifmaxwidth", "cifarea", "cifoff_grid", "option", "stepsize" };

/// `scale` null: a refused `scalefactor` left no distance known.
const Rules = struct { t: *Tech, scale: ?Dec };

/// Reads the chosen variant of the `drc` section `body`.
pub fn read(t: *Tech, head: u32, body: []const Line) Allocator.Error!void {
    t.line = head;
    const lambda = t.lambda orelse return t.note("drc: no cifinput style says how long a Magic unit is", .E3806);
    var variant: []const u8 = "";
    var on = true;
    var styles: u32 = 0;
    var r: Rules = .{ .t = t, .scale = lambda };
    for (body) |l| {
        t.line = l.line;
        const w = l.words[0];
        if (eql(w, "style")) {
            styles += 1;
            // The first style's rules are the deck's.
            if (styles > 1) {
                try t.note(try std.fmt.allocPrint(t.arena, "drc style {s}: another set of rules", .{if (l.words.len > 1) l.words[1] else ""}), .N3851);
                continue;
            }
            if (l.words.len >= 4 and eql(l.words[2], "variants")) variant = choose(t, l.words[3]);
            try t.note(try std.fmt.allocPrint(t.arena, "drc style {s}({s})", .{ if (l.words.len > 1) l.words[1] else "", variant }), .N3854);
            continue;
        }
        if (styles > 1) continue;
        if (eql(w, "variants")) {
            if (l.words.len != 2) return t.note(try std.fmt.allocPrint(t.arena, "variants of {d} words: no rule after it is read", .{l.words.len}), .E3802);
            on = (eql(l.words[1], "*") or has(l.words[1], variant));
            continue;
        }
        if (!on) continue;
        rule(&r, l) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.Refused => {
                try t.note(try std.fmt.allocPrint(t.arena, "{s}: {s}", .{ w, t.why.what }), t.why.code);
                if (eql(w, "scalefactor")) r.scale = null;
            },
        };
    }
}

// ---- private ----

fn eql(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}

fn choose(t: *const Tech, list: []const u8) []const u8 {
    for (t.defines) |d| if (std.mem.startsWith(u8, d, "variant=")) return d["variant=".len..];
    return std.mem.trim(u8, std.mem.sliceTo(list, ','), "()");
}

fn has(list: []const u8, v: []const u8) bool {
    var it = std.mem.splitScalar(u8, list, ',');
    while (it.next()) |x| if (eql(std.mem.trim(u8, x, "()"), v)) return true;
    return false;
}

fn rule(r: *Rules, l: Line) Fail!void {
    const t = r.t;
    const w = l.words[0];
    const n = l.words.len;
    if (eql(w, "scalefactor")) {
        if (n != 2) return t.refuse("scalefactor of {d} words", .{n}, .E3802);
        const f = std.fmt.parseInt(u32, l.words[1], 10) catch return t.refuse("the factor {s}", .{l.words[1]}, .E3801);
        var e: i32 = 0;
        var k = f;
        while (k > 1 and k % 10 == 0) : (e += 1) k /= 10;
        if (k != 1) return t.refuse("a factor not a power of ten", .{}, .E3804);
        r.scale = .{ .m = t.lambda.?.m, .e = t.lambda.?.e - e };
        return;
    }
    if (eql(w, "cifstyle")) return t.note("cifstyle: the output style Magic's own cif rules read", .N3851);
    for (unlowered) |u| if (eql(w, u)) return t.refuse("a rule GPurify's deck has no exact counterpart for", .{}, .E3804);
    const forms = [_]struct { []const u8, usize }{ .{ "width", 4 }, .{ "spacing", 6 }, .{ "surround", 6 }, .{ "overhang", 5 }, .{ "area", 5 }, .{ "rect_only", 3 } };
    const want = for (forms) |f| {
        if (eql(w, f[0])) break f[1];
    } else return t.refuse("a rule the reader does not know", .{}, .E3821);
    if (eql(w, "spacing") and n == 7 and eql(l.words[4], "corner_ok")) return t.refuse("spacing corner_ok", .{}, .E3804);
    if (n != want) return t.refuse("{d} words, not {d}", .{ n, want }, .E3802);
    const why = l.words[n - 1];
    const a = try types(r, l.words[1]) orelse return none_(t, l.words[1]);
    const sa = try t.typeSet(l.words[1]);
    if (eql(w, "rect_only")) {
        try open(t, why, try fewer.causes(t, sa, false));
        try t.prog.stmt(t.arena, .output, t.where(), @backingInt(try t.prog.node(t.arena, .{ .tag = .non_rectangles, .a = @backingInt(a), .b = 0 })), 0);
        return t.prog.stmt(t.arena, .rule_end, t.where(), 0, 0);
    }
    if (eql(w, "width") or eql(w, "area")) {
        const area = eql(w, "area");
        const limit = try amount(r, l.words[2], area);
        return emit(t, why, try fewer.causes(t, sa, !area), if (area) .area else .width, a, none, limit);
    }
    const limit = try amount(r, l.words[3], false);
    const b = try types(r, l.words[2]) orelse return none_(t, l.words[2]);
    const sb = try t.typeSet(l.words[2]);
    var all = try sa.clone(t.arena);
    all.setUnion(sb);
    const short = try fewer.causes(t, all, true);
    if (eql(w, "overhang")) {
        const plane = t.samePlane(all) orelse return t.refuse("overhang between types of two planes", .{}, .E3804);
        // Magic starts at each edge the two lists share, out through `a`,
        // and at each edge of `b` beside no type at all: the edges of `b`
        // inside the union, and those on the edge of all the plane holds.
        const both = try t.prog.node(t.arena, .{ .tag = .@"or", .a = @backingInt(a), .b = @backingInt(b) });
        var from = try t.prog.node(t.arena, .{ .tag = .inside_part, .a = @backingInt(b), .b = @backingInt(both) });
        if (try covered(t, plane)) |c| {
            const bare = try t.prog.node(t.arena, .{ .tag = .coincident, .a = @backingInt(b), .b = @backingInt(c) });
            from = try t.prog.node(t.arena, .{ .tag = .@"or", .a = @backingInt(from), .b = @backingInt(bare) });
        } else try t.note("overhang: an edge beside no type at all, on a plane with a refused type", .E3807);
        return emit(t, why, short, .overhang, from, @backingInt(both), limit);
    }
    const mode = l.words[4];
    if (eql(w, "spacing")) {
        if (!eql(mode, "touching_ok") and !eql(mode, "touching_illegal")) return t.refuse("spacing {s}", .{mode}, .E3804);
        const two: Check = if (eql(mode, "touching_ok")) .space2 else .space_touch;
        if (sa.eql(sb)) return emit(t, why, short, .space, a, none, limit);
        // The first list within the second: its own shapes apart (a notch
        // included), and apart from the second list's other types.
        var rest = try sb.clone(t.arena);
        var inside = true;
        var it = sa.iterator(.{});
        while (it.next()) |k| {
            if (!sb.isSet(k)) inside = false;
            rest.unset(k);
        }
        var common = try sa.clone(t.arena);
        common.setIntersection(sb);
        if (!inside and common.count() > 0) return t.refuse("spacing between type lists that share some types", .{}, .E3804);
        if (!inside) return emit(t, why, short, two, a, @backingInt(b), limit);
        try open(t, why, short);
        try check(t, .space, a, none, limit);
        if (try nodeOf(t, rest)) |o| try check(t, two, a, @backingInt(o), limit);
        return t.prog.stmt(t.arena, .rule_end, t.where(), 0, 0);
    }
    assert(eql(w, "surround"));
    // Magic measures out from the inner types' edges, so the host is both
    // lists; with `absence_ok` an inner shape touching no outer type passes.
    const outer = try t.prog.node(t.arena, .{ .tag = .@"or", .a = @backingInt(a), .b = @backingInt(b) });
    if (eql(mode, "absence_illegal")) return emit(t, why, short, .enclosure_all, a, @backingInt(outer), limit);
    if (!eql(mode, "absence_ok")) return t.refuse("surround {s}", .{mode}, .E3804);
    const rest = try t.prog.node(t.arena, .{ .tag = .not, .a = @backingInt(b), .b = @backingInt(a) });
    const by = try t.prog.list(t.arena, &.{ @backingInt(program.Select.interact), 0, @backingInt(rest) });
    const inner = try t.prog.node(t.arena, .{ .tag = .select, .a = @backingInt(a), .b = by });
    return emit(t, why, short, .enclosure_all, inner, @backingInt(outer), limit);
}

/// A rule whose types no `cifinput` layer reads.
fn none_(t: *Tech, list: []const u8) Fail!void {
    var it = (try t.typeSet(list)).iterator(.{});
    while (it.next()) |k| if (t.composed.isSet(k)) return t.refuse("types {s}: Magic makes them only by painting others over each other", .{list}, .E3804);
    return t.note(try std.fmt.allocPrint(t.arena, "types {s}: no cifinput layer reads them, so the rule never fires", .{list}), .N3856);
}

/// One rule of one check; `short` as `open` takes it.
fn emit(t: *Tech, why: []const u8, short: ?[]const u8, c: Check, a: NodeId, b: u32, limit: Dec) Fail!void {
    try open(t, why, short);
    try check(t, c, a, b, limit);
    try t.prog.stmt(t.arena, .rule_end, t.where(), 0, 0);
}

fn check(t: *Tech, c: Check, a: NodeId, b: u32, limit: Dec) Fail!void {
    const lim = try t.prog.number(t.arena, limit);
    try t.prog.stmt(t.arena, .check, t.where(), @backingInt(c), try t.prog.list(t.arena, &.{ @backingInt(a), b, @backingInt(lim) }));
}

/// Opens a rule named from its reason: the last `(...)` in it, else its
/// line. `short`: why it can report fewer places than Magic, or null.
fn open(t: *Tech, why: []const u8, short: ?[]const u8) Fail!void {
    const close = std.mem.lastIndexOfScalar(u8, why, ')');
    const start = if (close) |c| std.mem.lastIndexOfScalar(u8, why[0..c], '(') else null;
    const base = if (start != null and close.? > start.? + 1)
        try category(t.arena, why[start.? + 1 .. close.?])
    else
        try std.fmt.allocPrint(t.arena, "magic.{d}", .{t.line});
    const key = try std.ascii.allocLowerString(t.arena, base);
    const seen = t.rules.get(key) orelse 0;
    try t.rules.put(t.arena, key, seen + 1);
    const id = if (seen == 0) base else try std.fmt.allocPrint(t.arena, "{s}._{d}", .{ base, seen + 1 });
    var comment: []const u8 = std.mem.replaceOwned(u8, t.arena, why, "\n", " ") catch return error.OutOfMemory;
    if (short) |cause| {
        try t.note(try std.fmt.allocPrint(t.arena, "rule {s} reports fewer places than Magic: {s}", .{ id, cause }), .E3824);
        comment = try std.fmt.allocPrint(t.arena, "{s}; reports fewer places than Magic: {s}", .{ comment, cause });
    }
    try t.prog.stmt(t.arena, .rule_begin, t.where(), @backingInt(try t.prog.intern(t.arena, id)), @backingInt(try t.prog.intern(t.arena, comment)));
}

/// `word` Magic units (squared for an area) in micrometres.
fn amount(r: *const Rules, word: []const u8, area: bool) Fail!Dec {
    const t = r.t;
    const d = Dec.parse(word, false) orelse return t.refuse("the distance {s}", .{word}, .E3801);
    const s = r.scale orelse return t.refuse("the distance {s}, the section's scalefactor refused", .{word}, .E3807);
    if (!area) return mul(t, d, s);
    return mul(t, try mul(t, d, s), s);
}

fn mul(t: *Tech, a: Dec, b: Dec) Fail!Dec {
    const m = std.math.mul(i128, a.m, b.m) catch return t.refuse("a distance too large", .{}, .E3804);
    return .{ .m = m, .e = a.e + b.e };
}

/// The layer every type of plane `p` covers together, declared once; null
/// when a refused type leaves it unknown.
fn covered(t: *Tech, p: u8) Fail!?NodeId {
    if (t.covered.get(p)) |n| return n;
    if (t.types_lost) return null;
    var set = try Set.initEmpty(t.arena, t.type_names.items.len);
    for (t.defs.items, 0..) |d, k| {
        if (!t.onPlane(@intCast(k), p)) continue;
        if (d == .refused) return null;
        set.set(k);
    }
    const union_ = (try nodeOf(t, set)).?;
    const name = try t.fresh(try std.fmt.allocPrint(t.arena, "plane_{d}", .{p}));
    try t.prog.stmt(t.arena, .derived, t.where(), @backingInt(name), @backingInt(union_));
    const n = try t.prog.node(t.arena, .{ .tag = .layer, .a = @backingInt(name), .b = 0 });
    try t.covered.put(t.arena, p, n);
    return n;
}

/// The union of the types `list` names, each declared as a layer once;
/// null when no `cifinput` layer reads any of them.
fn types(r: *const Rules, list: []const u8) Fail!?NodeId {
    return nodeOf(r.t, try r.t.typeSet(list));
}

/// The union of the types of `set`, each declared as a layer once; null
/// when no `cifinput` layer reads any of them.
fn nodeOf(t: *Tech, set: Set) Fail!?NodeId {
    var out: ?NodeId = null;
    var it = set.iterator(.{});
    while (it.next()) |k| {
        const n = switch (t.defs.items[k]) {
            .empty => continue,
            .refused => |why| return t.refuse("{s}", .{why}, .E3807),
            .node => |n| n,
        };
        const name = t.layer.items[k] orelse blk: {
            const name = try t.fresh(try category(t.arena, t.type_names.items[k]));
            try t.prog.stmt(t.arena, .derived, t.where(), @backingInt(name), @backingInt(n));
            t.layer.items[k] = name;
            break :blk name;
        };
        const ln = try t.prog.node(t.arena, .{ .tag = .layer, .a = @backingInt(name), .b = 0 });
        out = if (out) |o| try t.prog.node(t.arena, .{ .tag = .@"or", .a = @backingInt(o), .b = @backingInt(ln) }) else ln;
    }
    return out;
}
