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
- **`require`** is one comparison. Each item for which it is false is a violation. Its measured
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
| E3105 | A unit the language does not read (only lengths, areas, bare numbers and `%`) |
| E3106 | An unknown function, or the wrong number of arguments |
| E3107 | `require` is not one comparison |
| E3108 | An unknown source, the wrong number of layers, or an unknown modifier or parameter |
| E3109 | A column the source cannot measure as stated (`run` without `manhattan` or over two layers, `area` or `perimeter` of `layer` without `manhattan`) |
| E3110 | A part missing (`require`, `within` on `pairs`, `window` or `step` on `windows`), given twice, or unknown; a property named twice, or more than eight |
| E3111 | A quantity past what the language carries: a number of 2^53 or more, more than four lengths multiplied, `sqrt` of an odd power, or a `require` side or a property beyond an area |
| E3112 | Expressions nested more than 64 deep, or more than 65536 nodes in a deck |

## Built-in checks in the language

Ten built-in checks are measure rules too. Written as below, each gives the same report, byte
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

The other built-in DRC checks need a source or column the language does not have yet. Among them:
widths of one shape (`width`, `notch`), pairs of facing edges and end-of-line runs, corners,
enclosure and extension between layers, two-layer and banded densities, and nets.
tests/gpurify/measure.zig names each check with what it lacks.

## Limits

- `gpurify deck` refuses a deck holding a `measure` rule: the JSON dump has no place for one yet.
- ERC rules cannot be written as measure rules.
