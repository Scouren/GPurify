//! The text fuzz targets' oracles: raw bytes → the deck compiler and the
//! DRC/ERC run over it, the SPICE and Spectre readers and the flattening
//! LVS does, the intent and Liberty-spec readers, the SPEF and DSPF
//! readers → each target's law, an error naming the input when broken.
//! Ported from fuzz/oracles.rs (`deck`, `netlist_spice`, `netlist_spectre`,
//! `intent`, `liberty_spec`, `spef`). Unlike Rust's, the readers here take
//! bytes, so only the deck target, whose oracle speaks of characters, skips
//! input that is not UTF-8.
//!
//! Contents:
//! - `pub fn deck(gpa: Allocator, data: []const u8) !void`
//! - `pub fn netlistSpice(gpa: Allocator, data: []const u8) !void`
//! - `pub fn netlistSpectre(gpa: Allocator, data: []const u8) !void`
//! - `pub fn intent(gpa: Allocator, data: []const u8) !void`
//! - `pub fn upf(gpa: Allocator, data: []const u8) !void`, `pub fn cpf(gpa: Allocator, data: []const u8) !void`
//! - `pub fn libertySpec(gpa: Allocator, data: []const u8) !void`
//! - `pub fn spef(gpa: Allocator, data: []const u8) !void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const ascii = std.ascii;
const geom = @import("geom");
const StrTable = geom.StrTable;
const ingest = @import("ingest");
const Netlist = ingest.netlist.Netlist;
const check = @import("check");
const extract = @import("extract");
const testgen = @import("testgen");
const gpurify = @import("gpurify");
const fuzz = @import("root.zig");
const ensure = fuzz.ensure;
const deck_common = @import("../../check/deck/common.zig");

/// The most devices, nets and instances a fuzz input's reference is
/// expanded to. `flattenTop` refuses past `max_flat_elements` (2^28)
/// itself, counted before expanding, but a reference just under that is
/// more than a fuzz run has memory for: inputs between the two are not
/// expanded.
const flat_elements: u128 = 1 << 20;

const ParsePower = fn (Allocator, Allocator, []const u8, *StrTable, *ingest.intent.Diagnostic) ingest.intent.Error!ingest.intent.DesignIntent;

/// What `countCards` finds in a netlist's text, without the reader.
const Counted = struct {
    /// SPICE `M`/`Q`/`R`/`C`/`D`/`L` cards.
    devices: usize = 0,
    /// SPICE `X` cards.
    x_cards: usize = 0,
    /// Spectre statements that are no `subckt`, `ends`, `endsubckt`,
    /// `model`, `parameters` or `global`.
    statements: usize = 0,
    /// SPICE `R` cards, which a CDL `*.RESI` may make shorts.
    r_cards: usize = 0,
    /// Whether a `.model` card or a Spectre statement is present, either of
    /// which can make an `X` card a device.
    models: bool = false,
    /// Whether a CDL `*.RESI` directive is present.
    resi: bool = false,
};

/// The CDL directives the reader takes as cards of their own (a `+` line
/// after one continues it).
const cdl_directives = [_][]const u8{ "PININFO", "CONNECT", "EQUIV", "BIPOLAR", "RESI", "CAPA", "DIODE", "SCALE", "MEGA", "RESVAL", "CAPVAL", "DIOPERI", "DIOAREA", "EQUATION" };

