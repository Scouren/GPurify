//! The deck's one-line statements other than rules, `lvs` and the parasitic
//! stack: `grid`, `let`, `layer`, `ignore`, `connect`, `device`, `matching`,
//! `fill`, `widen`, `report`, `waive`, `boundary`, `derived_supply`, `netlist_scale`, `netlist_positional_wl` → rows of
//! the `DeckSource`. Grammar: docs/src/reference/deck/README.md (Statements).
//! Ported from crates/ingest/src/deck/parse.rs (the statement methods of those
//! names, `bind`, `unbound`, `check_ignored`, `gds_pair`, `net_name`);
//! `matching` is new in the rewrite (UW-ASIC/GPurify#84).
//!
//! Contents:
//! - `pub fn grid(p: *Parser, span: Span) PErr!void`, `pub fn let_(p: *Parser) PErr!void`
//! - `pub fn bind(p: *Parser, name: []const u8, span: Span, v: Val) PErr!void`
//! - `pub fn layer(p: *Parser) PErr!void`, `pub fn ignore(p: *Parser) PErr!void`,
//!   `pub fn checkIgnored(p: *Parser) Allocator.Error!void`
//! - `pub fn connect(p: *Parser) PErr!void`, `pub fn device(p: *Parser) PErr!void`, `pub fn matching(p: *Parser) PErr!void`
//! - `pub fn fill(p: *Parser) PErr!void`, `pub fn widen(p: *Parser) PErr!void`, `pub fn report(p: *Parser) PErr!void`
//! - `pub fn waive(p: *Parser) PErr!void`, `pub fn boundary(p: *Parser, span: Span) PErr!void`,
//!   `pub fn derivedSupply(p: *Parser) PErr!void`,
//!   `pub fn netlistScale(p: *Parser, span: Span) PErr!void`, `pub fn netlistPositionalWl(p: *Parser, span: Span) PErr!void`
//! - `pub const devices`
//! - each statement's local `Reader.read`, the `keyed`/`minMax` callback

const std = @import("std");
const geom = @import("geom");
const Dbu = geom.Dbu;
const parser = @import("../parser.zig");
const Parser = parser.Parser;
const PErr = parser.PErr;
const Span = parser.Span;
const Token = @import("../lex.zig").Token;
const Val = parser.Val;
const tables = @import("../tables.zig");
const source = @import("../source.zig");
const DeviceKind = tables.DeviceKind;
const convert = @import("../convert.zig");
const Dim = @import("../kinds.zig").Dim;
const parse_layers = @import("layers.zig");
const parse_props = @import("props.zig");
const props = @import("../props.zig");
const parse_rules = @import("rules.zig");
const parse_layermap = @import("layermap.zig");

/// The device kinds a `device` statement names, by word.
pub const devices = [_]struct { []const u8, DeviceKind }{
    .{ "mos", .mos },             .{ "bjt", .bjt },     .{ "resistor", .resistor },
    .{ "capacitor", .capacitor }, .{ "diode", .diode }, .{ "inductor", .inductor },
};

/// The `matching` keys, as `keyed` takes them.
const matching_names = blk: {
    var names: [tables.matching_keys.len][]const u8 = undefined;
    for (tables.matching_keys, &names) |k, *n| n.* = k.name;
    break :blk names;
};
const matching_list = "avt, abeta, ar, svt or ka";

pub fn grid(p: *Parser, span: Span) PErr!void {
    const v = try p.value();
    if (p.deck_grid != null) return p.fail(span, "the grid is already stated", .{});
    const nm = try convert.quantity(p, v, .length, "grid");
    if (nm.m <= 0) return p.fail(v.span(), "the grid must be positive", .{});
    p.deck_grid = nm;
}

pub fn let_(p: *Parser) PErr!void {
    const name = try p.ident("a name");
    _ = try p.expect("=");
    const v = try p.value();
    return bind(p, name.name, name.span, v);
}

/// Binds a name once; a name taken by a binding or a layer is an error.
pub fn bind(p: *Parser, name: []const u8, span: Span, v: Val) PErr!void {
    try unbound(p, name, span);
    try p.env.append(p.scratch, .{ .name = name, .value = v });
}

