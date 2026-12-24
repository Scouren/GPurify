//! One subcircuit row's cards → its nets, devices and instances: the
//! row's parameter scope (the globals, its parameters, its `.param`
//! cards), the nets CDL's `*.CONNECT`, `*.EQUIV` and `*.RESI` join, then
//! each SPICE/CDL card or Spectre statement in turn. CDL's `$[model]`,
//! `$SUB=`, `$PINS`, `$name=` and `X... / cell` are read here (Calibre and
//! Dracula CDL conventions, manuals not public); an instance's parameters
//! pick or append the callee's row (`Build.variant`). Ported from
//! crates/ingest/src/netlist.rs (`spice_card`, `spectre_card`).
//!
//! Contents:
//! - `pub fn emitVariant(b: *Build, cards: *const Cards, row: u32) Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const tables = @import("../deck/tables.zig");
const DeviceKind = tables.DeviceKind;
const netlist = @import("root.zig");
const Error = netlist.Error;
const RefNetId = netlist.RefNetId;
const lexer = @import("lex.zig");
const Dialect = lexer.Dialect;
const Tok = lexer.Tok;
const Pair = lexer.Pair;
const Cards = lexer.Cards;
const expr = @import("expr.zig");
const Env = expr.Env;
const build = @import("build.zig");
const Build = build.Build;
const Decl = build.Decl;
const read = @import("read.zig");
const Scope = read.Scope;

/// A SPICE card with its CDL extensions taken out.
const Clean = struct {
    /// The head and the tokens left, in order.
    toks: []const Tok,
    /// `$[model]`.
    model: ?Tok = null,
    /// `$SUB=net`.
    sub: ?Tok = null,
    /// `$PINS pin=net…`, null when absent.
    pins: ?[]const Pair = null,
    /// The cell after `/` on an `X` card.
    cell: ?Tok = null,
    /// `$name=value` parameters, `$` dropped.
    params: []const Pair = &.{},
};

/// Writes row `row`, which `Build.variant` appended: its scope, its
/// ports, then every card of its definition's body.
pub fn emitVariant(b: *Build, cards: *const Cards, row: u32) Error!void {
    const v = b.variants.items[row];
    const def = b.defs.items[v.def];
    // A placeholder is its numbered ports and nothing else.
    if (def.placeholder != null) return b.openVariant(row, try portsOfDef(b, v.def), &.{});
    const d = cards.dialect.items[def.card];
    // The scope: globals, this row's parameters, then the body's `.param`s.
    var scope: Scope = .{};
    try scope.appendGlobals(b);
    const own = scope.names.items.len;
    for (b.decls.items[def.params[0]..def.params[1]], b.values.items[v.values[0]..v.values[1]]) |decl, value| try scope.push(b.arena, decl.key, value);
    var locals: std.ArrayList(Decl) = .empty;
    for (def.body[0]..def.body[1]) |k| {
        const card = cards.card(k);
        if (cards.dialect.items[k] != .spice or !std.ascii.eqlIgnoreCase(card[0].text, ".param")) continue;
        for ((try lexer.splitParams(b.arena, card, b.diag)).pairs) |p| try locals.append(b.arena, .{ .key = try b.paramKey(p.key.text, .spice), .value = p.value, .dialect = .spice });
    }
    try read.evalAll(b, locals.items, &scope, own);
    const env = scope.env();
    const ports = try portsOf(b, cards.card(def.card), d);
    // Names joined before any net is made, so each join is one net.
    var aliases: std.ArrayList([2]Tok) = .empty;
    for (def.body[0]..def.body[1]) |k| {
        if (cards.dialect.items[k] != .spice) continue;
        const card = cards.card(k);
        if (std.ascii.eqlIgnoreCase(card[0].text, "*.CONNECT")) {
            if (card.len < 3) return b.fail(error.Unexpected, card[0]);
            for (card[2..]) |t| try aliases.append(b.arena, .{ card[1], t });
        } else if (std.ascii.eqlIgnoreCase(card[0].text, "*.EQUIV")) {
            const split = try lexer.splitParams(b.arena, card, b.diag);
            if (split.head.len > 0 or split.pairs.len == 0) return b.fail(error.Unexpected, card[0]);
            for (split.pairs) |p| try aliases.append(b.arena, .{ p.key, p.value });
        } else if (try shorted(b, card, &env)) |pair| try aliases.append(b.arena, pair);
    }
    try b.openVariant(row, ports, aliases.items);
    for (def.body[0]..def.body[1]) |k| {
        const card = cards.card(k);
        switch (cards.dialect.items[k]) {
            .spice => try spiceCard(b, card, ports, &env),
            .spectre => try spectreCard(b, card, &env),
        }
    }
}

