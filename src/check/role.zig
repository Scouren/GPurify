//! What a device's terminal is, in a report as in the device table: a leaf,
//! so that a finding can say it (about.zig) without the recogniser.
//!
//! Contents:
//! - `pub const TerminalRole = union(enum)`

/// Which terminal a net attaches to, by family and position (the deck's
/// `terminals [..]` order): MOS gate, source, drain, bulk; BJT base,
/// emitter, collector; every other position, and every passive's, `pin`.
/// LVS treats source and drain as one, and a resistor's or inductor's two
/// ends as one.
pub const TerminalRole = union(enum) {
    gate,
    source,
    drain,
    /// Dropped from the reference when the layout extracts none.
    bulk,
    base,
    /// Never interchangeable with `collector`.
    emitter,
    collector,
    /// A passive's terminal by position, or a cell's pin by its port
    /// position: up to `ingest.netlist.max_cell_pins` of them.
    pin: u16,
};
