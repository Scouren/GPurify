//! The deck dump (`gpurify deck`) against the query layer: every shipped
//! deck dumps, and each value in its `answers` reads back, through a JSON
//! parse, as the value the query function returns when called again here.
//! No Rust source: the dump is new in the Zig port.

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const Value = std.json.Value;
const geom = @import("geom");
const LayerId = geom.LayerId;
const check = @import("check");
const query = check.deck.query;
const CompiledDeck = check.deck.CompiledDeck;
const gpurify = @import("gpurify");

// ---- private ----

fn layerAnswers(arena: Allocator, cd: *const CompiledDeck, strings: *const geom.StrTable, entries: []const Value) !void {
    try testing.expectEqual(cd.deck.layers.len(), entries.len);
    for (entries, 0..) |entry, i| {
        const e = entry.object;
        const l: LayerId = @fromBackingInt(@as(u16, @intCast(i)));
        try expectInt(e.get("layer").?, @as(?u16, @intCast(i)));
        try expectInt(e.get("min_width_nm").?, query.minWidth(cd, l));
        try expectInt(e.get("min_area_nm2").?, query.minArea(cd, l));
        try expectInt(e.get("min_enclosed_area_nm2").?, query.minEnclosedArea(cd, l));
        try expectInt(e.get("min_step_nm").?, query.minStep(cd, l));
        try expectFloat(e.get("max_aspect_ratio").?, query.maxAspectRatio(cd, l));
        try expectInt(e.get("max_total_area_nm2").?, query.maxTotalArea(cd, l));
        try expectInts(e.get("allowed_widths_nm").?, query.allowedWidths(cd, l));
        try expectInt(e.get("allowed_widths_from_nm").?, query.allowedWidthsFrom(cd, l));
        if (query.cutClasses(cd, l)) |classes| {
            const got = e.get("cut_classes_nm").?.array.items;
            try testing.expectEqual(classes.len, got.len);
            for (classes, got) |c, g| try expectInts(g, @as(?[]const i64, &c));
        } else try testing.expect(e.get("cut_classes_nm").? == .null);
        // The documented queries: two min-width shapes with no run, and two
        // shapes as wide as a coordinate reaches, running as far, on line ends.
        const narrow = query.minWidth(cd, l) orelse 0;
        const far: geom.Dbu = geom.max_abs_dbu;
        const spacing = e.get("spacing_nm").?.object;
        try expectInt(spacing.get("min_width").?, query.requiredSpacing(cd, l, .{ .width_a = narrow, .width_b = narrow, .run_length = 0 }));
        try expectInt(spacing.get("strictest").?, query.requiredSpacing(cd, l, .{ .width_a = far, .width_b = far, .run_length = far, .end_of_line = 0 }));
        try expectInt(e.get("cut_spacing_nm").?, query.cutSpacing(cd, l, false));
        try expectInt(e.get("cut_spacing_center_nm").?, query.cutSpacing(cd, l, true));
        try expectInt(e.get("max_via_stack").?, query.maxViaStack(cd, l));
        for (e.get("via_array_spacing").?.array.items) |v| {
            const cuts: u32 = @intCast(v.object.get("cuts").?.integer);
            try expectInt(v.object.get("spacing_nm").?, query.viaArraySpacing(cd, l, cuts));
        }
        if (query.cutClassSpacing(cd, l)) |t| {
            const got = e.get("cut_class_spacing").?.object;
            try expectInts(got.get("short_nm").?, @as(?[]const i64, t.short));
            try expectInts(got.get("long_nm").?, @as(?[]const i64, t.long));
            try expectInts(got.get("space_nm").?, @as(?[]const i64, t.space));
        } else try testing.expect(e.get("cut_class_spacing").? == .null);
        try listAnswers(arena, cd, strings, l, e);
    }
}