pub fn layer(p: *Parser) PErr!void {
    const name = try p.ident("a layer name");
    _ = try p.expect("=");
    if (p.is("gds") and p.peekAt(1).tok == .punct and std.mem.eql(u8, p.text(p.peekAt(1)), "(")) {
        _ = p.bump();
        const pair = try gdsPair(p);
        // A map already declared it so: the line adds nothing.
        if (try parse_layermap.again(p, name, pair)) return;
        try unbound(p, name.name, name.span);
        try p.out.layers.append(p.arena, .{ .name = name.name, .stream = pair });
    } else {
        try unbound(p, name.name, name.span);
        const expr = try parse_layers.layerExpr(p);
        if (parse_layers.edgesOf(p, expr)) try p.edge_layers.put(p.scratch, name.name, {});
        if (parse_layers.byNet(p, expr)) try p.net_layers.put(p.scratch, name.name, {});
        const fold = switch (expr) {
            .layer => return p.fail(name.span, "a derived layer needs an operator (and, or, not) or an operation (`.sized(..)`)", .{}),
            .op, .group, .call => |f| f,
        };
        var count: u32 = 0;
        const operands = try parse_layers.lowerOperands(p, name.name, fold.operands, &count);
        try p.out.derived.append(p.arena, .{ .name = name.name, .op = fold.op, .layers = operands });
    }
    try p.layers.put(p.scratch, name.name, {});
}

/// `ignore gds(L, D)`: geometry on this stream pair is dropped, not refused.
pub fn ignore(p: *Parser) PErr!void {
    const word = try p.ident("`gds`");
    if (!std.mem.eql(u8, word.name, "gds")) return p.fail(word.span, "expected `gds(layer, datatype)`, found `{s}`", .{word.name});
    const pair = try gdsPair(p);
    const at: Span = .{ .start = word.span.start, .end = p.toks[p.pos -| 1].end };
    for (p.ignored_at.items) |seen| if (seen.pair[0] == pair[0] and seen.pair[1] == pair[1]) {
        return p.fail(at, "gds({d}, {d}) is already ignored", .{ pair[0], pair[1] });
    };
    try p.ignored_at.append(p.scratch, .{ .pair = pair, .span = at });
    try p.out.ignored.append(p.arena, pair);
}

/// An ignored pair that is also a declared layer contradicts itself; run
/// once every statement is read, because a layer may be declared later.
pub fn checkIgnored(p: *Parser) std.mem.Allocator.Error!void {
    for (p.ignored_at.items) |ig| for (p.out.layers.items) |l| {
        if (l.stream[0] != ig.pair[0] or l.stream[1] != ig.pair[1]) continue;
        const err = p.fail(ig.span, "gds({d}, {d}) is ignored, but layer `{s}` is declared on it", .{ ig.pair[0], ig.pair[1], l.name });
        if (err == error.OutOfMemory) return error.OutOfMemory;
        break;
    };
}

