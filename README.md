# GPurify

[![test](https://github.com/OpenFAT/GPurify/actions/workflows/test.yml/badge.svg)](https://github.com/OpenFAT/GPurify/actions/workflows/test.yml)
[![cross](https://github.com/OpenFAT/GPurify/actions/workflows/cross.yml/badge.svg)](https://github.com/OpenFAT/GPurify/actions/workflows/cross.yml)
[![nightly](https://github.com/OpenFAT/GPurify/actions/workflows/nightly.yml/badge.svg)](https://github.com/OpenFAT/GPurify/actions/workflows/nightly.yml)
[![docs](https://github.com/OpenFAT/GPurify/actions/workflows/docs.yml/badge.svg)](https://openfat.github.io/GPurify/)
[![license: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)

Physical verification for integrated circuits: DRC, LVS, ERC and PEX in one
tool, on the CPU or the GPU.

An empty violation table and a run that never executed look the same in most
tools. GPurify tells them apart: every rule says whether it ran and how many
shapes it examined, and a run that could not check everything you asked for
does not pass. The same inputs give the same report bytes on any machine,
thread count or backend.

**Documentation: <https://openfat.github.io/GPurify/>.** Tutorials, how-to
guides, the deck language, and every check GPurify runs: what it catches, how
it is measured, and how to write it in a deck.

## Quick start

GPurify builds from source in a pinned Nix shell, which brings the exact Zig
compiler it needs:

```sh
git clone https://github.com/OpenFAT/GPurify
cd GPurify
nix develop -c zig build -Doptimize=ReleaseFast
./zig-out/bin/gpurify drc my_layout.gds --deck sky130
```

On a layout holding one 100 nm wide `met1` wire, the report lists every rule
with what it examined, then the violation and a summary:

```text
rules:
  ...
  m1.1: ran, examined 1 shapes, found 1 violations
  ...
violations: 1
  m1.1 error layer met1 at (50 nm, 500 nm) measured 100 nm against limit 140 nm on shape 0
summary:
  drc: ran
  erc: not selected
  lvs: not selected
  pex: not selected
  0 rules skipped
  374 rules clean
  1 violations: 1 errors, 0 warnings
```

The exit code is 0 only when every selected check ran and passed, so a
script or CI job can gate on it. [Install GPurify](https://openfat.github.io/GPurify/how-to/install.html)
covers building without Nix and for a GPU, and
[Check your first layout](https://openfat.github.io/GPurify/tutorials/first-layout.html)
walks through a first run.

## What it checks

| Check | What it does | Needs |
|---|---|---|
| [DRC](https://openfat.github.io/GPurify/reference/drc/README.html) | Design rules: width, spacing, enclosure, area, density, cuts, multi-patterning and more | A layout and a deck |
| [LVS](https://openfat.github.io/GPurify/reference/lvs/README.html) | Extracts the layout's devices and nets and compares them with a schematic | A reference netlist (SPICE, CDL, Spectre or Verilog) |
| [ERC](https://openfat.github.io/GPurify/reference/erc/README.html) | Electrical rules: antenna, electromigration and IR drop, ESD, latch-up, voltage and connectivity | Design intent for the voltage- and current-based rules |
| [PEX](https://openfat.github.io/GPurify/reference/pex/README.html) | Extracts wire resistance, capacitance and inductance, written as SPEF, DSPF or a simulator-ready SPICE netlist | The deck's `pex` stack |

## Commands

```text
gpurify <drc|erc|lvs|pex|all> <layout> --deck <file|shipped deck>
gpurify lib <layout> --deck <deck> --spec <spec> --output-dir <dir>
gpurify xor <layout> <other> --deck <deck>
gpurify fill|enhance <layout> <out.gds|out.oas> --deck <deck>
gpurify system <system.json> --reference <netlist>
gpurify compare <reference.spef> <candidate.spef>
gpurify deck <file|shipped deck> --format json
gpurify serve --deck <file|shipped deck>
```

A layout is GDSII or OASIS, or DEF with `--lef`. Common options: `--reference` (the LVS
netlist), `--intent` (ERC design intent), `--currents` (simulated currents
for EM and IR drop), `--quasistatic <net>` (field-solve a net in PEX),
`--format text|json|spef|dspf|spice`, `--backend auto|cpu|cuda|hip`,
`--threads N` and `--hierarchy hierarchical` (DRC's local rules and ERC's
per-cell net checks once per cell, with the flat report; PEX's cell nets
once per cell, written as a hierarchical netlist). The [command-line reference](https://openfat.github.io/GPurify/reference/cli.html)
lists every command and option.

## Status

Rows of [tests/check-catalog.tsv](tests/check-catalog.tsv), the checks a
signoff verifier is expected to handle, by how far GPurify covers them. Each
row has an entry in the [check reference](https://openfat.github.io/GPurify/reference/drc/README.html),
which says what a `partial` or `missing` row lacks.

| Domain | Implemented | Expressible | Partial | Missing |
|---|---:|---:|---:|---:|
| DRC | 62 | 4 | 40 | 0 |
| LVS | 36 | 1 | 24 | 0 |
| ERC | 71 | 3 | 18 | 0 |
| PEX | 9 | 0 | 11 | 0 |
| Flow | 3 | 0 | 13 | 0 |

`Expressible` means the check has no rule kind of its own but can be written
with general deck operations. Open work is tracked in
[issues](https://github.com/OpenFAT/GPurify/issues).

## Decks

A deck is a text file of layers, rules, connectivity and devices.
There are 101 design-rule kinds and 87 electrical-rule kinds.
One of the 101, `slot_pattern`, is never checked: no public source states its
geometry, so a deck that uses it is refused when it loads.
The [deck language reference](https://openfat.github.io/GPurify/reference/deck/README.html)
covers the language, and `gpurify deck <deck> --format json` shows what a
deck compiles to.

Four decks ship in `pdks/`:

| File | Drawn layers | Rules | `device` statements |
|---|---:|---:|---:|
| `ihp_sg13g2` | 266 | 656 | 26 |
| `gf180mcu` | 105 | 902 | 53 |
| `sky130` | 391 | 419 | 36 |
| `asap7` (also `generic_finfet`) | 54 | 248 | 8 |

`asap7` recognises its FinFETs by fin count (`nfin`) and LVS-matches the
OpenROAD-flow-scripts ASAP7 standard cells against their CDL. Its middle of
line has no public resistance, so PEX and IR drop are refused on a layout
that draws it, naming the layer.

## CPU or GPU

The heavy kernels are written once and run on CPU threads or on CUDA or HIP
([Gompute](https://github.com/OmarSiwy/Gompute)), with bit-identical results
either way. `--backend auto` times each kernel class on the GPU it finds at
startup (about 170 ms) and sends work there only where it wins. On an RTX 4060
Laptop, DRC pair distances run 1.95 times faster than 32 CPU threads; f64 field
solves stay on the CPU there, and move to the GPU on cards with fast f64.
`zig build bench` prints the numbers for your machine.

## How it is tested

Every test names its oracle: a hand-worked value, a closed form, a law
(symmetry, round trip, conservation), or a brute-force reference (bitmap DRC,
exhaustive LVS isomorphism, dense nodal solve). Golden reports pin the output
byte for byte, ten readers are fuzzed, and CPU and GPU kernels are compared
bit for bit. A test checks that every catalog row has exactly one entry in
the documentation, carrying the row's status.

Against other tools:

| Tool | Status |
|---|---|
| ngspice | Agrees: Liberty delays and transitions within 0.13 %, leakage within 0.0003 % (`-Dngspice-tests=true`) |
| KLayout | asap7 DRC against OpenROAD-flow-scripts' `asap7.lydrc` on nine ASAP7 cells, rule by rule against the ledger [tests/xcheck/asap7.tsv](tests/xcheck/asap7.tsv): 197 paired rules, two that differ |
| KLayout, foundry decks | sky130, gf180mcu and ihp_sg13g2 DRC against each PDK's own KLayout deck on the foundry's test structures and standard cells, rule by rule against the ledgers in [tests/xcheck](tests/xcheck) (checkouts by `tests/foundry/fetch.sh`). A rule agrees when both sides flag the same structures, those drawn for other rules too: sky130 149 rules agree and 15 differ, gf180mcu 497 and 79, ihp_sg13g2 417 and 63 (the `.cross.tsv` files name the structures) |
| KLayout, translated scripts | `gpurify deck --from klayout-drc` translations of sky130A_mr.drc, OpenRAM's freepdk45.lydrc and asap7.lydrc, run by GPurify against the script in KLayout on the PDK's cells and a random layout, rule by rule against [tests/xcheck](tests/xcheck) `klayout_<deck>.tsv`: 147 agree and 11 differ, 72 and 5, 103 and 6; every difference named, those of projection separations being false violations of ours |
| Magic, translated tech file | `gpurify deck --from magic` of open_pdks' sky130.tech against Magic's own DRC on six sky130_fd_sc_hd cells and a random layout ([tests/xcheck/klayout_sky130_magic.tsv](tests/xcheck/klayout_sky130_magic.tsv)): 37 rules agree, 23 of them finding nothing on either side, and 69 differ; on the cells, by Magic's square corner reach and by gaps other types fill, on the random layout mostly by its paint order, each row saying how much; a rule that can report fewer places than Magic says so when the deck is translated |
| JKU PEX bench | The shipped decks' PEX against the hand-computed values of iic-jku's PEX bench (ground, overlap and sidewall C, sheet R, n cuts in parallel) at the bench's 0.05 %, row by row against [tests/xcheck/pex_bench.tsv](tests/xcheck/pex_bench.tsv): sky130 27 rows agree and 12 differ, gf180mcu 24 and 14, ihp_sg13g2 20 and 26; where a sky130 or gf180mcu capacitance differs, the row states a field solver's value beside both, the bench's own being Magic's fitted formula; the rest is a stack the bench reads otherwise and pads with resistance |
| Magic | A sky130 differential pair extracted by both, simulated in the same ngspice bench on sky130_fd_pr's tt models (Magic's tech file and the models from pinned checkouts, `tests/foundry/fetch.sh`): equal gain, bandwidth within 5.1 % (Magic extracts no wire resistance) |
| FastCap | The field solve's Maxwell matrices against FastCap 2.0 on plates, a wire, coupled wires, crossing buses and combs at three sizes, held to FastCap's own discretisation error (Richardson over three panel sizes) against [tests/xcheck/fastcap.tsv](tests/xcheck/fastcap.tsv): 4 of 58 entries agree; ours is 1.0 % to 3.6 % smaller in magnitude, mean 1.1 % (plates) to 2.2 % (combs), worst the size-1 comb's coupling. See [How GPurify compares with other tools](docs/src/explanation/against-other-tools.md); a TSV's liner and a face-to-face bonded plate pair the same way against [tests/xcheck/fastcap_3d.tsv](tests/xcheck/fastcap_3d.tsv): 4 of 4 agree; the ihp_sg13g2 deck's `fringe_cap` on lone wires, each metal within the error its deck states |
| FastHenry | The inductance solve against FastHenry 3.0 on straight wires, parallel pairs, an L bend and a spiral at three sizes against [tests/xcheck/fasthenry.tsv](tests/xcheck/fasthenry.tsv): wires and pairs agree to its print, the bend and spiral differ by the corner model (FastHenry's one square against GPurify's 0.617); loops through a return at 1 MHz to 10 GHz against [tests/xcheck/fasthenry_loops.tsv](tests/xcheck/fasthenry_loops.tsv): a strip over a return strip to 0.01 %, a pair over a ground strip and a spiral over a return plane (FastHenry's `g`, to its own 1.8 % and 5.1 %) within 3 % and 5 %, the pair's resistance 1.9 % high from GPurify's coarse return grid |
| Netgen | Every LVS fixture: GPurify's extracted netlist against the same schematic in Netgen 1.5, beside GPurify's own LVS, against [tests/xcheck/netgen.tsv](tests/xcheck/netgen.tsv): all 16 verdicts and all device and net counts agree (6 match, 10 mismatch in both) |
| Netgen, black boxes | Every black-box and swappable-pin LVS fixture: the same reference in Netgen 1.5 with each `lvs blackbox` side a `model ... blackbox` and each `lvs swappable` row a `permute`, against [tests/xcheck/netgen_boxes.tsv](tests/xcheck/netgen_boxes.tsv): 20 of 23 verdicts agree; two pins GPurify finds unlabelled are no pins of the netlist Netgen reads, and Netgen compares a box declared on one side as a cell on both |
| Yosys | Cell and net counts per module of the structural Verilog LVS cases against Yosys against [tests/xcheck/yosys.tsv](tests/xcheck/yosys.tsv): 15 of 16 agree; an unconnected output port is a net of its own in GPurify and no net in Yosys |
| OpenROAD | Not compared: OpenRCX needs a placed and routed LEF/DEF design and a calibrated extraction rules file, which the test data lacks |

The KLayout, Magic, Netgen, FastCap, FastHenry and Yosys comparisons run with
`-Dcomparison-tests=true` inside `nix develop .#comparison`, on the pinned
checkouts `tests/foundry/fetch.sh` makes, and the nightly workflow runs them.
The nightly passes only when the failed tests are exactly those
[tests/xcheck/known_failures.tsv](tests/xcheck/known_failures.tsv) names;
today it names none.

## Development

```sh
nix develop -c zig build test -Dgpu=false                        # every suite, CPU only
nix develop -c zig build test -Dgpu=false -Doptimize=ReleaseSafe # with the slow tests
nix develop -c zig build test -Doptimize=ReleaseSafe -Dgpu-tests=true # CPU against GPU, needs a driver
nix develop .#docs -c docs/diagrams/render.sh && nix develop .#docs -c mdbook serve docs
```

[AGENTS.md](AGENTS.md) holds the working rules for contributors, human or
agent, and [docs/STYLE.md](docs/STYLE.md) the style the documentation
follows. Bugs and feature requests go to
[issues](https://github.com/OpenFAT/GPurify/issues).

## License

MIT. See [LICENSE](LICENSE).
