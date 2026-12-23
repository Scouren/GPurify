//! The word `subckt` on the shipped decks' `device` rows, held to the PDKs'
//! own model files: a row says it when the model is a subcircuit and takes
//! the sizes our card writes. A simulator drops, without a word, a size a
//! subcircuit does not declare and runs its default, so a row that would
//! lose one is left a plain card, which no simulator resolves. Built only
//! with `-Dcomparison-tests=true`; it fails, never skips, without the
//! checkouts.
//!
//! Contents: tests only.

const std = @import("std");
const Allocator = std.mem.Allocator;
const testing = std.testing;
const pins = @import("pins.zig");
const paths = @import("paths");
const io = testing.io;

/// A subcircuit's ports and the names its body lets a call set.
const Model = struct { ports: usize, takes: std.StringHashMapUnmanaged(void) };
const Models = std.StringHashMapUnmanaged(Model);

const Pdk = struct { deck: []const u8, checkout: []const u8, dir: []const u8, ext: []const u8, rows: usize };

/// Where each PDK's library is, and how many `device` rows its deck has.
const pdks = [_]Pdk{
    .{ .deck = "sky130", .checkout = "sky130_fd_pr", .dir = "", .ext = ".spice", .rows = 32 },
    .{ .deck = "ihp_sg13g2", .checkout = "ihp_open_pdk", .dir = "ihp-sg13g2/libs.tech/ngspice/models", .ext = ".lib", .rows = 17 },
    .{ .deck = "gf180mcu", .checkout = "gf180mcu_fd_pr", .dir = "models/ngspice", .ext = ".spice", .rows = 50 },
};

/// A subcircuit the PDK's own netlists call on a primitive card
/// (sky130_fd_sc_hd__conb_1.spice: `rI112 net33 X short`), which a `.model`
/// of the same name serves.
const called_plain = "short";

/// Resistors whose subcircuit has a body port that their row names no layer
/// for: a simulator refuses the call. A row that gains one leaves the list.
const bodiless = [_][]const u8{
    "sky130_fd_pr__res_high_po",        "sky130_fd_pr__res_xhigh_po",
    "sky130_fd_pr__res_generic_nd",     "sky130_fd_pr__res_generic_pd",
    "sky130_fd_pr__res_generic_nd__hv", "sky130_fd_pr__res_generic_pd__hv",
    "rsil",                             "rppd",
    "rhigh",
};

// ---- private ----

/// Every subcircuit of the library files `text` defines, by its name in
/// lower case: its ports, and what a call may set, the names its header and
/// its own `.param` lines define. Continued lines are joined, comments and
/// blank lines between them skipped.
fn modelsInto(a: Allocator, text: []const u8, out: *Models) !void {
    var lines = std.mem.splitScalar(u8, text, '\n');
    var whole: std.ArrayList(u8) = .empty;
    var open: ?*Model = null;
    while (true) {
        const line = std.mem.trim(u8, lines.next() orelse ".end", " \t\r");
        if (line.len == 0 or line[0] == '*') continue;
        if (line[0] == '+') {
            try whole.append(a, ' ');
            try whole.appendSlice(a, line[1..]);
            continue;
        }
        try statement(a, whole.items, &open, out);
        whole.clearRetainingCapacity();
        if (std.ascii.eqlIgnoreCase(line, ".end")) break;
        try whole.appendSlice(a, line);
    }
}

fn statement(a: Allocator, line: []const u8, open: *?*Model, out: *Models) !void {
    var words = std.mem.tokenizeAny(u8, line, " \t");
    const head = words.next() orelse return;
    if (std.ascii.eqlIgnoreCase(head, ".ends")) open.* = null;
    const header = std.ascii.eqlIgnoreCase(head, ".subckt");
    if (header) {
        const at = try out.getOrPut(a, try std.ascii.allocLowerString(a, words.next().?));
        if (!at.found_existing) at.value_ptr.* = .{ .ports = 0, .takes = .empty };
        // A second definition (a corner's, a mismatch library's) counts
        // its ports again and adds its names.
        at.value_ptr.ports = 0;
        open.* = at.value_ptr;
    } else if (!std.ascii.startsWithIgnoreCase(head, ".param")) return;
    const model = open.* orelse return;
    var rest = words.rest();
    if (header) {
        // The ports end at the first `name =`.
        const eq = std.mem.findScalar(u8, rest, '=');
        var ports = std.mem.tokenizeAny(u8, rest[0 .. eq orelse rest.len], " \t");
        while (ports.next()) |_| model.ports += 1;
        if (eq != null) model.ports -= 1;
    }
    while (std.mem.findScalar(u8, rest, '=')) |eq| : (rest = rest[eq + 1 ..]) {
        var before = std.mem.tokenizeAny(u8, rest[0..eq], " \t{}'()");
        var name: []const u8 = "";
        while (before.next()) |word| name = word;
        try model.takes.put(a, try std.ascii.allocLowerString(a, name), {});
    }
}

