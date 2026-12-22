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
quarter turn, magnification) is a *master*. Then:

1. Each net gets a *home*. A net's home is the instance that draws all of its shapes, provided
   no shape of another net from outside that instance comes within the *reach* of any of them;
   otherwise it is the top. A labelled net whose label is unique, a field-solved net and every net
   within the reach of a field-solved one stay at the top.
2. Each master's shapes are split into *classes*: shapes that are one net at every instance. A
   class is *internal* when, at every instance, it is a whole net whose home is that instance.
3. Each master is extracted once, from one instance's shapes. Its network keeps every element
   with an internal end. Each other class such an element touches becomes a *port*: one node that
   stands for the net the class meets at each instance.
4. Every net that no master holds whole at every instance is extracted once more, in *context*,
   over its own shapes in the flat layout. That network keeps the elements between those nets,
   and the field solve is laid over it as in a flat run.
5. Each network is reduced to the deck's extraction type and kept to `pex_select`, as the flat
   network is.

The reach is decided by a table with one row per engine (`src/gpurify/hier_pex/routes.zig`). A new
engine does not compile until it has a row.

| Engine | Per master | Reach |
|---|---|---|
| Closed forms | yes | The coupling reach: `coupling_halo` thicknesses of the thickest conductor, at the nominal stack and every corner. Each element reads one region, two rectangles facing within the reach, or two overlapping plates. |
| Pattern tables | yes | Twice the farthest spacing any table row states: a piece reads its neighbourhood, and a coupling reads both of its ends'. |
| Field solve | no | The solve reads every solved conductor at once, so its nets and every net within the coupling reach of one stay in context. |
| Random walk | no | As the field solve. |

Because an internal net sees the same shapes in its master as in the flat layout, its resistance,
its capacitance to ground and its couplings are the flat run's at every placement. A coupling
between an internal net and a port can be split into different element pairs than in the flat
run, because the port's net is cut at the cell edge, so the hierarchical network equals the flat
one per net and per net pair, not element by element.

**What the run writes.** The run also builds the flat network of the same run from the masters
and the context: every master copied at each instance, each port on the first node of the net it
meets. The text report, `--format gpdb`, and the per-corner files of `-o` read this flat network.
Standard output holds the hierarchical netlist:

| Format | Holds |
|---|---|
| `--format spef` | One SPEF document per master, then the top's, in one stream; each opens with `*SPEF`. A master's internal net is `n<class>` (its nodes `n<class>:<index>`) and a port `p<class>`, listed under `*PORTS`. The top's document has a `*DEFINE X<i> "<master>"` per instance, then the nets extracted in context, named by their labels as the flat SPEF names them, each `*CONN` listing an `*I X<i>:p<class>` per instance port on it. With corners every value is the `min:typ:max` envelope of each document's own networks. |
| `--format dspf`, `--format spice` | A `.subckt` per master, its pins its ports, then the top's `.subckt` with an `X<i>` call per instance on the nodes its ports meet and the context's elements. Nodes are spelled as the flat writers spell them. A design with devices is refused: this netlist does not carry them yet. |

With `-o FILE`, the flat netlist of the same run goes to `FILE.flat` in the same format. A master
is named after its cell; a cell placed under several orientations gives masters named
`<cell>_R<degrees>`, with `_MX` for a reflection and `_X<mag>` for a magnification.

A top net with no label is refused in SPEF, as in a flat run. An internal net needs no label: a
label drawn inside a cell names that cell's net at every placement, which the flat file cannot
write (one label on several nets is an open).

When a hierarchical run cannot show its result equal to the flat one, PEX runs flat and the run
prints why on the error stream, for example:

```text
note: hierarchy: pex runs flat: `pex_reduce` rewrites the whole network
```

It runs flat for a deck with `connect soft_via`, `pex_exclude`, `pex_scale`, process effects,
`pex_device`, `pex_tsv`, `pex_substrate`, `pex_fill`, a `pex_reduce` line, a coupling threshold, a
`resistance path` or `mesh` line, `sensitivity` lines, a corner that edits shapes, `--loop`, or
`report p2p` and `report coupling`. It also runs flat for a layout that is not a cell library, has
several top cells or places nothing, reads a derived layer, or keeps a net with `pex_select` at
one placement of a cell and drops it at another; and when the flat run refuses the deck, so the
refusal is the flat run's own.

**Measured.** `tools/pex_hier_scale.py` measures both runs on an `n` x `n` array of a cell of six
shapes on two metals and a via, under the closed forms. It checks the hierarchical run's flat
network against the flat run's, byte for byte, and its SPEF for `n` x `n` instances of one master.

On one thread, ReleaseFast, CPU (`tools/pex_hier_scale.py <gpurify> <dir> 316`); every row
passed both checks:

| Leaves | Flat shapes | Flat, total | Flat peak | Hierarchical, total | Hierarchical peak | Flat gpdb | Hierarchical SPEF |
|---:|---:|---:|---:|---:|---:|---:|---:|
| 100 | 600 | 0.02 s | 10 MB | 0.01 s | 11 MB | 35,943 B | 3,222 B |
| 1,024 | 6,144 | 0.03 s | 26 MB | 0.05 s | 35 MB | 367,659 B | 21,726 B |
| 10,000 | 60,000 | 0.26 s | 183 MB | 0.34 s | 258 MB | 3,590,043 B | 210,224 B |
| 99,856 | 599,136 | 2.57 s | 1,796 MB | 3.21 s | 2,523 MB | 35,848,347 B | 2,187,056 B |

The hierarchical netlist is about a sixteenth of the flat one. The run itself is not faster yet:
it still loads and traces the flat layout, then builds the flat network from the masters, so it
takes about 1.25 times the flat run's time and 1.4 times its memory.

**Tested by** `tests/gpurify/hier_pex.zig`:

- The hierarchical netlist, flattened by a reference flattener written in the test, gives the flat
  run's resistance per net and capacitance per net pair to 1e-9 relative, at the nominal stack, at
  two corners, under `pex_select` and under `extraction cc`; so does the run's own flat network.
- The written hierarchical SPICE, flattened from its text, sums to the flat run's totals within
  the six decimals each card prints.
- N placements of a cell that nothing touches add N times the cell's own elements and change
  nothing else (1, 3 and 7 placements).
- A top wire planted within the reach of one instance's nets sends those nets to the context at
  every instance.
- 1 and 4 threads write the same bytes; a deck line from the list above runs flat and says why.

**In the deck.** Nothing changes in the deck.

```sh
gpurify pex chip.gds --deck d.deck --hierarchy hierarchical --format spef -o chip.spef > chip_hier.spef
```

**Status and limits.** Partial. Only the top cell's placements are instances: a cell's own
subtree is extracted inside its master, so a hierarchy several levels deep gives one level of
subcircuits. The hierarchical DSPF and SPICE carry no devices. The flat layout is still loaded
and its nets still traced, so the run's memory is the flat run's.
