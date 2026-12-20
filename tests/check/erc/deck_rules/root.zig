//! ERC rules written in the deck (report E01, catalog FLOW-006): the
//! hand-worked predicates and outcomes (hand.zig) and the compiled kinds
//! they re-express (twins.zig), over one harness (case.zig).

test {
    _ = @import("hand.zig");
    _ = @import("twins.zig");
}
