//! Incremental re-verification (catalog FLOW-008, gap report F23, S11):
//! a run that leaves a state behind, and the next run that reads it back
//! and checks again only what its edit can change. In: the previous run's
//! `State` and this run's inputs. Out: the report a full run gives, and
//! the state for the next run.
//!
//! Two ways in. The command line's (`--incremental <dir>`,
//! cli/incremental.zig): the state is a file keyed on the content of the
//! deck, the options and the layout (keys.zig, state.zig), and the DRC
//! stage answers each rule the region cache takes (cache.zig) from it; the
//! deck's other DRC rules, its custom and measure rules, and ERC, LVS and
//! PEX run whole, as a run without a state runs them, so stages, waivers,
//! selection and every report are the full run's. A library's
//! (memory.zig): a layout held in memory and its edits, DRC only, no
//! nets, stages, waivers or custom rules.
//!
//! Contents:
//! - `keys`: content keys; `state`: the state and its bytes; `cache`: the DRC region cache
//! - `pub const Session`, `pub const Options`, `pub const State` (cache.zig, state.zig)
//! - `pub const DrcState`, `pub const Error`, `pub const check`, `pub const recheck`, `pub const reach` (memory.zig)

pub const keys = @import("keys.zig");
pub const state = @import("state.zig");
pub const cache = @import("cache.zig");
const memory = @import("memory.zig");

/// One run's incremental context (cache.zig).
pub const Session = cache.Session;
/// How the region cache cuts a rule (cache.zig).
pub const Options = cache.Options;
/// What one run leaves for the next (state.zig).
pub const State = state.State;

/// A layout held in memory and its DRC findings (memory.zig).
pub const DrcState = memory.DrcState;
/// The in-memory recheck's errors (memory.zig).
pub const Error = memory.Error;
/// Every DRC rule on a store held in memory (memory.zig).
pub const check = memory.check;
/// An edited store's DRC findings from the previous `DrcState` (memory.zig).
pub const recheck = memory.recheck;
/// How far a local rule of a deck reaches (memory.zig).
pub const reach = memory.reach;

// ---- tests ----

test {
    _ = keys;
    _ = state;
    _ = cache;
    _ = memory;
}