pub fn connect(p: *Parser) PErr!void {
    const what = try p.ident("conductors, touch_within_layer, global, via, soft_via or label");
    const c = &p.out.connectivity;
    const read: []const []const u8 = if (eql(what.name, "conductors")) blk: {
        const listed = try p.layerList();
        try c.conductors.appendSlice(p.arena, listed);
        break :blk listed;
    } else if (eql(what.name, "touch_within_layer")) blk: {
        if (p.touch) return p.fail(what.span, "touch_within_layer is already stated", .{});
        p.touch = true;
        c.intra_layer_touch = true;
        break :blk &.{};
    } else if (eql(what.name, "global")) blk: {
        try c.global.append(p.arena, try p.layerWord());
        break :blk c.global.items[c.global.items.len - 1 ..];
    } else if (eql(what.name, "via")) blk: {
        const cut = try p.layerWord();
        const list_at = p.peek();
        const joined = try p.layerList();
        if (joined.len < 2) return p.failTok(list_at, "a via joins 2 layers or more, got {d}", .{joined.len});
        // In a stack each layer once: a repeat would shield a layer from itself.
        if (joined.len > 2) for (joined, 0..) |name, at| {
            for (joined[0..at]) |before| if (eql(before, name)) return p.failTok(list_at, "{s} is listed twice", .{name});
        };
        try c.vias.append(p.arena, .{ .layer = cut, .connects = .{ joined[0], joined[1] }, .below = joined[2..] });
        break :blk try std.mem.concat(p.scratch, []const u8, &.{ &.{cut}, joined });
    } else if (eql(what.name, "soft_via")) blk: {
        // One way, upper to lower: a stack has no meaning here.
        const cut = try p.layerWord();
        const list_at = p.peek();
        const joined = try p.layerList();
        if (joined.len != 2) return p.failTok(list_at, "a soft via joins an upper and a lower layer, got {d}", .{joined.len});
        if (eql(joined[0], joined[1])) return p.failTok(list_at, "a soft via joins {s} to itself", .{joined[0]});
        try c.soft_vias.append(p.arena, .{ .layer = cut, .connects = .{ joined[0], joined[1] } });
        break :blk try std.mem.concat(p.scratch, []const u8, &.{ &.{cut}, joined });
    } else if (eql(what.name, "label")) blk: {
        const text = try p.layerWord();
        _ = try p.expect("names");
        try c.labels.append(p.arena, .{ .layer = text, .names = try p.layerWord() });
        const row = c.labels.items[c.labels.items.len - 1];
        break :blk try p.scratch.dupe([]const u8, &.{ row.layer, row.names });
    } else return p.fail(what.span, "unknown connect `{s}`; expected conductors, touch_within_layer, global, via, soft_via or label", .{what.name});
    // Extraction reads every layer a connect line names (E3601).
    try parse_layers.refuseByNet(p, read, .{ .start = what.span.start, .end = p.toks[p.pos - 1].end }, "connect");
}

