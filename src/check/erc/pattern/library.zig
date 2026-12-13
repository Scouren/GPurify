//! The deck's circuit patterns as the matcher reads them: each chain
//! expanded into one variant per length, every net numbered within its
//! variant (outer first), each part's model glob resolved to the models
//! the deck's `device` statements declare for its kind, and each net's
//! pattern degree (its terminals but a MOS bulk); the open own nets
//! follow the outer ones. One library per rule
//! set; a pattern a row names is added once. In: the deck's `Patterns`,
//! its device recognisers, the string table. Out: the variant columns.
//!
//! Contents:
//! - `pub const no_net`, `pub const Library = struct`, `deinit`, `add(lib, gpa, deck, strings, row) Allocator.Error!u32`,
//!   `variantsOf(lib, pattern) [2]u32`, `partsOf(lib, variant) [2]u32`, `termsOf(lib, part) []const u8`,
//!   `modelsOf(lib, part) []const StrId`, `boundsOf(lib, part) [2]u32`, `degreesOf(lib, variant) []const u8`
//! - `pub fn globMatch(glob: []const u8, text: []const u8) bool`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const StrId = geom.StrId;
const StrTable = geom.StrTable;
const deck_ = @import("ingest").deck;
const Deck = deck_.Deck;
const DeviceKind = deck_.DeviceKind;
const pat = deck_.pattern;

/// An outer net a pattern does not name (`pad`, `power`, `ground`).
pub const no_net: u8 = std.math.maxInt(u8);