fn listAnswers(arena: Allocator, cd: *const CompiledDeck, strings: *const geom.StrTable, l: LayerId, e: std.json.ObjectMap) !void {
    var density: std.ArrayList(query.DensityLimit) = .empty;
    try query.densityInto(arena, cd, l, &density);
    const got_density = e.get("density").?.array.items;
    try testing.expectEqual(density.items.len, got_density.len);
    for (density.items, got_density) |want, got| {
        const g = got.object;
        try testing.expectEqualStrings(strings.resolve(want.rule), g.get("rule").?.string);
        try expectInts(g.get("window_nm").?, if (want.window) |win| @as(?[]const i64, &win) else null);
        try testing.expectEqualStrings(@tagName(want.edge), g.get("edge").?.string);
        try expectFloat(g.get("limit").?, want.limit);
        try testing.expectEqualStrings(@tagName(want.sense), g.get("sense").?.string);
    }
    var antenna: std.ArrayList(query.AntennaLimit) = .empty;
    try query.antennaInto(arena, cd, l, &antenna);
    const got_antenna = e.get("antenna").?.array.items;
    try testing.expectEqual(antenna.items.len, got_antenna.len);
    for (antenna.items, got_antenna) |want, got| {
        const g = got.object;
        try testing.expectEqualStrings(strings.resolve(want.rule), g.get("rule").?.string);
        try expectInt(g.get("gate").?, @as(?u16, @backingInt(want.gate)));
        try expectFloat(g.get("max_ratio").?, want.max_ratio);
        try expectInt(g.get("sidewall_nm").?, switch (want.measure) {
            .area => @as(?geom.Dbu, null),
            .sidewall => |h| h,
        });
        try expectInt(g.get("diode").?, if (want.diode) |d| @as(?u16, @backingInt(d)) else null);
    }
    var em: std.ArrayList(query.EmLimit) = .empty;
    try query.emLimitInto(arena, cd, l, &em);
    const got_em = e.get("em").?.array.items;
    try testing.expectEqual(em.items.len, got_em.len);
    for (em.items, got_em) |want, got| {
        const g = got.object;
        try testing.expectEqualStrings(strings.resolve(want.rule), g.get("rule").?.string);
        try expectFloat(g.get("max_density_a_per_m").?, want.max_density.raw);
        try expectFloat(g.get("max_current_per_cut_ua").?, want.max_current_per_cut.raw);
    }
}

/// Every enclosure-kind rule's (inner, outer) has an `enclosures` entry and
/// every entry is some rule's; each pair's values are the query's.
fn pairAnswers(cd: *const CompiledDeck, rules: []const Value, answers: std.json.ObjectMap) !void {
    const enclosures = answers.get("enclosures").?.array.items;
    const enclosure_kinds = [_][]const u8{ "min_enclosure", "asymmetric_enclosure", "adjacent_enclosure", "noncoincident_enclosure", "max_enclosure", "full_width" };
    var named: usize = 0;
    for (rules) |rule| {
        const kind = rule.object.get("kind").?.string;
        const is_enclosure = for (enclosure_kinds) |k| (if (std.mem.eql(u8, k, kind)) break true) else false;
        if (!is_enclosure) continue;
        named += 1;
        const layers = rule.object.get("layers").?.array.items;
        const found = for (enclosures) |p| {
            if (p.object.get("outer").?.integer == layers[0].integer and p.object.get("inner").?.integer == layers[1].integer) break true;
        } else false;
        try testing.expect(found);
    }
    // A rule on a region of a layer also names the layer (region.zig).
    for (rules) |rule| {
        const layers = rule.object.get("layers").?.array.items;
        const kind = rule.object.get("kind").?.string;
        const is_enclosure = for (enclosure_kinds) |k| (if (std.mem.eql(u8, k, kind)) break true) else false;
        if (!is_enclosure) continue;
        const whole = check.deck.region.wholeOf(cd, layerOf(layers[1])) orelse continue;
        named += 1;
        const found = for (enclosures) |p| {
            if (p.object.get("outer").?.integer == layers[0].integer and p.object.get("inner").?.integer == @backingInt(whole)) break true;
        } else false;
        try testing.expect(found);
    }
    try testing.expect(enclosures.len <= named);
    for (enclosures) |p| {
        const o = p.object;
        const e = query.enclosure(cd, layerOf(o.get("inner").?), layerOf(o.get("outer").?));
        try expectInt(o.get("all_sides_nm").?, e.all_sides);
        try expectInt(o.get("opposite_nm").?, e.opposite);
        try expectInt(o.get("noncoincident_nm").?, e.noncoincident);
        try expectInt(o.get("at_most_nm").?, e.at_most);
        try testing.expectEqual(e.full_width, o.get("full_width").?.bool);
    }
    for (answers.get("projection_spacing").?.array.items) |p| {
        const o = p.object;
        try expectInt(o.get("spacing_nm").?, query.projectionSpacing(cd, layerOf(o.get("a").?), layerOf(o.get("b").?)));
    }
    for (answers.get("contains").?.array.items) |p| {
        const o = p.object;
        const bounds = query.contains(cd, layerOf(o.get("outer").?), layerOf(o.get("inner").?)).?;
        try expectInt(o.get("min").?, @as(?u32, bounds[0]));
        try expectInt(o.get("max").?, if (bounds[1] == std.math.maxInt(u32)) null else @as(?u32, bounds[1]));
    }
    for (answers.get("minimum_cuts").?.array.items) |p| {
        const o = p.object;
        const width: geom.Dbu = o.get("wire_width_nm").?.integer;
        try expectInt(o.get("cuts").?, query.minimumCuts(cd, layerOf(o.get("cut").?), layerOf(o.get("wide").?), width));
    }
}

