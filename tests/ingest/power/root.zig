//! The power-intent readers, UPF and CPF, on whole inputs: one intent in
//! three spellings, every refusal by code, and the readers on files.
test {
    _ = @import("spellings.zig");
    _ = @import("refuse.zig");
    _ = @import("files.zig");
}
