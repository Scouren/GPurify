# Fill and enhance

Two statements configure the layout edits that `gpurify fill` and `gpurify enhance` make: `fill`
draws density fill, and `widen` widens power straps. Neither is a check. Each command writes the
edited layout, then runs the deck's DRC rules on what it wrote, so the rules check the edit.

```text
fill <layer> for <density layer> size <len> space <len> keep <len> avoid [<layer>, ...] [<optional keys>]
widen <layer> net "<pattern>" by <len>
```

```sh
gpurify fill layout.gds filled.gds --deck process.deck
gpurify enhance layout.gds enhanced.gds --deck process.deck
```

## Density fill

`fill` draws fill on `<layer>`, a drawn layer, for the `density` and `global_density` rules that
measure `<density layer>`, usually the metal and its fill together:

- **Squares** `size` on a side, on a grid `size + space` apart, from the lower-left corner of the
  rules' die (their boundary layer, or the drawn layers' extent), wholly inside it.
- **Clearance.** A square is drawn only at least `keep` from every shape of the `avoid` layers,
  measured square to them, so a corner keeps it diagonally too. It also keeps `space` from fill
  already on the layer, and lies on nothing of the density layer.
- **Amount.** Squares are taken in rows from the bottom, left to right. Each is drawn only while a
  window it lies in is below a minimum, and only if no window it lies in then passes a maximum.
  Fill brings each window up to its minimum and never past a maximum.

A window with no room left stays short, and its rule reports it. `size`, `space`, `keep` and
`avoid` are required: `size` and `space` are positive, `keep` is zero or more. A `fill` line whose
density layer no `density` or `global_density` rule measures is refused when fill runs, since
nothing says how much to draw. Two `fill` lines for one density layer each fill as if the other
drew nothing.

### Optional keys

| Key | Value | Meaning |
|---|---|---|
| `size` | `[<len>, <len>, ..]` | Several square sizes, largest first. Each size fills the whole die on its own grid before the next, and keeps `space` from the squares already drawn, so smaller squares go into the gaps. |
| `keep_by` | `[(<layer>, <len>), ..]` | A keep for one `avoid` layer in place of `keep`. Zero is allowed. |
| `stagger` | length | Row `k` of the grid starts `k × stagger` along, taken modulo the pitch `size + space`. Less than the smallest pitch. |
| `cover_density` | fraction in (0, 1] | Each window's target is at least this, not only its rule's minimum. |
| `density_balance` | fraction in (0, 1) | Adjacent windows differ by at most this: a window's target is raised to within this of its neighbours, step by step across the grid. |
| `density_cmp` | fraction in (0, 1) | A planarity range: every window's target is at least the densest window's level less this. |
| `critical` | `"<pattern>"` | The nets that are timing-critical, by name pattern (`*` and `?`). |
| `critical_keep` | length | The keep from a critical net's shapes on the `avoid` layers. At least `keep`. |
| `max_coupling` | capacitance | The most coupling the fill may add to each critical net. |

The window targets come from the windows of the line's `density` rules, measured before fill. A
window's target is the largest of its rule's minimum, `cover_density`, the levels `density_balance`
asks for, and the densest window's level less `density_cmp`. A maximum still caps every window.
`density_balance` raises a window to `level - gap × steps` for every other window `steps` windows
away along rows and columns, where `level` is that window's density or its own other target.

### Timing-aware fill