/// Every device row's model has a `models` entry, whose values are the query's.
fn modelAnswers(cd: *const CompiledDeck, strings: *const geom.StrTable, devices: []const Value, models: []const Value) !void {
    for (devices) |d| {
        const model = d.object.get("model").?.string;
        const found = for (models) |m| (if (std.mem.eql(u8, m.object.get("model").?.string, model)) break true) else false;
        try testing.expect(found);
    }
    for (models) |m| {
        const o = m.object;
        const id = strings.get(o.get("model").?.string).?;
        const fet = query.fetLimits(cd, id);
        try expectFloat(o.get("gate_oxide_mv").?, if (fet.gate_oxide) |v| v.raw else null);
        try expectFloat(o.get("drain_source_mv").?, if (fet.drain_source) |v| v.raw else null);
        if (query.matching(cd, id)) |want| {
            const got = o.get("matching").?.object;
            try expectFloat(got.get("avt_v_m").?, want.avt);
            try expectFloat(got.get("abeta_m").?, want.abeta);
            try expectFloat(got.get("ar_m").?, want.ar);
            try expectFloat(got.get("svt_v_per_m").?, want.svt);
            try expectFloat(got.get("ka_m").?, want.ka);
        } else try testing.expect(o.get("matching").? == .null);
    }
}

fn layerOf(v: Value) LayerId {
    return @fromBackingInt(@as(u16, @intCast(v.integer)));
}

fn expectInt(got: Value, want: anytype) !void {
    if (want) |x| {
        try testing.expect(got == .integer);
        try testing.expectEqual(@as(i128, x), @as(i128, got.integer));
    } else try testing.expect(got == .null);
}

fn expectFloat(got: Value, want: ?f64) !void {
    const x = want orelse return testing.expect(got == .null);
    const g: f64 = switch (got) {
        .float => |f| f,
        .integer => |n| @floatFromInt(n),
        else => return error.TestUnexpectedResult,
    };
    try testing.expectEqual(x, g);
}

fn expectInts(got: Value, want: ?[]const i64) !void {
    const w = want orelse return testing.expect(got == .null);
    try testing.expect(got == .array);
    try testing.expectEqual(w.len, got.array.items.len);
    for (w, got.array.items) |a, b| try testing.expectEqual(a, b.integer);
}

