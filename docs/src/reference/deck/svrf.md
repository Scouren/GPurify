# Foreign decks: SVRF, PVL and PXL

`gpurify deck --from` reads a rule deck written for another verifier and writes it as a GPurify
deck. It reads Siemens Calibre SVRF, Cadence Pegasus PVL and Synopsys IC Validator PXL, as long as
the deck is not encrypted. Each statement it does not carry over is named on standard error with
its file, its line and a code. No statement is dropped without a line saying so. KLayout DRC and LVS
scripts have [their own page](klayout.md), and so do [Magic technology files](magic.md).

```sh
gpurify deck <deck> --from <svrf|pvl|pxl> [--precision <units>] [--assume-unread-unrelated] [--partial]
```

```sh
gpurify deck calibre-drc-block.rule --from svrf --precision 2000 --partial > freepdk45.deck
gpurify drc layout.gds --deck freepdk45.deck
```

- **Standard output** is the GPurify deck. GPurify's own deck parser has read it before it is
  written, so it always loads.
- **Standard error** has one line per statement left out or noted:
  `<file>:<line>: <code>: <statement>`. Codes starting with `E` mark statements that are left out
  (the deck checks less than the source deck). Codes starting with `N` mark statements that change
  no check, such as a results path.
- **Exit status.** 0 when nothing was left out. When something was left out, the command writes no
  deck and exits 1, unless `--partial` is given, which writes the rest.
- **`--precision <units>`** gives the database units per micrometre for a deck that states none.
  SVRF states it with `PRECISION`, PVL with `input_scale`. PXL runsets usually state none.

The translation is a starting point, not a certified port. The tables below say how each statement
is read. Check the notes on standard error, and compare the two decks on your own layouts before
you rely on the result.

## The grid

The deck's grid is one database unit: `PRECISION 2000` gives `grid 0.0005um`. A precision must be
a power of 2 times a power of 5, so that the grid is an exact decimal; with any other value nothing
is written (E3806). Every length in the deck must be a whole number of grid steps. A length that is
not refuses its statement (E3806) and names the length. A deck with no precision, run without
`--precision`, writes nothing (E3806).

`LAYOUT USE DATABASE PRECISION` is noted (N3853): GPurify always reads a deck on the layout's own
grid, and refuses a deck length the layout's grid cannot hold.

## Preprocessor and includes

| Statement | Reading | Code when not read |
|---|---|---|
| `#DEFINE name`, `#UNDEFINE name` (any case; `#undef` too) | Defines the name for the conditions below it. `gpurify deck` defines nothing beforehand. | |
| `#IFDEF name`, `#IFNDEF name`, `#ELSE`, `#ENDIF` | The branch the name picks is read, the other is not. | E3802 for an `#ELSE` or `#ENDIF` with no open condition, or an `#IFDEF` with no `#ENDIF` |
| `#IF <expression>`, `#IFDEF name value`, `#ELIF`, and `#IFDEF name` of a name such a branch or a file not read may define | Neither branch is read. | E3809 |
| `#DECRYPT` or `#ENCRYPT` up to `#ENDCRYPT` | The block is refused on its first line and not read. | E3810 |
| `INCLUDE path` (SVRF, PVL), `#include "path"` (all three) | The file's lines stand where the include stands. The path is read relative to the directory the command runs in. | E3808 for a file that cannot be read, a path with `$VARIABLE` in it, a `<system>` include, an include of a file already being read, includes more than 16 deep, or more than 256 files |
| Any other `#` directive | | E3803 |

### Statements not read

A statement that is refused, or stands in a branch that is not read, may set something a later
statement reads. No rule takes such a value: the name is refused everywhere (E3807), before the
statement as after it.