With `critical`, fill reads the deck's connectivity, finds every net whose name matches, and keeps
`critical_keep` from those nets' shapes on the `avoid` layers. It estimates the coupling each
square adds to each critical net as the analytical extraction's lateral term: a square edge facing
a critical shape on the same layer across a gap `S` over a run `L` adds `ε₀ · k · t · L / S`, with
the layer's `pex` thickness `t` and dielectric `k`, up to the `coupling_halo` reach of the
`extraction` line. The square's own capacitance to ground is the layer's `area_cap` and
`fringe_cap` over its area and perimeter. What a net gains is what PEX's fill treatment makes of
that square (the deck's `pex_fill` line for the fill layer, `floating` when there is none; see
[extraction](extraction.md#metal-fill)): the lateral coupling whole for `grounded` fill, the
coupling in series with the square's other capacitances for `floating` fill, nothing for
`ignored`. With `max_coupling`, a square that would push a net's total past the bound is not
drawn. The command reports the added capacitance per net.

### Refusals

| Code | Meaning |
|---|---|
| E3001 | A length out of range: `size` or `space` not positive, `keep` negative, `stagger` not less than the smallest pitch, `critical_keep` less than `keep` |
| E3002 | A density target out of range: `cover_density` outside (0, 1], `density_balance` or `density_cmp` outside (0, 1) |
| E3003 | Sizes that do not strictly decrease, or an empty size list |
| E3004 | A `keep_by` layer not on the `avoid` list, or given twice |
| E3005 | `critical` without `critical_keep`, `critical_keep` or `max_coupling` without `critical`, an empty pattern, or `max_coupling` not positive |
| E3006 | `critical` in a deck without what the estimate reads: no `coupling_halo`, an `avoid` conductor without `pex` thickness and dielectric, or no `avoid` layer a conductor |

### Scale

`gpurify fill` blocks grid sites tile by tile, each tile against the shapes near it, on
`--threads` threads, then takes squares in one pass in raster order. A layout's fill is the same
bytes for any tile size and any thread count.

```text
grid 5nm
layer met1       = gds(10, 0)
layer met1_label = gds(10, 5)
layer met1_fill  = gds(10, 28)
layer nofill     = gds(10, 99)
layer outline    = gds(235, 4)
layer met1_all   = met1 or met1_fill

rule M1.PD.MIN density(met1_all, outline; window: 4um, step: 2um) >= 0.3
rule M1.PD.MAX density(met1_all, outline; window: 4um, step: 2um) <= 0.7
rule M1.FILL.S space(met1_fill, met1) >= 300nm

fill met1_fill for met1_all size 500nm space 300nm keep 300nm avoid [met1, nofill]
```

The layout is an 8 µm square die outline with one met1 wire 500 nm wide across it and a 1 µm
no-fill marker near its top-right corner. Before the fill, all nine windows are below 30%:

```sh
gpurify fill fill.gds filled.gds --deck fill.deck
```

```text
rules:
  M1.PD.MIN: ran, examined 9 shapes, found 1 violations
  M1.PD.MAX: ran, examined 9 shapes, found 0 violations
  M1.FILL.S: ran, examined 0 shapes, found 0 violations
violations: 1
  M1.PD.MIN error layer met1_all at (6000 nm, 6000 nm) measured 0.25 against limit 0.3 on shape 112
...
wrote filled.gds: 68 fill squares
```

Fill draws 68 squares and brings eight windows to 30% or more. The window centred at
(6000 nm, 6000 nm) holds the no-fill marker, has no room left, and stays at 25%. The last line goes
to standard error.

## Widened straps

`widen <layer> net "<pattern>" by <len>` widens power straps. Each rectangle on `<layer>`, a drawn
layer, whose net carries a label matching the pattern gains a strip `by` wide along each of its two
long sides. The pattern is a glob: `*` matches any run of characters and `?` one. `by` is positive.

A strip that would touch a shape of another net, on the layer or through a cut that joins it, is
never drawn. A strip that adds a DRC violation is taken back.

```text
widen met2 net "A" by 100nm
```

On the [tutorial layout](../../tutorials/first-deck.md), with the tutorial deck's connectivity and
`rule M2.W width(met2) >= 200nm`, `rule M2.S space(met2) >= 200nm`:

```sh
gpurify enhance two_metal.gds widened.gds --deck widen.deck
```

```text
...
wrote widened.gds: 0 redundant cuts, 2 strap sides widened
```

## Redundant cuts

`gpurify enhance` also adds redundant cuts, configured by the deck's
`via_redundancy(cut, lower, upper; pitch: len, space: len)` rules rather than a statement. Beside
each single-cut via, it draws the first of its cut's four neighbours one `pitch` away that the
rule finds room for. For a dead via, one with no such room, it draws the first neighbour at least
`space` from every cut, and extends each metal that does not hold it by the box round both cuts,
grown by the margin the metal leaves round the via's own cut. The `via_redundancy` check is on the
[DRC checks](../drc/README.md) page.

## Status and limits

Fill is square. `grounded` fill changes the estimate, but no connection to a ground net is drawn.
The coupling estimate is lateral only, and squares do not couple to each other in it. See
[issue 15](https://github.com/OpenFAT/GPurify/issues/15) for fill and
[issue 17](https://github.com/OpenFAT/GPurify/issues/17) for enhancement.
