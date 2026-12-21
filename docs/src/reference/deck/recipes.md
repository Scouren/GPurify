# Recipes

A `recipe` line names a set of the deck's rules that a run can check on its own: a quick pass
over the metal rules, a nightly set, the rules one team owns.

```text
recipe <name> { <rule id or glob> ... }
```

```text
recipe metal { met1.* met2.* via1.* }
recipe quick { poly.w m1.s }
recipe esd { esd_* floating_gate }
```

## What a recipe holds

Each entry between the braces is a rule id, or a glob over rule ids: `*` matches any run of
characters and `?` one, case included. A recipe holds every rule an entry matches, each once,
in the order the rules are written in the deck, whatever order the entries are in. Entries are
separated by blanks, and the whole statement is on one line, `recipe` first on it: elsewhere
`recipe` is a name like any other, a layer or a switch.

The rules a recipe can hold are the deck's own `rule` statements, DRC, ERC, custom and `measure`
alike. A recipe may come before the rules it names, and a deck may state any number of recipes,
each name once.

## What a run does with one

A run that selects a recipe checks only its rules. Every other rule of the deck is recorded with
the outcome `not selected` (`"not_selected"` in the JSON report), examined 0, found 0, the outcome
`--rule` and `--skip-rule` give a rule they leave out. A rule that is not selected does not fail
the run, is not counted as skipped, and is counted on the summary's `rules not selected` line: the
run passes or fails on the recipe's rules alone. The rows a recipe's rules report are the rows they report in a run of
the whole deck.

Checks that are not deck rules (the DEF integration checks, LVS and PEX) run as selected,
whatever the recipe. In a staged deck every rule runs and the stages apply as in a run of the
whole deck; the rules outside the recipe are then withdrawn. A recipe's rule of a later stage is
held back exactly when a run of the whole deck holds it back.

A run that names a recipe the deck does not state refuses every check it selects, with error
E3404, rather than check every rule or none:

```text
  drc: refused, E3404: the deck states no recipe `nightly`
```

`gpurify drc`, `erc` and `all` select one with `--recipe <name>`; `--rule` and `--skip-rule`
narrow its rules, and a `--rule` the recipe does not hold is refused (see
[Selecting rules](../cli.md#selecting-rules)). The library selects one with `RunOptions.recipe`,
which joins the rules outside it to `RunOptions.deselected`. The deck dump (`gpurify deck`) lists each recipe under `recipes`, its name and the rule ids it
holds, in deck order.

## Shipped presets

The shipped decks state recipes for the supply grid and ESD checks, so a run of those alone,
or a [floorplan-stage run](../run-features.md#flow-017-what-if-and-floorplan-stage-runs), needs
no rule list. Each holds rules the deck already states, with the limits and sources of those
rules; a preset adds no number of its own.

| Deck | `grid` | `esd` |
|---|---|---|
| `sky130` | `EM.*` (the per-layer current density rows), `ir_drop` | `esd.pad`, `vgs.esd_nfet` |
| `gf180mcu` | `EM.*` (tables 14.3 and 14.4), `ir_drop` | `ESD.*`: the ESD marker rows and `ESD.clamp_path` |
| `ihp_sg13g2` | `EM.*` (the per-metal rows), `ir_drop` | `ESD.pad` |
| `asap7` | `ir_drop`: the manual states no current limit | none: the manual states no ESD rule |

```sh
gpurify erc top.gds --deck sky130 --recipe grid --currents currents.json
```

No preset carries an ESD resistance or current limit: none of the kits publishes one.

## Class recipes

Three recipe names are reserved for the [early subset](../cli.md#the-early-subset):
`class_local`, `class_connectivity` and `class_global`. A rule one of them holds takes that class
in an early run, whatever its kind would give it; a run without `--early-rules` treats them as any
other recipe. A deck states one when it knows better than the kind table, for instance to keep a
rule out of the early subset:

```text
recipe class_global { m1.eol }
```

A rule two of them hold has no one class: an early run refuses every check it selects with error
E3405, rather than pick one.

## Errors

| Code | Meaning | Where it points |
|---|---|---|
| E3401 | An entry names or matches no rule of the deck | The entry |
| E3402 | A recipe name, or an entry within one recipe, is stated twice | The second name or entry |
| E3403 | Anything else: no name, no `{`, no `}` on the line, or no entry | The statement up to where it goes wrong, or the name |
| E3404 | A run selects a recipe the deck does not state | The refused checks' reason |
| E3405 | An early run (`--early-rules`) over a deck where two class recipes hold one rule | The refused checks' reason |
