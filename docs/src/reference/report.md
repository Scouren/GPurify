# Report format

The text report (`--format text`, the default) and the JSON report (`--format json`), section by
section and field by field. The SPEF, DSPF and SPICE outputs of `--format spef`, `dspf` and
`spice` are standard formats, described with PEX.

Both reports are deterministic: the same inputs give the same bytes, whatever the thread count or
backend.

## Text report

A text report has up to eight sections, always in this order. Sections marked "when present"
appear only when they have something to say.

| Section | Starts with | When |
|---|---|---|
| LVS verdict | `lvs: ` | When LVS compared the layout with a reference. |
| Rules | `rules:` | Always. |
| Violations | `violations: <n>` | Always. |
| Waived | `waived: <n>` | When present. |
| Thermal map | `thermal map <rule>: <n> wires` | When a `thermal_map` row converged. |
| Dynamic IR drop | `dynamic ir drop <rule>: <n> loads, <m> feeds` | When a `dynamic_ir_drop` row walked an RLC circuit. |
| LVS merges | `lvs merges:` | When present. |
| Summary | `summary:` | Always. |

After the summary come the lines the deck's `report` statements ask for.

This report checks the tutorial's differential pair before its fix:

```text
rules:
  dnwell.2: ran, examined 0 shapes, found 0 violations
...
  licon.15: ran, examined 2 shapes, found 2 violations
...
violations: 4
  licon.15 error layer poly_licon_peri at (1250 nm, 2950 nm) measured 0 nm against limit 100 nm on shape 0
  licon.15 error layer poly_licon_peri at (2750 nm, 2950 nm) measured 0 nm against limit 100 nm on shape 1
  licon.18 error layer poly_licon at (1250 nm, 2950 nm) measured 28900 nm^2 against limit 0 nm^2 on shape 0
  licon.18 error layer poly_licon at (2750 nm, 2950 nm) measured 28900 nm^2 against limit 0 nm^2 on shape 1
summary:
  drc: ran
  erc: not selected
  lvs: not selected
  pex: not selected
  0 rules skipped
  ...
  4 violations: 4 errors, 0 warnings
```

### LVS verdict

