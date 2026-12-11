# How GPurify scales

GPurify flattens a layout when it reads it and checks the flat shapes in memory on one machine.
This page shows how long that takes and how much memory it needs as a layout grows from ten
thousand shapes to a million, beside KLayout running the same rules on the same files, and where
the growth stops on one small machine.

## What is measured

The benchmark builds synthetic layouts, so that the right answer is known before any checker
runs. Each layout is a square die of blocks. A block is an array of 1000 nm tiles, and each tile
holds a 400 nm metal square with a 200 nm via 100 nm inside it. The file is hierarchical: tiles are
placed in blocks by arrays, and blocks in the die by arrays and single placements, so a layout of a
million shapes is a few kilobytes of GDSII.

The deck has six rules: metal width at least 100 nm, metal spacing at least 100 nm, via enclosure
by metal at least 20 nm, metal area at least 0.04 µm², and metal density per block-sized window
between 0.08 and 0.5. The tiles meet every rule with margin. A few blocks, chosen from the seed,
carry one defect each: a bar too narrow, two squares too close, a via too near its metal's edge, a
square too small, an empty block (too sparse) or a block of large squares (too dense). The
generator records where it drew each defect, and that list is the expected report.

Every run is checked against that list: each defect must be reported once, by its rule, at a point
inside the defect, and nothing else may be reported. A run that gives any other answer fails the
benchmark. KLayout runs the same six rules in its flat, tiled and deep modes, and its findings are
held to the same list.

Each size is run on one thread and on every thread. Times are wall times. GPurify's are split into
phases: reading the file and the deck, flattening, tracing nets, the checks, and writing the text
report. KLayout's time is the whole process, from start to exit, reading included. Memory is the
peak resident memory of the run.

## How to run it

Inside the development shell:

```text
nix develop -c zig build bench-e2e
```

Inside the comparison shell, with KLayout beside GPurify:

```text
nix develop .#comparison -c zig build bench-e2e -Dcomparison-tests=true
```

Options go after `--`: `--seed n`, `--max-shapes n` to stop the sweep early, `--reserve-gb n` (the
memory left free for other work, 6 GB by default), `--klayout-max-shapes n` (KLayout runs up to
10 million shapes by default) and `--wide-fill` (draw each dense block as one wide square, see
below). `zig build synth -- --seed n --shapes n --out dir` writes one layout, its deck, the KLayout
script and the expected list, to check by hand.

The sweep aims at 10⁴, 10⁵, 10⁶, 3·10⁶, 10⁷, 3·10⁷, 10⁸, 3·10⁸ and 10⁹ shapes. Before each size it
stops if the size would not fit: when the last size's peak memory, scaled by the shape count,
exceeds the memory available beyond the reserve, or when the layout is past GPurify's limit of
2²⁸ (268,435,456) flat polygons. It says which limit stopped it. GPurify is run on the first layout
past the polygon limit in any case, and must refuse it before using any memory.

## Measured on one machine

The machine has 4 CPU cores, 15 GB of memory and no GPU. The numbers below are from two runs of
the benchmark on 10 and 11 December 2026, at commit `6cb9761`, with seed 1 and KLayout 0.30.12.
Other work was running on the machine at the same time (load average 2.6 to 5), so the times carry
noise; where the two runs differ, both are given.

| Flat shapes | GPurify, 1 thread | GPurify, 4 threads | GPurify peak memory | KLayout flat, 1 thread | KLayout tiled, 4 threads | KLayout deep, 4 threads | KLayout peak memory |
|---:|---:|---:|---:|---:|---:|---:|---:|
| 9,213 | 0.05 s | 0.05 s | 47 MB | 1.4 to 1.6 s | 1.3 to 1.5 s | 1.2 to 1.4 s | 413 to 417 MB |
| 90,761 | 0.53 s | 0.52 to 0.53 s | 405 MB | 2.2 to 2.4 s | 1.9 to 2.1 s | 1.4 to 1.7 s | 417 to 470 MB |
| 949,817 | 6.4 to 6.5 s | 6.4 to 6.5 s | 4,061 MB | 9.9 to 10.1 s | 9.5 to 10.5 s | 2.1 to 2.5 s | 431 to 942 MB |

Every run of both tools at every size reported exactly the injected list: eight violations.

