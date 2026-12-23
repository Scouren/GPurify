# Hierarchical extraction

How GPurify extracts a layout built from cells placed many times, and how it writes the result
as a hierarchical netlist. The models are on the other PEX pages; this page says which nets are
extracted once per cell.

## Extracting by cell

### PEX-019: Hierarchical extraction and netlisting

**What it catches.** Nothing by itself: this is how PEX reads a layout made of cells. An extractor
that works on the hierarchy extracts a net inside a cell once, for every placement of the cell,
and writes a netlist with one subcircuit per cell instead of one flat network.

**How GPurify measures it.** By default PEX runs flat: the layout is flattened when it loads and
every net is extracted over the whole die. With `--hierarchy hierarchical` (on `pex` and `all`)
the top cell's placements become *instances*, and each cell under one orientation (reflection,
quarter turn, magnification) is a *master*. A cell the layout places once, below which some cell is
placed again, is looked through: its own shapes count as the top's, and its placements become the
instances. So a chip whose top places one block has the block's repeated cells as masters. A drawn layer's shape belongs to the instance whose
cell draws it. A derived layer (every conductor of the shipped decks is one) is computed flat, so
its shapes are owned by looks: a shape inside one instance belongs to it when the same shape sits
at the same place in every instance of the master, and to the top otherwise, as a rail merged
across cells does. Then:

1. Each net gets a *home*. A net's home is the instance that draws all of its shapes, provided
   no shape of another net from outside that instance comes within the *reach* of any of them,
   rectangle by rectangle;
   otherwise it is the top. A labelled net whose label is unique, a net on a plate of a
   recognised capacitor, a field-solved net and every net within the reach of a field-solved one
   stay at the top.
2. Each master's shapes are split into *classes*: shapes that are one net at every instance. A
   class is *internal* when, at every instance, it is a whole net whose home is that instance.
3. Each master is extracted once, from one instance's shapes. Its network keeps every element
   with an internal end. Each region of another class that such an element touches becomes a
   *port*: one node that stands, at each instance, for the node of the flat net at that place.
4. Every net that no master holds whole at every instance is extracted once more, in *context*,
   over its own shapes in the flat layout. That network keeps the elements between those nets,
   and the field solve is laid over it as in a flat run.
5. Each network is reduced to the deck's extraction type and kept to `pex_select`, as the flat
   network is.

The reach is decided by a table with one row per engine (`src/gpurify/hier_pex/routes.zig`). A new
engine does not compile until it has a row.

| Engine | Per master | Reach |
|---|---|---|
| Closed forms | yes | On one layer, `coupling_halo` thicknesses of that layer, at the nominal stack and every corner; between two layers, overlap; none for a `connect global` layer, which carries no element. Each element reads one region, two rectangles facing within the reach, or two overlapping plates. |
| Pattern tables | yes | Twice the farthest spacing any table row states: a piece reads its neighbourhood, and a coupling reads both of its ends'. With tables or a solve in the run, every pair of layers has the widest reach of the engines used. |
| Field solve | no | The solve reads every solved conductor at once, so its nets and every net within the coupling reach of one stay in context. |
| Random walk | no | As the field solve. |

Because an internal net sees the same shapes in its master as in the flat layout, its resistance,
its capacitance to ground and its couplings are the flat run's at every placement. A coupling
between an internal net and a port can be split into different element pairs than in the flat
run, because the port's net is cut at the cell edge, so the hierarchical network equals the flat
one per pair of nodes, not element by element.

**What the run writes.** The run also builds the flat network of the same run from the masters
and the context: every master copied at each instance, each port on the node it meets. The text report, `--format gpdb`, and the per-corner files of `-o` read this flat network.
Standard output holds the hierarchical netlist:

| Format | Holds |
|---|---|
| `--format spef` | A SPEF document per master and the top's. With `-o FILE` each master's is `FILE.cell.<master>` and standard output holds the top's alone; without it they share one stream, which a SPEF reader refuses, and a note says so. A master's internal net is `n<class>`, its nodes `n<class>:<index>`; a place on a net that leaves the cell is `p<class>`, listed under `*PORTS`, where couplings end. The top's document has a `*DEFINE X<i> "<master>"` per instance, then each net extracted in context as the flat file has it, value for value: a coupling into a cell ends on `X<i>/n<class>:<index>`. Every device terminal on a net is an `*I` in its `*CONN`, `M0:g` in the cell and `X<i>/M0:g` in the top, with a zero ohm `*RES` line tying it to the node it meets. With corners every value is the `min:typ:max` envelope of each document's own networks. |
| `--format dspf`, `--format spice` | A `.subckt` per master, its pins its ports, its cards its devices and its internal nets' elements; then the top's `.subckt` with an `X<i>` call per instance on the nodes its ports meet, the devices no master holds, and the context's elements. Nodes are spelled as the flat writers spell them; a top net with no label of its own is `n<number>`, the same name in every format and the number the flat file gives that net, and the top's SPEF header counts them. An internal net's `n<class>` is a number of its master, not of the flat file. |

