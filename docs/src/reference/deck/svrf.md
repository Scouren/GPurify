# Foreign decks: SVRF, PVL and PXL

`gpurify deck --from` reads a rule deck written for another verifier and writes it as a GPurify
deck. It reads Siemens Calibre SVRF, Cadence Pegasus PVL and Synopsys IC Validator PXL, as long as
the deck is not encrypted. Each statement it does not carry over is named on standard error with
its file, its line and a code. No statement is dropped without a line saying so.

```sh
gpurify deck <deck> --from <svrf|pvl|pxl> [--precision <units>] [--partial]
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
| `#IF <expression>` | Neither branch is read. | E3809 |
| `#DECRYPT` or `#ENCRYPT` up to `#ENDCRYPT` | The block is refused on its first line and not read. | E3810 |
| `INCLUDE path` (SVRF, PVL), `#include "path"` (all three) | The file's lines stand where the include stands. The path is read relative to the directory the command runs in. | E3808 for a file that cannot be read, a path with `$VARIABLE` in it, a `<system>` include, an include of a file already being read, includes more than 16 deep, or more than 256 files |
| Any other `#` directive | | E3803 |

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
| Run control: `LAYOUT PATH`, `LAYOUT PRIMARY`, `LAYOUT SYSTEM`, `SOURCE PATH`, `SOURCE PRIMARY`, `SOURCE SYSTEM`, `DRC RESULTS DATABASE`, `DRC MAXIMUM RESULTS`, `DRC MAXIMUM VERTEX`, `DRC SUMMARY REPORT`, `DRC KEEP EMPTY`, `DRC CELL NAME`, `DRC ICSTATION`, the `ERC` report statements, `MASK RESULTS DATABASE`, `MASK SVDB DIRECTORY`, `LVS REPORT`, `LVS REPORT OPTION`, `LVS REPORT MAXIMUM`, `VIRTUAL CONNECT REPORT`, `LVS SHOW SEED PROMOTIONS`, `TITLE`, `DRC INCREMENTAL CONNECT` | Nothing | N3851. They set where results go, how much a report holds or how fast a run builds its nets. None changes what a check flags. |
| `DMACRO name ...` | Nothing | N3852. A macro checks nothing until a statement invokes it, and that statement is refused on its own line. |
| `DEVICE ...` | `device mos ...` | Devices below. |
| `LVS POWER NAME`, `LVS GROUND NAME`, `LVS REDUCE ... MOS`, `LVS RECOGNIZE GATES`, `LVS FILTER UNUSED MOS`, `LVS IGNORE PORTS`, `LVS ABORT ON SUPPLY ERROR`, `PORT LAYER TEXT` | `lvs ...` | LVS options below. |
| Every other statement (`CMACRO`, `DENSITY`, `NET AREA RATIO`, `ANGLE`, `SCONNECT`, `EXTENT` as a layer, the other `LVS` statements, ...) | Nothing | E3803, named by its keywords. |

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
| Any other check (`DENSITY`, `ANGLE`, `NET AREA RATIO`, ...) | Nothing | E3803. |

A dimensional check is lowered only with a single `<` constraint and no option. Any other
constraint (`<=`, a range) or any option (`ABUT`, `SINGULAR`, `REGION`, `OPPOSITE`, `PROJECTING`,
...) is refused (E3804) and named. A check is refused as a whole: a rule check keeps the checks it
lowered and names each one it did not.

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
- A pin layer the deck cannot declare refuses the device (E3807), as the FreePDK45 deck's `nsub`
  does: it is derived from `EXTENT`, which GPurify has no layer for.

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
| `PORT LAYER TEXT a ...` | | `lvs port_text a ...` | Each layer must be a text layer (`TEXT LAYER` or `ATTACH`). |

The other LVS statements (`LVS COMPONENT TYPE PROPERTY`, `SOURCE CASE`, `LAYOUT CASE`, `RESOLUTION`,
`LVS REDUCE SPLIT GATES`, PVL `lvs_check_property`, `lvs_reduce_device`, ...) are refused by name
(E3803 or E3804).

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
| `select a b x -interact` (`-inside`, `-outside`, `-enclose`, with or without `-not`) | `layer x = a.interacting(b)`, as the SVRF selections |
| `connect a b`, `connect a b -by via` | as SVRF `CONNECT` |
| `text_layer a ...`, `attach text layer` | as SVRF `TEXT LAYER`, `ATTACH` |
| `device ...` | as SVRF `DEVICE` (Devices above) |
| `lvs_power_name`, `lvs_ground_name`, `lvs_ignore_ports`, `lvs_recognize_gates` | as their SVRF statements (LVS options above) |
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
| E3807 | A layer no statement declares (or one whose own statement was refused). |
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
at its limit and 5 nm under it (`tests/xcheck/svrf_freepdk45.tsv`). 141 rule pairs agree on every
layout. One differs: `Metal1.5`, the wide-metal spacing, flags where a narrow finger leaves a wide
rail. The Calibre deck splits the rail's edge at the finger, and GPurify measures the two pieces of
the split edge end to end across the finger. The KLayout deck keeps one unsplit edge and does not
flag it. The 26 `OFFGRID` rules agree with KLayout's grid checks, one layer each. 14 rules have no
KLayout counterpart and 15 KLayout checks have no translated rule. Five of those are rules the
Calibre deck lacks: `POLY.2`, `VT.1`, the wide spacing of metal9 and metal10 above 500 nm, and
the grid of `thkox`. The other ten are the antenna ratios, which stay refused: the deck's
`NET AREA RATIO` sums the areas of several layers on a net at one connectivity stage, and no
GPurify antenna check states that sum.

## Limits

- Only the statements in the tables are translated. Everything else is refused by name with its
  line, among them:
  - `DENSITY` and PXL `density`. No public deck in the sources writes SVRF `DENSITY`, and no
    public description states how its window treats the layout's edge, so there is nothing to
    hold a translation to.
  - `NET AREA RATIO`, whose ratio sums several layers' areas per connectivity stage.
  - `EXTENT`: GPurify has no layer for the whole layout, so a device seed or pin that reads it
    (the pmos well of the FreePDK45 LVS deck) is refused (E3807) and the device left out.
  - `DEVICE` elements other than MOS transistors, a device's property program (`CMACRO`, or
    PVL's bracketed program), and the comparison statements `LVS` options do not list above
    (`SOURCE CASE`, `LAYOUT CASE`, `COMPONENT TYPE PROPERTY`, PVL `lvs_check_property`,
    `lvs_reduce_device`, `virtual_connect` and others).
  - Angle checks and every dimensional check option.
- An SVRF `LAYER` number with no `LAYER MAP` is read as datatype 0. A deck that relies on
  Calibre matching every datatype of the number must add `LAYER MAP` lines first.
- PVL and PXL coverage comes from the public decks above. Commands they do not write are refused
  by name.
- Encrypted decks are refused. Their content is never read.
