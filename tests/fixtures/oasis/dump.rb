# Prints what KLayout reads from each file in $files (comma-separated):
# every shape and text of every top cell, flattened, one per line, as
# `layer/datatype` then `poly` and the hull's points, or `text` and its
# string and point. A path prints as the polygon KLayout makes of it.
# Usage: klayout -b -rd files=a.oas,b.oas -r dump.rb
$files.split(",").each do |f|
  puts "== #{File.basename(f)}"
  ly = RBA::Layout.new
  begin
    ly.read(f)
  rescue => e
    puts "ERROR #{e}"
    next
  end
  ly.top_cells.each do |top|
    ly.layer_indexes.sort_by { |li| [ly.get_info(li).layer, ly.get_info(li).datatype] }.each do |li|
      info = ly.get_info(li)
      it = top.begin_shapes_rec(li)
      while !it.at_end?
        sh = it.shape
        t = it.trans
        line = if sh.is_text?
          tx = sh.text.transformed(t)
          "text #{tx.string} #{tx.x},#{tx.y}"
        elsif sh.is_path? || sh.is_box? || sh.is_polygon? || sh.is_simple_polygon?
          po = sh.polygon.transformed(t)
          "poly #{po.each_point_hull.map { |q| "#{q.x},#{q.y}" }.join(' ')}"
        else
          "other #{sh}"
        end
        puts "#{info.layer}/#{info.datatype} #{line}"
        it.next
      end
    end
  end
end