// ---- private ----

/// A definition card's ports: SPICE's positional tokens before its
/// parameters (and a `params:` keyword), Spectre's every name.
fn portsOf(b: *Build, card: []const Tok, d: Dialect) Error![]const Tok {
    if (d == .spectre) return card[2..];
    const head = (try lexer.splitParams(b.arena, card[1..], b.diag)).head;
    if (head.len > 0 and std.ascii.eqlIgnoreCase(head[head.len - 1].text, "params:")) return head[0 .. head.len - 1];
    return head;
}

/// `card` split into its CDL extensions and the rest. `$X=`, `$Y=` and
/// `$T=` place the device on a drawing and are dropped.
fn clean(b: *Build, card: []const Tok) Error!Clean {
    var out: Clean = .{ .toks = &.{} };
    var toks: std.ArrayList(Tok) = .empty;
    var params: std.ArrayList(Pair) = .empty;
    try toks.append(b.arena, card[0]);
    var k: usize = 1;
    while (k < card.len) : (k += 1) {
        const t = card[k];
        const text = t.text;
        if (std.mem.startsWith(u8, text, "$[")) {
            if (text.len < 4 or text[text.len - 1] != ']' or out.model != null) return b.fail(error.Unexpected, t);
            out.model = narrow(t, text[2 .. text.len - 1]);
        } else if (std.ascii.eqlIgnoreCase(text, "$PINS")) {
            var rest: std.ArrayList(Tok) = .empty;
            try rest.append(b.arena, t);
            try rest.appendSlice(b.arena, card[k + 1 ..]);
            const split = try lexer.splitParams(b.arena, rest.items, b.diag);
            if (split.head.len > 0) return b.fail(error.Unexpected, split.head[0]);
            out.pins = split.pairs;
            break;
        } else if (text.len > 1 and text[0] == '$') {
            const eq = std.mem.indexOfScalar(u8, text, '=') orelse return b.fail(error.Unexpected, t);
            const name = text[1..eq];
            const value = narrow(t, text[eq + 1 ..]);
            if (value.text.len == 0) return b.fail(error.Unexpected, t);
            if (std.ascii.eqlIgnoreCase(name, "SUB")) {
                if (out.sub != null) return b.fail(error.Unexpected, t);
                out.sub = value;
            } else if (!(std.ascii.eqlIgnoreCase(name, "X") or std.ascii.eqlIgnoreCase(name, "Y") or std.ascii.eqlIgnoreCase(name, "T"))) {
                try params.append(b.arena, .{ .key = narrow(t, name), .value = value });
            }
        } else if (text[0] == '/') {
            if (out.cell != null) return b.fail(error.Unexpected, t);
            if (text.len > 1) {
                out.cell = narrow(t, text[1..]);
            } else {
                if (k + 1 >= card.len) return b.fail(error.Unexpected, t);
                k += 1;
                out.cell = card[k];
            }
        } else try toks.append(b.arena, t);
    }
    out.toks = toks.items;
    out.params = params.items;
    return out;
}

fn narrow(t: Tok, text: []const u8) Tok {
    return .{ .text = text, .line = t.line, .file = t.file };
}

/// Whether a positional token is a value (a number or a quoted or braced
/// expression) rather than a model name.
fn isValue(t: Tok) bool {
    return expr.number(t.text, .spice) != null or t.text[0] == '\'' or t.text[0] == '{';
}

/// The two nets of an `R` card CDL's `*.RESI` makes a short, or null.
fn shorted(b: *Build, card: []const Tok, env: *const Env) Error!?[2]Tok {
    const limit = b.short_below orelse return null;
    if (std.ascii.toUpper(card[0].text[0]) != 'R') return null;
    const c = try clean(b, card);
    const positional = (try lexer.splitParams(b.arena, c.toks, b.diag)).head;
    if (positional.len < 3 or !isValue(positional[2])) return null;
    const value = try b.eval(positional[2], .spice, env);
    return if (value.value < limit) .{ positional[0], positional[1] } else null;
}

