# Device property programs

A property program computes a device's properties from its geometry, in the deck. Each property
is a name and an expression over the device's areas, perimeters, shared edges and shape counts.
Write one when a model wants a property no recogniser measures, or measures it another way than
the recogniser does. A property reaches the extracted netlist and the LVS comparison exactly as a
measured one does.

```text
properties <macro>(<layer parameter>, ...) (<property> = <expression>, ...)
device <kind> <marker> model "<model>" terminals [...] [...] properties <macro>(<layer>, ...)
device <kind> <marker> model "<model>" terminals [...] [...] properties (<property> = <expression>, ...)
```

```text
properties junction(diffusion) (
    as = area(source) / shared(source),
    ps = perimeter(source) / shared(source),
    sab = shared_edge(seed, diffusion))
device mos nfet model "nfet" terminals [poly, nsd, nsd] properties junction(nsd)
device mos pfet model "pfet" terminals [poly, psd, psd] properties junction(psd)
```

A `properties` statement defines a macro: a program with layer parameters, which any number of
`device` lines call with their own layers. A `device` line may instead write its program in place.
A line takes at most one program.

## Places

Every geometry function reads places of the device.

| Place | What it is |
|---|---|
| `seed` | The marker shape: the device itself. |
| `gate`, `source`, `drain`, `bulk` | A transistor's terminal at that position of its `terminals` list. |
| `base`, `emitter`, `collector`, `bulk` | A bipolar's. A resistor's or capacitor's third terminal is its `bulk`. |
| `pin1`, `pin2`, ... | The terminal at that position, any kind. |
| A layer, or a macro's parameter | That layer's shapes that share a point with the marker, touching pieces one figure. The layer must be one the device reads: its marker, a terminal or its `fins` layer. The marker's own layer names the seed. |

A terminal place is its shape when that shape is one polygon no other of its layer touches, as for
the measured `as` and `ad`. A terminal drawn in pieces is absent: see below. A terminal name wins
over a layer of the same name.

## Functions

| Function | Value |
|---|---|
| `area(p)` | The area of place `p`, holes out. |
| `perimeter(p)` | The length of every ring of `p`, holes included. |
| `shared_edge(p, q)` | The length of boundary `p` and `q` share with material on opposite sides, as a gate shares its edge with a diffusion. |
| `count(L)` | How many shapes of layer `L` share a point with the marker, touching pieces one. On a `fins` layer this is the recogniser's `nfin`. |
| `shared(t)` | How many transistors take terminal `t` as their source or drain. `t` is a transistor's `source` or `drain`. |
| `width(seed)`, `length(seed)` | The device's `w` and `l` as its recogniser measures them. |

Expressions are those of [measure rules](measure.md): numbers with units, arithmetic, `min`, `max`,
`abs`, `sqrt`, comparisons and `if c then a else b`. A program's names are its own properties, in
any order: `x = 2 * y, y = area(seed)` is one program.

## Values

- A property is a length, an area or a count. A condition, or a bare number that is no count, is
  refused.
- A property named as a measured one (`w`, `l`, `area`, `perim`, `nf`, `nfin`, `as`, `ad`, `ps`,
  `pd`, `ae`, `pe`, `ne`, `ab`, `pb`, `ac`, `pc`, `asej`, `adej`, `psej`, `pdej`) replaces the
  device's own in place, and must have its dimension. A spiral's `nturns`, `nsides`, `dout`, `din`
  and `s` are not replaced.
- Any other name is a new property, written on the netlist card and compared by LVS under that
  name.
- A property that reads an absent place (a terminal drawn in pieces, a missing `w`) is absent for
  that device, even through a branch `if` does not take. One that replaces a measured property then
  drops it.
- A value that is not finite, or a count that is not whole and non-negative, is absent.
- A division of two whole numbers is kept exactly, as the measured `as` is: `area(source) /
  shared(source)` is the source area shared over its transistors. Any other value that is no
  whole number is kept to 2^-31 of a grid unit.

## Errors

| Code | Meaning |
|---|---|
| E3901 | A place the device does not read: a layer not its marker, terminals or fins, a terminal it has not. |
| E3902 | Properties that refer to each other in a cycle. |
| E3903 | A division by a constant zero. |
| E3904 | An unknown macro, or the wrong number of layers for it. |
| E3905 | A property or macro given twice, a parameter named as a place, `properties` twice on a line, or a program past its bounds (32 properties, 8 parameters, 64 geometry functions). |
| E3906 | A function given the wrong kind of place: `count` a non-layer, `shared` a terminal that is no transistor's source or drain, `width` or `length` anything but `seed`. |
| E3907 | A property that is a condition or a bare number, or a measured property's name on another dimension. |

An unknown function or the wrong number of places is E3106, an unknown name E3101, as in measure
rules. Each error names the line it is written on.

## Limits

- A deck with a program does not print back as text yet.
- A program's own properties named `w`, `l`, `area` or `perim` replace the measured ones, which
  LVS's `r` and `c` follow; a new name feeds neither.
- The catalog entry is [LVS-084](../lvs/devices.md#lvs-084-device-property-programs).
