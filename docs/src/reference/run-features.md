# Run features

These features change how a run is organised rather than what a rule measures. They cover
waivers, staged decks, routed designs, custom rules, layout edits, re-checks after an edit, the
triage of large result sets and the checkpoint a long run resumes from.

## Waivers and stages

### FLOW-001: Geometric waivers

**What it catches.** A violation that the design team has reviewed and accepted, such as a known
exception inside an IP block. Without waivers, every run reports the same accepted violations and
the real new ones get lost among them. A waiver records the exception once, in the layout, and
every later run honours it.

**How GPurify measures it.** A waiver is a shape on a layer that the deck names for one rule. A
violation of that rule whose marker point lies on a waiver shape, its boundary included, is
waived. GPurify lists it under `waived`, not under `violations`, and the rule's count drops by
one. A waived violation does not fail the run. Because the waiver is drawn in the layout, a waiver
inside a cell waives at every placement of that cell, however it is turned or mirrored.

**In the deck.**

```text
waive <rule id> <layer>
```

```text
grid 5nm
layer met1 = gds(68, 20)
layer waive_m1 = gds(255, 1)
rule m1.1 width(met1) >= 140nm
waive m1.1 waive_m1
```

**Example violation.** Two met1 wires 0.1 µm wide, with a waiver shape drawn over the right one:

```sh
gpurify drc waive.gds --deck waive.deck
```

```text
rules:
  m1.1: ran, examined 2 shapes, found 1 violations
violations: 1
  m1.1 error layer met1 at (1000 nm, 50 nm) measured 100 nm against limit 140 nm on shape 0
waived: 1
  m1.1 error layer met1 at (6000 nm, 50 nm) measured 100 nm against limit 140 nm on shape 1
...
```

The wire at (6 µm, 0.05 µm) is 100 nm wide against the 140 nm limit, but its marker lies on the
waiver shape, so only the left wire counts. A rule may have several waiver layers, each stated
once. A waiver for a rule id that the deck does not have would waive nothing, so GPurify refuses
the deck:

```text
error: deck waive_bad.deck: Malformed
  waive m1.9: no rule of the deck has that id
```

**Status and limits.** Implemented. A waiver matches the violation's marker point, not its whole
geometry: a waiver shape must cover the point the report prints. Waivers are not matched by
pattern.

**Sources.** Siemens Calibre Auto-Waivers, which keeps waivers on a geometry layer; Cadence
Pegasus waivers.

### FLOW-002: Staged runs on a dirty design

**What it catches.** On an early layout, thousands of small violations hide the few gross ones that
cause them. A staged deck checks the gross rules first. When a stage finds an error, the later
stages are not checked, so you fix the causes before you look at the details.

**How GPurify measures it.** A `stage` line starts a stage. The rules after it, up to the next
`stage` line, belong to it. GPurify checks the stages in the order written. Once a stage finds an
error, every rule of every later stage reports `skipped`, with nothing examined and nothing found.
A warning does not stop the run. DRC stops at its first stage with an error. ERC runs every stage,
and GPurify withdraws the results of the stages after the first one with an error.

A deck can also name subsets of its rules with [`recipe`](deck/recipes.md) lines; a run that
selects one (`--recipe <name>`) checks only its rules and reports every other rule
`not selected`.

**In the deck.**

```text
stage <name>
rule <id> ...
stage <name>
rule <id> ...
```

```text
grid 5nm
layer met1 = gds(68, 20)
ignore gds(255, 1)
stage gross
rule m1.1 width(met1) >= 140nm
rule m1.2 space(met1) >= 140nm
stage signoff
rule m1.6 area(met1) >= 0.083um2
```

Every rule of a staged deck belongs to a stage, so no rule may come before the first `stage` line.
Each stage's rules are written together, and a stage name appears once. A deck with no `stage`
line checks every rule.

**Example violation.** The two narrow wires of the waiver example, with no waiver:

```sh
gpurify drc waive.gds --deck stage.deck
```

```text
rules:
  m1.1: ran, examined 2 shapes, found 2 violations
  m1.2: ran, examined 0 shapes, found 0 violations
  m1.6: skipped, an earlier stage of the deck found errors; fix those first, examined 0 shapes, found 0 violations
violations: 2
  m1.1 error layer met1 at (1000 nm, 50 nm) measured 100 nm against limit 140 nm on shape 0
  m1.1 error layer met1 at (6000 nm, 50 nm) measured 100 nm against limit 140 nm on shape 1
...
```

Stage `gross` finds two wires 100 nm wide against the 140 nm limit, so `m1.6` in stage `signoff`
is skipped.

> [!WARNING]
> A skipped stage looked at nothing. A run that stops at an early stage does not pass, and its
> later rules have not been checked.

**Status and limits.** Implemented. You choose the subset in the deck; GPurify does not pick the
early rules for you.

**Sources.** Siemens Calibre nmDRC-Recon; Synopsys IC Validator Explorer.

## Routed designs

### FLOW-003: SoC integration checks

**What it catches.** Mistakes in assembling a placed-and-routed design that no shape rule sees.
Examples are fill or a block outside the die, two blocks overlapping, a standard cell off its row's
sites, a pin off its routing tracks and a vertex off the manufacturing grid. Each one breaks the
next tool in the flow or the mask build.

**How GPurify measures it.** When the layout is a DEF file, a DRC run adds seven checks on the
design, each reported like a rule and each read from LEF/DEF 5.8:

| Rule | Flags |
|---|---|
| `def.fill_outside_die` | A `FILLS` shape not wholly inside the `DIEAREA`. The measured value is the fill shape's area. |
| `def.component_outside_die` | A placed component whose `SIZE` box is not wholly inside the `DIEAREA` |
| `def.component_overlap` | Two placed components whose boxes overlap in area. `CLASS COVER` macros, such as bumps, are left out. The measured value is the overlap area. |
| `def.off_site` | A placed `CORE` cell whose origin is on no site of any `ROW` |
| `def.pin_off_track` | A placed pin whose shape centre is on no `TRACKS` line of its layer |
| `def.off_manufacturing_grid` | A shape vertex off the LEF `MANUFACTURINGGRID` |
| `def.cell_edge_spacing` | Two placed cells' typed edges closer than the LEF cell edge spacing table allows. See the DRC pages for this rule. |

