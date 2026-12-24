//! SPICE/CDL and Spectre files → `Netlist` rows. The files are expanded
//! into one card stream (`source.zig`); a scan collects every subcircuit
//! definition with its parameters, the global parameters, nets and models,
//! and the reading switches (`.option scale`, CDL `*.MEGA`, `*.RESI`);
//! then every definition gets a row with its default parameters, in file
//! order, and the rows are written in turn (`card.zig`), an instance that
//! overrides a parameter appending a row of its own for each distinct set
//! of values (a variant, named as its definition). An `X` card or Spectre instance
//! calling a deck device model is that device (catalog LVS-067); a two-pin card or
//! Spectre primitive naming no model is the deck's one recogniser of its
//! kind (testing-plan F86, F97). Ported from crates/ingest/src/netlist.rs
//! (`Build`, `read_dialect`, `spice::read`, `spectre::read`); parameters
//! follow ngspice's manual §2.8-2.10 (.param, subcircuit parameters) and
//! HSPICE's `.option scale`.
//!
//! Contents:
//! - `pub fn readSpice(gpa: Allocator, source: []const u8, strings: *StrTable, devices: *const DeviceRecognition, diag: *Diagnostic) Error!Netlist`
//! - `pub fn readSpectre(gpa: Allocator, source: []const u8, strings: *StrTable, devices: *const DeviceRecognition, diag: *Diagnostic) Error!Netlist`
//! - `pub fn readFiles(gpa: Allocator, scratch: Allocator, files: []const File, dialect: Dialect, strings: *StrTable, devices: *const DeviceRecognition, options: Options, diag: *Diagnostic) Error!Netlist`
//! - `pub fn bind(b: *Build, callee: u32, overrides: []const Pair, caller: *const Env, d: Dialect) Error![]const Value`
//! - `pub fn evalAll(b: *Build, decls: []const Decl, scope: *Scope, protect_from: usize) Error!void`
//! - `pub const Scope`, `Scope.env(s: *const Scope) Env`, `Scope.push(s: *Scope, arena: Allocator, name: StrId, v: Value) Allocator.Error!void`,
//!   `Scope.appendGlobals(s: *Scope, b: *const Build) Allocator.Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const StrId = geom.StrId;
const StrTable = geom.StrTable;
const tables = @import("../deck/tables.zig");
const DeviceKind = tables.DeviceKind;
const DeviceRecognition = tables.DeviceRecognition;
const netlist = @import("root.zig");
const Netlist = netlist.Netlist;
const Error = netlist.Error;
const Diagnostic = netlist.Diagnostic;
const Options = netlist.Options;
const lexer = @import("lex.zig");
const Dialect = lexer.Dialect;
const Tok = lexer.Tok;
const Pair = lexer.Pair;
const Cards = lexer.Cards;
const source = @import("source.zig");
const File = source.File;
const expr = @import("expr.zig");
const Value = expr.Value;
const Env = expr.Env;
const build = @import("build.zig");
const Build = build.Build;
const Decl = build.Decl;
const card_ = @import("card.zig");

/// Names and values in scope, innermost last.
pub const Scope = struct {
    names: std.ArrayList(StrId) = .empty,
    values: std.ArrayList(Value) = .empty,

    /// The scope as an `Env`, valid until the next push.
    pub fn env(s: *const Scope) Env {
        return .{ .names = s.names.items, .values = s.values.items };
    }

    pub fn push(s: *Scope, arena: Allocator, name: StrId, v: Value) Allocator.Error!void {
        try s.names.append(arena, name);
        try s.values.append(arena, v);
    }

    /// The global parameters, outermost.
    pub fn appendGlobals(s: *Scope, b: *const Build) Allocator.Error!void {
        try s.names.appendSlice(b.arena, b.global_names.items);
        try s.values.appendSlice(b.arena, b.global_values.items);
    }
};

const Word = enum { subckt, ends, param, global, model, option, cdl, other };

/// Reads a SPICE or CDL netlist, interning its names into `strings`.
/// `devices`: the deck's recognisers, whose models an `X` card may call as
/// a device; on such a card a bare `W`/`L` is in the deck's
/// `netlist_scale`, unless the netlist states an `.option scale` itself. The
/// first error found, with its line; nothing partial.
pub fn readSpice(gpa: Allocator, text: []const u8, strings: *StrTable, devices: *const DeviceRecognition, diag: *Diagnostic) Error!Netlist {
    return readFiles(gpa, gpa, &.{.{ .path = "", .text = text }}, .spice, strings, devices, .{}, diag);
}

