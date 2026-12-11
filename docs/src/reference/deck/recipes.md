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
the outcome `not selected` (`"not_selected"` in the JSON report), examined 0, found 0. A rule
that is not selected does not fail the run and is not counted as skipped: the run passes or fails
on the recipe's rules alone. The rows a recipe's rules report are the rows they report in a run of
the whole deck.

Checks that are not deck rules (the DEF integration checks, LVS and PEX) run as selected,
whatever the recipe. In a staged deck the stages still apply, among the recipe's rules: a later
stage is held back when an earlier stage's selected rules find an error.

A run that names a recipe the deck does not state refuses every check it selects, with error
E3404, rather than check every rule or none:

```text
  drc: refused, E3404: the deck states no recipe `nightly`
```

The library selects a recipe with `RunOptions.recipe`. The `gpurify` command line has no option
for it yet. `gpurify deck` refuses a deck that states a recipe, since the JSON dump has no place
for one yet.

## Errors

| Code | Meaning | Where it points |
|---|---|---|
| E3401 | An entry names or matches no rule of the deck | The entry |
| E3402 | A recipe name, or an entry within one recipe, is stated twice | The second name or entry |
| E3403 | Anything else: no name, no `{`, no `}` on the line, or no entry | The statement up to where it goes wrong, or the name |
| E3404 | A run selects a recipe the deck does not state | The refused checks' reason |