| Not read | Refused with it |
|---|---|
| `VARIABLE w ...`, or two `VARIABLE w` | Every statement that reads `w`. |
| `x = ...`, `LAYER x ...`, `POLYGON ... x`, or two of them | Every use of the layer `x`; inside a rule check, that check's own `x`, never an `x` outside it. |
| `CMACRO m a b` | The arguments the macro's body assigns; all of them when the body is not in the deck. |
| `LAYER MAP ... n` | The layer number `n`; every number when `n` cannot be read. |
| `UNIT LENGTH` other than `U`, `LAYOUT MAGNIFY` | Every length and area. |
| `PRECISION` | The deck's grid: give `--precision`. |
| `CONNECT`, `SCONNECT`, `DISCONNECT`, `DRC INCREMENTAL CONNECT` | Every `NET AREA RATIO`. |
| A rule check or `GROUP`, or two of one name | The rule check or group. |
| PVL: any command that writes a layer | The last layer name on it, its output. |
| PXL: a name set twice, in an `if`, or in a function | The name; the arguments of a call of a function the deck defines; a word `#define` replaces. |

### Text not read

A file that cannot be read (E3808), an encrypted block (E3810), and the rest of a file whose
conditions nest too deep (E3812) may hold any statement: another `LAYER MAP`, a second `VARIABLE`,
a `CONNECT`, a word `#define` replaces. GPurify can know neither the text nor the names in it.

- **SVRF and PVL.** A deck's layers and settings apply wherever they stand, so every layer, rule
  check, connection, device and option of the deck is refused, before the line as after it (E3807).
- **PXL.** A runset runs in order, so every one of them after the line is refused, with a statement
  or rule block the line stands in.

Each refusal names the first such line. Give GPurify the file, or decrypt the block, and translate
again.

```text
top.svrf:5: E3807: rule check M1.W: `include sub.rul at top.svrf:3`, not read, may set what it reads
```

