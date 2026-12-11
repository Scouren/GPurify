# Circuit patterns

A `pattern` statement describes a small circuit by its devices and how they connect: a rail
clamp, a diode string, a grounded-gate NMOS. The ESD rules `esd_stage`, `rail_clamp` and
`pattern_bounds` name patterns and look for them in the extracted netlist
([ERC-C1](../erc/esd.md#erc-c1-pad-esd-path-to-power-and-ground)).

```text
pattern <name>(<outer net>, ...) [<part>, ...]
<part>   = <kind> "<model glob>" (<net>, ...) [<bound> ...]
         | chain <lo> to <hi> (<from net>, <to net>) [<part>, ...]
<kind>   = mos | bjt | diode | resistor | capacitor | inductor | cell
<bound>  = w | l | nf | area  >= | <=  <value>
```

```text
pattern ggnmos(pad, ground) [mos "*nfet*" (ground, ground, pad) w >= 20um]

pattern rc_clamp(power, ground) [
    resistor "*" (power, t),
    capacitor "*" (t, ground),
    chain 1 to 3 (t, g) [
        mos "*" (in, power, out),
        mos "*" (in, ground, out),
    ],
    mos "*" (g, ground, power),
]
```

`pdks/patterns/esd.deck` ships four patterns to `include` or copy: `rc_clamp` above, a
`diode_string` of one to eight diodes from power to ground, `ggnmos`, and `two_stage` (diodes from
the pad to both rails, a series resistor, and a grounded-gate NMOS behind it). Their model globs are
`"*"`: narrow them to the PDK's ESD devices.

## What a pattern states

- **Parts.** Each part is a device of a kind, its model one the quoted glob matches (`*` any run of
  characters, `?` one, the whole name) among the deck's `device` rows of that kind, and its
  terminals' nets in the kind's order ([Devices](devices.md)): a `mos` lists gate, source, drain
  and optionally bulk. A MOS's source and drain, and a resistor's, capacitor's or inductor's two
  pins, match either way round; a diode's and a bipolar's do not.
- **Outer and own nets.** The nets in the parentheses after the name are outer: they may carry any
  other devices. Every other net is the pattern's own: in a match it carries exactly the pattern's
  terminals there and nothing else (a MOS bulk aside). Two pattern nets never match one net.
- **Supplies.** An outer net named `power` matches only a net the intent declares a power supply,
  `ground` only a declared ground, and `pad` is the net `esd_stage` checks.
- **Fingers.** Devices of one model on the same nets (source and drain either way) are one part:
  their widths and finger counts add up, their areas add up, and a length bound reads the least
  (`>=`) or the greatest (`<=`) length.
- **Bounds.** `w` and `l` (`mos`, `resistor`), `nf` (`mos`) and `area` (any kind) bound a part.
  Matching ignores them; `pattern_bounds` reports the parts of a match that miss one.
- **Chains.** `chain lo to hi (from, to) [...]` repeats its parts `lo` to `hi` times in series. Inside
  it, `in` is the stage's input and `out` its output: the first stage's `in` is `from`, each stage's
  `out` the next one's `in`, and the last stage's `out` is `to`. Any other net written only inside the
  chain is new in each stage. A pattern has at most one chain, written in one place, repeating 1 to 8
  times.

A pattern is connected, uses each of its nets, and expands to at most 16 parts at its longest
chain. It has at most 16 written parts, 32 nets and 8 terminals per part.

## Cost of a search

The search places one part at a time, in an order where each part after the first shares a net with
one already placed, so each step only tries the devices on that net. Devices are first grouped by
their parallel fingers, and a device is tried only if its kind and model fit the part and each own
net it would bind has the pattern's degree. With `pad`, `power` or `ground` fixed, the first part is
one on that net. A search that takes more than 2^20 steps, or finds more than 4096 matches, stops
and the rule's run is `refused`, never reported clean.

## Errors

| Code | Meaning |
|---|---|
| E3701 | A malformed pattern: an unknown kind, a terminal count the kind cannot have, a bound on a kind that has no such measure, a net that joins no part, a disconnected pattern, a bad chain, or a size past the limits above. |
| E3702 | Two patterns with one name. |

A deck with patterns does not export to other verifiers' formats: they have no such statement.
