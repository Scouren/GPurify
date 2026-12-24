# How GPurify scales

GPurify flattens a layout when it reads it and checks the flat shapes in memory on one machine.
This page shows how long that takes and how much memory it needs as a layout grows from ten
thousand shapes to ten million, beside KLayout running the same rules on the same files, and where
the growth stops on one small machine. It then shows the hierarchical run, which checks each cell
once and, for a deck of local rules only, never builds the flat layout, up to a billion shapes.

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
below), `--hierarchy` (also run the DRC cell by cell) and `--local` (only the four local rules, flat
and cell by cell, KLayout in deep mode only; see [Checking cell by cell](#checking-cell-by-cell)).
`zig build synth -- --seed n --shapes n --out dir` writes one layout, its deck, the KLayout script
and the expected list, to check by hand.

The sweep aims at 10⁴, 10⁵, 10⁶, 3·10⁶, 10⁷, 3·10⁷, 10⁸, 3·10⁸ and 10⁹ shapes. Before each size it
stops if the size would not fit: when the last size's peak memory, scaled by the shape count,
exceeds the memory available beyond the reserve, or when the layout is past GPurify's limit of
2²⁸ (268,435,456) flat polygons. It says which limit stopped it. GPurify is run on the first layout
past the polygon limit in any case, and must refuse it before using any memory.

## Measured on one machine

The machine has 4 CPU cores, 15 GB of memory and no GPU. Other work was running on it during
every run below (the load average is given with each table), so the times carry noise; where two
runs differ, both are given. Seed 1, KLayout 0.30.12.

### Now

GPurify: two runs on 11 December 2026, at commits `c5c82b2` and `39f9bff` (the second changes
nothing this deck runs), load average 10.9 to 17.0, with `--reserve-gb 8` and `--max-shapes
10000000`. KLayout: the runs at commit `15c12b2` that day (load average 5.0 to 8.1), since its
side did not change; it was not run again under the heavier load.

| Flat shapes | GPurify, 1 thread | GPurify, 4 threads | GPurify peak memory | KLayout flat, 1 thread | KLayout tiled, 4 threads | KLayout deep, 4 threads | KLayout peak memory |
|---:|---:|---:|---:|---:|---:|---:|---:|
| 9,213 | 0.05 s | 0.05 s | 11 to 13 MB | 1.7 to 2.0 s | 1.4 to 1.7 s | 1.4 to 1.9 s | 401 to 407 MB |
| 90,761 | 0.51 to 0.52 s | 0.52 to 0.54 s | 48 to 49 MB | 2.0 to 2.8 s | 2.2 to 3.1 s | 1.5 to 2.1 s | 409 to 457 MB |
| 949,817 | 6.4 to 6.9 s | 6.2 to 6.7 s | 409 MB | 11.7 to 12.0 s | 11.9 to 15.3 s | 3.5 to 4.6 s | 422 to 918 MB |
| 2,849,817 | 20.4 to 20.7 s | 18.2 to 21.5 s | 1,202 MB | 29.0 to 32.0 s | 20.4 to 37.8 s | 5.9 to 10.2 s | 421 to 1,544 MB |
| 9,649,817 | 69.6 to 74.9 s | 81.8 to 82.4 s | 4,039 MB | 105.2 s | 55.4 s | 14.9 s | 422 to 4,325 MB |

Every run of both tools at every size reported exactly the injected list: eight violations. The
report is the same bytes on one thread and on four, and the same bytes as before the changes
below, at a million shapes on both layouts.

At 949,817 shapes GPurify spent 6.0 to 6.7 s in the checks, 0.15 to 0.19 s flattening, 0.02 s
tracing nets, and under 10 ms reading the file and writing the report. Flattening now ends with one
copy of the store into the run's memory, sized exactly; at ten million shapes it took 1.4 to 2.0 s,
where it took 1.0 to 1.2 s before that copy, under lighter load.

Both runs stopped after 10⁷ shapes because `--max-shapes` said so. Ten million shapes peaked at
4.0 GB, so 3·10⁷ (30,389,817 shapes) would need about 13.3 GB: more than this machine has free
beside its other work, so it was not run. At commit `15c12b2` the sweep reached the same stop on
memory, and both runs confirmed the polygon limit: GPurify refused the 3·10⁸ layout (297,649,817
shapes) before allocating.

At commit `15c12b2`, the step before this one, GPurify peaked at 477 MB at a million shapes,
1,408 MB at 2,849,817 and 4,738 MB at ten million (527, 518 and 515 bytes a shape); now 409, 1,202
and 4,039 MB (452, 442 and 439 bytes a shape).

### Before: the baseline

Two runs on 10 and 11 December 2026 at commit `6cb9761`, load average 2.6 to 5, with the default
6 GB reserve. A run at commit `86074cb`, just before the changes, gave the same picture at a million
shapes: 7.2 s on one thread and 4,062 MB.

| Flat shapes | GPurify, 1 thread | GPurify, 4 threads | GPurify peak memory | KLayout flat, 1 thread | KLayout tiled, 4 threads | KLayout deep, 4 threads | KLayout peak memory |
|---:|---:|---:|---:|---:|---:|---:|---:|
| 9,213 | 0.05 s | 0.05 s | 47 MB | 1.4 to 1.6 s | 1.3 to 1.5 s | 1.2 to 1.4 s | 413 to 417 MB |
| 90,761 | 0.53 s | 0.52 to 0.53 s | 405 MB | 2.2 to 2.4 s | 1.9 to 2.1 s | 1.4 to 1.7 s | 417 to 470 MB |
| 949,817 | 6.4 to 6.5 s | 6.4 to 6.5 s | 4,061 MB | 9.9 to 10.1 s | 9.5 to 10.5 s | 2.1 to 2.5 s | 431 to 942 MB |

The sweep stopped at 3·10⁶ shapes: a million shapes peaked at 4.0 GB, about 4.3 KB per shape, so
this size would have needed about 13.7 GB.

## What the numbers say

Where GPurify is faster: up to about a hundred thousand shapes it finishes before KLayout has
started, since KLayout spends over a second starting up. At a million shapes it is 1.7 to 1.9 times
as fast as KLayout's flat mode, and at ten million 1.3 to 1.5 times as fast.

Where GPurify needs less memory: under KLayout flat's at every size measured, 409 MB against 783
to 918 MB for flat and tiled at a million shapes, and 4.0 GB against 4.3 GB for flat at ten
million (439 against 470 bytes a shape).

Where GPurify is slower or worse:

- **KLayout's deep mode is faster, and the gap grows with size:** 1.3 to 2.0 times as fast at a
  million shapes, 4.7 to 5.5 times at ten million (14.9 s against 70 to 82 s). Deep mode checks
  each repeated cell once instead of every placement, and these layouts repeat one tile ten million
  times. GPurify checks every flat shape. KLayout's tiled mode, on four threads, is also faster at
  ten million shapes (55 s).
- **KLayout tiled and deep need less memory at ten million shapes:** 2.4 GB tiled and 0.42 GB
  deep, against GPurify's 4.0 GB. GPurify needs about 440 to 450 bytes per shape at every size
  from 10⁶ up: the flat store (106 bytes a shape here), the nets (about 21), and the largest rule's
  working memory. On this deck that is the via enclosure, which holds both layers validated and
  the metal merged. Each rule frees its own memory before the next starts, so a deck with more
  rules does not raise the peak; a test in the default suite holds it, with the measure rules too.
  Before these changes every rule's working memory was kept until the stage ended, and the peak was
  4.3 KB per shape; a boolean such as the merge then also held its operands, a builder and a store
  of its result at once, 74 bytes a shape more at the peak.
- **More threads did not help on the shared machine.** Four threads ran no faster than one at any
  size. Before the rule scheduler, the work inside one rule ran on one thread: at a million shapes
  the parts spread over threads took about 11 ms of the 6.9 s check. The flat DRC stage now runs
  its rules concurrently on one worker per thread. A large local rule (width, spacing, enclosure,
  area) is split into regions of whole halo clusters. Each worker reuses one scratch and empties
  it between tasks. The report is the same bytes at any thread count and any task order, and
  tests check this.

  The machine was shared with other jobs, and the kernel gave this run about one core whatever its
  thread count: each task's wall time was 4.5 times its thread CPU time on four threads, against
  1.2 on one. Wall time therefore shows no speed-up. Thread CPU time at a million shapes was 5.4 s
  on one thread and 6.0 s on four; clustering the split rules costs the extra 11 %. Scheduling the
  measured tasks on four free cores gives a critical path of 1.6 s, 3.3 times faster than one
  thread; this is a projection, not a measurement. The two density rules, about 0.95 s each, are
  not split and set that bound. Peak memory at a million shapes rose from 409 MB to 688 MB on
  four threads, because the rules running at once hold their working memory together. With w
  workers the peak is at most the sum of the w largest rules' working memory. A test in the
  default suite holds that bound for rules that run whole; it does not yet cover split rules.
- **The time still grows a little faster than the shape count.** Ten times the shapes took 12 to 13.5
  times as long from 10⁵ to 10⁶, then 2.9 to 3.2 times as long for three times the shapes, and 3.4
  to 4.5 times as long for 3.4 times (under heavier load than the earlier runs, which gave 3.8 to
  4.1). Counted in instructions (callgrind, 9·10⁴ to 2.7·10⁵ shapes),
  the work grows as n log n: 3.12 times the instructions for 3.00 times the shapes, and no function
  more than 3.64 times (the overlap lookup, whose depth grows with log n). The rest of the wall-time
  growth was not traced; cache misses on the larger tables are the likely cause, unmeasured.
  Before, the overlap lookup scanned a vertical band of the layer for every query, which on this
  layout grows as the square root of the shape count per query.

### A cliff, removed: one wide shape

With `--wide-fill` each dense block is one square nearly as wide as the block, instead of an array
of squares. The answer stays the same, and both tools still report exactly the injected list.

Before, GPurify's width, enclosure and area rules looked up which drawn shapes lie under each merged
shape by scanning every rectangle in a vertical band as wide as the query plus the widest rectangle
on the layer. One block-wide square widened that band for every query, so the work grew with the
square of the shape count. Two runs on 11 December 2026 at commit `a4c3f2d` (load average 2.5 to
7.6):

| Flat shapes | GPurify, 1 thread | GPurify, 4 threads | GPurify peak memory | KLayout flat, 1 thread | KLayout tiled, 4 threads | KLayout deep, 4 threads |
|---:|---:|---:|---:|---:|---:|---:|
| 8,890 | 0.06 to 0.08 s | 0.06 to 0.07 s | 42 MB | 1.6 to 1.7 s | 1.7 s | 1.5 to 1.8 s |
| 87,626 | 1.7 to 2.0 s | 1.7 to 1.9 s | 388 MB | 2.6 to 2.7 s | 2.6 to 2.8 s | 1.7 to 2.0 s |
| 939,818 | 119 to 120 s | 108 to 123 s | 4,091 MB | 12.3 to 13.9 s | 11.1 to 13.3 s | 2.4 to 3.1 s |

Now the lookup walks a tree of bounding boxes over the rectangles sorted by left edge, and skips a
whole subtree whose box misses the query. A wide rectangle widens the boxes of its own ancestors
only, so it adds a few boxes to each query and not a band. Two runs at commit `15c12b2` (load
average 4.0 to 7.4; KLayout ran in one, up to a million shapes):

| Flat shapes | GPurify, 1 thread | GPurify, 4 threads | GPurify peak memory | KLayout flat, 1 thread | KLayout tiled, 4 threads | KLayout deep, 4 threads |
|---:|---:|---:|---:|---:|---:|---:|
| 8,890 | 0.06 to 0.11 s | 0.05 s | 12 to 14 MB | 1.8 s | 1.9 s | 1.7 s |
| 87,626 | 0.42 to 0.56 s | 0.41 to 0.50 s | 54 to 55 MB | 2.6 s | 2.5 s | 1.7 s |
| 939,818 | 5.4 to 6.0 s | 5.6 to 5.9 s | 474 to 477 MB | 12.3 s | 12.8 s | 4.4 s |
| 2,839,818 | 19.3 to 20.3 s | 17.9 to 20.2 s | 1,409 to 1,410 MB | | | |
| 9,639,818 | 71.5 s | 65.6 s | 4,740 MB | | | |

The second run stopped before ten million shapes, with 12.4 GB available at its start. One run at
commit `39f9bff` (load average 9.5 to 10.9, GPurify only) gave 5.7 to 6.5 s and 402 MB at 939,818
shapes, 19.1 to 20.3 s and 1,195 MB at 2,839,818, and 77.4 to 78.4 s and 4,032 MB at 9,639,818.
The wide layout takes the same time and memory as the array layout, within the noise, at every
size. A test in the
default suite holds this: on the lookup's own count of boxes and rectangles tested, an array of
squares with one wide rectangle added must cost at most three times the array alone.

## Checking cell by cell

With `--hierarchy hierarchical` the local rules run once per cell and orientation
([DRC-123](../reference/drc/infrastructure.md#drc-123-hierarchical-processing)). Whether the flat
layout is built depends on the deck. The six-rule deck above holds two density rules, which run on
the flat layout, so the hierarchical run still flattens and keeps the flat layout's memory. With
`--local` the deck has only the four local rules, so the hierarchical run builds no flat layout and
reads the hierarchy alone.

Runs on 11 December 2026 at commit `aea3453`, seed 1, on the same machine with other work running.
The load average is given beside each table; the small times are noise. Every run reported exactly
the injected list (eight violations with the density rules, six without).

The six-rule deck, `--hierarchy` (load average 5.1 to 5.2):

| Flat shapes | Flat, checks / total, 1 thread | Flat peak | Cell by cell, checks / total, 1 thread | Cell by cell peak |
|---:|---:|---:|---:|---:|
| 9,213 | 0.05 / 0.06 s | 11 to 13 MB | 0.02 / 0.02 s | 12 to 13 MB |
| 90,761 | 0.60 / 0.61 s | 55 to 56 MB | 0.20 / 0.21 s | 47 MB |
| 949,817 | 6.0 to 6.6 / 6.2 to 6.8 s | 479 MB | 2.1 / 2.2 s | 386 MB |

At 949,817 shapes both runs hold 111 MB after flattening and 130 MB after tracing nets, of which
the flat layout's own columns are 144 MB of capacity. The hierarchical run's peak is the flat
layout plus the two density rules' working memory, freed rule by rule as in the flat run; the four
local rules add almost nothing.

The four local rules, `--local` (load average 5.1 to 9.6):

| Flat shapes | GPurify flat, 1 / 4 threads | GPurify flat peak | GPurify cell by cell, 1 / 4 threads | Cell by cell peak | KLayout deep, 4 threads | KLayout deep peak |
|---:|---:|---:|---:|---:|---:|---:|
| 9,213 | 0.04 s | 10 to 12 MB | under 0.01 s | 9 MB | 1.7 s | 402 MB |
| 90,761 | 0.37 to 0.40 s | 54 MB | under 0.01 s | 9 MB | 1.7 s | 406 MB |
| 949,817 | 4.9 to 5.0 s | 476 MB | under 0.01 s | 9 MB | 1.9 s | 420 MB |
| 2,849,817 | 13.3 to 15.3 s | 1,407 MB | under 0.01 s | 9 MB | 1.8 s | 419 MB |
| 9,649,817 | 52.5 to 55.4 s | 4,737 MB | under 0.01 s | 9 MB | 2.1 s | 419 MB |
| 30,389,817 | not run: memory | | under 0.01 s | 9 MB | 1.6 s | 420 MB |
| 100,789,817 | not run: memory | | under 0.01 s | 9 MB | 1.9 s | 421 MB |
| 297,649,817 | refused: past 2²⁸ | | under 0.01 s | 10 MB | 1.8 s | 425 MB |
| 1,003,489,817 | refused: past 2²⁸ | | under 0.01 s | 8 MB | not run | |

The last row is from the earlier run at commit `9aed318` (load average 9.6 to 15.5), whose rows
for the other sizes gave the same cell-by-cell answers and the same times to within the noise.

Past the flat limit there is no flat run to compare with: the flat run refused each of those sizes
before allocating, and the cell-by-cell report was held to the generator's injected list, as every
other run is. KLayout deep, an independent checker, found the same list at every size it ran; the
comparison build checks this at ten million shapes and on an array whose tiles interact
(`tests/gpurify/hier_klayout.zig`).

What this shows and what it does not:

- **These layouts are the best case.** The tiles do not touch each other, so every cell is checked
  once and each finding is moved to its placements; the work and the memory follow the number of
  distinct cells, not the shape count. Arrays whose elements interact are measured in
  [Interacting arrays](#interacting-arrays) below.
- **The numbers here include no file of real size.** These layouts are arrays of a few cells, so
  their GDSII is small and reading it costs nothing. A real layout of that size has far more
  distinct geometry.
- **A real deck still builds the flat layout.** Each shipped deck (asap7, gf180mcu, ihp_sg13g2,
  sky130) holds density and other rules that run on the flat layout, and rules on derived layers
  ([Which shipped rules still need the flat layout](#which-shipped-rules-still-need-the-flat-layout)).
  Any one of them makes the run flatten, and the run then has the flat limits above. The run says
  which rule made it flatten.
- **The bound without the flat layout is 2³² − 1 shapes,** counted over all layers, since
  shapes are counted in 32 bits. The 10⁹ layout is under it.

### Interacting arrays

`bench-e2e --array counted|quiet` checks one `n` x `n` array whose neighbouring elements come within
the spacing halo of each other (`tests/testgen/tiles.zig`): a 20 or 40 nm bar and a 100 nm square
per element, rules `width >= 40nm` and `space >= 50nm`. The counted tile reports a width and a
spacing finding per element and a spacing finding per pair of row neighbours, `3n² - n` in all; the
quiet tile has every gap exactly at the limit, so its elements interact and it reports nothing. Each
report is checked against that count.

Such an array used to be expanded whole: every element joined one residue and the flat kernel
checked it. Spacing (one layer or two) is now checked by pitch where no two element boxes touch: the
array splits into a few rectangles of elements that see the same neighbours within the halo, and one
window of elements per rectangle is checked once (`src/gpurify/hier_drc/stencil.zig`).
Spacing between two layers runs on the flat layout where a layer it reads has a slanted edge: it
marks a slanted crossing at a midpoint rounded toward zero, which a cell's frame and the die round
apart. Elements within the halo of geometry outside the array still join the residue. Width, area and the
enclosure kinds read whole figures, so an array that interacts under them is still expanded.

Runs on 13 December 2026, the pitch build at commit `0d5b15e` against the expansion build of commit
`6270138` (the same sweep, built before the change), load average 5.0 to 8.2, with the
default 6 GB reserve. Check time and peak memory, 1 thread; 4 threads gave the same to within
noise. KLayout 0.30.12 deep, 4 threads.

The quiet tile (no findings):

| Elements | Flat, total | Flat peak | Expanded, check | Expanded peak | By pitch, check | By pitch peak | KLayout deep | KLayout deep peak |
|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| 100 | 0.001 s | 6 MB | 0.000 s | 6 MB | 0.000 s | 6 MB | 2.0 s | 394 MB |
| 1,024 | 0.009 s | 8 MB | 0.001 s | 9 MB | 0.000 s | 7 MB | 1.8 s | 394 MB |
| 10,000 | 0.10 s | 21 MB | 0.011 s | 26 MB | 0.000 s | 7 MB | 2.2 s | 397 MB |
| 99,856 | 0.65 s | 139 MB | 0.13 s | 195 MB | 0.000 s | 7 MB | 2.4 s | 419 MB |
| 1,000,000 | 8.4 s | 1,325 MB | 1.9 s | 1,674 MB | 0.000 s | 7 MB | 3.1 s | 635 MB |
| 9,998,244 | not run: memory | | not run: memory (18.8 GB) | | 0.000 s | 7 MB | 20.4 s | 3,088 MB |
| 100,000,000 | not run: memory | | not run: memory (188 GB) | | 0.000 s | 7 MB | stopped at 8.8 GB after 68 s | |

The counted tile (`3n² - n` findings):

| Elements | Flat, total | Flat peak | Expanded, check / total | Expanded peak | By pitch, check / total | By pitch peak | KLayout deep | KLayout deep peak |
|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| 100 | 0.007 s | 5 MB | 0.000 / 0.005 s | 6 MB | 0.004 / 0.008 s | 6 MB | 1.8 s | 395 MB |
| 1,024 | 0.008 s | 7 MB | 0.011 / 0.018 s | 10 MB | 0.001 / 0.004 s | 7 MB | 2.2 s | 398 MB |
| 10,000 | 0.073 s | 19 MB | 0.037 / 0.054 s | 42 MB | 0.014 / 0.042 s | 17 MB | 2.2 s | 411 MB |
| 99,856 | 1.4 s | 138 MB | 0.40 / 0.54 s | 337 MB | 0.064 / 0.24 s | 103 MB | 4.5 s | 549 MB |
| 1,000,000 | 9.9 to 11.9 s | 1,326 MB | 3.0 / 4.4 s | 3,184 MB | 0.79 to 0.96 / 2.2 to 2.5 s | 1,029 MB | 30.6 s | 1,886 MB |
| 9,998,244 | not run: memory (18.6 GB) | | not run: memory (39.4 GB) | | not run: memory (15.2 GB) | | stopped at 8.8 GB | |

What still grows with the element count, and why:

- **Nothing, without findings.** The quiet array's check takes the same few patterns and the same
  7 MB at 10² and at 10⁸ elements: the evaluation costs its windows, which depend on the stencil's
  reach (here one element along the row), not on `n`.
- **The findings.** Each finding is still placed and written once, so with `3n² - n` of them the
  time and memory follow the report: about 340 bytes a finding at 10⁶ elements, most of it the
  report and the benchmark's copy of it. That is why the counted tile stops at 10⁷ elements here.
- **The border.** Elements within the halo of geometry outside the array join the frame's residue,
  with their next neighbours; that is the array's perimeter, not its area. These arrays have none.

### Which shipped rules still need the flat layout

`tests/gpurify/hier_census.zig` lists, for each shipped deck, every rule that cannot run cell by
cell whatever the layout, by name (`tests/gpurify/hier_census/<deck>.txt`); a rule on a layer with
slanted edges can also go flat, which depends on the layout and is not counted. Since the
interacting arrays above, forbidden layers, wide and attached-wide spacing, corner spacing and
`angle` on one layer run cell by cell, 70 rules in all. Then rules on a derived layer made by
booleans (`and`, `or`, `not`) and selections (`interacting`, `not_interacting`, `inside`,
`outside`) of drawn layers, or of layers made so in turn, 362 rules, most of them through a layer
made from another derived layer. The Euclidean enclosure (gf180mcu's DF.6, PL.4, SB.6 and SB.7)
runs cell by cell too, on rectilinear and 45-degree layers alike. Each residue computes the layers from their drawn operands, and
a finding's shape gets the number the flat run gives it, found from the figure's least vertex in the
flat layout, which needed the flat layout until the numbering below. A derived figure merges the
touching figures under it and the flat run pairs figures by their boxes, so placements whose boxes
touch are isolated as one box.

Edge layers are computed in each residue too: `edges`, `vertical` and `horizontal`, booleans of
edge layers, `interacting` and `not_interacting` on edges and `inside_part`, from drawn layers or
from layers made as above. A finding on an edge layer names no shape, so a rule that reads derived
layers only through edge layers needs no flat layout: edge width, facing space, spacing, minimum
length and enclosure, gf180mcu's Euclidean edge enclosure ESD.4a, and forbidden edge layers, 64
rules. A chain may now hold 16 derived layers, up from 7, which moves ihp_sg13g2's `pSD.g.NWellTie`
and `pSD.g.SubstrateTie` (by the flat layout's numbers). Edge rules over a sized layer stay flat
(ihp_sg13g2's AFil.d.nBuLay), and so did those whose layers came from more than the seven drawn
layers a residue held (ihp_sg13g2's Gat.a3 and Gat.a4, until the limit below was raised).

`overlapping`, `covering` and `not_covering` are computed in each residue too: like `outside` and
`inside`, each relates a merged figure only to the figures touching it, which a residue holds
whole. That moves gf180mcu's NAT.5 and ESD.pl (edge widths), and MDN.17.pcomp (by the flat
layout's numbers).

A derived figure's number no longer needs the flat layout when every derived polygon layer up to
its own is computed cell by cell over drawn layers free of slanted edges. The flat layout holds the
derived polygon layers after the drawn ones, layer by layer, each by least vertex, an outer before
its holes. So a figure's number is the drawn rings' count, plus every ring of the derived layers
below its own, plus the rings of the figures before it on its layer. Each count comes from a
per-cell `forbidden` on the layer, which reports every figure once with its ring count: a lower
layer is summed over the result tree without placing anything, and the named layer's figures are
placed and sorted, one key per figure. That runs 110 more rules without the flat layout: every
one of asap7's 36, 70 of gf180mcu's 126 and 4 of sky130's 88. The rest have a lower layer made by
an operation a residue did not compute, which was all of ihp_sg13g2's.

`holes`, `with_area`, `with_width`, `rectangles` (and `squares`, `non_rectangles`, `non_squares`),
`with_bbox_min`/`with_bbox_max` and `with_holes` are computed in each residue too: each reads one
merged figure alone and keeps its result within that figure's box, and figures in different frames
have boxes that neither overlap nor touch (an island in a hole overlaps the box around it, so it
shares the frame). `with_width` picks its measure by the whole layer's angles, which agree because a chain's
drawn layers are free of slanted edges. That moves 28 rules: asap7's 12 (FIN.AUX.1, GATE.AUX.1,
M4.AUX.3 to M7.AUX.3, M8.W.2 to M8.W.4 and M9.W.2 to M9.W.4), 6 of gf180mcu's, 7 of
ihp_sg13g2's and 3 of sky130's. The flat numbers are no longer needed by 65 of sky130's rules,
whose lower layers were made by `holes` and `with_width`.

`sized` and `extents` are computed in each residue too. `extents` is a figure's box, so the
argument above holds. A sized figure reaches past its operands' boxes by at most the sizing,
summed down a chain (a shrink reaches nothing), so every box a frame isolates grows by the most
any layer under the rule reaches: figures whose sized forms would touch, merge or come within the
halo share a residue, as they do in the flat layout. Two placements 40 apart, sized by 17, 19, 20
and 21, stand apart, come within 5, touch and overlap exactly as in the flat run
(`tests/gpurify/hier_sized.zig`). A sized layer of a sized layer reaches by the sum: under
`a.sized(10nm).sized(12nm)` placements 40, 47 and 60 apart merge, come within 3 and stand 16 apart,
as in the flat run, where frames grown by the outer sizing alone would split the first two. `gaps`
is computed the same way: a gap reaches past the shapes it lies between by less than its distance,
so the boxes grow by that
(`tests/gpurify/hier_gaps.zig`). `sized` and `extents` moved 16 rules per cell (gf180mcu's 5,
ihp_sg13g2's 11), and 29 more of gf180mcu's rules and 6 more of ihp_sg13g2's now run with no flat
layout at all.

The census golden names, for each rule of a local kind still held back, what holds it: an
operation a residue does not compute, and every lower layer whose chain reads more drawn or
derived layers than an evaluation holds. With seven drawn layers that was mostly the second: all
39 of gf180mcu's rules by flat numbers waited on `nfet_06v0_g` (9 drawn layers), 124 of
ihp_sg13g2's 126 on `gate_dev` (10), one of sky130's on `ndiode_sub#2` (8), and ihp_sg13g2's
Gat.a1 to Gat.a4 read 13 drawn layers themselves. An evaluation now holds as many drawn layers as
derived ones, 16 (`cells.max_layers`, sized from `need.max_derived`). Each drawn layer costs an
evaluation 12 bytes per cell (its own rings' rows and its subtree's count, `cells.per_cell_layer`),
so Gat.a3's 13 layers hold 156 bytes per cell where seven held 84, plus 4 bytes per layer for each
placement a frame tries. No shipped chain overflows now: every gf180mcu rule that runs per cell
needs no flat layout, and what held the rest back was an operation, `with_text` in ihp_sg13g2
(Ant.h, and Ant.i and Gat.f by flat numbers) and `in_cells` in sky130 (six rules, and 19 by flat
numbers).

`in_cells` and `not_in_cells` now run cell by cell. The flat layout holds a selection's shapes as
its drawn layer's, in their flat order, those whose placement path, the root included, holds a cell
matching a pattern (or, for `not_in_cells`, holds none). So a shape's answer is its own cell's name
or-ed with every name above it, one bit the placement hands down: each placement carries the
selections a cell above it matches, a cell's result is kept per orientation and per such mask, and
under a matching cell a subtree's shapes are all in or all out. An evaluation holds a selection as
one of its layers, its operand's rings kept per cell, numbered in the operand's order from the
selection's first row; its count is summed over the hierarchy once per selection, without
evaluating anything, which numbers the layers above it too. A cell placed both under a matching
cell (two levels down) and not, a pair across the two, and a matching root are worked by hand, and
random hierarchies whose patterns name every level give the flat run's rows and its report's bytes
with no flat layout (`tests/gpurify/hier_select.zig`). That moves all 25 of sky130's rules: li.1,
li.1a, m1.4, m1.4a, poly.12 and x.25 per cell, and the 19 that waited on flat numbers run with no
flat layout.

`with_text` and `without_text` run cell by cell too. The flat run places every cell's texts
(`layout select_text_depth all`), so a text selects the figure it lies on whether the two are drawn
in one cell, a parent and a child, or two siblings. The hierarchical run keeps each cell's own texts
as the library has them (`ingest.layout.cellTextsInto`), those a rule's patterns match: each is a
point its cell draws, counted in the cell's box and isolated in a frame as the cell's rings are. A
text over another cell's figure so brings that cell into the residue, which derives the layer with
the texts of the cells it holds (`ingest.layout.deriveTextLayerInto`), and a device cell holding its
own name is evaluated once however often it is placed. Under `select_text_depth top` only the roots
have texts. The child, parent and sibling cases, and a text over a figure merged from two
placements, are worked by hand, and random hierarchies with texts in every cell give the flat run's
rows and its report's bytes with no flat layout (`tests/gpurify/hier_text.zig`), and keep the shapes
KLayout keeps (`tests/gpurify/klayout_texts.zig`). ihp_sg13g2's Ant.h reads 20 derived layers under its `with_text`,
past the 16 a chain held, so a chain now holds 20 (`need.max_derived`; a derived layer costs an
evaluation nothing per cell) and drawn layers stay at 16 (`cells.max_layers`, one mask bit each).
That moves Ant.h per cell and Ant.i and Gat.f off the flat layout's numbers.

| Deck | Rules | Cell by cell, before | With the kinds | With derived layers | With edge layers | With `overlapping`, `covering` | With figure-local operations | With `sized`, `extents` | With 16 drawn layers | With cell selections | With `with_text` | Of them, by flat numbers, before | Of them, by flat numbers, now | Flat kind, drawn layers | Flat kind, derived layer | Local kind, derived layer |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| asap7 | 240 | 111 (46%) | 134 (56%) | 170 (71%) | 205 (85%) | 205 (85%) | 217 (90%) | 217 (90%) | 217 (90%) | 217 (90%) | 217 (90%) | 36 | 0 | 19 | 4 | 0 |
| gf180mcu | 280 | 104 (37%) | 110 (39%) | 233 (83%) | 244 (87%) | 247 (88%) | 253 (90%) | 258 (92%) | 258 (92%) | 258 (92%) | 258 (92%) | 126 | 0 | 11 | 11 | 0 |
| ihp_sg13g2 | 418 | 209 (50%) | 227 (54%) | 339 (81%) | 343 (82%) | 343 (82%) | 350 (84%) | 361 (86%) | 365 (87%) | 365 (87%) | 366 (88%) | 114 | 0 | 21 | 31 | 0 |
| sky130 | 265 | 113 (43%) | 136 (51%) | 224 (85%) | 240 (91%) | 240 (91%) | 243 (92%) | 243 (92%) | 243 (92%) | 249 (94%) | 249 (94%) | 88 | 0 | 7 | 9 | 0 |

sky130 has since grown to 375 rules: 344 (92%) run cell by cell, none by flat numbers, and 31 run
flat (7 flat kinds on drawn layers, 16 on a derived layer, and 8 local kinds on a derived layer
not computed per cell: by an edge's length, by boxes on edges and by cell placements). The table and the
counts below are from before.

One flat rule is enough to build the flat layout, so every shipped deck still builds it. Most of
what is left reads a derived layer: 55 rules, all of flat kinds, across the four
decks, against 58 rules of flat kinds on drawn layers (asap7 has two more since its deck grew to
240 rules, both flat kinds on drawn layers). Density stays on the flat layout: 37 rules
across the decks, and all but one (ihp_sg13g2's `LBE.i`) read a derived layer, so summing windows
cell by cell would move one rule until derived layers are computed per cell.

## Reading the layout and writing the report

Where the peak goes, at 949,817 and 2,849,817 shapes (the flat run above, one thread, resident
memory after each step, `zig build bench-e2e` in ReleaseFast on 13 December 2026, before the
changes below):

| Step | 949,817 shapes | 2,849,817 shapes |
|---|---:|---:|
| The layout file | 3.3 KB | 3.3 KB |
| After reading it (the library, hierarchy intact) | 8 MB | 8 MB |
| After flattening (the flat store: 96 and 288 MB) | 104 MB | 296 MB |
| After tracing nets | 123 MB | 353 MB |
| Peak, during the checks (the largest rule's working memory) | 406 MB | 1,200 MB |
| The findings and the report text | 8 rows, 1.4 KB | 8 rows, 1.4 KB |

The file and the report are under a thousandth of the peak; the flat store and the largest rule
are all of it. A flat GDSII file of the same shapes would be about 64 bytes a shape (61 MB at a
million), held only while it was read and freed before flattening, so it never set the peak
either.

**The layout is read through a window.** A GDSII file is read record by record through one
64 KiB buffer (no record passes 65,535 bytes, its length being two bytes), a gzip file member by
member into a second 64 KiB window, and never held whole. Reading a file of `NODE` elements, which
keep nothing, peaks at 198,817 allocated bytes at 1 MiB and at 4 MiB alike; reading the same file
whole peaked at 1,769,612 and 6,488,204 bytes (a test in the default suite counts every allocated
byte and holds the streamed peak equal at both sizes and under four windows). What it buys a
run is the read step's transient, the size of the file, not the peak.
OASIS is still read whole: its name tables may sit at the file's end and its compressed blocks
inflate in place.

**One window of a layout can be read alone** (`ingest.gds.window`). One pass over the file keeps,
per cell, its offset, the box of its own shapes and the box of everything it places, and every
reference. A window then walks the hierarchy from the roots, skips each placement whose box misses
it (an array's elements by arithmetic on its steps, row by row), and reads each cell it reaches
once: a seek and a read of that cell's records. W windows over a file of B bytes read B once and
then, per window, the bytes of the cells they reach, where a pass per window reads W·B. A flat
file, one cell holding every shape, gains nothing: its one cell is read whole for every window.
Nothing in a run calls it yet; it is the entry point a tiled run reads a tile with.

**The report is written as it is rendered.** The text and JSON reports go to stdout through its
64 KiB buffer instead of being rendered whole into memory first, so the report adds no memory of
its own size. Everything that can refuse is decided before the first byte, so a refused run still
prints nothing; a stdout that fails midway leaves a prefix and exit 1 (a JSON prefix never
parses). A results database, heat map or layer dump is written under a temporary name and renamed
into place. The findings themselves are still held whole until the run ends: waivers, selection,
`--area` and clustering read the whole findings table, and nothing hands the report a rule's
findings as the rule finishes.

## A few rules at a time

A foundry deck makes hundreds of derived layers, and most serve one or two rules. A flat DRC of a
layout of a million drawn vertices or more therefore runs its rules in four groups. Each group's layers
are made from the drawn ones, its rules run, and the layers are dropped before the next group's are
made. A layer two groups read is made twice. The report is the same, byte for byte.

Where the groups are cut depends on the deck and the layout alone: deck order, at equal shares of
the derived layers the rules read. The last group also holds what the rest of the run reads: every
rule that reads nets, the `measure` rules, the waiver layers, and all that ERC, LVS and PEX read.

Flat DRC of routed blocks with the shipped decks, one thread, on 24 December 2026, with other work
running (load average 1.3 to 16.7). The CPU times include that load's noise.

| Block | Drawn vertices | Peak, one group | Peak, four groups | CPU, one group | CPU, four groups |
|---|---:|---:|---:|---:|---:|
| gf180mcu, 68,000 transistor pairs | 7.35 million | 1,957 MB | 1,231 MB | 216 s | 240 s |
| gf180mcu, a 400 um window of it | 1.96 million | 543 MB | 352 MB | 45 s | 52 s |
| ihp_sg13g2, 30,083 cells | 1.97 million | 420 MB | 319 MB | 30 s | 30 s |
| sky130, a quarter of a chip | 1.98 million | 357 MB | 240 MB | 18 s | 21 s |
| sky130, a routed block | 2.21 million | 394 MB | 262 MB | 18 s | 20 s |

On four threads the first block's peak goes from 2,152 to 1,758 MB: more rules hold their own memory
at once.

These runs keep one group:

- a DRC cell by cell or in tiles (`--hierarchy hierarchical`, `--tile`), which reads the flat layout
  for a few rules or not at all;
- `--early-rules` and `--incremental`, which read every layer's shapes after the layout is loaded;
- each DRC check of `gpurify serve`, which keeps such a state;
- `--checkpoint` and `--resume`, whose units are stored after it;
- a deck with stages, where a stage waits for the one before it;
- a deck with a `waive <rule> path` line, which looks up the shapes of a finding, and one built in
  code with custom rules, which may read any layer.

A run that keeps or reads a state pays for it in memory: it needs what the table gives for one
group, and the state on top, which is not in the table.

If a group runs out of memory, what the groups found is dropped and the run goes on in one group,
so it stops where a run without groups stops, with the same message.

## The early subset

[`--early-rules`](../reference/cli.md#the-early-subset) runs the deck's four local rules (width,
spacing, enclosure, area) and leaves out the two density rules, which read windows of the whole
layout. On the seed-1 layout of 2,849,817 flat shapes, GPurify built ReleaseFast, the same
machine as above under a load average of 10 to 12 from other work, three runs each, wall time:

```text
zig build synth -- --seed 1 --shapes 3000000 --out synth
gpurify drc synth/synth.gds --deck synth/synth.deck --threads <t>
gpurify drc synth/synth.gds --deck synth/synth.deck --threads <t> --early-rules
```

| Threads | Full deck (s) | `--early-rules` (s) | Speed-up, medians |
|---|---|---|---|
| 4 | 20.8, 21.3, 22.2 | 15.8, 15.6, 16.2 | 1.35x |
| 1 | 20.8, 21.2, 19.4 | 13.4, 14.6, 12.0 | 1.56x |

The early run reports the six width, spacing, enclosure and area findings the full run reports,
byte for byte, and lists the two density rules as `not selected (early)`. The saving is the
density windows alone: reading, flattening and the local checks are the same work in both runs,
so a deck with more global and connectivity rules saves more, and this one, two rules of six,
saves little. The machine was shared, so the 4-thread runs are no faster than the 1-thread ones
here; the times carry that noise.

## What these numbers do not show

- No GPU: the machine has none, so every number here is CPU time.
- One synthetic deck of six rules, on layouts that repeat one tile. Real designs repeat less, and
  real decks hold hundreds of rules; the peak is the largest rule's, so it depends on which rule is
  largest, not on how many there are.
- No public design was measured.
- Flat sizes past ten million shapes were not run, so nothing here says how the flat run behaves
  at 3·10⁷ shapes or more. The hierarchical run past that was measured only on the synthetic layouts
  above, whose tiles do not interact, and on the one interacting array, which repeats one tile.

## Related

- [CPU and GPU](cpu-and-gpu.md)
- [How distances are measured](measuring.md)
- [Density checks](../reference/drc/density.md)
