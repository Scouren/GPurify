# The KLayout side of tests/check/drc/klayout_45.zig: the same
# rules on the same 45-degree structures, by KLayout's own engine.
#
# The pair checks (sp, w, fs, fsp) run on each two edges alone, so a pair
# KLayout returns names its edges without matching parts back to them.
#
# Input ($input): "S <index>" opens a structure; "P <layer> x y x y ..." adds
# a polygon to it. Output (stdout): one line "<rule> <index> <value>" per
# finding. A value is a length floored to the database unit, computed
# exactly from the two original edges KLayout paired (or, for `len`, the
# edge it selected): KLayout decides which edges or pairs are findings, the
# value only names them. `enc` and `bd` give 1 per finding; `cs` the shorter
# side, the longer side or the floored area, as GPurify reports a cut.
#
# Each rule and the KLayout operation that states its reading:
#   len   e.with_length(0, 60): an edge shorter than 60
#   sp    space_check(50, euclidian, ignore 90) on the edges in both
#         directions: any two edges whose lines meet at under 90 degrees,
#         whatever side their shapes are on, not touching; two 45 degrees
#         apart only over the parts that face each other across the
#         45-degree angle (KLayout's own condition, which GPurify follows)
#   w     width_check(50, projection, ignore 1): parallel edges, shapes between
#         them; two edges 45 degrees apart by width_check(50, euclidian,
#         ignore 90), as `sp` pairs them
#   fs    space_check(50, projection, ignore 1): parallel edges, shapes apart
#   fsp   fs with min_projection 21 (a run of more than 20)
#   enc   each edge whose strip extended_out(41), KLayout's box on the
#         edge's outside, is not covered by met2: GPurify's reading (the
#         strip straight out from the edge); no KLayout enclosure metric
#         states it. 41, not 40: KLayout puts a 45-degree strip's far
#         corners on the grid, 29 units each way (depth 29√2 ≈ 41.01), and
#         no boundary of these structures lies between 41 and that depth
#   ence  enclosed_check(41, euclidian, ignore 90) of each edge against
#         each edge of met2 alone: one finding per pair, its value the
#         distance between the two parts KLayout returns
#   encr  met1.enclosed_check(met2, 41, euclidian, ignore 90), shielded (the
#         DRC default), both layers merged first: one finding per edge pair
#         it returns, its value the distance between the pair's two parts.
#         Merged, as GPurify's layers are: on raw drawn shapes KLayout takes
#         each drawn shape alone, and the edges of the shapes overlapping it
#         then shield nothing (3 of these structures)
#   encro met2.enclosing_check(met1, 41, ...) the same way: the pairs taken
#         shape by shape of met2, so met2's edges shield and met1's other
#         shapes' do not
#   sepe  met1.separation_check(met2, 41, ...) the same way, across the
#         space between the layers
#   ov    width_check(40, euclidian) of each figure of met1 & met2, a corner
#         sharper than 90 degrees a pair at 0
#   cs    each cut figure that is not a 100 x 100 box
#   bd    each concave 90-degree corner of met1 & met2 that is a concave
#         90-degree corner of met1
#   wsz   the area of each polygon of met1 merged, then sized(-20, 0),
#         sized(0, -20), sized(20, 0), sized(0, 20): the wide-part chain of
#         gf180mcu's M*.2b deck (`sized(-5.um, 0.um)...`), each step one
#         axis (KLayout moves every non-horizontal edge `dx` along x, every
#         non-vertical one `dy` along y: a Minkowski sum with a segment)
#   wch   the same chain `& met1`, as that deck takes it
#   two   the area of each polygon of met1.interacting(met2, 2, 2), both merged
#   notone  the same of the met1 polygons interacting(met2, 1, 1) leaves out.
#         Not not_interacting(met2, 1, 1): KLayout 0.30 returns nothing from it
#         where no polygon touches met2 at all, though not_interacting(met2, 1)
#         returns every polygon there
#   opp, adj  for each drawn polygon of met1: 0 when no one figure of met2
#         covers it (GPurify's unhosted reading); else the largest whole
#         limit L up to 41 at which the polygon's enclosed_check(figure, L,
#         projection, shielded) with one_side_allowed and
#         two_opposite_sides_allowed (IHP SG13G2's M1.c1) finds nothing,
#         reported when under 41. KLayout applies those filters to
#         rectangles only, so every edge of a polygon with a 45-degree edge
#         counts; KLayout decides each L, the search only names the value

Lim = { len: 60, sp: 50, w: 50, fs: 50, prl: 21, enc: 41, ov: 40, cut: 100, half: 20 }
Excuse = RBA::Region::RectFilter.new(RBA::Region::OneSideAllowed.to_i | RBA::Region::TwoOppositeSidesAllowed.to_i)

