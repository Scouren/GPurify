//! The cross-reference databases (gap report L32, catalog LVS-083): the
//! writers of KLayout's `.l2n` and `.lvsdb` from one run's LVS report
//! table, the reader that takes either back, and the `--xref` query that
//! answers from what it read. Only re-exports.
//!
//! Contents:
//! - `write`: `writeL2n`, `writeLvsdb` (write.zig)
//! - `read`: `Db`, `read` (read.zig); `sexpr`: the tree it reads through (sexpr.zig)
//! - `query`: `Asked`, `writeText`, `writeJson` (query.zig)

pub const write = @import("write.zig");
pub const read = @import("read.zig");
pub const sexpr = @import("sexpr.zig");
pub const query = @import("query.zig");