/// `parseDeck` on arbitrary text, then DRC and ERC over one square on
/// every drawn layer.
///
/// Oracles: every error diagnostic's span lies inside the input on
/// character boundaries; an accepted deck printed compiles back to itself;
/// and every `rule` it holds gets a row in the run table.
pub fn deck(gpa: Allocator, data: []const u8) !void {
    if (!std.unicode.utf8ValidateSlice(data)) return;
    var state: std.heap.ArenaAllocator = .init(gpa);
    defer state.deinit();
    const arena = state.allocator();
    var strings: StrTable = .empty;
    defer strings.deinit(gpa);
    const grid = try geom.Grid.init(1000);
    var diag: ingest.deck.Diag = .{};
    const parsed = ingest.deck.parseDeck(arena, gpa, data, grid, &strings, &diag) catch |err| switch (err) {
        error.Invalid => {
            try ensure(diag.diagnostics.len > 0, "a refusal with no diagnostic", .{});
            for (diag.diagnostics) |d| {
                const ok = d.start <= d.end and d.end <= data.len and boundary(data, d.start) and boundary(data, d.end);
                try ensure(ok, "span {d}..{d} of a {d}-byte deck: {s}", .{ d.start, d.end, data.len, d.message });
            }
            return;
        },
        error.Malformed => return,
        error.OutOfMemory => return err,
    };

    var lb: testgen.shapes.LayoutBuilder = .init(@intCast(parsed.layers.len()));
    for (0..parsed.layers.len()) |l| {
        if (!parsed.layers.isDerived(@fromBackingInt(@as(u16, @intCast(l))))) _ = try lb.rect(arena, @intCast(l), 0, 0, 1000, 1000);
    }
    var store: geom.GeometryStore = .empty;
    var ids: testgen.shapes.Ids = .{};
    try lb.finish(arena, &store, &ids);
    var provenance: ingest.Provenance = .{};
    try ingest.layout.deriveLayersInto(arena, &store, &parsed.layers, &provenance, &strings, &.{});
    try gpurify.internReportIds(gpa, &strings);
    var cdiag: check.deck.compile.Diag = .{};
    // A deck whose rules do not compile has no run table to hold them to.
    var cd = check.deck.compile.fromDeck(gpa, parsed, grid, &strings, &cdiag) catch |err| switch (err) {
        error.OutOfMemory => return err,
        else => return,
    };
    defer cd.deinit(gpa);

    // The printer's round trip: the deck as text compiles, in the same
    // string table, back to the same deck. A `for` loop can splice a unit
    // such as `%` into a rule id, which no `rule` statement can write; the
    // printer refuses that deck rather than write it wrong.
    var why: []const u8 = "";
    const printed = check.deck.source.print(arena, &cd, &strings, &why) catch {
        for (parsed.rules.spec) |r| if (!writable(strings.resolve(r.id))) return;
        return ensure(false, "a parsed deck does not print: {s}", .{why});
    };
    var again = check.deck.compile.compile(gpa, arena, printed, grid, &strings, &cdiag) catch |err|
        return ensure(false, "the printed deck does not compile: {t}\n{s}", .{ err, printed });
    defer again.deinit(gpa);
    deck_common.assertSame(&cd, &again) catch return ensure(false, "the printed deck compiles to another deck:\n{s}", .{printed});

    const loaded: gpurify.Loaded = .{ .strings = strings, .grid = grid, .deck = cd, .store = store, .provenance = provenance, .reference = null, .intent = null, .design = null };
    var ediag: gpurify.ExtractDiagnostic = .none;
    const extracted = gpurify.extract(gpa, arena, &loaded, &ediag) catch return;
    var outputs: gpurify.Outputs = .{};
    const summary = gpurify.runChecks(gpa, arena, &loaded, &extracted, .{ .checks = .{ .drc = true, .erc = true } }, &outputs) catch |err| switch (err) {
        error.OutOfMemory => return err,
        else => return,
    };
    // A stage that did not run says why in its status, not row by row: ERC
    // is skipped on a layout with no geometry, which a deck drawing no
    // layer gets here.
    for (parsed.rules.spec) |r| {
        const is_drc = std.mem.indexOfScalar(geom.StrId, cd.drc.id.items, r.id) != null;
        if (summary.erc != .ran and !is_drc) continue;
        const row = for (outputs.runs.items) |run| (if (run.rule == r.id) break true) else false;
        try ensure(row, "rule {s} has no row in the run table", .{strings.resolve(r.id)});
    }
}

