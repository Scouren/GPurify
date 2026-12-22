# Tiled DRC: which rule kinds tile

`--hierarchy tiled` checks a rule tile by tile when its kind tiles, as the
table below says. GPurify reads this table from the code
(`gpurify.tile.reach.tiling`); a test holds this page to it line for line.

- **tiled**: the kind's verdict reads its shapes and the shapes within its
  reach, and its count of examined items adds up over groups of shapes
  farther apart than that reach. A width, area or other figure kind reaches
  0: it reads one merged figure and what overlaps it. A spacing, enclosure
  or extension kind reaches its rule's largest distance. Such a rule still
  runs untiled when it reads a derived layer or a cell selection, or a
  layer with a slanted edge (unless the kind measures every angle alike).
- **global**: the kind counts or measures windows over the whole die
  (density, counts, multi-patterning colouring). It runs untiled.
- **nets**: the kind reads nets or the extraction. It runs untiled.
- **unproven**: the kind is local, but no test holds it to the flat run
  cell by cell yet. It runs untiled.

An untiled rule runs as `--hierarchy hierarchical` would run it: once per
cell when it can, else on the flat layout.

`--tile <um>` sets the tile edge. A grid never has more than 1024 tiles
along an axis, so a `--tile` under the layout's longer side over 1024 is
raised to that edge, and the run says so on stderr, for example:

    note: tile: --tile 0.5 um raised to 1.954 um, the least edge that keeps the layout within 1024 tiles per axis

The report is the same at any edge. The edge has no deck control.

Measured past the old 2^28-shape flat cap: a synthetic layout of
3 x 10^8 shapes, run tiled on 4 CPU threads in ReleaseFast, took 15
minutes at a peak of 336 MB and reported its generator's violations:

    zig build test-gpurify -Doptimize=ReleaseFast -Dslow-tests=true -Dtest-filter="past the flat cap"

| Kind | Tiling |
|---|---|
| `min_width` | tiled |
| `max_width` | tiled |
| `cut_size` | tiled |
| `min_edge_length` | unproven |
| `notch` | tiled |
| `min_spacing` | tiled |
| `min_spacing_diff` | tiled |
| `projection_spacing` | unproven |
| `eol_spacing` | unproven |
| `prl_spacing` | unproven |
| `corner_to_corner` | tiled |
| `wide_dependent_spacing` | tiled |
| `min_area` | tiled |
| `min_enclosed_area` | tiled |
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
| `min_enclosure` | tiled |
| `noncoincident_enclosure` | tiled |
| `full_width` | tiled |
| `asymmetric_enclosure` | tiled |
| `max_enclosure` | unproven |
| `adjacent_enclosure` | tiled |
| `min_extension` | tiled |
| `gate_corner` | unproven |
| `overlap` | tiled |
| `max_distance_to_tap` | nets |
| `off_grid` | unproven |
| `angle` | tiled |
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
| `forbidden` | tiled |
| `must_contain` | unproven |
| `must_be_inside` | unproven |
| `net_spacing` | nets |
| `spacing_table` | unproven |
| `attached_wide_spacing` | tiled |
| `edge_min_length` | tiled |
| `edge_spacing` | tiled |
| `edge_enclosure` | tiled |
| `count` | global |
| `aspect_ratio` | unproven |
| `total_area` | global |
| `cut_class` | unproven |
| `edge_width` | tiled |
| `edge_facing_space` | tiled |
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
| `edge_enclosure_euclidean` | tiled |
| `enclosure_euclidean` | tiled |
| `influence_spacing` | unproven |
| `corner_spacing` | unproven |
| `on_track` | unproven |
| `max_wire_spacing` | unproven |
| `width_table` | tiled |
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
| `separation_euclidean` | tiled |