A device belongs to the instance that extracts one of its terminals' nets, and is written once, in
the master, under the name of its place there (`M0`, `M1`; `XM0` for a model the deck calls a
[`subckt`](../deck/devices.md#models-that-are-subcircuits)): the hierarchy has no schematic names,
of nets either, so with a matched `--reference` the names of the two files can differ.
A terminal on a net the master does not extract has a pin of its own, `t<device>_<terminal>`, which
each call ties to the node that terminal sits on. When a device joins nets of two instances, or two
instances of a cell do not have the same devices with the same sizes, no one subcircuit can hold
them: the run writes its flat netlist instead, in every format, and says why:

```text
note: hierarchy: the netlist is flat: the devices of nfet differ between its placements X0 and X1, so no one subcircuit holds them
```

**Reading the SPEF.** A timer reads one document a file and takes each cell's into every instance of
it. In OpenSTA, on a Verilog netlist with the same instance and device names:

```text
read_spef -path X0 out.spef.cell.leaf
read_spef -path X1 out.spef.cell.leaf
read_spef top.spef
```

It warns once for each coupling that ends on a place `p<class>`, a name no pin of the cell has, and
keeps the capacitance, to ground.

OpenSTA follows a net's wires within one document: a net split at the cell boundary leaves the pins
inside the cell with no wire delay, and only `report_parasitic_annotation` says so. So a net that
leaves a cell is whole in the top's document, down to the device pins, and no net is in two.

With `-o FILE`, the flat netlist of the same run goes to `FILE.flat` in the same format. A master
is named after its cell; a cell placed under several orientations gives masters named
`<cell>_R<degrees>`, with `_MX` for a reflection and `_X<mag>` for a magnification.

An internal net needs no label: a label drawn inside a cell names that cell's net at every
placement, which the flat file cannot write (one label on several nets is an open).

When a hierarchical run cannot show its result equal to the flat one, PEX runs flat and the run
prints why on the error stream, for example:

```text
note: hierarchy: pex runs flat: `pex_reduce` rewrites the whole network
```

It runs flat for a deck with `connect soft_via`, `pex_exclude`, `pex_scale`, process effects,
`pex_device`, `pex_tsv`, `pex_substrate`, `pex_fill`, a `pex_reduce` line, a coupling threshold, a
`resistance path` or `mesh` line, `sensitivity` lines, a corner that edits shapes, `--loop`, or
`report p2p` and `report coupling`. It also runs flat for a layout that is not a cell library, has
several top cells or places nothing, or keeps a net with `pex_select` at
one placement of a cell and drops it at another; and when the flat run refuses the deck, so the
refusal is the flat run's own.

**Measured.** `tools/pex_hier_scale.py` measures both runs on an `n` x `n` array of a cell of six
shapes on two metals and a via, under the closed forms. It checks the hierarchical run's flat
network against the flat run's, byte for byte, and its SPEF for `n` x `n` instances of one master.

On one thread, ReleaseFast, CPU (`tools/pex_hier_scale.py <gpurify> <dir> 316`); every row
passed both checks:

| Leaves | Flat shapes | Flat, total | Flat peak | Hierarchical, total | Hierarchical peak | Flat gpdb | Hierarchical SPEF |
|---:|---:|---:|---:|---:|---:|---:|---:|
| 100 | 600 | 0.01 s | 11 MB | 0.01 s | 10 MB | 35,943 B | 3,226 B |
| 1,024 | 6,144 | 0.03 s | 27 MB | 0.01 s | 12 MB | 367,659 B | 21,730 B |
| 10,000 | 60,000 | 0.34 s | 183 MB | 0.13 s | 39 MB | 3,590,043 B | 210,228 B |
| 99,856 | 599,136 | 2.95 s | 1,796 MB | 1.06 s | 314 MB | 35,848,347 B | 2,187,060 B |

The largest array takes a third of the flat run's time and a sixth of its memory, and its netlist
is a sixteenth of the flat one. The gain is the array's: its cells touch nothing, so every net is
internal. The run still loads and traces the flat layout.

The same cells inside one block that the top places once give the same gain. Before the run looked
through such a block, the whole block was one master of one instance, and cost more than a flat run
(one thread, ReleaseFast, 99,856 cells, processor time):

| Run | Time | Peak | SPEF |
|---|---:|---:|---:|
| Flat | 3.1 s | 1,796 MB | 80,737,587 B |
| Hierarchical, the block as one master | 3.7 s | 2,452 MB | 80,737,896 B |
| Hierarchical, looked through | 1.5 s | 343 MB | 2,187,123 B |

**Placed logic.** Abutted standard cells keep almost no net internal. Extracting a cell once for each
*context* (the cell with all shapes around it within a distance, mirror images counted as one)
instead of once in all would not help, because placed and filled logic hardly repeats a context:

| sky130 block | Placed | Contexts at 0.2 µm | Contexts at 1 µm |
|---|---:|---:|---:|
| Logic, tap and fill | 25,422 | 25,203 | 25,368 |
| Logic cells of it | 13,260 | 13,229 | 13,255 |
| Before fill | 15,276 | 14,761 | 15,154 |

The block is a 32 x 32 register file, an ALU, a multiplier and a CRC, mapped by Yosys to
`sky130_fd_sc_hd` cells and placed by OpenROAD at 65 % utilisation. Routing is not counted, and
would only add contexts. The same count gives 6 on a 40 x 40 array of abutted NANDs, the number found by hand.

**Tested by** `tests/gpurify/hier_pex/root.zig`:

- The hierarchical netlist, flattened by a reference flattener written in the test, gives the flat
  run's elements per pair of nodes to 1e-9 relative, at the nominal stack, at two corners, under `pex_select` and under `extraction cc`; so does the run's own flat network.
- The written hierarchical SPICE, flattened from its text, sums to the flat run's totals within
  the six decimals each card prints.
- N placements of a cell that nothing touches add N times the cell's own elements and change
  nothing else (1, 3 and 7 placements).
- A coupling to a net with a region of its own in each instance lands on that region's node, in the
  network and in the SPEF, whose total for the net is the flat file's.
- A deck whose conductors and cuts are all derived layers, and the shipped sky130 deck on a placed
  transistor, give the flat network with the counted internal nets; the transistor is one card, with
  the flat card's model and sizes.
- 2 x 2 arrays of the PDKs' own cells on the shipped decks (a sky130 flip-flop abutted and 20 µm
  apart, gf180mcu and ihp_sg13g2 NANDs 20 µm apart) give the flat network, node by node, and each
  spaced cell's transistors once.
- A top wire planted within the reach of one instance's nets sends those nets to the context at
  every instance.
- 1 and 4 threads write the same bytes; a deck line from the list above runs flat and says why.

`tests/gpurify/hier_pex/placements.zig` places a block once, moved, turned and mirrored inside a
second block placed once: the cells it repeats are the masters, with the counted internal nets, and
the network is the flat run's. A block placed twice is itself the master. And on two placements the
parent draws over differently:

- A derived shape with the same box and corner count but a wider or a shallower notch at one
  placement is extracted in context, and the network is the flat run's.
- A transistor with another width or another model at one placement fits no hierarchical netlist;
  the reason names both placements, and `src/cli/tests/netlists.zig` holds the flat file written
  instead to the flat run's, byte for byte.

Against other tools (`-Dcomparison-tests`):

- OpenSTA reads the hierarchical SPEF of four sky130 NAND2, two of them on one strap, as it reads the
  flat one: each net's capacitance and reduced pi model and each pin's Elmore delay to 1e-4, with no
  pin unannotated (`tests/gpurify/hier_spef_sta.zig`).
- ngspice gives every net inside a cell the voltage the flat netlist gives it, to 1e-4, on
  parasitics alone (`tests/gpurify/ngspice/hier_pex.zig`), and sky130 NAND2 with their devices the
  same switching point and delays (`tests/gpurify/ngspice/called_models.zig`).

**In the deck.** Nothing changes in the deck.

```sh
gpurify pex chip.gds --deck d.deck --hierarchy hierarchical --format spef -o chip.spef > chip_hier.spef
```

**Status and limits.** Partial. The netlist has one level of subcircuits: a cell placed more than
once is a master with its whole subtree inside, and a cell placed once is looked through only when
something below it repeats. A cell whose nets lie closer to its neighbours' than the reach, as abutted standard
cells' do, keeps few or none of them internal: in 4 x 4 abutted arrays a sky130 NAND, an a21bo, a
gf180mcu NAND and an ihp_sg13g2 NAND and latch keep none, and a sky130 flip-flop's master holds 67
of the netlist's 19,946 cards. Such a block gains nothing over a flat run. The flat layout is still loaded and its
nets still traced.