An LVS run says first whether the two circuits agree. `lvs: ` gives the verdict: `match`;
`mismatch, <n> discrepancies`; or `inconclusive, <why>` when the comparison could not decide. Each
discrepancy is a violation row, under the rule named for its kind; [below](#a-difference-lvs-found)
says how to read one, and [LVS checks](lvs/README.md) lists the kinds.

`lvs names no net carries:` follows the verdict when a label's text lies on no shape and names no
net elsewhere either: the name, what the reference calls it, and where the label is. A mismatch over
that name is the label's place, not the wiring:

```text
lvs names no net carries:
  VDD, a port of the reference: its label at (5, 5) um on met1_label in cell TOP lies on no shape
```

When neither side has a device, nothing tells two nets apart but their names, and `lvs note:` lines
after the verdict say so, matched or not, and name the reference ports that no net of the layout is
labelled as:

```text
lvs note: neither the layout nor the reference has a device to compare, so nothing but the ports was compared
lvs note: no net of the layout is labelled as these reference ports: VNW, VPW
```

On a mismatch, a line may also say that the search for the pairs near the error stopped at its bound.
The rows are then those of the whole comparison, and may lie far from the error; the verdict stands.

Another says that the mismatch is not proven. Devices that nothing tells apart, as in a ring or a
memory, are paired by trial, at most 8 partners each. When no trial fits, the verdict is `mismatch`,
but another way of pairing them might match. A mismatch without the line does not depend on a trial:

```text
lvs note: devices or nets that look alike were paired by trial, and not in every way, so the mismatch is not proven; a net name the layout and the reference share tells such devices apart
```

A line per model says what the deck does not extract and LVS so left out. IHP's resistor cards name
the well under the body, and a `device` line that lists no body gives the layout none to compare it
with:

```text
lvs note: rsil: the deck extracts no body, so 3 devices' body pins are not compared
```

The count is of the flattened reference, also when the comparison is made cell by cell. A model with no
device in the layout has no line: its devices are reported themselves.

The JSON report has them under `lvs_notes`, and `--lvs-report` under its verdict.

### Rules

One line per rule the run selected, in the order the rule ids first appear in the deck:

```text
  <rule>: <outcome>, examined <n> shapes, found <m> violations
```

| Field | Meaning |
|---|---|
| `<rule>` | The rule id from the deck. |
| `<outcome>` | `ran`, `refused`, `skipped, <reason>`, or `not selected` for a rule `--rule`, `--skip-rule` or a [recipe](deck/recipes.md) left out, `not selected (early)` for one `--early-rules` left out and `not reached (budget)` for one `--early-budget` left out (see [The early subset](cli.md#the-early-subset)), none of which fails the run. A refused rule that can say why adds it in parentheses: `refused (ngspice is not on PATH)` for a [simulated rule](erc/perc.md#erc-h5-simulated-dynamic-checks) without its simulator. |
| `examined <n>` | How many items the rule looked at: shapes for a width or area rule, pairs of shapes within reach for a spacing rule, edges or density windows for others. 0 means the rule found nothing of its kind in the layout. |
| `found <m>` | How many violations it reported, waived ones not included. |

The reasons a rule is skipped:

| Reason | Meaning |
|---|---|
| `no design intent was supplied` | The rule needs `--intent`. |
| `the deck does not configure this rule` | The rule needs a deck statement that is missing. |
| `the layer it names holds no geometry` | The rule measures something that does not exist on an empty layer, such as a density window. |
| `an earlier stage of the deck found errors; fix those first` | The deck is staged, and an earlier stage failed. |

A rule is `refused` when the layout holds something the check cannot measure exactly, such as a
45° edge on a check that measures only horizontal and vertical edges. A run with no rules at all
prints `none recorded — nothing was checked` under `rules:`.

### Violations

The count, then one line per violation, sorted by rule (in the order above), then by layer, then
by y and x:

```text
  <rule> <severity> layer <layer> at (<x> nm, <y> nm) measured <value> against limit <value> on shape <a>
```

| Field | Meaning |
|---|---|
| `<rule>` | The rule id. |
| `<severity>` | `error`, or `warning` for a rule the deck marks `warning`. |
| `layer <layer>` | The deck layer the rule measured, by its name in the deck. A row with no layer leaves this field out. |
| `at (<x> nm, <y> nm)` | A point on the offending shape, in nanometres from the layout's origin. Where the rule measures a gap, the point is midway across it. |
| `measured <value>` | What the rule measured, with its unit. |
| `against limit <value>` | The limit from the deck, in the same unit. |
| `on shape <a>` | The offending shape: its number among the shapes of the row's layer, counted from 0 (see [Shape numbers](#shape-numbers)). A row with no shape leaves this field out. |
| `and shape <b>` | The second shape, for a rule that measures between two. |
| `on <layer> shape <a> and <layer> shape <b>` | The same, when a shape is not on the row's layer or the row names no layer: every shape then names its own. |
| `loaded most by <instance> <terminal>` | With `--currents`: the simulated device terminal whose current loads the place most. |
| `fix <value>` | A hint, for the rules that give one: for an antenna violation, the protection diode area that would fix it. |

Values carry these units:

| Unit | Quantity |
|---|---|
| `nm` | Length. |
| `nm^2` | Area. |
| `mV` | Voltage. |
| `uA` | Current. |
| `ohm` | Resistance. |
| None | A count or a ratio. |

#### Shape numbers

A shape is its layer and its number within that layer, counted from 0. The same layer and number
in two rows is the same shape. Drawn shapes count in the order the layout gives them, derived ones
in the order the deck's expression makes them. Shapes or layers added elsewhere in the layout or
the deck do not move a shape's number; shapes added to its own layer can. In a
[system report](../how-to/check-a-system.md) the layer is `<die>.<layer>`.

Earlier versions counted all layers in one run of numbers, so a number moved whenever a layer
before it gained a shape. A `--checkpoint` directory written by such a version is refused by its
format, and an `--incremental` one is still read.

#### A difference LVS found

An LVS row says in words what differs. It has a place and a shape when the layout has an end of the
difference, a device or a net, and neither when only the reference does:

```text
  lvs.parameter_mismatch error layer pgate at (7425 nm, 500 nm) on shape 1: w is 1e-6 on layout pmos, 2e-6 on reference X1.M1 (pmos)
  lvs.terminal_mismatch error layer ngate at (17575 nm, 900 nm) on shape 2: the source of layout nmos is on net n2, of reference X2.M0 (nmos) on net n0
  lvs.unpaired_device error: reference X1.M2 (nmos_hvt) has no partner
```

A layout device has no name, so the row calls it by its model and its place says which it is. A
reference device goes by the placements it lies in and its card, `X1.X2.M0`. A device that stands
for several merged ones is named and placed by the first and says how many more there are. In a
comparison made cell by cell the row is one per cell: it lies in the cell's first placement, and
`in cell <cell>` says where its names count.

Of one kind, the same rule, models and parameter or terminal, the text report lists 20 rows. The lines
after the violations count the rest and place the first of those; the JSON report has every row:

```text
rows left out here, all in the JSON report: 66356
  lvs.unpaired_device: 66016 more, layout nmos, the first at (3425 nm, 900 nm)
  lvs.unpaired_net: 340 more, reference nets
```

### Waived

`waived: <n>`, then the waived violations in the same form as above. A waived violation does not
count towards `found`, the summary or the exit code. [Waive a violation](../how-to/waive.md)
shows one.

### Thermal map

`thermal map <rule>: <n> wires`, then one line per supply wire of the converged `thermal_map` map
(ERC-E15): its layer, its two end points, its current and its temperature, the first point and the
temperature exactly those a finding of the wire prints.

```text
thermal map TH.map: 2 wires
  met1 (10000 nm, 500 nm) to (12000 nm, 500 nm) 2000 uA 360.12 K
```

`--thermal-map <file>` writes the map's cells beside the report; the
[ERC-E15 entry](erc/electromigration.md#erc-e15-chip-thermal-map-and-electro-thermal-co-solve) gives
its format.

### Dynamic IR drop

`dynamic ir drop <rule>: <n> loads, <m> feeds`, then one line per load of the first `dynamic_ir_drop`
row that walked an RLC circuit (ERC-E11): the instance of `--currents` it belongs to (`-` for a load
node the currents do not name), where its worst drop is, the drop and when; then one line per feed:
where it is, its peak current and when, its steepest di/dt and when. The example is
tests/gpurify/erc_dynamic.zig's rail with its VCD dump.

```text
dynamic ir drop dyn: 3 loads, 1 feeds
  load xdut.r12 at (12000 nm, 500 nm) 30.75 mV at 350 ps
  load xdut.r14 at (14000 nm, 500 nm) 61.25 mV at 350 ps
  load xdut.r18 at (18000 nm, 500 nm) 61.5 mV at 350 ps
  feed at (10000 nm, 500 nm) 123000 uA at 350 ps, 2400 uA/ps at 300.78125 ps
```

`--dynamic-waves <file>` writes the drops at each supply net's worst node, step by step; the
[ERC-E11 entry](erc/electromigration.md#erc-e11-dynamic-vectorless-ir-drop) gives its format.

### LVS merges

`lvs merges:` counts what LVS reduced before it compared, one line per side and kind of merge:

```text
lvs merges:
  layout parallel: 40 devices in 12 groups, each one device
  reference parallel: 24 devices in 8 groups, each one device
```

`--lvs-report` lists every group with its model and devices.

### Summary

```text
summary:
  drc: <status>
  erc: <status>
  lvs: <status>
  pex: <status>
  area: findings that touch (<x0>, <y0>)-(<x1>, <y1>) um
  <n> violations outside the area, not listed; every rule ran on the whole layout
  <n> rules skipped
  <n> rules not selected
  <n> rules clean
  <n> violations: <e> errors, <w> warnings
```

| Field | Meaning |
|---|---|
| `<status>` | `ran`; `not selected`; `skipped, <reason>` when the check's input is missing; `refused, <reason>` when its input is outside what it decides exactly. |
| `area` | Only with `--area`: the window the findings were filtered to ([Selecting an area](cli.md#selecting-an-area)). |
| `violations outside the area` | Only with `--area`: the violations the rules found outside the window. The rules ran on the whole layout, and their `rules:` lines count these too, so a rule with findings only outside the window is not clean. |
| `rules skipped` | Rules that did not run, skipped and refused together. |
| `rules not selected` | Only when `--rule`, `--skip-rule`, a [recipe](deck/recipes.md), `--early-rules` or `--early-budget` left some out: the deck rules the run was not asked to check. They are neither skipped nor clean, and do not fail the run. |
| `rules clean` | Rules that ran and found no violation. |
| `violations` | Every violation not waived (with `--area`, those in the window), split into errors and warnings. |

The run passes, and exits 0, only when no selected check is skipped or refused, `rules skipped`
is 0, and `errors` is 0.

### Report lines

A deck's `report` statements add lines after the summary. None of them passes or fails anything,
and none appears in the JSON report.

| Statement | Line |
|---|---|
| `report cluster <len>` | `cluster <rule> <n> violations within (<x>, <y>)-(<x>, <y>) um`, one per cluster of one rule's violations, largest first. |
| `report p2p "<net>" at [...]` | `p2p <net> (<x>, <y>) um to (<x>, <y>) um: <r> ohm`, one per pair of points, after a PEX run. |
| `report coupling "<a>" "<b>"` | `coupling <a> <b>: <c> fF`, after a PEX run. |

## JSON report

One JSON object on one line, with these keys in this order. Here is the same run as above,
indented for reading and cut to one violation and one rule:

```json
{
  "header": {
    "tool_version": "0.1.0",
    "deck_path": "sky130",
    "layout_path": "diffpair_bad.gds",
    "timestamp": null
  },
  "violations": [
    {
      "rule": "licon.15",
      "layer": 113,
      "layer_name": "poly_licon",
      "severity": "error",
      "at": { "unit": "nm", "x": 1250.000000, "y": 2950.000000 },
      "measured": { "kind": "length", "unit": "nm", "value": 0.000000 },
      "limit": { "kind": "length", "unit": "nm", "value": 100.000000 },
      "shapes": [{ "layer": "poly_licon", "number": 0 }, null]
    }
  ],
  "runs": [
    { "rule": "licon.15", "domain": "drc", "outcome": "ran", "examined": 2, "violations": 2 }
  ],
  "summary": {
    "drc": { "status": "ran" },
    "erc": { "status": "not_selected" },
    "lvs": { "status": "not_selected" },
    "pex": { "status": "not_selected" },
    "rules_skipped": 0,
    "rules_clean": 263,
    "violations": 4,
    "errors": 4,
    "warnings": 0
  }
}
```

| Key | Content |
|---|---|
| `header` | `tool_version`; `deck_path` and `layout_path` as given on the command line; `timestamp`, always `null` so that the bytes depend only on the inputs. |
| `violations` | One object per violation, in the text report's order. |
| `waived` | The waived violations, in the same form. Present only when there are any. |
| `runs` | One object per rule, in the text report's order. A `floating_gate` rule that took gate nets as ports by their label alone ([ERC-G1](erc/classic.md#erc-g1-floating-gate)) has `ports`: `{"count", "names"}`, at most 64 names. |
| `thermal` | The thermal map's wires: `{"rule", "wires": [{"layer", "from", "to", "current", "temperature"}]}`, points in nm, `current` in uA, `temperature` in K. Present only when a `thermal_map` row converged. |
| `dynamic` | The dynamic IR drop tables: `{"rule", "loads": [{"instance", "at", "drop", "time"}], "feeds": [{"at", "current", "current_time", "slew", "slew_time"}]}`, points in nm, `drop` in mV, currents in uA, `slew` in uA/ps, times in ps; `instance` null for a load the currents do not name. Present only when a `dynamic_ir_drop` row walked an RLC circuit. |
| `pex_notes`, `lvs_notes` | The `pex note:` and `lvs note:` lines of the text report, each as a string. Present only with a note. |
| `summary` | The text report's summary: each check's status, then the rule and violation counts. |

A violation object:

| Key | Content |
|---|---|
| `rule` | The rule id. |
| `layer` | The layer's number in the deck's layer table, the `id` that [`gpurify deck`](../how-to/dump-a-deck.md) gives it. Use `layer_name`; the number is kept for older readers. |
| `layer_name` | The deck layer's name, as the text report prints it. `null` for a row with no layer, such as a difference the reference alone has. |
| `severity` | `"error"` or `"warning"`. |
| `at` | `{"unit": "nm", "x": ..., "y": ...}`, the point, as in the text report. |
| `measured`, `limit` | `{"kind": ..., "unit": ..., "value": ...}`. `kind` is `length`, `area`, `count`, `ratio`, `voltage`, `current` or `resistance`; `unit` is `nm`, `nm^2`, `mV`, `uA`, `ohm`, or `""` for a count or ratio. |
| `shapes` | `[a, b]`, the two shapes, each `{"layer": <name>, "number": <n>}`: its layer's name and its number within that layer ([Shape numbers](#shape-numbers)). `b` is `null` for a rule that measures one shape, and both are for a row with no shape. |
| `net`, `device`, `die` | The net, device or die a row with no shape is about, by name: a netlist-only ERC row's net or device; on a [system run](../how-to/check-a-system.md), an LVS row's device or net, which begins with its die's name, and a `system.die_mismatch` row's die. Present only on such a row; the text report prints it after the shapes, as `net <name>`, `device <name>` or `die <name>`. |
| `label`, `label_layer`, `cell` | On an `lvs.unplaced_label` row, the text that lies on no shape and the cell that draws it (absent for a DEF's or a LEF's label); the text report prints them as `label <text> in cell <cell>`. On a [system run](../how-to/check-a-system.md) the text begins with its die's name and `label_layer` names the layer in that die's deck. |
| `labels` | `[a, b]`, the two labels a short joins. Present only on a row about such a short (`lvs.net_seed_conflict`, `lvs.short_path`). |
| `box` | On an LVS difference: `{"unit": "nm", "x0": ..., "y0": ..., "x1": ..., "y1": ...}`, the extent of the layout's device or of one shape of its net. `null` when only the reference has the device or net. |
| `terminal`, `parameter` | On an LVS difference: the terminal on another net, or the parameter that differs, whose values are `measured` (the layout's) and `limit` (the reference's). `"measured_by_layout": false` follows a parameter the layout does not measure. |
| `layout`, `reference` | On an LVS difference: each side's end, present when that side has one, with those of these keys that apply: `device`, the reference's card with its placement path; `placement`, that path alone; `model`; `cell`, in a comparison made cell by cell; `merged`, how many more devices it stands for; `net`, `null` for a net with no name. |
| `fix` | The fix hint, in the form of `measured`. Present only when the rule gives one. |
| `load` | `{"instance": ..., "terminal": ...}`, the terminal that loads the place most. Present only with `--currents`. |
| `properties` | `{"<name>": {"kind": ..., "unit": ..., "value": ...}, ...}`, the named values a `measure` rule attaches to its finding (see [Measure rules](deck/measure.md#properties)), in the order the rule names them, each in the form of `measured`. Present only on a finding of a rule that names properties. The text report does not print them yet. |

A run object has `rule`, `domain`, `outcome`, `examined` and `violations`. `domain` is the check
the rule belongs to: `"drc"`, `"erc"`, `"lvs"` or `"pex"`. `outcome` is `"ran"`, `"refused"`, or
`"skipped:<reason>"`, where the reason is `no_design_intent`, `not_in_deck`, `empty_layer` or
`earlier_stage`, or `"not_selected"` for a rule `--rule`, `--skip-rule` or a
[recipe](deck/recipes.md) left out (in the text report, `not selected`), `"not_selected:early"` for
one `--early-rules` left out (`not selected (early)`), or `"not_reached:budget"` for one
`--early-budget` left out (`not reached (budget)`). A refused rule that can say
why has `why` between `outcome` and `examined`, as the text report's parentheses.

The summary object has `drc`, `erc`, `lvs` and `pex`, each `{"status": ...}` with `status` one of
`"ran"`, `"not_selected"`, `"skipped"` or `"refused"`; a skipped or refused check adds `"why"`, the
reason the text report prints after the comma. Then come `area_um` (`[x0, y0, x1, y1]`) and
`violations_outside_area`, both only with `--area`, then `rules_skipped`, `rules_not_selected` (only when it is not 0), `rules_clean`,
`violations`, `errors` and `warnings`, the text summary's counts.

Numbers with a fraction have six decimals. A value JSON cannot hold (not a number, or infinite) is
refused before anything is written.

> [!WARNING]
> A whole check skipped or refused, as LVS is under `all` without a reference, has no run object:
> only its `summary` status says so. An empty `violations` list is not a pass. Read the exit code,
> or `summary`, for the verdict.
