//! A resident process's library (catalog FLOW-005, gap report S14, F12):
//! a deck read and validated once and kept, a layout held in memory and
//! edited, and checks against both that answer what a cold run of the
//! same deck on the same bytes answers. `gpurify serve` (cli/serve/) reads
//! its requests and writes its answers; a program built on the library
//! calls it directly. The caller owns the flow: it hands each call its
//! request and reads the answer back, nothing calls it.
//!
//! Contents:
//! - `edit` (edit.zig): a held layout's bytes edited, shapes added and removed in a cell
//! - `pub const Resident`, `pub const Checked`, `pub const Layer`, `pub const Net`,
//!   `pub const LoadError`, `pub const NetError` (resident.zig)
//! - `pub const Shape`, `pub const EditError`, `pub const EditDiagnostic` (edit.zig)

pub const edit = @import("edit.zig");
const resident = @import("resident.zig");

/// The held deck, layout and states (resident.zig).
pub const Resident = resident.Resident;
/// One check's run and what it reused (resident.zig).
pub const Checked = resident.Checked;
/// A deck layer by name or by GDS pair (resident.zig).
pub const Layer = resident.Layer;
/// The net under a point (resident.zig).
pub const Net = resident.Net;
/// A layout load's refusals (resident.zig).
pub const LoadError = resident.LoadError;
/// A net query's refusals (resident.zig).
pub const NetError = resident.NetError;
/// One shape to add or remove (edit.zig).
pub const Shape = edit.Shape;
/// An edit's refusals (edit.zig).
pub const EditError = edit.Error;
/// Which shape an edit could not remove (edit.zig).
pub const EditDiagnostic = edit.Diagnostic;

// ---- tests ----

test {
    _ = edit;
    _ = resident;
}
