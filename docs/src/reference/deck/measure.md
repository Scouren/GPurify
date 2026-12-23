# Measure rules

A `measure` rule states a check as an expression over measured values. It picks the items of a
source, such as each shape of a layer, measures them, keeps those a `where` condition holds for,
and reports each kept item for which its `require` comparison is false. Use one when a limit is a
formula rather than one number, or when no built-in check states the rule.

```text
rule <id> [warning] measure(<source>(<layers>[, manhattan][; <parameter>: <length>, ...]),
    [where: <condition>,] require: <comparison>[, message: "<text>"]
    [, property: <name> = <expression>, ...])
```

```text
rule M1.ASPECT measure(figures(met1, manhattan),
    require: max(width, height) / min(width, height) <= 3,
    message: "met1 shape longer than three times its width")
```

## Sources

A source names what one item is. Each item gives the columns of its source, which the expressions
read by name.

| Source | Layers | One item | Columns |
|---|---|---|---|
| `figures(L)` | One | Each shape of `L`, after touching pieces merge | `area` (the shape's area, holes excluded), `holes` (how many holes it has), `width` and `height` (its bounding box along x and along y) |
| `figures(A, B)` | Two | Each shape of `A`, after touching pieces merge | The columns of `figures(A)`, and `covered` (the area `B` covers inside the shape: overlapping shapes of `B` count once, the part of `B` outside the shape or in one of its holes does not count, and a shape of `B` over two shapes of `A` counts in each for its part there) |
| `holes(L)` | One | Each hole in a shape of `L` | `area` (the hole's area) |
| `pairs(L; within: d)` | One | Each two different shapes of `L` closer than `d` | `space` (the least distance between them), and with `manhattan`, `run` (the longest parallel run of their facing edges at most `d` apart) |
| `pairs(A, B; within: d)` | Two | Each shape of `A` and shape of `B` closer than `d`, overlapping pairs included | `space`, 0 where they touch or overlap |
| `edges(L)` | One | Each straight run of the boundary of a shape of `L`, after touching pieces merge, holes included | `length` (exact along an axis; at any other angle the square root of its squared length) |
| `windows(L; window: w, step: s)` | One | Each `w` by `w` window swept over the die from its lower left corner in steps of `s` (a window hanging past the die counts the outside as empty) | `area` (the area of `L` inside the window and the die), `density` (that area over `w` times `w`) |
| `layer(L)` | One | The whole layer, one item | `figures` (how many shapes after touching pieces merge), and with `manhattan`, `area` (the area it covers, holes excluded) and `perimeter` (its boundary length, holes included) |

- `manhattan` limits the source to layers whose edges are all horizontal or vertical. A layer with
  any other edge refuses the rule. `run` exists only on a `manhattan` source over one layer, and
  `area` and `perimeter` of `layer` only on a `manhattan` one.
- `within` is required on `pairs` and allowed nowhere else. Pairs farther apart than `within` are
  not items: write `within` equal to the spacing the rule requires.
- `window` and `step` are both required on `windows` and allowed nowhere else. The die is the
  extent of every drawn layer; a boundary layer cannot be named yet.
- `covered` is exact where the edges of both layers are horizontal or vertical. With any other edge it
  is the area of the shapes of `A and B` inside the shape of `A`, rounded down: where two edges
  cross between grid points, the crossing moves to the grid as it does in `A and B`.
- Shapes that touch, even only at a corner, are one shape after merging: two squares meeting at a
  corner are one of `layer`'s `figures`.
- **Examined.** A rule counts each item its `where` holds for as examined, except `layer`, whose
  one item counts as many as the layer has figures. When nothing at all is drawn, a rule over
  `windows` or `layer` is `skipped`.
- A layer is any layer of the deck, drawn or derived, or a layer expression such as `met1 and met2`.

## Expressions

| Form | Meaning |
|---|---|
| `140nm`, `0.04um2`, `3`, `50%` | A length, an area, a bare number, a fraction (`50%` is 0.5) |
| `area`, `space`, ... | A column of the source |
| `a + b`, `a - b`, `a * b`, `a / b`, `-a` | Arithmetic |
| `min(a, b, ...)`, `max(a, b, ...)`, `abs(a)`, `sqrt(a)` | Functions; `min` and `max` take two or more |
| `if c then a else b` | `a` where `c` holds, `b` elsewhere |
| `a < b`, `<=`, `>`, `>=`, `==`, `!=` | Comparisons, which make a condition |
| `not c`, `c and d`, `c or d` | Conditions combined |

Products bind tighter than sums, sums tighter than comparisons, then `not`, `and` and `or`. Write
parentheses to say otherwise: `(if holes == 0 then area else 0nm2) <= 2.25um2`. Write blanks round
`/`, since `100nm/2` reads as a number with the unit `nm/2`.

Every value carries its dimension: a bare number, a length or an area (a length times a length).
`width * height` is an area and `sqrt(area)` a length. Both sides of `+`, `-`, a comparison, `min`,
`max` and `if` must have the same dimension, so `area >= 100nm` is an error at deck load, not a
wrong answer at run time. A value of more than four lengths multiplied, and a `require` side
beyond an area, are refused. `holes` is a count: compare it with a whole number.

## Rule parts

- **`where`** (optional) is a condition. Items it is false for are not checked and not counted as
  examined.
- **`require`** is one comparison, or, over `nets` or `devices`, any condition. Each item for
  which it is false is a violation; a bare condition measures 0 against a limit of 1. Its measured
  value is the left side and its limit the right side: lengths and areas round down, and the limit
  rounds up for `>=` and `>`.
- **`message`** (optional) is text kept with the rule.
- **`warning`** after the id makes each violation a warning, as for any rule.
- **`property`** (optional) names values to carry with each violation: `property: w = width,
  ratio = width / height`. Each is a number (a length, an area or a bare number), each name once,
  at most eight. See [Properties](#properties).

A violation is reported at the shape's centre for `figures` (a point inside it), at the centre of
the hole's bounding box for `holes`, at the closest point between the two shapes for `pairs`, at
the run's midpoint for `edges`, at the window's centre for `windows`, and at the die's centre for
`layer`. It names the lowest drawn shape under the figure, the window (or else the layer's lowest
shape) or, for `layer`, the layer's first shape.

## Properties

A rule's properties are worked out for every item it checks and kept with each violation it
reports. The JSON report writes them under the violation's `properties` key, by name, each as a
measured value is written: a length or an area in nm and nm^2 (rounded down to the grid), a whole
count as a count, anything else as a ratio.

```text
rule M1.SMALL measure(figures(met1), require: area >= 0.04um2,
    property: w = width, h = height, ratio = width / height)
```

A property belongs to a violation, not to a shape: a later rule cannot read the properties an
earlier rule found. A property that is not finite, or reaches 2^53, on any item refuses the rule,
as a compared value does. The text report and the KLayout results database do not carry
properties yet.

## Exact or refused

A `measure` rule computes in double precision, which is exact for whole values under 2^53. A rule
whose compared value is not finite (a division by zero, the square root of a negative number) or
reaches 2^53 is `refused`, never clean. This holds even where the value sits in the branch of an
`if` that is not taken. A `within` or a `window` of 2^25 grid units or more, a slanted edge whose
squared length reaches 2^50, a layer area that reaches 2^53, a `manhattan` source on a layer with
other edges, and a derived layer that was not computed refuse the rule too.

## Errors

Each error in a `measure` rule names its code, line and column:

| Code | Meaning |
|---|---|
| E3101 | A name that is no column of the source and no `let` binding |
| E3102 | The two sides have different dimensions |
| E3103 | A number where a condition is needed (`where`, `not`, `and`, `or`, `if`) |
| E3104 | A condition where a number is needed, a property among them |
| E3105 | A unit the language does not read (only lengths, areas, bare numbers and `%`, and `V` and `mV` over `nets` or `devices`) |
| E3106 | An unknown function, or the wrong number of arguments |
| E3107 | `require` is not one comparison (or, over `nets` or `devices`, not a condition) |
| E3108 | An unknown source, the wrong number of layers, or an unknown modifier or parameter; `devices` with no model, or a model not in quotes |
| E3109 | A column the source cannot measure as stated (`run` without `manhattan` or over two layers, `covered` over one, `area` or `perimeter` of `layer` without `manhattan`) |
| E3110 | A part missing (`require`, `within` on `pairs`, `window` or `step` on `windows`), given twice, or unknown; a property named twice, or more than eight |
| E3111 | A quantity past what the language carries: a number of 2^53 or more, more than four lengths multiplied, `sqrt` of an odd power, or a `require` side or a property beyond an area |
| E3112 | Expressions nested more than 64 deep, or more than 65536 nodes in a deck |

## Built-in checks in the language

Eleven built-in checks are measure rules too. Written as below, each gives the same report, byte
for byte, as the built-in rule on every DRC fixture (tests/gpurify/measure.zig):

| Built-in | As a measure rule |
|---|---|
| `area(L) >= a` | `measure(figures(L), require: area >= a)` |
| `hole_area(L) >= a` | `measure(holes(L), require: area >= a)` |
| `cheesing(L) <= a` | `measure(figures(L, manhattan), require: (if holes == 0 then area else 0nm2) <= a)` |
| `aspect_ratio(L) <= r` | `measure(figures(L, manhattan), require: max(width, height) / min(width, height) <= r)` |
| `space(L) >= s` | `measure(pairs(L; within: s), require: space >= s)` |
| `space(A, B) >= s` | `measure(pairs(A, B; within: s), require: space >= s)` |
| `prl_space(L; prl: p) >= s` | `measure(pairs(L, manhattan; within: s), where: run >= p, require: space >= s)` |
| `edge_length(L) >= l` | `measure(edges(L), require: length >= l)` |
| `density(L; window: w, step: s) >= d` (or `<=`) | `measure(windows(L; window: w, step: s), require: density >= d)` |
| `total_area(L) <= a` | `measure(layer(L, manhattan), require: area <= a)` |
| `region_density(L, R) <= r` (or `>=`) | `measure(figures(R, L, manhattan), require: covered / area <= r)` |

The other built-in DRC checks need a source or column the language does not have yet. Among them:
widths of one shape (`width`, `notch`), pairs of facing edges and end-of-line runs, corners,
enclosure and extension between layers, densities balanced over two layers or banded, and nets.
tests/gpurify/measure.zig names each check with what it lacks.

## ERC rules

Two more sources select the items of the extracted netlist (report E01). They run with the ERC
check, after its built-in rows, and read no layers.

| Source | One item | Columns |
|---|---|---|
| `nets` | Each net | `gates`, `sources`, `drains`, `bulks`, `bases`, `emitters`, `collectors`, `pins` (terminals of that role on the net), `terminals` (every terminal), `devices` (distinct devices); `port` (the net carries a label), `supply`, `ground` (the intent declares it a power or a ground supply), `power_path`, `ground_path` (a path through channels, resistors, inductors and diodes reaches a power or a ground supply); `vmax`, `vmin` (the voltage range the supplies propagate onto it) |
| `devices("m", ...)` | Each device of a listed model | `gate_supply`, `gate_ground`, `source_supply`, `source_ground`, `drain_supply`, `drain_ground`, `bulk_supply`, `bulk_ground` (that terminal is on a power or a ground supply); `power_terminals`, `ground_terminals` (how many of its terminals are); `gate_vmax`, `gate_vmin`, `bulk_vmax`, `bulk_vmin` (that terminal's net's range); `channel_vmax`, `channel_vmin` (the extremes over its source and drain) |

A voltage is written `1.8V` or `1800mV`, and only in a rule over `nets` or `devices`. A voltage
adds to a voltage, scales by a bare number, and divides by a voltage to a bare number.

```text
rule fg measure(nets, where: gates > 0 and not port, require: terminals > gates)
rule tie measure(nets, where: supply or ground, require: gates == 0)
rule well measure(devices("nfet", "pfet"), require: bulk_supply or bulk_ground)
rule short measure(devices("rpoly"), require: not (power_terminals > 0 and ground_terminals > 0))
rule hv warning measure(devices("pfet"), require: channel_vmax <= bulk_vmin, property: v = channel_vmax)
```

A finding of a net sits at the net's lowest shape and one of a device at its marker; on a netlist
alone (`gpurify erc --reference`), each names its net or device instead.

- A model that no `device` statement declares refuses the deck by name.
- A rule reading a voltage examines only the items whose voltages the supplies reach. With no
  supply declared, it is refused; a rule reading `supply`, `ground`, a path or a terminal's rail
  is `skipped` (no design intent).
- A compared value or a property that is not finite or reaches 2^53 refuses the rule.

Built-in ERC rows written in the language, each held to its row on random netlists
(tests/check/erc/deck_rules/twins.zig):

| Built-in | As a measure rule |
|---|---|
| `floating_gate(; labels_are_ports: false)` | `measure(nets, where: gates > 0, require: terminals > gates)` |
| `floating_gate(; labels_are_ports: true)` | `measure(nets, where: gates > 0 and not port, require: terminals > gates)` |
| `tie_high_low()` | `measure(nets, where: supply or ground, require: gates == 0)` |
| `supply_path(; both: false, labels_are_ports: false)` | `measure(nets, where: not supply and not ground and terminals > 0, require: power_path or ground_path)` |
| `supply_path(; both: true, labels_are_ports: false)` | `measure(nets, where: not supply and not ground and terminals > 0, require: power_path and ground_path)` |
| `well_bias(; pmos: ["p"], nmos: none)` | `measure(devices("p"), require: channel_vmax <= bulk_vmin)` |
| `well_bias(; pmos: none, nmos: ["n"])` | `measure(devices("n"), require: channel_vmin >= bulk_vmax)` |

A missing well tie (`devices(...), require: bulk_supply or bulk_ground`) and a device joining two
supplies (`devices("r"), require: not (power_terminals > 0 and ground_terminals > 0)`) have no
built-in row with the same meaning: `floating_well` and `missing_tie` measure well shapes. They are
held to hand-worked netlists instead (tests/check/erc/deck_rules/hand.zig).

Not expressible, and why:

- `supply_path` with `through`, `pin_models`, `min_width` or `labels_are_ports: true`, and
  `gate_path`: a path through a chosen device kind or within a count of devices is no column.
- `multiple_drivers`, `fanout` by gate area or load, `net_type`, `combinational_loop`: counted
  drivers, weighted loads, intent net types and loops are no column.
- `gate_oxide`, `drain_source` and the other voltage rows with per-model tables: a rule has no
  table lookup by model and size.
- Every geometric ERC row (antenna, wells, ties, latch-up, ESD, electrical): a rule over nets or
  devices reads no shape.

## Limits

- `gpurify deck` refuses a deck holding a `measure` rule: the JSON dump has no place for one yet.
- An ERC measure rule cannot follow a path through a chosen device kind, count devices between
  two nets, or read geometry; see [ERC rules](#erc-rules) for what it cannot say.