pub fn device(p: *Parser) PErr!void {
    const word = try p.ident("a device kind");
    const kind = for (devices) |d| {
        if (eql(d[0], word.name)) break d[1];
    } else return p.fail(word.span, "unknown device kind `{s}`; expected mos, bjt, resistor, capacitor, diode or inductor", .{word.name});
    const marker = try p.layerWord();
    _ = try p.expect("model");
    const model = try p.model();
    _ = try p.expect("terminals");
    const terminals = try p.layerList();
    // Extraction recognises devices from these layers (E3601).
    const read_at: Span = .{ .start = word.span.start, .end = p.toks[p.pos - 1].end };
    try parse_layers.refuseByNet(p, &.{marker}, read_at, "device");
    try parse_layers.refuseByNet(p, terminals, read_at, "device");
    var value: tables.DeviceValue = .{};
    var fins: ?[]const u8 = null;
    var measure: ?tables.DeviceGeometry = null;
    var call: ?props.Call = null;
    while (!p.lineEnd()) {
        const key = try p.ident("a device value");
        if (eql(key.name, "properties")) {
            if (call != null) return p.failCode(key.span, .E3905, "`properties` is given twice", .{});
            call = try parse_props.clause(p, key.span);
            continue;
        }
        if (eql(key.name, "measure")) {
            // Each kind measures one way; a diode and a cell none.
            const own: ?tables.DeviceGeometry = switch (kind) {
                .mos => .edges,
                .resistor => .path,
                .capacitor => .plate,
                .bjt => .emitters,
                .inductor => .spiral,
                .diode, .cell => null,
            };
            const want = own orelse return p.fail(key.span, "{s} {s} has no `measure`", .{ article(wordOf(kind)), wordOf(kind) });
            if (measure != null) return p.fail(key.span, "`measure` is given twice", .{});
            const how = try p.ident(@tagName(want));
            if (!eql(how.name, @tagName(want))) return p.fail(how.span, "unknown measure `{s}` for {s} {s}; expected {t}", .{ how.name, article(wordOf(kind)), wordOf(kind), want });
            measure = want;
            continue;
        }
        if (eql(key.name, "fins")) {
            if (kind != .mos) return p.fail(key.span, "`fins` is a mos's value, not {s} {s}'s", .{ article(wordOf(kind)), wordOf(kind) });
            if (fins != null) return p.fail(key.span, "`fins` is given twice", .{});
            fins = try p.layerWord();
            try parse_layers.refuseByNet(p, &.{fins.?}, key.span, "device");
            continue;
        }
        if (eql(key.name, "fin_width") or eql(key.name, "fin_pitch")) {
            if (kind != .mos) return p.fail(key.span, "`{s}` is a mos's value, not {s} {s}'s", .{ key.name, article(wordOf(kind)), wordOf(kind) });
            const into = if (eql(key.name, "fin_width")) &value.fin_width else &value.fin_pitch;
            if (into.* != null) return p.fail(key.span, "`{s}` is given twice", .{key.name});
            const stated = try p.value();
            const len = try convert.length(p, stated, key.name);
            if (len <= 0) return p.fail(stated.span(), "`{s}` must be positive", .{key.name});
            into.* = len;
            continue;
        }
        // A transistor is an n- or a p-channel switch, never both.
        if ((eql(key.name, "on_gate_min") and value.on_gate_max_mv != null) or (eql(key.name, "on_gate_max") and value.on_gate_min_mv != null)) {
            return p.fail(key.span, "a transistor takes on_gate_min (n-channel) or on_gate_max (p-channel), not both", .{});
        }
        const Slot = struct { []const u8, *?f64, Dim, DeviceKind };
        const slots = [_]Slot{
            .{ "sheet", &value.sheet_ohm_sq, .resistance, .resistor },
            .{ "area_cap", &value.area_cap_af_um2, .cap_per_area, .capacitor },
            .{ "fringe_cap", &value.fringe_cap_af_um, .cap_per_length, .capacitor },
            .{ "inductance", &value.inductance_nh, .inductance, .inductor },
            .{ "on_gate_min", &value.on_gate_min_mv, .voltage, .mos },
            .{ "on_gate_max", &value.on_gate_max_mv, .voltage, .mos },
            .{ "corner", &value.corner_squares, .fraction, .resistor },
            .{ "vth", &value.vth_mv, .voltage, .mos },
            .{ "gamma", &value.body_gamma, .scalar, .mos },
            .{ "phi", &value.body_phi_mv, .voltage, .mos },
        };
        const slot = for (slots) |s| {
            if (eql(s[0], key.name)) break s;
        } else return p.fail(key.span, "unknown device value `{s}`; expected sheet or corner (a resistor), area_cap or fringe_cap (a capacitor), inductance (an inductor), on_gate_min, on_gate_max, vth, gamma, phi, fins, fin_width or fin_pitch (a mos), measure or properties", .{key.name});
        if (slot[3] != kind) {
            const owner = wordOf(slot[3]);
            const own = wordOf(kind);
            return p.fail(key.span, "`{s}` is {s} {s}'s value, not {s} {s}'s", .{ key.name, article(owner), owner, article(own), own });
        }
        const stated = try p.value();
        const number = (try convert.quantity(p, stated, slot[2], key.name)).toF64();
        // A decimal past f64's range reads as infinite: no value at all.
        if (!std.math.isFinite(number)) return p.fail(stated.span(), "`{s}` is too large a number", .{key.name});
        if (slot[1].* != null) return p.fail(key.span, "`{s}` is given twice", .{key.name});
        // A bend counts some part of a square, never none.
        if (slot[1] == &value.corner_squares and !(number > 0 and number <= 1)) return p.fail(stated.span(), "`corner` must be more than 0 and at most 1 square", .{});
        // A threshold drop and the body effect only ever lower what a
        // channel passes; a zero or negative one is no drop at all.
        if ((slot[1] == &value.vth_mv or slot[1] == &value.body_gamma or slot[1] == &value.body_phi_mv) and !(number > 0)) return p.fail(stated.span(), "`{s}` must be positive", .{key.name});
        slot[1].* = number;
    }
    // The drop's direction is the channel's: n passes a low level whole, p a high one.
    if (value.vth_mv != null and value.on_gate_min_mv == null and value.on_gate_max_mv == null) return p.failTok(p.peek(), "`vth` needs on_gate_min (an n-channel) or on_gate_max (a p-channel): the threshold drop's direction is the channel's", .{});
    if ((value.body_gamma == null) != (value.body_phi_mv == null)) return p.failTok(p.peek(), "`gamma` and `phi` state the body effect together", .{});
    if (value.body_gamma != null and value.vth_mv == null) return p.failTok(p.peek(), "`gamma` and `phi` raise the threshold `vth` states; this row states none", .{});
    // A fin's width and pitch size the fins `fins` counts; the junctions
    // read the diffusion regions `measure edges` builds.
    if (fins == null and (value.fin_width != null or value.fin_pitch != null)) return p.failTok(p.peek(), "`fin_width` and `fin_pitch` size the fins of a `fins` layer; this row names none", .{});
    if (value.fin_width != null and measure != .edges) return p.failTok(p.peek(), "`fin_width` needs `measure edges`: the junctions are the source's and drain's regions", .{});
    if (call) |c| try parse_props.bind(p, c, .{ .kind = kind, .marker = marker, .terminals = terminals, .fins = fins });
    try p.out.devices.append(p.arena, .{ .kind = kind, .marker = marker, .model = model, .terminals = terminals, .value = value, .fins = fins, .measure = measure orelse .box, .properties = call });
}

