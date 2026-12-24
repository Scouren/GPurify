# Layout extraction checks

These checks read the layout alone: its labels, its nets and its device markers. Every LVS run reports them before the comparison, and the short check also runs with DRC, with or without a reference netlist.

## Labels and ports

### LVS-001: Port and label consistency

**What it catches.** A label that names two nets the layout does not join, which is an open, and two labels on one net, which is a short. Labels are how a layout says which net is which, so a disagreement between labels and wiring is a wiring error. Under `lvs ports_by_name`, it also catches a reference port whose label is missing or sits on a net wired otherwise.

**How GPurify measures it.** GPurify binds each text label to the net of the shape it sits on. One label text on two or more nets is `lvs.label_conflict`, one row for each pair of nets, placed on the lowest shape carrying the label. Two or more label texts on one net is `lvs.net_seed_conflict`, described under [LVS-005](#lvs-005-short-isolation-and-localisation). With `lvs ports_by_name`, each port of the reference's top subcircuit pairs only with the layout net its label names; a port with no such net, or whose net is wired otherwise, is reported as `lvs.unpaired_net`.

A label that lies on no shape of the layer it names binds to nothing. Every run, whatever it checks, reports each one as `lvs.unplaced_label`: a warning, which changes no exit code, at the label's place, with its text, its layer and the cell that draws it, measured as the nets that carry the same name through other labels, 0 when the layout has lost the name. LVS lists the lost names under its verdict with what the reference calls them, the `--lvs-report` file too, so that an unpaired port or net is read beside the label that should have named it. Without `lvs ports_by_name` a port may still pair by its wiring, and the list is then the only sign. A check that needs a lost name refuses and says where its label lies: ERC rules that read the design intent when the intent names it, a `--quasistatic` or `--loop` net, a `--currents` pin, a rule on a layer picked by net name, `gpurify fill`'s ground and critical nets, a system's ESD rows.

A label's text is read as written unless the deck states a text policy ([Layout reading](../deck/layout.md#text-policy)): `layout text_cut` ends it before the first of some characters, `layout text_replace` swaps characters, and `layout text_numeric ignore` drops an all-digit text, so a pin text `n1;pin` names `n1` and a bus bit `d<2>` names `d_2_`, and a stray `42` on a net is no second name.

`lvs open_names keep_one` leaves a label that two or more pieces of an open share on the piece holding the lowest-numbered shape alone; the other pieces compare unnamed, so under `ports_by_name` the reference port pairs with that piece. The open is still reported. To compare the pieces as one net instead, use `lvs connect_implicit` ([LVS-002](#lvs-002-implicit-joins)).

![Layout: the inverter's output drawn as two met1 straps, both labelled Y and not joined; extracted: two nets named Y, flagged as a label conflict](../../diagrams/lvs-001.svg)

**In the deck.** Nothing to write in the deck beyond its `connect label` lines; the label check runs on every LVS run. To hold reference ports to their labels, and to rewrite label texts:

```text
lvs ports_by_name
layout text_cut ";"
layout text_replace "<>" "_"
layout text_numeric ignore
lvs open_names keep_one
```

See [LVS controls](../deck/lvs-controls.md).

**Example violation.** The example inverter with its output strap drawn in two pieces, one over the nfet's drain and one over the pfet's, each labelled `Y`:

```text
.subckt inv A Y VDD VSS
M1 Y A VSS VSS nfet W=1u L=0.15u
M2 Y A VDD VDD pfet W=2u L=0.15u
.ends
```

```sh
gpurify lvs open_y.gds --deck example.deck --reference inv.spice
```

```text
rules:
  lvs.floating_net: ran, examined 6 shapes, found 0 violations
  lvs.label_conflict: ran, examined 6 shapes, found 1 violations
...
violations: 6
  lvs.unpaired_net error layer li at (3850 nm, 400 nm) on shape 5: layout net Y has no partner
  lvs.terminal_mismatch error layer pgate at (3450 nm, 0 nm) on shape 0: the drain of layout pfet is on net Y, of reference M2 (pfet) on net Y
  lvs.label_conflict error layer met1 at (1000 nm, 4650 nm) measured 2 against limit 1 on shape 2 and shape 3
  lvs.open_piece error layer met1 at (1000 nm, 4650 nm) measured 1 against limit 2 on shape 2
  lvs.open_piece error layer met1 at (3700 nm, 4650 nm) measured 2 against limit 2 on shape 3
  lvs.open_gap error layer met1 at (1000 nm, 4650 nm) measured 2200 nm against limit 10000 nm on shape 2 and shape 3
```

The label `Y` sits on two met1 nets, shapes 2 and 3; the row is placed on the corner of the first. The comparison then reports the pfet's drain, which is on the second piece, and that piece as a net without a partner.

**Status and limits.** Implemented. KLayout's explicit `same_nets!` pairs have their counterpart in `lvs same_nets`, described under [LVS-032](equivalence.md#lvs-032-net-name-seeding). The text policy cuts and replaces characters; IC Validator's regular-expression replacement is not offered, and a reference netlist's names are read as written.

**Sources.** KLayout LVS `flag_missing_ports` and `same_nets!` ([KLayout LVS reference](https://www.klayout.de/doc/about/lvs_ref_netter.html)); Netgen pin matching ([Netgen reference](http://opencircuitdesign.com/netgen/reference.html)).

### LVS-002: Implicit joins

**What it catches.** A net drawn in pieces that the layout joins only at a higher level, such as two VSS rails of a standard cell that the chip's power grid connects. Without a rule for them, the pieces carry one label on two nets: an open. Declaring them must-connect lets LVS compare them as one net while still warning that this layout leaves them apart.

**How GPurify measures it.** By default, disjoint shapes with one label are not joined: the open is reported as `lvs.label_conflict`, an error. `lvs connect_implicit "<pattern>"` makes every layout net whose label matches the pattern one net for the comparison, with the other nets of the same label. `lvs connect_explicit "<a>" "<b>" ...` joins the nets labelled with any of the names. The layout keeps its open, and `lvs.label_conflict` reports it as a warning.

`lvs virtual_connect colon` reads a label ending in a colon, such as `VDD:`, as the name without it (`VDD`), and makes that name must-connect: every net labelled `VDD:` or `VDD` is one net for the comparison. The open such a join covers is not reported, unless `lvs virtual_connect report` is stated too: then it is an `lvs.label_conflict` warning, as for `connect_implicit`. A plain `VDD` on two nets with no `VDD:` anywhere is no colon join, and stays an open. The colon is dropped when the label is read, so every row names the net without it.

`lvs must_join_all_ports` reads the LEF 5.8 `LEF58_MUSTJOINALLPORTS` macro property on a DEF layout. Each `PORT` of a LEF pin is a port of its own; with the statement, every port of a pin of a macro stating the property must lie on one net once the DEF routing is drawn. A pin whose ports lie on two nets or more is one `lvs.must_join` row on its first port and the first port off that port's net, measured the net count against 1. A macro without the property is not checked: its ports stay separate shapes, as without the statement. A GDSII or OASIS layout carries no LEF property, so there the row is refused, never clean.

![Two inverters whose VSS rails are separate met1 pieces, each labelled VSS; a dashed link marks connect_implicit joining them for the comparison](../../diagrams/lvs-002.svg)

**In the deck.**

```text
lvs connect_implicit "<pattern>"
lvs connect_explicit "<name>" "<name>" ...
lvs virtual_connect colon
lvs virtual_connect report
lvs must_join_all_ports
```

The pattern is a glob over the whole label: `*` matches any run of characters and `?` one. The example adds:

```text
lvs connect_implicit "VSS"
```

Added to [the example deck](README.md#the-example-deck). See [LVS controls](../deck/lvs-controls.md).

**Example violation.** Two inverters in a row, the second driven by the first, whose two VSS rails are separate met1 straps both labelled `VSS`:

```text
.subckt two A Z VDD VSS
M1 Y A VSS VSS nfet W=1u L=0.15u
M2 Y A VDD VDD pfet W=2u L=0.15u
M3 Z Y VSS VSS nfet W=1u L=0.15u
M4 Z Y VDD VDD pfet W=2u L=0.15u
.ends
```

Without the line:

```sh
gpurify lvs split_vss.gds --deck example.deck --reference two.spice
```

```text
violations: 6
  lvs.unpaired_net error layer li at (6250 nm, 400 nm) on shape 8: layout net VSS has no partner
  lvs.terminal_mismatch error layer ngate at (6700 nm, 0 nm) on shape 1: the source of layout nfet is on net VSS, of reference M3 (nfet) on net VSS
  lvs.label_conflict error layer met1 at (150 nm, 3450 nm) measured 2 against limit 1 on shape 0 and shape 1
  lvs.open_piece error layer met1 at (150 nm, 3450 nm) measured 1 against limit 2 on shape 0
  lvs.open_piece error layer met1 at (6150 nm, 3450 nm) measured 2 against limit 2 on shape 1
  lvs.open_gap error layer met1 at (150 nm, 3450 nm) measured 1650 nm against limit 10000 nm on shape 0 and shape 1
```

With `lvs connect_implicit "VSS"`:

```sh
gpurify lvs split_vss.gds --deck implicit.deck --reference two.spice
```

```text
lvs: match
...
rules:
  lvs.floating_net: ran, examined 7 shapes, found 0 violations
  lvs.label_conflict: ran, examined 7 shapes, found 1 violations
...
violations: 4
  lvs.label_conflict warning layer met1 at (150 nm, 3450 nm) measured 2 against limit 1 on shape 0 and shape 1
  lvs.open_piece warning layer met1 at (150 nm, 3450 nm) measured 1 against limit 2 on shape 0
  lvs.open_piece warning layer met1 at (6150 nm, 3450 nm) measured 2 against limit 2 on shape 1
  lvs.open_gap warning layer met1 at (150 nm, 3450 nm) measured 1650 nm against limit 10000 nm on shape 0 and shape 1
```

The open between the two VSS straps drops from an error to a warning, and the circuits match. The run exits 0.

Colon labels: two met1 rails 1 µm apart, each labelled `VDD:`, compared with a reference whose top cell has the one port `VDD`. With no `virtual_connect` line `VDD:` is a name of its own on two nets: a `lvs.label_conflict` error, and a mismatch (`layout net VDD: has no partner`). With `lvs virtual_connect colon`:

```sh
gpurify lvs rails.gds --deck colon.deck --reference top.spice
```

```text
lvs: match
...
rules:
...
  lvs.label_conflict: ran, examined 2 shapes, found 0 violations
...
violations: 0
```

With `lvs virtual_connect report` added, the same join is reported:

```text
lvs: match
...
violations: 4
  lvs.label_conflict warning layer met1 at (0 nm, 0 nm) measured 2 against limit 1 on shape 0 and shape 1
  lvs.open_piece warning layer met1 at (0 nm, 0 nm) measured 1 against limit 2 on shape 0
  lvs.open_piece warning layer met1 at (0 nm, 2000 nm) measured 2 against limit 2 on shape 1
  lvs.open_gap warning layer met1 at (0 nm, 0 nm) measured 1000 nm against limit 10000 nm on shape 0 and shape 1
```

Both runs exit 0.

Must-join ports: a 2 × 1 µm LEF macro `TAP2` stating `PROPERTY LEF58_MUSTJOINALLPORTS "MUSTJOINALLPORTS ;"`, whose pin `A` has two met1 ports at its two ends, placed once at (10, 10) µm by a DEF whose net `A` connects the pin and routes nothing. With `lvs must_join_all_ports`:

```sh
gpurify lvs top.def --deck mj.deck --lef tap.lef --reference top.spice
```

```text
lvs: mismatch, 1 discrepancy
...
rules:
...
  lvs.must_join: ran, examined 2 shapes, found 1 violations
...
violations: 6
  lvs.unpaired_net error layer met1 at (10000 nm, 10000 nm) on shape 0: layout net A has no partner
  lvs.label_conflict error layer met1 at (10000 nm, 10000 nm) measured 2 against limit 1 on shape 0 and shape 1
  lvs.must_join error layer met1 at (10000 nm, 10000 nm) measured 2 against limit 1 on shape 0 and shape 1
  lvs.open_piece error layer met1 at (10000 nm, 10000 nm) measured 1 against limit 2 on shape 0
  lvs.open_piece error layer met1 at (11500 nm, 10000 nm) measured 2 against limit 2 on shape 1
  lvs.open_gap error layer met1 at (10000 nm, 10000 nm) measured 1000 nm against limit 10000 nm on shape 0 and shape 1
```

The two ports are two nets: one row, 2 against 1, and the run exits 1. With a met1 strap routed across the macro (`+ ROUTED met1 ( 10000 10500 ) ( 12000 10500 )`), the row is clean, `lvs: match`, and the run exits 0.

**Status and limits.** Partial. The same label on disjoint shapes is never joined without a `connect_implicit`, `connect_explicit` or `virtual_connect colon` line. Only a trailing colon is read: a name with text after its colon (`VDD:1`) is a name of its own, and a reference netlist's colons are not stripped. `LEF58_MUSTJOINALLPORTS` is read from a DEF layout's LEF only; the LEF 5.x pin `MUSTJOIN` statement is not read. See [issue 7](https://github.com/OpenFAT/GPurify/issues/7).

**Sources.** KLayout LVS `connect_implicit` and `connect_explicit` ([KLayout LVS reference](https://www.klayout.de/doc/about/lvs_ref_netter.html)); LEF/DEF 5.8 `LEF58_MUSTJOINALLPORTS`; Siemens Calibre `VIRTUAL CONNECT COLON` and `VIRTUAL CONNECT NAME`.

### LVS-022: Port text layers

**What it catches.** A pad or pin label drawn on the wrong text layer. Signoff decks keep the texts that make the layout's ports on layers of their own (a pin text layer), apart from the texts that only name nets for debugging. A port label on the plain text layer is then no port, and a check of port names reports the reference port unpaired.

**How GPurify measures it.** `lvs port_text <layer> ...` names the text layers whose labels are ports. A label on one of them makes every net its name labels a port of the layout; a label on any other text layer names its net but makes no port. Without the statement every labelled net is a port, as before. Under `lvs ports_by_name` ([LVS-016](compare.md#lvs-016-pin-or-port-mismatch)) a reference port pairs only with a layout port of its name, so a reference port whose name the layout writes only as plain text is `lvs.unpaired_net`. Without `ports_by_name` names only break ties, and the port layers change no verdict.

`lvs port_polygon <layer> ...` names layers whose shapes hold the ports: with it, a port text makes a port only where it lies in one of their shapes, boundary included, and a port text elsewhere names its net but makes no port. It needs `lvs port_text`.

A port also stops a series merge: two transistors in series whose middle net is a port stay two ([LVS-041](reduction.md#lvs-041-series-mos)). `lvs ignore_ports` leaves neither side any port, so such a stack merges, and no pin is counted; it cannot be stated with `ports_by_name`, `port_text` or `globals_are_ports`. `lvs globals_are_ports` makes each `.global` net of the reference a port of its top cell: a stack whose middle is a global net then stays two transistors in the reference, and under `ports_by_name` the global pairs only with the layout net its name labels.

![Two met1 pads: A labelled on the plain text layer and on the pin text layer, B on the plain text layer only; under port_text only A is a port](../../diagrams/lvs-022.svg)

**In the deck.**

```text
lvs port_text <text layer> ...
lvs port_polygon <layer> ...
lvs ignore_ports
lvs globals_are_ports
```

```text
connect label met1_text names met1
connect label met1_pin names met1
lvs port_text met1_pin
lvs ports_by_name
```

See [LVS controls](../deck/lvs-controls.md#ports-and-nets-paired-by-name).

**Example violation.** Two met1 pads, `A` labelled on `met1_text` and on `met1_pin`, `B` on `met1_text` alone, compared with a reference whose top cell has the ports `A` and `B`:

```sh
gpurify lvs pads.gds --deck pads.deck --reference top.spice
```

```text
lvs: mismatch, 2 discrepancies
...
violations: 2
  lvs.unpaired_net error layer met1 at (3000 nm, 0 nm) on shape 1: layout net B has no partner
  lvs.unpaired_net error: reference net B has no partner
```

`B` names its net, but no port text does, so the reference port `B` finds no layout port. Without the `lvs port_text` line the same layout matches.

**Status and limits.** Partial. A name is a port wherever a port text gives it (inside a port polygon, when any is stated), on every net it labels; a port polygon with no port text in it makes no port. The switches act on the top cell's ports only. `LVS IGNORE TRIVIAL NAMED PORTS`, which concerns the ports of subcells that only `lvs hierarchical` compares, is refused by name (`lvs ignore_trivial_named_ports`): the hierarchical comparison already leaves out a subcell port no parent connects, but keeps a connected one that reaches no device inside. Calibre's `LVS CHECK PORT NAMES` is `lvs ports_by_name`. The multi-die system comparison reads every labelled net as a port, and none of these statements.

**Sources.** Siemens Calibre `PORT LAYER TEXT`, `PORT LAYER POLYGON`, `LVS IGNORE PORTS`, `LVS CHECK PORT NAMES`, `LVS IGNORE TRIVIAL NAMED PORTS` and `LVS GLOBALS ARE PORTS`.

### LVS-003: Soft connections through well or substrate

**What it catches.** A net held together only through a high-resistance layer, such as two supply straps that meet only through an n-well. The well carries no current worth the name, so the two straps are in effect apart, and a design that relies on the well to join them has an open its LVS would otherwise hide.

**How GPurify measures it.** For each net with a shape on a listed soft layer, GPurify takes the soft layers and the cuts into them out and extracts the net again. If the rest falls into two or more pieces, the net is reported once, on its lowest remaining shape, naming a shape in another piece, measured 2 against 1.

![An n-well holding two n taps, each wired to its own met1 strap labelled VDD; the well is the only joint, marked as a soft connection](../../diagrams/lvs-003.svg)

**In the deck.** A rule line names the soft layers. It runs with ERC (`gpurify erc` or `gpurify all`), not with `gpurify lvs`.

```text
rule <id> soft_connection(<layer>, ...)
```

```text
rule nwell.soft soft_connection(nwell)
```

The deck may also state the joint itself as soft. `connect soft_via <cut> [<upper>, <lower>]`
joins one way: each lower piece takes the net of one upper shape reaching it through the cut (the
leftmost cut's, then the lowest's), and no two nets are joined through it. With the lower layer a
global layer, the substrate is soft: it takes one tie's net and device bulks on it follow. Under
`gpurify lvs` each piece two nets or more reach is one `lvs.soft_conflict` row, measured the nets
against 1, on the piece's shape (`lvs soft_check upper`: on the losing net's upper shape), and
`lvs abort_on_soft_check` stops the comparison on one. See
[Soft vias](../deck/connectivity.md#soft-vias) and [LVS controls](../deck/lvs-controls.md#soft-connections).

```text
connect soft_via tap [met1, pwell]
lvs soft_check lower
lvs abort_on_soft_check
```

Added to [the example deck](README.md#the-example-deck).

**Example violation.** One n-well holding two n taps, each contacted up to its own met1 strap, both straps labelled `VDD` and not otherwise joined:

```sh
gpurify erc soft_well.gds --deck soft.deck
```

```text
rules:
  nwell.soft: ran, examined 1 shapes, found 1 violations
violations: 1
  nwell.soft error layer li at (550 nm, 500 nm) measured 2 against limit 1 on shape 0 and shape 1
```

The `VDD` net falls into two pieces once the well is taken out; the row sits on the first tap's li pad and names the other piece's shape 2.

**Status and limits.** Implemented. Which net wins a piece is GPurify's own rule (leftmost cut, then lowest), not Calibre's; a piece already joined to a net by two-way connections counts that net among those reaching it only through a soft cut. A deck with a soft via compares flat under `lvs hierarchical` and refuses PEX. Calibre's `LVS SOFTCHK CONTACT` (a row on the cut) is not offered.

**Sources.** KLayout LVS `soft_connect` ([KLayout LVS reference](https://www.klayout.de/doc/about/lvs_ref_netter.html)); Magic `disconnect`; Siemens Calibre `SCONNECT`, `LVS SOFTCHK`, `LVS ABORT ON SOFTCHK`.

## Devices

### LVS-004: Malformed device

**What it catches.** A device marker whose terminals cannot all be bound: a transistor gate with diffusion on one side only, or a terminal layer missing under the marker. Such a shape is no device, so the comparison would silently lose it.

**How GPurify measures it.** Each marker shape is bound against the terminal layers its `device` line lists, in order. Each position needs a shape of its own that touches the marker; a source drawn twice with no drain is not a shorted transistor. A marker no recogniser binds is reported as `lvs.terminal_net` on the marker, measured as the terminals bound against the terminals listed. A device whose terminal count its kind does not allow (a transistor 3 or 4, a bipolar 3, a resistor or a capacitor 2, or 3 with its body, a diode or an inductor 2) is reported as `lvs.terminal_count`. Recognition does not depend on the order in which duplicated terminal shapes are drawn, and a hole in a marker is part of the marker, never a marker of its own.

![A diffusion whose poly crosses its right end: the gate marker touches diffusion on one side only, two of three terminals bound](../../diagrams/lvs-004.svg)

**In the deck.** Nothing to write in the deck beyond its `device` lines.

**Example violation.** The example inverter, plus an n-channel gate whose poly runs off the right end of its diffusion, so the gate has a source but no drain:

```sh
gpurify lvs malformed.gds --deck example.deck --reference inv.spice
```

```text
lvs: mismatch, 2 discrepancies
...
rules:
...
  lvs.terminal_net: ran, examined 7 shapes, found 1 violations
...
violations: 3
  lvs.unpaired_net error layer li at (6650 nm, 400 nm) on shape 0: layout net D has no partner
  lvs.unpaired_net error layer li at (7075 nm, 2450 nm) on shape 1: layout net G has no partner
  lvs.terminal_net error layer ngate at (7100 nm, 1000 nm) measured 2 against limit 3 on shape 1
```

The marker binds 2 of the 3 terminals its line lists, so it is no transistor; its labelled nets `D` and `G` then have no partner in the reference.

**Status and limits.** Implemented. No known limits.

**Sources.** KLayout LVS `ignore_extraction_errors` ([KLayout LVS reference](https://www.klayout.de/doc/about/lvs_ref_netter.html)); Magic `param_limits`.

## Shorts and floating nets

### LVS-005: Short isolation and localisation

**What it catches.** Two labelled nets joined by the layout: a short between, say, an input and ground. A short merges two nets into one, so the comparison reports a mismatch on the devices that hang on either. This check names the two labels, every route of shapes that joins them, and the fewest shapes whose removal would part them, so you can find the bridge. It also isolates opens: one label split over several nets, with each piece and the gaps that would join them.

**How GPurify measures it.** Two or more labels on one net is `lvs.net_seed_conflict`, one row per pair of names, on the lowest shape carrying each. The `lvs.short_path` rows follow: the fewest shapes joining the two labelled ones, one row per step from one shape to the next, numbered by the step against the step count. A cut joins the shapes it lands on and is no step itself. When several paths are equally short, one is reported, always the same one. Two labels on one shape give one path row, measured 1 against 1.

Then every route is isolated, per pair of names on the net, in name order. In this analysis a via cut is a shape of its own, so a route can be broken at a via. Routes are counted when they share no shape that may be cut (Menger's theorem: the most such routes equals the fewest shapes that break them all). The analysis gives these rows:

| Report id | One row per | Measured against |
|---|---|---|
| `lvs.short_routes` | pair of names | the routes found against the cap (16). `17` means the search stopped at the cap with another route left: at least 17. `0` means no route lies inside the selection. |
| `lvs.short_articulation` | shape on every route (only when one route is all there is): removing it alone parts the names | 1 against 1 |
| `lvs.short_bridge` | join on every route: parting its two shapes alone parts the names | 1 against 1 |
| `lvs.short_cut` | shape of the fewest that break every route, when there are two or more routes and they are within the cap. Among the smallest such sets, the one with the most vias, nearest the first name. | its place against the cut's size: `shape 1 of a 2-shape cut` |
| `lvs.short_route` | step of each route, when there are two or more | the route and the step: `route 2 of 3, step 4 of 5` |
| `lvs.short_uncuttable` | step of a route no allowed cut breaks: the labelled shapes touch, or every shape between them is fixed | the step against the step count, as `route 1 of 1, step 2 of 3`; both names on one shape is one row, 1 against 1 |
| `lvs.short_deferred` | net and cause with pairs held back: past 16 pairs on the net (`net_pairs`), behind the supplies with `--short-order supplies` (`supplies_first`), or past the work one run spends on shorts (`run_work`, 2^26 shapes and joins, each counted once per pair of names; the first pair is always analysed). The names are shorted all the same. | the pairs held against the pairs selected: `335 of 351 pairs of names not searched, past the pairs of one net; shorted all the same` |
| `lvs.open_piece` | piece of a split label (LVS with a reference), on its lowest labelled shape | its place against the piece count |
| `lvs.open_gap` | least-gap link joining two pieces | the gap, whole grid units, against the reach (10 um) |

The text report writes a placed row's place in the words shown in the table, where other rows say `measured X against limit Y`. The JSON report adds a `place` key: `{"route":2,"routes":3,"step":4,"steps":5}` for a step, `{"cut_shape":1,"cut_size":2}` for a cut shape, `{"deferred":335,"pairs":351,"because":"net_pairs"}` for pairs held back. A short's rows are listed together, pair by pair of names, then route by route and step by step, so a route reads from one label to the other. The run table's `examined` count for these ids counts pairs of names, though the line says shapes: the run table has one unit for every id.

A shape on a global layer (such as the substrate) is never cut. An `lvs.open_gap` link joins two shapes on layers the deck can connect: one conductor where shapes touch, or the two layers of a via. A gap of 0 across layers is a missing via. The links chosen are the least-gap set that joins every piece (a minimum spanning tree). A group of pieces with nothing else within the reach gets a row naming no second shape, measured the reach. Open rows are warnings when the deck makes the name must-connect, as `lvs.label_conflict` rows are. With `--rdb`, the rows carry markers: a cut or single-fix shape is its outline, a bridge is the box where the two shapes meet, a route step is an edge between the two shapes' box centres, a gap is its two nearest edges, and a piece is the box over its labelled shapes.

The command line narrows the analysis by net, layer, window and supplies first, and adds temporary labels for a locator run ([Short isolation](../cli.md#short-isolation)). Netgen and Magic do not isolate shorts, so no comparison stands behind these rows. Their oracles are an exhaustive enumeration on every graph of up to 12 shapes, and a certificate on random layouts: the routes are real and share no shape, and removing the cut parts the names.

![The inverter's input strap A and its VSS strap joined by a met1 bridge on the left; the four steps of the short path numbered from VSS to A](../../diagrams/lvs-005.svg)

**In the deck.** Nothing to write in the deck beyond its `connect label` lines. The check runs with `gpurify lvs`, `gpurify drc` and `gpurify all`, with or without a reference.

**Example violation.** The example inverter with a met1 bridge drawn from its input strap `A` to its `VSS` strap:

```sh
gpurify drc short_a_vss.gds --deck example.deck
```

```text
rules:
  lvs.net_seed_conflict: ran, examined 4 shapes, found 1 violations
  lvs.short_path: ran, examined 1 shapes, found 4 violations
...
  lvs.net_seed_conflict error layer met1 at (150 nm, 3450 nm) measured 2 against limit 1 on shape 3 and shape 4 labels VSS and A
  lvs.short_path error layer met1 at (-1000 nm, 3450 nm) measured 3 against limit 4 on shape 0 and shape 1 labels VSS and A
  lvs.short_path error layer met1 at (-850 nm, 3450 nm) measured 2 against limit 4 on shape 2 and shape 0 labels VSS and A
  lvs.short_path error layer met1 at (150 nm, 3450 nm) measured 1 against limit 4 on shape 3 and shape 2 labels VSS and A
  lvs.short_path error layer met1 at (-850 nm, 4050 nm) measured 4 against limit 4 on shape 1 and shape 4 labels VSS and A
```

`VSS` (shape 30) and `A` (shape 31) are one net. The path runs in four steps: from the VSS strap to its extension (shape 36), to the bridge (shape 34), to the A extension (shape 35), to the A strap. Step 3 starts at the bridge at x = −1000 nm. The isolation's rows, left out above, follow. The path is the only route. Its three middle shapes are each a single fix (`lvs.short_articulation`), and its four joins are each a single fix (`lvs.short_bridge`).

**Status and limits.** Partial. The selection (`--short-net`, `--short-ignore`, `--short-cut`, `--short-window`, `--short-order`) limits the analysis, not the extraction: every run still extracts the whole layout's nets before it isolates anything, and keeps nothing between runs, so a locator loop with temporary labels pays the full extraction each time. Measured on one thread in ReleaseFast: a chain of 1,000,000 touching shapes extracts in 243 ms and isolates in 495 ms; a 300 by 300 via mesh of 90,600 shapes extracts in 348 ms and isolates in 662 ms. Extracting only the connectivity the selection needs is not done. Other limits:

- A hierarchical DRC run given `--short-labels` builds the flat layout, because the labels bind to its shapes; it says so on standard error.
- The routes are counted by the shapes they share. Two routes through one wide shape count as one, and the cut takes that shape whole.
- Opens are isolated only when LVS runs with a reference, as `lvs.label_conflict` is.
- Opens are found only through labels. A reference net split over unlabelled layout nets is a comparison mismatch, not an open row.

See [issue 8](https://github.com/OpenFAT/GPurify/issues/8).

**Sources.** Siemens Calibre `LVS ISOLATE SHORTS` and `LVS ISOLATE OPENS`; Synopsys IC Validator ShortFinder; Cadence Pegasus short isolation.

### LVS-006: Floating nets

**What it catches.** A net that no device terminal reaches and no label names: a stray piece of metal, or a well with no tap. It does nothing electrically: a leftover shape, or the dummy poly and diffusion of a fill cell. A connection forgotten from a device is a mismatch of its own.

**How GPurify measures it.** Every net is examined. A net with no device terminal on it is reported, unless it carries a label or is made only of a global layer's shapes (such as the substrate). The row is placed on the net's lowest shape, measured 0 against 1. It is a warning: the comparison decides the exit code, so a layout that matches exits 0 with its floating nets listed, and one that does not match exits 1. A label makes the metal under it a net the reference must have too: labelled metal no device touches, under a name the reference gives no port, is an `lvs.unpaired_net` and a mismatch. KLayout drops such a net and its label before it compares.

![The example inverter beside an unlabelled met1 square that touches nothing, flagged as a floating net](../../diagrams/lvs-006.svg)

**In the deck.** Nothing to write in the deck.

**Example violation.** The example inverter beside a 1 µm met1 square that touches nothing:

```sh
gpurify lvs stray_metal.gds --deck example.deck --reference inv.spice
```

```text
lvs: match
...
rules:
  lvs.floating_net: ran, examined 6 shapes, found 1 violations
...
violations: 1
  lvs.floating_net warning layer met1 at (-3000 nm, 0 nm) measured 0 against limit 1 on shape 0
```

The square at (−3000 nm, 0 nm) is a net of its own with no terminal and no label. The circuits still match, since the comparison skips a net with nothing on it, and the run exits 0.

**Status and limits.** Implemented. No known limits.

**Sources.** KLayout LVS ([KLayout LVS reference](https://www.klayout.de/doc/about/lvs_ref.html)); Netgen ([Netgen reference](http://opencircuitdesign.com/netgen/reference.html)).

## Connectivity

### LVS-007: Via stacks with shielding

**What it catches.** A contact drawn over gate poly that also lies over the diffusion under the gate. Written as two pairwise vias, met1 to poly and met1 to diffusion, the contact would join the gate to the diffusion and short them, though the poly sits between the contact and the diffusion. Signoff decks write one statement for the contact with its lower layers in order, so an upper lower layer shields the ones below it.

**How GPurify measures it.** `connect via <cut> [<upper>, <lower>, ...]` joins the upper layer to the first lower layer wherever the cut lands on it, and to each later lower layer only where the cut lies outside every lower layer listed before it. The shield is by area: a cut half on poly and half on bare diffusion reaches both. GPurify reads the stack as one pairwise via per lower layer, each through the part of the cut outside the earlier ones, so nets, short isolation, PEX and every net-aware rule see the same joins.

![A contact on gate poly over diffusion, under a met1 pad: with the stack the pad joins the poly only, written pairwise it shorts the poly G to the diffusion D](../../diagrams/lvs-007.svg)

**In the deck.**

```text
connect via <cut> [<upper>, <lower>, <lower>, ...]
```

```text
connect via cont [met1, poly, diff]
```

See [Connectivity](../deck/connectivity.md#via-stacks).

**Example violation.** A diffusion labelled `D` crossed by a poly labelled `G`, with a contact on the poly over the diffusion under a met1 pad. Written as two pairwise vias:

```text
connect via cont [met1, poly]
connect via cont [met1, diff]
```

```sh
gpurify drc gate_contact.gds --deck pairs.deck
```

```text
rules:
  met1.w: ran, examined 1 shapes, found 0 violations
  lvs.net_seed_conflict: ran, examined 2 shapes, found 1 violations
...
  lvs.net_seed_conflict error layer diff at (0 nm, 0 nm) measured 2 against limit 1 on diff shape 0 and poly shape 0 labels D and G
...
```

The met1 pad joins the poly and the diffusion, so `D` and `G` are one net. With the stack in their place:

```sh
gpurify drc gate_contact.gds --deck stack.deck
```

```text
rules:
  met1.w: ran, examined 1 shapes, found 0 violations
violations: 0
```

The poly shields the diffusion under the contact, so `D` and `G` stay apart and the run exits 0.

**Status and limits.** Implemented. A reading by priority per cut shape, where a cut joins only the first lower layer it touches wherever else it lies, is not offered.

**Sources.** Siemens Calibre `CONNECT ... BY` with several lower layers, as the FreePDK45 deck writes `connect metal1 poly psrcdrn nsrcdrn by contact` ([FreePDK45 Calibre deck](https://github.com/mflowgen/freepdk-45nm/blob/master/calibre-lvs.rule)); Synopsys IC Validator `incremental_connect` with `SHIELDED_OVERLAP` ([FreePDK3 runset](https://github.com/ncsu-eda/FreePDK3/blob/main/icv/FreePDK3_main.lvs.rs)).

### LVS-008: Duplicate cell definitions

**What it catches.** A layout file that defines one cell name twice, most often two libraries merged by concatenation, where each copy of a standard cell came with its own definition. Which definition a placement of the name places is not stated by the file, so the nets and shapes a check sees depend on a guess. GPurify refuses such a layout unless the deck says which definition to read.

**How GPurify measures it.** The reader keeps every definition until the deck is compiled, then settles each name defined more than once by the deck's policy: `refuse` (the default) refuses the layout with `DuplicateCell` naming the cell; `first` reads the first definition in the file; `last` the last one, where it stands; `merge` one cell holding every definition's shapes, placements and texts in file order. A dropped definition takes its placements with it. The policy holds for every check of the run, GDSII and OASIS alike, and the run names the cells it settled on standard error.

![LEAF defined twice, a small square then a large one, and TOP placing LEAF: first reads the small square, last the large one, merge both](../../diagrams/lvs-008.svg)

**In the deck.**

```text
layout duplicate_cells <refuse|first|last|merge>
```

```text
layout duplicate_cells first
```

See [Layout reading](../deck/layout.md#duplicate-cells).

**Example violation.** A layout defining `LEAF` twice, first as a 100 nm square, then as a 400 nm square at x = 1000 nm; `TOP` places `LEAF` at the origin. A deck with a 150 nm width rule and a 0.2 um² area rule on met1, without a `layout` line:

```sh
gpurify drc dup.gds --deck none.deck
```

```text
error: layout dup.gds: DuplicateCell
...
```

With `layout duplicate_cells last` the run reads the 400 nm square, wide enough and under the area:

```sh
gpurify drc dup.gds --deck last.deck
```

```text
rules:
  met1.w: ran, examined 1 shapes, found 0 violations
  met1.a: ran, examined 1 shapes, found 1 violations
violations: 1
  met1.a error layer met1 at (1200 nm, 200 nm) measured 160000 nm^2 against limit 200000 nm^2 on shape 0
...
note: layout: cells defined more than once, read by `layout duplicate_cells last`: LEAF
```

Under `first` the run reads the 100 nm square and finds both rules broken; under `merge` it reads both squares and finds three violations.

**Status and limits.** Implemented. One policy holds for every duplicated name; a policy per cell name, and a check that the definitions are identical before reading either, are not offered.

**Sources.** Siemens Calibre `LAYOUT ALLOW DUPLICATE CELL`; KLayout `LoadLayoutOptions.cell_conflict_resolution` (`SkipNewCell`, `OverwriteCell`, `AddToCell`) ([KLayout API](https://www.klayout.de/doc/code/class_LoadLayoutOptions.html)).

### LVS-009: Text depth

**What it catches.** A design whose net names are written inside its cells: a pin text in a standard cell or a macro that names the net of the top-level wire it lands on. Read from the top cell alone, such texts name nothing, and a short between two such names goes unseen; read at every level, they name the nets they land on.

**How GPurify measures it.** `layout text_depth all` places every cell's text where the cell's placements put it, so a text in a cell placed ten times is ten labels, each binding to the shape it lies on as a top-cell text does. `top`, the default, places the top cell's text alone. Two names on one net are then a short (`lvs.net_seed_conflict`), one name on two nets an open.

![A met1 wire labelled X in the top cell and a cell LEAF labelled Y placed on its end: with text_depth all the wire carries X and Y, a short](../../diagrams/lvs-009.svg)

**In the deck.**

```text
layout text_depth <top|all>
```

```text
layout text_depth all
```

See [Layout reading](../deck/layout.md#text-depth).

**Example violation.** A met1 wire labelled `X` in the top cell, with a cell `LEAF` of one met1 square labelled `Y` placed on the wire's end. With the deck's default the run reads `X` alone and exits 0; with `layout text_depth all`:

```sh
gpurify drc td.gds --deck all.deck
```

```text
rules:
  met1.w: ran, examined 2 shapes, found 0 violations
  lvs.net_seed_conflict: ran, examined 2 shapes, found 1 violations
  lvs.short_path: ran, examined 1 shapes, found 1 violations
...
violations: 3
  lvs.net_seed_conflict error layer met1 at (-800 nm, 0 nm) measured 2 against limit 1 on shape 0 and shape 0 labels Y and X
...
```

**Status and limits.** Partial. Every level or the top cell alone; a depth counted in levels (Calibre's `TEXT DEPTH n`) is not offered. The rest of the text policy is not offered: all-numeric names, colon and semicolon handling in names, replacement of illegal characters, and merging same-named open nets with a rule for which name survives.

**Sources.** Siemens Calibre `TEXT DEPTH PRIMARY|ALL`.

## Supplies

### LVS-021: Power and ground names

**What it catches.** A power net joined to a ground net: a layout net that carries a power name and a ground name, such as a `GND` text dropped on the `VDD` rail. Such a short merges the two nets nearly every device hangs on, so a signoff deck names its supplies and flags the short first, and can stop the run there. It also catches a supply name no layout net carries: a missing or misspelt rail label.

**How GPurify measures it.** With `lvs power` or `lvs ground` in the deck, every label binding is examined. A net labelled with a power name and a ground name is one `lvs.supply_error` row, placed on the lowest shape carrying each name (the first of each list, by name, when there are several), measured 2 names against 1, its labels the two names. A list no layout net carries is one row on no shape, measured 0 against 1, the power list's row before the ground list's. Names match labels exactly. With neither list the row does not run. `lvs abort_on_supply_error` refuses the LVS stage before the comparison when a row was found; without it the comparison runs and the rows fail the run.

![Two met1 rails labelled VDD and VSS, with a GND text dropped on the VDD rail: the rail carries a power and a ground name, a supply error](../../diagrams/lvs-021.svg)

**In the deck.**

```text
lvs power "<net>" ...
lvs ground "<net>" ...
lvs abort_on_supply_error
```

```text
lvs power "VDD"
lvs ground "VSS" "GND"
lvs abort_on_supply_error
```

See [LVS controls](../deck/lvs-controls.md#power-and-ground-names).

**Example violation.** Two met1 rails, labelled `VDD` and `VSS`, with a `GND` text on the `VDD` rail, under a deck stating `lvs power "VDD"` and `lvs ground "VSS" "GND"`, compared with a reference whose top cell has the ports `VDD` and `VSS`:

```sh
gpurify lvs rails.gds --deck rails.deck --reference top.spice
```

```text
lvs: match
...
rules:
...
  lvs.supply_error: ran, examined 3 shapes, found 1 violations
...
violations: 4
  lvs.net_seed_conflict error layer met1 at (0 nm, 0 nm) measured 2 against limit 1 on shape 0 and shape 0 labels VDD and GND
  lvs.short_path error layer met1 at (0 nm, 0 nm) measured 1 against limit 1 on shape 0 labels VDD and GND
  lvs.supply_error error layer met1 at (0 nm, 0 nm) measured 2 against limit 1 on shape 0 and shape 0 labels VDD and GND
  lvs.short_uncuttable error layer met1 at (0 nm, 0 nm) measured 1 against limit 1 on shape 0 labels VDD and GND
```

The rail carries `VDD` and `GND`, so it is one net with a power and a ground name. The same short is also `lvs.net_seed_conflict` and its short isolation rows. With `lvs abort_on_supply_error` added, the comparison is not made:

```text
summary:
  ...
  lvs: refused, a supply error, and the deck aborts on one (lvs abort_on_supply_error)
```

**Status and limits.** Partial. The layout is checked flat, so supply handling per cell (Calibre's `LVS CELL SUPPLY`, a cell's own supply pins checked inside the cell) is not offered. Names match exactly, with no case folding or wildcards, and the reference netlist's supplies are not checked. The rows run with `gpurify lvs` and `gpurify all` given a reference, not with `gpurify drc` alone.

**Sources.** Siemens Calibre `LVS POWER NAME`, `LVS GROUND NAME`, `LVS ABORT ON SUPPLY ERROR` and `LVS CELL SUPPLY`.