/// One SPICE or CDL card of the open row.
fn spiceCard(b: *Build, card: []const Tok, ports: []const Tok, env: *const Env) Error!void {
    const head = card[0];
    if (head.text[0] == '.') return; // `.param`, `.model`, `.global`: read by the scan
    if (std.mem.startsWith(u8, head.text, "*.")) {
        if (std.ascii.eqlIgnoreCase(head.text, "*.PININFO")) return pinInfo(b, card, ports);
        return; // the other directives: read by the scan or before the row opened
    }
    if (try shorted(b, card, env) != null) return;
    const c = try clean(b, card);
    const split = try lexer.splitParams(b.arena, c.toks, b.diag);
    const pairs = try std.mem.concat(b.arena, Pair, &.{ split.pairs, c.params });
    const positional = split.head;
    const kind: DeviceKind = switch (std.ascii.toUpper(head.text[0])) {
        'M' => .mos,
        'Q' => .bjt,
        'R' => .resistor,
        'C' => .capacitor,
        'D' => .diode,
        'L' => .inductor,
        'X' => return xCard(b, head, &c, positional, pairs, env),
        else => return b.fail(error.Unsupported, head),
    };
    if (c.pins != null) return b.fail(error.Unsupported, head);
    // `R1 a b 1k rpoly`: two nets, the value, the model; a two-pin card may
    // leave its model out (testing-plan F86), CDL may give it as `$[model]`.
    const valued = kind == .resistor or kind == .capacitor or kind == .inductor;
    // `R1 a b sub rppd w=...`: a model the deck calls as a subcircuit states
    // no value, so the third name is its body, as IHP's netlists write it.
    if (positional.len == 4 and c.model == null and !isValue(positional[2]) and try bodied(b, kind, positional[3])) return element(b, head, kind, positional[0..3], null, positional[3], pairs, env, &c);
    if (valued and positional.len == 4 and c.model == null) return element(b, head, kind, positional[0..2], positional[2], positional[3], pairs, env, &c);
    if (valued and positional.len == 3 and isValue(positional[2])) return element(b, head, kind, positional[0..2], positional[2], c.model, pairs, env, &c);
    if (positional.len == 2 and (valued or kind == .diode)) return element(b, head, kind, positional, null, c.model, pairs, env, &c);
    // `D1 a k dnw 4p 8u`: SPICE's area, then HSPICE's junction perimeter.
    if (kind == .diode and c.model == null and positional.len > 3 and isValue(positional[3])) {
        const sized = try positionalSizes(b, positional[3..], &.{ "area", "pj" });
        const named = try std.mem.concat(b.arena, Pair, &.{ sized, pairs });
        return element(b, head, kind, positional[0..2], null, positional[2], named, env, &c);
    }
    if (kind == .mos and b.positional_wl and c.model == null and positional.len > 5) {
        const sized = try positionalSizes(b, positional[5..], &.{ "l", "w", "ad", "as", "pd", "ps", "nrd", "nrs" });
        const named = try std.mem.concat(b.arena, Pair, &.{ sized, pairs });
        const t = try lexer.splitTerminals(kind, positional[0..5], head, b.diag);
        return element(b, head, kind, t[0], null, t[1][0], named, env, &c);
    }
    if (c.model) |m| {
        const with_model = try std.mem.concat(b.arena, Tok, &.{ positional, &.{m} });
        const t = try lexer.splitTerminals(kind, with_model, head, b.diag);
        return element(b, head, kind, t[0], null, m, pairs, env, &c);
    }
    const t = try lexer.splitTerminals(kind, positional, head, b.diag);
    return element(b, head, kind, t[0], null, t[1][0], pairs, env, &c);
}

/// A card's bare numbers after its model, named by `order`, HSPICE's
/// element order: a transistor's under the deck's `netlist_positional_wl`
/// (report id L17), a diode's always. A token that is no value, or more of
/// them than `order` names, is refused.
fn positionalSizes(b: *Build, values: []const Tok, order: []const []const u8) Error![]const Pair {
    assert(values.len > 0);
    if (values.len > order.len) return b.fail(error.Unexpected, values[order.len]);
    const out = try b.arena.alloc(Pair, values.len);
    for (values, order[0..values.len], out) |v, name, *pair| {
        if (!isValue(v)) return b.fail(error.Unexpected, v);
        pair.* = .{ .key = .{ .text = name, .line = v.line, .file = v.file }, .value = v };
    }
    assert(out.len <= order.len);
    return out;
}

