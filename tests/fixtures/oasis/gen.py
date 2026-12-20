"""Writes the hand-built OASIS probes: `records/*.oas`, one construct each,
which KLayout reads (`dump.rb` prints what it read into `records/klayout.txt`),
and `refused/*.oas`, each a construct GPurify refuses.

Every byte is spelled from SEMI P39 here, independently of GPurify's encoder.
Usage: python3 gen.py <fixtures/oasis directory>
"""
import os
import struct
import sys
import zlib

OUT = sys.argv[1]


def u(v):
    """An unsigned integer: seven bits a byte, least significant first."""
    assert v >= 0
    out = bytearray()
    while True:
        b = v & 0x7F
        v >>= 7
        if v:
            out.append(b | 0x80)
        else:
            out.append(b)
            return bytes(out)


def s(v):
    """A signed integer: the magnitude shifted up, the sign in bit 0."""
    return u((abs(v) << 1) | (1 if v < 0 else 0))


def string(b):
    if isinstance(b, str):
        b = b.encode()
    return u(len(b)) + b


def real_int(v):
    """A real of form 0 (+n) or 1 (-n)."""
    return u(0) + u(v) if v >= 0 else u(1) + u(-v)


def g2(dx, dy):
    """A g-delta of form 2: x with its sign in bit 1, then y signed."""
    return u((abs(dx) << 2) | (2 if dx < 0 else 0) | 1) + s(dy)


def g1(dirn, mag):
    """A g-delta of form 1: an octangular direction and a length."""
    return u((mag << 4) | (dirn << 1))


def start(unit=1000, version="1.0"):
    return b"%SEMI-OASIS\r\n" + u(1) + string(version) + real_int(unit) + u(0) + b"".join(u(0) for _ in range(12))


def end(scheme=0, kind=None, data=b"", wrong=False, offsets=b""):
    """END padded to 256 bytes; with `scheme` 1 (CRC32) or 2 (CHECKSUM32)
    the signature over `data` and the END bytes before it."""
    sig = 4 if scheme else 0
    pad = 256 - 1 - len(offsets) - 2 - 1 - sig
    e = u(2) + offsets + u(pad) + bytes(pad) + u(scheme)
    if scheme:
        signed = data + e
        v = zlib.crc32(signed) & 0xFFFFFFFF if kind == "crc" else sum(signed) & 0xFFFFFFFF
        e += struct.pack("<I", v ^ (1 if wrong else 0))
    assert len(e) == 256, len(e)
    return e


def cell(name, body):
    return u(14) + string(name) + body


def write(folder, name, data):
    os.makedirs(os.path.join(OUT, folder), exist_ok=True)
    with open(os.path.join(OUT, folder, name + ".oas"), "wb") as f:
        f.write(data)


def file(name, body, folder="records", **kw):
    head = start(**kw) + body
    write(folder, name, head + end())


def rect(layer, dt, w, h, x, y, rep=b"", square=False):
    """RECTANGLE, info SWHXYRDL, every field stated."""
    info = 0x40 | 0x10 | 0x08 | 0x02 | 0x01 | (0x80 if square else 0x20) | (0x04 if rep else 0)
    out = u(20) + bytes([info]) + u(layer) + u(dt) + u(w)
    if not square:
        out += u(h)
    return out + s(x) + s(y) + rep


def trap(rid, vertical, layer, w, h, da, db, x=0, y=0):
    info = (0x80 if vertical else 0) | 0x40 | 0x20 | 0x10 | 0x08 | 0x02 | 0x01
    out = u(rid) + bytes([info]) + u(layer) + u(0) + u(w) + u(h)
    if rid in (23, 24):
        out += s(da)
    if rid in (23, 25):
        out += s(db)
    return out + s(x) + s(y)


def ctrap(t, layer, w=None, h=None, x=0, y=0):
    info = 0x80 | 0x10 | 0x08 | 0x02 | 0x01 | (0x40 if w is not None else 0) | (0x20 if h is not None else 0)
    out = u(26) + bytes([info]) + u(layer) + u(0) + u(t)
    if w is not None:
        out += u(w)
    if h is not None:
        out += u(h)
    return out + s(x) + s(y)


