//! ingest suite: the readers on whole inputs, ported from crates/ingest/tests.
test {
    _ = @import("ingest/layout.zig");
    _ = @import("ingest/stream.zig");
    _ = @import("ingest/duplicate_cells.zig");
    _ = @import("ingest/lef_must_join.zig");
    _ = @import("ingest/flatten.zig");
    _ = @import("ingest/mirror.zig");
    _ = @import("ingest/labels.zig");
    _ = @import("ingest/derive.zig");
    _ = @import("ingest/gds_writer.zig");
    _ = @import("ingest/oasis/root.zig");
    _ = @import("ingest/provenance.zig");
    _ = @import("ingest/deck/root.zig");
    _ = @import("ingest/foreign/svrf.zig");
    _ = @import("ingest/foreign/lvs.zig");
    _ = @import("ingest/foreign/antenna.zig");
    _ = @import("ingest/foreign/klayout/root.zig");
    _ = @import("ingest/foreign/magic.zig");
    _ = @import("ingest/foreign/lost.zig");
    if (@import("paths").comparison_tests) _ = @import("ingest/foreign/coverage.zig");
    if (@import("paths").comparison_tests) _ = @import("ingest/foreign/klayout/coverage.zig");
    if (@import("paths").comparison_tests) _ = @import("ingest/foreign/klayout/values.zig");
    _ = @import("ingest/netlist/root.zig");
    _ = @import("ingest/netlist/params.zig");
    _ = @import("ingest/netlist/dialects.zig");
    _ = @import("ingest/netlist/devices.zig");
    _ = @import("ingest/netlist/placeholders.zig");
    _ = @import("ingest/verilog.zig");
    _ = @import("ingest/layermap.zig");
    if (@import("paths").comparison_tests) _ = @import("ingest/netlist/tools.zig");
    _ = @import("ingest/intent.zig");
    _ = @import("ingest/power/root.zig");
}
