# Plan: close every gap against proprietary signoff

Source: [reports/GPurify gaps versus proprietary signoff.md](reports/GPurify%20gaps%20versus%20proprietary%20signoff.md),
which lists 241 feature additions (D01-D59, L01-L36, E01-E45, P01-P44,
S01-S24, F01-F33) and maps the 20 open issues onto them. This plan assigns
every one of those ids to exactly one work package or to the declared-open
register at the end. Ids in this file are the report's ids.

## What "no gaps" means here

Three outcomes, one per addition:

1. **Built and proven.** The feature exists, an independent oracle agrees
   with it, its catalog row says `implemented`, and its doc entry says so.
   This is the target for every addition the report marks "Code".
2. **Mechanism shipped, values supplied by the deck.** Where the definition
   or the calibration numbers are not public (marked `*` below), the engine
   and the deck fields are built and tested on synthetic values, the row
   stays fail-closed when the deck gives no value, and the catalog note says
   whose numbers are needed.
3. **Declared open.** Nine additions cannot be closed by code (foundry
   certification, encrypted decks, closed databases, a tape-out record).
   Each sits in the register at the end with the substitute this plan builds.

A package is done only when its oracle test went red before it went green,
`zig fmt --check` and `check_style.py` are clean, its module's test step and
the full CPU suite pass after the merge, and the catalog row and doc entry
are updated in the same commit series.

## Ground rules

- AGENTS.md binds every package: the six data questions first, one owner per
  table, an oracle named before the code, unsupported fails and never skips,
  files at most 500 code lines.
- One package, one agent (Opus 5.5, high effort), one git worktree, one
  branch. The agent commits at each green step and never pushes.
- Audit gate before a merge: the diff is read against AGENTS.md and the
  package brief; the oracle is checked for independence (it must not compute
  the answer the way the code does); the tests are re-run on the merged
  tree. A package that fails the audit goes back with the findings.
- After each merge the session branch is pushed. Nothing goes to `main`
  and no pull request is opened.
- Flat evaluation stays in the tree as the oracle for every hierarchical,
  tiled, parallel, incremental and GPU path: same inputs, same report bytes.

### Limits of the machine this runs on

- 4 cores and 15 GB of memory. AGENTS.md allows one zig process per agent
  and none below 6 GB free, so at most two or three agents build at once.
- No GPU. Device kernels can be written and compiled here, but the CPU-vs-GPU
  differentials and `zig build bench` cannot run. GPU packages (wave 4) stay
  marked "written, unverified" until someone runs them on a machine with a
  CUDA or HIP driver.
- Builds use `/home/user/bin/zigenv zig build ...`, the flake's pinned Zig
  without the language server (its own compiler download cannot resolve in
  this container). The compiler store path is the one `nix develop` gives.

## Order: engines before rows

Six shared engines account for most of the 241 additions, so they come
before the rule-by-rule work that would otherwise be written twice:

| Engine | Serves |
|---|---|
| Validation harness wired into the build | every claim; first, because today nothing checks the 164 `implemented` rows against the reference decks |
| Hierarchy, tiling and streaming layer | DRC, LVS, PEX and ERC at scale |
| One expression language in the deck | DRC equations, LVS device properties, ERC rules |
| Results database with marker geometry, OASIS | viewers, waivers, triage, every integration |
| Pattern capacitance engine with a random-walk reference | extraction accuracy |
| Multi-feed grid solver and a topology matcher | the ERC engines |

## Wave 0: prove what exists

| Package | Closes | Owns | Oracle |
|---|---|---|---|
| V-BASE | baseline | none (read-only run) | the suite itself: `zig build test -Dgpu=false`, recorded |
| V-STYLE | the 283 style violations the untouched tree carries (118 misplaced files, 106 missing test separators, 46 test-only helpers, 10 order, 2 separator, 1 size) | `src/`, `tests/`, `tools/` layout only | no behaviour change: the suite and every golden byte unchanged; `check_style.py` exits 0. Lands before any other package touches `src/` |
| V-LEDGER | F28 | `tests/foundry/`, `tests/xcheck/`, build step | the PDKs' own KLayout decks run by KLayout; the ledger header defines `ours_missing` and `theirs_missing` |
| V-TOOLS | F29, P06 | `tests/xcheck/`, comparison build steps | Netgen, Magic, FastCap or FasterCap, FastHenry, OpenROAD (OpenRCX, antenna, fill), Yosys; published error statistics for PEX |
| V-BENCH | S23 | `tools/`, `tests/testgen/` | a synthetic generator with a known shape and violation count; named public designs; KLayout flat, tiled and deep runtimes beside ours |
| V-CI | S24 | `.github/workflows/nightly.yml`, docs fixes | the workflow run; the doc statements that contradict the code (JSON summary, ASAP7 direction, device counts) corrected against the code |

## Wave 1: shared engines (parallel, one module each)