/// `readSpice` on arbitrary text, with no deck device models, then the
/// flattening below the top LVS does.
///
/// Oracle: a typed error, never a crash or a leak; `cardLaw` over the
/// cards `countCards` counts from the text; and `flattenChecked`.
pub fn netlistSpice(gpa: Allocator, data: []const u8) !void {
    var strings: StrTable = .empty;
    defer strings.deinit(gpa);
    var diag: ingest.netlist.Diagnostic = .{};
    var n = ingest.netlist.readSpice(gpa, data, &strings, &.{}, &diag) catch |err| switch (err) {
        error.OutOfMemory => return err,
        else => return,
    };
    defer n.deinit(gpa);
    try cardLaw(gpa, &n, countCards(data, .spice));
    try flattenChecked(gpa, &n, &strings);
}

/// `readSpectre` on arbitrary text, then the flattening below the top LVS
/// does.
///
/// Oracle: a typed error, never a crash or a leak; `cardLaw` over the
/// statements `countCards` counts from the text; and `flattenChecked`.
pub fn netlistSpectre(gpa: Allocator, data: []const u8) !void {
    var strings: StrTable = .empty;
    defer strings.deinit(gpa);
    var diag: ingest.netlist.Diagnostic = .{};
    var n = ingest.netlist.readSpectre(gpa, data, &strings, &.{}, &diag) catch |err| switch (err) {
        error.OutOfMemory => return err,
        else => return,
    };
    defer n.deinit(gpa);
    try cardLaw(gpa, &n, countCards(data, .spectre));
    try flattenChecked(gpa, &n, &strings);
}

/// `parseIntent` on arbitrary text. Oracle: a typed error, never a crash
/// or a leak.
pub fn intent(gpa: Allocator, data: []const u8) !void {
    var state: std.heap.ArenaAllocator = .init(gpa);
    defer state.deinit();
    var strings: StrTable = .empty;
    defer strings.deinit(gpa);
    var diag: ingest.intent.Diagnostic = .{};
    _ = ingest.intent.parseIntent(state.allocator(), gpa, data, &strings, &diag) catch {};
}

/// `parseUpf` on arbitrary text; see `powerIntent` for the oracle.
pub fn upf(gpa: Allocator, data: []const u8) !void {
    try powerIntent(gpa, data, ingest.upf.parseUpf, "<upf>");
}

/// `parseCpf` on arbitrary text; see `powerIntent` for the oracle.
pub fn cpf(gpa: Allocator, data: []const u8) !void {
    try powerIntent(gpa, data, ingest.cpf.parseCpf, "<cpf>");
}

/// `liberty.spec.parse` on arbitrary text. Oracle: a typed error, never a
/// crash.
pub fn libertySpec(gpa: Allocator, data: []const u8) !void {
    var state: std.heap.ArenaAllocator = .init(gpa);
    defer state.deinit();
    var diag: gpurify.liberty.spec.Diagnostic = .{};
    _ = gpurify.liberty.spec.parse(state.allocator(), data, &diag) catch {};
}

/// The SPEF and DSPF readers on arbitrary text.
///
/// Oracle: a typed error, never a crash or a leak; an accepted file is a
/// network the writers and `compareInto` can take: names ascending and
/// unique, one net per name, each net's nodes one run in ascending order,
/// every element's nodes in range, only a capacitance to ground, finite
/// values, the elements in canonical order (sorting them changes nothing).
pub fn spef(gpa: Allocator, data: []const u8) !void {
    const readers = [_]*const fn (Allocator, []const u8, *extract.foreign.Read, *extract.foreign.Diagnostic) extract.foreign.Error!void{ extract.spef.readInto, extract.dspf.readInto };
    for (readers) |readInto| {
        var read: extract.foreign.Read = .empty;
        defer read.deinit(gpa);
        var diag: extract.foreign.Diagnostic = .{};
        readInto(gpa, data, &read, &diag) catch |err| switch (err) {
            error.OutOfMemory => return err,
            else => continue,
        };
        try wellFormed(gpa, &read);
    }
}

// ---- private ----

