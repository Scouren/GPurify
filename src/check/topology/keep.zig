//! A table built with one allocator → its copy in another: what lets a
//! step that fills tables grow them, and everything it needs to fill them,
//! in memory that is given back, and leave only the finished rows where
//! its caller keeps results (a run arena gives nothing back).
//!
//! Contents:
//! - `pub fn copyInto(gpa: Allocator, from: anytype, to: @TypeOf(from)) Allocator.Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;

/// `from.*`, a struct of lists, of structs of lists and of plain values,
/// into `to.*`, whose lists are refilled with no more room than the rows
/// need. On failure `to` holds some of the rows.
pub fn copyInto(gpa: Allocator, from: anytype, to: *@TypeOf(from.*)) Allocator.Error!void {
    inline for (@typeInfo(@TypeOf(from.*)).@"struct".field_names) |name| {
        const source = &@field(from, name);
        const target = &@field(to, name);
        const T = @TypeOf(target.*);
        if (@typeInfo(T) != .@"struct") {
            target.* = source.*;
        } else if (@hasField(T, "items")) {
            target.clearRetainingCapacity();
            try target.ensureTotalCapacityPrecise(gpa, source.items.len);
            target.appendSliceAssumeCapacity(source.items);
        } else try copyInto(gpa, source, target);
    }
}
