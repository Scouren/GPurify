# Incremental DRC: which rule kinds go by region

`--incremental <dir>` keeps a rule's findings region by region when its
kind goes by region, as the table below says, and runs every other rule
whole. GPurify reads this table from the code
(`gpurify.incremental.cache.routeOf`); a test holds this page to it line
for line. See [FLOW-008](../run-features.md#flow-008-incremental-re-verification).

- **regions**: the kind's verdict reads its shapes and the shapes within
  its reach, and its count of examined items adds up over groups of
  shapes farther apart than that reach. The rule's shapes are cut into
  regions of whole groups; a region the edit did not reach keeps its
  findings from the previous run. Such a rule still runs whole when its
  layers hold no shape, when it reads edges rather than polygons, or a
  layer with a slanted edge (unless the kind measures every angle alike),
  or when one of its regions is skipped or refused.
- **global**: the kind counts or measures windows over the whole die
  (density, counts, multi-patterning colouring). It runs whole.
- **net_regions**: the kind reads nets, but only by whether two shapes
  within its reach are on one net (`space(...; nets: same)` and
  `nets: different`). It goes by region as above, and a region is reused
  only while its shapes' nets part them as before: an edit that joins or
  splits nets anywhere re-checks the regions whose shapes it joined or
  split. Its layers include the drawn layers a derived layer takes its
  nets from. The nets themselves are still traced over the whole layout.
- **nets**: the kind reads nets or the extraction in another way (the
  lowest net of a stack, a tap's distance along a net, a union over the
  layer). It runs whole.
- **unproven**: the kind is local, but no test holds it to the flat run
  group by group yet. It runs whole.

The deck's custom and measure rules run whole, as do ERC, LVS and PEX.
A run under `--hierarchy hierarchical` or `tiled` runs every rule as it
would without `--incremental`: a region is keyed on flat shapes, which
those runs do not build, and a cell or a tile does not key one yet
([FLOW-008](../run-features.md#flow-008-incremental-re-verification)
says why).

| Kind | Route |
|---|---|
| `min_width` | regions |
| `max_width` | regions |
| `cut_size` | regions |
| `min_edge_length` | unproven |
| `notch` | regions |
| `min_spacing` | regions |
| `min_spacing_diff` | regions |
| `projection_spacing` | unproven |
| `eol_spacing` | unproven |
| `prl_spacing` | unproven |
| `corner_to_corner` | regions |
| `wide_dependent_spacing` | regions |
| `min_area` | regions |
| `min_enclosed_area` | regions |
| `cheesing` | unproven |
| `density` | global |
| `global_density` | global |
| `critical_area` | unproven |
| `mean_critical_area` | unproven |
| `density_balance` | global |
| `via_redundancy` | unproven |
| `dfm_score` | unproven |
| `pattern_match` | unproven |
| `cut_area_change` | unproven |
| `cover_density` | global |
| `min_enclosure` | regions |
| `noncoincident_enclosure` | regions |
| `full_width` | regions |
| `asymmetric_enclosure` | regions |
| `max_enclosure` | unproven |
| `adjacent_enclosure` | regions |
| `min_extension` | regions |
| `gate_corner` | unproven |
| `overlap` | regions |
| `max_distance_to_tap` | nets |
| `off_grid` | unproven |
| `angle` | regions |
| `redundant_via` | unproven |
| `minimum_cut` | unproven |
| `via_stack` | unproven |
| `metal_width_via` | unproven |
| `stack_spacing` | nets |
| `max_cut_spacing` | unproven |
| `via_array_spacing` | unproven |
| `cut_spacing` | unproven |
| `cut_class_spacing` | unproven |
| `multi_patterning` | global |
| `anchored_patterning` | global |
| `sadp` | unproven |
| `sadp_line_end` | unproven |
| `forbidden` | regions |
| `must_contain` | unproven |
| `must_be_inside` | unproven |
| `net_spacing` | net_regions |
| `spacing_table` | unproven |
| `attached_wide_spacing` | regions |
| `edge_min_length` | regions |
| `edge_spacing` | regions |
| `edge_enclosure` | regions |
| `count` | global |
| `aspect_ratio` | unproven |
| `total_area` | global |
| `cut_class` | unproven |
| `edge_width` | regions |
| `edge_facing_space` | regions |
| `region_density` | global |
| `allowed_width` | unproven |
| `min_interior_angle` | unproven |
| `polygon_validity` | unproven |
| `min_step` | unproven |
| `min_step_adjacent` | unproven |
| `tip_spacing_table` | unproven |
| `forbidden_spacing` | unproven |
| `eol_within_spacing` | unproven |
| `eol_keep_out` | unproven |
| `eol_extension_spacing` | unproven |
| `origin` | global |
| `protrusion_width` | unproven |
| `keep_out_zone` | unproven |
| `two_width_spacing_table` | unproven |
| `span_length` | unproven |
| `convex_corner_spacing` | unproven |
| `exact_pitch` | unproven |
| `edge_enclosure_euclidean` | regions |
| `enclosure_euclidean` | regions |
| `influence_spacing` | unproven |
| `corner_spacing` | unproven |
| `on_track` | unproven |
| `max_wire_spacing` | unproven |
| `width_table` | regions |
| `cut_orthogonal_spacing` | unproven |
| `cut_mask` | unproven |
| `lele_conflict` | global |
| `defect_area` | nets |
| `diag_width` | unproven |
| `diag_spacing` | unproven |
| `diag_min_edge_length` | unproven |
| `edge_enclosure_round` | unproven |
| `pad_shape` | unproven |
| `slot_pattern` | unproven |
| `separation_euclidean` | regions |
