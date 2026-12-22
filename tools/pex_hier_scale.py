#!/usr/bin/env python3
"""Hierarchical PEX against flat PEX on n x n arrays of one leaf cell.

Usage: pex_hier_scale.py <gpurify binary> <scratch dir> [max side]

Writes, for each side n (10, 32, 100, 316, up to the max side), a GDSII
layout whose top places an n x n array of a leaf of six shapes on two
metals and a via (four nets: two parallel wires, a strap joined to a
third wire through the via, and a tab), and a deck with the closed-form
extraction. Runs `gpurify pex --format gpdb` on it flat and with
`--hierarchy hierarchical`, and the hierarchical run again with
`--format spef`, on one thread, and prints one markdown row per side:
wall time and peak resident memory of the flat run and of the
hierarchical SPEF run, and the size of each netlist.

Oracle: the flat run. The hierarchical run's flat network (its gpdb)
must be the flat run's bytes, and its SPEF must define n^2 instances of
one master. A difference exits 1.

Standard library only; nothing machine-specific.
"""

import os
import struct
import sys
import time

DECK = """grid 1nm
extraction rcc coupling_halo 10
layer met1 = gds(1, 0)
layer via1 = gds(2, 0)
layer met2 = gds(3, 0)
connect conductors [met1, met2]
connect touch_within_layer
connect via via1 [met1, met2]
connect label met1 names met1
connect label met2 names met2
pex met1 thickness 100nm height 1000nm sheet 0.1ohm dielectric 3.9 area_cap 30aF/um2 fringe_cap 40aF/um
pex via1 thickness 100nm height 1100nm sheet 2ohm dielectric 3.9 area_cap 0aF/um2 fringe_cap 0aF/um
pex met2 thickness 100nm height 2000nm sheet 0.05ohm dielectric 3.9 area_cap 20aF/um2 fringe_cap 30aF/um
"""

PITCH = 5_000  # nm between leaf origins; a leaf spans 2 um by 3.2 um.


def real8(x):
    """GDSII 8-byte excess-64 base-16 real, for x > 0."""
    exp = 64
    while x < 1 / 16:
        x *= 16
        exp -= 1
    while x >= 1:
        x /= 16
        exp += 1
    return bytes([exp]) + int(x * 2**56).to_bytes(7, "big")


def rec(tag, data=b""):
    return struct.pack(">HH", 4 + len(data), tag) + data


def ints(fmt, *v):
    return struct.pack(">" + fmt * len(v), *v)


def boundary(layer, box):
    x0, y0, x1, y1 = box
    xy = ints("i", x0, y0, x1, y0, x1, y1, x0, y1, x0, y0)
    return rec(0x0800) + rec(0x0D02, ints("h", layer)) + rec(0x0E02, ints("h", 0)) + rec(0x1003, xy) + rec(0x1100)


def name(tag, s):
    b = s.encode()
    return rec(tag, b + (b"\0" if len(b) % 2 else b""))


def leaf():
    """The leaf of tests/gpurify/hier_pex/root.zig."""
    out = boundary(1, (0, 0, 2000, 200))
    out += boundary(1, (0, 500, 2000, 700))
    out += boundary(1, (0, 1000, 400, 1200))
    out += boundary(2, (100, 1050, 300, 1150))
    out += boundary(3, (100, -200, 300, 1250))
    out += boundary(3, (1500, 300, 1700, 3000))
    return out


def layout(n):
    head = rec(0x0002, ints("h", 600)) + rec(0x0102, ints("h", *([0] * 12))) + name(0x0206, "LIB")
    head += rec(0x0305, real8(1e-3) + real8(1e-9))
    stamp = ints("h", *([0] * 12))
    cells = rec(0x0502, stamp) + name(0x0606, "LEAF") + leaf() + rec(0x0700)
    xy = ints("i", 0, 0, n * PITCH, 0, 0, n * PITCH)
    aref = rec(0x0B00) + name(0x1206, "LEAF") + rec(0x1302, ints("h", n, n)) + rec(0x1003, xy) + rec(0x1100)
    cells += rec(0x0502, stamp) + name(0x0606, "TOP") + aref + rec(0x0700)
    return head + cells + rec(0x0400)


def measured(cmd):
    """Runs cmd under wait4 to read its own peak RSS."""
    start = time.monotonic()
    r, w = os.pipe()
    pid = os.fork()
    if pid == 0:
        os.close(r)
        os.dup2(w, 1)
        devnull = os.open(os.devnull, os.O_WRONLY)
        os.dup2(devnull, 2)
        os.execv(cmd[0], cmd)
    os.close(w)
    chunks = []
    while True:
        b = os.read(r, 1 << 20)
        if not b:
            break
        chunks.append(b)
    os.close(r)
    _, status, usage = os.wait4(pid, 0)
    wall = time.monotonic() - start
    return wall, usage.ru_maxrss / 1024, b"".join(chunks), os.waitstatus_to_exitcode(status)


def main():
    if len(sys.argv) < 3:
        print(__doc__)
        return 2
    binary, scratch = os.path.abspath(sys.argv[1]), sys.argv[2]
    max_side = int(sys.argv[3]) if len(sys.argv) > 3 else 316
    os.makedirs(scratch, exist_ok=True)
    deck = os.path.join(scratch, "pex.deck")
    with open(deck, "w") as f:
        f.write(DECK)
    print("| Leaves | Flat shapes | Flat, total | Flat peak | Hierarchical, total | Hierarchical peak | Flat gpdb | Hierarchical SPEF |")
    print("|---:|---:|---:|---:|---:|---:|---:|---:|")
    ok = True
    for n in (10, 32, 100, 316, 1000):
        if n > max_side:
            break
        gds = os.path.join(scratch, f"array{n}.gds")
        with open(gds, "wb") as f:
            f.write(layout(n))
        base = [binary, "pex", gds, "--deck", deck, "--threads", "1", "--backend", "cpu"]
        flat = measured(base + ["--format", "gpdb"])
        again = measured(base + ["--format", "gpdb", "--hierarchy", "hierarchical"])
        hier = measured(base + ["--format", "spef", "--hierarchy", "hierarchical"])
        for label, r in (("flat", flat), ("hierarchical gpdb", again), ("hierarchical spef", hier)):
            if r[3] != 0:
                print(f"n={n} {label}: exit {r[3]}", file=sys.stderr)
                ok = False
        if flat[2] != again[2]:
            print(f"n={n}: the hierarchical run's flat network differs from the flat run's", file=sys.stderr)
            ok = False
        defines = hier[2].count(b"*DEFINE X")
        masters = hier[2].count(b"*SPEF ") - 1
        if defines != n * n or masters != 1:
            print(f"n={n}: {defines} instances of {masters} masters, want {n * n} of 1", file=sys.stderr)
            ok = False
        shapes = 6 * n * n
        print(f"| {n * n:,} | {shapes:,} | {flat[0]:.2f} s | {flat[1]:,.0f} MB | {hier[0]:.2f} s | {hier[1]:,.0f} MB | {len(flat[2]):,} B | {len(hier[2]):,} B |")
        sys.stdout.flush()
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