def poly(layer, ptype, payload, n, x=0, y=0, rep=b""):
    info = 0x20 | 0x10 | 0x08 | 0x02 | 0x01 | (0x04 if rep else 0)
    return u(21) + bytes([info]) + u(layer) + u(0) + u(ptype) + u(n) + payload + s(x) + s(y) + rep


def path(layer, hw, ext, ptype, payload, n, x=0, y=0):
    info = (0x80 if ext is not None else 0) | 0x40 | 0x20 | 0x10 | 0x08 | 0x02 | 0x01
    out = u(22) + bytes([info]) + u(layer) + u(0) + u(hw)
    if ext is not None:
        scheme, se, ee = ext
        out += u(scheme)
        if se is not None:
            out += s(se)
        if ee is not None:
            out += s(ee)
    return out + u(ptype) + u(n) + payload + s(x) + s(y)


def place17(name, x, y, aa, flip, rep=b""):
    info = 0x80 | 0x20 | 0x10 | (aa << 1) | flip | (0x08 if rep else 0)
    return u(17) + bytes([info]) + string(name) + s(x) + s(y) + rep


def place18(name, x, y, mag, angle, flip):
    info = 0x80 | 0x20 | 0x10 | flip | (0x04 if mag is not None else 0) | (0x02 if angle is not None else 0)
    out = u(18) + bytes([info]) + string(name)
    if mag is not None:
        out += mag
    if angle is not None:
        out += angle
    return out + s(x) + s(y)


def text(s_, layer, tt, x, y, rep=b""):
    info = 0x40 | 0x10 | 0x08 | 0x02 | 0x01 | (0x04 if rep else 0)
    return u(19) + bytes([info]) + string(s_) + u(layer) + u(tt) + s(x) + s(y) + rep


def rect_modal(layer):
    """A RECTANGLE taking its width and height from the modal variables."""
    return u(20) + bytes([0x10 | 0x08 | 0x02 | 0x01]) + u(layer) + u(0) + s(0) + s(0)


# TRAPEZOID: records 23, 24, 25, horizontal and vertical, four delta pairs each.
body = b""
k = 1
for rid in (23, 24, 25):
    for vertical in (False, True):
        for da, db in ((10, -20), (-10, 20), (0, 0), (15, 15)):
            body += trap(rid, vertical, k, 100, 60, da, db)
            k += 1
file("trap", cell("TOP", body))

# CTRAPEZOID: every type with both w and h, then again with other sizes.
body = b""
for t in range(26):
    body += ctrap(t, 100 + t, 40, 100 if t in range(8, 16) else 30)
for t in range(26):
    body += ctrap(t, 200 + t, 30, 100) if t in range(8, 16) else ctrap(t, 200 + t, 100, 30)
file("ctrap", cell("TOP", body))
# Types that derive one side from the other, both given (the given one is overridden).
body = b""
for t in (16, 17, 18, 19, 20, 21, 22, 23, 24, 25):
    body += ctrap(t, 300 + t, 50, 20)
file("ctrap_wh", cell("TOP", body))
# ...and only the side they use given.
body = b""
for t in (16, 17, 18, 19, 20, 21, 25):
    body += rect(1, 0, 7, 9, 0, 0) + ctrap(t, 400 + t, 40, None)
for t in (22, 23):
    body += rect(1, 0, 7, 9, 0, 0) + ctrap(t, 400 + t, None, 40)
file("ctrap_one", cell("TOP", body))

# POLYGON point lists, types 0 to 5.
body = b""
body += poly(1, 0, s(100) + s(50), 2)
body += poly(2, 1, s(50) + s(100), 2)
body += poly(4, 2, u((100 << 2) | 0) + u((50 << 2) | 1) + u((100 << 2) | 2), 3)
body += poly(5, 3, u((100 << 3) | 0) + u((50 << 3) | 4) + u((150 << 3) | 2), 3)
body += poly(6, 4, g2(100, 0) + g1(4, 50) + g2(-150, 0) + g1(3, 50), 4)
body += poly(7, 5, g2(100, 0) + g2(-100, 50) + g2(-100, 0), 3)
file("ptlist_poly", cell("TOP", body))

