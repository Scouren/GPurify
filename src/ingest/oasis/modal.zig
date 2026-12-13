//! OASIS modal variables (SEMI P39, the modal-variable table): the values
//! a record may leave out because an earlier record of the cell gave them.
//! Each `CELL` resets every one (`Modal.reset`): undefined, but the six
//! positions, which are 0, and the xy-mode, absolute. A record that leaves
//! out a value still undefined is refused by its reader.
//!
//! Contents:
//! - `pub const Modal`, `Modal.reset(m: *Modal) void`, `Modal.deinit(m: *Modal, gpa: Allocator) void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const Repetition = @import("repetition.zig").Repetition;
const Name = @import("names.zig").Name;

/// One cell's modal state. The point lists and a list repetition live in
/// the buffers here, reused from cell to cell; `*_defined` says whether the
/// buffer holds the modal value.
pub const Modal = struct {
    repetition: ?Repetition = null,
    /// A list repetition's offsets; `repetition` views it.
    repetition_buf: std.ArrayList([2]i64) = .empty,
    placement_x: i64 = 0,
    placement_y: i64 = 0,
    placement_cell: ?Name = null,
    layer: ?u16 = null,
    datatype: ?u16 = null,
    textlayer: ?u16 = null,
    texttype: ?u16 = null,
    text_x: i64 = 0,
    text_y: i64 = 0,
    text_string: ?Name = null,
    geometry_x: i64 = 0,
    geometry_y: i64 = 0,
    /// xy-mode: true after `XYRELATIVE`, false after `XYABSOLUTE` or a `CELL`.
    relative: bool = false,
    geometry_w: ?i64 = null,
    geometry_h: ?i64 = null,
    polygon_points: std.ArrayList([2]i64) = .empty,
    polygon_defined: bool = false,
    path_points: std.ArrayList([2]i64) = .empty,
    path_defined: bool = false,
    path_halfwidth: ?i64 = null,
    /// The extensions as lengths: a half-width scheme stores the half-width
    /// in force when it was read.
    path_start: ?i64 = null,
    path_end: ?i64 = null,
    ctrapezoid_type: ?u8 = null,
    circle_radius: ?i64 = null,
    /// Whether the last property's name is `S_GDS_PROPERTY`; null before any.
    property_gds: ?bool = null,
    value_list: bool = false,

    /// Every variable to its state at the start of a cell; the buffers keep
    /// their capacity.
    pub fn reset(m: *Modal) void {
        var keep: Modal = .{
            .repetition_buf = m.repetition_buf,
            .polygon_points = m.polygon_points,
            .path_points = m.path_points,
        };
        keep.repetition_buf.clearRetainingCapacity();
        keep.polygon_points.clearRetainingCapacity();
        keep.path_points.clearRetainingCapacity();
        m.* = keep;
        std.debug.assert(m.repetition == null and !m.relative);
    }

    pub fn deinit(m: *Modal, gpa: Allocator) void {
        m.repetition_buf.deinit(gpa);
        m.polygon_points.deinit(gpa);
        m.path_points.deinit(gpa);
    }
};
