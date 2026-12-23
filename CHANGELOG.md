# Changelog

## Unreleased

- The closed forms share each side's fringe between the metal beside, under and over it and the ground, and two facing walls couple by more than their plates (issue #11). Every net with a neighbour changes. Mean size of error against FastCap on a window of gf180mcu the forms were not chosen on: couplings over a tenth of their net's total 45.7 % before, 23.1 % now; totals 11.1 % before, 10.5 % now, but their mean error went from -5.0 % to -10.4 %, so nearly every total now reads low. On the two sky130 windows the forms were chosen on: totals 16.3 to 6.1 % and 23.2 to 6.0 %, couplings 37.6 to 23.6 % and 34.2 to 19.0 %. `max_coupling` is checked against the new, larger coupling, so a fill run can place fewer shapes. See [PEX-003](docs/src/reference/pex/capacitance.md#pex-003-coupling-capacitance).
