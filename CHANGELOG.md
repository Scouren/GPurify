# Changelog

## Unreleased

- A report names a shape by its layer and its number within that layer, counted from 0, instead of its number in the whole layout: ` on shape 7` when it is on the row's own layer, ` on via1 shape 7 and met1 shape 0` when it is not, and `{"layer": "via1", "number": 7}` in the JSON `shapes` list, which held bare numbers. A layer added to a deck no longer renumbers a report. Waivers hold no shape number and work as they did. A `--checkpoint` directory from an earlier version is refused (E4605): start a new one. `--incremental` state is still read. See [Shape numbers](docs/src/reference/report.md#shape-numbers).
- `notch` measures two corners of one shape across a gap, and a wedge of empty space under 90° as a gap of 0, as KLayout's Euclidean `notch` does. It read facing edges alone, so a deck may report new notches; `patterning` and `sadp` conflicts within one shape follow. See [DRC-024](docs/src/reference/drc/spacing.md#drc-024-notch).
