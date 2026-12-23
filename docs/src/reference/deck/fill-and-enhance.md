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
- **Off the grid.** A window the grid leaves short is packed again off it. First squares go into what
  is free of the window, from the bottom up, each as far left as it may be. If it is still short, its
  own squares are taken out and it is packed from bare; that is kept only if some window ends denser
  and none that is short ends lower. Squares a critical net couples to stay where they are, and so do
  all squares of a line with `link`. A window the grid fills keeps its grid.

A window neither way brings up stays short, and its rule reports it. `size`, `space`, `keep` and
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
| `masks` | `[(<mask layer>, <fill layer>), ..]` | Multi-patterning-aware fill: two to eight masks, each the layer that holds its shapes and the drawn layer its fill goes on. The first fill layer is the line's own. |
| `mask_space` | length | The least distance between a square and any shape or square on its own mask. |
| `ground` | `"<pattern>"` | Grounded fill: every square is tied to a net of this name. |
| `tie` | layer | The drawn cut layer the ties are cuts on. A `connect via` line joins it to the fill layer (or a union holding it) and to the conductor the ground net is on. |
| `tie_size`, `tie_enclosure`, `tie_space` | lengths | A cut's side, how far the square and the ground shape reach past it, and the least distance between two cuts. |
| `link` | length | The width of a bar that ties a square to a tied neighbour where no cut fits. |

The window targets come from the windows of the line's `density` rules, measured before fill. A
window's target is the largest of its rule's minimum, `cover_density`, the levels `density_balance`
asks for, and the densest window's level less `density_cmp`. A maximum still caps every window.
`density_balance` raises a window to `level - gap × steps` for every other window `steps` windows
away along rows and columns, where `level` is that window's density or its own other target.

### Timing-aware fill