Each finding is on no layer and no shape. Its point is the lower-left corner of the offending shape
or component.

**In the deck.** Nothing to write for the integration checks. Name the deck's layers as the LEF
names them, and run DRC on the DEF with its LEF files, technology first:

```sh
gpurify drc soc.def --lef tech.lef --deck soc.deck
```

```text
grid 1nm
layer met1 = gds(1, 0)
layer via1 = gds(2, 0)
layer met2 = gds(3, 0)
rule m1.w width(met1) >= 140nm
rule m2.s space(met2) >= 200nm
connect conductors [met1, met2]
connect via via1 [met1, met2]
connect label met1 names met1
connect label met2 names met2
```

**Example violation.** The die is 200 µm square, and a fill shape hangs over its right edge. Two
5 µm blocks overlap. An inverter sits at x = 1010 nm on a row whose sites are 200 nm apart, and a
pin is centred at y = 10150 nm, between met1 tracks 200 nm apart:

```text
rules:
  m1.w: ran, examined 4 shapes, found 0 violations
  m2.s: ran, examined 1 shapes, found 0 violations
  def.fill_outside_die: ran, examined 1 shapes, found 1 violations
  def.component_outside_die: ran, examined 4 shapes, found 0 violations
  def.component_overlap: ran, examined 1 shapes, found 1 violations
  def.off_site: ran, examined 2 shapes, found 1 violations
  def.pin_off_track: ran, examined 2 shapes, found 1 violations
  def.off_manufacturing_grid: ran, examined 7 shapes, found 0 violations
  def.cell_edge_spacing: ran, examined 0 shapes, found 0 violations
violations: 4
  def.fill_outside_die error at (199000 nm, 100000 nm) measured 2000000 nm^2 against limit 0 nm^2
  def.component_overlap error at (4000 nm, 4000 nm) measured 4000000 nm^2 against limit 0 nm^2
  def.off_site error at (1010 nm, 10000 nm) measured 0 against limit 1
  def.pin_off_track error at (59900 nm, 10050 nm) measured 0 against limit 1
...
```

The two blocks overlap by 2 µm × 2 µm, which is 4000000 nm² against a limit of none. For the
placement checks, `measured 0 against limit 1` means the cell or pin is on no site or track.

**Status and limits.** Partial. Macro synchronisation, which compares a macro's own layout with its
LEF abstract, is not checked.

**Sources.** Si2 LEF/DEF 5.8 Language Reference (`DIEAREA`, `FILLS`, `ROW`, `TRACKS`,
`MANUFACTURINGGRID`, `CLASS COVER`); Synopsys IC Validator.

### FLOW-004: Interface DRC between top level and blocks

**What it catches.** A top-level wire that breaks a design rule against a block's pins or
obstructions. A block is often delivered as a LEF abstract, without its full layout. A top-level
route that runs too close to the block's boundary fails at sign-off, after the block is merged.

**How GPurify measures it.** A DEF layout draws every placed block's LEF abstract, its pin and
obstruction shapes, on the deck's layers beside the top-level routing. The deck's rules then check
them together, so a top-level wire is measured against a block's obstruction like any other shape.

**In the deck.** Nothing to write beyond the rules. Run DRC on the DEF with the LEF files that hold
the blocks' abstracts. The example uses the deck of FLOW-003:

```sh
gpurify drc iface.def --lef tech.lef --deck soc.deck
```

**Example violation.** A 5 µm block whose met2 obstruction covers it, and a 0.4 µm met2 power wire
100 nm from its right edge:

```text
rules:
  m1.w: ran, examined 1 shapes, found 0 violations
  m2.s: ran, examined 1 shapes, found 1 violations
...
violations: 1
  m2.s error layer met2 at (15050 nm, 12500 nm) measured 100 nm against limit 200 nm on shape 0 and shape 1
...
```

The wire is 100 nm from the block's obstruction at x = 15.05 µm, against the 200 nm limit.

**Status and limits.** Partial. GPurify reads no block layout: the abstract stands in for it, so
there is no hierarchical DRC inside a block. A violation between two shapes of one abstract is
reported like one at the interface, and the report does not tell them apart.

**Sources.** Si2 LEF/DEF 5.8 Language Reference (`MACRO`, `PIN`, `OBS`); Siemens Calibre; Synopsys
IC Validator.

## Tool integration

### FLOW-005: In-design live DRC

**What it catches.** A design-rule violation at the moment a layout editor or a generator draws it,
instead of in a separate batch run later. Live DRC shortens the loop between drawing and fixing.