/// The sizes `src/check/topology/card.zig` writes that decide the device: a
/// MOS's `nf`, always 1 as drawn, is every model's default; a resistor's
/// `area` and `perim` repeat its `w` and `l`. Null: the card's terminal
/// order (collector, base, emitter) is not the library's.
fn sizesOf(kind: []const u8) ?[]const []const u8 {
    if (std.mem.eql(u8, kind, "mos")) return &.{ "w", "l", "as", "ad", "ps", "pd" };
    if (std.mem.eql(u8, kind, "resistor")) return &.{ "w", "l" };
    if (std.mem.eql(u8, kind, "capacitor")) return &.{ "area", "perim" };
    if (std.mem.eql(u8, kind, "diode")) return &.{ "area", "pj" };
    std.debug.assert(std.mem.eql(u8, kind, "bjt"));
    return null;
}

// ---- tests ----

test "a shipped deck's device row says subckt when the PDK's model is one and takes the card's sizes" {
    // Oracle: the PDKs' own model files, read here by a scan that knows
    // `.subckt`, `.param` and `.ends` and nothing of the decks: ngspice
    // calls a `.subckt` by an `X` card only, and drops a size it does not
    // declare.
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var wrong: usize = 0;
    var short_of_ports: std.ArrayList([]const u8) = .empty;
    for (pdks) |pdk| {
        const root = try pins.checkout(a, pdk.checkout);
        const dir = if (pdk.dir.len == 0) root else try pins.need(a, root, pdk.dir);
        var models: Models = .empty;
        const files = if (std.mem.eql(u8, pdk.ext, ".lib")) try pins.filesUnder(a, dir, ".lib") else try pins.filesUnder(a, dir, ".spice");
        for (files) |path| try modelsInto(a, try std.Io.Dir.cwd().readFileAlloc(io, path, a, .unlimited), &models);
        const deck = try std.Io.Dir.cwd().readFileAlloc(io, try std.fmt.allocPrint(a, "{s}/pdks/{s}.deck", .{ paths.root, pdk.deck }), a, .unlimited);
        var lines = std.mem.tokenizeScalar(u8, deck, '\n');
        var rows: usize = 0;
        while (lines.next()) |line| {
            if (!std.mem.startsWith(u8, line, "device ")) continue;
            rows += 1;
            var quoted = std.mem.splitScalar(u8, line, '"');
            var head = std.mem.tokenizeScalar(u8, quoted.next().?, ' ');
            _ = head.next();
            const kind = head.next().?;
            const model = quoted.next().?;
            const says = std.mem.endsWith(u8, line, " subckt");
            const want = called: {
                const m = models.get(try std.ascii.allocLowerString(a, model)) orelse break :called false;
                if (std.mem.eql(u8, model, called_plain)) break :called false;
                for (sizesOf(kind) orelse break :called false) |size| if (!m.takes.contains(size)) break :called false;
                const named = std.mem.count(u8, line[std.mem.findScalarLast(u8, line, '[').?..], ",") + 1;
                // A MOS row without a bulk still writes four nodes.
                const terminals = if (std.mem.eql(u8, kind, "mos")) @max(4, named) else named;
                if (m.ports != terminals) try short_of_ports.append(a, model);
                break :called true;
            };
            if (says == want) continue;
            wrong += 1;
            std.debug.print("pdks/{s}.deck: {s} {s} `subckt`, the PDK's library says otherwise\n", .{ pdk.deck, model, if (says) "says" else "does not say" });
        }
        try testing.expectEqual(pdk.rows, rows);
    }
    try testing.expectEqual(0, wrong);
    try testing.expectEqual(bodiless.len, short_of_ports.items.len);
    for (bodiless, short_of_ports.items) |x, got| try testing.expectEqualStrings(x, got);
}

test "the library scan reads ports and what a call may set" {
    // Oracle: by hand, the three ways the PDKs write a header: sizes on it,
    // on `+` lines past a comment, and in a `.param` of the body; a
    // model defined twice has the ports of its last header.
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var models: Models = .empty;
    try modelsInto(a,
        \\.param w=9
        \\.subckt A 1 2 3 w = 1 l='2*w'
        \\.ends A
        \\.SUBCKT b d g mult=1
        \\* a comment
        \\+ r_width=1u
        \\.params l=1 w={l * 2}
        \\.ends
        \\.param nf=1
        \\.subckt A 1 2 3 4 w = 1
        \\.ends A
        \\.subckt c PLUS MINUS
        \\.ends
        \\
    , &models);
    try testing.expectEqual(3, models.count());
    const want = [_]struct { []const u8, usize, []const []const u8 }{
        .{ "a", 4, &.{ "w", "l" } },
        .{ "b", 2, &.{ "mult", "r_width", "l", "w" } },
        .{ "c", 2, &.{} },
    };
    for (want) |x| {
        const m = models.get(x[0]).?;
        try testing.expectEqual(x[1], m.ports);
        try testing.expectEqual(x[2].len, m.takes.count());
        for (x[2]) |name| try testing.expect(m.takes.contains(name));
    }
}
