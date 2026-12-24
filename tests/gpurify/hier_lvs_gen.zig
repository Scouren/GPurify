//! Random transistor hierarchies for hierarchical LVS, drawn and written
//! as a reference from one description: leaf cells of one to three MOS
//! (series pairs strapped in met1), middle cells placing leaves (every
//! reflection and quarter turn, arrays, some placed so implants overlap),
//! and a top placing the middles, each parent wiring its children's pads
//! with collision-free routes (a met2 riser at each pad, a met1 track of
//! its own above everything). The reference states every cell as a
//! subcircuit, every net of a child a port, so the drawn layout and the
//! reference describe one circuit; a planted error changes one leaf's
//! drawing alone.
//!
//! Contents:
//! - the quarter-turn regression
//! - `pub const deck`, `pub const Spec = struct`, `pub const Planted = struct`
//! - `pub const Cell = struct`, `pub const Dev = struct`, `pub const Pad = struct`
//! - `pub const Design = struct`, `pub fn generate(arena: Allocator, spec: Spec) !Design`
//! - `pub fn layout(arena: Allocator, d: *const Design) ![]const u8`,
//!   `pub fn spice(arena: Allocator, d: *const Design) ![]const u8`

const std = @import("std");
const Allocator = std.mem.Allocator;
const testgen = @import("testgen");
const gds = testgen.gds;
const Rng = testgen.Rng;

/// Two MOS flavours on met1/met2 wiring, top labels on met2.
pub const deck =
    \\grid 1nm
    \\layer diff = gds(1, 0)
    \\layer poly = gds(2, 0)
    \\layer nsdm = gds(3, 0)
    \\layer psdm = gds(4, 0)
    \\layer cont = gds(8, 0)
    \\layer met1 = gds(10, 0)
    \\layer via1 = gds(11, 0)
    \\layer met2 = gds(12, 0)
    \\layer met2_label = gds(12, 5)
    \\layer diff_active = diff not poly
    \\layer gate = poly and diff
    \\layer gate_n = gate and nsdm
    \\layer gate_p = gate and psdm
    \\connect conductors [diff_active, poly, met1, met2]
    \\connect touch_within_layer
    \\connect via cont [diff_active, met1]
    \\connect via cont [poly, met1]
    \\connect via via1 [met1, met2]
    \\connect label met2_label names met2
    \\device mos gate_n model "nmos" terminals [poly, diff_active, diff_active]
    \\device mos gate_p model "pmos" terminals [poly, diff_active, diff_active]
    \\lvs tolerance default relative 2%
    \\
;

/// What to draw; one seed fixes every byte.
pub const Spec = struct {
    seed: u64,
    leaves: u32 = 2,
    middles: u32 = 2,
    /// Whether some placements overlap their neighbour's implant, so the
    /// extraction must expand them.
    overlaps: bool = true,
    /// Whether the top places a middle as an array.
    arrays: bool = true,
    planted: ?Planted = null,
};

/// One error drawn into leaf `leaf` only: its first transistor's width
/// (`width`) or flavour (`flavour`) differs from the reference's, or its
/// gate pad lacks the contact to its gate (`open`), so a parent's route
/// to that pad reaches no gate.
pub const Planted = struct { leaf: u32, what: enum { width, flavour, open } };

/// One drawn and described cell.
pub const Cell = struct {
    name: []const u8,
    rects: std.ArrayList(struct { u16, u16, [4]i32 }) = .empty,
    refs: std.ArrayList(gds.Placement) = .empty,
    texts: std.ArrayList(struct { u16, u16, i32, i32, []const u8 }) = .empty,
    /// The cell's own transistors: flavour, drawn width, nets g, s, d.
    devs: std.ArrayList(Dev) = .empty,
    /// Per placement element, children's ports in order, the local net
    /// each lands on (CSR by element, elements in placement order).
    conn: std.ArrayList(u32) = .empty,
    /// The child cell of each element, in the same order.
    elem_child: std.ArrayList(u32) = .empty,
    nets: u32 = 0,
    /// Net names; a labelled top net carries its label.
    names: std.ArrayList([]const u8) = .empty,
    /// Every pad the cell offers its parent, in its frame, on its net.
    pads: std.ArrayList(Pad) = .empty,
    /// Every met2 and via1 box in its frame, its children's placed.
    blocks: std.ArrayList([4]i64) = .empty,
    box: [4]i64 = .{ 0, 0, 0, 0 },
    /// The top's labels: the net (before routes join nets) each names.
    labels: std.ArrayList(struct { net: u32, name: []const u8 }) = .empty,
};