/// Reads a Spectre netlist: `subckt`/`ends`, `model` cards, `parameters`,
/// instances of a subcircuit, a model or a built-in primitive master.
pub fn readSpectre(gpa: Allocator, text: []const u8, strings: *StrTable, devices: *const DeviceRecognition, diag: *Diagnostic) Error!Netlist {
    return readFiles(gpa, gpa, &.{.{ .path = "", .text = text }}, .spectre, strings, devices, .{}, diag);
}

/// Reads `files[0]` in `dialect`, the other files the ones its includes
/// name (`source.expand`). On error `diag` names the file the line is in.
/// The netlist and the names interned into `strings` are in `gpa`; the
/// expanded cards and the definitions are in an arena on `scratch`, freed
/// before return.
pub fn readFiles(gpa: Allocator, scratch: Allocator, files: []const File, dialect: Dialect, strings: *StrTable, devices: *const DeviceRecognition, options: Options, diag: *Diagnostic) Error!Netlist {
    assert(files.len > 0);
    var arena_state: std.heap.ArenaAllocator = .init(scratch);
    defer arena_state.deinit();
    var b: Build = .{ .gpa = gpa, .arena = arena_state.allocator(), .strings = strings, .diag = diag, .options = options };
    errdefer b.deinit();
    diag.file = 0;
    read(&b, files, dialect, devices) catch |err| {
        if (diag.file < files.len) diag.setPath(files[diag.file].path);
        return err;
    };
    assert(b.out.subckt_port_start.items.len == b.out.subckt_name.items.len + 1);
    return b.out;
}

/// The values of `callee`'s parameters at an instance: each override,
/// evaluated in the caller's `env`, else the default, evaluated in the
/// callee's scope (the globals, then the parameters before it). An
/// override no parameter of the callee declares is refused.
pub fn bind(b: *Build, callee: u32, overrides: []const Pair, caller: *const Env, d: Dialect) Error![]const Value {
    const def = b.defs.items[callee];
    const decls = b.decls.items[def.params[0]..def.params[1]];
    var scope: Scope = .{};
    try scope.appendGlobals(b);
    const first = scope.names.items.len;
    for (overrides) |o| {
        const k = try b.paramKey(o.key.text, d);
        for (decls) |decl| {
            if (decl.key == k) break;
        } else {
            b.diag.set(o.key.line, "{s} has no parameter {s}", .{ b.strings.resolve(def.name), o.key.text });
            b.diag.file = o.key.file;
            return error.Unexpected;
        }
    }
    for (decls) |decl| {
        const given = for (overrides) |o| {
            if (try b.paramKey(o.key.text, d) == decl.key) break o;
        } else null;
        const env = scope.env();
        const v = if (given) |o| try b.eval(o.value, d, caller) else try b.eval(decl.value, decl.dialect, &env);
        try scope.push(b.arena, decl.key, v);
    }
    assert(scope.names.items.len - first == decls.len);
    return scope.values.items[first..];
}

/// Evaluates `decls` into `scope`, each in the scope the others make,
/// whatever their order: a pass evaluates every declaration whose names
/// are all defined, and passes repeat while one does. A name declared
/// twice, or declared in the scope's rows from `protect_from` on (a
/// subcircuit's own parameters), is `Redefined`; what no pass can
/// evaluate (an undefined name, a cycle) is refused at the first such
/// declaration.
pub fn evalAll(b: *Build, decls: []const Decl, scope: *Scope, protect_from: usize) Error!void {
    assert(protect_from <= scope.names.items.len);
    for (decls, 0..) |decl, k| {
        for (scope.names.items[protect_from..]) |n| if (n == decl.key) return b.fail(error.Redefined, decl.value);
        for (decls[0..k]) |other| if (other.key == decl.key) return b.fail(error.Redefined, decl.value);
    }
    const done = try b.arena.alloc(bool, decls.len);
    @memset(done, false);
    var left = decls.len;
    // Each pass evaluates at least one declaration, so at most `decls.len` run.
    for (0..decls.len + 1) |_| {
        if (left == 0) return;
        const before = left;
        for (decls, done) |decl, *ok| {
            if (ok.*) continue;
            const env = scope.env();
            const suffixes: expr.Suffixes = if (decl.dialect == .spectre) .spectre else b.suffixes;
            const v = expr.eval(decl.value.text, suffixes, decl.dialect == .spice, &env, b.strings) catch |err| switch (err) {
                error.UndefinedParam => continue,
                error.BadExpression => return b.fail(err, decl.value),
            };
            try scope.push(b.arena, decl.key, v);
            ok.* = true;
            left -= 1;
        }
        if (left == before) break;
    }
    for (decls, done) |decl, ok| if (!ok) {
        const env = scope.env();
        _ = try b.eval(decl.value, decl.dialect, &env);
    };
    unreachable; // the first undefined declaration failed in the loop above
}

