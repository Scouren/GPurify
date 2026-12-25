# Plan: close every gap against proprietary signoff

Rewritten 22 Dec 2026. It replaces the wave plan, which stays readable with
`git show d205cd4:PLAN.md` (each old package, its oracle, what each merge left).

- [reports/gap-ledger.tsv](reports/gap-ledger.tsv) is the state: one row for
  each of the 241 gaps, with what is left and the package that closes it.
- [reports/GPurify gaps versus proprietary signoff.md](reports/GPurify%20gaps%20versus%20proprietary%20signoff.md)
  defines the gaps.
- This file is the order of work.

## Where it stands

| Area | Closed | Public part done | Partial | Open | Not closable by code | Gaps |
|---|---|---|---|---|---|---|
| DRC (D) | 14 | 17 | 25 | 1 | 2 | 59 |
| LVS (L) | 13 | 3 | 16 | 3 | 1 | 36 |
| ERC (E) | 17 | 1 | 17 | 8 | 2 | 45 |
| PEX (P) | 22 | 0 | 14 | 6 | 2 | 44 |
| Scale (S) | 5 | 0 | 11 | 8 | 0 | 24 |
| Flow (F) | 7 | 0 | 11 | 13 | 2 | 33 |
| Total | 78 | 21 | 94 | 39 | 9 | 241 |

"Public part done" means that what remains has no public definition or value,
and the deck refuses it by name. The states come from the check catalog's
notes and the merge history, not from a fresh test of every gap.

## What went wrong

Measured on 22 Dec 2026:

1. **The shipped decks refuse real cells.** `gpurify drc` with the sky130 deck
   stopped at `UnknownLayer` on 100 of 100 standard cells tried, and with the
   gf180mcu deck on all 249 layout files (229 cells; 20 files are identical
   second copies). Three `ignore` lines per deck clear it: then 150 of 150 and
   249 of 249 files run with no violation. The engines were tested
   on fixtures and nobody ran the shipped decks on the libraries as they are.
2. **Deck coverage was last in the order.** 862 checks of the open PDKs' own
   decks have no row in ours: 427 in gf180mcu, 380 in ihp_sg13g2, 55 in
   sky130. Of these, 339 are layers our decks do not declare and 523 are rules.
3. **Packages stopped at "done in part".** 98 gaps are partial. Starting a new
   package was easier than closing an old one, and the status table counted
   packages, so it did not show.
4. **The suite got too slow.** The full CPU suite took 290 s on the untouched
   tree and takes 5,940 s now, on a shared machine. `gpurify-suite` went from
   17 to 52 minutes at the tiling merge and is at 90. The budget is 15.
5. **Nothing has left the branch.** It is over 600 commits ahead of `main`,
   its CI has never run on a hosted runner, and there is no release.

Since then: the decks load every pinned standard cell (1 done), the suite runs
in 17 to 32 minutes on the same shared machine (4 done), and 7 foundry checks
are still without a rule of ours, all in gf180mcu (2). Of the 7, five name a
place the shipped 6-metal stack does not have or cannot reach, one reads an
empty layer in the foundry's own deck, and one needs the MIM top plate as a
conductor.