test "every answer in each shipped deck's dump is its query's return value" {
    // Oracle: the query layer (check/deck/query.zig), called again per value
    // and compared with the dump's value after a JSON round trip; the pairs
    // the dump answers for are checked against the dump's own rule rows,
    // and the two spacing queries are rebuilt from their documentation.
    for (gpurify.pdks.all) |pdk| {
        var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
        defer arena_state.deinit();
        const arena = arena_state.allocator();
        var strings: geom.StrTable = .empty;
        var diag: check.deck.compile.Diag = .{};
        const cd = try check.deck.compile.compile(arena, arena, pdk.text, .{ .dbu_per_um = 1000 }, &strings, &diag);
        var out: std.Io.Writer.Allocating = .init(arena);
        try gpurify.@"export".deck.writeDeck(&out.writer, arena, &cd, &strings, pdk.name);
        const root = try std.json.parseFromSliceLeaky(Value, arena, out.written(), .{});
        const answers = root.object.get("answers").?.object;
        try layerAnswers(arena, &cd, &strings, answers.get("layers").?.array.items);
        try pairAnswers(&cd, root.object.get("rules").?.array.items, answers);
        try modelAnswers(&cd, &strings, root.object.get("devices").?.array.items, answers.get("models").?.array.items);
    }
}

test "a shipped layer names every rule on it that its answers leave out" {
    // Oracle: the dump's own `layers` and `rules`, walked here as a reader
    // would: a rule reaches a layer it lists or one its layers are derived
    // from. An unanswered rule reaches the layer, and one that reaches it is
    // unanswered unless it is written on the layer itself, or on shapes
    // picked from it (`layer not M` and its like, one after another). For gf180mcu the
    // lists of contact and via1 are read by hand from the deck, and CO.2b,
    // Vn.2b and CO.6a, whose numbers sit on derived layers, are named.
    const contact_left = "SB.4 CO.1 CO.1.corner CO.1.edge CO.3 CO.4 CO.7 CO.8 PRES.7 LRES.7 HRES.7 HRES.8 SB.8 CO.10 CO.11 CO.5a CO.5b " ++
        "S.CO.3_LV S.CO.4_LV S.CO.6_ii_LV S.CO.6_ii_LV.v S.CO.4_MV O.SB.4 O.CO.7 MSLOT1.8 MSLOT1.1 EF.12 EF.12.on EF.13 EF.13.on EF.15 MDN.15b MDP.16b CO.2b CO.9 CO.6a CO.6b CO.6b.v CO.2a.corner " ++
        "LVESD.8b LVESD.8c LVESD.13a LVESD.13b COLVESD.7 COLVESD.7a HVNESD.8b HVNESD.8c HVNESD.13a HVNESD.13b COHVNESD.7 COHVNESD.7a " ++
        "HVPESD.8b HVPESD.8c HVPESD.13a HVPESD.13b COHVPESD.7 COHVPESD.7a";
    for (gpurify.pdks.all) |pdk| {
        var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
        defer arena_state.deinit();
        const arena = arena_state.allocator();
        var strings: geom.StrTable = .empty;
        var diag: check.deck.compile.Diag = .{};
        const cd = try check.deck.compile.compile(arena, arena, pdk.text, .{ .dbu_per_um = 1000 }, &strings, &diag);
        var out: std.Io.Writer.Allocating = .init(arena);
        try gpurify.@"export".deck.writeDeck(&out.writer, arena, &cd, &strings, pdk.name);
        const root = (try std.json.parseFromSliceLeaky(Value, arena, out.written(), .{})).object;
        const layers = root.get("layers").?.array.items;
        const entries = root.get("answers").?.object.get("layers").?.array.items;
        // Per layer, the layers it is made from, itself among them.
        const under = try arena.alloc(std.bit_set.Dynamic, layers.len);
        // Per layer, those it is picked from alone, itself among them.
        const picked = try arena.alloc(std.bit_set.Dynamic, layers.len);
        for (picked, 0..) |*set, i| {
            set.* = try .initEmpty(arena, layers.len);
            set.set(i);
        }
        for (under, layers, 0..) |*set, l, i| {
            set.* = try .initEmpty(arena, layers.len);
            set.set(i);
            const op = (l.object.get("derived") orelse continue).object;
            const name = op.get("op").?.string;
            if (std.mem.eql(u8, name, "extent") or std.mem.eql(u8, name, "placements")) continue;
            const picks = for ([_][]const u8{ "not", "and", "inside", "outside", "interacting", "not_interacting", "overlapping", "squares" }) |pick| {
                if (std.mem.eql(u8, name, pick)) break true;
            } else false;
            for (op.get("operands").?.array.items) |o| {
                set.setUnion(under[@intCast(o.integer)]);
                if (picks) picked[i].setUnion(picked[@intCast(o.integer)]);
            }
        }
        var named: usize = 0;
        for (entries, 0..) |entry, i| {
            const left = entry.object.get("unanswered").?.array.items;
            var at: usize = 0;
            for (root.get("rules").?.array.items) |rule| {
                const id = rule.object.get("id").?.string;
                var reaches = false;
                var on = false;
                for (rule.object.get("layers").?.array.items) |l| {
                    reaches = reaches or under[@intCast(l.integer)].isSet(i);
                    on = on or picked[@intCast(l.integer)].isSet(i);
                }
                const is_left = at < left.len and std.mem.eql(u8, left[at].string, id);
                at += @intFromBool(is_left);
                if (is_left != reaches and !(reaches and on)) {
                    std.debug.print("{s}: {s} on {s}: unanswered {}, reaches {}\n", .{ pdk.name, id, layers[i].object.get("name").?.string, is_left, reaches });
                    return error.TestUnexpectedResult;
                }
            }
            try testing.expectEqual(left.len, at);
            named += at;
        }
        try testing.expect(named > 0);
        if (!std.mem.eql(u8, pdk.name, "gf180mcu")) continue;
        for ([_]struct { []const u8, []const u8 }{
            .{ "contact", contact_left },
            .{ "via1", "V1.1 V1.1.corner V1.1.edge V1.3a MSLOT2.8 MSLOT1.1 MSLOT1.7 MSLOT2.1 V1.3c V1.4b V1.2b V1.3d V1.3d.v V1.4c V1.4c.v V1.2a.corner" },
        }) |want| {
            const left = entries[@backingInt(cd.deck.layers.id(&strings, want[0]).?)].object.get("unanswered").?.array.items;
            var ids = std.mem.tokenizeScalar(u8, want[1], ' ');
            for (left) |id| try testing.expectEqualStrings(ids.next() orelse "", id.string);
            try testing.expectEqual(null, ids.next());
        }
        for ([_][2][]const u8{ .{ "via2", "V2.2b" }, .{ "via3", "V3.2b" }, .{ "via4", "V4.2b" }, .{ "via5", "V5.2b" }, .{ "metal1", "CO.6a" } }) |want| {
            const left = entries[@backingInt(cd.deck.layers.id(&strings, want[0]).?)].object.get("unanswered").?.array.items;
            const held = for (left) |id| {
                if (std.mem.eql(u8, id.string, want[1])) break true;
            } else false;
            try testing.expect(held);
        }
    }
}