// ---- private ----

/// The whole read: scan, globals, a default row per definition, then the
/// rows in turn.
fn read(b: *Build, files: []const File, dialect: Dialect, devices: *const DeviceRecognition) Error!void {
    for (devices.model, devices.kind) |m, k| try b.deck.append(b.arena, .{ .key = try b.key(b.strings.resolve(m)), .name = m, .kind = k, .called = devices.calls(m) });
    std.mem.sort(build.Named, b.deck.items, {}, build.lessNamed);
    dedup(&b.deck);
    if (b.options.case == .insensitive) for (b.options.layout_names) |name| {
        try b.spelling.put(b.arena, try b.key(b.strings.resolve(name)), name);
    };
    b.positional_wl = devices.netlist_positional_wl;
    var cards = try source.expand(b.arena, files, dialect, source.max_expanded_tokens, null, b.diag);
    b.cards = &cards;
    var globals: std.ArrayList(Decl) = .empty;
    var global_nets: std.ArrayList(StrId) = .empty;
    try scan(b, &cards, &globals, &global_nets);
    // The netlist's own `.option scale` is the unit; the deck's
    // `netlist_scale` stands in for one the netlist does not carry.
    if (b.option_scale == null) if (devices.netlist_scale_nm) |nm| {
        assert(nm > 0.0);
        if (devices.netlist_scale_all) b.option_scale = nm / 1e9 else b.scale = nm / 1e9;
    };
    var scope: Scope = .{};
    try evalAll(b, globals.items, &scope, 0);
    try b.global_names.appendSlice(b.arena, scope.names.items);
    try b.global_values.appendSlice(b.arena, scope.values.items);
    // Every definition's default row first, in file order: a netlist
    // without parameters has the rows it always had.
    const empty: Env = .{ .names = &.{}, .values = &.{} };
    for (0..b.defs.items.len) |def| _ = try b.variant(@intCast(def), try bind(b, @intCast(def), &.{}, &empty, .spice));
    var row: u32 = 0;
    while (row < b.variants.items.len) : (row += 1) try card_.emitVariant(b, &cards, row);
    // The terminating entry of every CSR offset column.
    const o = &b.out;
    try o.subckt_port_start.append(b.gpa, @intCast(o.port_net.items.len));
    try o.subckt_device_start.append(b.gpa, @intCast(o.device_model.items.len));
    try o.device_terminal_start.append(b.gpa, @intCast(o.terminal_net.items.len));
    try o.device_param_start.append(b.gpa, @intCast(o.param.items.len));
    std.mem.sortUnstable(StrId, global_nets.items, {}, lessId);
    for (global_nets.items, 0..) |n, k| if (k == 0 or global_nets.items[k - 1] != n) try o.global_net.append(b.gpa, n);
}