/// `matching "<model>" pair|single <key> <value> ..`: a device model's
/// mismatch coefficients, at least one, each positive and given once; one
/// statement per model.
pub fn matching(p: *Parser) PErr!void {
    const at = p.peek();
    const model = try p.model();
    for (p.out.matching.items, p.matching_at.items) |row, first| if (eql(row.model, model)) {
        return p.failTok(at, "matching \"{s}\" is already stated on {f}", .{ model, p.lineOf(first) });
    };
    const word = try p.ident("pair or single");
    const basis = std.meta.stringToEnum(tables.MatchingBasis, word.name) orelse
        return p.fail(word.span, "unknown basis `{s}`; expected pair or single", .{word.name});
    const Reader = struct {
        values: [tables.matching_keys.len]?f64 = @splat(null),
        pub fn read(r: *@This(), q: *Parser, key_at: usize, key: []const u8) PErr!bool {
            const v = try q.value();
            const si = (try convert.quantity(q, v, tables.matching_keys[key_at].dim, key)).toF64();
            if (!(si > 0.0 and std.math.isFinite(si))) return q.fail(v.span(), "{s} must be positive", .{key});
            const was = r.values[key_at];
            r.values[key_at] = si;
            return was == null;
        }
    };
    var r: Reader = .{};
    try p.keyed("matching", &matching_names, "a matching key", matching_list, &r);
    for (r.values) |v| {
        if (v != null) break;
    } else return p.failTok(at, "matching \"{s}\" states nothing; expected {s}", .{ model, matching_list });
    var stated: tables.Matching = .{};
    inline for (tables.matching_keys, r.values) |k, v| @field(stated, k.name) = v;
    try p.matching_at.append(p.scratch, at.start);
    try p.out.matching.append(p.arena, .{ .model = model, .basis = basis, .stated = stated });
}

