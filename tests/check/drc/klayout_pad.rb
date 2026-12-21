# The KLayout side of tests/check/drc/klayout_pad.zig: IHP's own pad
# opening classes (ihp-sg13g2.drc `get_circle`, `get_octagon`) by
# KLayout's region and edge operations, on the merged figures of the
# structures given.
#
# Input ($input): "S <index>" opens a structure; "P <layer> x y x y ..."
# adds a polygon to it. Output (stdout): "F <index>" for each merged figure
# that is neither a circle nor an octagon, the index read from its box.
#
# get_octagon's diagonal edges are `with_angle(44.5, 45.5, absolute)`. In
# KLayout 0.30.12 that exclusive upper bound selects no 45-degree edge at
# all (a probe on a regular octagon: 0 edges, 4 with the bound inclusive),
# so IHP's deck run there flags every octagon. No edge on the grid lies
# at 45.5 degrees (its slope is irrational), so the inclusive bound is
# the same reading, and the one used here. Even so, near the bounds
# KLayout does not order edges by angle: a probe on two skewed octagons
# found it dropping a 177/174 edge (45.49 degrees) and taking a 171/168
# one (45.51 degrees) in another direction, and it takes edges up to 0.15
# degrees past a bound. Those structures are the ledger's lines.

Pitch = $pitch.to_i
PerRow = $per_row.to_i

r = RBA::Region::new
File.foreach($input) do |line|
  f = line.split
  next unless f[0] == "P"
  pts = f[2..].map(&:to_i).each_slice(2).map { |x, y| RBA::Point::new(x, y) }
  r.insert(RBA::Polygon::new(pts))
end
m = r.merged
square = m.with_bbox_aspect_ratio(1.0, false)

many = RBA::Region::new
square.each { |p| many.insert(p) if p.num_points >= 16 }
circle = many.with_holes(0, false).with_area_ratio(1.270, 1.276, false)

eight = RBA::Region::new
square.each { |p| eight.insert(p) if p.num_points == 8 }
o = eight.interacting(eight.edges.with_abs_angle(0.0, false), 2, 2)
o = o.interacting(o.edges.with_abs_angle(90.0, false), 2, 2)
octagon = o.interacting(o.edges.with_abs_angle(44.5, 45.5, false, true, true), 4, 4)

(m - circle - octagon).each do |p|
  b = p.bbox
  col = (b.left + Pitch / 4).div(Pitch)
  row = (b.bottom + Pitch / 4).div(Pitch)
  puts "F #{row * PerRow + col}"
end