/// Whether byte `at` of UTF-8 `text` starts a character (or is its end).
fn boundary(text: []const u8, at: usize) bool {
    return at == text.len or (at < text.len and text[at] & 0xC0 != 0x80);
}

/// Whether the printer can write `id` as a rule id.
fn writable(id: []const u8) bool {
    if (id.len == 0) return false;
    for (id) |c| if (!ascii.isAlphanumeric(c) and c != '_' and c != '.') return false;
    return true;
}

/// One line of `text` (split at `\n`, a trailing `\r` dropped), as Rust's
/// `str::lines`.
fn nextLine(lines: *std.mem.SplitIterator(u8, .scalar)) ?[]const u8 {
    const raw = lines.next() orelse return null;
    return std.mem.trimEnd(u8, raw, "\r");
}

/// The laws an accepted netlist keeps against its text's `c`: per
/// subcircuit name, the first row holds one device or instance per element
/// card of its definition, and every further row of that name (the same
/// definition read with other parameter values) holds as many of each; an
/// `X` card is an instance unless it names a model, so with no `.model`
/// and no Spectre statement the devices and instances split exactly; under
/// `*.RESI` an `R` card may be a short instead.
fn cardLaw(gpa: Allocator, n: *const Netlist, c: Counted) !void {
    const count = n.subcktCount();
    const instances = try gpa.alloc(usize, count);
    defer gpa.free(instances);
    @memset(instances, 0);
    for (n.instance_subckt.items) |s| instances[@backingInt(s)] += 1;
    var first: std.AutoHashMapUnmanaged(geom.StrId, u32) = .empty;
    defer first.deinit(gpa);
    var devices: usize = 0;
    var placed: usize = 0;
    for (0..count) |row| {
        const rows = n.devicesOf(@fromBackingInt(@as(u32, @intCast(row))));
        const d = rows[1] - rows[0];
        const got = try first.getOrPut(gpa, n.subckt_name.items[row]);
        if (!got.found_existing) {
            got.value_ptr.* = @intCast(row);
            devices += d;
            placed += instances[row];
            continue;
        }
        const f = got.value_ptr.*;
        const fd = n.devicesOf(@fromBackingInt(f));
        try ensure(d == fd[1] - fd[0] and instances[row] == instances[f], "row {d} of a definition: {d} devices, {d} instances; its first row {d}, {d}", .{ row, d, instances[row], fd[1] - fd[0], instances[f] });
    }
    const cards = c.devices + c.x_cards + c.statements;
    const read = devices + placed;
    if (c.resi) return ensure(read <= cards and read + c.r_cards >= cards, "{d} devices and instances, {d} cards of which {d} R", .{ read, cards, c.r_cards });
    try ensure(read == cards, "{d} devices and instances, {d} cards", .{ read, cards });
    if (!c.models) try ensure(devices == c.devices and placed == c.x_cards, "{d} devices, {d} instances; {d} device cards, {d} X cards", .{ devices, placed, c.devices, c.x_cards });
    try ensure(placed <= c.x_cards + c.statements, "{d} instances, {d} X cards", .{ placed, c.x_cards });
}

