# Writes the GDSII file $src as OASIS with KLayout, once per save mode, as
# $dst_dir/<stem>.<mode>.oas. The modes cover what a foundry flow writes:
#   plain   compression 0, no CBLOCKs, not strict
#   strict  compression 2, no CBLOCKs, strict (name tables, offsets in END)
#   packed  compression 10, CBLOCKs, strict
#   props   compression 1, CBLOCKs, not strict, standard properties and
#           cell bounding boxes
# Usage: klayout -b -rd src=in.gds -rd dst_dir=out -r convert.rb
modes = {
  "plain" => [0, false, false, 0],
  "strict" => [2, false, true, 0],
  "packed" => [10, true, true, 0],
  "props" => [1, true, false, 2],
}
ly = RBA::Layout.new
ly.read($src)
stem = File.basename($src, ".gds")
modes.each do |name, (level, cblocks, strict, std)|
  o = RBA::SaveLayoutOptions.new
  o.format = "OASIS"
  o.oasis_compression_level = level
  o.oasis_write_cblocks = cblocks
  o.oasis_strict_mode = strict
  o.oasis_write_std_properties = std
  o.oasis_write_cell_bounding_boxes = std > 0
  ly.write(File.join($dst_dir, "#{stem}.#{name}.oas"), o)
end