/// Whether `model` is a resistor or a capacitor the deck calls as a
/// subcircuit, whose third pin is its body.
fn bodied(b: *Build, kind: DeviceKind, model: Tok) Error!bool {
    if (kind != .resistor and kind != .capacitor) return false;
    const m = b.findModel(b.deck.items, try b.key(model.text)) orelse return false;
    return m.called and m.kind == kind;
}

/// A device card: `$SUB=` is a bipolar transistor's substrate, or the body
/// of a resistor or capacitor the deck calls as a subcircuit; a model a
/// `.model` card gives another family is refused.
fn element(b: *Build, head: Tok, kind: DeviceKind, nets: []const Tok, value: ?Tok, model: ?Tok, pairs: []const Pair, env: *const Env, c: *const Clean) Error!void {
    var terminals = nets;
    if (c.sub) |s| {
        // No other two-terminal device and no transistor has a pin a
        // substrate net could be compared on.
        const body = nets.len == 2 and model != null and try bodied(b, kind, model.?);
        if (!body and (kind != .bjt or nets.len != 3)) return b.fail(error.Unsupported, s);
        terminals = try std.mem.concat(b.arena, Tok, &.{ nets, &.{s} });
    }
    if (model) |m| if (b.findModel(b.models.items, try b.key(m.text))) |named| if (named.kind != kind) {
        b.diag.set(m.line, "{s}: the model {s} is a {s}, the card a {s}", .{ head.text, m.text, @tagName(named.kind), @tagName(kind) });
        b.diag.file = m.file;
        return error.Unexpected;
    };
    return b.device(head, kind, terminals, value, model, pairs, .spice, env, null);
}

/// An `X` card: a deck model called as a device, a subcircuit placed, or
/// a `.model` called as a device, in that order.
fn xCard(b: *Build, head: Tok, c: *const Clean, all: []const Tok, pairs: []const Pair, env: *const Env) Error!void {
    // PSpice writes `PARAMS:` before an instance's parameters.
    const marked = all.len > 0 and std.ascii.eqlIgnoreCase(all[all.len - 1].text, "params:");
    const positional = if (marked) all[0 .. all.len - 1] else all;
    if (c.cell == null and positional.len == 0) return b.fail(error.Unexpected, head);
    const cell = c.cell orelse positional[positional.len - 1];
    const nets = if (c.cell != null) positional else positional[0 .. positional.len - 1];
    const key = try b.key(cell.text);
    // A PDK primitive called as a subcircuit is a device when the deck
    // names it, whether or not the netlist also defines it.
    const as_device = b.findModel(b.deck.items, key) orelse if (b.findDef(key) == null) b.findModel(b.models.items, key) else null;
    if (as_device) |m| {
        if (c.pins != null or c.sub != null) return b.fail(error.Unsupported, head);
        const t = try lexer.splitCallTerminals(m.kind, try std.mem.concat(b.arena, Tok, &.{ nets, &.{cell} }), head, b.diag);
        return b.device(head, m.kind, t[0], null, cell, pairs, .spice, env, b.scale);
    }
    const def = b.findDef(key) orelse try b.placeholder(cell, nets.len) orelse return b.fail(error.UndefinedSubckt, cell);
    if (c.sub != null or c.model != null) return b.fail(error.Unsupported, head);
    return place(b, head, def, nets, c.pins, pairs, env, .spice);
}