/// Cards counted without the reader, starting in `dialect`. A
/// `simulator lang=` line switches the dialect. SPICE: a card is a line's
/// first token after `*` comment lines (but for a CDL directive), `;`
/// tails and tails from a `$` that begins a word and is no CDL extension
/// (`$[`, `$PINS`, `$name=`), quoted runs aside, are dropped, unless the
/// line continues the last card with `+`. Spectre: `//` comments and `*`
/// comment lines dropped, a line continues the last when the one before
/// ended in `\`. Whitespace is ASCII's, the reader's.
fn countCards(text: []const u8, dialect: ingest.netlist.Dialect) Counted {
    var c: Counted = .{};
    var d = dialect;
    var cards: usize = 0;
    var folded = false;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (nextLine(&lines)) |raw| {
        var words = std.mem.tokenizeAny(u8, raw, &ascii.whitespace);
        if (words.next()) |w| if (std.mem.eql(u8, w, "simulator")) {
            while (words.next()) |v| {
                if (std.mem.eql(u8, v, "lang=spice")) d = .spice;
                if (std.mem.eql(u8, v, "lang=spectre")) d = .spectre;
            }
            folded = false;
            continue;
        };
        const lead = std.mem.trimStart(u8, raw, &ascii.whitespace);
        const directive = isDirective(lead);
        const comment = !directive and (std.mem.startsWith(u8, lead, "*") or (d == .spectre and std.mem.startsWith(u8, lead, "//")));
        var line: []const u8 = if (comment) "" else switch (d) {
            .spice => raw[0..spiceComment(raw)],
            .spectre => raw[0 .. std.mem.indexOf(u8, raw, "//") orelse raw.len],
        };
        var continues = folded;
        folded = false;
        switch (d) {
            .spice => {
                const l = std.mem.trimStart(u8, line, &ascii.whitespace);
                if (std.mem.startsWith(u8, l, "+")) {
                    line = l[1..];
                    continues = true;
                }
            },
            .spectre => {
                const trimmed = std.mem.trimEnd(u8, line, &ascii.whitespace);
                folded = std.mem.endsWith(u8, trimmed, "\\");
                line = if (folded) trimmed[0 .. trimmed.len - 1] else trimmed;
            },
        }
        const seps: []const u8 = if (d == .spectre) &(ascii.whitespace ++ "()".*) else &ascii.whitespace;
        var tokens = std.mem.tokenizeAny(u8, line, seps);
        const head = tokens.next() orelse continue;
        if (continues and cards > 0) continue;
        cards += 1;
        if (directive) {
            c.resi = c.resi or ascii.startsWithIgnoreCase(lead[2..], "RESI");
            continue;
        }
        switch (d) {
            .spice => {
                c.models = c.models or ascii.eqlIgnoreCase(head, ".model");
                switch (ascii.toUpper(head[0])) {
                    'M', 'Q', 'C', 'D', 'L' => c.devices += 1,
                    'R' => {
                        c.devices += 1;
                        c.r_cards += 1;
                    },
                    'X' => c.x_cards += 1,
                    else => {},
                }
            },
            .spectre => {
                c.models = true;
                const structural = for ([_][]const u8{ "subckt", "ends", "endsubckt", "model", "parameters", "global" }) |k| (if (std.mem.eql(u8, head, k)) break true) else false;
                c.statements += @intFromBool(!structural);
            },
        }
    }
    return c;
}

/// Whether a line's text from its first non-blank is a CDL directive the
/// reader takes.
fn isDirective(lead: []const u8) bool {
    if (!std.mem.startsWith(u8, lead, "*.")) return false;
    var at: usize = 2;
    while (at < lead.len and ascii.isAlphabetic(lead[at])) at += 1;
    for (cdl_directives) |name| if (ascii.eqlIgnoreCase(lead[2..at], name)) return true;
    return false;
}

/// Where a SPICE line's comment starts: a `;`, or a `$` beginning a word
/// that is no CDL extension, outside `'...'` and `{...}`.
fn spiceComment(raw: []const u8) usize {
    var close: u8 = 0;
    for (raw, 0..) |ch, at| {
        if (close != 0) {
            if (ch == close) close = 0;
            continue;
        }
        switch (ch) {
            '\'' => close = '\'',
            '{' => close = '}',
            ';' => return at,
            '$' => {
                if (at > 0 and !ascii.isWhitespace(raw[at - 1])) continue;
                const rest = raw[at + 1 ..];
                if (rest.len > 0 and rest[0] == '[') continue;
                var end: usize = 0;
                while (end < rest.len and (ascii.isAlphanumeric(rest[end]) or rest[end] == '_')) end += 1;
                if (end > 0 and ascii.eqlIgnoreCase(rest[0..end], "PINS") and (end == rest.len or ascii.isWhitespace(rest[end]))) continue;
                if (end > 0 and end < rest.len and rest[end] == '=') continue;
                return at;
            },
            else => {},
        }
    }
    return raw.len;
}