With `critical`, fill reads the deck's connectivity, finds every net whose name matches, and keeps
`critical_keep` from those nets' shapes on the `avoid` layers. It estimates the coupling each
square adds to each critical net as the most the analytical extraction finds: a square edge facing
a critical shape on the same layer adds the coupling of two facing walls with their fringe
([PEX-003](../pex/capacitance.md#pex-003-coupling-capacitance)), up to the `coupling_halo` reach of the
`extraction` line. The critical wire counts as wide as that reach, and no plane nearer than the deck's
`height` is assumed, so the value reads up to a quarter high. Under `max_coupling`, a critical shape on
another layer beside the square, in the view from above, takes the fringe of each one's side that lands
on the other. The square's own capacitance to ground is the layer's `area_cap` and
`fringe_cap` over its area and perimeter. What a net gains is what PEX's fill treatment makes of
that square (the deck's `pex_fill` line for the fill layer, `floating` when there is none; see
[extraction](extraction.md#metal-fill)): the lateral coupling whole for `grounded` fill, the
coupling in series with the square's other capacitances for `floating` fill, nothing for
`ignored`. The command reports that capacitance per net.

The reported value is an estimate. It leaves out coupling between squares and to the metal above and
below, which for floating fill can make a net gain more than reported, though never more than the
coupling whole. So `max_coupling` does not use it: a square is drawn only while each
critical net's coupling, summed whole whatever the treatment, stays within the bound, and,
under `max_coupling`, no square is drawn over or under a critical net on a conductor the line does
not avoid. The bound is on the coupling, before the wire's ground capacitance gives any up for it: a
wire 10 µm long, 0.1 µm thick and 1 µm over the substrate couples 258 aF to the squares 0.3 µm beside it
and loses 160 aF to ground, and 258 aF or more of the bound is spent. No net then gains more than the
bound in the analytical extraction, but for one part with no term: a square next to a third wire draws in that wire's fringe, which can raise what the wire already
couples to the net by a few percent. Two more cases are outside it: a deck whose `pex_patterns` or
`pex_field` lines measure these couplings another way, and, for the reported value alone, a line without `max_coupling` whose fill crosses under a critical net.

### Multi-patterning-aware fill

With `masks`, each square goes on one mask's fill layer. A mask layer is any layer of the deck, so
the drawn metal can be split by the deck's own decomposition
([LELE, SADP and track masks](../drc/multi-patterning.md#decomposition)) or drawn coloured:

```text
layer met1_a = met1.lele(mask: 1, space: 80nm)
layer met1_b = met1.lele(mask: 2, space: 80nm)
layer met1_all = met1 or fill_a or fill_b
fill fill_a for met1_all size 200nm space 60nm keep 80nm avoid [met1] masks [(met1_a, fill_a), (met1_b, fill_b)] mask_space 80nm
```

A square may go on a mask only at least `mask_space` from every shape and square of that mask,
corners measured straight as `space` rules measure them. Of the masks it may go on it takes the
one that covers the least of its densest window, so the masks fill evenly. A square that can go on
none is not drawn. The deck's `density_balance` rule on the two masks checks the result.

### Grounded fill

With `ground`, every square drawn is on the ground net. A square is tied by one cut on the `tie`
layer, in the middle of what it shares with a shape of the net, or at a corner of that; or, with
`link`, by a bar across the gap to a tied square no smaller than it. A square that can be tied
neither way is not drawn, so without `link` grounded fill stays under and over the ground net's own
shapes. A chain of bars stops where windows reach their targets: a short window with no ground shape
of its own stays short, and its rule reports it, when the squares that would join it to one lie in a
window that needs no more fill. Bars count towards density and coupling. The ground net is grounded fill in the coupling
estimate. A layout with no net of that name on the conductor the cuts land on is refused, and so is
one where a label that names the ground net, or a `critical` net, lies on no shape and no other label
carries the name.

```text
connect via via1 [met1_all, met2]
fill met1_fill for met1_all size 1um space 500nm keep 500nm avoid [met1] ground "VSS" tie via1 tie_size 200nm tie_enclosure 100nm tie_space 200nm link 300nm
```

### ECO fill

`gpurify fill --eco` reads a layout that already holds the fill of an earlier run and has been
edited since. The earlier fill is every rectangle of the top cell that the `fill` line could have
drawn: on its fill layers a square of one of its sizes or a bar `link` wide and `space` long, and on
the `tie` layer a square of `tie_size` inside one of those. Any other shape on those layers is the
design's: it is kept, and fill keeps `space` from it. If a fill layer holds such rectangles, a note
on standard error counts them, since a deck whose sizes changed since the earlier run takes its old
fill for the design's. A shape drawn by hand at exactly a fill size cannot be told from fill. The windows, their targets, the obstacles and the
nets are read from the layout without it, as the first run read them. Each earlier square is then
kept if it still may be drawn: clear of every obstacle, on its mask, tied, in no window past its
maximum, within `max_coupling`. Windows that are then short are filled as usual.

Squares kept, and everything else in the file, stay byte for byte as they were. A layout not edited
gives its own bytes. An earlier square is not taken out because its window no longer needs it. One may move in a window
the edit left short that the grid alone cannot fill.

An OASIS layout is refused, since its records lean on the ones before them, and so is a deck with
two `fill` lines on one fill layer, since their squares cannot be told apart.

### Refusals

| Code | Meaning |
|---|---|
| E3001 | A length out of range: `size`, `space`, `mask_space`, `tie_size`, `tie_space` or `link` not positive, `keep` or `tie_enclosure` negative, `stagger` not less than the smallest pitch, `critical_keep` less than `keep` |
| E3002 | A density target out of range: `cover_density` outside (0, 1], `density_balance` or `density_cmp` outside (0, 1) |
| E3003 | Sizes that do not strictly decrease, or an empty size list |
| E3004 | A `keep_by` layer not on the `avoid` list, or given twice |
| E3005 | `critical` without `critical_keep`, `critical_keep` or `max_coupling` without `critical`, an empty pattern, or `max_coupling` not positive |
| E3006 | `critical` in a deck without what the estimate reads: no `coupling_halo`, an `avoid` conductor without `pex` thickness and dielectric, or no `avoid` layer a conductor |
| E3007 | A `masks` list with fewer than two masks or more than eight, with a layer given twice, or whose first fill layer is not the line's; `masks` without `mask_space`, or the reverse |
| E3008 | `ground` without `tie`, `tie_size`, `tie_enclosure` or `tie_space`, any of them or `link` without `ground`, an empty pattern, a cut and its enclosure wider than the largest square, or a link wider than the smallest |
| E3009 | `ground` in a deck with no `connect via` line that joins the tie layer's cuts to the fill layer: the deck gives no via to tie it with |

### Scale

`gpurify fill` blocks grid sites tile by tile, each tile against the shapes near it, on
`--threads` threads, then takes squares in raster order over the die. A layout's fill is the same
bytes for any tile size and any thread count.

### Example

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
  M1.PD.MIN: ran, examined 9 shapes, found 0 violations
  M1.PD.MAX: ran, examined 9 shapes, found 0 violations
  M1.FILL.S: ran, examined 0 shapes, found 0 violations
violations: 0
...
wrote filled.gds: 73 fill squares
```

Fill draws 73 squares and brings all nine windows to 30% or more. The window centred at
(6000 nm, 6000 nm) holds the no-fill marker: the grid alone leaves it at 25%, and packed again off
the grid it reaches 30%. The last line goes to standard error.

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

Fill is square. The coupling estimate is lateral, and squares do not couple to each other in it
([Timing-aware fill](#timing-aware-fill)). Fill reads the flattened layout, not the hierarchy. See
[issue 15](https://github.com/OpenFAT/GPurify/issues/15) for fill and
[issue 17](https://github.com/OpenFAT/GPurify/issues/17) for enhancement.