# PATH point lists and every extension scheme.
body = b""
body += path(1, 10, (0b0101, None, None), 0, s(100) + s(50), 2)
body += path(2, 10, (0b1010, None, None), 1, s(100) + s(50), 2)
body += path(3, 10, (0b1111, 7, -3), 2, u((100 << 2) | 0) + u((50 << 2) | 1), 2)
body += path(4, 10, (0b1101, 7, None), 4, g2(100, 0) + g2(0, 50), 2)
body += path(5, 10, (0b0111, None, 5), 5, g2(100, 0) + g2(-100, 50), 2)
body += path(6, 12, None, 4, g2(0, 80), 1)
body += path(7, 10, (0b0000, None, None), 4, g2(0, 80), 1)
file("ptlist_path", cell("TOP", body))

# Every repetition type on a 10 x 10 rectangle, then type 0 reusing the last.
reps = {
    1: u(1) + u(1) + u(0) + u(100) + u(200),
    2: u(2) + u(1) + u(100),
    3: u(3) + u(0) + u(200),
    4: u(4) + u(2) + u(100) + u(300) + u(50),
    5: u(5) + u(2) + u(10) + u(10) + u(30) + u(5),
    6: u(6) + u(2) + u(100) + u(300) + u(50),
    7: u(7) + u(2) + u(10) + u(10) + u(30) + u(5),
    8: u(8) + u(1) + u(0) + g2(100, 10) + g2(-10, 200),
    9: u(9) + u(1) + g2(100, -10),
    10: u(10) + u(2) + g2(100, -10) + g2(5, 7) + g1(1, 50),
    11: u(11) + u(2) + u(10) + g2(10, -1) + g2(5, 7) + g1(1, 5),
}
body = b""
for t, r in reps.items():
    body += rect(t, 0, 10, 10, 0, 0, r)
body += rect(20, 0, 10, 10, 1000, 0, u(0))
file("rep", cell("TOP", body))

# A half-width extension is the half-width of its own record.
body = path(1, 10, (0b1010, None, None), 4, g2(100, 0), 1)
body += path(2, 20, None, 4, g2(100, 0), 1)
file("modal_ext", cell("TOP", body))

# Modal width and height after CTRAPEZOIDs that derive one, and after a square.
body = rect(1, 0, 7, 9, 0, 0) + ctrap(25, 2, 40, None) + rect_modal(3)
body += rect(4, 0, 7, 9, 0, 0) + ctrap(20, 5, None, 5) + rect_modal(6)
body += rect(7, 0, 30, 0, 0, 0, square=True) + rect_modal(8)
body += rect(9, 0, 7, 9, 0, 0) + ctrap(22, 10, 4, None) + rect_modal(11)
body += rect(12, 0, 7, 9, 0, 0) + ctrap(16, 13, 4, None) + rect_modal(14)
file("modal_wh", cell("TOP", body))

# XYRELATIVE, then XYABSOLUTE; positions left out keep the modal one.
only_x = u(20) + bytes([0x40 | 0x20 | 0x10 | 0x02 | 0x01]) + u(4) + u(0) + u(10) + u(10) + s(7)
leaf = cell("A", rect(1, 0, 10, 20, 0, 0))
body = u(16) + rect(1, 0, 10, 10, 5, 5) + rect(2, 0, 10, 10, 5, 5) + only_x
body += u(17) + bytes([0x80 | 0x20]) + string("A") + s(100)
body += u(19) + bytes([0x40 | 0x08 | 0x02 | 0x01]) + string("T") + u(9) + u(0) + s(-4)
body += u(15) + rect(3, 0, 10, 10, 5, 5)
file("xyrel", leaf + cell("TOP", body))

