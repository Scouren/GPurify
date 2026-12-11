//! The OASIS reader and writer suites: hand-built records against KLayout's
//! reading (records.zig), the fixture corpus through GPurify's writer and
//! KLayout's conversions (round_trip.zig), and the canonical flat lines
//! both compare (flat.zig).
//!
//! Contents:
//! - `pub const flat` (flat.zig): `linesOf`, `canonicalLine`, `expectSameLines`

pub const flat = @import("flat.zig");

// ---- tests ----

test {
    _ = @import("records.zig");
    _ = @import("round_trip.zig");
}
