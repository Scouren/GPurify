# Includes

An `include` line reads another deck file in its place, so one process can keep its layers,
its rules and its stack in separate files, or share one layer file between decks.

```text
include "<file>"
```

```text
# sky130_custom.deck
include "common/layers.deck"
rule M1.CUSTOM width(met1) >= 200nm
```

## What an include does

The named file's statements stand where the `include` line stands, as if pasted there. A name the
included file declares is in scope after the line, and a name used before the line is used
before its declaration. A deck split over files compiles to the same deck as the one file.

- **Paths.** The path is relative to the file that holds the `include` line, not to the working
  directory: `include "common/layers.deck"` in `pdk/top.deck` reads `pdk/common/layers.deck`. An
  absolute path is read as it is.
- **One statement per line.** `include` is the first word of its line, and the file name is the
  only thing after it, in double quotes.
- **Nesting.** An included file may include others, up to 16 files deep below the deck file. A
  deck reads at most 256 files.
- **Errors in an included file** name that file, with the line and column inside it.
- **The report.** A run records every file the deck included, in the order first read, in its
  provenance.

Printing a deck that was read over several files gives one flat deck, with the included statements
in place and no `include` line.

## Errors

| Code | Meaning | Where it points |
|---|---|---|
| E3201 | The file cannot be read, or was not read (past 256 files, or a deck handed over as text alone) | The quoted file name |
| E3202 | The file includes itself, directly or through others; the message lists the chain | The quoted file name that closes the cycle |
| E3203 | Includes nest more than 16 files deep | The quoted file name one level too deep |
| E3204 | The line is not `include` and one file name in quotes | The whole line |

```text
include "a.deck"
```

with `a.deck` holding `include "top.deck"` is refused with `include cycle: top.deck -> a.deck ->
top.deck`, located in `a.deck`.
