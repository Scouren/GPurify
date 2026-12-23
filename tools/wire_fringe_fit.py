#!/usr/bin/env python3
"""The constants of src/extract/wire_fringe.zig, refitted from nothing.

Usage: wire_fringe_fit.py [panels per side]
       wire_fringe_fit.py pair <gap> <thickness> <width>

Solves the two-dimensional field of five equal long wires, over one plane
and midway between two, on a grid of spacings, thicknesses and widths, all
over the distance to the plane; then fits the four forms wire_fringe.zig
evaluates to the middle wire's coupling to one neighbour and to its fringe
to a plane. Prints, per form, the constants in the order they stand in the
source, to three digits, and the mean and largest error on the grid.
With `pair`, solves two wires alone over one plane, lengths over the
distance to it, and prints their coupling over eps on 40 and 80 panels a
side: the values tests/extract/facing/strips.zig holds a lone pair to.

The solve is a boundary-element collocation: constant charge on panels
graded into the corners, the potential of a line charge and its images. A
ground fringe is what the wire's total leaves after its two nearest
couplings and its plates, so what it couples past its neighbours counts as
ground, as the extraction has it. Errors are of a tenth of a side's total
where a coupling is less than that, and of the side's total for a ground.

Another kind of solver, FastCap, checks the constants in
tests/extract/facing/forms.zig. NumPy only; nothing machine-specific.
"""

import sys

import numpy as np

THICK = (0.09, 0.15, 0.25, 0.4, 0.65, 1, 1.6, 2.5)
GAP = (0.05, 0.09, 0.16, 0.28, 0.5, 0.9, 1.6, 2.8, 5, 9, 16, 25)
WIDE = (0.06, 0.15, 0.4, 1, 2.5, 6, 16)
WIRES = 5


def line(px, py, x, y, ux, uy, length):
    """The integral of ln r along panels from (x, y) towards (ux, uy)."""
    a = (x - px) * ux + (y - py) * uy
    h = np.abs((x - px) * -uy + (y - py) * ux)

    def upto(z):
        return z * np.log(np.maximum(np.hypot(z, h), 1e-300)) - z + h * np.arctan2(z, h + 1e-300)

    return upto(a + length) - upto(a)


def solve(s, t, w, two_planes, n, wires=WIRES):
    """The middle wire's total, one coupling and ground fringe, over eps."""
    share = (1 - np.cos(np.linspace(0, np.pi, n + 1))) / 2
    panels, owner = [], []
    for i in range(wires):
        x0, x1, y0, y1 = i * (w + s), i * (w + s) + w, 1, 1 + t
        for a, b in zip(share, share[1:]):
            x, y = (x0 + w * a, x0 + w * b), (y0 + t * a, y0 + t * b)
            panels += [(x[0], y0, x[1], y0), (x[0], y1, x[1], y1), (x0, y[0], x0, y[1]), (x1, y[0], x1, y[1])]
            owner += [i] * 4
    p, owner = np.array(panels, float), np.array(owner)
    d = p[:, 2:] - p[:, :2]
    length = np.hypot(d[:, 0], d[:, 1])
    u = d / length[:, None]
    mid = (p[:, :2] + p[:, 2:]) / 2
    x, y = mid[:, :1], mid[:, 1:]
    a = -line(x, y, p[:, 0], p[:, 1], u[:, 0], u[:, 1], length) / (2 * np.pi)
    if two_planes:
        # The strip's Green's function less its logarithm is smooth.
        height = 2 + t
        for g, weight in zip(*np.polynomial.legendre.leggauss(8)):
            qx, qy = p[:, 0] + d[:, 0] * (1 + g) / 2, p[:, 1] + d[:, 1] * (1 + g) / 2
            c = np.cosh(np.minimum(np.abs(np.pi * (x - qx) / height), 300))
            r2 = (x - qx) ** 2 + (y - qy) ** 2
            smooth = np.log(c - np.cos(np.pi * (y + qy) / height)) - np.log((c - np.cos(np.pi * (y - qy) / height)) / r2)
            a += weight / 2 * smooth * length / (4 * np.pi)
    else:
        a += line(x, y, p[:, 0], -p[:, 1], u[:, 0], -u[:, 1], length) / (2 * np.pi)
    m = (wires - 1) // 2
    charge = np.linalg.solve(a, (owner == m).astype(float)) * length
    total, side = charge[owner == m].sum(), -charge[owner == m + 1].sum()
    planes = 1 + two_planes
    return total, side, (total - 2 * side - w * planes) / 2 / planes


def fit(form, start, wanted, scale):
    """Levenberg and Marquardt on the logarithms of positive constants."""
    p, damp = np.log(np.array(start, float)), 1e-2

    def off(q):
        return (form(np.exp(q)) - wanted) / scale

    r = off(p)
    for _ in range(400):
        jacobian = np.stack([(off(p + 1e-5 * e) - r) / 1e-5 for e in np.eye(len(p))], axis=1)
        normal = jacobian.T @ jacobian
        step = np.linalg.solve(normal + damp * np.diag(np.diag(normal) + 1e-9), -jacobian.T @ r)
        trial = p + np.clip(step, -0.5, 0.5)
        if off(trial) @ off(trial) < r @ r:
            p, r, damp = trial, off(trial), damp / 3
        else:
            damp *= 4
        if damp > 1e12:
            break
    return [float("%.3g" % v) for v in np.exp(p)]


def main():
    if sys.argv[1:2] == ["pair"]:
        s, t, w = map(float, sys.argv[2:5])
        print(*("%.4f" % solve(s, t, w, False, n, 2)[1] for n in (40, 80)))
        return
    n = int(sys.argv[1]) if len(sys.argv) > 1 else 12
    for two_planes in (False, True):
        grid = np.array([(s, t, w) for t in THICK for s in GAP for w in WIDE if s <= 10.01 * t and w <= 17 * t])
        s, t, w = grid.T
        total, side, ground = np.array([solve(*row, two_planes, n) for row in grid]).T
        if two_planes:
            forms = {
                "betweenPlanes": (lambda p: p[0] * (s / (s + p[1])) ** p[2] * t ** p[3], (1, 1, 1, 0.2), ground),
                "facingBetweenPlanes": (lambda p: t / s * np.exp(-((p[0] * s / (t + 2)) ** 2)) + p[1] * (w / (w + s)) ** p[2] * np.exp(-p[3] * s), (1, 1, 0.5, 1), side),
            }
        else:
            forms = {
                "overPlane": (lambda p: p[0] * np.exp(-p[1] / s) + p[2] * (s / (s + p[3])) ** p[4] * t ** p[5], (0.5, 1, 1, 10, 0.3, 0.1), ground),
                "facingOverPlane": (lambda p: t / s * np.exp(-p[0] * s) + p[1] * w / (w + p[2] * s) + p[3] * (w / (w + s)) ** p[4] * np.exp(-p[5] * s), (0.1, 1, 3, 1, 0.3, 1), side),
            }
        for name, (form, start, wanted) in forms.items():
            scale = np.maximum(side, 0.05 * total) if wanted is side else total / 2
            p = fit(form, start, wanted, scale)
            error = 100 * np.abs(form(p) - wanted) / scale
            i = error.argmax()
            print(f"{name}: {p}  mean {error.mean():.1f} %, largest {error[i]:.1f} % at s {s[i]:g} t {t[i]:g} w {w[i]:g}, {len(grid)} points", flush=True)


if __name__ == "__main__":
    main()
