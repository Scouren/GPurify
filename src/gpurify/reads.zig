//! Which derived layers a run reads, so load computes no other: LVS on
//! ihp_sg13g2 reads 115 of its 965. In: the compiled deck and what the run
//! selects. Out: `LayerTable.uses`, one per layer, and the refusal of a run
//! that reads a layer its load left out or did not keep.
//!
//! No list of readers is kept. The deck itself is walked by its type
//! (`Walk.value`), every field of every table: a layer id, or a string
//! equal to a layer's name, is a read. A field added to a table is
//! therefore a reader from the day it is added, and one of a type the walk
//! does not know does not compile. Only two things are left out: the layer
//! table, which names every layer, and the rows of the rules the run does
//! not select. What a read layer is made from is read too, for that alone:
//! the derivation frees it after the last layer made from it.
//!
//! A reader this walk still misses stops the run: a layer left out is
//! marked in the store, as is one freed, and its accessors refuse both in
//! every build mode (`GeometryStore.skip`).
//!
//! Six questions:
//! 1. In/out: deck tables to one `Use` per layer.
//! 2. How many: a deck's rows, once a load; at most 65,535 layers.
//! 3. How wide: a byte a layer.
//! 4. Access: by layer id, once a layer in each derivation.
//! 5. Lifetime: the load's.
//! 6. Parallel: none.
//!
//! Contents:
//! - `pub const Select = struct`, `leavesOut(sel: *const Select, deck: *const Deck, strings: *const StrTable, id: StrId) bool`
//! - `pub const RuleReads = struct`, `init`, `into(r: *RuleReads, rows: []const u32, uses: []Use) void`
//! - `pub fn usesOf(arena: Allocator, cd: *const CompiledDeck, strings: *const StrTable, sel: Select) Allocator.Error![]const Use`
//! - `pub fn refusal(arena: Allocator, cd: *const CompiledDeck, strings: *const StrTable, sel: ?Select) Allocator.Error!?[]const u8`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const LayerId = geom.LayerId;
const StrId = geom.StrId;
const StrTable = geom.StrTable;
const check = @import("check");
const CompiledDeck = check.deck.compile.CompiledDeck;
const erc_kinds = check.erc.kinds;
const ingest_deck = @import("ingest").deck;
const Deck = ingest_deck.Deck;
const LayerTable = ingest_deck.LayerTable;
const RuleSpec = ingest_deck.RuleSpec;
const Use = LayerTable.Use;

/// What a run selects, as far as the layers it reads are concerned.
pub const Select = struct {
    drc: bool = true,
    erc: bool = true,
    /// The deck rules not to run, ascending (`RunOptions.deselected`).
    deselected: []const StrId = &.{},
    /// The rules to run alone, by id, and those not to (`--rule`,
    /// `--skip-rule`): what a caller knows before the deck is read.
    rules: []const []const u8 = &.{},
    skip_rules: []const []const u8 = &.{},
    /// The recipe to run (`RunOptions.recipe`).
    recipe: ?[]const u8 = null,

    /// Whether the run leaves out DRC rule `id`. A staged deck runs every
    /// rule, whichever are asked for.
    pub fn leavesOut(sel: *const Select, deck: *const Deck, strings: *const StrTable, id: StrId) bool {
        if (!sel.drc) return true;
        if (deck.stages.name.len != 0) return false;
        if (std.mem.findScalar(StrId, sel.deselected, id) != null) return true;
        const name = strings.resolve(id);
        if (sel.rules.len != 0 and !holds(sel.rules, name)) return true;
        if (holds(sel.skip_rules, name)) return true;
        const recipe = deck.recipes.find(strings, sel.recipe orelse return false) orelse return false;
        return std.mem.findScalar(StrId, recipe, id) == null;
    }
};

/// What single DRC rules of `cd` read (`RuleReads.into`).
pub const RuleReads = struct {
    deck: *const Deck,
    walk: Walk,

    pub fn init(arena: Allocator, cd: *const CompiledDeck, strings: *const StrTable) Allocator.Error!RuleReads {
        return .{ .deck = &cd.deck, .walk = try .init(arena, &cd.deck.layers, strings, &.{}) };
    }

    /// Per layer, what the deck rules at `rows` of the rule table read it
    /// for, as `usesOf` says for a run, into `uses`: no other table of the
    /// deck is walked, so these rules must read none.
    pub fn into(r: *RuleReads, rows: []const u32, uses: []Use) void {
        const layers = &r.deck.layers;
        assert(uses.len == layers.len());
        for (uses, 0..) |*u, l| u.* = if (l < layers.derived_start) .check else .none;
        r.walk.uses = uses;
        for (rows) |row| r.walk.rule(r.deck, r.deck.rules.spec[row]);
        withOperands(layers, uses);
    }
};

/// No layer: an id past every table's.
const no_layer: LayerId = @fromBackingInt(std.math.maxInt(u16));