/// Flattens `n` below its top, as LVS loads a reference, when it has one
/// top and at most 1000 subcircuits (the oracle's own walk recurses).
///
/// Oracle, counted from the tables: a cycle the top reaches is
/// `CyclicHierarchy`; a top whose devices, nets and instances number more
/// than `max_flat_elements` is `TooLarge` with that number, saturated to a
/// `u64`; otherwise, within `flat_elements`, the flat netlist holds each
/// subcircuit's devices once per instance path, and the top's nets plus,
/// per instance, its callee's nets that are not on a port, but for a
/// `.global` net, which is one net however many cells use it (the top's,
/// or one more when the top has none of that name). The cap counts a
/// global net once per instance, as the reader's own count before
/// expanding does: a bound, never less than the flat netlist.
fn flattenChecked(gpa: Allocator, n: *const Netlist, strings: *StrTable) !void {
    const top = try n.top(gpa) orelse return;
    const count = n.subcktCount();
    if (count > 1000) return;
    var state: std.heap.ArenaAllocator = .init(gpa);
    defer state.deinit();
    const arena = state.allocator();
    const calls = try arena.alloc(std.ArrayList(u32), count);
    @memset(calls, .empty);
    for (n.instance_subckt.items, n.instance_of.items) |caller, callee| try calls[@backingInt(caller)].append(arena, @backingInt(callee));
    // Per subcircuit: its devices, and its nets that are not on its ports.
    const own = try arena.alloc([2]u128, count);
    for (own, 0..) |*o, c| {
        const rows = n.devicesOf(@fromBackingInt(@as(u32, @intCast(c))));
        o.* = .{ rows[1] - rows[0], 0 };
    }
    var top_nets: u128 = 0;
    for (n.net_subckt.items, 0..) |cell, net| {
        const on_port = for (n.port_net.items) |p| (if (@backingInt(p) == net) break true) else false;
        own[@backingInt(cell)][1] += @intFromBool(!on_port);
        top_nets += @intFromBool(cell == top);
    }
    const memo = try arena.alloc(?[3]u128, count);
    @memset(memo, null);
    const on_path = try arena.alloc(bool, count);
    @memset(on_path, false);
    var diag: ingest.netlist.Diagnostic = .{};
    const below = flatBelow(@backingInt(top), calls, own, memo, on_path) orelse {
        var flat = ingest.netlist.flattenTop(gpa, n, top, strings, &diag) catch |err| {
            return ensure(err == error.CyclicHierarchy, "a cycle under the top read as {t}", .{err});
        };
        flat.deinit(gpa);
        return ensure(false, "a cycle under the top flattened", .{});
    };
    const total = below[0] +| top_nets +| below[1] +| below[2];
    if (total > ingest.netlist.max_flat_elements) {
        const saturated: u64 = std.math.cast(u64, total) orelse std.math.maxInt(u64);
        var flat = ingest.netlist.flattenTop(gpa, n, top, strings, &diag) catch |err| {
            return ensure(err == error.TooLarge and diag.count == saturated, "{d} elements read as {t} (count {d})", .{ total, err, diag.count });
        };
        flat.deinit(gpa);
        return ensure(false, "{d} elements flattened", .{total});
    }
    if (total > flat_elements) return;
    var flat = ingest.netlist.flattenTop(gpa, n, top, strings, &diag) catch |err|
        return ensure(false, "an acyclic reference within the cap does not flatten: {t}", .{err});
    defer flat.deinit(gpa);
    try ensure(flat.device_model.items.len == below[0], "{d} flat devices, want {d}", .{ flat.device_model.items.len, below[0] });
    const nets = top_nets + below[1] - try globalsBelow(arena, n, top, calls);
    try ensure(flat.net_name.items.len == nets, "{d} flat nets, want {d}", .{ flat.net_name.items.len, nets });
}

