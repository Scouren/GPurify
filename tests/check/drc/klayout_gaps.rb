# The KLayout side of tests/check/drc/klayout_gaps.zig: the gaps GPurify drew
# against the edge pairs of KLayout's own `Region#space_check` and
# `Region#separation_check` (Euclidean, not shielded), on the same structures.
#
# Input ($input): "S <index>" opens a structure; "A x y ..." and "B x y ..."
# add a polygon to its two layers; "G x y .. / x y .." is one gap GPurify drew
# within the first layer, outline then holes, and "H .." one between the two.
# Output (stdout): "count <kind> <n>" per kind of pair seen, and
# "differ <G|H> <index> <area>" per structure whose gaps differ.
#
# What a gap is, from KLayout's pairs:
#   facing   two axis-parallel sides whose spans overlap: the polygon of the
#            pair under the projection metric, KLayout's own drawing
#   corner   axis-parallel sides past each other: the box from the end of one
#            to the end of the other, the ends of KLayout's near parts
#   level    the same with no width: one unit to each side
#   slanted  the polygon of the pair, KLayout's own drawing; its ends are
#            rounded, so a difference no wider than 4 units is none

D = $distance.to_i
Eu = RBA::Region::Euclidian
Pr = RBA::Region::Projection
$count = Hash.new(0)

def axis(e) = e.dx == 0 || e.dy == 0

# The pairs of `check`, called with a metric, as [exact gaps, rounded gaps].
# `sides` are the axis-parallel sides of the shapes: the near part of a
# slanted side can round to a level one, and lies on none of them.
def expected(check, sides)
  whole = ->(e) { axis(e) && sides.any? { |s| s.contains?(e.p1) && s.contains?(e.p2) } }
  exact = RBA::Region.new
  rounded = RBA::Region.new
  check.(Pr).each do |p|
    next unless whole.(p.first) && whole.(p.second)
    poly = p.polygon(0)
    next if poly.area == 0
    exact.insert(poly)
    $count["facing"] += 1
  end
  check.(Eu).each do |p|
    a, b = p.first, p.second
    unless whole.(a) && whole.(b)
      rounded.insert(p.polygon(0))
      $count["slanted"] += 1
      next
    end
    lo = ->(e, v) { v ? [e.p1.y, e.p2.y].min : [e.p1.x, e.p2.x].min }
    hi = ->(e, v) { v ? [e.p1.y, e.p2.y].max : [e.p1.x, e.p2.x].max }
    v = a.dx == 0
    from = [hi.(a, v), hi.(b, v)].min
    to = [lo.(a, v), lo.(b, v)].max
    next if from > to
    across = v ? [a.p1.x, b.p1.x].sort : [a.p1.y, b.p1.y].sort
    next if across[0] == across[1]
    $count[from == to ? "level" : "corner"] += 1
    from, to = from - 1, to + 1 if from == to
    exact.insert(v ? RBA::Box.new(across[0], from, across[1], to) : RBA::Box.new(from, across[0], to, across[1]))
  end
  [exact, rounded]
end

def points(words) = words.map(&:to_i).each_slice(2).map { |x, y| RBA::Point.new(x, y) }

structures = {}
File.foreach($input) do |line|
  f = line.split
  if f[0] == "S"
    structures[f[1].to_i] = Hash.new { |h, k| h[k] = RBA::Region.new }
  else
    rings = f[1..].slice_when { |a, b| a == "/" || b == "/" }.reject { |r| r == ["/"] }
    poly = RBA::Polygon.new(points(rings[0]), true)
    rings[1..].each { |r| poly.insert_hole(points(r)) }
    structures.values.last[f[0]].insert(poly)
  end
end

structures.each do |i, s|
  a = s["A"].merged
  b = s["B"].merged
  sides = [a, b].flat_map { |r| r.each.flat_map { |p| p.each_edge.to_a } }.select { |e| axis(e) }
  wants = {
    "G" => ->(m) { a.space_check(D, false, m, nil, nil, nil, false) },
    "H" => ->(m) { a.separation_check(b, D, false, m, nil, nil, nil, false) },
  }
  wants.each do |name, check|
    exact, rounded = expected(check, sides)
    ours = s[name]
    left = ours ^ (exact + rounded)
    # Where a slanted pair takes part, a sliver along its ends is rounding.
    left = left.merged.sized(-2) unless rounded.is_empty?
    puts "differ #{name} #{i} #{left.area}" if left.area > 0
  end
end
$count.each { |k, n| puts "count #{k} #{n}" }
