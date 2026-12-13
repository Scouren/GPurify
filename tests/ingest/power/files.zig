//! The readers on files: `--intent` picks the reader by extension, and
//! `load_upf` and `include` read other files in place, relative to the
//! file that names them, to a bounded depth.

const std = @import("std");
const testing = std.testing;
const ingest = @import("ingest");
const intent = ingest.intent;
const spellings = @import("spellings.zig");
const Shared = spellings.Shared;
const gpa = testing.allocator;

// ---- tests ----

test "readIntent picks the reader by extension and load_upf reads in place" {
    // Oracle: round trip. The reference UPF split across three files (the
    // second loading the third relative to itself), and the CPF and JSON
    // spellings read from disk, equal the reference read from bytes.
    var s: Shared = .{};
    defer s.deinit();
    const want = try s.upf(spellings.upf);
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const upf = spellings.upf;
    const pst_at = std.mem.indexOf(u8, upf, "create_pst").?;
    const iso_at = std.mem.indexOf(u8, upf, "set_isolation ").?;
    const a = s.arena.allocator();
    try tmp.dir.createDirPath(testing.io, "parts");
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "top.upf", .data = try std.mem.concat(a, u8, &.{ upf[0..pst_at], "load_upf parts/states.upf\n" }) });
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "parts/states.upf", .data = try std.mem.concat(a, u8, &.{ upf[pst_at..iso_at], "load_upf strategies.upf\n" }) });
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "parts/strategies.upf", .data = upf[iso_at..] });
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "top.CPF", .data = spellings.cpf });
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "top.json", .data = spellings.json });
    for ([_][]const u8{ "top.upf", "top.CPF", "top.json" }) |path| {
        errdefer std.debug.print("{s}: {s}\n", .{ path, s.diag.text() });
        try testing.expectEqualDeep(want, try intent.readIntent(a, gpa, testing.io, tmp.dir, path, &s.strings, &s.diag));
    }
}

test "a file that loads itself is refused at the depth bound" {
    // Oracle: construct-from-answer; the chain is max_include_depth + 1
    // deep, so the refusal is E305 on the load_upf line.
    var s: Shared = .{};
    defer s.deinit();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "loop.upf", .data = "# again\nload_upf loop.upf\n" });
    try testing.expectError(error.Refused, intent.readIntent(s.arena.allocator(), gpa, testing.io, tmp.dir, "loop.upf", &s.strings, &s.diag));
    try testing.expectEqual(@as(u16, 305), s.diag.code);
    try testing.expect(std.mem.startsWith(u8, s.diag.text(), "loop.upf:2: E305 "));
}

test "an included file's refusal names that file" {
    // Oracle: spec example; the bad command is line 1 of the included file.
    var s: Shared = .{};
    defer s.deinit();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "a.cpf", .data = "set_design top\ninclude b.cpf\nend_design\n" });
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "b.cpf", .data = "create_bias_net -net VNW\n" });
    try testing.expectError(error.Refused, intent.readIntent(s.arena.allocator(), gpa, testing.io, tmp.dir, "a.cpf", &s.strings, &s.diag));
    try testing.expectEqualStrings("b.cpf:1: E201 create_bias_net: a command this reader does not lower", s.diag.text());
}