/// One transistor as drawn (`p`, `w`) and as the reference states it.
pub const Dev = struct { p: bool, w: i64, ref_w: i64, ref_p: bool, g: u32, s: u32, d: u32 };
/// A pad a parent may route to: where, on which net, and whether taken.
pub const Pad = struct { x: i64, y: i64, net: u32, used: bool };

/// Cells children first; the last is the top.
pub const Design = struct { cells: []Cell };

const diff_l = 1;
const poly_l = 2;
const nsdm_l = 3;
const psdm_l = 4;
const cont_l = 8;
const met1_l = 10;
const via1_l = 11;
const met2_l = 12;
const max_routes = 4;

/// Draws one random design (module doc).
pub fn generate(arena: Allocator, spec: Spec) !Design {
    var rng: Rng = .init(spec.seed);
    var cells: std.ArrayList(Cell) = .empty;
    for (0..spec.leaves) |i| try cells.append(arena, try leaf(arena, &rng, i, spec.planted));
    for (0..spec.middles) |i| {
        const name = try std.fmt.allocPrint(arena, "MID{d}", .{i});
        try cells.append(arena, try parent(arena, &rng, cells.items, 0, spec.leaves, name, spec.overlaps, true, 2 + @as(u32, @intCast(rng.below(2)))));
    }
    const kids_lo = spec.leaves;
    try cells.append(arena, try parent(arena, &rng, cells.items, kids_lo, kids_lo + spec.middles, "TOP", false, spec.arrays, 2));
    return .{ .cells = cells.items };
}

/// The design as GDSII bytes.
pub fn layout(arena: Allocator, d: *const Design) ![]const u8 {
    const structures = try arena.alloc(gds.Structure, d.cells.len);
    for (d.cells, structures) |*c, *s| s.* = .{ .name = c.name, .rects = c.rects.items, .refs = c.refs.items, .texts = c.texts.items };
    var bytes: std.ArrayList(u8) = .empty;
    try gds.writeLibrary(arena, structures, &bytes);
    return bytes.items;
}

/// The reference: every cell a subcircuit, ports all a child's nets in net
/// order, the top's ports its labelled nets.
pub fn spice(arena: Allocator, d: *const Design) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    try out.appendSlice(arena, "* hierarchical LVS generator\n");
    for (d.cells, 0..) |*c, ci| {
        const top = ci == d.cells.len - 1;
        try out.print(arena, ".subckt {s}", .{c.name});
        for (0..c.nets) |n| if (!top or std.mem.startsWith(u8, c.names.items[n], "R")) try out.print(arena, " {s}", .{c.names.items[n]});
        try out.append(arena, '\n');
        for (c.devs.items, 0..) |dev, k| {
            const model = if (dev.ref_p) "pmos" else "nmos";
            try out.print(arena, "M{d} {s} {s} {s} {s} {s} w={d}n l=150n\n", .{ k, c.names.items[dev.d], c.names.items[dev.g], c.names.items[dev.s], c.names.items[dev.s], model, dev.ref_w });
        }
        var at: usize = 0;
        for (c.elem_child.items, 0..) |child, e| {
            try out.print(arena, "X{d}", .{e});
            for (0..d.cells[child].nets) |_| {
                try out.print(arena, " {s}", .{c.names.items[c.conn.items[at]]});
                at += 1;
            }
            try out.print(arena, " {s}\n", .{d.cells[child].name});
        }
        try out.appendSlice(arena, ".ends\n");
    }
    return out.items;
}

