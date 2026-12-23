#!/usr/bin/env python3
"""FastCap's capacitances of the nets of a window of routed wires.

Usage: window_fastcap.py <window.tsv> [--margin um] [--edge um] [net ...]

Reads the wires of one of tests/extract/facing/window_*.tsv, solves each
net named (all the file holds values of, when none is) with FastCap 2.0,
which must be on PATH, and prints what it finds beside what the file holds.
This is how the files' values were made.

A net is solved with every shape within the margin of it, each net the
outline of its boxes' union, cuts included, in panels of at most the edge
(half as much again on the others), over a grounded plane at 0 by images,
in one dielectric. A net whose rows do not sum to a capacitance to ground
above -5 % of its total is tried again with another mesh. NumPy only;
nothing machine-specific.
"""

import subprocess
import sys
import tempfile

import numpy as np

UNIT = {"attofarads": 1e-6, "femtofarads": 1e-3, "picofarads": 1, "nanofarads": 1e3, "microfarads": 1e6}


def read(path):
    """The dielectric, each layer's bottom and top, the boxes and the rows."""
    k, layers, boxes, caps = None, {}, [], {}
    for text in open(path):
        f = text.split()
        if f[0] == "dielectric":
            k = float(f[1])
        elif f[0] == "layer":
            layers[f[1]] = (float(f[2]) / 1000, float(f[3]) / 1000)
        elif f[0] == "box":
            boxes.append((int(f[1]), f[2], *map(int, f[3:7])))
        elif f[0] == "cap":
            caps.setdefault(int(f[1]), {})[int(f[2])] = float(f[3])
    return k, layers, boxes, caps


def cuts(values, most):
    """The values in order, with pieces of at most `most` between them."""
    at = sorted(set(values))
    out = [at[0]]
    for a, b in zip(at, at[1:]):
        n = max(1, int(np.ceil((b - a) / most)))
        out += [a + (b - a) * j / n for j in range(1, n + 1)]
    return np.array(out)


def panels(boxes, layers, edge, name, out):
    """The faces of the union of one net's boxes, and their images."""
    xs = cuts([v for b in boxes for v in (b[2], b[4])], edge * 1000)
    ys = cuts([v for b in boxes for v in (b[3], b[5])], edge * 1000)
    zs = cuts([z for b in boxes for z in layers[b[1]]], 0.4 * edge)
    full = np.zeros((len(xs) + 1, len(ys) + 1, len(zs) + 1), bool)
    for _, layer, x0, y0, x1, y1 in boxes:
        low, high = layers[layer]
        at = [np.searchsorted(a, v - 1e-6) + 1 for a, v in ((xs, x0), (xs, x1), (ys, y0), (ys, y1), (zs, low), (zs, high))]
        full[at[0] : at[1], at[2] : at[3], at[4] : at[5]] = True
    grid = (xs / 1000, ys / 1000, zs)
    for axis in range(3):
        u, v = (axis + 1) % 3, (axis + 2) % 3
        one = np.moveaxis(full, axis, 0)
        for cell in zip(*np.nonzero(one[1:] != one[:-1])):
            i, rest = cell[0], dict(zip([a for a in range(3) if a != axis], cell[1:]))
            corners = []
            for du, dv in ((1, 1), (0, 1), (0, 0), (1, 0)):
                p = [0.0] * 3
                p[axis], p[u], p[v] = grid[axis][i], grid[u][rest[u] - du], grid[v][rest[v] - dv]
                corners.append(p)
            for sign, tag in ((1, "c"), (-1, "i")):
                out.append(f"Q {tag}{name} " + " ".join(f"{x:.6g} {y:.6g} {sign * z:.6g}" for x, y, z in corners))


def solve(net, k, layers, boxes, margin, edge):
    """Net `net`'s row of the grounded matrix, aF, or None."""
    mine, far, near = [b for b in boxes if b[0] == net], margin * 1000, {}
    for b in boxes:
        for c in [b] if b[0] == net else mine:
            m = 0 if b[0] == net else far
            x0, y0, x1, y1 = max(b[2], c[2] - m), max(b[3], c[3] - m), min(b[4], c[4] + m), min(b[5], c[5] + m)
            if x0 < x1 and y0 < y1:
                near.setdefault(b[0], []).append((b[0], b[1], x0, y0, x1, y1))
    order = [net] + [n for n in near if n != net]
    out = ["0 window"]
    for i, n in enumerate(order):
        panels(near[n], layers, edge if n == net else 1.5 * edge, i, out)
    with tempfile.NamedTemporaryFile("w", suffix=".qui") as f:
        f.write("\n".join(out) + "\n")
        f.flush()
        text = subprocess.run(["fastcap", "-t1e-3", "-o2", f.name], capture_output=True, text=True, timeout=1800).stdout
    if "CAPACITANCE MATRIX, " not in text:
        return None
    lines = text[text.rindex("CAPACITANCE MATRIX, ") :].split("\n")
    af = UNIT[lines[0].split(", ")[1].strip()]
    matrix = {}
    for line in lines[2:]:
        f = line.split()
        if not f:
            break
        matrix[f[0].split("%")[0]] = [float(v) for v in f[2:]]
    at = {name: i for i, name in enumerate(matrix)}
    return {n: (matrix["c0"][at[f"c{i}"]] - matrix["c0"][at[f"i{i}"]]) * af * k for i, n in enumerate(order)}


def main():
    args, margin, edge = sys.argv[1:], 1.5, 0.5
    while len(args) > 1 and args[1].startswith("--"):
        if args[1] == "--margin":
            margin = float(args[2])
        elif args[1] == "--edge":
            edge = float(args[2])
        else:
            sys.exit(__doc__)
        del args[1:3]
    if not args:
        sys.exit(__doc__)
    k, layers, boxes, caps = read(args[0])
    for net in [int(a) for a in args[1:]] or sorted(caps):
        for m, e in ((margin, edge), (margin * 0.75, edge * 1.4), (margin * 0.6, edge * 0.8)):
            row = solve(net, k, layers, boxes, m, e)
            if row and row[net] > 0 and sum(row.values()) > -0.05 * row[net]:
                break
        else:
            sys.exit(f"net {net}: FastCap gave no usable matrix")
        for other, held in sorted(caps.get(net, {}).items()):
            found = row.get(other, 0.0) * (1 if other == net else -1)
            print(f"cap\t{net}\t{other}\t{found:.1f}\theld {held}\t{100 * (found / held - 1):+.1f} %", flush=True)


if __name__ == "__main__":
    main()
