# Waivers

A waiver excuses the violations of one rule at known places, such as an IP block's accepted
exceptions. A waiver is either geometry, a shape drawn in the layout on a layer the deck names for
the rule, or a key naming what the violation is about: its net, its device, or its two shapes.

```text
waive <rule id> <layer>
waive <rule id> net "<name pattern>"
waive <rule id> device "<name pattern>"
waive <rule id> path (<x>, <y>) (<x>, <y>)
```

```text
layer waive_m1 = gds(255, 1)
waive M1.W waive_m1
```

## What a waiver does

A violation of the rule whose reported point lies on a shape of the waiver layer, its edge
included, is waived. A waived violation:

- is listed after the others, under `waived` (the JSON report's `waived` key),
- does not count toward its rule's violations, and
- does not fail the run.

Because the waiver is a shape, a waiver drawn inside a cell waives at every placement of that cell,
however the placement is rotated or mirrored, as Calibre Auto-Waivers' waivers on their own
geometry layer do.

## Keyed waivers

A keyed waiver covers a violation of its rule by what it is about, wherever it lies:

- `net "<pattern>"`: the violation's net. On a netlist run, the net the finding names; on a layout,
  every label name of the net of either of its shapes. The pattern is a glob: `*` any run of
  characters, `?` one.
- `device "<pattern>"`: the violation's device. On a netlist run, the instance name the finding
  names; on a layout, the device whose marker is either of its shapes, by the name the extracted
  netlist gives it when no reference does (`M3`, `R0`: its family letter and layout index,
  after an `X` when the deck calls the model a
  [`subckt`](devices.md#models-that-are-subcircuits), `XM3`). The sky130, IHP SG13G2 and GF180MCU
  decks call every transistor so: a waiver that names `M3` there covers nothing, and must say `XM3`.
- `path (x, y) (x, y)`: a violation between two shapes, such as a point-to-point resistance, whose
  one shape holds one point and other shape the other, in either order, edges included.

A violation no key of that kind can name (no net, no device, one shape) is covered by none.

## Stale waivers

A waiver of a rule that ran and covered no violation is stale: the layout or the design moved and
the waiver no longer matches. The text report lists each after the violations, by its line,

```text
stale waiver: waive M1.W net "OLD*"
```

and the JSON report under `stale_waivers`. A waiver of a rule the run did not check is not judged.

## Writing a waiver file

`gpurify.waiver_keys.writeLines` writes one keyed line per violation of a run, by device when the
violation names one, else by net, each line once. The file is deck text: `include` it, and the same
run waives every violation it was written from. Left out, with a note that counts them, are a
violation that names no net or device a pattern can state, and one of a rule that no `rule` line of
the deck states, as every `lvs.` one is: a deck cannot waive those. On the command line, `--write-waivers <file>`
writes it beside the report.

## Rules for waivers

- The waiver layer is a layer of the deck, usually a drawn layer kept for waivers alone.
- A rule may have several waivers, one `waive` line each. The same rule and layer, or the same
  rule and key, twice is an error.
- The rule must be one of the deck's. A waiver for a misspelt rule would waive nothing, so the
  deck is refused instead. The `waive` line may come before or after its rule.
- Inside a `for` loop, the id may hold `{name}` like a rule id (see
  [Names, loops and switches](reuse.md#for)).

```text
error: deck bad2.deck: Malformed
  waive M1.X: no rule of the deck has that id
```

## Example

```text
grid 5nm
layer met1       = gds(10, 0)
layer via1       = gds(11, 0)
layer met2       = gds(12, 0)
layer met1_label = gds(10, 5)
layer waive_m1   = gds(255, 1)

rule M1.W  width(met1) >= 140nm
rule V1.EN enclosure(via1, met1) >= 30nm
waive M1.W waive_m1
```

The layout of the [first-deck tutorial](../../tutorials/first-deck.md), with a 200 nm square on
`gds(255, 1)` drawn over the middle of the narrow wire B:

```sh
gpurify drc two_metal_waived.gds --deck waive.deck
```

```text
rules:
  M1.W: ran, examined 2 shapes, found 0 violations
  V1.EN: ran, examined 1 shapes, found 1 violations
violations: 1
  V1.EN error layer via1 at (1875 nm, 12 nm) measured 25 nm against limit 30 nm on via1 shape 0 and met1 shape 0
waived: 1
  M1.W error layer met1 at (1000 nm, 550 nm) measured 100 nm against limit 140 nm on shape 1
...
```

The `M1.W` violation at (1000 nm, 550 nm) lies on the waiver square, so it is waived and `M1.W`
counts 0 violations. The `V1.EN` violation is not on a waiver shape and still fails the run.
