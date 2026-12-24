//! extract suite, ported from crates/extract/tests/field and the field
//! solver's parts of tests/exhaustive/pex.rs. `-Dgpu-tests=true` adds the
//! CPU-vs-GPU differentials, which fail without a driver;
//! `-Dcomparison-tests=true` the field solvers against FastCap and
//! FastHenry, and an extracted resistance network and the substrate
//! network in ngspice, which fail without the tools.
const paths = @import("paths");

test {
    _ = @import("extract");
    _ = @import("extract/solve.zig");
    _ = @import("extract/kernels.zig");
    _ = @import("extract/tree.zig");
    _ = @import("extract/mesh.zig");
    _ = @import("extract/capacitance/root.zig");
    _ = @import("extract/capacitance/refine.zig");
    _ = @import("extract/capacitance/dielectric.zig");
    _ = @import("extract/capacitance/window.zig");
    _ = @import("extract/henry.zig");
    _ = @import("extract/loops.zig");
    _ = @import("extract/quasistatic.zig");
    _ = @import("extract/network.zig");
    _ = @import("extract/analytical.zig");
    _ = @import("extract/slanted.zig");
    _ = @import("extract/reduce/root.zig");
    _ = @import("extract/elimination.zig");
    _ = @import("extract/compare.zig");
    _ = @import("extract/foreign.zig");
    _ = @import("extract/tsv.zig");
    _ = @import("extract/process.zig");
    _ = @import("extract/substrate/root.zig");
    _ = @import("extract/closed_forms.zig");
    _ = @import("extract/coupling.zig");
    _ = @import("extract/overlap.zig");
    _ = @import("extract/capacitors.zig");
    _ = @import("extract/facing/root.zig");
    _ = @import("extract/facing/strips.zig");
    _ = @import("extract/facing/window.zig");
    _ = @import("extract/frw/root.zig");
    _ = @import("extract/resist/root.zig");
    _ = @import("extract/pattern/root.zig");
    if (paths.gpu_tests) _ = @import("extract/gpu.zig");
    if (paths.comparison_tests) {
        _ = @import("extract/fastcap.zig");
        _ = @import("extract/facing/fastcap.zig");
        _ = @import("extract/facing/forms.zig");
        _ = @import("extract/fasthenry.zig");
        _ = @import("extract/frw/fastcap.zig");
        _ = @import("extract/gate_ngspice.zig");
        _ = @import("extract/reduce/ngspice.zig");
        _ = @import("extract/resist/ngspice.zig");
        _ = @import("extract/substrate/ngspice.zig");
    }
}