test "a dump is the same bytes every time" {
    // Oracle: determinism (the same inputs give the same bytes): two compiles
    // of one deck into fresh tables dump identically.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var dumps: [2][]const u8 = undefined;
    for (&dumps) |*d| {
        var strings: geom.StrTable = .empty;
        var diag: check.deck.compile.Diag = .{};
        const cd = try check.deck.compile.compile(arena, arena, gpurify.pdks.sky130, .{ .dbu_per_um = 1000 }, &strings, &diag);
        var out: std.Io.Writer.Allocating = .init(arena);
        try gpurify.@"export".deck.writeDeck(&out.writer, arena, &cd, &strings, "sky130");
        d.* = out.written();
    }
    try testing.expectEqualStrings(dumps[0], dumps[1]);
}

test "a derived layer's operation and lengths are in the dump" {
    // Oracle: the dump's documented form (src/gpurify/export/deck/root.zig),
    // each layer's entry written out by hand from the deck's own text: a
    // gap of one layer reads one operand, one between two reads both, and
    // the strict bound is the length the deck states.
    const text =
        \\grid 1nm
        \\layer m = gds(1, 0)
        \\layer v = gds(2, 0)
        \\layer near = m.gaps(< 40nm)
        \\layer near_v = m.gaps(v, < 45nm)
        \\layer grown = m.sized(3nm, 4nm)
        \\layer ringed = m.with_holes(>= 1, < 4)
        \\
    ;
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var strings: geom.StrTable = .empty;
    var diag: check.deck.compile.Diag = .{};
    const cd = try check.deck.compile.compile(arena, arena, text, .{ .dbu_per_um = 1000 }, &strings, &diag);
    var out: std.Io.Writer.Allocating = .init(arena);
    try gpurify.@"export".deck.writeDeck(&out.writer, arena, &cd, &strings, "ops");
    for ([_][]const u8{
        \\{"id":2,"name":"near","derived":{"op":"gaps","operands":[0],"below_nm":40}}
        ,
        \\{"id":3,"name":"near_v","derived":{"op":"gaps","operands":[0,1],"below_nm":45}}
        ,
        \\{"id":4,"name":"grown","derived":{"op":"sized","operands":[0],"dx_nm":3,"dy_nm":4}}
        ,
        \\{"id":5,"name":"ringed","derived":{"op":"with_holes","operands":[0],"min_holes":1,"max_holes":3}}
        ,
    }) |want| if (std.mem.indexOf(u8, out.written(), want) == null) {
        std.debug.print("the dump misses {s}\n{s}\n", .{ want, out.written() });
        return error.TestUnexpectedResult;
    };
}