/// Collects definitions, global parameters, global nets, models and the
/// reading switches; refuses a card outside every subcircuit that is not
/// one of those.
fn scan(b: *Build, cards: *const Cards, globals: *std.ArrayList(Decl), global_nets: *std.ArrayList(StrId)) Error!void {
    var open: ?u32 = null;
    for (0..cards.count()) |k| {
        const card = cards.card(k);
        const d = cards.dialect.items[k];
        const head = card[0];
        const word: Word = wordOf(head.text, d);
        switch (word) {
            .subckt => {
                if (open != null or card.len < 2) return b.fail(error.Unexpected, head);
                open = try define(b, cards, @intCast(k), d);
            },
            .ends => if (open) |def| {
                b.defs.items[def].body[1] = @intCast(k);
                b.defs.items[def].params[1] = @intCast(b.decls.items.len);
                open = null;
            },
            .param => {
                const split = try lexer.splitParams(b.arena, card, b.diag);
                if (split.head.len > 0) return b.fail(error.Unexpected, split.head[0]);
                // A subcircuit's `.param` is local, evaluated with its row;
                // Spectre's `parameters` in a subcircuit are its parameters.
                if (open != null and d == .spice) continue;
                const into = if (open != null) &b.decls else globals;
                for (split.pairs) |p| try into.append(b.arena, .{ .key = try b.paramKey(p.key.text, d), .value = p.value, .dialect = d });
            },
            .global => for (card[1..]) |t| {
                const got = try b.spelling.getOrPut(b.arena, try b.key(t.text));
                if (!got.found_existing) got.value_ptr.* = try b.strings.intern(b.gpa, t.text);
                try global_nets.append(b.arena, got.value_ptr.*);
            },
            .model => try model(b, card, d),
            .option => {
                const split = try lexer.splitParams(b.arena, card, b.diag);
                if (split.head.len > 0) return b.fail(error.Unsupported, split.head[0]);
                for (split.pairs) |p| {
                    if (!std.ascii.eqlIgnoreCase(p.key.text, "scale")) return b.fail(error.Unsupported, p.key);
                    b.option_scale = (expr.number(p.value.text, b.suffixes) orelse return b.fail(error.BadExpression, p.value)).value;
                }
            },
            .cdl => try cdlDirective(b, card, open != null),
            .other => {
                if (d == .spice and head.text[0] == '.') return b.fail(error.Unsupported, head);
                // A card outside every subcircuit has no row to land in.
                if (open == null) return b.fail(error.Unsupported, head);
            },
        }
    }
    if (open) |def| return b.fail(error.Unexpected, cards.card(b.defs.items[def].card)[0]);
}

/// What a card's head word is, in its dialect: SPICE's dot words are
/// case-blind, Spectre's keywords case-sensitive.
fn wordOf(text: []const u8, d: Dialect) Word {
    const spice = [_]struct { []const u8, Word }{
        .{ ".subckt", .subckt }, .{ ".ends", .ends },   .{ ".end", .ends },      .{ ".param", .param },
        .{ ".global", .global }, .{ ".model", .model }, .{ ".option", .option }, .{ ".options", .option },
        .{ ".opt", .option },
    };
    const spectre = [_]struct { []const u8, Word }{
        .{ "subckt", .subckt }, .{ "ends", .ends }, .{ "endsubckt", .ends }, .{ "parameters", .param }, .{ "global", .global }, .{ "model", .model },
    };
    switch (d) {
        .spice => {
            if (std.mem.startsWith(u8, text, "*.")) return .cdl;
            for (spice) |row| if (std.ascii.eqlIgnoreCase(text, row[0])) return row[1];
        },
        .spectre => for (spectre) |row| if (std.mem.eql(u8, text, row[0])) return row[1],
    }
    return .other;
}

/// Records the definition card `k` opens; returns its row.
fn define(b: *Build, cards: *const Cards, k: u32, d: Dialect) Error!u32 {
    const card = cards.card(k);
    const name = card[1];
    const key = try b.key(name.text);
    if (b.findDef(key) != null) return b.fail(error.Redefined, name);
    const row: u32 = @intCast(b.defs.items.len);
    const first_decl: u32 = @intCast(b.decls.items.len);
    if (d == .spice) {
        // `.subckt name ports… [params:] k=v…`
        const split = try lexer.splitParams(b.arena, card[1..], b.diag);
        for (split.pairs) |p| {
            const pk = try b.paramKey(p.key.text, d);
            for (b.decls.items[first_decl..]) |seen| if (seen.key == pk) return b.fail(error.Redefined, p.key);
            try b.decls.append(b.arena, .{ .key = pk, .value = p.value, .dialect = d });
        }
    } else for (card[2..]) |t| if (std.mem.indexOfScalar(u8, t.text, '=') != null) return b.fail(error.Unexpected, t);
    try b.defs.append(b.arena, .{ .name = try b.strings.intern(b.gpa, name.text), .card = k, .body = .{ k + 1, k + 1 }, .params = .{ first_decl, first_decl } });
    var at: usize = 0;
    while (at < b.def_keys.items.len and b.def_keys.items[at][0] < @backingInt(key)) at += 1;
    try b.def_keys.insert(b.arena, at, .{ @backingInt(key), row });
    return row;
}