/// An instance of definition `def`: its row for these parameters, its
/// nets in the callee's port order, by position or (`pins`) by port name.
fn place(b: *Build, head: Tok, def: u32, nets: []const Tok, pins: ?[]const Pair, pairs: []const Pair, env: *const Env, d: Dialect) Error!void {
    const callee = try b.variant(def, try read.bind(b, def, pairs, env, d));
    const ports = try portsOfDef(b, def);
    const ids = try b.arena.alloc(RefNetId, ports.len);
    if (pins) |given| {
        if (nets.len > 0) return b.fail(error.Unexpected, nets[0]);
        const set = try b.arena.alloc(bool, ports.len);
        @memset(set, false);
        for (given) |p| {
            const at = for (ports, 0..) |port, k| {
                if (try b.key(port.text) == try b.key(p.key.text)) break k;
            } else return b.fail(error.Unexpected, p.key);
            if (set[at]) return b.fail(error.Unexpected, p.key);
            set[at] = true;
            ids[at] = try b.net(p.value);
        }
        for (set, ports) |ok, port| if (!ok) {
            b.diag.set(head.line, "{s}: port {s} not connected", .{ head.text, port.text });
            b.diag.file = head.file;
            return error.Unexpected;
        };
    } else {
        if (nets.len != ports.len) {
            b.diag.set(head.line, "{s}", .{head.text});
            b.diag.file = head.file;
            b.diag.got = @intCast(nets.len);
            b.diag.want = @intCast(ports.len);
            return error.TerminalCount;
        }
        for (nets, ids) |n, *id| id.* = try b.net(n);
    }
    try b.instance(head, callee, ids);
}

/// Definition `def`'s port tokens, read from its opening card; a
/// placeholder's are numbered from `1`.
fn portsOfDef(b: *Build, def: u32) Error![]const Tok {
    if (b.defs.items[def].placeholder) |count| {
        const ports = try b.arena.alloc(Tok, count);
        for (ports, 1..) |*t, k| t.* = .{ .text = try std.fmt.allocPrint(b.arena, "{d}", .{k}), .line = 0, .file = 0 };
        return ports;
    }
    const cards = b.cards.?;
    const k = b.defs.items[def].card;
    return portsOf(b, cards.card(k), cards.dialect.items[k]);
}

/// `*.PININFO name:dir…`: every name a port of the row, every direction
/// `I`, `O` or `B`. Read for its errors; nothing compares directions.
fn pinInfo(b: *Build, card: []const Tok, ports: []const Tok) Error!void {
    for (card[1..]) |t| {
        const colon = std.mem.lastIndexOfScalar(u8, t.text, ':') orelse return b.fail(error.Unexpected, t);
        const dir = t.text[colon + 1 ..];
        if (dir.len != 1 or std.mem.indexOfScalar(u8, "IOBiob", dir[0]) == null) return b.fail(error.Unexpected, t);
        const name = try b.key(t.text[0..colon]);
        for (ports) |p| {
            if (try b.key(p.text) == name) break;
        } else return b.fail(error.Unexpected, t);
    }
}

/// One Spectre statement of the open row.
fn spectreCard(b: *Build, card: []const Tok, env: *const Env) Error!void {
    const head = card[0];
    const h = head.text;
    if (std.mem.eql(u8, h, "parameters") or std.mem.eql(u8, h, "model") or std.mem.eql(u8, h, "global")) return;
    // An instance statement, `name (nets…) master [params]`.
    const split = try lexer.splitParams(b.arena, card, b.diag);
    const positional = split.head;
    if (positional.len == 0) return b.fail(error.Unsupported, head);
    const master = positional[positional.len - 1];
    const key = try b.key(master.text);
    // A PDK primitive instanced as a subcircuit is a device when the deck
    // names it, as an `X` card's is (catalog LVS-067).
    if (b.findModel(b.deck.items, key)) |m| {
        const t = try lexer.splitCallTerminals(m.kind, positional, head, b.diag);
        return b.device(head, m.kind, t[0], null, master, split.pairs, .spectre, env, b.scale);
    }
    if (b.findDef(key)) |def| return place(b, head, def, positional[0 .. positional.len - 1], null, split.pairs, env, .spectre);
    // A `model` card's name is the model; a primitive master names none, so
    // the instance is the deck's one recogniser of its kind (F97).
    const named = b.findModel(b.models.items, key);
    const kind = if (named) |m| m.kind else lexer.spectrePrimitive(master.text) orelse {
        const def = try b.placeholder(master, positional.len - 1) orelse return b.fail(error.Unsupported, head);
        return place(b, head, def, positional[0 .. positional.len - 1], null, split.pairs, env, .spectre);
    };
    const t = try lexer.splitTerminals(kind, positional, head, b.diag);
    return b.device(head, kind, t[0], null, if (named != null) t[1][0] else null, split.pairs, .spectre, env, null);
}
