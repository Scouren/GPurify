# Check live in KLayout

This guide sets up DRC as you draw in KLayout. The deck is read once, each
edit you make is sent to GPurify as it happens, and only the regions the edit
reaches are checked again. The findings appear in KLayout's marker browser.
The macro, `tools/klayout/gpurify_live.py`, talks to a
[`gpurify serve`](../reference/serve.md) process.

You need GPurify on `PATH` (or its path in `GPURIFY`) and a KLayout with
Python macros (tested with 0.30).

## Try serve from a shell first

The macro only sends lines like these, so it helps to see them once. Copy a
cell to work on and start serve with a shipped deck:

```sh
cp tests/fixtures/asap7/INVx1_ASAP7_75t_R.gds inv.gds
gpurify serve --deck asap7
```

serve answers `{"ok":true,"op":"ready",...}`. Type one request per line:

```json
{"id":1,"op":"load","layout":"inv.gds"}
{"id":2,"op":"check"}
{"id":3,"op":"edit","cell":"INVx1_ASAP7_75t_R","add":[{"layer":"M1","box":[0,0,18,400]}]}
{"id":4,"op":"check"}
{"id":5,"op":"results"}
{"op":"shutdown"}
```

The first check runs every region (`"reused":0,"rechecked":62`) and passes. The
edit adds a 4.5 nm wide M1 box (ASAP7 has 4000 database units per µm, so 18
units are 4.5 nm). The second check reuses the regions the box does not reach
(`"reused":54,"rechecked":8`) and fails. `results` lists the three findings:

```json
{"id":5,"ok":true,"op":"results","current":true,"findings":[{"rule":"M1.W.1","layer":"M1","severity":"error","at":[9,218],"box":[0,-36,648,218]},{"rule":"M1.S.1","layer":"M1","severity":"error","at":[45,254],"box":[0,0,312,972]},{"rule":"M1.S.3","layer":"M1","severity":"error","at":[45,254],"box":[0,-36,648,972]}]}
```

These are the same three findings that `gpurify drc` reports when it is run on
the edited file. A `save` request writes that file.

## Install the macro

1. Copy `tools/klayout/gpurify_live.py` into KLayout's Python macro folder
   (`~/.klayout/pymacros` on Linux and macOS), or start KLayout with
   `klayout -rm tools/klayout/gpurify_live.py`.
2. Choose the deck. Set `GPURIFY_DECK` to a deck file or a shipped deck name
   before you start KLayout. The default is `sky130`. If `gpurify` is not on
   `PATH`, also set `GPURIFY` to the binary:

   ```sh
   GPURIFY_DECK=asap7 klayout -e -rm tools/klayout/gpurify_live.py inv.gds
   ```

The Tools menu now has three entries:

| Entry | What it does |
|---|---|
| GPurify: check view | Sends your edits, then checks DRC within the visible area. |
| GPurify: check all | Sends your edits, then checks DRC on the whole layout. |
| GPurify: live | A toggle. While it is on, each committed edit (each undo step) runs "check view". |

The findings appear as a marker database named "GPurify live", with one
category per rule and one item per finding, drawn at the finding's box. The
status bar shows whether the check passed and how many regions were reused.

## What the macro sends

The first check writes the layout once to a temporary GDSII file and loads it.
After that, the macro compares each cell's boxes and polygons with what it
sent last time and sends only the difference, as one `edit` request per
changed cell. Moving a box, for example, is one removal and one addition. Some
changes cannot be sent as edits:

- an instance placed, moved or deleted;
- a path, a text, or a polygon with holes changed;
- a cell added or deleted;
- a shape on a layer the deck does not map.

For any of these, the macro writes and loads the whole layout again. The
results are the same either way; only the time differs.

## Use it without the GUI

The macro also checks one file in batch mode and writes the findings as a
KLayout marker database:

```sh
klayout -b -rd deck=asap7 -rd layout=inv.gds -rd out=inv.lyrdb -r tools/klayout/gpurify_live.py
```

It prints `{"findings": 0, "out": "inv.lyrdb"}`. Open `inv.lyrdb` in KLayout's
marker browser beside the layout.

## Limits

- The macro checks DRC. To check ERC, send `{"op":"check","domain":"erc"}`
  yourself; see [the protocol](../reference/serve.md).
- One serve process runs per open layout. It stops when KLayout exits.
- A change that the macro cannot send as an edit reloads the whole layout, as
  listed above.
- The GUI entries are not run by GPurify's tests. The tests drive the batch
  mode and the edit path headless, with KLayout's own `pya` layout
  (`src/cli/tests/serve_klayout.zig`, run with `-Dcomparison-tests=true`).
