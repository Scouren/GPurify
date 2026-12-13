//! The circuit-pattern kinds' row builders: `esd_stage`, `rail_clamp` and
//! `pattern_bounds`. Each names the deck's patterns by name in
//! `patterns`; a name no `pattern` statement states is a wrong table, and
//! so is an `esd_stage` pattern with no outer `pad` net, a `rail_clamp`
//! pattern without outer `power` and `ground`, or a pattern with a part
//! whose model glob fits no model the deck's `device` statements declare.
//! In: one deck row (`Ctx`).
//! Out: its columns, the patterns added to the rule set's library.
//!
//! Contents:
//! - `pub fn esdStage(c: Ctx) Error!void`, `railClamp`, `patternBounds`

const std = @import("std");
const assert = std.debug.assert;
const Error = @import("../drc/params.zig").Error;
const compile = @import("compile.zig");
const Ctx = compile.Ctx;
const pushCsr = compile.pushCsr;
const library = @import("pattern/library.zig");

/// What outer nets a kind needs its patterns to name.
const Needs = enum { pad, rails, any };

pub fn esdStage(c: Ctx) Error!void {
    const layers = try c.row.layers(1);
    const patterns = try named(c, .pad);
    const t = &c.rs.tables.esd_stage;
    try c.row.head(c.gpa, &t.head);
    try t.pad.append(c.gpa, layers[0]);
    try pushCsr(c.gpa, &t.pattern_start, &t.pattern, patterns);
}

pub fn railClamp(c: Ctx) Error!void {
    _ = try c.row.layers(0);
    const patterns = try named(c, .rails);
    const t = &c.rs.tables.rail_clamp;
    try c.row.head(c.gpa, &t.head);
    try pushCsr(c.gpa, &t.pattern_start, &t.pattern, patterns);
}

pub fn patternBounds(c: Ctx) Error!void {
    _ = try c.row.layers(0);
    const patterns = try named(c, .any);
    const t = &c.rs.tables.pattern_bounds;
    try c.row.head(c.gpa, &t.head);
    try pushCsr(c.gpa, &t.pattern_start, &t.pattern, patterns);
}

// ---- private ----

/// The library rows of the patterns `patterns` names, in the reader's
/// scratch, each added to the library on first use.
fn named(c: Ctx, needs: Needs) Error![]const u32 {
    const row = c.row;
    const ids = try row.models("pattern");
    if (ids.len == 0) return row.missing("patterns");
    const out = row.r.scratch.alloc(u32, ids.len) catch return error.OutOfMemory;
    for (ids, out) |id, *slot| {
        const name = row.r.strings.resolve(id);
        const deck_row = c.deck.patterns.find(name) orelse return row.badTable("`patterns` names a pattern no `pattern` statement states");
        const lib = &c.rs.patterns;
        slot.* = try lib.add(c.gpa, c.deck, row.r.strings, deck_row);
        const ok = switch (needs) {
            .pad => lib.pad.items[slot.*] != library.no_net,
            .rails => lib.power.items[slot.*] != library.no_net and lib.ground.items[slot.*] != library.no_net,
            .any => true,
        };
        if (!ok) return row.badTable(switch (needs) {
            .pad => "an `esd_stage` pattern names an outer net `pad`",
            .rails => "a `rail_clamp` pattern names outer nets `power` and `ground`",
            .any => unreachable,
        });
        // A glob no recognised model fits would leave its part, and so the
        // pattern, unmatchable: every row naming it would read "no match".
        const first_variant = lib.variantsOf(slot.*)[0];
        const p_from, const p_to = lib.partsOf(first_variant);
        for (p_from..p_to) |part| if (lib.modelsOf(@intCast(part)).len == 0) return row.badTable("a pattern part's model glob matches no model a `device` statement of its kind declares");
    }
    assert(out.len == ids.len);
    return out;
}