// ---- private ----

fn leaf(arena: Allocator, rng: *Rng, index: usize, planted: ?Planted) !Cell {
    var c: Cell = .{ .name = try std.fmt.allocPrint(arena, "LEAF{d}", .{index}) };
    const count: u32 = 1 + @as(u32, @intCast(rng.below(3)));
    for (0..count) |i| {
        const x0: i64 = @as(i64, @intCast(i)) * 1500;
        const p = rng.below(2) == 1;
        const w: i64 = if (rng.below(2) == 1) 500 else 700;
        // A series strap joins this drain to the next source.
        const strapped = i > 0 and rng.below(2) == 1;
        const s = if (strapped) c.devs.items[i - 1].d else newNet(&c);
        const g = newNet(&c);
        const dn = newNet(&c);
        var dev: Dev = .{ .p = p, .w = w, .ref_w = w, .ref_p = p, .g = g, .s = s, .d = dn };
        if (planted) |pl| if (pl.leaf == index and i == 0) switch (pl.what) {
            .width => dev.w = w + 200,
            .flavour => dev.p = !p,
            .open => {},
        };
        const open = if (planted) |pl| pl.leaf == index and i == 0 and pl.what == .open else false;
        try c.devs.append(arena, dev);
        try rect(arena, &c, diff_l, .{ x0, 0, x0 + 1000, dev.w });
        try rect(arena, &c, if (dev.p) psdm_l else nsdm_l, .{ x0 - 100, -100, x0 + 1100, dev.w + 100 });
        try rect(arena, &c, poly_l, .{ x0 + 425, -200, x0 + 575, 1100 });
        try rect(arena, &c, poly_l, .{ x0 + 400, 900, x0 + 600, 1100 });
        const mid = @divTrunc(dev.w, 2);
        for ([_][3]i64{ .{ x0 + 150, mid, s }, .{ x0 + 850, mid, dn }, .{ x0 + 500, 1000, g } }, 0..) |pad, at| {
            if (!(open and at == 2)) try rect(arena, &c, cont_l, .{ pad[0] - 50, pad[1] - 50, pad[0] + 50, pad[1] + 50 });
            try rect(arena, &c, met1_l, .{ pad[0] - 100, pad[1] - 100, pad[0] + 100, pad[1] + 100 });
            try c.pads.append(arena, .{ .x = pad[0], .y = pad[1], .net = @intCast(pad[2]), .used = false });
        }
        // High enough to reach the drain pad of a gate planted wider.
        if (strapped) try rect(arena, &c, met1_l, .{ x0 - 650, 200, x0 + 150, 400 });
    }
    c.box = .{ -200, -200, @as(i64, count - 1) * 1500 + 1200, 1200 };
    for (0..c.nets) |n| try c.names.append(arena, try std.fmt.allocPrint(arena, "n{d}", .{n}));
    return c;
}

fn newNet(c: *Cell) u32 {
    c.nets += 1;
    return c.nets - 1;
}

fn rect(arena: Allocator, c: *Cell, layer: u16, b: [4]i64) !void {
    try c.rects.append(arena, .{ layer, 0, .{ @intCast(b[0]), @intCast(b[1]), @intCast(b[2]), @intCast(b[3]) } });
    if (layer == met2_l or layer == via1_l) try c.blocks.append(arena, b);
}

/// `p` turned by a GDSII orientation: reflected about x, then quarter turns.
fn orient(reflect: bool, q: u2, p: [2]i64) [2]i64 {
    var v: [2]i64 = .{ p[0], if (reflect) -p[1] else p[1] };
    // A copy first: `v = .{ -v[1], v[0] }` writes v[0] before reading it.
    for (0..q) |_| {
        const was = v;
        v = .{ -was[1], was[0] };
    }
    return v;
}

fn orientBox(reflect: bool, q: u2, b: [4]i64) [4]i64 {
    const a = orient(reflect, q, .{ b[0], b[1] });
    const c = orient(reflect, q, .{ b[2], b[3] });
    return .{ @min(a[0], c[0]), @min(a[1], c[1]), @max(a[0], c[0]), @max(a[1], c[1]) };
}