When you know that the text sets nothing the rest reads (a tool's own header, say), pass
`--assume-unread-unrelated`. The rest is then translated as it stands. The assumption is written
down twice: the deck's first lines name every line not read, and standard error has a note for
each (N3857). The line itself is still left out, so `--partial` is still needed. Conditions on
names the text may define are not evaluated either way (E3809).

Comments are removed first: `//` to the end of the line and `/* ... */`, in all three languages.

## SVRF statements

Keywords and layer names are read in any case, as in SVRF, and written in lower case.

| Statement | GPurify deck | Notes |
|---|---|---|
| `LAYER name n` | `layer name = gds(n, 0)` | A layer number with no `LAYER MAP` is read as GDS layer `n`, datatype 0. A layout that draws the same layer number on another datatype is refused when it is read, since the deck does not declare that pair. |
| `LAYER name n1 n2 ...` | `layer name = gds(...) or gds(...)` | One drawn layer per number, joined. |
| `LAYER MAP gds DATATYPE dt n` (or `TEXTTYPE`) | `gds(gds, dt)` for layer number `n` | A range (`>= 0`) or any other form: E3804. |
| `PRECISION n` | `grid` (above) | A second value: E3804. |
| `VARIABLE name value` | The name stands for the number from then on. | A value that is not one number: E3804. |
| `name = <layer expression>` | `layer name = ...` (Layer operations below) | An operation with no exact counterpart: E3804. A check written as a layer (`x = NET AREA RATIO ...`): E3803, named with `(as a layer)`. |
| `name { ... }` | One `rule` line per check or output in it, with the rule's first `@` comment as a `#` comment. | Rule checks below. |
| `GROUP name pattern ...` | `recipe name { ids }` | A pattern with `?` or `*`, or a member that was not translated: E3803. |
| `CONNECT a b ... BY via` | `connect conductors`, `connect via via [a, b]` | `MASK` or `DIRECT`: E3804. |
| `CONNECT a b` | `connect via a_b_overlap [a, b]`, with `layer a_b_overlap = a and b` | SVRF joins the two layers where they overlap. |
| `TEXT LAYER a ...` | `connect label a names a` | |
| `ATTACH text layer` | `connect label text names layer` | |
| Run control: `LAYOUT PATH`, `LAYOUT PRIMARY`, `LAYOUT SYSTEM`, `SOURCE PATH`, `SOURCE PRIMARY`, `SOURCE SYSTEM`, `DRC RESULTS DATABASE`, `DRC MAXIMUM RESULTS`, `DRC MAXIMUM VERTEX`, `DRC SUMMARY REPORT`, `DRC KEEP EMPTY`, `DRC CELL NAME`, `DRC ICSTATION`, the `ERC` report statements, `MASK RESULTS DATABASE`, `MASK SVDB DIRECTORY`, `LVS REPORT`, `LVS REPORT OPTION`, `LVS REPORT MAXIMUM`, `VIRTUAL CONNECT REPORT`, `LVS SHOW SEED PROMOTIONS`, `TITLE`, `DRC INCREMENTAL CONNECT` | Nothing | N3851. They set where results go, how much a report holds or how a run builds its nets. None changes what a check flags, but for `DRC INCREMENTAL CONNECT YES`, which sets the nets a later `NET AREA RATIO` reads (Antenna ratios below). |
| `DMACRO name ...` | Nothing | N3852. A macro checks nothing until a statement invokes it, and that statement is refused on its own line. |
| `DEVICE ...` | `device mos ...` | Devices below. |
| `LVS POWER NAME`, `LVS GROUND NAME`, `LVS REDUCE ... MOS`, `LVS RECOGNIZE GATES`, `LVS FILTER UNUSED MOS`, `LVS IGNORE PORTS`, `LVS ABORT ON SUPPLY ERROR`, `LVS COMPONENT TYPE PROPERTY`, `LVS COMPONENT SUBTYPE PROPERTY`, `PORT LAYER TEXT` | `lvs ...` | LVS options below. |
| Every other statement (`CMACRO`, `DENSITY`, `ANGLE`, `SCONNECT`, `EXTENT a` with a layer, `NET AREA RATIO` outside a rule check, the other `LVS` statements, ...) | Nothing | E3803, named by its keywords. |

A layer may be used before the statement that declares it, as SVRF allows. The deck writes every
layer before the statements that use it.

## Layer operations

| SVRF | GPurify |
|---|---|
| `a AND b`, `AND a b` | `a and b` |
| `a OR b`, `OR a b` | `a or b` |
| `a NOT b`, `NOT a b` | `a not b` |
| `a XOR b`, `XOR a b` | `(a not b) or (b not a)` |
| `SIZE a BY v` | `a.sized(v)` |
| `SIZE a BY v UNDEROVER` | `a.sized(-v).sized(v)` |
| `SIZE a BY v OVERUNDER` | `a.sized(v).sized(-v)` |
| `a INTERACT b`, `a NOT INTERACT b` | `a.interacting(b)`, `a.not_interacting(b)` |
| `a INSIDE b` | `a.inside(b)` |
| `a OUTSIDE b`, `a NOT OUTSIDE b` | `a.outside(b)`, `a.overlapping(b)` |
| `a ENCLOSE b`, `a NOT ENCLOSE b` | `a.covering(b)`, `a.not_covering(b)` |
| `HOLES a` | `a.holes()` |
| `EXTENTS a` | `a.extents()` |
| `EXTENT` (no layer) | `extent()`: one box around every drawn layer's shapes in the top cell |
| `RECTANGLE a` | `a.rectangles()` |
| `AREA a < v` (any one or two comparisons) | `a.with_area(< v)` |
| `LENGTH e >= v` | `e.with_length(>= v)` |
| `COINCIDENT EDGE a b` | `a.edges() and b.edges()` |
| `INSIDE EDGE a b`, `OUTSIDE EDGE a b` | `a.edges().inside_part(b)`, `a.edges().outside_part(b)` |
| `EXPAND EDGE e OUTSIDE BY v` | `e.extended(begin: 0um, end: 0um, out: v, in: 0um)` |
| `COPY a` | `a` |

`NOT INSIDE`, a `!=` comparison, and any operation option not shown are refused (E3804). A layer
named only inside a rule check is that check's own: it is written as `<check>_<name>`, with every
character a GPurify layer name cannot hold written as `_`.

## Rule checks

A rule check `name { ... }` becomes one `rule` line per check or output inside it. The first takes
the check's name as its id, the second `name.2`, and so on.

| SVRF | GPurify | Reading |
|---|---|---|
| `INTERNAL a < v` | `rule name width(a) >= v` | |
| `EXTERNAL a < v` | `rule name space(a) >= v` and `rule name.notch notch(a) >= v` | SVRF measures the gap inside one shape as well as between shapes; GPurify measures a notch apart. On an edge layer, `space(a)` alone. |
| `EXTERNAL a b < v` | `rule name space(a.edges().outside_part(b), b.edges().outside_part(a)) >= v` | Measured between the edges of each layer that lie outside the other. Where the two layers overlap, neither has an edge facing the other, so an overlap is not a violation, as in SVRF. On an edge layer, `space(a, b)`. |
| `ENCLOSURE a b < v` | `rule name enclosure(a.edges().inside_part(b), b) >= v` | Each edge of `a` inside `b` is measured straight out to the edge of `b`. |
| `RECTANGLE ENCLOSURE a b GOOD 0 v OPPOSITE 0 v OPPOSITE` | `rule name enclosure(a, b, opposite) >= v` | The two-opposite-sides form the FreePDK45 deck writes ("must extend past contact by 0.035 on two opposite sides"). Any other `GOOD` form: E3804. |
| `OFFGRID a x x` | `rule name off_grid(a; pitch: p)` | Every vertex of `a` on a grid of `x` database units, so `p` is `x` grid steps: at `PRECISION 2000`, `OFFGRID active 5 5` is `pitch: 0.0025um`, as the FreePDK45 deck's own comment reads it ("All shapes must be on a 2.5 nm grid"). A derived `a` is checked on its own vertices. Unequal x and y grids, one value, a fraction of a unit or an option: E3804. |
| A layer expression alone | `rule name forbidden(...)` | Every shape it gives is a violation. |
| `NET AREA RATIO a g [d] > r [AREA(a) / AREA(g)]`, or with `[(AREA(a) * !AREA(d)) / AREA(g)]` | `rule name antenna(g, a; max_ratio: r, sidewall: none, diode: d, diode_area: none, diode_min: none)` | Only when its nets are GPurify's etch stage of `a` (Antenna ratios below). |
| Any other check (`DENSITY`, `ANGLE`, ...) | Nothing | E3803. |

A dimensional check is lowered only with a single `<` constraint and no option. Any other
constraint (`<=`, a range) or any option (`ABUT`, `SINGULAR`, `REGION`, `OPPOSITE`, `PROJECTING`,
...) is refused (E3804) and named. A check is refused as a whole: a rule check keeps the checks it
lowered and names each one it did not.

### Antenna ratios

`NET AREA RATIO` divides, per net, the expression in its brackets; a net above the limit is a
violation. GPurify's `antenna` row ([ERC-A1](../erc/antenna.md#erc-a1-per-layer-area-ratio), with
`stage:` from [ERC-A3](../erc/antenna.md#erc-a3-cumulative-ratio)) divides, per gate net, the
collectors' summed area by the gate area on the nets as they stand at one etch stage: a conductor
and every conductor below it in `connect conductors` order, with the vias between them. The two
are one ratio only when the nets are the same, so the statement is translated when all of these
hold, and refused (E3804) with the difference named otherwise:

- It writes `> r` and a bracket that divides a sum of `AREA(c)` terms, at most once multiplied by
  `!AREA(d)`, by one `AREA(g)`: `[AREA(a) / AREA(g)]`, `[(AREA(a) * !AREA(d)) / AREA(g)]`,
  `[((AREA(a) + AREA(b)) * !AREA(d)) / AREA(g)]` and so on. Every layer it names is in the
  statement's list (else E3802), and none is summed twice: GPurify's row collects a layer once.
  `!AREA(d)` is 0 on a net that has diode area, so such a net never fails, as the row's `diode`
  leaves a gate whose net reaches `d` to another row.
- The conductors of the `CONNECT`s it reads are exactly the translated stack up to the highest of
  them, its stage `s`. Under `DRC INCREMENTAL CONNECT YES` it reads the `CONNECT`s above it;
  without it, every `CONNECT`, so its stage is the top conductor.
- No `CONNECT` it does not read joins two of those conductors, and its collectors, `g` and `d`
  are among them.

The row lists the summed layers as its collectors, in the bracket's order, and names `stage: s`
unless its one collector is `s`, where GPurify measures it anyway.

A worked case. The deck says `DRC INCREMENTAL CONNECT YES`, `CONNECT gate poly`, then a rule
check with `NET AREA RATIO poly gate > 100 [AREA(poly) / AREA(gate)]`, then `CONNECT metal1 poly
BY contact`. The stack is `[gate, poly, metal1]`, and the ratio reads the nets of `gate` and
`poly` alone: GPurify's `poly` stage. A 1 µm² gate under a 101 µm² poly plate gives 101 and
fails in both. A second gate of 1 µm² under a 100 µm² plate gives 100 and passes in both, a ratio
at the limit passing. A metal1 strip joining the two plates through contacts changes neither, as
neither reads metal1; over every `CONNECT` the one net would give 201 / 2 = 100.5.

A summed case, the FreePDK45 metal form. After `CONNECT gate poly`, `CONNECT metal1 poly BY
contact` and `CONNECT metal2 metal1 BY via1`, `NET AREA RATIO metal2 metal1 poly gate > 300
[(AREA(metal1) + AREA(poly)) / AREA(gate)]` becomes `antenna(gate, metal1, poly; max_ratio: 300,
..., stage: metal2)`. Two 1 µm² gates, each under 50 µm² of poly and a metal1 plate of 260 and
290 µm², joined by a metal2 strip, are one net at that stage: (50 + 260 + 50 + 290) / 2 = 325,
one violation. Each collector at its own stage, GPurify's default, would read 310 and 340 instead.
The FreePDK45 `Antenna.poly` and `Antenna.metal1` read the `CONNECT`s through `CONNECT metal1
diode`, so their stage is `diode`.

Refused by name: a constraint other than `> r`, no bracket or another one (a product, a quotient
of sums, a diode factor inside a sum), a layer summed twice, an option, and a ratio written as a
layer (`ac0 = NET AREA RATIO ... ACCUMULATE`, E3803). Calibre's output for a net with no gate area
is not public; GPurify's row reads gate nets only, so such a net is never a violation.

## Devices

`DEVICE` (PVL `device`) is lowered for a transistor, in the form the public decks write:

```text
DEVICE mn (NMOS_VTL) ngate poly (G) nsrcdrn (S) nsrcdrn (D) pwell CMACRO FET_PROPERTIES ngate pwell
```

```text
device mos ngate model "NMOS_VTL" terminals [poly, nsrcdrn, nsrcdrn, pwell]
```

- **The element** must be `M`, `MN` or `MP`, in any case. Any other (`R`, `C`, `D`, `Q`, a
  user-defined element) is refused (E3804): no public deck in the sources below writes one, so the
  front end does not guess its pins.
- **The model** is the name in brackets after the element, or PVL's `-model "name"`, which wins.
  A device with neither is refused (E3804), as GPurify's `device` row needs one.
- **The pins** are read as named: `(G)`, `(S)`, `(D)`, `(B)`. A pin with no name takes the first of
  gate, source, drain and bulk that no other pin names, so the FreePDK45 deck's unnamed fourth pin
  is the bulk, as its own `CMACRO FET_PROPERTIES ngate pwell` reads it. A transistor with no gate,
  source or drain is refused (E3802), one with more than four pins E3804.
- **PVL's `(S D)`** lets source and drain trade places, which GPurify's transistors do anyway. Any
  other swap group is refused (E3804).
- **A property clause** after the pins, SVRF `CMACRO name ...` or a `[ property ... ]` program, is
  refused on a line of its own (E3804, `DEVICE ... CMACRO FET_PROPERTIES`). The device is still
  written: GPurify measures w and l itself ([Devices](devices.md#what-lvs-measures)), which need not
  be what the property program computes.
- A pin layer the deck cannot declare refuses the device (E3807). The FreePDK45 deck's `nsub`,
  `(bulk not pwell) and nwell` with `bulk = extent`, is declared: `EXTENT` is `extent()`.

## LVS options

Each option is lowered to the [LVS control](lvs-controls.md) that names the Calibre statement it
follows. An option set to what GPurify does without it is noted (N3855) and writes nothing; a
reduction law is written whether it is on or off.

| SVRF | PVL | GPurify | Reading |
|---|---|---|---|
| `LVS POWER NAME a b ...` | `lvs_power_name a b ...` | `lvs power "a" "b"` | A name with `?` or `*` is a pattern: E3804. |
| `LVS GROUND NAME a b ...` | `lvs_ground_name a b ...` | `lvs ground "a" "b"` | As the power names. |
| `LVS REDUCE PARALLEL MOS YES` or `NO` | | `lvs reduce mos parallel`, `... off` | |
| `LVS REDUCE SERIES MOS YES` or `NO` | | `lvs reduce mos series`, `... off` | |
| `LVS REDUCE SEMI SERIES MOS YES` | | `lvs reduce mos semi_series` | Calibre publishes nothing of this law beyond its name; GPurify's is its own definition (equal area and squares). `NO`: N3855. |
| `LVS RECOGNIZE GATES ALL` | `lvs_recognize_gates -all` | `lvs recognize_gates` | GPurify's recognition is its own: a logic gate's inputs compare in any order. `NONE` (`-none`): N3855. Any other value: E3804. |
| `LVS FILTER UNUSED MOS NO` | | Nothing | N3855. `YES`: E3804, as the filters it applies are not public; write `lvs filter_unused` with the options you mean. |
| `LVS IGNORE PORTS YES` | `lvs_ignore_ports yes` | `lvs ignore_ports` | `NO` (`no`): N3855. |
| `LVS ABORT ON SUPPLY ERROR YES` | | `lvs abort_on_supply_error` | `NO`: N3855. |
| `PORT LAYER TEXT a ...` | `port -text_layer a ...` | `lvs port_text a ...` | Each layer must be a text layer (`TEXT LAYER` or `ATTACH`). Another `port` form: E3804. |
| `LAYOUT CASE YES`, `SOURCE CASE YES` | | Nothing | N3855: GPurify compares names with their case. `NO` is the run's `--case insensitive`, which a deck line does not set: E3804. |
| | `text_depth -primary` | Nothing | N3855: the top cell's texts alone, GPurify's default ([`layout text_depth top`](layout.md#text-depth)). It speaks of labels; selections by text (`with_text`, which no translated statement makes yet) read every cell unless a deck states [`layout select_text_depth top`](layout.md#selection-text-depth), the counterpart of `PRIMARY ONLY`. Another depth: E3804. |
| | `lvs_device_type NMOS MN` (`PMOS MP`, element `M`) | Nothing | N3854: the element is a transistor, as `device` reads it. Another type or element: E3804. |
| `LVS COMPONENT TYPE PROPERTY element` | | Nothing | N3855: a device's kind is its netlist element, as GPurify reads it. Any other property: E3804. |
| `LVS COMPONENT SUBTYPE PROPERTY model` | | Nothing | N3855: a device's model is its netlist model name, as GPurify reads it. Any other property: E3804. |
| | `lvs_check_property E(m) p q -tolerance 0` | `lvs trace "m" p q relative 0` | The layout's `q` against the reference's `p`, equal. A tolerance other than 0, or none: E3804, as Pegasus publishes no unit for it, and 0 is equality in any unit. |
| | `lvs_reduce_device E (m) -parallel yes` (`-series`, `no`) | `lvs reduce "m" parallel` (`series`, `off`) | |
| | `lvs_reduce_device ... [tolerance p 0 ...]` | `lvs reduce "m" parallel tolerance p 0 ...` | Devices merge only when each named parameter is equal. A tolerance other than 0 refuses the statement (E3804). |
| | `... [effective p, ... p = <expression>]` | `lvs merge "m" parallel p = <expression>` | One merge per `effective` parameter assigned, with `sum`, `min`, `max`, `sqrt`, `count()`, numbers and `+ - * /`. The first other step (a temporary such as PROBE3.0's `checkForZero = sum(nfin)`, an `if`) is refused with the rest of the program (E3804, `lvs_reduce_device ... [checkForZero]`); the reduction and the merges before it are kept. |

Parameter names are written in lower case, as GPurify's deck reads them. The model must be one a
`device` row declares, or the line is refused (E3813).

The other LVS statements (`RESOLUTION`, `LVS REDUCE SPLIT GATES`, SVRF `TRACE PROPERTY`, PVL
`virtual_connect -name`, `lvs_cname`, `lvs_compare_port_names`, `layout_preserve_case`, `grid`,
...) are refused by name (E3803 or E3804): no public description states what they do.

## PVL

PVL statements end at `;`, or at the end of the line outside brackets. Commands and layer names are
read in any case. The PROBE3.0 deck declares `Gcut` and uses `GCut`.

| PVL | GPurify |
|---|---|
| `layer_def name n` | `layer name = gds(n, 0)`, as SVRF `LAYER` |
| `layer_map gds -datatype dt n` (or `-texttype`) | as SVRF `LAYER MAP` |
| `input_scale n` | as SVRF `PRECISION` |
| `unit -length u` | Nothing (N3854): lengths are read in micrometres in any case. |
| `and a b x`, `or a b x`, `not a b x` | `layer x = a and b`, ... |
| `extent x` | `layer x = extent()`, as SVRF `EXTENT` |
| `select a b x -interact` (`-inside`, `-outside`, `-enclose`, with or without `-not`) | `layer x = a.interacting(b)`, as the SVRF selections |
| `connect a b`, `connect a b -by via` | as SVRF `CONNECT` |
| `text_layer a ...`, `attach text layer` | as SVRF `TEXT LAYER`, `ATTACH` |
| `device ...` | as SVRF `DEVICE` (Devices above) |
| `lvs_power_name`, `lvs_ground_name`, `lvs_ignore_ports`, `lvs_recognize_gates`, `port -text_layer` | as their SVRF statements (LVS options above) |
| `text_depth -primary`, `lvs_device_type` | Nothing (N3855, N3854; LVS options above) |
| `lvs_check_property`, `lvs_reduce_device` | `lvs trace`, `lvs reduce`, `lvs merge` (LVS options above) |
| `mask_svdb_dir`, `lvs_report_file`, `lvs_report_max`, `lvs_report_option` | Nothing (N3851) |
| Every other command | Nothing (E3803), named by the command |

## PXL

PXL statements end at `;`. A rule block `name @= { @ "comment"; ... }` becomes one rule check, as
an SVRF rule check does. A function definition is refused as a whole. Names keep their case.

| PXL | GPurify |
|---|---|
| `x = assign({{L, D}, ...})` | `layer x = gds(L, D)`, joined for several pairs; `{L}` is datatype 0 |
| `name = value;` with a number | The name stands for the number. |
| `a and b`, `and(a, b)`; `or`, `not`, `xor` alike | as the SVRF operators; a chain of two infix operators without brackets is refused (E3802) |
| `interacting(a, b)`, `not_interacting(a, b)` | `a.interacting(b)`, `a.not_interacting(b)` |
| `area(a, < v)` | `a.with_area(< v)` |
| `copy(a)` | `a` |
| `internal1(a, < v)` | `width(a) >= v` |
| `external1(a, < v)` | `space(a) >= v` and `notch(a) >= v` |
| `external2(a, b, < v)` | as SVRF `EXTERNAL a b` |
| `incremental_connect(...)` with layers only | as SVRF `CONNECT` |
| `error_options(...)` | Nothing (N3851) |
| A function with an option (`extension = RADIAL`, ...) | Nothing (E3804) |
| Every other function or statement | Nothing (E3803), named by the function |

## Codes

| Code | Meaning |
|---|---|
| E3801 | A character, string or number the language does not have. |
| E3802 | A statement whose words do not make the form its keyword takes. |
| E3803 | A statement the front end reads and does not lower. |
| E3804 | An option or form the lowering cannot state exactly. |
| E3805 | A layer or rule name GPurify's deck language cannot spell. |
| E3806 | A length off the database grid, or no precision. |
| E3807 | A layer no statement declares, or a name a statement not read may set (above). |
| E3808 | An include that cannot be read, a cycle, or includes too deep. |
| E3809 | A preprocessor condition that cannot be evaluated; neither branch is read. |
| E3810 | An encrypted block: refused by name, never read. |
| E3811 | A name declared twice. |
| E3812 | An expression or condition nested past its bound. |
| E3813 | A translation GPurify's own deck parser rejects. The statement is left out and the rest translated again. |
| N3851 | Run control: changes no check. |
| N3852 | A macro definition: checks nothing until invoked. |
| N3853 | `LAYOUT USE DATABASE PRECISION`: GPurify always reads on the layout's grid. |
| N3854 | A statement that states the reading the translation already makes. |
| N3855 | An option set to what GPurify does without it. |
| N3857 | Text not read, taken to set nothing the rest of the deck reads (`--assume-unread-unrelated`). |

## What it was checked against

Every statement form in the tables above is written by one of these public decks. Each is pinned
to a commit in `tests/xcheck/svrf_sources.tsv`, with its licence. None of them is copied into
GPurify.

| Deck | Language | Licence |
|---|---|---|
| FreePDK45 Calibre DRC and LVS decks (mflowgen freepdk-45nm) | SVRF | No licence file; the README credits NCSU's FreePDK45, published under Apache-2.0 |
| OpenRAM SCN3ME_SUBM Calibre DRC and LVS decks | SVRF | BSD-3-Clause |
| PROBE3.0 Pegasus LVS deck | PVL | BSD-3-Clause; the deck states Cadence's permission to share it |
| SMTCellUCSD 2.0 Pegasus LVS decks | PVL | BSD-3-Clause; the decks state Cadence's permission to share them |
| FreePDK3 IC Validator DRC and LVS runsets | PXL | BSD-3-Clause with an NCSU clause |

For each of the nine decks, the list of statements left out or noted is held line by line to a
recorded list (`tests/xcheck/svrf_<deck>.notes.tsv`). The FreePDK45 DRC deck, translated at
precision 2000, is compared rule by rule with OpenRAM's KLayout deck for the same process on
OpenRAM's ten FreePDK45 library cells and on a width and a spacing structure per drawn layer, each
at its limit and 5 nm under it (`tests/xcheck/svrf_freepdk45.tsv`). GPurify runs the translation's
DRC and ERC rows. 151 rule pairs agree on every layout compared. One differs: `Metal1.5`, the
wide-metal spacing, flags where a narrow finger leaves a wide rail. The Calibre deck splits the
rail's edge at the finger, and GPurify measures the two pieces of the split edge end to end across
the finger. The KLayout deck keeps one unsplit edge and does not flag it. The 26 `OFFGRID` rules
agree with KLayout's grid checks, one layer each. The ten metal antenna ratios (`Antenna.metal1`
to `Antenna.metal10`, Antenna ratios above) agree with KLayout's `METAL1_ANTENNA` to
`METAL10_ANTENNA` in verdict, though the two decks state different ratios: the Calibre deck sums
poly and the metals below on a net at the incremental stage, KLayout reads the one metal. On
`sense_amp` they are not compared, as GPurify refuses them there (a metal1 box of no area).
15 rules have no KLayout counterpart, the poly antenna ratio among them, and 5 KLayout checks have
no translated rule. All five are rules the Calibre deck lacks: `POLY.2`, `VT.1`, the wide spacing
of metal9 and metal10 above 500 nm, and the grid of `thkox`.

## Limits

- Only the statements in the tables are translated. Everything else is refused by name with its
  line, among them:
  - `DENSITY`. No public deck in the sources writes it, and no public description states how
    its window and step treat the layout's edge, so there is nothing to hold a translation onto
    `density_cmp` to. PXL `density` with a `window_function` (FreePDK3's colour balance, a
    program over each window's areas) is refused as that form, E3804: what it flags is the
    program's.
  - `NET AREA RATIO` in every form but a sum of areas over a gate area at one etch stage
    (Antenna ratios above), and its accumulating form (`ACCUMULATE`).
  - `EXTENT a` with a layer. `EXTENT` alone is `extent()`.
  - `DEVICE` elements other than MOS transistors, a device's property program (`CMACRO`, or
    PVL's bracketed program), and the comparison statements `LVS` options do not list above
    (`CASE NO`, SVRF `TRACE PROPERTY`, a Pegasus tolerance other than 0, a reduction
    program's temporaries and conditions, `virtual_connect`, `lvs_cname` and others).
  - Angle checks and every dimensional check option.
- An SVRF `LAYER` number with no `LAYER MAP` is read as datatype 0. A deck that relies on
  Calibre matching every datatype of the number must add `LAYER MAP` lines first.
- PVL and PXL coverage comes from the public decks above. Commands they do not write are refused
  by name.
- Encrypted decks are refused. Their content is never read.