/// `fill <layer> for <layer> size <l> space <l> keep <l> avoid [..]`, every
/// key required once, in any order.
pub fn fill(p: *Parser) PErr!void {
    const on = try p.layerWord();
    _ = try p.expect("for");
    const density = try p.layerWord();
    const Reader = struct {
        lengths: [3]?Dbu = .{ null, null, null },
        avoid: ?[]const []const u8 = null,
        pub fn read(r: *@This(), q: *Parser, at: usize, key: []const u8) PErr!bool {
            if (at == 3) {
                const was = r.avoid;
                r.avoid = try q.layerList();
                return was == null;
            }
            const v = try q.value();
            const len = try convert.length(q, v, key);
            // `keep` may be zero (fill may touch what it avoids); the rest draw.
            if (len < 0 or (at < 2 and len == 0)) return q.fail(v.span(), "{s} must be positive", .{key});
            const was = r.lengths[at];
            r.lengths[at] = len;
            return was == null;
        }
    };
    var r: Reader = .{};
    const keys = "size, space, keep or avoid";
    try p.keyed("fill", &.{ "size", "space", "keep", "avoid" }, keys, keys, &r);
    if (r.lengths[0] == null or r.lengths[1] == null or r.lengths[2] == null or r.avoid == null) {
        return p.failTok(p.peek(), "fill states size, space, keep and avoid", .{});
    }
    try p.out.edits.fill.append(p.arena, .{ .layer = on, .density = density, .size = r.lengths[0].?, .space = r.lengths[1].?, .keep = r.lengths[2].?, .avoid = r.avoid.? });
}

/// `widen <layer> net "<pattern>" by <len>`.
pub fn widen(p: *Parser) PErr!void {
    const on = try p.layerWord();
    _ = try p.expect("net");
    const net = try p.quoted("a net name pattern in quotes");
    _ = try p.expect("by");
    const v = try p.value();
    const by = try convert.length(p, v, "by");
    if (by <= 0) return p.fail(v.span(), "by must be positive", .{});
    try p.out.edits.widen.append(p.arena, .{ .layer = on, .net = net, .by = by });
}

/// `report p2p "<net>" at [(x, y), ..] [transfer]`, `report coupling
/// "<net>" "<net>"`, `report cluster <len>`, or `report path <rule id>
/// [heatmap <len>]`.
pub fn report(p: *Parser) PErr!void {
    const word = try p.ident("p2p, coupling, cluster or path");
    if (eql(word.name, "p2p")) {
        const net = try netName(p);
        _ = try p.expect("at");
        const v = try p.value();
        if (v != .list) return p.fail(v.span(), "expected a list of points [(x, y), ..]", .{});
        const points = try p.arena.alloc([2]Dbu, v.list.items.len);
        for (v.list.items, points) |item, *pt| {
            if (item != .tuple) return p.fail(item.span(), "expected a point (x, y)", .{});
            if (item.tuple.items.len != 2) return p.fail(item.tuple.span, "a point is (x, y)", .{});
            pt.* = .{ try convert.length(p, item.tuple.items[0], "x"), try convert.length(p, item.tuple.items[1], "y") };
        }
        if (points.len < 2) return p.fail(v.span(), "report p2p needs two or more points", .{});
        var transfer = false;
        if (!p.lineEnd()) {
            const more = try p.ident("`transfer` or the end of the line");
            if (!eql(more.name, "transfer")) return p.fail(more.span, "unknown p2p key `{s}`; expected transfer", .{more.name});
            transfer = true;
        }
        try p.out.reports.p2p.append(p.arena, .{ .net = net, .points = points, .transfer = transfer });
    } else if (eql(word.name, "coupling")) {
        const a = try netName(p);
        try p.out.reports.coupling.append(p.arena, .{ .a = a, .b = try netName(p) });
    } else if (eql(word.name, "cluster")) {
        const v = try p.value();
        const reach = try convert.length(p, v, "cluster");
        if (reach < 0) return p.fail(v.span(), "cluster must be zero or more", .{});
        if (p.out.reports.cluster != null) {
            p.out.reports.cluster = reach;
            return p.fail(word.span, "report cluster is already stated", .{});
        }
        p.out.reports.cluster = reach;
    } else if (eql(word.name, "path")) {
        try reportPath(p);
    } else return p.fail(word.span, "unknown report `{s}`; expected p2p, coupling, cluster or path", .{word.name});
}

