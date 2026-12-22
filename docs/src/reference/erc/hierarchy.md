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
hierarchical` (on `erc` and `all`), or the deck's `hierarchy hierarchical` line when the option is
left out, the rows of the per-cell kinds, today `floating_gate` and `fanout`, run cell by cell
instead:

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

When every ERC rule of the deck is of a per-cell kind (and there is no `measure` rule), the run
leaves out the flat layout and its net tracing altogether, unless something else reads them: LVS or
PEX, a flat DRC or a DRC rule that is not per cell, a top-cell label on a label layer, design intent,
currents, a power table or switching activity, a DEF layout, the reasons
[DRC-123](../drc/infrastructure.md#drc-123-hierarchical-processing) lists. Shape numbers then come
from the hierarchy: a layer's first number is the count of shapes the top cell places on lower
layers, and a placement's shapes follow its cell's own shapes in the order the flat run walks them,
the numbering hierarchical DRC uses. MOS channels are checked against their source and drain
conductors cell by cell, as the flat extraction checks them. When the cells cannot give the flat
answer without the flat layout (placements that overlap, which the extraction merges into their
parent, have no numbers of their own), the layout is flattened after all and the run says why:

```text
note: hierarchy: the flat layout is built: ERC's rules could not be checked cell by cell without it: hierarchical LVS expanded overlapping placements into their parents, and without the flat layout their shapes have no flat ids
```
`tools/erc_hier_scale.py` measures both on an `n` x `n` array of a cell of four transistors (17
shapes) under a deck of the two per-cell kinds. It checks each report against the construction (two
floating gates and one fan-out finding per placement) and the two reports against each other. Runs on
21 December 2026, a ReleaseFast build of this change over commit `a57d06d`, one thread, on a shared
4-core machine with 15 GB; every report held exactly the constructed findings, and every
hierarchical run left out the flat layout:

| Placements | Flat shapes | Flat, total | Flat peak | Hierarchical, total | Hierarchical peak |
|---:|---:|---:|---:|---:|---:|
| 100 | 1,700 | 0.02 s | 12 MB | 0.02 s | 9 MB |
| 1,024 | 17,408 | 0.10 s | 34 MB | 0.01 s | 10 MB |
| 10,000 | 170,000 | 0.77 s | 235 MB | 0.03 s | 24 MB |
| 99,856 | 1,697,552 | 9.59 s | 2,316 MB | 0.27 s | 152 MB |
| 1,000,000 | 17,000,000 | not run | not run | 2.77 s | 1,055 MB |

The flat run grows with the flat shape count, about 1.4 KB of peak memory per shape; at a million
placements it would need about 23 GB and was not run. The hierarchical run's time and memory grow
with its findings (three per placement here, each placed and written to the report), not with the
shapes.

**In the deck.** The deck's whole-run [`hierarchy`](../deck/hierarchy.md) line selects the mode for
ERC as it does for DRC; `--hierarchy` wins when both are given.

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

**Status and limits.** Partial. Two kinds run per cell; the other kinds run on the flat nets, and a
deck holding any of them builds the flat layout, so its memory and time follow the flat shape
count. Kinds not yet per cell, and why: the antenna kinds measure each gate group per etch-stage
piece of a net, merging each layer into figures, and place a finding at the centre of the group's
lowest gate rather than at the net's lowest shape, so they need their own anchoring and a proof that
a closed net's stage pieces merge with nothing outside the cell; the well and tie kinds merge wells
and taps over the whole layer, where a cell's well may merge with its parent's; the voltage and supply
kinds take a net's voltage through device channels from the top's labelled supplies. Of the shipped
decks, sky130 checks every rule flat in a hierarchical run because it states `connect global psub`
(the substrate is one net through every cell, and every NMOS body is on it) and `lvs blackbox`;
ihp_sg13g2 because its derived layers read texts (`with_text`), and under `layout text_depth top` a
cell's figure takes its text from the top cell, outside it. Both answers come from hierarchical LVS's
extraction, which these decks flatten too. A finding names a flat
shape, not an instance path. `--hierarchy tiled` is refused for ERC, and so is `--hierarchy` on a
netlist alone.

**Sources.** KLayout's deep mode (hierarchical net tracing); Siemens Calibre PERC, public product
material (rule checks per cell master).