def seg_d2(a, b)
  # Exact squared distance between segments a and b (RBA::Edge), Rational.
  return 0 if a.intersects?(b)
  [pt_d2(a.p1, b), pt_d2(a.p2, b), pt_d2(b.p1, a), pt_d2(b.p2, a)].min
end

def pt_d2(p, e)
  dx = e.p2.x - e.p1.x
  dy = e.p2.y - e.p1.y
  l2 = dx * dx + dy * dy
  return (p.x - e.p1.x)**2 + (p.y - e.p1.y)**2 if l2 == 0
  t = Rational((p.x - e.p1.x) * dx + (p.y - e.p1.y) * dy, l2)
  t = [[t, 0].max, 1].min
  fx = e.p1.x + t * dx - p.x
  fy = e.p1.y + t * dy - p.y
  fx * fx + fy * fy
end

def floor_len(d2)
  Integer.sqrt(d2.floor)
end

def parallel?(a, b)
  (a.dx * b.dy - a.dy * b.dx) == 0
end

# Whether `part` (an edge KLayout returned) lies on edge `e`: both its ends
# within one unit of it, as KLayout rounds a cut point onto the grid.
def on?(part, e)
  pt_d2(part.p1, e) <= 2 && pt_d2(part.p2, e) <= 2
end

# The floored distance of every two edges the check pairs. The check runs
# on each two edges alone (the block gets them as an Edges collection), so
# an edge pair it returns names its two edges by geometry, even when KLayout
# shrinks a part to a point at a vertex two edges share. A pair whose boxes
# lie `limit` or more apart is not run: no check of `limit` can pair it.
def pairwise(edges, limit)
  vals = []
  edges.each_with_index do |a, i|
    reach = a.bbox.enlarged(limit, limit)
    edges.each_with_index do |b, j|
      next unless i < j && reach.overlaps?(b.bbox)
      d2 = seg_d2(a, b)
      next if d2 == 0
      sub = RBA::Edges.new
      sub.merged_semantics = false
      sub.insert(a)
      sub.insert(b)
      hit = yield(sub).each.any? do |ep|
        (on?(ep.first, a) && on?(ep.second, b)) || (on?(ep.first, b) && on?(ep.second, a))
      end
      vals << floor_len(d2) if hit
    end
  end
  vals
end

# The original edge `part` lies on: parallel to it, its ends within one
# unit (KLayout rounds a cut point onto the grid), the nearest such edge
# when a sliver puts two within reach.
def original(part, edges)
  best = nil
  edges.each_with_index do |o, i|
    next unless parallel?(o, part)
    d = [pt_d2(part.p1, o), pt_d2(part.p2, o)].max
    best = [d, i] if d <= 2 && (best.nil? || d < best[0])
  end
  raise "no original edge for #{part}" if best.nil?
  best[1]
end

# The floored distance of each pair of a figure's check: of the two
# original edges the parts lie on, a pair at a sharp corner (distance 0)
# included. A part KLayout shrank to a point (a vertex two edges share)
# names no one edge: such a pair is measured between its two parts.
def figure_values(eps, edges)
  seen = {}
  eps.each do |ep|
    if ep.first.dx == 0 && ep.first.dy == 0 || ep.second.dx == 0 && ep.second.dy == 0
      seen[[ep.first.to_s, ep.second.to_s].sort] = floor_len(seg_d2(ep.first, ep.second))
      next
    end
    i = original(ep.first, edges)
    j = original(ep.second, edges)
    next if i == j
    seen[[i, j].sort] = floor_len(seg_d2(edges[i], edges[j]))
  end
  seen.values
end

# The `opp` reading of drawn polygon `p` against met2 (see the header).
def straight_out(p, m2)
  pr = RBA::Region.new(p)
  host = m2.merged.each.find { |f| (pr - RBA::Region.new(f)).is_empty? }
  return 0 if host.nil?
  hr = RBA::Region.new(host)
  short = lambda do |l|
    !pr.enclosed_check(hr, l, false, RBA::Metrics::Projection, nil, nil, nil, true, RBA::Region::NoOppositeFilter, Excuse).is_empty?
  end
  return nil unless short.call(Lim[:enc])
  lo = 0
  hi = Lim[:enc]
  # short(lo) is false, short(hi) true.
  while hi - lo > 1
    mid = (lo + hi) / 2
    if short.call(mid) then hi = mid else lo = mid end
  end
  lo
end

def corners90(region)
  # Concave right-angle corners as points; KLayout walks a hull clockwise,
  # so a concave corner turns by +90 degrees there.
  region.corners_dots(90.0, 90.0, true, true).each.map { |e| [e.p1.x, e.p1.y] }
end

def both(edges)
  b = RBA::Edges.new
  b.merged_semantics = false
  edges.each { |e| b.insert(e); b.insert(e.swapped_points) }
  b
end

