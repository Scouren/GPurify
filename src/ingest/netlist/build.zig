//! The netlist tables under construction, the side tables a read needs
//! (definitions, their parameters, models, the variants of parameterised
//! subcircuits), and the row writers every card reader calls: a variant
//! of a subcircuit requested and opened, a net by name in it, a parameter
//! in SI units, a device, an instance. Ported from
//! crates/ingest/src/netlist.rs (`Build` and its methods).
//!
//! Contents:
//! - `pub const Named`, `pub const Def`, `pub const Decl`, `pub const Variant`, `pub const max_variants`
//! - `pub const Build`, `Build.deinit(b: *Build) void`,
//!   `Build.fail(b: *Build, err: Error, t: Tok) Error`,
//!   `Build.key(b: *Build, text: []const u8) Error!StrId`,
//!   `Build.paramKey(b: *Build, text: []const u8, d: Dialect) Error!StrId`,
//!   `Build.findDef(b: *const Build, k: StrId) ?u32`, `Build.placeholder(b: *Build, cell: Tok, ports: usize) Error!?u32`,
//!   `Build.findModel(b: *const Build, rows: []const Named, k: StrId) ?Named`,
//!   `Build.eval(b: *Build, t: Tok, d: Dialect, env: *const Env) Error!Value`,
//!   `Build.variant(b: *Build, def: u32, values: []const Value) Error!SubcktId`,
//!   `Build.openVariant(b: *Build, row: u32, ports: []const Tok, aliases: []const [2]Tok) Error!void`,
//!   `Build.net(b: *Build, name: Tok) Error!RefNetId`,
//!   `Build.device(b: *Build, head: Tok, kind: DeviceKind, nets: []const Tok, value: ?Tok, model: ?Tok, params: []const Pair, d: Dialect, env: *const Env, scale: ?f64) Error!void`,
//!   `Build.instance(b: *Build, head: Tok, callee: SubcktId, nets: []const RefNetId) Error!void`
//! - `pub fn lessNamed(_: void, a: Named, b: Named) bool`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const StrId = geom.StrId;
const StrTable = geom.StrTable;
const tables = @import("../deck/tables.zig");
const DeviceKind = tables.DeviceKind;
const netlist = @import("root.zig");
const Netlist = netlist.Netlist;
const Error = netlist.Error;
const Diagnostic = netlist.Diagnostic;
const SubcktId = netlist.SubcktId;
const RefNetId = netlist.RefNetId;
const lexer = @import("lex.zig");
const Dialect = lexer.Dialect;
const Tok = lexer.Tok;
const Pair = lexer.Pair;
const expr = @import("expr.zig");
const globMatches = @import("../glob.zig").globMatches;
const Value = expr.Value;
const Env = expr.Env;

/// A model's lookup key, the name it is stored under and its device
/// family, sorted by key for binary search.
pub const Named = struct {
    key: StrId,
    name: StrId,
    kind: DeviceKind,
    /// The deck calls it as a subcircuit (`subckt`), so its cards state no
    /// value.
    called: bool = false,
};

/// One subcircuit definition: its name as written, its opening card, the
/// cards of its body `[first, end)`, and its parameters, rows `[first,
/// end)` of `Build.decls`. A placeholder (`Build.placeholder`) has no card
/// and no body, and `placeholder` ports numbered from `1`.
pub const Def = struct { name: StrId, card: u32, body: [2]u32, params: [2]u32, placeholder: ?u32 = null };

/// A parameter declared with its default: SPICE `.subckt` `name=value`,
/// Spectre `parameters` in a subcircuit, or a global `.param`.
pub const Decl = struct { key: StrId, value: Tok, dialect: Dialect };

/// One subcircuit row: the definition it expands and its parameters'
/// values, rows `[first, end)` of `Build.values`.
pub const Variant = struct { def: u32, values: [2]u32 };

/// The most subcircuit rows a read may make: a variant per distinct
/// parameter set, so a recursion that changes its parameters at each
/// level stops here rather than at memory's end.
pub const max_variants: u32 = 1 << 20;