/// A parent of children `lo..hi` of `cells`: `count` placements in a row
/// of slots, one an array when `arrays`, then routes.
fn parent(arena: Allocator, rng: *Rng, cells: []const Cell, lo: usize, hi: usize, name: []const u8, overlaps: bool, arrays: bool, count: u32) !Cell {
    var c: Cell = .{ .name = name };
    var union_find: std.ArrayList(u32) = .empty;
    var x: i64 = 0;
    var box: [4]i64 = .{ 0, 0, 0, 0 };
    for (0..count) |i| {
        // Every child placed at least once: the layout has one root.
        const child: u32 = @intCast(if (i < hi - lo) lo + i else lo + rng.below(hi - lo));
        const k = &cells[child];
        const reflect = rng.below(2) == 1;
        const q: u2 = @intCast(rng.below(4));
        const b = orientBox(reflect, q, k.box);
        const w = b[2] - b[0];
        const h = b[3] - b[1];
        const array = arrays and i == 0;
        const cols: u16 = if (array) 2 else 1;
        // Abutting implants overlap: the extraction must expand the array.
        const gap: i64 = if (overlaps and rng.below(3) == 0) -300 else 800;
        const step: [2]i32 = .{ @intCast(w + gap), 0 };
        const at: [2]i64 = .{ x - b[0], -b[1] };
        try c.refs.append(arena, .{ .cell = k.name, .reflect = reflect, .quarter_turns = q, .at = .{ @intCast(at[0]), @intCast(at[1]) }, .array = if (array) .{ .cols = cols, .rows = 1, .col_step = step, .row_step = .{ 0, 0 } } else null });
        for (0..cols) |col| {
            const dx = at[0] + @as(i64, @intCast(col)) * step[0];
            try c.elem_child.append(arena, child);
            const base: u32 = @intCast(union_find.items.len);
            for (0..k.nets) |n| {
                try union_find.append(arena, base + @as(u32, @intCast(n)));
                try c.conn.append(arena, base + @as(u32, @intCast(n)));
            }
            for (k.pads.items) |pad| {
                const v = orient(reflect, q, .{ pad.x, pad.y });
                try c.pads.append(arena, .{ .x = v[0] + dx, .y = v[1] + at[1], .net = base + pad.net, .used = pad.used });
            }
            for (k.blocks.items) |blk| {
                const ob = orientBox(reflect, q, blk);
                try c.blocks.append(arena, .{ ob[0] + dx, ob[1] + at[1], ob[2] + dx, ob[3] + at[1] });
            }
        }
        x += @as(i64, cols) * (w + gap);
        box = .{ @min(box[0], x - w - gap), @min(box[1], 0), @max(box[2], x), @max(box[3], h) };
    }
    try routes(arena, rng, &c, &union_find, box, name.len == 3 and std.mem.eql(u8, name, "TOP"));
    // Dense local nets, in first-seen order of the ports.
    const dense = try arena.alloc(u32, union_find.items.len);
    @memset(dense, std.math.maxInt(u32));
    for (c.conn.items) |*n| {
        const r = find(union_find.items, n.*);
        if (dense[r] == std.math.maxInt(u32)) {
            dense[r] = c.nets;
            c.nets += 1;
        }
        n.* = dense[r];
    }
    for (c.pads.items) |*p| p.net = dense[find(union_find.items, p.net)];
    for (0..c.nets) |n| try c.names.append(arena, try std.fmt.allocPrint(arena, "n{d}", .{n}));
    for (c.labels.items) |l| c.names.items[dense[find(union_find.items, l.net)]] = l.name;
    c.box = .{ box[0] - 100, box[1] - 100, box[2] + 100, box[3] + 600 + 400 * max_routes };
    return c;
}