/// Per pattern: its deck row, name, and the outer positions of the nets
/// the kinds read (`pad`, `power`, `ground`, or `no_net`); its variants
/// CSR by `variant_start`. Per variant: its net count, outer count, open
/// count (the own nets numbered next, which may carry more), parts
/// (CSR by `part_start`) and each net's pattern degree (CSR by
/// `degree_start`). Per part: kind, its written part's deck row, its
/// allowed models (CSR), terminals (CSR, variant net numbers) and its
/// written part's bounds (CSR by `bound_start`).
pub const Library = struct {
    source: std.ArrayList(u32) = .empty,
    name: std.ArrayList([]const u8) = .empty,
    pad: std.ArrayList(u8) = .empty,
    power: std.ArrayList(u8) = .empty,
    ground: std.ArrayList(u8) = .empty,
    variant_start: std.ArrayList(u32) = .empty,
    nets: std.ArrayList(u8) = .empty,
    outer: std.ArrayList(u8) = .empty,
    open: std.ArrayList(u8) = .empty,
    part_start: std.ArrayList(u32) = .empty,
    degree_start: std.ArrayList(u32) = .empty,
    degree: std.ArrayList(u8) = .empty,
    kind: std.ArrayList(DeviceKind) = .empty,
    written: std.ArrayList(u32) = .empty,
    model_start: std.ArrayList(u32) = .empty,
    model: std.ArrayList(StrId) = .empty,
    term_start: std.ArrayList(u32) = .empty,
    term: std.ArrayList(u8) = .empty,
    bound_start: std.ArrayList(u32) = .empty,
    bound_param: std.ArrayList(pat.BoundParam) = .empty,
    bound_sense: std.ArrayList(pat.Sense) = .empty,
    bound_value: std.ArrayList(i64) = .empty,

    /// Frees every column.
    pub fn deinit(lib: *Library, gpa: Allocator) void {
        inline for (@typeInfo(Library).@"struct".field_names) |f| @field(lib, f).deinit(gpa);
    }

    /// The library row of deck pattern `row`, expanding it on first use:
    /// a variant per chain length from `lo` to `hi`, or the one variant.
    pub fn add(lib: *Library, gpa: Allocator, deck: *const Deck, strings: *const StrTable, row: u32) Allocator.Error!u32 {
        const t = &deck.patterns;
        assert(row < t.count());
        for (lib.source.items, 0..) |s, i| if (s == row) return @intCast(i);
        if (lib.variant_start.items.len == 0) {
            try lib.variant_start.append(gpa, 0);
            try lib.part_start.append(gpa, 0);
            try lib.degree_start.append(gpa, 0);
            try lib.model_start.append(gpa, 0);
            try lib.term_start.append(gpa, 0);
            try lib.bound_start.append(gpa, 0);
        }
        const nets = t.netsOf(row);
        const outer = t.outer.items[row];
        try lib.source.append(gpa, row);
        try lib.name.append(gpa, t.name.items[row]);
        try lib.pad.append(gpa, outerNamed(nets[0..outer], "pad"));
        try lib.power.append(gpa, outerNamed(nets[0..outer], "power"));
        try lib.ground.append(gpa, outerNamed(nets[0..outer], "ground"));
        const chain = t.chain.items[row];
        if (chain.hi == 0) {
            try lib.appendVariant(gpa, deck, strings, row, 0);
        } else for (chain.lo..@as(usize, chain.hi) + 1) |stages| try lib.appendVariant(gpa, deck, strings, row, @intCast(stages));
        try lib.variant_start.append(gpa, @intCast(lib.nets.items.len));
        assert(lib.variant_start.items.len == lib.source.items.len + 1);
        return @intCast(lib.source.items.len - 1);
    }

    /// Library pattern `pattern`'s variants, `[from, to)`.
    pub fn variantsOf(lib: *const Library, pattern: u32) [2]u32 {
        return .{ lib.variant_start.items[pattern], lib.variant_start.items[pattern + 1] };
    }

    /// Variant `variant`'s parts, `[from, to)`.
    pub fn partsOf(lib: *const Library, variant: u32) [2]u32 {
        return .{ lib.part_start.items[variant], lib.part_start.items[variant + 1] };
    }

    /// Part `part`'s terminals' variant nets.
    pub fn termsOf(lib: *const Library, part: u32) []const u8 {
        return lib.term.items[lib.term_start.items[part]..lib.term_start.items[part + 1]];
    }

    /// The models part `part` may be.
    pub fn modelsOf(lib: *const Library, part: u32) []const StrId {
        return lib.model.items[lib.model_start.items[part]..lib.model_start.items[part + 1]];
    }

    /// Part `part`'s bounds, `[from, to)`.
    pub fn boundsOf(lib: *const Library, part: u32) [2]u32 {
        return .{ lib.bound_start.items[part], lib.bound_start.items[part + 1] };
    }

    /// Variant `variant`'s pattern degree per net.
    pub fn degreesOf(lib: *const Library, variant: u32) []const u8 {
        return lib.degree.items[lib.degree_start.items[variant]..lib.degree_start.items[variant + 1]];
    }

    /// Appends the variant of deck pattern `row` with its chain `stages`
    /// long (0: no chain): outer nets, then the pattern's own nets
    /// outside the chain, then per stage its own nets and the links.
    fn appendVariant(lib: *Library, gpa: Allocator, deck: *const Deck, strings: *const StrTable, row: u32, stages: u8) Allocator.Error!void {
        const t = &deck.patterns;
        const nets = t.netsOf(row);
        const outer = t.outer.items[row];
        const from, const to = t.partsOf(row);
        const chain = t.chain.items[row];
        // Written net -> variant net for the parts outside the chain.
        var base: [pat.max_nets]u8 = @splat(no_net);
        var count: u8 = 0;
        for (0..nets.len) |k| if (k < outer or usedOutside(t, from, to, @intCast(k)) or k == chain.from or k == chain.to) {
            base[k] = count;
            count += 1;
        };
        // Outer and open nets are written first and used outside the chain
        // (the deck refuses an open chain-own net): they keep their numbers.
        const open = t.open.items[row];
        for (0..@as(usize, outer) + open) |k| assert(base[k] == k);
        for (from..to) |part| if (!t.part_in_chain.items[part]) try lib.appendPart(gpa, deck, strings, @intCast(part), &base);
        if (stages > 0) {
            const in = indexOf(nets, "in").?;
            const out = indexOf(nets, "out").?;
            var link = base[chain.from];
            for (0..stages) |s| {
                var local = base;
                for (0..nets.len) |k| if (base[k] == no_net and k != in and k != out) {
                    local[k] = count;
                    count += 1;
                };
                local[in] = link;
                if (s + 1 == stages) {
                    local[out] = base[chain.to];
                } else {
                    local[out] = count;
                    count += 1;
                    link = local[out];
                }
                for (from..to) |part| if (t.part_in_chain.items[part]) try lib.appendPart(gpa, deck, strings, @intCast(part), &local);
            }
        }
        // Every net is some part's terminal: at most max_expanded parts of
        // max_terminals each.
        assert(count <= pat.max_expanded * pat.max_terminals and count < no_net);
        try lib.nets.append(gpa, count);
        try lib.outer.append(gpa, outer);
        try lib.open.append(gpa, open);
        try lib.part_start.append(gpa, @intCast(lib.kind.items.len));
        // Degrees: every terminal but a MOS bulk, over this variant's parts.
        const first = lib.degree.items.len;
        try lib.degree.appendNTimes(gpa, 0, count);
        const p_from = lib.part_start.items[lib.part_start.items.len - 2];
        for (p_from..lib.kind.items.len) |part| for (lib.termsOf(@intCast(part)), 0..) |net, pos| {
            if (lib.kind.items[part] == .mos and pos == 3) continue;
            lib.degree.items[first + net] +|= 1;
        };
        try lib.degree_start.append(gpa, @intCast(lib.degree.items.len));
    }

    /// Appends written part `part` with its nets through `map`.
    fn appendPart(lib: *Library, gpa: Allocator, deck: *const Deck, strings: *const StrTable, part_row: u32, map: *const [pat.max_nets]u8) Allocator.Error!void {
        const t = &deck.patterns;
        const kind = t.part_kind.items[part_row];
        try lib.kind.append(gpa, kind);
        try lib.written.append(gpa, part_row);
        const glob = t.part_model.items[part_row];
        const rec = deck.devices;
        for (rec.kind, rec.model) |k, m| if (k == kind and globMatch(glob, strings.resolve(m))) {
            if (std.mem.indexOfScalar(StrId, lib.model.items[lib.model_start.items[lib.model_start.items.len - 1]..], m) == null) try lib.model.append(gpa, m);
        };
        try lib.model_start.append(gpa, @intCast(lib.model.items.len));
        for (t.termsOf(part_row)) |net| {
            assert(map[net] != no_net);
            try lib.term.append(gpa, map[net]);
        }
        try lib.term_start.append(gpa, @intCast(lib.term.items.len));
        const b_from, const b_to = t.boundsOf(part_row);
        try lib.bound_param.appendSlice(gpa, t.bound_param.items[b_from..b_to]);
        try lib.bound_sense.appendSlice(gpa, t.bound_sense.items[b_from..b_to]);
        try lib.bound_value.appendSlice(gpa, t.bound_value.items[b_from..b_to]);
        try lib.bound_start.append(gpa, @intCast(lib.bound_param.items.len));
    }
};