test "a measure rule's source and expressions are in the dump as trees" {
    // Oracle: by hand from the text (docs/src/how-to/dump-a-deck.md): each
    // name a column, each literal its engine value and unit (0.01um2 is
    // 10000 nm2, 50% is 0.5 of `1`), products inside sums, and the rule in
    // `unanswered` of the layers it reads, for no answer holds it.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var strings: geom.StrTable = .empty;
    var diag: check.deck.compile.Diag = .{};
    const cd = try check.deck.compile.compile(arena, arena,
        \\grid 1nm
        \\layer a = gds(1, 0)
        \\layer b = gds(2, 0)
        \\rule m warning measure(figures(a, b), where: holes == 0, require: covered <= 0.01um2, message: "too much")
        \\rule p measure(pairs(a; within: 30nm), require: space >= if space > 10nm then 20nm else -1 * 5nm, property: half = space * 50%)
        \\
    , .{ .dbu_per_um = 1000 }, &strings, &diag);
    var out: std.Io.Writer.Allocating = .init(arena);
    try gpurify.@"export".deck.writeDeck(&out.writer, arena, &cd, &strings, "m");
    for ([_][]const u8{
        \\{"id":"m","kind":"measure","keyword":"measure","domain":"drc","severity":"warning","layers":[0,1],"params":[{"name":"warning","value":true}],"measure":{"source":"figures","where":{"op":"==","args":[{"column":"holes"},{"value":0,"unit":"1"}]},"require":{"op":"<=","args":[{"column":"covered"},{"value":10000,"unit":"nm2"}]},"message":"too much","properties":[]}}
        ,
        \\{"id":"p","kind":"measure","keyword":"measure","domain":"drc","severity":"error","layers":[0],"params":[{"name":"within","value":30,"unit":"nm"}],"measure":{"source":"pairs","where":null,"require":{"op":">=","args":[{"column":"space"},{"op":"if","args":[{"op":">","args":[{"column":"space"},{"value":10,"unit":"nm"}]},{"value":20,"unit":"nm"},{"op":"*","args":[{"op":"-","args":[{"value":1,"unit":"1"}]},{"value":5,"unit":"nm"}]}]}]},"message":null,"properties":[{"name":"half","value":{"op":"*","args":[{"column":"space"},{"value":0.5,"unit":"1"}]}}]}}
        ,
    }) |line| if (std.mem.find(u8, out.written(), line) == null) {
        std.debug.print("wanted {s}\ngot {s}\n", .{ line, out.written() });
        return error.TestUnexpectedResult;
    };
    const root = (try std.json.parseFromSliceLeaky(Value, arena, out.written(), .{})).object;
    const entries = root.get("answers").?.object.get("layers").?.array.items;
    for ([_][]const []const u8{ &.{ "m", "p" }, &.{"m"} }, entries) |want, entry| {
        const left = entry.object.get("unanswered").?.array.items;
        try testing.expectEqual(want.len, left.len);
        for (want, left) |x, y| try testing.expectEqualStrings(x, y.string);
    }
}