The rows that differ are the larger job. tests/foundry now compares every row on
every structure, not only on those drawn for its rule, and tests/xcheck/*.cross.tsv
has a line per crossing: 149 rows agree and 15 differ in sky130, 493 and 83 in
gf180mcu, 417 and 63 in ihp_sg13g2. Every crossing of the three has a cause but
one of gf180mcu's.

The cells showed a new one: as shipped, LVS was clean on 1 of 229 gf180mcu cells
and 64 of 84 ihp_sg13g2 cells, and the sky130 netlists' sizes were misread. Now
220 of 229 and 84 of 84 match; tests/xcheck/cells.tsv has every cell that does not.

A gate no recogniser takes was dropped without a word; the three decks name it
now (`gate.unrecognised`). Until that is judged cell by cell, hierarchical ERC
runs flat with them and `lvs hierarchical` is refused, both with the reason.

Every device compile before batch j10 covered HIP alone: `zig build` leaves CUDA
out where it finds no NVIDIA card. The audits and test.yml name -Dcuda-arch now.

## Rules from here

- **Count gaps, not packages.** A merge updates the ledger rows it changes, in
  the same commit. Progress is reported as ledger counts.
- **Finish before starting.** A package closes when each of its rows is
  `closed` or `undefined`. It is not left partial to start another.
- **Stage order holds.** A later stage starts only on slots an earlier stage
  cannot use.
- **Real input is an oracle.** From stage 1 on, a package that touches a deck,
  a reader or a report also runs on the PDKs' own cells.
- **At most four agents,** one build each. Finished packages are audited
  together: one full suite for the batch, planted faults for each package. A
  fault that survives goes back as a regression test.
- Unchanged: `AGENTS.md`, oracles first, unsupported fails by name, pushes to
  the session branch only.

## Stage 1: usable on real layouts

| Package | Closes | Done when |
|---|---|---|
| TEST-FAST | the suite budget | merged: 17 to 19 minutes on the shared machine, slow cases in the nightly tier, no test name lost; under 15 minutes on 4 idle cores is not measured |
| LAYERS | the layer refusals (part of F30) | merged: every layer in each PDK's own layer map is declared, ignored with a reason, or refused with the names of the rules not written; a default-suite test holds a pinned sample of the cells |
| LVS-CELLS | LVS on real cells, its part of L19 F30 | in progress: every standard cell of the three PDKs is LVS clean as shipped, or its cause is one Netgen or KLayout shows too; wrong netlists still fail; look-alike devices are split by size before any pair is tried, so 3,795 gf180mcu cells in rows match; an error in a block of 32,020 devices is 1 to 12 rows at the error, was 102,000; 292 of the 371 example reports in the docs are run as tests; a pairing found by trial is checked in full before the verdict, so unnamed rings of two lengths match, and a mismatch that rests on trial says it is not proven; one `case` rule for every name a run reads; body pins the deck does not extract are named; a row names the layout's device, its place and the reference's path; left: names that pair what a proven mismatch leaves over, source and drain both miswired as one row |
| DECKS-GF | D36 E39, its part of L19 E20 P24 F28 F30 | round 4 merged: 903 rules, 6 foundry checks without a rule, each with its reason in the ledger; 498 rows agree; sky130's MIM plates are conductors; left: the 78 rows that differ, the 50 false `V1.3c` on a real block are gone and wide-metal gaps that one shape closes are held in the three decks (`.notch` rules, straight sides only in ihp_sg13g2); IHP's poly resistors extract, folds included; left also: random cells of each PDK through the foundry's deck and ours, the netlists of sky130's devices the reader refuses. A table of every device layout the three PDKs ship, as the foundry's LVS deck and ours read it, is held by tests: ihp_sg13g2's 4 kV diodes, MOS capacitors and pnpMPA, sky130's p-diodes and gf180mcu's well resistors extract; rfcmim and the SONOS cell refuse by name; next: LVS, ERC and PEX refuse when a layer they read could not be computed (today they take it as empty) |
| DECKS-IHP | its part of L19 E20 P24 F28 F30 | round 4 merged: 645 rows, no foundry check without a rule; the 63 rows that differ are read one by one, none a miss the manual backs; fringe capacitances merged |
| DECKS-SKY | D21 D30 D31 D32 D34, its part of L19 E20 P24 F28 F30 | rounds 1 to 4 merged: 415 rows, no foundry check without a rule, every manual line written or named; notches between two corners of one shape are measured; left: asap7's recognisers |
| BOOL-SCALE | the blocker of V-REAL | parts 1 to 6 merged: a run computes only the derived layers it reads and gives extraction's and ERC's working memory back; the neighbour search keeps one grid per shape size, and a rectilinear boolean sweeps what each edge spans, so a routed sky130 block runs the whole DRC deck with nothing found, as KLayout with the foundry deck: 24 s and 1.6 GB on 1 thread, a shared machine, against 28 s and 0.5 GB on 2; left: enclosure by cut (m1.4, m1.5), work side by side (more threads gain nothing yet), and a routed block of 25,422 cells (398 um square), which now finishes at a peak of 2.2 GB (it ran out of memory before) where KLayout with the foundry deck takes 172 s and 867 MB; done when that block's flat DRC beats KLayout's time under 2 GB, and time and peak grow as the area. Edge layers are freed after their last reader and holes are bound by a sweep, so a routed gf180mcu block of 65,991 instances finishes: 243 s and 2.1 GB on 1 thread, a shared machine, against 543 s and 1.2 GB on 2 for KLayout with the foundry deck, whose rules are not ours one for one; sizing writes its rings once and a merged layer's drawn shapes are freed; left there: rules in groups, so one group's layers are held at a time (written, next batch: 1.2 GB on 1 thread) |
| V-REAL | S08 S23 L36 F29 | one finished public design per open PDK goes through DRC, LVS, ERC and PEX; verdicts, time and memory are held beside KLayout, Magic, Netgen and OpenRCX; the thread speed-up is measured; begun on that sky130 block: the foundry deck finds nothing on it, and on a 100 um window of it GPurify reports nothing away from the cut edges; on the gf180mcu block LVS matches (160,833 devices, two supply pins tied by script) and fails with one pair of pins swapped, and DRC gives the 5 densities KLayout gives and nothing else; ERC finishes there in 80 s of CPU time and 996 MB; left there: ERC's false `multiple_drivers`, PEX beside OpenRCX |
| X-KL | F09 | rounds 1 to 3 merged: KLayout and Magic decks translated, what an unread statement could change is refused, a Magic rule that can report fewer places says so; paused; left: the gf180mcu and IHP decks as shipped give no rule, one note per deck for the corner reach, then sizing, universal DRC and the rules that differ from Magic |
| P-HIER | P35 S02 | wire resistance first: the default chain reads 82 to 86 % low in the median between driver and sinks on two sky130 windows, against a finite-volume reference; the current path reads 0.04 % off there and becomes the default once Elmore delays hold too; round 1 merged, with net names that agree across SPEF, DSPF and SPICE and a compare that checks them by terminals; no gain yet on abutted cells; `subckt` cards merged; one extraction per abutment context measured and dropped: 25,357 of 25,565 placed cells of a sky130 block have surroundings of their own; SPEF without empty sections merged; left: a simulator and a timer read the netlists, nested levels |
| P-3D | P18 | done: FastCap on a TSV and a bond; fill beside closed-form nets. P17's coupling of whole dies is in 3D-REST |
| FILL | F22 (#15) | merged; paused; left: near-linear time off the lattice, written on its branch (64k shapes from 84 s to 2 s) with five planted faults its tests do not catch, and three regression tests |

## Stage 2: right answers everywhere

Closes the partial rows of the four checkers.

| Package | Closes | Oracle |
|---|---|---|
| PEX-ACC | P01 P04 P05 P06 P25 | effective resistance between every pair of pins, never a total alone; the field solvers and FastCap on CapBench-style windows; error published per pattern class; crossings are the first target (off by up to 128 % today) |
| DRC-MASK | D11 D13 D16 D22 D40 D42 D43 | one mask-colour column behind every SAMEMASK row; brute-force colouring; KLayout |
| DRC-ANGLE | D01 (#21) D02 (#18) D03 D04 | exact rational reference; KLayout on random any-angle layouts |
| DRC-REST | D05 D12 (#2) D19 (#5) D26 (#6) D27 D28 | LEF 5.8 examples; TritonRoute where it checks; bitmap reference |
| HIER-REST | D57 D58 (#20) S01 S03 S04 S07 | the flat run's bytes, with the shipped decks and no flat layout |
| LANG | D50 D54 D55 (#14) | built-in kinds re-expressed in the language give equal reports |
| LVS-DEV | L12 to L16 (#10) L18 L21 | closed-form geometry; Magic and KLayout extraction; FastHenry for spirals |
| LVS-REST | L01 (#7) L03 L06 L07 L08 L11 L22 L29 (#9) L32 | flat compare; Netgen; KLayout reading the databases back |
| ERC-REST | E01 E02 E05 E06 E07 E08 E10 E19 E40 | brute force on small netlists; ngspice |
| ERC-EM | E23 to E26 E28 E29 E31 E33 | dense nodal solve; ngspice; closed-form heat conduction |
| PEX-TECH | P08 to P13 P16 P30 (#12) | analytic layered cases; FastCap; dense substrate solve |
| X-SVRF | F10 | the FreePDK45 deck against its KLayout twin |

## Stage 3: shipped and in use

| Package | Closes | Done when |
|---|---|---|
| SHIP-CI | S24 | the merge gate and the nightly pass on hosted runners |
| SHIP-API | F12 (#13) F13 F16 | the C and Python calls give the command line's bytes; the KLayout package works in its window |
| SHIP-FLOW | F14 F15 | a LibreLane run and an OpenROAD-flow-scripts run gate on GPurify's exit code |
| SHIP-REL | F17 F31 | the release job builds every target and smokes the bundle; the safety manual lists known defects from the markers in the tree |
| DECK-QA | F11 | generated pass and fail patterns per rule flag exactly the failing ones |
| TRIAGE | F18 F20 F32 | waiver and pattern round trips; a KLayout results file imported and differenced |

## Stage 4: the wider set

| Package | Closes |
|---|---|
| ENH | E38 F24 (#17) F25 |
| INCR-REST | E44 F23 (#16) P37 S11 S13 S15 |
| 3D-REST | L10 E13 E14 E15 E17 E18 P17 |
| SOC | D59 F05 F26 F27 |
| DRC-DFM | D46 D48 D49 |
| DIST | S09 P42 |
| LIB | F06 F08 |
| P-ML | P07, optional and last |

## Stage 5: GPU

| Package | Closes | State it can reach here |
|---|---|---|
| GPU | S16 to S22, P43 | written and compiled, with the CPU kernel as the oracle; "written, unverified" until it runs on a machine with a CUDA or HIP driver |

The other stages do not wait for it.

## Not closable by code

| Id | Why | What is offered instead |
|---|---|---|
| D44 D45 | EUV and gate-all-around rules are not public | a licensed user writes them in the deck language |
| L35 F07 P41 | OpenAccess, Milkyway and NDM are closed | GDS, OASIS, LEF/DEF and open result formats |
| E11 | aging needs a foundry's models in a simulator | the exported network |
| E45 P44 | foundry-qualified decks, limits and technology files | text readers, our own characteriser, published correlation |
| F33 | a tape-out record is a fact, not code | shuttle prechecks, the safety kit, result import |

So "100 %" here means 232 of 241 gaps, and equal to a proprietary tool only
where a public definition or an open tool lets us check it.

## Decisions on record

- Vendor deck languages (F10): go-ahead 13 Dec 2026. Public, openly licensed
  decks only; encrypted decks refused.
- SPEF keeps the standard's own header, IEEE 1481-1999 (13 Dec 2026).
- GPU kernels are written here and marked unverified (13 Dec 2026).
- Open: when the branch goes to `main`. Until it does, SHIP-CI cannot close.