/// The walk's marks: `uses[l]` is `check` once anything walked names layer `l`.
const Walk = struct {
    strings: *const StrTable,
    layers: *const LayerTable,
    uses: []Use,
    /// The layer each string names, `no_layer` for the rest.
    of_name: []LayerId,

    /// Marks `layer`. An unused slot of a fixed array may hold any id, so
    /// one past the table is none.
    fn mark(w: *Walk, layer: LayerId) void {
        if (@backingInt(layer) < w.uses.len) w.uses[@backingInt(layer)] = .check;
    }

    /// A walk over nothing yet, marking in `uses`.
    fn init(arena: Allocator, layers: *const LayerTable, strings: *const StrTable, uses: []Use) Allocator.Error!Walk {
        const w: Walk = .{ .strings = strings, .layers = layers, .uses = uses, .of_name = try arena.alloc(LayerId, strings.count()) };
        @memset(w.of_name, no_layer);
        for (layers.names.items, 0..) |name, l| w.of_name[@backingInt(name)] = @fromBackingInt(@as(u16, @intCast(l)));
        return w;
    }

    /// Marks every layer the rule `spec` names, as an argument or in a
    /// parameter.
    fn rule(w: *Walk, deck: *const Deck, spec: RuleSpec) void {
        w.value([]const LayerId, deck.rules.layersOf(spec));
        w.value([]const ingest_deck.NamedValue, deck.rules.paramsOf(spec));
    }

    /// Marks every layer `v` names, whatever holds the name.
    fn value(w: *Walk, comptime T: type, v: T) void {
        if (T == LayerId) return w.mark(v);
        if (T == StrId) return if (@backingInt(v) < w.of_name.len) w.mark(w.of_name[@backingInt(v)]);
        if (T == []const u8) return if (w.strings.get(v)) |id| w.value(StrId, id);
        switch (@typeInfo(T)) {
            .void, .bool, .int, .float, .@"enum" => {},
            .optional => |o| if (v) |x| w.value(o.child, x),
            .array => |a| for (v) |x| w.value(a.child, x),
            .pointer => |p| switch (p.size) {
                .slice => for (v) |x| w.value(p.child, x),
                .one => w.value(p.child, v.*),
                else => @compileError("reads.zig: how a run reads " ++ @typeName(T) ++ " is not known"),
            },
            .@"union" => |u| {
                if (u.tag_type == null) @compileError("reads.zig: how a run reads " ++ @typeName(T) ++ " is not known");
                switch (v) {
                    inline else => |x| w.value(@TypeOf(x), x),
                }
            },
            .@"struct" => |s| if (comptime isMultiArray(T)) {
                for (0..v.len) |i| w.value(@TypeOf(v.get(i)), v.get(i));
            } else inline for (s.field_names) |name| w.value(@FieldType(T, name), @field(v, name)),
            else => @compileError("reads.zig: how a run reads " ++ @typeName(T) ++ " is not known"),
        }
    }
};

/// Per layer, what a run of `cd` under `sel` reads it for: `check` when
/// the deck names it, `operand` when only the layers made from it do, `none`
/// otherwise. A drawn layer is always `check`. Empty when every layer is:
/// also for a deck with custom rules, whose code may read any.
pub fn usesOf(arena: Allocator, cd: *const CompiledDeck, strings: *const StrTable, sel: Select) Allocator.Error![]const Use {
    if (cd.custom.items.len != 0) return &.{};
    const deck = &cd.deck;
    const layers = &deck.layers;
    const uses = try arena.alloc(Use, layers.len());
    for (uses, 0..) |*u, l| u.* = if (l < layers.derived_start) .check else .none;
    var w: Walk = try .init(arena, layers, strings, uses);
    var measured = false;
    for (deck.rules.spec) |spec| {
        const kind = strings.resolve(spec.kind);
        // ERC runs its tables whole and withdraws what was not selected.
        if (if (erc_kinds.isKind(kind)) !sel.erc else sel.leavesOut(deck, strings, spec.id)) continue;
        measured = measured or std.mem.eql(u8, kind, "measure");
        w.rule(deck, spec);
    }
    inline for (@typeInfo(Deck).@"struct".field_names) |name| {
        if (comptime std.mem.eql(u8, name, "layers") or std.mem.eql(u8, name, "rules")) continue;
        if ((comptime !std.mem.eql(u8, name, "measures")) or measured) w.value(@FieldType(Deck, name), @field(deck, name));
    }

    withOperands(layers, uses);
    return if (std.mem.allEqual(Use, uses, .check)) &.{} else uses;
}

/// Why a run under `sel` cannot use what was loaded: it reads a layer the
/// load left out or did not keep (`cd.deck.layers.uses`), named. Null when
/// it can. A null `sel` may read any layer.
pub fn refusal(arena: Allocator, cd: *const CompiledDeck, strings: *const StrTable, sel: ?Select) Allocator.Error!?[]const u8 {
    const loaded = cd.deck.layers.uses;
    if (loaded.len == 0) return null;
    assert(loaded.len == cd.deck.layers.len());
    const uses: []const Use = if (sel) |s| try usesOf(arena, cd, strings, s) else &.{};
    for (loaded, 0..) |had, l| if (@backingInt(had) < @backingInt(if (uses.len == 0) .check else uses[l])) {
        const name = cd.deck.layers.name(@fromBackingInt(@as(u16, @intCast(l))));
        return try std.fmt.allocPrint(arena, "the layout was loaded for other checks: derived layer `{s}`, which this run reads, was left out", .{strings.resolve(name)});
    };
    return null;
}

// ---- private ----

/// Marks every operand of a layer marked in `uses`: one pass down closes
/// the set, an operand's id being below its layer's.
fn withOperands(layers: *const LayerTable, uses: []Use) void {
    var l = layers.len();
    while (l > layers.derived_start) {
        l -= 1;
        if (uses[l] != .none) for (layers.operands(@fromBackingInt(@as(u16, @intCast(l))))) |o| {
            assert(@backingInt(o) < l);
            if (uses[@backingInt(o)] == .none) uses[@backingInt(o)] = .operand;
        };
    }
}

fn holds(names: []const []const u8, name: []const u8) bool {
    return for (names) |n| (if (std.mem.eql(u8, n, name)) break true) else false;
}

/// Whether `T` is a `std.MultiArrayList`, whose fields are raw bytes.
fn isMultiArray(comptime T: type) bool {
    return @hasField(T, "bytes") and @hasField(T, "len") and @hasField(T, "capacity") and @hasDecl(T, "get");
}