/// Up to `max_routes` routes, each joining two unused pads: a via1 and a
/// met2 riser at each, a met1 track of its own above `box`. A route whose
/// risers would touch a met2 or via1 already drawn, or that would join two
/// labelled nets, is not drawn. On the top, each route's net, unless it
/// has one already, gets a label on its first riser.
fn routes(arena: Allocator, rng: *Rng, c: *Cell, uf: *std.ArrayList(u32), box: [4]i64, top: bool) !void {
    const want = 2 + rng.below(max_routes - 1);
    var labelled: std.ArrayList(u32) = .empty;
    var made: u32 = 0;
    var tries: u32 = 0;
    while (made < want and tries < 400) : (tries += 1) {
        const pads = c.pads.items;
        const ia = rng.below(pads.len);
        const ib = rng.below(pads.len);
        const a = pads[ia];
        const b = pads[ib];
        if (a.used or b.used or find(uf.items, a.net) == find(uf.items, b.net)) continue;
        const y = box[3] + 500 + 400 * @as(i64, made);
        const risers = [_][4]i64{ .{ a.x - 50, a.y - 50, a.x + 50, y + 50 }, .{ b.x - 50, b.y - 50, b.x + 50, y + 50 } };
        const clear = for (risers) |r| {
            if (for (c.blocks.items) |blk| (if (touch(r, blk)) break true) else false) break false;
        } else !touch(risers[0], risers[1]);
        if (!clear) continue;
        const ra = find(uf.items, a.net);
        const rb = find(uf.items, b.net);
        var la = false;
        var lb = false;
        for (labelled.items) |l| {
            la = la or find(uf.items, l) == ra;
            lb = lb or find(uf.items, l) == rb;
        }
        if (la and lb) continue;
        for ([_][2]i64{ .{ a.x, a.y }, .{ b.x, b.y }, .{ a.x, y }, .{ b.x, y } }) |v| try rect(arena, c, via1_l, .{ v[0] - 50, v[1] - 50, v[0] + 50, v[1] + 50 });
        for (risers) |r| try rect(arena, c, met2_l, r);
        try rect(arena, c, met1_l, .{ @min(a.x, b.x) - 50, y - 50, @max(a.x, b.x) + 50, y + 50 });
        pads[ia].used = true;
        pads[ib].used = true;
        uf.items[@max(ra, rb)] = @min(ra, rb);
        const root = @min(ra, rb);
        if (top and !la and !lb) {
            const name = try std.fmt.allocPrint(arena, "R{d}", .{made});
            try c.texts.append(arena, .{ met2_l, 5, @intCast(a.x), @intCast(@divTrunc(a.y + y, 2)), name });
            try c.labels.append(arena, .{ .net = a.net, .name = name });
        }
        if (top) try labelled.append(arena, root);
        made += 1;
    }
}

fn touch(a: [4]i64, b: [4]i64) bool {
    return a[0] <= b[2] and b[0] <= a[2] and a[1] <= b[3] and b[1] <= a[3];
}

fn find(root: []u32, n: u32) u32 {
    var at = n;
    while (root[at] != at) at = root[at];
    return at;
}

// ---- tests ----

test "a quarter turn moves (x, y) to (-y, x), and four come back" {
    // Oracle: the rotation matrix [[0, -1], [1, 0]] worked by hand, and
    // the reflection about x before it (GDSII's order). A turn that wrote
    // x before reading it put every pad of a turned placement on the
    // diagonal, and the reference no longer described the layout.
    try std.testing.expectEqual([2]i64{ -2, 1 }, orient(false, 1, .{ 1, 2 }));
    try std.testing.expectEqual([2]i64{ -1, -2 }, orient(false, 2, .{ 1, 2 }));
    try std.testing.expectEqual([2]i64{ 2, 1 }, orient(true, 1, .{ 1, 2 }));
    var v: [2]i64 = .{ 3, -7 };
    for (0..4) |_| v = orient(false, 1, v);
    try std.testing.expectEqual([2]i64{ 3, -7 }, v);
    try std.testing.expectEqual([4]i64{ -1100, -100, 600, 1000 }, orientBox(false, 1, .{ -100, -600, 1000, 1100 }));
}