# PLACEMENT: both records, flips, quarter turns, magnification, an array.
top = place17("A", 100, 0, 1, 0) + place17("A", 200, 0, 0, 1) + place17("A", 300, 0, 3, 1)
top += place18("A", 400, 0, real_int(2), real_int(90), 1)
top += place18("A", 500, 0, None, real_int(-90), 0)
top += place17("A", 600, 0, 0, 0, u(8) + u(0) + u(1) + g2(30, 5) + g2(0, 100))
file("place", leaf + cell("TOP", top))

# Every real form a placement can carry, as magnifications and angles
# (form 3, -1/n, is never a valid one: it is in `misc`'s property values).
f32 = lambda v: u(6) + struct.pack("<f", v)
f64 = lambda v: u(7) + struct.pack("<d", v)
top = place18("A", 0, 0, u(2) + u(1), u(5) + u(180) + u(1), 0)
top += place18("A", 100, 0, u(4) + u(6) + u(3), f32(270.0), 0)
top += place18("A", 200, 0, f32(2.0), f64(90.0), 1)
top += place18("A", 300, 0, f64(3.0), real_int(-90), 0)
file("reals", leaf + cell("TOP", top))

# TEXT, one and repeated.
body = text("VDD", 5, 2, 10, 20) + text("A", 5, 2, 0, 0, u(2) + u(0) + u(50))
file("text", cell("TOP", body))

# Name tables in the body, implicit and explicit reference numbers, used
# before they are defined; properties by name and by reference number.
names = u(3) + string("LEAF")  # CELLNAME implicit: 0
names += u(6) + string("VSS") + u(7)  # TEXTSTRING explicit: 7
names += u(7) + string("S_GDS_PROPERTY")  # PROPNAME implicit: 0
names += u(10) + string("hello") + u(4)  # PROPSTRING explicit: 4
names += u(11) + string("M1") + u(3) + u(1) + u(0)  # LAYERNAME (geometry), layer 1, any datatype
leaf = u(13) + u(0) + rect(1, 0, 10, 20, 0, 0)
prop = u(28) + bytes([0x20 | 0x04 | 0x02 | 0x01]) + u(0) + u(8) + u(5) + u(13) + u(4)
top = u(13) + u(1) + u(17) + bytes([0x80 | 0x40 | 0x20 | 0x10]) + u(0) + s(50) + s(0)
top += u(19) + bytes([0x40 | 0x20 | 0x10 | 0x08 | 0x02 | 0x01]) + u(7) + u(2) + u(0) + s(5) + s(5) + prop + u(29)
file("names", names + leaf + top + u(3) + string("TOP"))

# The table offsets in END and the names after the cells.
cells = u(13) + u(0) + rect(1, 0, 10, 20, 0, 0) + u(13) + u(1) + place17("LEAF", 0, 0, 0, 0)
head = b"%SEMI-OASIS\r\n" + u(1) + string("1.0") + real_int(1000) + u(1) + cells
table = u(3) + string("LEAF") + u(3) + string("TOP")
offsets = u(1) + u(len(head)) + b"".join(u(0) for _ in range(10))
write("records", "tables_end", head + table + end(offsets=offsets))

# CBLOCK: a cell's records compressed, one cell ending inside it.
inner = rect(1, 0, 10, 10, 0, 0) + rect(2, 0, 10, 10, 20, 0) + cell("B", rect(3, 0, 5, 5, 0, 0))
z = zlib.compressobj(9, zlib.DEFLATED, -15)
packed = z.compress(inner) + z.flush()
body = cell("TOP", u(34) + u(0) + u(len(inner)) + u(len(packed)) + packed) + rect(4, 0, 5, 5, 9, 9)
file("cblock", body)

