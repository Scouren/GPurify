#!/usr/bin/env python3
"""Hierarchical ERC against flat ERC on n x n arrays of one leaf cell.

Usage: erc_hier_scale.py <gpurify binary> <scratch dir> [max side] [max flat side]

Writes, for each side n (10, 32, 100, 316, 1000, up to the max side), a
GDSII layout whose top places an n x n array of a leaf with four NMOS
transistors (17 shapes), and a deck with the two `.cell` ERC kinds (floating_gate,
fanout) and nothing else. Runs `gpurify erc --format json` on it flat and
with `--hierarchy hierarchical`, on one thread, and prints one markdown
row per side: wall time and peak resident memory of each run, and whether
the hierarchical run left out the flat layout (no `the flat layout is
built` note). Sides above the max flat side (default: the max side) run
hierarchical alone, the flat run's memory being out of reach.

Oracle: the construction. Each leaf has two floating poly nets, one of
them over two gates (fanout 2 against a limit of 1), so each report must
hold 2 n^2 `fg` findings and n^2 `fo` findings, and the two reports must
be the same bytes. A wrong count or a difference exits 1.

Standard library only; nothing machine-specific.
"""

import os
import struct
import subprocess
import sys
import time

DECK = """grid 1nm
layer diff = gds(1, 0)
layer poly = gds(2, 0)
layer nsdm = gds(3, 0)
layer cont = gds(8, 0)
layer met1 = gds(10, 0)
layer diff_active = diff not poly
layer gate = poly and diff
layer gate_n = gate and nsdm
connect conductors [diff_active, poly, met1]
connect touch_within_layer
connect via cont [diff_active, met1]
connect via cont [poly, met1]
device mos gate_n model "nmos" terminals [poly, diff_active, diff_active]
rule fg floating_gate(; labels_are_ports: false)
rule fo fanout(; max: 1)
"""

PITCH = 10_000  # nm between leaf origins; a leaf spans 8 um by 3 um.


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
    """Four NMOS: poly A over transistors 0 and 1 (floating, two gates);
    poly B over transistor 2 (floating, one gate); poly C over transistor
    3, tied through met1 to its own drain and so not floating."""
    out = b""
    for i in range(4):
        x = i * 2000
        out += boundary(1, (x, 0, x + 1000, 400))  # diff
        out += boundary(3, (x - 100, -100, x + 1100, 500))  # nsdm
    out += boundary(2, (400, -300, 2600, -200))  # poly A rail below
    out += boundary(2, (400, -300, 600, 700))  # poly A over t0
    out += boundary(2, (2400, -300, 2600, 700))  # poly A over t1
    out += boundary(2, (4400, -200, 4600, 700))  # poly B over t2
    out += boundary(2, (6400, -200, 6600, 1500))  # poly C over t3
    out += boundary(8, (6450, 1300, 6550, 1400))  # cont poly C
    out += boundary(10, (6300, 1200, 7000, 1500))  # met1 from C
    out += boundary(10, (6750, 100, 7000, 1500))  # met1 down to t3's drain
    out += boundary(8, (6800, 150, 6900, 250))  # cont t3 drain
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


def measured(cmd, errors):
    """Runs cmd under wait4 to read its own peak RSS; its stderr to the
    file `errors`."""
    start = time.monotonic()
    r, w = os.pipe()
    pid = os.fork()
    if pid == 0:
        os.close(r)
        os.dup2(w, 1)
        err = os.open(errors, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o644)
        os.dup2(err, 2)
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
    max_flat = int(sys.argv[4]) if len(sys.argv) > 4 else max_side
    os.makedirs(scratch, exist_ok=True)
    deck = os.path.join(scratch, "erc.deck")
    with open(deck, "w") as f:
        f.write(DECK)
    print("| Leaves | Flat shapes | Flat, total | Flat peak | Hierarchical, total | Hierarchical peak | Flat layout |")
    print("|---:|---:|---:|---:|---:|---:|---|")
    ok = True
    for n in (10, 32, 100, 316, 1000):
        if n > max_side:
            break
        gds = os.path.join(scratch, f"array{n}.gds")
        with open(gds, "wb") as f:
            f.write(layout(n))
        base = [binary, "erc", gds, "--deck", deck, "--format", "json", "--threads", "1", "--backend", "cpu"]
        errors = os.path.join(scratch, f"array{n}.err")
        flat = measured(base, errors) if n <= max_flat else None
        hier = measured(base + ["--hierarchy", "hierarchical"], errors)
        with open(errors) as f:
            built = "the flat layout is built" in f.read()
        want = {"fg": 2 * n * n, "fo": n * n}
        for label, r in (("flat", flat), ("hierarchical", hier)):
            if r is None:
                continue
            got = {k: r[2].count(b'"rule":"%s","layer"' % k.encode()) for k in want}
            if got != want or r[3] not in (0, 1):
                print(f"n={n} {label}: exit {r[3]}, findings {got}, want {want}", file=sys.stderr)
                ok = False
        if flat is not None and flat[2] != hier[2]:
            print(f"n={n}: the hierarchical report differs from the flat one", file=sys.stderr)
            ok = False
        shapes = 17 * n * n
        flat_cols = f"{flat[0]:.2f} s | {flat[1]:,.0f} MB" if flat is not None else "not run | not run"
        print(f"| {n * n:,} | {shapes:,} | {flat_cols} | {hier[0]:.2f} s | {hier[1]:,.0f} MB | {'built' if built else 'left out'} |")
        sys.stdout.flush()
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