/// `text` matches `glob` whole: `*` any run of characters, `?` one.
pub fn globMatch(glob: []const u8, text: []const u8) bool {
    // Greedy with one backtrack point, the last `*`: linear in both.
    var g: usize = 0;
    var s: usize = 0;
    var star: ?usize = null;
    var mark: usize = 0;
    var steps: usize = 0;
    while (s < text.len) : (steps += 1) {
        assert(steps <= (glob.len + 1) * (text.len + 1));
        if (g < glob.len and (glob[g] == '?' or glob[g] == text[s])) {
            g += 1;
            s += 1;
        } else if (g < glob.len and glob[g] == '*') {
            star = g;
            mark = s;
            g += 1;
        } else if (star) |at| {
            g = at + 1;
            mark += 1;
            s = mark;
        } else return false;
    }
    while (g < glob.len and glob[g] == '*') g += 1;
    return g == glob.len;
}

// ---- private ----

fn outerNamed(outer: []const []const u8, name: []const u8) u8 {
    return indexOf(outer, name) orelse no_net;
}

fn indexOf(nets: []const []const u8, name: []const u8) ?u8 {
    for (nets, 0..) |n, k| if (std.mem.eql(u8, n, name)) return @intCast(k);
    return null;
}

/// Some part of `[from, to)` outside the chain names net `net`.
fn usedOutside(t: *const pat.Patterns, from: u32, to: u32, net: u8) bool {
    for (from..to) |part| if (!t.part_in_chain.items[part]) {
        if (std.mem.indexOfScalar(u8, t.termsOf(part), net) != null) return true;
    };
    return false;
}

// ---- tests ----

test "a glob matches a whole name, star a run and question mark one" {
    // Oracle: hand-worked cases, including a star that must give back.
    try std.testing.expect(globMatch("*", ""));
    try std.testing.expect(globMatch("*nfet*", "sg13_lv_nfet"));
    try std.testing.expect(globMatch("nfet_?v", "nfet_3v"));
    try std.testing.expect(!globMatch("nfet_?v", "nfet_33v"));
    try std.testing.expect(globMatch("a*b*c", "axxbyybzc"));
    try std.testing.expect(!globMatch("a*b", "axxbyyc"));
    try std.testing.expect(!globMatch("pfet", "pfet_x"));
}
