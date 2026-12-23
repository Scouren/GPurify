# Changelog

## Unreleased

- A run computes only the derived layers it reads. Which ones follows from the compiled deck and the checks asked, so nothing is to be set and no report changes. LVS of two routed blocks, one thread: sky130 with 35,590 cells took 32 s and 1,038 MB and takes 4 s and 662 MB; ihp_sg13g2 with 30,083 cells took 33 s and 2,938 MB and takes 5 s and 719 MB. A run that writes a layout out, keeps results for the next run, has custom rules or reads another file that may name a layer computes them all, as before.
- A report names a shape by its layer and its number within that layer, counted from 0, instead of its number in the whole layout: ` on shape 7` when it is on the row's own layer, ` on via1 shape 7 and met1 shape 0` when it is not, and `{"layer": "via1", "number": 7}` in the JSON `shapes` list, which held bare numbers. A layer added to a deck no longer renumbers a report. Waivers hold no shape number and work as they did. A `--checkpoint` directory from an earlier version is refused (E4605): start a new one. `--incremental` state is still read. See [Shape numbers](docs/src/reference/report.md#shape-numbers).