| Package | Closes | Owns | Oracle | Needs |
|---|---|---|---|---|
| IO-OASIS | F01, S06, L34 | `src/ingest/oasis*.zig`, an OASIS writer in `export/` | round trip GDS to OASIS to GDS equal shape sets; KLayout-converted files read back equal; fuzzing | |
| IO-STREAM | S05, S15 | `src/ingest/gds*.zig`, `src/gpurify/export/` | whole-file reader and in-memory report as the reference: equal bytes | |
| IO-NETLIST | L30, F03 (the readers; the deck statement that takes a layer map is LANG-DRC's) | `src/ingest/` netlist readers, layer map | hand-written decks per statement; Netgen reading the same netlist gives the same counts | |
| IO-INTENT | E05, F04 | `src/ingest/upf*.zig`, ERC intent binding | IEEE 1801 examples; the JSON intent file that says the same thing gives the same report | |
| OUT-RDB | F02, F19, F21 | `src/gpurify/export/rdb*.zig` | KLayout loads the file and reports the same marker count and geometry (comparison shell); format spec examples | |
| LANG-CORE | D50, D55, D57 | `src/ingest/deck/expr*.zig`, `src/check/deck/` | each built-in kind re-expressed in the language gives the same report as the compiled kind | |
| LANG-DRC | D54, D56, and F03's deck statement (layers taken from a layer-map file through `ingest.layermap`) | deck properties, rule selection and recipes | property round trip; a selected subset equals the full run filtered | LANG-CORE |
| CLI | S12, F17 (help, option syntax) | `src/cli/`; a `--top` cell option, and a layout with several roots refused unless one is named (V-BENCH found GPurify flattens them all silently where KLayout refuses) | golden help text; area or cell selection equals the full run filtered | |
| HIER-1 | S01, S03 and D58, each in part | `src/geom/` hierarchical store, per-cell evaluation of the local DRC kinds | flat run: same report bytes on every fixture and on generated arrays | |
| HIER-2 | the rest of S01 and S03: a hierarchical run that never builds the flat store (the 2^28 cap and the load memory go), interacting arrays evaluated by pitch, more kinds and local derived layers on the per-cell route | `src/geom/hier/`, `src/gpurify/hier_drc/` | flat run wherever it fits; past the cap, the generator's injected answer and KLayout deep; memory bounded by a test | HIER-1 |
| HIER-3 | S04, D59 | per-rule mode choice, gray boxes, interface DRC | flat run; a gray-boxed block plus its own run equals the full run | HIER-2 |
| PAR | S08 | rule-level and region-level thread pool | 1 job and N jobs give the same bytes | PERF-FLAT |
| PERF-FLAT | no report id: the memory and time cliffs V-BENCH measured (4.3 KB per shape and a peak that sums over rules; one wide shape slows width, enclosure and area rules about 19 times; time grows faster than the shape count) | `src/check/rects.zig`, the DRC stage's allocator in `src/gpurify/run.zig`, the scratch types | every golden byte-identical; the old lookup as the reference in a randomised differential; `bench-e2e` before and after, reaching 10^7 shapes on this machine | V-BENCH |

## Wave 2: rows and models (parallel by family)

DRC (D-A1 lands first: it touches every remaining rule kind).

| Package | Closes | Oracle | Needs |
|---|---|---|---|
| D-A1 | D01 (#21) | bitmap DRC at fine resolution; the eight grid symmetries; KLayout mirror on random 45-degree layouts | |
| D-A2 | D02 (#18), D03, D04 | exact rational arithmetic reference; rotation metamorphic test; KLayout on curved fixtures | D-A1 |
| D-W | D06, D07, D08, D09*, D10 | LEF/DEF 5.8 examples; OpenROAD router on the same LEF | D-A1 |
| D-S1 | D11, D12 (#2), D13, D14, D15 | LEF 5.8 examples; OpenROAD; ASAP7 KLayout deck | D-A1 |
| D-S2 | D16 (#3), D17 (#4), D18*, D19 (#5), D20, D21 | LEF 5.8 examples; OpenROAD; both readings of sky130 lvtn.3b pinned by name | D-A1 |
| D-E | D22, D23, D24 | LEF 5.8 examples; bitmap reference | D-A1 |
| D-C | D25*, D26 (#6), D27, D28 | LEF 5.8 cut-class tables; OpenROAD | D-A1 |
| D-M | D05, D29*, D30, D31, D32, D33, D34, D35, D36 | the PDK KLayout decks rule by rule; OpenROAD for edge types | D-A1 |
| D-MP | D37*, D38*, D39*, D40, D41, D42, D43 | brute-force colouring on small graphs; decomposed masks re-merged equal the input | D-A1 |
| D-DFM | D46, D47, D48*, D49, D51, D52* | Monte Carlo defect throwing for critical area; hand-built pattern libraries | |
| D-NET | D53 (#19) | flat net labelling by a second, independent flood fill | |

LVS.

| Package | Closes | Oracle | Needs |
|---|---|---|---|
| L-CONN | L01 (#7), L04, L05, L06, L07, L08, L09 | hand-built layouts per statement; Netgen and Magic extraction on the open PDKs | |
| L-SHORT | L02 (#8), L03 | exhaustive path enumeration on small graphs | |
| L-MEAS | L12, L13, L14, L18 | closed-form device geometry; Magic's extracted W, L, AS, AD on the same cells | |
| L-DEV | L15, L16 (#10), L17, L21 | PDK device fixtures; Netgen compare verdicts | |
| L-PROP | L11 | the fixed recognisers re-expressed as deck programs give equal netlists | LANG-CORE |
| L-CMP | L20*, L23, L24, L25, L27, L28 | exhaustive isomorphism on small circuits; Netgen | |
| L-BOX | L29 (#9), L26 | flat compare of the same design with the boxes opened | L-HIER for L26 |
| L-HIER | L22 (and S02 for LVS) | flat compare: same verdict and discrepancies; lifts the 2^28 cap on generated arrays | HIER-1 |
| L-RPT | L31, L32, L33 | golden reports; cross-reference round trip | OUT-RDB |
| L-3D | L10 | hand-built multi-die fixtures | |

ERC.

| Package | Closes | Oracle | Needs |
|---|---|---|---|
| E-RULES | E01, E02 | compiled kinds re-expressed as deck rules give equal reports; netlist-only equals layout run on an LVS-clean pair | LANG-CORE |
| E-TOPO | E03, E06, E16, E39 | exhaustive subgraph match on small netlists | |
| E-VOLT | E04, E10, E12* | hand-worked propagation; ngspice operating point on small circuits | |
| E-ANALOG | E07 | hand-built matched and mismatched pairs | |
| E-SIM | E08, E09 | ngspice on the exported network | |
| E-ESD | E13, E14*, E15 | ngspice transient on the same network with the same device model | E-GRID1 |
| E-3D | E17, E18 | dense nodal solve on small assemblies | E-ESD |
| E-LATCH | E19 | hand-built guard-ring fixtures per ESDA check | |
| E-GRID1 | E21 (E24 and E25 moved to E-GRID2) | dense nodal solve; superposition of single-feed solves | |
| E-GRID2 | E22, E23, E24, E25 | ngspice transient on a small RLC grid | E-GRID1 |
| E-THERMAL | E26*, E27, E28 | closed-form 1D and 2D heat conduction | E-GRID1 |
| E-NOISE | E29, E30, P31 | dense solve of the substrate network | P-SUB |
| E-EMFILE | E31*, E32*, E33* | synthetic rule files; fail-closed with no values | |
| E-ANT | E34, E35, E36, E37*, E38 | LEF/DEF 5.8 antenna examples; OpenROAD antenna checker and repair | |
| E-DEBUG | E40, E41, E42 | path resistances sum to the reported value; waiver round trip | OUT-RDB |
| E-HIER | E43 (and S02 for ERC) | flat run: same bytes | HIER-1 |

PEX.

| Package | Closes | Oracle | Needs |
|---|---|---|---|
| P-FRW | P03 | closed forms (plates, coaxial, spheres); the existing boundary-element solve; FastCap | |
| P-PAT | P01, P02, P04 | the field solvers on the same geometry; error statistics published per pattern class | P-FRW |
| P-BEM | P05, P08 (#11) | analytic layered-dielectric cases; untiled solve on small windows | |
| P-STACK | P09, P10*, P11*, P12, P16* | text ITF and ICT examples that state their own values; fail-closed with no values | |
| P-DEV | P13*, P14, P15 | field solve of the device region; rotation metamorphic test | P-FRW |
| P-3D | P17, P18 | published TSV closed forms; field solve with fill | P-FRW |
| P-CORNER | P19, P20, P21, P22, P23 | each corner equals a single-corner run with that stack; finite-difference sensitivities | |
| P-RES | P25, P26 | 2D Laplace solve on a fine mesh; conformal-mapping closed forms for bends | |
| P-IND | P27, P28, P29 | FastHenry; analytic skin depth; passivity and reciprocity of S-parameters | |
| P-SUB | P30* (#12) | dense finite-difference substrate solve | |
| P-OUT | P32, P33, P34, P36, P38, P39, P40 | reduced network matches the full one in moments and in ngspice delay; SPEF round trip through OpenROAD | |
| P-HIER | P35 (and S02 for PEX) | flat extraction: equal networks | HIER-1 |
| P-ML | P07 | the field solvers; optional, last | P-FRW, P-PAT |

## Wave 3: engines that sit on the hierarchy layer

| Package | Closes | Oracle | Needs |
|---|---|---|---|
| TILE | S07 | untiled run: same bytes; generated layouts past the old cap | HIER-1, IO-STREAM |
| INCR | F23 (#16), S11, E44, P37 | a full run after each edit: same bytes | TILE |
| CKPT | S10 | a killed and resumed run equals an uninterrupted one | TILE |
| EARLY | S13 | the subset's report equals the full report filtered to it | LANG-DRC |
| RESIDENT | S14, F12 (#13) | each answer equals a cold run on the same state | INCR |

## Wave 4: scale-out and GPU

| Package | Closes | Oracle | Needs |
|---|---|---|---|
| DIST | S09, P42 | one host: same bytes; a killed worker changes nothing | TILE, CKPT |
| GPU-PAIRS | S16 | CPU pair generation: same pair set | a GPU machine |
| GPU-BOOL | S17 | CPU booleans: same polygons | a GPU machine |
| GPU-NET | S18, L36 | CPU connectivity, LVS and antenna: same bytes | a GPU machine |
| GPU-GRID | S19 | CPU solve to the stated tolerance, fixed-order reduction | a GPU machine |
| GPU-DENS | S20 | CPU density windows: same values | a GPU machine |
| GPU-MULTI | S21, S22 | single GPU: same bytes; `zig build bench` on a data-centre card | a GPU machine |
| GPU-FRW | P43 | CPU random walk: same estimate within its own error bound from the same seeds | P-FRW, a GPU machine |

## Wave 5: flow, ecosystem, decks, release

| Package | Closes | Oracle | Needs |
|---|---|---|---|
| X-KL | F09 | each translated KLayout or Magic deck against the original tool, rule by rule | V-LEDGER, LANG-CORE |
| X-SVRF | F10 | open SVRF, PXL and PVL decks (FreePDK45, FreePDK3, sky130 control files) against their published results | your go-ahead (below) |
| DECK-QA | F11 | generated pass and fail patterns per rule flag exactly the failing ones | LANG-CORE |
| WAIVE | F18 | waiver round trip; a pattern waiver matches only its pattern within tolerance | OUT-RDB |
| TRIAGE | F20 | hand-labelled clusters | OUT-RDB |
| FILL | F22 (#15) | density windows after fill meet the target; OpenROAD fill differential; timing unchanged within the stated bound | |
| ENH | F24 (#17), F25, E38 hand-off | the enhanced layout is DRC-clean and LVS-equal to the input | |
| SOC | F26, F27, F05 | macro GDS against its own LEF; hand-built die stacks | L-3D |
| LIB | F06 | ngspice, as the existing Liberty differential | |
| MASK | F08 | format round trip; low priority | |
| API | F16 | the C ABI and Python calls give the CLI's bytes | |
| INTEG | F13, F14, F15 | a LibreLane run and an OpenROAD-flow-scripts run that call GPurify and gate on its exit code | OUT-RDB, API |
| DECKS | F30, L19, E20, P24 | each PDK's own KLayout and Magic decks through V-LEDGER | V-LEDGER, most of wave 2 |
| SAFETY | F31 | the validation suite itself; the known-defect list generated from named markers | all waves |
| IMPORT | F32 | a KLayout results file imported and differenced against GPurify's own run | OUT-RDB |
| V-TOOLS-2 | F29 (the rest) | OpenROAD compared (OpenRCX on pinned LEF/DEF with its rules file, the antenna checker, fill); Netgen on the public designs V-BENCH-2 brings in | V-TOOLS, V-BENCH-2 |
| V-BENCH-2 | S23 (the rest) | named public designs; LVS and PEX end to end; Magic, Netgen and OpenRCX beside KLayout; sizes from 10^7 shapes up | PERF-FLAT, HIER-1, V-TOOLS |
| REL | F17 (binaries, packages, releases) | the release job: every target built, the bundle smoked | all waves |

## Declared-open register

| Id | Why code cannot close it | What this plan builds instead |
|---|---|---|
| D44, D45 | EUV and gate-all-around rule definitions are not public | LANG-CORE lets a licensed user write them; fail-closed rows |
| L35, F07, P41 | OpenAccess, Milkyway and NDM are closed databases | GDS, OASIS, LEF/DEF and open result formats |
| E11 | device aging needs foundry models inside a simulator | E-SIM exports the network a simulator ages |
| E45, P44 | foundry-qualified decks, limits and technology files | X-KL, P-STACK text readers, P-PAT own characteriser, published correlation |
| F33 | a tape-out record and independent validation are facts, not code | INTEG shuttle prechecks, SAFETY kit, IMPORT for private comparison |

## Needs your decision

- **X-SVRF (F10).** Go-ahead given on 13 Dec 2026; launched with binding
  source rules: public, openly licensed decks only, origin and licence
  recorded per deck, nothing redistributed that its licence does not allow,
  encrypted decks refused by name.
- **GPU verification.** Wave 4's GPU packages need a machine with a CUDA or
  HIP driver for the differentials and the benchmark. Decided 13 Dec 2026
  (left to the auditor): the kernels are written and compiled here, each
  with its CPU row kernel as the oracle, and each stays "written,
  unverified" until it runs on a machine with a driver; the differentials
  behind `-Dgpu-tests=true` fail by name without one.
- **SPEF header.** Decided 13 Dec 2026 (left to the auditor): the SPEF
  files keep the standard's own strings, IEEE 1481-1999 (and 1481-2009 for
  sensitivity files). A deck option writing "1481-1998" is added only if a
  reader is found that refuses the standard string.
- **P-FRW's FastCap comparison.** The package's agent reported that the
  permission check refused one test run (`test-extract` with the comparison
  tools and the filters `FastCap` and `splitting`), at a time the disk was
  nearly full. Its FastCap tests, docs and two asserts are written and have
  never run; they stay out of the branch until you say whether to run them. (Run on 13 Dec 2026 with your approval: green, and the test fails by name without FastCap.)

## Status

Updated as packages merge. `-` not started, `wip` in progress, `audit`
awaiting audit, `done` merged and green.

| Wave | Package | Status |
|---|---|---|
| 0 | V-BASE | done: the full CPU suite is green on the untouched tree (290 s, Debug, 4 cores); the default-flags device compile passes with CUDA compiled out (no GPU here) |
| 0 | V-STYLE | done (98ba85f): `check_style.py src tests tools` exits 0; no golden changed; the 1749 declared test names unchanged |
| 0 | V-BENCH | done for its first part (3b31921): the generator, the default-suite tests, `zig build bench-e2e` beside KLayout flat, tiled and deep, and `docs/src/explanation/scale.md` with the measured numbers. Open, moved to V-BENCH-2: named public designs, LVS and PEX, the other tools, sizes past 10^6 (memory stops the sweep at 3 x 10^6 here) |
| 0 | V-LEDGER | done (fb15c4f): sky130, gf180mcu and ihp_sg13g2 held to the PDKs' own KLayout decks, no ledger row changed (sky130 107 agree and 2 differ, gf180mcu 197 and 51, ihp_sg13g2 326 and 9); three name-list records added: differences, refusals (157 lines, all gf180mcu: D-A1's work list) and what the rules the open decks lack do on the standard cells |
| 0 | V-CI | done (a56e4ba): nightly jobs for the comparisons, the end-to-end benchmark and the GPU differentials (the last written without a GPU and never run); the comparison run judged by test names against `tests/xcheck/known_failures.tsv` (today the Magic differential, which needs a built sky130A and ESPice); the style checker in the merge gate; the doc statements that contradicted the code corrected. No job has run on a hosted runner yet |
| 0 | V-TOOLS | done (d681874): Netgen, FastCap, FastHenry, Yosys and the JKU PEX bench held as ledgers under `tests/xcheck/`; the Magic differential runs on pinned inputs in ngspice and passes, so `tests/xcheck/known_failures.tsv` names no test. The ledgers' differs rows are work lists (below). Open, moved to V-TOOLS-2: OpenROAD is not compared; Netgen runs the 16 LVS fixtures only |
| 1 | IO-OASIS | done (see the merge commit): reader, writer, fill and enhance output, KLayout compared both ways. Open: CIRCLE is refused (the store has no curves: D-A2); shape repetitions expand at read (HIER-1 keeps them); the writer emits no CBLOCK or strict tables |
| 1 | IO-NETLIST | done (ea08707, second round 939b5a7): SPICE, CDL, Spectre and Verilog constructs, includes read from disk, the layer-map readers, held to Netgen and KLayout. The second round refuses a non-finite intermediate where it arises, bounds include expansion in total, and adds fuzz targets for the Verilog and layer-map readers. Open: no deck statement calls the layer-map reader (LANG-DRC); an open output port is its own net in ours and not in Yosys (the one `differs` row of `yosys.tsv`) |
| 1 | HIER-1 | done for its first part (02b8b5e): fourteen local kinds run per cell with the flat run's bytes; at 949,817 flat shapes the check takes 2.2 s against 7.2 s and peaks at 1.97 GB against 4.06 GB. Open, moved to HIER-2: the flat store is still built at load, so the cap and the load memory stay; interacting arrays are expanded. A second round adds an allocator parameter, OASIS and DEF differentials and shorter tests. Second round merged: the hierarchy is built once per run, OASIS and DEF inputs are held to the flat run, and a double free on allocation failure in `GeometryStoreBuilder.finish` (flat runs had it too) is fixed |
| 1 | OUT-RDB | done (bcffb89, third round): each DRC finding can carry the geometry it measured, on request only; a KLayout `.lyrdb` and an ASCII results database that KLayout reads back as written; a violation heat map; a derived-layer dump in the input's format. The audit's own fault found a test hole (a corner-to-corner marker at a non-square distance) and the merge closes it. Open: 39 kinds, measure and custom rules and a 45-degree width keep a point as their marker; `--rdb` refuses several top cells until CLI adds `--top` |
| 1 | LANG-CORE | done (39f998c): `measure` rules as typed expression programs over figures, holes and pairs (seven built-in kinds re-expressed with the built-in kinds' report bytes; the other 76 named with the primitive each lacks), deck `include`, and `hierarchy` controls that are stored and refused unless flat. Open: the 76 kinds (LANG-DRC); a deck's `hierarchy hierarchical` refuses even under `--hierarchy hierarchical` (HIER-2); the deck JSON dump refuses measure rules and hierarchy controls; a deck handed over as bytes cannot include |
| 1 | PERF-FLAT | done (bcc78d6): at 949,817 flat shapes the DRC peak is 477 MB (was 4,061 MB; re-measured in the audit), against KLayout flat's 783 MB as the package measured it; overlap lookup through a box tree (one wide shape no longer slows a run about 19 times); the sweep reaches ten million shapes. Second round reported 11 Dec 2026, audit pending: the memory-guard hole closed, the load arena exact, a boolean merge's transient cut (409 MB at 949,817 and 4,039 MB at ten million against KLayout flat's 4,325 MB, as the package measured it); round 2 done (30a8638): custom, measure and integration checks compute on the freeing allocator too, 406 MB peak at 949,817 shapes on 1 and 4 threads (open: no memory-bound test for custom rules and the integration checks) |
| 1 | IO-INTENT | done (18ca178): UPF (31 commands) and CPF read through the one intent builder, so UPF, CPF and JSON spellings of one intent give one report; four cell-role ERC kinds (retention, isolation, always-on and domain supply). Open: includes bounded in depth and not in total; cell roles are model globs; a retention register's own supply pin and an isolation clamp value are not checked; UPF semantics come from public material, not the standard's text; no second tool reads the same UPF here |
| 1 | PAR | done (973cd52): a stage's DRC, custom and measure rules on one thread budget, merged in deck order with the sequential path as the reference (167 layouts x 9 schedules give its bytes); local rules over 100,000 rows split into regions of whole halo clusters. Open: no wall-clock speed-up measured on this shared machine (3.3x at 4 cores is a projection); peak memory at 4 threads 688 MB against 409 at one, with no test bounding split rules; hierarchical DRC still sequential; one worker on a GPU backend |
| 1 | CLI | done (03dd7d1): `--top` and `--cell` (a layout with several root cells is now refused by name, where it was flattened whole and silently), `--rule` and `--skip-rule` (a rule not selected reads "not selected", never clean), `--area` (every rule runs whole, findings filtered to the window), `--help`, `--version`, `--option=value`, one option table behind the parser, the help and the reference page. Open, in a second round: selection on ERC rules and staged decks is implemented but no test fails when it does nothing; `fill` and `enhance` take no `--top`; the printed version differs from `build.zig.zon`. Open, moved: `--exclude-cell` (HIER-3), clipping the input to the window (IO-STREAM, TILE) Second round merged (see the merge commit): selection held on the ERC corpus and on staged decks, `--top` for fill, enhance and layer dumps, one version from `build.zig.zon`, the count of violations outside an `--area` window in the summary, and a crash on `enhance` with several top cells fixed |
| 1 | IO-STREAM | S05 done for GDSII (merged, see the IO-STREAM merge): a 64 KiB window, gzip by member, refusals at their file offsets, held to a frozen copy of the pre-stream loop; the read-step transient goes, the run's peak (the checks' scratch) does not move; a window reader for TILE. S15 in part: text and JSON stream to stdout, every refusal decided before the first byte. Open: OASIS read whole; findings still held whole (no spill); RDB and lyrdb rendered whole |
| 1 | LANG-DRC | done (4c0f915): `recipe` statements and `--recipe` (narrowed by `--rule`/`--skip-rule`, E3404 for a recipe the deck lacks), `layermap "file"` (.lyp, .lyt, plain table), measure sources `edges`, `windows` and `layer`, `property:` values on findings in the JSON report; layer area, perimeter, figure count, edge lengths and window densities equal KLayout's on a hand drawing (open: `gpurify deck` refuses decks with recipes; text report and results database do not carry properties) |
| 1 | HIER-2 | done (c18fd23): a hierarchical DRC run builds no flat store when nothing reads it, each reason for building it named on stderr; the deck's whole-run `hierarchy` line, with the command line winning; flat and hierarchical gave the same bytes by hand with `--rdb`, `--area`, `--cell`, OASIS and labels. As the package measured it: four local rules to 3 x 10^8 flat shapes in 9 to 10 MB (KLayout deep about 420 MB); six rules at 949,817 shapes in 2.1 s and 386 MB against 6.0 to 6.6 s and 479 MB flat. That is the best case: every shipped deck has a rule that still builds the flat store. The audit's own three faults (the slanted-layer reason, the custom-rule reason, the hierarchy agreement check) were caught by no test: HIER-2B starts there |
| 1 | HIER-2B | parts 0 (f6e9716) and 1 (facc3bb) done: spacing over interacting arrays by pitch (S03), 10^8 quiet elements in 7 MB, border elements through the residue. Part 2 (95efa60) done: seven more kinds per cell (wide-dependent spacing, corner-to-corner and others) with their halos, derived layers evaluated per cell with least-vertex ids (steps 1 and 3). Next: min_spacing_diff back on the any-angle path after D-A1 part 2; step 2 (rank count without the flat store) deferred. Round 3 (cc5faf1): min_spacing_diff and enclosure_euclidean per cell (census per cell 233). Round 4 (69bf00e): edge layers derived per cell. Round 5 (316ae92): derived figures numbered without the flat store, overlapping and covering per cell (asap7 flat-store ids 36 to 0). Next: holes, with_area, with_width, rectangles and with_bbox per cell |
| 1 | HIER-3 | - (after HIER-2B) |
| 2 | P-FRW | done (merged in d9d667d): the random walk held to FastCap within its statistical bound (80/80 under -Dcomparison-tests, run with the owner's approval). Open: per-term errors in the report |
| 2 | E-GRID1 | done for E21 (4436a86): several feeds on one supply net, held to a dense nodal solve, to superposition and to ngspice. Open, moved to E-GRID2: the rest of E24 (current sources from a switching-activity file; today a plain current table) and E25 |
| 2 | P-IND | done (36d33f9, 9ca7c8b): exact self inductance, ports, loop inductance with a return, skin subdivision with a passive ladder, Touchstone after reciprocity and passivity; `pex --loop/--return/--frequency/--sweep/--ladder/--touchstone` (PEX-004 implemented); the brick mutual's axial series; 21 FastHenry rows over ground planes. Open: loop R over a wide plane 1.9 % high (the return grid's 2 cells); loops on the nominal stack only (P-CORNER); a via is one filament; the sweep's snap-to-stop branch untested |
| 2 | P-BEM | done (merged in d9d667d): the boundary-element solve refined, the eight PEX_NEG goldens regenerated in ReleaseSafe with the owner's approval (5ecc207; self-inductance +0.375 % median from the exact self term, capacitance +0.069 % median). Open: the refined solve on the CLI |
| 2 | E-TOPO | done (af52536, 8624b72, and the round 3 merge): patterns with open nets and per-PDK clamp patterns found in IHP's and GF's I/O netlists, with_text any_case, IHP antenna compared, gf180 MDN.17 both rings, MDP.17a/c and LVESD.3a/3b/4b/4c/8b/8c (E39). Open: the DRM's HV/LV double-ring guideline (no rule id), ring bias, LVESD.1/2/5b/6b/6c/7a/11-13 and the HV ESD tables |
| 2 | L-SHORT | done (6d58688): every route between two shorted names (up to 16, then a lower bound), the fewest shapes that break them all with vias preferred, single fixes when one route is all there is, each route's steps with a Place column, opens as pieces and least-gap links, and `--short-net/-ignore/-cut/-window/-order/-labels`; a hand-drawn four-route short gives 4 routes and the expected cut under each option (open: the selection narrows the analysis, not the extraction) |
| 2 | L-MEAS | parts done (0da881b, ed37d56): MOS W and L from the gate's edges, resistor path length, capacitor plate, bipolar emitters, spiral L by Mohan's forms (L12, L13); finned MOS w from fin_pitch and BSIM-CMG junction terms (L14); LDE sd, stepped gates by slice sum, OD and well holes (L18). Open: parallel merges do not sum the junction terms; diagonal and U-shaped gates get no LDE; no FastHenry check of the spiral |
| 2 | D-A1 | parts 1 to 3 done (b7aae33, 1f4dee3, e208acd, round 3 in d9d667d): 45-degree geometry across the edge, width, space, enclosure and octilinear kinds. Open: isotropic octilinear sizing for max_width |
| 2 | P-CORNER | done (0b9f657): corners with temperature, bias, shift, per-corner files, triplet/envelope and sensitivity SPEF, per-corner loops, port node named after its net (OpenROAD reads every wire capacitance). Open: *SC syntax unchecked against the standard text; eight ReleaseSafe PEX_NEG goldens stale (user decision) |
| 2 | L-DEV | done in part (7eb8028): netlist conventions and ignored pins (L17), Spectre device-model instances (L16 part), passive body pins also in ERC patterns (L15 part). Open: L21 pattern-based extraction, cells recognised by name with params, by drawn topology, HV/extended-drain MOS, resistor families, MIM/varactor w,l,m |
| 2 | L-CONN | done in part (f2282aa, round 4 in d9d667d, round 5 in 316ae92): via stacks (L04), duplicate cells (L09), text depth, ports, supply-net lists, must-join pins, port polygons, ignore_ports, globals_are_ports. Open: L05 and the rest of L06; a must-join regression test (audit fault survived) |
| 2 | E-ANT | done in part (f0eb103): E34 to E37; E38 repair edits as a library call. Open: E38 CLI/deck hookup, OpenROAD ledger (OpenROAD refuses DEF pin antenna data) |
| 2 | L-RPT | done in part (cf4aeba): structured LVS report, fix-once grouping, early LVS (L31, L33); KLayout .l2n/.lvsdb written, read back and queried by --xref (L32). Open: hierarchical circuits in the databases, exact terminal shapes, KLayout LVS verdict on the Netgen ledger |
| 2 | E-VOLT | done (c91f0e2): supply voltages through devices, hot-carrier and SOA stress checks, ESD design window (E04, E10, E12) |
| 2 | P-OUT | done in part (c91f0e2): network reduction (coupling ratio, R-only, series, TICER, pi) and reduced-net SPEF/DSPF. Open, round 2 wip: P34, P36, P38, P39, P40 |
| 2 | L-CMP | done (c91f0e2): property tolerances, filters, reduction and merge rules, gate recognition in any input order, equivalence points (L20, L23, L25, L27, L28). Open: a Netgen netlist-vs-netlist harness |
| 5 | X-SVRF | done in part (c91f0e2): SVRF/PVL/PXL lowered to the deck tables, `deck --from`, encrypted decks refused; FreePDK45 ledger 115 agree, 1 differs, 14 theirs_missing, 42 ours_missing. Open: DEVICE, DENSITY and option statements. Round 4 (f482ff8): NET AREA RATIO to antenna rows with `stage:`; FreePDK45 ledger 151 agree, 1 differs, 15 theirs_missing, 5 ours_missing (the five are rules the Calibre deck lacks). Still refused: DENSITY, ACCUMULATE, device property programs |
| 2 | D-NET | done (c91f0e2): DRC layer selection by net (D53, #19), held to an independent flood fill and KLayout |
| 2 | P-RES | done (316ae92): `resistance path|mesh`, regions solved between their terminals, point-to-point through plates (P25, P26), held to closed forms, a Laplace reference and ngspice |
| 2 | L-HIER | steps 1 and 2 done (c91f0e2, 316ae92): per-cell extraction joined at placements, `lvs hierarchical`, `lvs same_cells`. Round 3 wip: steps 3 and 4, Netgen, the load path without flattening |
| 2 | D-S1 | done in part (316ae92): LEF spacing tables, end-of-line qualifiers, influence spacing (D11 to D15 in part). Open: WRONGDIRECTION, EXCEPTEOL, EXCEPTWITHIN, RANGE and the corner over-hold, the D13 qualifiers, D14; a boundary regression test (audit fault survived) |
| 2 | D-S2 | done in part (cbcc1e1): D16 to D21 rows; see the catalog notes for what stays open |
| 2 | D-E | done (f83fc49): D22 to D24 |
| 2 | L-BOX | done in part (e939fbf, c267738): black boxes and the straddle case (L29, L26) |
| 2 | E-SIM | done in part (c267738, f7a1f95, 8b4a684): simulated ERC kinds, ESD export (E08, E09); the JSON refusal regressions landed |
| 2 | D-W, P-DEV | done in part (a89d9d7, d62c1e8): wide-metal and width rows; device-region parasitics (P13; poly over channel counted twice, PEX-011 partial) |
| 2 | E-ESD | done in part (241d0e7): ESD bump point-to-point and transient; the rule-kinds table split into kinds/{drc,edge,erc}.zig landed with it |
| 2 | D-C, E-LATCH, D-MP, E-ANALOG | done in part (d62c1e8): cut classes, latch-up margin and pocket spacing, LELE and SADP decomposition (KLayout comparison not run), eight matching constraints (MP.3/6/8/9/11-13 refused: rule text not in the tree) |
| 2 | L-PROP | done in part (2259d39): LVS property programs (L11); printing a program back is refused |
| 2 | P-PAT | done in part (dadef4e, 136107a): pattern-table capacitance, `gpurify characterise`, `pex_field` engine choice (P01, P02, P04). Total C within 12 % of the field solve; single couplings off by up to 128 % at crossings |
| 2 | E-THERMAL | done in part (cca2aa8): thermal map co-solved with the supply currents, FIT budget, `--thermal-map`, `--power` (ERC-E15 partial: one device thermal resistance per deck, signal nets add no heat) |
| 2 | D-DFM | done in part (8533fd5): defect-area critical area, CMP planarisation, ranged multi-layer patterns, DFM scores, `lde_limit`, via-doubling census (DRC-117 implemented). The corner-score regression test is pending |
| 2 | E-GRID2 | done in part (b69b71d): RLC dynamic IR drop with feed, package and wire inductance, timing windows, VCD loads, CLI options (E22, E23); via and mutual inductance out |
| 2 | P-STACK | done in part (e59cc2a, 08566c6): ITF and ICT readers, process effects on analytical and pattern-priced resistance, LEF RC defaults (P10 to P12); effects inside the field solve, the backside stack (P16) and lowering ITF/ICT into deck `pex` rows are out |
| 1 | HIER | rounds 5 to 10 merged (through e4d13be, dc3620c): per-cell DRC for more operations, edge layers, with_text per cell. Round 11 not started |
| 2 | E-RULES | done in part (c5abfa9, 741a9db): ERC rules in the deck over nets and devices, netlist-only ERC; `through`-device paths have no column (FLOW-006, ERC-H6 partial) |
| 2 | D-A2 | done in part (84e67c8): LEF diagonal kinds, round edge enclosure, true curves (OASIS CIRCLE, GDS round paths), `rule NAME tolerance`, KLayout any-angle comparison. Open: off-45 edge enclosure and edge space, angle tolerance, a KLayout comparison for round enclosure |
| 2 | D-M | done in part (a01780a, 28d579c): `pad_shape`, `slot_pattern`; cell edge-type spacing options held to OpenROAD (D35), `placements("pattern")` (D34 partial, D32), IHP GFil.i shipped (D36). Open: D05, D29, D30, D31, D33 (round 2) |
| 2 | L-3D | done in part (bcd70bb): multi-die LVS through polygon bumps, TSVs as connect vias, interposer faces, an lcm assembly grid (L10; LVS-073 partial) |
| 2 | E-DEBUG | done (7465deb, 955817f): least-resistance path reports, waivers by net, device and path, what-if remove and cut, floorplan-stage grid checks, `--whatif`, `--floorplan`, `--write-waivers` (E40 to E42); `esd_pin_pair` and `esd_path` paths are refused |
| 2 | E-HIER | done in part (7465deb): a per-kind ERC route table, hierarchical net tracing, `--hier` for ERC, the flat run as the byte oracle (E43); round 2 wip |
| 2 | P-3D | done in part (955817f): TSV resistance and depletion capacitance, TSV-TSV coupling, bond R and C, `system --format spef/dspf`, fill inside the field solve (P17, P18 partial); round 2 wip: inter-die coupling, virtual fill |
| 2 | P-SUB | wip (launched 21 Dec 2026) |
| 2 | the rest | - |
| 3 | TILE | done in part (8684a9d, 1739ca9): `--hierarchy tiled`, `--tile <um>`, a raised tile edge reported; the flat cap lift measured (3e8 shapes, 15 min, 336 MB peak, ReleaseFast); LVS, ERC and PEX stay untiled |
| 3 | EARLY | done in part (88fc031, 7a290eb): `drc --early-rules`, `--early-budget`, the class table (S13); DRC only |
| 3 | INCR | done in part (0cd6413, 60dde78): `--incremental <dir>`, a saved DRC region cache keyed on content hashes; first run 0.99x a plain run at 4 threads; `net_spacing` re-checks only regions whose nets changed. Open: the other net rules, incremental net tracing, ERC/LVS/PEX, hierarchical and tiled routes |
| 3 | CKPT | done (a7544b3, regression tests merged): `--checkpoint <dir>`, BLAKE3 keys shared with incremental, E4608 |
| 3 | RESIDENT | done (78479b1, 720404e): `gpurify serve`, a resident deck and layout over a JSON line protocol, the KLayout live-check macro (S14, F12, issue #13) |
| 3 | the rest | - |
| 4 | all | - |
| 5 | FILL | wip (launched 21 Dec 2026) |
| 5 | the rest | - |

### Work lists the comparison ledgers hold

Each `differs` row under `tests/xcheck/` is a measured difference from
another tool, held at its recorded value until the package below closes it
and deletes the row.

| Ledger | Differs | Finding | Package |
|---|---|---|---|
| `fastcap.tsv` | 54 of 58 | the field solve reads 1.0 to 3.6 % under FastCap's extrapolated value on every class | P-BEM |
| `fasthenry.tsv` | 12 of 33 | bars and pairs agree; bends and the spiral differ by the corner model (the spiral 0.2 to 3.6 %) | P-IND round 2 |
| `fasthenry_loops.tsv` | 3 of 12 | a strip over its return agrees at 1 and 100 MHz; at 10 GHz R is 0.01 % and one L 0.002 % off (our skin cut is coarser than FastHenry's extrapolation) | P-IND round 2 |
| `pex_bench.tsv` | 12, 12 and 33 of 39, 38 and 46 (sky130A, gf180mcuD, ihp-sg13g2) | rule-based values against JKU's hand-computed bench | P-PAT, P-STACK |
| `yosys.tsv` | 1 of 16 | an open output port is its own net in ours | IO-NETLIST's next round |
| `netgen.tsv` | 0 of 64 | none on the 16 LVS fixtures | V-TOOLS-2 widens it |

### What the first packages measured

Numbers from the merged benchmark (4 cores, 15 GB, no GPU, one million flat
shapes, six rules; `docs/src/explanation/scale.md` has the tables):

- KLayout's deep mode is 2.6 to 3.1 times as fast as GPurify (2.1 to 2.5 s
  against 6.4 s); GPurify is 1.5 times as fast as KLayout flat and tiled.
- GPurify peaks at 4.1 GB against 0.43 to 0.94 GB, and the peak adds up
  over rules. Memory, not the 2^28 polygon cap, stops it at 3 x 10^6 shapes.
- Four threads run no faster than one.
- One block-wide shape on a layer makes three rules about 19 times slower.

HIER-1 answers the first, PERF-FLAT the second and fourth, PAR the third.
Until they merge, the flat path is not "equal or superior" on scale, and
the plan does not claim it.
