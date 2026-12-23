# Changelog

## Unreleased

- gf180mcu recognises its MiM capacitor and extracts the net through its FuseTop plate: LVS compares it with the PDK's `cap_mim_2f0fF`, or the option the deck's new `mim_option` line names, `pex` gives the plate its 0.18 ohm/sq and leaves the plates' capacitance to the model, and `ANT.14` holds the plate's MetalTop to 400 times its area (DECKS-GF).
- A capacitor card may write a rectangular plate's sides either way round: with `measure plate`, `w=12u l=5u` was a mismatch against the plate drawn 5 by 12 um (DECKS-GF).
- A `device` row's model may be a name a `let` or `for` binds to a string (DECKS-GF).
- PEX no longer couples the plates of a recognised capacitor inside the device, whose model holds that capacitance. A sky130 `cap_mim_m3_1` of 10 x 10 um had 9.31 fF between its nets beside its own card, an IHP `cap_cmim` 4.27 fF. (DECKS-GF)
- A report names a shape by its layer and its number within that layer, counted from 0, instead of its number in the whole layout: ` on shape 7` when it is on the row's own layer, ` on via1 shape 7 and met1 shape 0` when it is not, and `{"layer": "via1", "number": 7}` in the JSON `shapes` list, which held bare numbers. A layer added to a deck no longer renumbers a report. Waivers hold no shape number and work as they did. A `--checkpoint` directory from an earlier version is refused (E4605): start a new one. `--incremental` state is still read. See [Shape numbers](docs/src/reference/report.md#shape-numbers).
