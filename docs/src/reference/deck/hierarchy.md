# Hierarchy controls

A `hierarchy` line says how the checks are to read the layout's cell hierarchy: flattened, or cell
by cell, and which cells to leave out or keep only at their boundary.

```text
hierarchy flat | hierarchical
hierarchy rule <rule id> flat | hierarchical
hierarchy cell "<cell pattern>" flat | black_box | gray_box
```

```text
hierarchy hierarchical
hierarchy rule M1.DEN flat
hierarchy cell "sram_*" black_box
```

## What each control states

- **`hierarchy flat`** checks every rule over the flattened layout. **`hierarchy hierarchical`**
  checks each cell once and reuses the result at each placement.
- **`hierarchy rule`** sets the mode of one rule, over the deck's mode.
- **`hierarchy cell`** sets how the cells whose names match the pattern are read. `flat` flattens
  them into their parent. `black_box` leaves out their own shapes. `gray_box` keeps only what lies
  near the cell's edge, where its shapes meet the parent's.

A cell pattern matches whole cell names, `*` any run of characters and `?` one, case included;
`[`, `]`, `{`, `}`, `\` and `"` are refused, as in [`lvs blackbox`](lvs-controls.md#black-boxes).
Each control is stated once: the deck's mode once, each rule once, each pattern once. A rule control
may come before its rule.

## What a run does with them

The whole-run mode is honoured, for DRC and ERC alike. `hierarchy hierarchical` runs them as
`--hierarchy hierarchical` does, and `hierarchy flat` as `--hierarchy flat`. When the command line
and the deck disagree, the command line wins: `--hierarchy` given on the command line sets the mode,
and the deck's line sets it only when the option is left out. With neither, both run flat. Either
way the report is the flat report, byte for byte; see
[DRC-123](../drc/infrastructure.md#drc-123-hierarchical-processing) and
[ERC-I1](../erc/hierarchy.md#erc-i1-hierarchical-erc).

The per-rule and per-cell controls are not yet joined to the engine. A deck with a `hierarchy rule
... hierarchical` line, or a `hierarchy cell` line that is not `flat`, loads, but a run refuses every
check it selects, with the reason, rather than check flat and ignore the control:

```text
  drc: refused, the deck states `hierarchy cell "sram_*" black_box`; this build chooses flat or hierarchical for the whole run only, so it refuses the deck's checks rather than ignore the control
```

The run fails. A per-rule or per-cell `flat` line runs as it would without it. `gpurify deck`
refuses a deck that holds any `hierarchy` line, since the JSON dump has no place for one yet.

> [!WARNING]
> A deck written for per-cell black or gray boxes does not run here by dropping its `hierarchy`
> lines silently. Remove the lines yourself to check it flat.

## Errors

| Code | Meaning | Where it points |
|---|---|---|
| E3301 | `hierarchy rule` names no rule of the deck | The rule id |
| E3302 | The same control is stated twice | The second statement (the deck's mode), the rule id or the pattern |
| E3303 | Anything else: an unknown word after `hierarchy`, an unknown mode or treatment, a missing rule id, a pattern not in quotes, empty, or with a refused character | The word or pattern that is wrong |
