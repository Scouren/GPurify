//! The gate nets a `floating_gate` row would flag and does not, because a
//! label alone makes them ports. In: their names, one net at a time. Out: how
//! many, and the first of the names, so that a label set on an undriven net
//! by mistake shows in the report.
//!
//! Contents:
//! - `pub const Spared = struct`, `Spared.most`, `add(s: *Spared, name: StrId) void`, `merge(s: *Spared, other: *const Spared) void`,
//!   `sorted(s: *const Spared, strings: *const StrTable, buf: *[most]StrId) []const StrId`

const std = @import("std");
const assert = std.debug.assert;
const geom = @import("geom");
const StrId = geom.StrId;
const StrTable = geom.StrTable;

/// A run's spared nets. Holds no memory of its own, so it moves with the
/// run row it is in.
pub const Spared = struct {
    /// Every net spared, named below or not.
    count: u32 = 0,
    /// The `most` lowest names, ascending; the slots past `count` hold 0.
    names: [most]StrId = @splat(@fromBackingInt(0)),

    /// The names a report shows at most.
    pub const most = 64;

    /// One more net, called `name`.
    pub fn add(s: *Spared, name: StrId) void {
        const held = s.shown();
        s.count += 1;
        const at = std.sort.upperBound(StrId, s.names[0..held], name, orderStr);
        assert(at <= held and held <= most);
        if (at == most) return;
        const end: usize = @min(held, most - 1);
        std.mem.copyBackwards(StrId, s.names[at + 1 .. end + 1], s.names[at..end]);
        s.names[at] = name;
    }

    /// The nets of `other` too, as if added here.
    pub fn merge(s: *Spared, other: *const Spared) void {
        const total = s.count + other.count;
        // A name `other` left out has `most` lower ones among those it holds.
        for (other.names[0..other.shown()]) |name| s.add(name);
        s.count = total;
    }

    /// The names held, by their text, in `buf`; `count` says how many
    /// there are in all.
    pub fn sorted(s: *const Spared, strings: *const StrTable, buf: *[most]StrId) []const StrId {
        buf.* = s.names;
        const out = buf[0..s.shown()];
        std.mem.sortUnstable(StrId, out, strings, struct {
            fn less(t: *const StrTable, a: StrId, b: StrId) bool {
                return std.mem.order(u8, t.resolve(a), t.resolve(b)) == .lt;
            }
        }.less);
        return out;
    }

    fn shown(s: *const Spared) u32 {
        return @min(s.count, most);
    }
};

// ---- private ----

fn orderStr(key: StrId, item: StrId) std.math.Order {
    return std.math.order(@backingInt(key), @backingInt(item));
}