/// `.model name type…` or Spectre `model name master…`: the model's
/// device family, for an `X` card or instance that names it.
fn model(b: *Build, card: []const Tok, d: Dialect) Error!void {
    if (card.len < 3) return b.fail(error.Unexpected, card[0]);
    const name = card[1];
    const type_text = card[2].text[0 .. std.mem.indexOfScalar(u8, card[2].text, '(') orelse card[2].text.len];
    const kind: DeviceKind = switch (d) {
        .spectre => lexer.spectrePrimitive(type_text),
        .spice => spiceModelKind(type_text),
    } orelse return b.fail(error.Unsupported, card[2]);
    const key = try b.key(name.text);
    var at: usize = 0;
    while (at < b.models.items.len and @backingInt(b.models.items[at].key) < @backingInt(key)) at += 1;
    if (at < b.models.items.len and b.models.items[at].key == key) return b.fail(error.Redefined, name);
    try b.models.insert(b.arena, at, .{ .key = key, .name = try b.strings.intern(b.gpa, name.text), .kind = kind });
}

/// The device family of a SPICE `.model` type (ngspice manual §2.3).
fn spiceModelKind(text: []const u8) ?DeviceKind {
    const table = [_]struct { []const u8, DeviceKind }{
        .{ "nmos", .mos },     .{ "pmos", .mos },    .{ "npn", .bjt },       .{ "pnp", .bjt }, .{ "r", .resistor },
        .{ "res", .resistor }, .{ "c", .capacitor }, .{ "cap", .capacitor }, .{ "d", .diode }, .{ "l", .inductor },
        .{ "ind", .inductor },
    };
    for (table) |row| if (std.ascii.eqlIgnoreCase(text, row[0])) return row[1];
    return null;
}

/// A CDL `*.` directive: the switches it sets; the ones that join nets
/// or state pins are read with their subcircuit's row and must sit in one.
fn cdlDirective(b: *Build, card: []const Tok, in_subckt: bool) Error!void {
    const head = card[0];
    const word = head.text[2..];
    if (eqlAny(word, &.{ "PININFO", "CONNECT", "EQUIV" })) {
        if (!in_subckt) return b.fail(error.Unsupported, head);
    } else if (std.ascii.eqlIgnoreCase(word, "MEGA")) {
        if (card.len != 1) return b.fail(error.Unexpected, card[1]);
        b.suffixes = .spice_mega;
    } else if (std.ascii.eqlIgnoreCase(word, "SCALE")) {
        // Sizes in metres is how SPICE reads them already; no other unit.
        if (card.len != 2 or !std.ascii.eqlIgnoreCase(card[1].text, "METER")) return b.fail(error.Unsupported, if (card.len > 1) card[1] else head);
    } else if (std.ascii.eqlIgnoreCase(word, "RESI")) {
        // `*.RESI = 2000 R`: a resistor below 2000 ohms is a short.
        var rest = card[1..];
        if (rest.len > 0 and std.mem.eql(u8, rest[0].text, "=")) rest = rest[1..];
        if (rest.len > 0 and rest[0].text[0] == '=') {
            b.short_below = (expr.number(rest[0].text[1..], b.suffixes) orelse return b.fail(error.BadExpression, rest[0])).value;
            rest = rest[1..];
        } else if (rest.len > 0) {
            b.short_below = (expr.number(rest[0].text, b.suffixes) orelse return b.fail(error.BadExpression, rest[0])).value;
            rest = rest[1..];
        }
        if (rest.len > 0 and std.ascii.eqlIgnoreCase(rest[0].text, "R")) rest = rest[1..];
        if (rest.len > 0) return b.fail(error.Unexpected, rest[0]);
    } else {
        // `*.BIPOLAR`, `*.CAPA`, `*.DIODE`, `*.RESVAL`, `*.CAPVAL`,
        // `*.DIOPERI`, `*.DIOAREA`, `*.EQUATION`: each says a card is
        // read as this reader reads it already.
        if (card.len != 1) return b.fail(error.Unexpected, card[1]);
    }
}

fn eqlAny(word: []const u8, words: []const []const u8) bool {
    for (words) |w| if (std.ascii.eqlIgnoreCase(word, w)) return true;
    return false;
}

fn dedup(list: *std.ArrayList(build.Named)) void {
    var kept: usize = 0;
    for (list.items) |item| {
        if (kept > 0 and list.items[kept - 1].key == item.key) continue;
        list.items[kept] = item;
        kept += 1;
    }
    list.shrinkRetainingCapacity(kept);
}

fn lessId(_: void, a: StrId, b: StrId) bool {
    return @backingInt(a) < @backingInt(b);
}