**How GPurify measures it.** [`gpurify serve`](serve.md) reads and validates the deck once and
keeps it, with one layout, in memory. An editor or a generator sends it one JSON request per line:
load a layout, add or remove shapes in a cell, check DRC (in a window or on the whole layout) or
ERC, list the findings, ask for the net under a point, save. Each check answers with the JSON report
that `gpurify drc` or `gpurify erc --format json` writes for a file holding the same layout state.
After an edit, DRC re-runs only the regions the edit reaches, as
[FLOW-008](#flow-008-incremental-re-verification) does, and the answer counts the regions reused and
re-checked. A malformed request answers with its code (E4801 to E4810) and leaves the process and
its state as they were.

The KLayout macro `tools/klayout/gpurify_live.py` sends KLayout's edits to serve, as boxes and
polygons added and removed per cell, and shows the findings in the marker browser. With its live
toggle on, it checks the visible area after each committed edit
([Check live in KLayout](../how-to/check-live-in-klayout.md)). `gpurify deck` writes a deck's
compiled layers and rules as JSON, with the values a generator asks for, such as minimum width,
spacing and enclosure ([Dump a deck as JSON](../how-to/dump-a-deck.md)).

**In the deck.** Nothing to write in the deck.

```sh
gpurify serve --deck asap7
```

**Example violation.** The ASAP7 inverter cell, loaded, checked, and then given an M1 box 18
database units (4.5 nm) wide:

```json
{"id":1,"op":"load","layout":"inv.gds"}
{"id":1,"ok":true,"op":"load","layout":"inv.gds","dbu_per_um":4000}
{"id":2,"op":"check"}
{"id":2,"ok":true,"op":"check","passed":true,"reused":0,"rechecked":62,"report":{...}}
{"id":3,"op":"edit","cell":"INVx1_ASAP7_75t_R","add":[{"layer":"M1","box":[0,0,18,400]}]}
{"id":3,"ok":true,"op":"edit","added":1,"removed":0}
{"id":4,"op":"check"}
{"id":4,"ok":true,"op":"check","passed":false,"reused":54,"rechecked":8,"report":{...}}
{"id":5,"op":"results"}
{"id":5,"ok":true,"op":"results","current":true,"findings":[{"rule":"M1.W.1","layer":"M1","severity":"error","at":[9,218],"box":[0,-36,648,218]},...]}
```

The second check reuses the 54 regions the box does not reach and finds M1.W.1 (4.5 nm against
18 nm), M1.S.1 and M1.S.3, the three findings a cold `gpurify drc` of the edited file reports.

**Status and limits.** Partial. serve talks to one client over standard input and output; there is
no socket. Edits are GDSII boundaries and boxes in one cell at a time. An OASIS layout loads and
checks, but cannot be edited. ERC, net tracing, and the DRC kinds that do not go by region run
whole on each check, and LVS and PEX are not offered. The KLayout macro reloads the whole layout
for an instance, path, text or holed polygon change. Its menu entries and live toggle are not run
by the tests; its edit path and batch mode are. There is no Magic integration.
Open issue: [FLOW-005: In-design / live DRC](https://github.com/OpenFAT/GPurify/issues/13).

**Sources.** Siemens Calibre RealTime; Synopsys IC Validator Live; Cadence Pegasus.

### FLOW-006: User-programmable rules

**What it catches.** A process or design rule that no built-in check expresses. A team writes it
once, and it runs and reports like any other rule.

**How GPurify measures it.** A program built on GPurify's library adds a custom DRC rule as a
function, with the rule id, the layers it reads and its severity. GPurify calls the function with
those layers and keeps the accounting itself. A rule whose layers are all empty is `skipped` and
never called. Its examined count is the shapes and edges on its layers. Its violations are sorted
and repeats dropped. A violation on a layer the rule did not declare, outside the layout, or with a
value that is not finite refuses the rule and discards its violations. The same program can give
its runs decks built in code, each named as the shipped decks are.

**In the deck.** A DRC rule over shapes, holes, pairs of shapes, edges, density windows or a whole
layer, and an ERC rule over nets or devices, is written in the deck itself as a `measure` rule,
with no code (see [Measure rules](deck/measure.md) and its [ERC rules](deck/measure.md#erc-rules)).
Any other custom rule is code, not deck text.

```text
rule fg measure(nets, where: gates > 0 and not port, require: terminals > gates)
```

**Status and limits.** Partial. A custom ERC rule in code is not supported. An ERC `measure` rule
reads terminal counts by role, ports, supplies, paths to a supply and propagated voltages; it
cannot follow a path through a chosen device kind or read geometry, and a rule using what it
cannot say is refused by name at deck load. A DRC `measure` rule reads shapes, holes, pairs of
shapes, edges, density windows and whole layers only (see
[DRC-115](drc/dfm.md#drc-115-equation-based-drc)), and there is no scripting language. Open issue:
[FLOW-006: User-programmable rules](https://github.com/OpenFAT/GPurify/issues/14).

**Sources.** Siemens Calibre TVF; KLayout's Ruby and Python DRC scripts.

## Layout edits and re-verification

### FLOW-007: Fill insertion

**What it catches.** A metal layer whose density in some window is below the foundry's minimum.
Chemical-mechanical polishing dishes a sparse area and erodes a dense one, so the foundry asks for
a density range in every window. Fill adds unconnected squares of metal until each window is in
range.

**How GPurify measures it.** `gpurify fill` reads each `fill` line of the deck and draws squares
on its fill layer. The squares are `size` on a side, on a grid `size + space` apart from the
lower-left corner of the die. A square goes only where it lies wholly inside the die and on nothing of
the density layer. It stays `keep` from every shape of the `avoid` layers, diagonally too at
corners, and `space` from fill already drawn. GPurify takes squares in rows from the bottom,
left to right. It takes one only while a window that holds it is below a `density` or
`global_density` minimum, and only if no window that holds it would then pass a maximum. A window
the grid leaves short is packed again off the grid, from its bottom-left corner up. One that is
still short stays so, and its rule reports it.

The line can raise the targets: `cover_density` fills every window to a fraction, `density_balance`
keeps neighbouring windows within a step of each other, and `density_cmp` keeps every window within
a range of the densest. It can give several sizes, largest first, a row `stagger`, and a keep per
avoided layer (`keep_by`). With `critical "<pattern>"` it keeps `critical_keep` from the matching
nets, estimates the lateral coupling each square adds to them with the analytical extraction's
parallel-plate term, folds each square in as PEX's `pex_fill` treatment does (floating by
default), and reports the added capacitance per net; `max_coupling` is held to an upper bound of
it. With `masks` each square goes on the mask with less metal around it, `mask_space` from its own
mask's shapes. With `ground` each square is tied to a net by a cut, or by a bar to a tied
neighbour, and one that cannot be is not drawn. `--eco` re-fills an edited filled layout: it takes
out the squares the edit blocks, fills what is then short and leaves every other byte alone.
Site blocking runs tile by tile on `--threads` threads; the output is the same bytes for any tile
size and thread count.

![A 40 µm die with met1 bars along the bottom and top and a nofill box in the middle; 80 fill squares bring each of four 20 µm windows to 0.3 density](../diagrams/flow-007.svg)

GPurify writes the input layout to the output file with the squares added to its top cell. It then
runs DRC on that file and reports it, with DRC's exit status, so a run that exits 0 wrote a layout
that passes the deck.

**In the deck.**

```text
fill <fill layer> for <density layer> size <length> space <length> keep <length> avoid [<layer>, ..]
```

```text
grid 5nm
layer met1 = gds(68, 20)
layer met1_fill = gds(68, 28)
layer nofill = gds(68, 99)
layer met1_all = met1 or met1_fill
rule m1.pd.min density(met1_all; window: 20um, step: 20um) >= 0.3
rule m1.pd.max density(met1_all; window: 20um, step: 20um) <= 0.7
rule m1.fill.d space(met1_fill, met1) >= 1um
fill met1_fill for met1_all size 2um space 1um keep 1um avoid [met1, nofill]
```

The density layer is usually the metal and its fill together. The deck's own rules check what fill
drew: here `m1.fill.d` holds the fill 1 µm from drawn metal.

**Example output.** A 40 µm die has a met1 bar 2 µm wide along its bottom and top edges. Each
20 µm window starts at a density of 0.1:

```sh
gpurify fill fill.gds filled.gds --deck fill.deck
```

```text
rules:
  m1.pd.min: ran, examined 4 shapes, found 0 violations
  m1.pd.max: ran, examined 4 shapes, found 0 violations
  m1.fill.d: ran, examined 13 shapes, found 0 violations
violations: 0
...
wrote filled.gds: 80 fill squares
```

Each window needs 80 µm² more metal to reach 0.3, which is 20 squares of 4 µm². The last line goes
to standard error; the report goes to standard output.

**Options.**

| Parameter | Value | Meaning |
|---|---|---|
| `for` | layer | The layer whose `density` and `global_density` rules set how much to draw. A line whose density layer no such rule measures is refused. |
| `size` | length | The side of a fill square. Positive. |
| `space` | length | The gap between fill squares, and from fill already drawn. Positive. |
| `keep` | length | The least distance from every shape of the `avoid` layers. Zero or more. |
| `avoid` | list of layers | The layers fill keeps away from: the drawn metal and any no-fill layer. |

**Status and limits.** Implemented. Fill is square. The reported coupling is lateral: coupling to
the layers above and below, and between squares, is not in it, and `max_coupling` is held to an
upper bound instead. With `link`, a window with no
ground shape of its own can stay short beside one that is full. Fill reads the flat layout, not the hierarchy. Two `fill` lines for one
density layer each fill as if the other drew nothing. Every layer a line reads must be rectilinear.
The optional keys are on the [fill and enhance](deck/fill-and-enhance.md) page. Open issue:
[FLOW-007: Fill insertion](https://github.com/OpenFAT/GPurify/issues/15).

**Sources.** KLayout `Cell#fill_region`; OpenROAD `density_fill`; Siemens Calibre SmartFill;
Synopsys IC Validator; Cadence Pegasus.

### FLOW-008: Incremental re-verification

**What it catches.** The violations an edit adds or removes, without checking the whole layout
again. A router or an editor that changes a few shapes needs an answer in the time of the change,
not in the time of a full run.

**How GPurify measures it.** `--incremental <dir>` keeps a state file in `<dir>`. A run reads the
state the previous run left, checks, and writes the state for the next run. The report is the same
bytes as a run without `--incremental`.

The state is keyed on contents, never on paths or times. It records the deck's text and every file
the deck includes, the options that change what the state holds, and one hash per shape of the
layout. A state written for another deck is refused by name, before anything runs, and so is a
state written with other options: findings with markers (`--rdb`, `--area`) and without. A state
that is truncated, corrupt or written by another GPurify version is set aside with a note, and the
run checks everything and replaces it.

Such a run holds every derived layer at once, where a plain flat DRC of a layout of a million drawn
vertices or more holds [a group of rules' layers at a time](../explanation/scale.md#a-few-rules-at-a-time).
On a routed gf180mcu block with 68,000 transistor pairs that is a peak of 1,957 MB instead of
1,231 on one thread, and 2,152 instead of 1,758 on four, before the state itself.

For DRC, a rule whose kind goes by region cuts its shapes into regions. A region is a union of
groups of shapes, where each shape of a group lies within the rule's reach of another one. The rule's findings
and its count of examined shapes add up over the regions. The state keeps each region's shapes,
by hash, and its findings. On the next run, a region is reused when every shape in it is still
there, in the same order, and no other shape lies within the rule's reach of them. Only the
shapes left over are checked again. [Which kinds go by region](drc/incremental.md) lists the
route of every kind. A `net_spacing` rule goes by region too, and a region of it is reused only
while the nets part its shapes as before, so an edit that joins or splits two nets re-checks the
regions whose shapes it joined or split. The nets themselves are still traced over the whole
layout. Density, design-wide, stack, tap and colouring kinds run whole, as do custom and measure
rules. Stages and waivers apply after the regions are put together, so they behave as
in a full run.

ERC, LVS and PEX run whole under `--incremental`: every ERC check, the whole LVS comparison and
every PEX extraction. Nothing in them is narrowed to the nets an edit changed.

**In the deck.** Nothing to write in the deck.

```sh
gpurify drc top.gds --deck top.deck --incremental .gpurify
# edit top.gds
gpurify drc top.gds --deck top.deck --incremental .gpurify
```

The second run prints the report a full run prints. On stderr, it says how many rules went by
region, how many regions it reused, and how many it checked again over how many shapes. After one
added square on the synthetic layout below:

```text
note: incremental: 4 of 6 DRC rules by region, 586 regions reused, 4 checked again over 4 shapes
```

A program built on GPurify's library can also re-check a layout held in memory after each edit
(`gpurify.incremental.recheck`). It re-runs the local rules only on the groups of shapes within
their reach of what the edit added or removed, and keeps the previous findings elsewhere.

**Speed.** Measured on the synthetic layout of [Scale](../explanation/scale.md) (seed 1, 949,817
shapes drawn, 2,389,549 shapes on the rule layers), its deck of six rules, and one m1 square of
150 nm added to the top cell. GPurify built ReleaseFast at commit `a387215`, on a machine with 4
CPU cores and no GPU, shared with other work (load average 3 to 5). Wall time of each run; a semicolon separates two series run at different loads:

```text
zig build synth -- --seed 1 --shapes 1000000 --out synth
gpurify drc synth/synth.gds --deck synth/synth.deck --incremental st     # first run: writes the state
# edited.gds: synth.gds with one BOUNDARY on gds(1, 0) from (300000, 300000) to (300150, 300150) nm
gpurify drc synth/edited.gds --deck synth/synth.deck                     # full run
gpurify drc synth/edited.gds --deck synth/synth.deck --incremental st    # re-check, from the first run's state
```

| Run | Threads | Time (s) |
|---|---|---|
| Full run, unedited | 4 | 3.59, 3.33, 3.40, 5.31 |
| First `--incremental` run, unedited (no state yet) | 4 | 5.50, 5.92, 5.99, 5.99 |
| Full run, edited | 4 | 3.75, 3.91, 3.84; 5.42, 5.84, 5.18 |
| `--incremental` re-check, edited | 4 | 1.75, 1.74, 1.73; 2.28, 2.23, 1.87 |
| Full run, edited | 1 | 5.56, 5.63, 5.64 |
| `--incremental` re-check, edited | 1 | 2.62, 2.81, 2.87 |

The re-check is 2.0x to 2.4x faster than the full run, by medians of runs under the same load; its
report is the full run's, byte for byte. It keeps 586 regions of the four local rules and checks
the one new square in each; reading the layout, building the flat layout, hashing its shapes, the
two density rules (which run whole) and writing the 24.8 MB state are the time left.

A first run, with no state yet, cuts every local rule into regions and runs them on the same
workers as a plain run, and writes the state. At commit `1c0a2a8`, the same layout and machine
under a load average of 8 to 10, wall time of each run:

| Run | Threads | Time (s) | Median |
|---|---|---|---|
| Plain run, unedited | 4 | 6.82, 7.01, 6.20, 6.27, 7.04 | 6.82 |
| First `--incremental` run, unedited | 4 | 6.40, 6.50, 6.80, 6.75, 7.05 | 6.75 |
| Plain run, unedited | 1 | 6.07, 5.48, 5.32 | 5.48 |
| First `--incremental` run, unedited | 1 | 6.05, 5.66, 6.15 | 6.05 |

So the first run costs 0.99x a plain run on 4 threads and 1.10x on 1. Before that commit it ran the
regions one at a time and cost about 1.7x. Its report is the plain run's, and its state is the same
bytes on 1 and 4 threads.

**Status and limits.** Partial. ERC, LVS and PEX run whole. The nets are traced over the whole
layout on every run. Of the net kinds only `net_spacing` goes by region; `stack_spacing`,
`max_distance_to_tap` and `defect_area` run whole. A run under `--hierarchy hierarchical` or
`tiled` runs every rule as it would without `--incremental`, and the state it leaves holds no
regions: a region is keyed on the hashes of flat shapes, which those runs never build, and their
own units do not key one yet. A cell's findings depend on what its placements put within reach of
it, not only on the cell, so a cell key would hash the cell's subtree and every placement's
surroundings. A tile's edge is chosen from the layout, so an edit can move every tile, and the
shapes a tile reads come from expanding the hierarchy, the work the key would have to repeat. A state holds one hash per shape: if two different shapes shared a
128-bit hash, a region could be reused over the wrong shape. The odds are negligible, but not
zero. Open issue:
[FLOW-008: Incremental / ECO re-verification](https://github.com/OpenFAT/GPurify/issues/16).

**Sources.** Cadence Pegasus; Synopsys StarRC datasheet.

### FLOW-009: Automated layout enhancement

**What it catches.** Single-cut vias and narrow power straps that pass the rules but weaken the
design. A single cut fails open more often than a pair, and a narrow strap carries more IR drop and
electromigration stress. Adding a second cut and widening the straps where there is room raises
yield without a redesign.

**How GPurify measures it.** `gpurify enhance` proposes two kinds of edit. For each
`via_redundancy` rule, it adds a second cut beside each single-cut via. The cut goes to the first
of the four neighbours one `pitch` away that lies wholly on both metals and `space` from every cut. For a via
with no such room, it takes the first neighbour `space` from every cut and extends each metal under
it. For each `widen` line, it adds a strip along both long sides of every rectangle on the layer
whose net carries a matching label. An edit that would touch another net is never tried. GPurify
then runs DRC on the result and takes back every edit near a violation the input did not have, and
repeats until none is left.

![Net s: a 1 µm met1 and met2 pad with one via and a second via added 320 nm to its right; net VPWR: a 1 µm met2 strap widened by 0.5 µm on each side](../diagrams/flow-009.svg)

The output has no violation that the input lacked, and its redundant-via rate does not fall. Like
`fill`, `enhance` writes the edited layout, then reports DRC on it with DRC's exit status.

**In the deck.**

```text
rule <id> via_redundancy(<cut>, <lower>, <upper>; pitch: <length>, space: <length>) >= <fraction>
widen <layer> net "<pattern>" by <length>
```

```text
grid 5nm
layer met1 = gds(68, 20)
layer via = gds(68, 44)
layer met2 = gds(69, 20)
connect conductors [met1, met2]
connect touch_within_layer
connect via via [met1, met2]
connect label met1 names met1
connect label met2 names met2
rule m1.1 width(met1) >= 140nm
rule m1.2 space(met1) >= 140nm
rule via.2 space(via) >= 170nm
rule via.rv via_redundancy(via, met1, met2; pitch: 320nm, space: 170nm) >= 0.9
widen met2 net "VPWR" by 500nm
```

**Example output.** Net `s` is a 1 µm met1 and met2 pad joined by one 0.15 µm cut. Net `VPWR` is
a met2 strap 1 µm wide and 20 µm long:

```sh
gpurify enhance enhance.gds enhanced.gds --deck enhance.deck
```

```text
rules:
  m1.1: ran, examined 1 shapes, found 0 violations
  m1.2: ran, examined 0 shapes, found 0 violations
  via.2: ran, examined 1 shapes, found 0 violations
  via.rv: ran, examined 1 shapes, found 0 violations
violations: 0
...
wrote enhanced.gds: 1 redundant cuts, 2 strap sides widened; via.rv: 0 of 1 vias with two cuts or more, rate 1.0000 before, 1 of 1, rate 1.0000 after
```

GPurify adds a second cut 320 nm to the right of the first and widens the strap to 2 µm. The last
line goes to standard error. For each `via_redundancy` rule on drawn layers it gives the rule's
own counts on the input and on the output: the vias, those with two cuts or more, and the
redundant-via rate. Each kept cut doubles one single-cut via, so the vias with two cuts or more
rise by the cuts added.

**Options.**

| Parameter | Value | Meaning |
|---|---|---|
| `pitch` | length | How far from a single cut its second cut goes, left, right, up or down. |
| `space` | length | The least distance from the second cut to every other cut. |
| `net` | glob | The labels of the nets whose straps are widened: `*` matches any run of characters, `?` one character. |
| `by` | length | The width of the strip added along each long side. |

**Status and limits.** Partial. GPurify adds no new power straps or via arrays, spreads no wires,
and makes no timing-aware choices. Open issue:
[FLOW-009: Automated DRC-clean layout enhancement](https://github.com/OpenFAT/GPurify/issues/17).

**Sources.** Siemens Calibre DesignEnhancer; Xu and others, "Redundant-via enhanced maze routing
for yield improvement", ASP-DAC 2005, for the redundant-via rate.

## Triage

### FLOW-010: Clustering of large result sets

**What it catches.** A systematic error that shows up thousands of times, such as one cell placed
across a die. Listed one by one, it buries every other violation. Clustered, it reads as one line
with a count and a bounding box.

**How GPurify measures it.** GPurify groups each rule's violations by single linkage. Two markers
of one rule at most the reach apart are in one cluster, and so is every marker chained to them. Distance is Euclidean, marker to marker. Clusters are listed largest first, then by rule id,
then by lower-left corner. The list comes after the findings and passes or fails nothing.

**In the deck.**

```text
report cluster <length>
```

```text
grid 5nm
layer met1 = gds(68, 20)
rule m1.1 width(met1) >= 140nm
ignore gds(255, 1)
report cluster 5um
```

The reach is zero or more, and the line appears at most once.

**Example output.** Four met1 wires 0.1 µm wide: three 3 µm apart, and one 40 µm further on:

```sh
gpurify drc cluster.gds --deck cluster.deck
```

```text
violations: 4
  m1.1 error layer met1 at (500 nm, 50 nm) measured 100 nm against limit 140 nm on shape 0
  m1.1 error layer met1 at (3500 nm, 50 nm) measured 100 nm against limit 140 nm on shape 1
  m1.1 error layer met1 at (6500 nm, 50 nm) measured 100 nm against limit 140 nm on shape 2
  m1.1 error layer met1 at (46500 nm, 50 nm) measured 100 nm against limit 140 nm on shape 3
...
cluster m1.1 3 violations within (0.5, 0.05)-(6.5, 0.05) um
cluster m1.1 1 violations within (46.5, 0.05)-(46.5, 0.05) um
```

The first three markers are 3 µm apart, within the 5 µm reach, so they form one cluster.

**Status and limits.** Partial. Clusters are by distance only. Clustering by shape, by context or
by root cause, as Calibre Vision AI offers, is not done, because those signatures are not public.

**Sources.** Sibson, "SLINK: an optimally efficient algorithm for the single-link cluster method",
The Computer Journal 16(1), 1973; Siemens Calibre Vision AI.

## Decks from other verifiers

### FLOW-011: Foreign rule-deck import

**What it catches.** Nothing on its own: it brings a foundry's rules into GPurify. Many process
design kits ship their rules only as a Calibre, Pegasus or IC Validator deck, a KLayout DRC or LVS
script or a Magic technology file. Translating such a deck, and naming every statement the
translation leaves out, lets GPurify check those rules without a hand port.

**How GPurify measures it.** `gpurify deck --from` reads an unencrypted SVRF, PVL or PXL deck, a
KLayout script (`klayout-drc`, `klayout-lvs`) or a Magic technology file (`magic`) and writes a
GPurify deck that GPurify's own deck parser has already read back. Each statement it does not
translate is a line on standard error with its file, line and code.
[Foreign decks](deck/svrf.md), [KLayout scripts](deck/klayout.md) and
[Magic technology files](deck/magic.md) list how each statement is read.

**In the deck.** Nothing to write in the deck.

```sh
gpurify deck calibre-drc-block.rule --from svrf --precision 2000 --partial > freepdk45.deck
```

**Example output.**

```text
calibre-drc-block.rule:4: N3853: LAYOUT USE DATABASE PRECISION
calibre-drc-block.rule:36: N3851: DRC INCREMENTAL CONNECT
calibre-drc-block.rule:1006: E3803: NET AREA RATIO (as a layer)
```

The layer on line 1006, `ac0 = NET AREA RATIO poly gate >=0 ACCUMULATE`, is not translated
(E3803): it names a ratio as a layer, which no GPurify row states; the deck's own antenna checks
around it are, each at its `DRC INCREMENTAL CONNECT YES` stage. The two `N` lines change no
translated check.

**Status and limits.** Partial. Density and angle checks, antenna ratios other than a sum of
areas over a gate area at one etch stage, devices other than MOS transistors, device property programs, the LVS
comparison statements GPurify has no control for and every option of a dimensional check are
refused by name. On the FreePDK45 Calibre deck, 151 translated rules agree
with OpenRAM's KLayout deck for the process and one differs, as
[Foreign decks](deck/svrf.md#what-it-was-checked-against) describes.

**Sources.** Siemens Calibre SVRF, Cadence Pegasus PVL and Synopsys IC Validator PXL, as the public
decks of [Foreign decks](deck/svrf.md#what-it-was-checked-against) write them; GPurify-specific
translation.

### FLOW-012: Tiled DRC with halos sized by rule reach

**What it catches.** Nothing new: the same violations as a flat run, found on a layout cut into
tiles, so that the memory a rule needs follows one tile and the shapes near it rather than the
whole layout, and a layout past the flat layout's 2^28-shape cap can still be checked.

**How GPurify measures it.** `--hierarchy tiled` cuts the plane into square tiles on a grid from
the origin. For each rule whose kind tiles ([which kinds tile](drc/tiling.md)), a tile reads from
the layout's hierarchy only the shapes that touch the tile grown by the rule's reach: its largest
distance, or 0 for a width, area or other figure rule. Cells placed elsewhere are not expanded.
The tile groups its shapes into clusters, shapes within the reach of each other, and checks the
clusters that lie wholly inside it. A cluster that crosses the tile's edge is passed on, once, to
a grid of tiles twice as wide, and so on up to one tile as large as the layout. Every cluster is
checked once, whole, so the report is byte for byte the flat run's, whatever the tile edge and
however many threads run the tiles. `--tile <um>` sets the edge; by default each rule gets an
edge that puts about 65,536 of its shapes in a tile. A grid never has more than 1024 tiles
along an axis: a `--tile` under the layout's longer side over 1024 is raised to that, and the run
says so on stderr (`note: tile: --tile 0.5 um raised to 1.954 um, ...`). A rule whose kind does not tile runs as
`--hierarchy hierarchical` runs it. When nothing else in the run reads the flat layout, it is not
built: before tiling, the flat layout was capped at 2^28 shapes (`ingest.layout.max_flat_polygons`,
checked when the layout is flattened); a tiled run reads the hierarchy, whose cap is 2^32 - 1
shapes (`geom.hier.max_ids`, shapes counted in 32 bits over all layers).

Measured: a synthetic layout of 3 x 10^8 shapes, past the old cap, checked tiled on 4 CPU threads
in ReleaseFast, took 15 minutes at a peak of 336 MB and reported its generator's violations
(`zig build test-gpurify -Doptimize=ReleaseFast -Dslow-tests=true -Dtest-filter="past the flat
cap"`, tests/gpurify/tile/slow.zig).

**In the deck.** Nothing to write in the deck. Run `gpurify drc layout.gds --deck d --hierarchy
tiled`, and add `--tile 50` for 50 um tiles.

**Status and limits.** Partial. A rule on a derived layer or a cell selection runs untiled (once
per cell, or flat), as does one on a layer with a slanted edge when its kind chooses how to measure
by the layer's angles. A cluster that crosses a tile edge is kept whole until a tile holds it: a
layer drawn as one connected group within a spacing rule's reach, such as a dense power grid, is
checked in one piece, so memory then follows that group, not the tile. Each tile scans a cell's
own shapes and placements in full when it reaches the cell. LVS, ERC and PEX are not tiled. The
tile edge has no deck control.

**Sources.** Siemens Calibre and KLayout tiled modes; GPurify-specific halo and cluster scheme.

## Early results

### FLOW-013: Early-stage rule subset

**What it catches.** The errors a dirty, early layout is full of (widths, spacings, enclosures),
sooner. Early in a design, most violations are local, and the rules that trace nets or read the
whole layout cost the most and say the least until those are fixed.

**How GPurify measures it.** `--early-rules` runs only the rules classed local: a rule whose
findings for a shape depend only on the shapes within its own reach. Each rule kind has one class
in a table the compiler holds complete (src/gpurify/early/classes.zig): local, connectivity (reads
nets) or global (reads the whole layout or a window of it), and each derived layer a rule reads
can widen it. A deck may restate a rule's class with the reserved recipes `class_local`,
`class_connectivity` and `class_global`. `--early-budget <work>` bounds the subset by work, 1 plus
the shapes on a rule's layers, cheapest rules first; it never reads a clock, so 1 job and N jobs
give the same bytes. See [The early subset](cli.md#the-early-subset).

**In the deck.** Nothing is needed. To restate a class:

```text
recipe class_global { m1.eol }
```

**Example output.** The six-rule deck of the [end-to-end benchmark](../explanation/scale.md#the-early-subset):

```sh
gpurify drc synth.gds --deck synth.deck --early-rules
```

```text
  m1.density.min: not selected (early), examined 0 shapes, found 0 violations
  m1.density.max: not selected (early), examined 0 shapes, found 0 violations
...
  2 rules not selected
```

Every rule the subset runs reports the record and the findings it reports in the full run, byte
for byte.

**Status and limits.** Partial. Only `gpurify drc` offers the subset; ERC rules are classed but
`erc` and `all` do not take the option. The class table is held by a locality relation (shapes far
beyond reach, and any net numbering, leave a local rule's findings unchanged) on seeded layouts
over every shipped deck; for 19 local kinds those layouts find nothing in either run, so the
relation holds for them vacuously, and they are listed by name in
tests/gpurify/early/classes.zig. The subset is chosen once before the run, not refined from its
results.

**Sources.** Siemens Calibre nmDRC-Recon fact sheet (an automatic early-stage rule subset);
GPurify-specific classes and budget.

## Long runs

### FLOW-014: Checkpoint and resume

**What it catches.** The hours a long signoff run loses when the machine, the job scheduler or
the user stops it part way. A run that keeps what it has finished can carry on from there instead
of starting again.

**How GPurify measures it.** `--checkpoint <dir>` writes each unit of the run to the directory the
moment it finishes: each DRC rule (a deck rule, a custom rule or a measure rule) and each of the
ERC, LVS and PEX stages. A unit is one file, written to a temporary name, synced, then renamed, so
a run stopped at any instant leaves only whole units. `--resume <dir>` reads the units there, runs
the ones that are missing, and writes them too; its report is the uninterrupted run's, byte for
byte, whatever the thread count of either run.

Both hold every derived layer at once, where a plain flat DRC of a layout of a million drawn
vertices or more holds [a group of rules' layers at a time](../explanation/scale.md#a-few-rules-at-a-time).
On a routed gf180mcu block with 68,000 transistor pairs that is a peak of 1,957 MB instead of
1,231 on one thread, and 2,152 instead of 1,758 on four.

Every unit file carries a checksum and the content hashes of the run's deck (every file it
includes), layout (and LEF files), other inputs (the reference, intent, currents, power, activity,
windows, labels and simulator models) and options, and the tool version. The hashes are the
128-bit BLAKE3 content keys `--incremental` uses for the same deck and layout
(src/gpurify/incremental/keys.zig), one scheme for both. A resume fails closed:

- a unit file whose checksum fails, that is cut short or that does not decode is run again, and a
  note on standard error names it;
- a unit written for another deck, layout, input set, option set or tool version refuses the run
  before any check, naming the file and the code: E4601 deck, E4602 layout, E4603 other inputs,
  E4604 options, E4605 tool version or file format;
- `--checkpoint` on a directory that already holds units refuses with E4606 (resume it, or name
  another); a directory that cannot be created or read, or an input that cannot be read again to
  hash it, refuses with E4607;
- `--incremental` with `--checkpoint` or `--resume` refuses with E4608 before either directory is
  written: a run keeps one of the two.

`--early-rules` and `--hierarchy tiled` (with a `--tile` raised to fit the layout, and its note)
resume to the uninterrupted run's standard output and standard error alike.

A unit whose own computation fails (memory runs out inside one worker) stops the run with that
error and a note naming the unit; the units the other workers finished are kept, and a resume
runs the failed one again. A unit the disk refuses to take is named in a note and the run goes on.

**In the deck.** Nothing is needed.

**Example output.** A run killed part way, then resumed with one unit file damaged:

```sh
gpurify all top.gds --deck asap7 --checkpoint run.ck
# killed
gpurify all top.gds --deck asap7 --resume run.ck
```

```text
note: checkpoint: unit stage.erc (`erc`) was damaged (checksum); it runs again
```

The report that follows is the uninterrupted run's.

**Status and limits.** Partial. A tiled rule (`--hierarchy tiled`) is one unit, not one unit per
tile, so a kill inside a long tiled rule loses that rule's tiles. ERC, LVS and PEX are each one
unit, so a kill inside one of them loses that stage.

**Sources.** GPurify-specific; no commercial verifier documents its checkpoint format.

## Debugging and what-if

### FLOW-016: Keyed and stale waivers

**What it catches.** A waiver that no longer covers anything, and the need to draw a shape for every
accepted exception. Exceptions are usually about a net, a device or a pair of points, not a place,
and a waiver left behind after the layout moved hides nothing but still reads as an exception.

**How GPurify measures it.** Beside the layer waivers of [Waivers](deck/waivers.md), a `waive` line
may name a net, a device or a path by key: a net or device name glob, or two points one on each of
the violation's shapes. Each waived violation stays listed under `waived`. After the waivers are
applied, every waiver of a rule that ran and covered nothing is named as stale, by its line, in the
text report and under `stale_waivers` in the JSON one. `--write-waivers <file>` (the library's
`gpurify.waiver_keys.writeLines`) writes a waiver file from a run's violations, one keyed line each,
which waives them when the deck includes it.

**In the deck.**

```text
waive P2P.vdd net "VDD*"
waive short device "R1"
waive P2P.vdd path (2um, 0.5um) (18um, 0.5um)
```

**Example output.**

```text
waived: 1
  short error at nowhere measured 0 against limit 1 on device R1
...
stale waiver: waive short device "R9"
```

**Status and limits.** Partial. On a layout a device is named by its extracted layout name (`M3`),
not by a reference instance path, even when LVS pairs it. A finding with no net, device or second
shape is covered by no key, and a deck may waive only a rule one of its `rule` lines states, so no
`lvs.` finding; `--write-waivers` leaves both out and says on stderr how many of each.

**Sources.** Siemens Calibre Auto-Waivers and Cadence PVS waivers (waivers by net, cell and
location, and reports of waivers that matched nothing).

### FLOW-017: What-if and floorplan-stage runs

**What it catches.** The effect of a fix before it is drawn: whether a wider strap, one more via or
a lower sheet resistance brings a resistance or current check under its limit. And, early in a
design, a supply grid or ESD network that is not drawn yet: a grid rule over layers that hold no
shapes finds nothing, which a plain run reports as clean.

**How GPurify measures it.** `--whatif <file>` (the library's `gpurify.whatif.editedRun`) re-runs
the checks with edits read from a side file, one per line, `#` a comment:

```text
# a met2 strap over the loads, one via at each end, and a thinner met1
add met2 (6um, 0um) (14um, 1um)
add via1 (6000nm, 400nm) (6200nm, 600nm)
add via1 (13800nm, 400nm) (14um, 0.6um)
remove met1 (8um, 500nm) (12um, 1um)
sheet met1 0.25ohm
```

A `remove` cuts the rectangle out of every boundary the top cell draws on the layer's stream: what
is left of each is written back as rectangles, other shapes as drawn. An `add` then writes the
rectangle into the same copy of the layout's GDSII bytes, in the top cell on the drawn layer's
stream, and the copy is loaded as the file would be, so the edited run is the run of a layout with
the edits drawn in, byte for byte. A `sheet` replaces the layer's `pex` sheet
resistance for that run. The layout file is not touched. The report is the edited run's, followed
by each rule's finding count and worst value beside the unedited run's, one `whatif` line per rule
that changed (in JSON, a `whatif` row per rule).

`--floorplan` (`RunOptions.floorplan`) makes an ERC run a floorplan-stage run: each grid or ESD rule that ran
(IR drop, electromigration, point-to-point resistance, every ESD kind) over a layer with no shape
is refused, its refusal naming those layers, and the run does not pass. A rule reads its own layer
arguments, or, without any, every conductor and via cut of the connectivity. Its findings stay
listed. The shipped decks name their grid and ESD rules as the `grid` and `esd`
[presets](deck/recipes.md#shipped-presets), so `--recipe grid` runs them alone.

**Example output.**

```text
whatif p2p: 1 -> 1 violations, worst 1.4999999999999998 ohm -> 3.0000000000000004 ohm
```

```text
rules:
  p2p: refused (floorplan: no shape on met2, via1 yet, so the rule is not clean), examined 1 shapes, found 1 violations
```

**Status and limits.** Partial. An edit adds or removes rectangles only, on drawn layers only. A
removal cuts the boundaries the top cell draws, rectilinear ones only, in a GDSII layout; a shape
left under it (a placed cell's, a path), a diagonal shape it overlaps and an OASIS layout are
refused. An addition edits a GDSII or OASIS layout, not DEF. Each of these is refused, naming what
is wrong. `--whatif` runs every selected rule on the whole layout, so it refuses `--rule`,
`--skip-rule`, `--area`, `--checkpoint`, `--resume` and `--incremental`. A sheet edit needs the deck's `pex` stack. The presets hold the
rules each kit publishes limits for: no deck states an ESD resistance or current limit, and
`asap7` states no current density.

**Sources.** Siemens Calibre PERC and Ansys RedHawk what-if analysis (resistance and current
re-runs with edits not drawn in the layout), Cadence Voltus early-stage grid analysis.
