# Hierarchical ERC

How GPurify runs electrical rules on a layout built from cells placed many times. The checks
themselves are on the other ERC pages; this page says which of them run once per cell.

## Running by cell

### ERC-I1: Hierarchical ERC

**What it catches.** Nothing by itself: this is how ERC reads a layout made of cells. A checker
that works on the hierarchy judges a net inside a cell once, for every placement of the cell,
instead of once per placement.

**How GPurify measures it.** By default ERC runs flat: the layout is flattened when it loads, its
nets are traced over the whole die, and every rule reads those nets. With `--hierarchy
hierarchical` (on `erc` and `all`), the rows of the per-cell kinds, today `floating_gate` and
`fanout`, run cell by cell instead:

1. Each cell's nets are traced in the cell alone, as hierarchical LVS traces them
   ([LVS-010](../lvs/compare.md#lvs-010-circuit-without-partner)).
2. A net that no placement joins to anything outside its cell is a *closed* net. Its polygons and
   device terminals all lie in the cell, so it is the same net at every placement. The rows run
   once on the cell's closed nets, and each finding is moved to every placement of the cell, at
   that placement's lowest shape of the net.
3. The nets that cross a cell boundary are traced once through every placement, arrays, mirrors
   and quarter turns included, and the rows run once on them.

A kind runs this way only when its verdict on a net reads nothing but that net: its polygons, the
devices with a terminal on it and its label. Every other kind runs on the flat nets, as in a flat
run. Each kind's route and the reason for it are listed in `src/gpurify/hier_erc/kinds.zig`; a
new kind does not compile until it has one.

| Route | Kinds | Why |
|---|---|---|
| Per cell | `floating_gate`, `fanout` | The verdict on a net reads only its own terminals, and each finding sits at the net's lowest shape |
| Flat | the antenna kinds | Per net, but each finding sits on a piece of the net at one etch stage |
| Flat | `unconnected_pin`, the well and tie kinds | They count and merge shapes over a whole layer |
| Flat | the voltage, path, driver and supply kinds | Voltages and paths run through device channels from the top's labelled supplies, across cells |
| Flat | every other kind | Whole-net sums, network solves, simulations, die-wide windows, pads and clamps across the die, device groups |

The report is the flat report, byte for byte: the same findings, points, shape numbers and
examined counts. When the run cannot show a cell's result equal to the flat one, every ERC rule
runs flat and the run prints why on the error stream, for example:

```text
note: hierarchy: erc runs flat: the deck states a global layer, one net across every cell
```

It runs flat for a deck that states a global layer, a soft via, `lvs lde`, a black box, texts
read below the top cell or rewritten, or a derived layer that reads texts, cells, placements or the
extent (the cases hierarchical LVS also flattens). It also runs flat for a cell that brings in a
child's shapes and has a net drawn only on derived layers, for a device whose terminal sits on a
child's net that its cell never joins, and for a shape whose placed copy is not exactly one flat
shape.

The flat layout is still loaded and its nets still traced, since the flat kinds and the shape
numbers of the report read them, so a hierarchical run is no faster than a flat one yet.
`tools/erc_hier_scale.py` measures both on an `n` x `n` array of a cell of four transistors (17
shapes) under a deck of the two per-cell kinds. It checks each report against the construction (two
floating gates and one fan-out finding per placement) and the two reports against each other. Runs on
20 December 2026, the ReleaseFast build of commit `6ab43cb`, one thread, on a shared 4-core machine
with 15 GB (load average 5.5 to 8.0); every report held exactly the constructed findings:

| Placements | Flat shapes | Flat, total | Flat peak | Hierarchical, total | Hierarchical peak |
|---:|---:|---:|---:|---:|---:|
| 100 | 1,700 | 0.01 s | 13 MB | 0.01 s | 12 MB |
| 1,024 | 17,408 | 0.05 s | 34 MB | 0.06 s | 33 MB |
| 10,000 | 170,000 | 0.57 s | 236 MB | 0.58 s | 228 MB |
| 99,856 | 1,697,552 | 7.62 s | 2,316 MB | 8.16 s | 2,262 MB |

Both runs grow with the flat shape count, at about 1.4 KB of peak memory per flat shape; the
next size, a million placements, would need about 23 GB either way and was not run.

**In the deck.** Nothing changes in the deck. The deck's `hierarchy` line steers DRC alone.

```sh
gpurify erc chip.gds --deck d.deck --hierarchy hierarchical
```

A cell `N` holds one NMOS transistor whose gate net reaches only the gate. The top places it as
drawn, reflected and turned a quarter. With a deck holding
`rule fg floating_gate(; labels_are_ports: false)`, the flat and the hierarchical run print the
same report; the cell's net is judged once and its finding moved to each placement:

```text
rules:
  fg: ran, examined 3 shapes, found 3 violations
```

**Status and limits.** Partial. Two kinds run per cell; the other kinds run on the flat nets. The
flat layout is always built, so memory and time follow the flat shape count. A finding names a flat
shape, not an instance path. `--hierarchy tiled` is refused for ERC, and so is `--hierarchy` on a
netlist alone.

**Sources.** KLayout's deep mode (hierarchical net tracing); Siemens Calibre PERC, public product
material (rule checks per cell master).