/// How many fewer nets the flat netlist has than the per-instance count
/// for its `.global` nets: each non-port global net of every placement
/// below `top`, less one per global name the top lacks.
fn globalsBelow(arena: Allocator, n: *const Netlist, top: ingest.netlist.SubcktId, calls: []const std.ArrayList(u32)) !u128 {
    const globals = n.global_net.items;
    if (globals.len == 0) return 0;
    const count = n.subcktCount();
    // Per cell: its non-port global nets, by global index.
    const own = try arena.alloc(std.ArrayList(usize), count);
    @memset(own, .empty);
    for (n.net_subckt.items, n.net_name.items, 0..) |cell, name, net| {
        const on_port = for (n.port_net.items) |p| (if (@backingInt(p) == net) break true) else false;
        const g = for (globals, 0..) |id, k| (if (id == name) break k) else continue;
        if (!on_port or cell == top) try own[@backingInt(cell)].append(arena, g);
    }
    // Per placement below the top, its non-port global nets, as
    // `flatBelow` counts nets (acyclic: it held for the top).
    const counts = try arena.alloc([2]u128, count);
    for (counts, own) |*c, o| c.* = .{ 0, o.items.len };
    const memo = try arena.alloc(?[3]u128, count);
    @memset(memo, null);
    const on_path = try arena.alloc(bool, count);
    @memset(on_path, false);
    const per_instance = (flatBelow(@backingInt(top), calls, counts, memo, on_path) orelse unreachable)[1];
    // The global names a placement below meets that the top lacks: one net each.
    const met = try arena.alloc(bool, globals.len);
    @memset(met, false);
    const seen = try arena.alloc(bool, count);
    @memset(seen, false);
    var stack: std.ArrayList(u32) = .empty;
    try stack.append(arena, @backingInt(top));
    seen[@backingInt(top)] = true;
    while (stack.pop()) |cell| for (calls[cell].items) |callee| {
        for (own[callee].items) |g| met[g] = true;
        if (!seen[callee]) {
            seen[callee] = true;
            try stack.append(arena, callee);
        }
    };
    for (own[@backingInt(top)].items) |g| met[g] = false;
    var fresh: u128 = 0;
    for (met) |m| fresh += @intFromBool(m);
    return per_instance - fresh;
}

/// `(devices, nets, instances)` below one placement of `cell`, each
/// instance with the nets it adds; null on a cycle.
fn flatBelow(cell: u32, calls: []const std.ArrayList(u32), own: []const [2]u128, memo: []?[3]u128, on_path: []bool) ?[3]u128 {
    if (memo[cell]) |c| return c;
    if (on_path[cell]) return null;
    on_path[cell] = true;
    var c: [3]u128 = .{ own[cell][0], 0, 0 };
    for (calls[cell].items) |callee| {
        const b = flatBelow(callee, calls, own, memo, on_path) orelse return null;
        c = .{ c[0] +| b[0], c[1] +| own[callee][1] +| b[1], c[2] +| 1 +| b[2] };
    }
    on_path[cell] = false;
    memo[cell] = c;
    return c;
}