def check(index, layers)
  out = []
  m1 = RBA::Region.new
  m2 = RBA::Region.new
  cut = RBA::Region.new
  (layers['met1'] || []).each { |p| m1.insert(p) }
  (layers['met2'] || []).each { |p| m2.insert(p) }
  (layers['cut'] || []).each { |p| cut.insert(p) }
  e = m1.edges
  list = e.each.to_a
  e.with_length(0, Lim[:len], false).each { |x| out << ['len', floor_len(x.sq_length)] }
  m = RBA::Metrics
  pairwise(list, Lim[:sp]) { |s| both(s).space_check(Lim[:sp], false, m::Euclidian, 90, nil, nil) }.each { |v| out << ['sp', v] }
  pairwise(list, Lim[:w]) { |s| parallel?(*s.each.to_a) ? s.width_check(Lim[:w], false, m::Projection, 1, nil, nil) : s.width_check(Lim[:w], false, m::Euclidian, 90, nil, nil) }.each { |v| out << ['w', v] }
  pairwise(list, Lim[:fs]) { |s| s.space_check(Lim[:fs], false, m::Projection, 1, nil, nil) }.each { |v| out << ['fs', v] }
  pairwise(list, Lim[:fs]) { |s| s.space_check(Lim[:fs], false, m::Projection, 1, Lim[:prl], nil) }.each { |v| out << ['fsp', v] }
  list.each do |x|
    bare = RBA::Edges.new(x).extended_out(Lim[:enc]) - m2
    out << ['enc', 1] unless bare.is_empty?
  end
  outer = m2.edges.each.to_a
  list.each do |x|
    outer.each do |o|
      next unless x.bbox.enlarged(Lim[:enc], Lim[:enc]).overlaps?(o.bbox)
      a = RBA::Edges.new
      a.merged_semantics = false
      a.insert(x)
      b = RBA::Edges.new
      b.merged_semantics = false
      b.insert(o)
      found = a.enclosed_check(b, Lim[:enc], false, m::Euclidian, 90, nil, nil).each.map { |ep| floor_len(seg_d2(ep.first, ep.second)) }
      out << ['ence', found.min] unless found.empty?
    end
  end
  m1.merged.enclosed_check(m2.merged, Lim[:enc], false, m::Euclidian, 90, nil, nil, true).each { |ep| out << ['encr', floor_len(seg_d2(ep.first, ep.second))] }
  m2.merged.enclosing_check(m1.merged, Lim[:enc], false, m::Euclidian, 90, nil, nil, true).each { |ep| out << ['encro', floor_len(seg_d2(ep.first, ep.second))] }
  m1.merged.separation_check(m2.merged, Lim[:enc], false, m::Euclidian, 90, nil, nil, true).each { |ep| out << ['sepe', floor_len(seg_d2(ep.first, ep.second))] }
  (m1 & m2).merged.each do |fig|
    fe = RBA::Region.new(fig).edges.each.to_a
    vals = figure_values(RBA::Region.new(fig).width_check(Lim[:ov], false, m::Euclidian, 90, nil, nil), fe)
    out << ['ov', vals.min] unless vals.empty?
  end
  cut.merged.each do |c|
    b = c.bbox
    next if c.is_box? && b.width == Lim[:cut] && b.height == Lim[:cut]
    # Either way round: the shorter side first, then the longer, then the area.
    short, long = [b.width, b.height].sort
    v = if short != Lim[:cut] then short elsif long != Lim[:cut] then long else c.area2 / 2 end
    out << ['cs', v]
  end
  (layers['met1'] || []).each do |p|
    v = straight_out(p, m2)
    next if v.nil?
    out << ['opp', v]
    out << ['adj', v]
  end
  h = Lim[:half]
  wide = m1.merged.sized(-h, 0, 2).sized(0, -h, 2).sized(h, 0, 2).sized(0, h, 2)
  wide.merged.each { |p| out << ['wsz', p.area2 / 2] }
  (wide & m1).merged.each { |p| out << ['wch', p.area2 / 2] }
  m1.merged.interacting(m2.merged, 2, 2).each { |p| out << ['two', p.area2 / 2] }
  one = m1.merged.interacting(m2.merged, 1, 1).each.to_a
  m1.merged.each { |p| out << ['notone', p.area2 / 2] unless one.include?(p) }
  shared = corners90((m1 & m2).merged)
  own = corners90(m1.merged)
  (shared & own).each { out << ['bd', 1] }
  out.each { |r, v| puts "#{r} #{index} #{v}" }
end

index = nil
layers = {}
File.foreach($input) do |line|
  f = line.split
  next if f.empty?
  if f[0] == 'S'
    check(index, layers) unless index.nil?
    index = f[1].to_i
    layers = {}
  else
    pts = f[2..].map(&:to_i).each_slice(2).map { |x, y| RBA::Point.new(x, y) }
    (layers[f[1]] ||= []) << RBA::Polygon.new(pts)
  end
end
check(index, layers) unless index.nil?