# PAD, XNAME, properties on the file, a cell and a shape (every value type).
fileprop = u(28) + bytes([0x10 | 0x04]) + string("note") + u(10) + string("made by hand")
xname = u(30) + u(1) + string("x") + u(31) + u(2) + string("y") + u(5)
values = real_int(3) + u(2) + u(4) + u(3) + u(4) + u(4) + u(3) + u(4) + u(5) + u(3) + u(4)
values += f32(0.5) + f64(0.25) + u(8) + u(7) + u(9) + s(-3) + u(10) + string("a s") + u(12) + string("n")
userprop = u(28) + bytes([0xF0 | 0x04]) + string("user") + u(11) + values
gdsprop = u(28) + bytes([0x20 | 0x04 | 0x01]) + string("S_GDS_PROPERTY") + u(8) + u(1) + u(10) + string("net=a")
body = fileprop + u(0) + xname + cell("TOP", u(0) + userprop + rect(1, 0, 10, 10, 0, 0) + gdsprop + u(0) + u(29))
file("misc", body)

# END validation, CRC32 and CHECKSUM32, right and wrong.
def validated(name, folder, scheme, kind, wrong):
    data = start() + cell("TOP", rect(1, 0, 10, 20, 0, 0))
    write(folder, name, data + end(scheme, kind, data, wrong))


validated("crc_ok", "records", 1, "crc", False)
validated("sum_ok", "records", 2, "sum", False)
validated("crc_bad", "refused", 1, "crc", True)
validated("sum_bad", "refused", 2, "sum", True)

# Curves: a CIRCLE reads as a polygon within a stated error (geom/arc.zig);
# radius 10 at the origin, radius 1000 at (5000, -3000), and a radius the
# modal variable carries over to a second circle at (9000, 0).
file("circle", cell("TOP", u(27) + bytes([0x3B]) + u(1) + u(0) + u(10) + s(0) + s(0)), "curves")
file("circles", cell("TOP", u(27) + bytes([0x3B]) + u(1) + u(0) + u(1000) + s(5000) + s(-3000) + u(27) + bytes([0x18]) + s(9000) + s(0)), "curves")

# Refused: what GPurify's store cannot hold, or what no reader can read.
file("xelement", cell("TOP", u(32) + u(1) + string("x")), "refused")
file("xgeometry", cell("TOP", u(33) + bytes([0x03]) + u(1) + u(1) + u(0) + string("x")), "refused")
file("prop_on_placement", cell("A", rect(1, 0, 1, 1, 0, 0)) + cell("TOP", place17("A", 0, 0, 0, 0) + gdsprop), "refused")
file("angle45", cell("A", rect(1, 0, 1, 1, 0, 0)) + cell("TOP", place18("A", 0, 0, None, real_int(45), 0)), "refused")
file("mag_half", cell("A", rect(1, 0, 1, 1, 0, 0)) + cell("TOP", place18("A", 0, 0, u(4) + u(3) + u(2), None, 0)), "refused")
file("version", cell("TOP", rect(1, 0, 1, 1, 0, 0)), "refused", version="1.1")
file("unresolved", u(13) + u(5) + rect(1, 0, 1, 1, 0, 0), "refused")
file("mixed_refnums", u(3) + string("A") + u(4) + string("B") + u(1), "refused")
file("far", cell("TOP", rect(1, 0, 1, 1, 1 << 41, 0)), "refused")
file("wide_int", cell("TOP", u(20) + bytes([0x7B]) + u(1) + u(0) + bytes([0xFF] * 10) + b"\x01" + u(1) + s(0) + s(0)), "refused")
file("diagonal_path", cell("TOP", path(1, 10, (0b0101, None, None), 4, g2(100, 100), 1)), "refused")
file("odd_type0", cell("TOP", poly(1, 0, s(100) + s(50) + s(-40), 3)), "refused")
file("outside_cell", rect(1, 0, 1, 1, 0, 0), "refused")
file("cblock_method", cell("TOP", u(34) + u(1) + u(0) + u(0)), "refused")
file("no_layer", cell("TOP", u(20) + bytes([0x78]) + u(1) + u(1) + s(0) + s(0)), "refused")
write("refused", "short_end", start() + cell("TOP", rect(1, 0, 1, 1, 0, 0)) + u(2) + u(3) + b"abc" + u(0))
write("refused", "truncated", (start() + cell("TOP", rect(1, 0, 1, 1, 0, 0)))[:-3])