/// The laws an accepted SPEF or DSPF's `Read` holds; see `spef`.
fn wellFormed(gpa: Allocator, read: *const extract.foreign.Read) !void {
    const n = &read.network;
    const names = read.nameCount();
    for (1..names) |i| try ensure(std.mem.order(u8, read.name(@intCast(i - 1)), read.name(@intCast(i))) == .lt, "names unique, ascending: {s} then {s}", .{ read.name(@intCast(i - 1)), read.name(@intCast(i)) });
    try ensure(std.sort.isSorted(u32, n.node_net.items, {}, std.sort.asc(u32)), "each net's nodes one run", .{});
    for (n.node_net.items) |net| try ensure(net < names, "a node on net {d} of {d}", .{ net, names });
    try ensure(n.node_layer.items.len == n.nodeCount(), "a layer per node", .{});
    for (n.from.items, n.to.items, n.kind.items, n.value.items) |from, to, kind, value| {
        try ensure(@backingInt(from) < n.nodeCount(), "an element from node {d} of {d}", .{ @backingInt(from), n.nodeCount() });
        if (to == .ground) {
            try ensure(kind == .ground_cap, "a {t} to ground", .{kind});
        } else try ensure(@backingInt(to) < n.nodeCount(), "an element to node {d} of {d}", .{ @backingInt(to), n.nodeCount() });
        try ensure(std.math.isFinite(value), "a {t} of {d}", .{ kind, value });
    }
    var sorted: extract.network.ParasiticNetwork = .empty;
    defer sorted.deinit(gpa);
    try sorted.from.appendSlice(gpa, n.from.items);
    try sorted.to.appendSlice(gpa, n.to.items);
    try sorted.kind.appendSlice(gpa, n.kind.items);
    try sorted.value.appendSlice(gpa, n.value.items);
    try sorted.sortCanonical(gpa);
    const canonical = std.mem.eql(extract.network.NodeId, sorted.from.items, n.from.items) and
        std.mem.eql(extract.network.NodeId, sorted.to.items, n.to.items) and
        std.mem.eql(extract.network.Kind, sorted.kind.items, n.kind.items) and
        std.mem.eql(u64, @ptrCast(sorted.value.items), @ptrCast(n.value.items));
    try ensure(canonical, "the elements are not in canonical order", .{});
    var cmp: extract.compare.Comparison = .empty;
    defer cmp.deinit(gpa);
    try extract.compare.compareInto(gpa, n, n, &cmp);
}

/// A power-intent reader on arbitrary text. Oracle: a typed error, never a
/// crash or a leak; a refusal reads `<name>:<line>: E<code> ` with a line
/// inside the input (0 for one the lowering finds), a code of `tcl.Code`
/// equal to `diag.code`, and the error that code maps to; an include (from
/// bytes) is an `io:` error; an accepted text reads the same twice.
fn powerIntent(gpa: Allocator, data: []const u8, parse: ParsePower, name: []const u8) !void {
    var state: std.heap.ArenaAllocator = .init(gpa);
    defer state.deinit();
    var strings: StrTable = .empty;
    defer strings.deinit(gpa);
    var diag: ingest.intent.Diagnostic = .{};
    const got = parse(state.allocator(), gpa, data, &strings, &diag) catch |err| {
        if (err == error.OutOfMemory) return err;
        const t = diag.text();
        if (err == error.Io) return ensure(std.mem.startsWith(u8, t, "io: "), "{s} without an io: diagnostic: {s}", .{ @errorName(err), t });
        try ensure(t.len > name.len + 1 and std.mem.startsWith(u8, t, name) and t[name.len] == ':', "diagnostic does not name {s}: {s}", .{ name, t });
        var fields = std.mem.splitScalar(u8, t[name.len + 1 ..], ':');
        const line = std.fmt.parseInt(u32, fields.first(), 10) catch return ensure(false, "no line in {s}", .{t});
        const lines = std.mem.count(u8, data, "\n") + 1;
        try ensure(line <= lines, "line {d} past the input's {d} lines: {s}", .{ line, lines, t });
        const rest = fields.rest();
        try ensure(std.mem.startsWith(u8, rest, " E") and rest.len >= 6 and rest[5] == ' ', "no code in {s}", .{t});
        const number = std.fmt.parseInt(u16, rest[2..5], 10) catch return ensure(false, "no code in {s}", .{t});
        const code = std.enums.fromInt(ingest.tcl.Code, number) orelse return ensure(false, "E{d} is no tcl.Code: {s}", .{ number, t });
        try ensure(diag.code == number, "diag.code {d} against E{d}", .{ diag.code, number });
        return ensure(ingest.tcl.errorOf(code) == err, "E{d} maps to {s}, returned {s}", .{ number, @errorName(ingest.tcl.errorOf(code)), @errorName(err) });
    };
    var again_state: std.heap.ArenaAllocator = .init(gpa);
    defer again_state.deinit();
    var again_strings: StrTable = .empty;
    defer again_strings.deinit(gpa);
    const again = try parse(again_state.allocator(), gpa, data, &again_strings, &diag);
    try std.testing.expectEqualDeep(got, again);
}
