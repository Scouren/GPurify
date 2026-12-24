# Add metal fill

`gpurify fill` draws dummy metal squares into a copy of your layout until every density window reaches its minimum, then checks the copy. When you finish, you have a filled GDS file and a DRC report on it.

## Before you start

- Your layout is a GDSII or OASIS file. `fill` does not edit a DEF layout. It writes OASIS when the output name ends in `.oas` or `.oasis`, and must for an OASIS layout.
- You have your own copy of the deck. The shipped decks carry no `fill` lines and no minimum-density rule for fill to meet, so copy the deck file from the repository (`pdks/sky130.deck` for `--deck sky130`) and add them. A copy of `pdks/sky130.deck` with no lines added gives the same report as `--deck sky130`.
- You know the foundry's density window, step and limits for the layer, and the GDS layer and datatype its fill goes on. The numbers below are for illustration, not SkyWater's: the sky130 deck declares SkyWater's own met1 fill as `met1_fill`, and refuses a run that finds shapes on it until the deck checks SkyWater's fill rules.
- The layer you fill is rectilinear: `fill` refuses a layer with a diagonal edge.

## Steps

1. Declare the fill layer and a layer that holds the metal and its fill together, and write the density rules on that combined layer. Add these lines to your deck:

   ```text
   layer met1_dummy = gds(68, 28)
   layer met1_all = met1 or met1_dummy
   rule m1.fill.min density(met1_all; window: 50um, step: 25um) >= 0.2
   rule m1.fill.max density(met1_all; window: 50um, step: 25um) <= 0.7
   rule m1.fill.space space(met1_dummy, met1) >= 1um
   ```

   The windows tile the die, here the `prBoundary` shape the sky130 deck names as its boundary. A window that hangs past the die's edge counts the outside as empty, so choose a die size the window and step tile, or that window stays under its minimum whatever fill adds.

2. Add a `fill` line: the layer to draw on, the density layer it serves, the square size, the space between squares, the distance to keep from other shapes, and the layers to keep away from.

   ```text
   fill met1_dummy for met1_all size 1um space 1um keep 1um avoid [met1]
   ```

   Squares sit on a grid `size + space` apart from the lower-left corner of the die, wholly inside it. Each square keeps `keep` from every shape on the `avoid` layers, corners included, and `space` from other fill, and never overlaps the density layer.

   Every value is required. `size` and `space` are positive, and `keep` is zero or more. A `fill` line for a density layer that no `density` or `global_density` rule measures is refused when `fill` runs, because nothing says how much to draw:

   ```text
   error: fill met1_dummy: layer met1_all: NoDensityRule
   ```

3. Check the layout before filling to see which windows are short.

   ```sh
   gpurify drc routing.gds --deck fill.deck
   ```

   ```text
   rules:
   ...
     m1.fill.min: ran, examined 9 shapes, found 9 violations
   ...
   violations: 9
     m1.fill.min error layer met1_all at (25000 nm, 25000 nm) measured 0.036 against limit 0.2 on shape 0
     m1.fill.min error layer met1_all at (50000 nm, 25000 nm) measured 0.04 against limit 0.2 on shape 0
   ...
   ```

   Nine 0.5 µm met1 wires on a 100 µm die cover 3.6% of the lower-left window, against a minimum of 20%.

4. Run `fill` with the layout to read and the file to write.

   ```sh
   gpurify fill routing.gds routing_filled.gds --deck fill.deck
   ```

   On standard error, `fill` says what it drew:

   ```text
   wrote routing_filled.gds: 1842 fill squares
   ```

   On standard output is the DRC report on the file it wrote:

   ```text
   rules:
   violations: 0
   summary:
     drc: ran
     erc: not selected
     lvs: not selected
     pex: not selected
     0 rules skipped
     ...
     0 violations: 0 errors, 0 warnings
   ```

   The exit code is the DRC run's, so exit 0 means the filled layout passes the deck. The input file is not changed. The output keeps every record of the input and adds the fill squares to its top cell.

5. If a window still reports below its minimum, fill found no room for it, on its grid or off it. Lower `keep` or `space`, or draw the fill yourself in that area. Fill never draws a square that would push a window past a maximum.

6. To fill past the minimum, or to even out windows, add a target to the `fill` line: `cover_density 0.4` fills every window to 40%, `density_balance 0.1` keeps neighbouring windows within 10% of each other, and `density_cmp 0.2` keeps every window within 20% of the densest. To fill narrow gaps, give several sizes, largest first: `size [2um, 1um]`. To offset rows, add `stagger 1um`. To keep a different distance from one avoided layer, add `keep_by [(nofill, 0um)]`.

7. To keep fill off timing-critical nets, name them and give them a larger keep-out: `critical "CLK*" critical_keep 2um`. The deck needs a `connect` stack, a `pex` line with thickness and dielectric for each avoided conductor, and `extraction rcc coupling_halo <n>`. Add `max_coupling 50aF` to bound the coupling fill may add to each net. Standard error reports it per net. On a 10 µm die with a 1 µm clock wire up one edge, 100 nm thick metal 1 µm over the substrate with k = 3.9, `coupling_halo 20`, 1 µm squares 1 µm apart, five floating squares face the wire across 1 µm. Each couples to it by 26.78 aF, the two facing walls with their fringe ([PEX-003](../reference/pex/capacitance.md#pex-003-coupling-capacitance)), in series with its own 190 aF to ground (30 aF/µm² area, 40 aF/µm fringe), and adds 23.47 aF:

   ```text
   wrote filled.gds: 20 fill squares; CLK: 0.117370 fF coupling added
   ```

8. To fill a double-patterned layer, give each mask its own fill layer: `masks [(met1_a, fill_a), (met1_b, fill_b)] mask_space 80nm`. To ground the fill, name the net and the cut to tie it with: `ground "VSS" tie via1 tie_size 200nm tie_enclosure 100nm tie_space 200nm link 300nm`.

9. After a late edit to a filled layout, fill it again with `--eco`:

   ```sh
   gpurify fill routing_edited.gds routing_refilled.gds --deck fill.deck --eco
   ```

   Only the squares the edit blocks are taken out, and only windows left short are filled. Metal on the fill layer that the `fill` line could not have drawn stays, and a note counts it. The `wrote` line on standard error counts the squares, as in `wrote routing_refilled.gds: 20 fill squares, 18 kept, 2 removed, 2 added`.

## What GPurify does not cover

- `fill` reads `density` and `global_density` rules, and the targets its own line names. It does not read `density_balance` rules between masks: `masks` fills them evenly, and the rule checks the result.
- The coupling estimate is lateral only, and squares do not couple to each other in it. `max_coupling` is held to an upper bound instead, so it is not affected.
- Two `fill` lines for one density layer each fill as if the other drew nothing.
- A deck with no `fill` line writes the layout unchanged and reports `0 fill squares`.

## Related

- [Deck language](../reference/deck/README.md)
- [Command line](../reference/cli.md)
- [Run features](../reference/run-features.md)
- [Choose a deck](choose-a-deck.md)
