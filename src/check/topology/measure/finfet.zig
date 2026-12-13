//! A finned transistor's source and drain junctions (catalog LVS-060,
//! report L14): the BSIM-CMG instance terms of a bulk FinFET, `asej`,
//! `adej` (area) and `psej`, `pdej` (perimeter), for a `mos` row that says
//! `fins`, `fin_width` and `measure edges`. In: each diffusion's face
//! (measure/root.zig), the transistor's fin count and the row's fin width.
//! Out: an area share and a length share per side.
//!
//! The definitions are those of FreePDK3's IC Validator runset
//! (`dev_func_MY_FET_PROPERTIES`), each fin a strip `fin_width` wide
//! running out of the gate across its diffusion:
//! - LFIN, a fin's length in the diffusion, is half the diffusion's
//!   perimeter less twice the edge it shares with the gate, (P - 2S) / 2: a
//!   rectangle's extent away from the gate;
//! - the junction area is NFIN * fin_width * LFIN;
//! - its perimeter is NFIN * (2 * LFIN + fin_width), a fin's two sides and
//!   its far end, the edge under the gate out.
//!
//! A diffusion serving several transistors is shared evenly among them,
//! as `as` and `ad` are, and has no free far end: its fins end under a gate
//! at both ends. FreePDK3 halves the longer of a transistor's two sides and
//! drops its end term, which is this rule where the longer side is the
//! shared one. A diffusion that shares no edge with the gate, or whose
//! perimeter is not over twice that edge, has no junction measured.
//!
//! Contents:
//! - `pub fn junction(face: Face, fins: u32, fin_width: Dbu) ?[2]DeviceMeasure`

const std = @import("std");
const assert = std.debug.assert;
const geom = @import("geom");
const Dbu = geom.Dbu;
const DbuArea = geom.DbuArea;
const DeviceMeasure = @import("../device.zig").DeviceMeasure;
const Face = @import("root.zig").Face;

/// One side's junction, its area then its perimeter (module doc); null
/// where the face gives none. Asserts a positive fin width and a face that
/// serves a transistor.
pub fn junction(face: Face, fins: u32, fin_width: Dbu) ?[2]DeviceMeasure {
    assert(fin_width > 0);
    assert(face.ways > 0 and face.shared >= 0 and face.perimeter >= 0);
    // 2 * LFIN, kept whole: half of it is an odd perimeter's half unit.
    const twice_lfin = face.perimeter - 2 * face.shared;
    if (fins == 0 or face.shared == 0 or twice_lfin <= 0) return null;
    const n: Dbu = fins;
    const end: Dbu = if (face.ways == 1) fin_width else 0;
    const perimeter = std.math.mul(Dbu, n, twice_lfin + end) catch return null;
    const area = @as(DbuArea, n) * fin_width * twice_lfin;
    assert(area > 0 and perimeter > 0);
    return .{
        .{ .area_share = .{ .area = area, .ways = 2 * face.ways } },
        .{ .length_share = .{ .length = perimeter, .ways = face.ways } },
    };
}