/// `waive <rule id> <layer>`, or keyed by what a finding is about:
/// `waive <rule id> net "<glob>"`, `device "<glob>"` or `path (x, y)
/// (x, y)` (report E41). The rule is checked when the deck is lowered,
/// since it may come later; a rule may have several waivers, each once.
pub fn waive(p: *Parser) PErr!void {
    const t = p.peek();
    if (t.tok != .rule_id) return p.failTok(t, "expected the id of the rule to waive", .{});
    _ = p.bump();
    const rule = try parse_rules.ruleId(p, t);
    // A key word followed by its value; a bare word is a layer.
    const word = p.peek();
    const after = p.peekAt(1);
    if (word.tok == .ident and (after.tok == .str or after.tok == .punct)) return waiveKeyed(p, rule, word);
    const on = try p.layerWord();
    for (p.out.waivers.items) |w| if (eql(w.rule, rule) and eql(w.layer, on)) {
        return p.failTok(p.toks[p.pos - 1], "`{s}` is already waived by `{s}`", .{ rule, on });
    };
    try p.out.waivers.append(p.arena, .{ .rule = rule, .layer = on });
}

/// `boundary <layer>`, at most once.
pub fn boundary(p: *Parser, span: Span) PErr!void {
    const on = try p.layerWord();
    const was = p.out.boundary;
    p.out.boundary = on;
    if (was != null) return p.fail(span, "the boundary is already stated", .{});
}

/// `derived_supply "<net>" min <voltage> max <voltage> [from "<supply>"]`:
/// a net a circuit the propagation cannot see through holds within a range
/// (a charge pump's or a regulator's output); `from` names the supply it
/// is made from, off whenever that one is. One statement per net.
pub fn derivedSupply(p: *Parser) PErr!void {
    const at = p.peek();
    const net = try p.quoted("a net name in quotes");
    for (p.out.derived_supplies.items) |row| if (eql(row.net, net)) return p.failTok(at, "derived_supply \"{s}\" is already stated", .{net});
    var row: source.DerivedSupplySource = .{ .net = net, .min_mv = 0, .max_mv = 0 };
    var seen: [3]bool = @splat(false);
    while (!p.lineEnd()) {
        const key = try p.ident("min, max or from");
        const k: usize = if (eql(key.name, "min")) 0 else if (eql(key.name, "max")) 1 else if (eql(key.name, "from")) 2 else return p.fail(key.span, "unknown derived_supply key `{s}`; expected min, max or from", .{key.name});
        if (seen[k]) return p.fail(key.span, "`{s}` is given twice", .{key.name});
        seen[k] = true;
        if (k == 2) {
            const from = try p.quoted("a supply name in quotes");
            if (eql(from, net)) return p.fail(key.span, "a derived supply is not made from itself", .{});
            row.from = from;
            continue;
        }
        const stated = try p.value();
        const mv = (try convert.quantity(p, stated, .voltage, key.name)).toF64();
        if (!std.math.isFinite(mv)) return p.fail(stated.span(), "`{s}` is too large a number", .{key.name});
        if (k == 0) row.min_mv = mv else row.max_mv = mv;
    }
    if (!seen[0] or !seen[1]) return p.failTok(p.peek(), "derived_supply \"{s}\" states its range: min and max", .{net});
    if (row.min_mv > row.max_mv) return p.failTok(at, "derived_supply \"{s}\": min is above max", .{net});
    try p.out.derived_supplies.append(p.arena, row);
}

/// `netlist_scale <length> [all]`, at most once.
pub fn netlistScale(p: *Parser, span: Span) PErr!void {
    const v = try p.value();
    const nm = (try convert.quantity(p, v, .length, "netlist_scale")).toF64();
    if (!(nm > 0.0)) return p.fail(v.span(), "netlist_scale must be positive", .{});
    const was = p.out.netlist_scale_nm;
    p.out.netlist_scale_nm = nm;
    p.out.netlist_scale_all = p.eat("all");
    if (was != null) return p.fail(span, "the netlist scale is already stated", .{});
}

/// `netlist_positional_wl`, at most once.
pub fn netlistPositionalWl(p: *Parser, span: Span) PErr!void {
    if (p.out.netlist_positional_wl) return p.fail(span, "`netlist_positional_wl` is already stated", .{});
    p.out.netlist_positional_wl = true;
}

// ---- private ----