At 949,817 shapes GPurify spent 6.2 to 6.3 s in the checks, 0.15 s flattening, 0.02 s tracing nets,
and under a millisecond reading the file and writing the report. The checks are the whole cost.

The sweep stopped at 3·10⁶ shapes (2,849,817), on memory: a million shapes peaked at 4.0 GB, so
this size would need about 13.7 GB, and 8.5 to 8.8 GB was available beyond the 6 GB reserve. Both
runs then confirmed the polygon limit: GPurify refused the 3·10⁸ layout (297,649,817 shapes)
before allocating. On this machine and this deck the memory limit comes two orders of magnitude
before the polygon limit.

## What the numbers say

Where GPurify is faster: up to about a hundred thousand shapes it finishes before KLayout has
started, since KLayout spends over a second starting up. At a million shapes it is 1.5 times as fast
as KLayout's flat and tiled modes.

Where GPurify is slower or worse:

- **KLayout's deep mode is 2.6 to 3.1 times as fast** at a million shapes (2.1 to 2.5 s against 6.4
  s). Deep mode checks each repeated cell once instead of every placement, and these layouts repeat
  one tile a million times. GPurify checks every flat shape.
- **GPurify needs five to nine times the memory.** At a million shapes it peaked at 4.1 GB, about 4.3 KB per
  shape, against 0.43 GB for KLayout deep and at most 0.94 GB for KLayout flat or tiled. That is
  what stops the sweep at 3·10⁶ shapes on a 15 GB machine. The peak grows with the number of rules:
  each rule's working memory is kept until the last rule finishes, so a deck with more rules
  reaches the limit sooner.
- **More threads do not help.** Four threads ran no faster than one at any size. GPurify
  spreads only a few steps over threads, such as the distances between candidate shape pairs, and
  on this deck the time goes to steps that run on one thread.
- **The time grows faster than the shape count.** Ten times the shapes took 10 times as long from
  10⁴ to 10⁵ shapes, and 12 times as long from 10⁵ to 10⁶.

### A cliff: one wide shape

With `--wide-fill` each dense block is one square nearly as wide as the block, instead of an array
of squares. The answer stays the same, and both tools still report exactly the injected list, but
GPurify's time changes. Width, enclosure and area rules look up which drawn shapes lie under each
merged shape by scanning every rectangle in a vertical band as wide as the query plus the widest
rectangle on the layer. One block-wide square widens that band for every query, so the work grows
with the square of the shape count.

Two runs on 11 December 2026 at commit `a4c3f2d`, seed 1, on the same machine, under heavier
load from other work (load average 2.5 to 7.6):

| Flat shapes | GPurify, 1 thread | GPurify, 4 threads | GPurify peak memory | KLayout flat, 1 thread | KLayout tiled, 4 threads | KLayout deep, 4 threads |
|---:|---:|---:|---:|---:|---:|---:|
| 8,890 | 0.06 to 0.08 s | 0.06 to 0.07 s | 42 MB | 1.6 to 1.7 s | 1.7 s | 1.5 to 1.8 s |
| 87,626 | 1.7 to 2.0 s | 1.7 to 1.9 s | 388 MB | 2.6 to 2.7 s | 2.6 to 2.8 s | 1.7 to 2.0 s |
| 939,818 | 119 to 120 s | 108 to 123 s | 4,091 MB | 12.3 to 13.9 s | 11.1 to 13.3 s | 2.4 to 3.1 s |

At a million shapes GPurify takes about 19 times as long as on the layout drawn with arrays of
squares (6.4 s), and 8 to 11 times as long as KLayout's flat and tiled modes. KLayout's own times
grow by at most 40%, under heavier load. GPurify's checks take all of it: 108 to 123 s of the run.

The layouts differ only in how the dense blocks are drawn. A layout with one large shape on a
layer, such as a pad, a plate or a power strap, is checked this slowly by these three rules.

## What these numbers do not show

- No GPU: the machine has none, so every number here is CPU time.
- One synthetic deck of six rules, on layouts that repeat one tile. Real designs repeat less, and
  real decks hold hundreds of rules, which raises GPurify's peak memory further.
- No public design was measured.
- Sizes past three million shapes were not run, so nothing here says how GPurify behaves at 10⁷
  shapes or more.

## Related

- [CPU and GPU](cpu-and-gpu.md)
- [How distances are measured](measuring.md)
- [Density checks](../reference/drc/density.md)