/// The tables under construction plus the side tables a read needs.
pub const Build = struct {
    gpa: Allocator,
    /// Lives as long as the read: keys, the variant map, card slices.
    arena: Allocator,
    strings: *StrTable,
    diag: *Diagnostic,
    options: netlist.Options,
    out: Netlist = .{},
    /// The card stream being read, set once it is lexed.
    cards: ?*const lexer.Cards = null,
    /// SPICE's suffix table: `*.MEGA` makes `m` mega.
    suffixes: expr.Suffixes = .spice,
    /// `.option scale`, else the deck's `netlist_scale … all`: metres per
    /// unit of every length parameter.
    option_scale: ?f64 = null,
    /// The deck's `netlist_scale` without `all`, metres, for an `X` card's
    /// bare sizes; null when `option_scale` is set.
    scale: ?f64 = null,
    /// CDL `*.RESI`: a resistor below this many ohms is a short.
    short_below: ?f64 = null,
    /// The deck's `netlist_positional_wl`: an `M` card's bare numbers after
    /// its model are its sizes in HSPICE's order.
    positional_wl: bool = false,
    defs: std.ArrayList(Def) = .empty,
    /// Each definition by key, sorted by key.
    def_keys: std.ArrayList([2]u32) = .empty,
    decls: std.ArrayList(Decl) = .empty,
    /// Global parameters, evaluated: the outermost scope.
    global_names: std.ArrayList(StrId) = .empty,
    global_values: std.ArrayList(Value) = .empty,
    /// Models a card may name: Spectre `model` cards and SPICE `.model`.
    models: std.ArrayList(Named) = .empty,
    /// The deck's device models, one row per key.
    deck: std.ArrayList(Named) = .empty,
    variants: std.ArrayList(Variant) = .empty,
    values: std.ArrayList(Value) = .empty,
    /// A variant by its definition and values, as bytes.
    variant_of: std.StringHashMapUnmanaged(u32) = .empty,
    /// The open variant's nets by key: reset per variant.
    net_of: std.AutoHashMapUnmanaged(StrId, RefNetId) = .empty,
    /// CDL `*.CONNECT` and `*.EQUIV` in the open variant: a name's key and
    /// the key of the name it joins.
    alias: std.AutoHashMapUnmanaged(StrId, StrId) = .empty,
    /// Each `.global` net's key and the spelling it is declared with: a
    /// net of that key is stored under that spelling, so a global written
    /// in another case is the same global when names are case-blind.
    global_spelling: std.AutoHashMapUnmanaged(StrId, StrId) = .empty,
    open: ?SubcktId = null,

    pub fn deinit(b: *Build) void {
        b.out.deinit(b.gpa);
    }

    /// `err` at `t`'s line and file, naming its text.
    pub fn fail(b: *Build, err: Error, t: Tok) Error {
        b.diag.set(t.line, "{s}", .{t.text});
        b.diag.file = t.file;
        return err;
    }

    /// The key a net, cell or instance name is compared under: itself, or
    /// folded to lower case when names are case-blind.
    pub fn key(b: *Build, text: []const u8) Error!StrId {
        if (b.options.case == .sensitive) return b.strings.intern(b.gpa, text);
        const lower = try std.ascii.allocLowerString(b.arena, text);
        return b.strings.intern(b.gpa, lower);
    }

    /// A parameter's key: SPICE names lower case, Spectre's as written.
    pub fn paramKey(b: *Build, text: []const u8, d: Dialect) Error!StrId {
        if (d == .spectre) return b.strings.intern(b.gpa, text);
        return b.strings.intern(b.gpa, try std.ascii.allocLowerString(b.arena, text));
    }

    /// The definition with key `k`, or null.
    pub fn findDef(b: *const Build, k: StrId) ?u32 {
        const at = lowerBound([2]u32, b.def_keys.items, @backingInt(k), keyOfDef);
        if (at < b.def_keys.items.len and b.def_keys.items[at][0] == @backingInt(k)) return b.def_keys.items[at][1];
        return null;
    }

    /// A placeholder definition for `cell`, called with `ports` nets and
    /// defined nowhere, when its name matches one of `options.placeholders`
    /// (its row, made on the first call); null when none does.
    pub fn placeholder(b: *Build, cell: Tok, ports: usize) Error!?u32 {
        const k = try b.key(cell.text);
        assert(b.findDef(k) == null);
        for (b.options.placeholders) |pattern| {
            if (globMatches(pattern, cell.text)) break;
        } else return null;
        const row: u32 = @intCast(b.defs.items.len);
        try b.defs.append(b.arena, .{ .name = try b.strings.intern(b.gpa, cell.text), .card = 0, .body = .{ 0, 0 }, .params = .{ 0, 0 }, .placeholder = @intCast(ports) });
        const at = lowerBound([2]u32, b.def_keys.items, @backingInt(k), keyOfDef);
        try b.def_keys.insert(b.arena, at, .{ @backingInt(k), row });
        assert(b.findDef(k).? == row);
        return row;
    }

    /// The model of `rows` with key `k`, or null.
    pub fn findModel(_: *const Build, rows: []const Named, k: StrId) ?Named {
        const at = lowerBound(Named, rows, @backingInt(k), keyOfNamed);
        if (at < rows.len and rows[at].key == k) return rows[at];
        return null;
    }

    /// The value of the expression `t`, in `d`'s suffixes, in `env`.
    pub fn eval(b: *Build, t: Tok, d: Dialect, env: *const Env) Error!Value {
        const suffixes: expr.Suffixes = if (d == .spectre) .spectre else b.suffixes;
        return expr.eval(t.text, suffixes, d == .spice, env, b.strings) catch |err| b.fail(err, t);
    }

    /// The row of definition `def` with `values`, appended on first request
    /// (its name now, its body when `openVariant` reaches it).
    pub fn variant(b: *Build, def: u32, values: []const Value) Error!SubcktId {
        const d = b.defs.items[def];
        assert(values.len == d.params[1] - d.params[0]);
        var bytes: std.ArrayList(u8) = .empty;
        try bytes.appendSlice(b.arena, std.mem.asBytes(&def));
        for (values) |v| {
            try bytes.appendSlice(b.arena, std.mem.asBytes(&v.value));
            try bytes.append(b.arena, @intFromBool(v.bare));
        }
        const got = try b.variant_of.getOrPut(b.arena, bytes.items);
        if (got.found_existing) return @fromBackingInt(got.value_ptr.*);
        const row: u32 = @intCast(b.variants.items.len);
        if (row >= max_variants) {
            b.diag.set(0, "{s}", .{b.strings.resolve(d.name)});
            b.diag.count = row;
            return error.TooLarge;
        }
        got.value_ptr.* = row;
        const first: u32 = @intCast(b.values.items.len);
        try b.values.appendSlice(b.arena, values);
        try b.variants.append(b.arena, .{ .def = def, .values = .{ first, @intCast(b.values.items.len) } });
        try b.out.subckt_name.append(b.gpa, d.name);
        assert(b.out.subckt_name.items.len == b.variants.items.len);
        return @fromBackingInt(row);
    }

    /// Starts writing row `row`: its ports' nets, with `aliases` joining
    /// names first.
    pub fn openVariant(b: *Build, row: u32, ports: []const Tok, aliases: []const [2]Tok) Error!void {
        assert(row == b.out.subckt_port_start.items.len);
        b.net_of.clearRetainingCapacity();
        b.alias.clearRetainingCapacity();
        for (aliases) |pair| {
            const x = try b.root(try b.key(pair[0].text));
            const y = try b.root(try b.key(pair[1].text));
            if (x != y) try b.alias.put(b.arena, if (@backingInt(x) < @backingInt(y)) y else x, if (@backingInt(x) < @backingInt(y)) x else y);
        }
        try b.out.subckt_port_start.append(b.gpa, @intCast(b.out.port_net.items.len));
        try b.out.subckt_device_start.append(b.gpa, @intCast(b.out.device_model.items.len));
        b.open = @fromBackingInt(row);
        for (ports) |port| try b.out.port_net.append(b.gpa, try b.net(port));
    }

    /// The net `name` denotes in the open variant, created on first
    /// mention under the name it is first written with (a global's under
    /// its declared spelling).
    pub fn net(b: *Build, name: Tok) Error!RefNetId {
        const subckt = b.open.?;
        const plain = try b.key(name.text);
        const k = try b.root(plain);
        const got = try b.net_of.getOrPut(b.arena, k);
        if (got.found_existing) return got.value_ptr.*;
        const row: RefNetId = @fromBackingInt(@as(u32, @intCast(b.out.net_name.items.len)));
        const spelled = b.global_spelling.get(plain) orelse try b.strings.intern(b.gpa, name.text);
        try b.out.net_name.append(b.gpa, spelled);
        try b.out.net_subckt.append(b.gpa, subckt);
        got.value_ptr.* = row;
        return row;
    }

    /// A device card in the open variant: `value`, an `R`/`C`/`L` card's
    /// positional value, is its first parameter; a null `model` binds it
    /// to the deck's one recogniser of its kind; `scale` is metres per unit
    /// of a bare length, as on a PDK model's `X` card.
    pub fn device(b: *Build, head: Tok, kind: DeviceKind, nets: []const Tok, value: ?Tok, model: ?Tok, params: []const Pair, d: Dialect, env: *const Env, scale: ?f64) Error!void {
        assert(b.open != null);
        // A bare number where a model name belongs is refused rather than
        // interned as a model name.
        if (model) |m| if (expr.number(m.text, .spice) != null) {
            b.diag.set(m.line, "{s} with no model after it", .{m.text});
            b.diag.file = m.file;
            return error.Unsupported;
        };
        const primary: ?netlist.Param = if (value) |tok| blk: {
            const v = try b.eval(tok, d, env);
            const name: []const u8 = switch (kind) {
                .capacitor => "c",
                .inductor => "ind",
                else => "r", // else: only a resistor, capacitor or inductor states a value
            };
            break :blk .{ .name = try b.strings.intern(b.gpa, name), .value = v.value };
        } else null;
        const model_id = if (model) |m| try b.modelName(m.text) else try b.onlyModel(head, kind);
        const o = &b.out;
        try o.device_terminal_start.append(b.gpa, @intCast(o.terminal_net.items.len));
        try o.device_param_start.append(b.gpa, @intCast(o.param.items.len));
        try o.device_model.append(b.gpa, model_id);
        try o.device_kind.append(b.gpa, kind);
        try o.device_name.append(b.gpa, try b.strings.intern(b.gpa, head.text));
        // Card order is the role, so terminals are pushed as written.
        for (nets) |n| try o.terminal_net.append(b.gpa, try b.net(n));
        const first = o.param.items.len;
        if (primary) |p| try o.param.append(b.gpa, p);
        for (params) |pair| {
            const p = try b.param(pair, kind, d, env, scale);
            // A parameter stated twice: which one is meant is a guess.
            for (o.param.items[first..]) |seen| if (seen.name == p.name) {
                b.diag.set(pair.key.line, "{s}={s}", .{ pair.key.text, pair.value.text });
                b.diag.file = pair.key.file;
                return error.Unexpected;
            };
            try o.param.append(b.gpa, p);
        }
    }

    /// An instance of row `callee` in the open variant, on `nets` in the
    /// callee's port order.
    pub fn instance(b: *Build, head: Tok, callee: SubcktId, nets: []const RefNetId) Error!void {
        const o = &b.out;
        assert(b.open != null);
        try o.instance_of.append(b.gpa, callee);
        try o.instance_subckt.append(b.gpa, b.open.?);
        try o.instance_name.append(b.gpa, try b.strings.intern(b.gpa, head.text));
        if (o.instance_net_start.items.len == 0) try o.instance_net_start.append(b.gpa, 0);
        try o.instance_net.appendSlice(b.gpa, nets);
        try o.instance_net_start.append(b.gpa, @intCast(o.instance_net.items.len));
        assert(o.instance_net_start.items.len == o.instance_of.items.len + 1);
    }

    // ---- private ----

    /// The key a name is joined to by `*.CONNECT`, `*.EQUIV` or a shorted
    /// resistor; itself when none. Each join points to a smaller id, so
    /// the walk ends.
    fn root(b: *const Build, k: StrId) Error!StrId {
        var at = k;
        while (b.alias.get(at)) |up| {
            assert(@backingInt(up) < @backingInt(at));
            at = up;
        }
        return at;
    }

    /// A model name as stored: a deck model's own spelling when names are
    /// case-blind and the deck has it, else as written.
    fn modelName(b: *Build, text: []const u8) Error!StrId {
        if (b.options.case == .insensitive) {
            if (b.findModel(b.deck.items, try b.key(text))) |m| return m.name;
        }
        return b.strings.intern(b.gpa, text);
    }

    /// One `name=value`: SPICE names lowercased; a two-pin card's `a`,
    /// `p`, `pj` read as `area`, `perim` (testing-plan F87); an inductor's
    /// `l` as `ind`; a bare length times `scale`, a bare area times its
    /// square; every length times `.option scale`.
    fn param(b: *Build, pair: Pair, kind: DeviceKind, d: Dialect, env: *const Env, scale: ?f64) Error!netlist.Param {
        const v = try b.eval(pair.value, d, env);
        var value = v.value;
        var buf: [64]u8 = undefined;
        if (pair.key.text.len > buf.len) return b.fail(error.Unexpected, pair.key);
        var name: []const u8 = if (d == .spice) std.ascii.lowerString(&buf, pair.key.text) else pair.key.text;
        const two_pin = kind == .resistor or kind == .capacitor or kind == .diode;
        if (d == .spice and two_pin) {
            if (std.mem.eql(u8, name, "a")) name = "area" else if (std.mem.eql(u8, name, "p") or std.mem.eql(u8, name, "pj")) name = "perim";
        }
        if (kind == .inductor and std.ascii.eqlIgnoreCase(name, "l")) name = "ind";
        assert(scale == null or b.option_scale == null); // one unit, never both
        if (tables.absoluteUnit(name)) |u| {
            const length = std.mem.eql(u8, u.unit, "nm");
            const area = std.mem.eql(u8, u.unit, "nm2");
            if (scale) |s| if (v.bare) {
                if (length) value *= s else if (area) value *= s * s;
            };
            if (b.option_scale) |s| {
                if (length) value *= s else if (area) value *= s * s;
            }
        }
        return .{ .name = try b.strings.intern(b.gpa, name), .value = value };
    }

    /// The model a card naming none is: the deck's one recogniser of `kind`.
    fn onlyModel(b: *Build, head: Tok, kind: DeviceKind) Error!StrId {
        var found: ?StrId = null;
        var n: usize = 0;
        for (b.deck.items) |m| if (m.kind == kind) {
            found = m.name;
            n += 1;
        };
        if (n == 1) return found.?;
        const what = @tagName(kind);
        if (n == 0) {
            b.diag.setHas("the deck has no {s} recogniser to bind it to", .{what});
        } else {
            var names: std.ArrayList([]const u8) = .empty;
            for (b.deck.items) |m| if (m.kind == kind) try names.append(b.arena, b.strings.resolve(m.name));
            b.diag.setHas("the deck has several {s} models: {s}", .{ what, try std.mem.join(b.arena, ", ", names.items) });
        }
        return b.fail(error.NoModel, head);
    }
};

pub fn lessNamed(_: void, a: Named, b: Named) bool {
    return @backingInt(a.key) < @backingInt(b.key);
}

// ---- private ----

fn keyOfDef(row: [2]u32) u32 {
    return row[0];
}

fn keyOfNamed(row: Named) u32 {
    return @backingInt(row.key);
}

/// The first row of `rows` (sorted by `keyOf`) whose key is not below `k`.
fn lowerBound(comptime T: type, rows: []const T, k: u32, comptime keyOf: fn (T) u32) usize {
    var lo: usize = 0;
    var hi: usize = rows.len;
    while (lo < hi) {
        const mid = lo + (hi - lo) / 2;
        if (keyOf(rows[mid]) < k) lo = mid + 1 else hi = mid;
    }
    return lo;
}