/// The keyed forms of `waive`; `word` is the key, not yet taken.
fn waiveKeyed(p: *Parser, rule: []const u8, word: Token) PErr!void {
    _ = p.bump();
    const name = p.text(word);
    const key: tables.WaiverKey = if (eql(name, "net"))
        .{ .net = try p.quoted("a net name pattern in quotes") }
    else if (eql(name, "device"))
        .{ .device = try p.quoted("a device name pattern in quotes") }
    else if (eql(name, "path"))
        .{ .path = .{ try point(p), try point(p) } }
    else
        return p.failTok(word, "unknown waiver key `{s}`; expected net, device or path", .{name});
    for (p.out.keyed_waivers.items) |w| if (eql(w.rule, rule) and std.meta.activeTag(w.key) == std.meta.activeTag(key) and sameKey(w.key, key)) {
        return p.failTok(word, "`{s}` is already waived by this {s}", .{ rule, name });
    };
    try p.out.keyed_waivers.append(p.arena, .{ .rule = rule, .key = key });
}

/// One `(x, y)` point of a `waive .. path` line.
fn point(p: *Parser) PErr![2]Dbu {
    const v = try p.value();
    if (v != .tuple or v.tuple.items.len != 2) return p.fail(v.span(), "expected a point (x, y)", .{});
    return .{ try convert.length(p, v.tuple.items[0], "x"), try convert.length(p, v.tuple.items[1], "y") };
}

fn sameKey(a: tables.WaiverKey, b: tables.WaiverKey) bool {
    return switch (a) {
        .net => |x| eql(x, b.net),
        .device => |x| eql(x, b.device),
        .path => |x| std.meta.eql(x, b.path),
    };
}

/// `report path <rule id> [heatmap <len>]`: the rule is checked when the
/// deck is lowered, since it may come later.
fn reportPath(p: *Parser) PErr!void {
    const id = try p.ident("the id of a resistance rule");
    for (p.out.reports.path.items) |r| if (eql(r.rule, id.name)) return p.fail(id.span, "report path {s} is already stated", .{id.name});
    var pitch: Dbu = 0;
    if (!p.lineEnd()) {
        const key = try p.ident("`heatmap` or the end of the line");
        if (!eql(key.name, "heatmap")) return p.fail(key.span, "unknown report path key `{s}`; expected heatmap", .{key.name});
        const v = try p.value();
        pitch = try convert.length(p, v, "heatmap");
        if (pitch <= 0) return p.fail(v.span(), "heatmap pitch must be positive", .{});
    }
    try p.out.reports.path.append(p.arena, .{ .rule = id.name, .pitch = pitch });
}

fn eql(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}

/// Refuses a name a binding or a layer already takes.
fn unbound(p: *Parser, name: []const u8, span: Span) PErr!void {
    if (p.bound(name) != null or p.layers.contains(name)) return p.fail(span, "`{s}` is already bound", .{name});
}

/// `(layer, datatype)` after the word `gds`.
fn gdsPair(p: *Parser) PErr![2]u16 {
    _ = try p.expect("(");
    const l = try gdsNumber(p);
    _ = try p.expect(",");
    const d = try gdsNumber(p);
    _ = try p.expect(")");
    return .{ l, d };
}

fn gdsNumber(p: *Parser) PErr!u16 {
    const t = p.peek();
    if (t.tok == .num) {
        _ = p.bump();
        if (t.unit_at == t.end) if (std.fmt.parseInt(u16, p.text(t), 10)) |n| return n else |_| {};
    }
    return p.failTok(t, "expected a GDS number from 0 to 65535", .{});
}

fn wordOf(kind: DeviceKind) []const u8 {
    for (devices) |d| if (d[1] == kind) return d[0];
    return "";
}

fn article(word: []const u8) []const u8 {
    return if (word.len > 0 and std.mem.indexOfScalar(u8, "aeiou", word[0]) != null) "an" else "a";
}

/// A net name in quotes, not empty.
fn netName(p: *Parser) PErr![]const u8 {
    const t = p.peek();
    const name = try p.quoted("a net name in quotes");
    if (name.len == 0) return p.failTok(t, "a net name is not empty", .{});
    return name;
}
