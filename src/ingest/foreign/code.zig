//! The foreign-deck front end's diagnostic catalogue: every reason a
//! statement of an SVRF, PVL or PXL deck, a KLayout DRC or LVS script or a
//! Magic technology file is refused or noted, by a stable
//! code. Codes are never renumbered or reused; tests pin the code, not the
//! message. The thousands digit is the deck reader (3), the hundreds the
//! foreign front end (8); `E` refuses, or says a rule is written short;
//! `N` notes a statement that changes no check. Cites docs/src/reference/deck/svrf.md and
//! docs/src/reference/deck/klayout.md.
//!
//! Contents:
//! - `pub const Code = enum(u16)`, `Code.title(c: Code) []const u8`, `Code.refuses(c: Code) bool`

const std = @import("std");

/// Why a statement was not lowered, or was lowered to nothing.
pub const Code = enum(u16) {
    /// A character, string or number the language does not have.
    E3801 = 3801,
    /// A statement whose words do not make the form its keyword takes.
    E3802 = 3802,
    /// A statement the front end reads and does not lower.
    E3803 = 3803,
    /// An option or form of a lowered statement that the lowering cannot state exactly.
    E3804 = 3804,
    /// A layer or rule name GPurify's deck language cannot spell.
    E3805 = 3805,
    /// A length that is no whole number of database units, or no precision to say.
    E3806 = 3806,
    /// A layer no earlier statement declares.
    E3807 = 3807,
    /// An included file that cannot be read, an include cycle, or includes too deep.
    E3808 = 3808,
    /// A preprocessor condition the front end cannot evaluate; neither branch is read.
    E3809 = 3809,
    /// An encrypted block: refused by name, never read.
    E3810 = 3810,
    /// A name declared twice.
    E3811 = 3811,
    /// An expression nested past its bound.
    E3812 = 3812,
    /// A statement whose translation GPurify's deck parser rejects: a gap
    /// in the lowering, reported with the parser's message, never written.
    E3813 = 3813,
    /// KLayout script: a Ruby construct outside the DSL's call chains (a
    /// `def`, `class`, `case`, loop, block, lambda, hash or multiple
    /// assignment): refused by name, its lines not read.
    E3820 = 3820,
    /// KLayout script or Magic technology file: a method, function, section
    /// or keyword the reader does not lower, by name.
    E3821 = 3821,
    /// KLayout script: a condition over a value only Ruby can compute;
    /// neither branch is read.
    E3822 = 3822,
    /// KLayout script: a check's edge pairs used other than written to an
    /// output (`.polygons`, `.second_edges`, an `if` on them).
    E3823 = 3823,
    /// A rule that is written, and that by its form can report fewer places
    /// than the tool it came from: counted as not fully translated.
    E3824 = 3824,
    /// A statement that sets how a run reports (a results path, a report
    /// limit, a title): it changes no check, so the deck carries nothing for it.
    N3851 = 3851,
    /// A macro definition (`DMACRO`): it checks nothing until a statement
    /// invokes it, and that statement is refused on its own line.
    N3852 = 3852,
    /// `LAYOUT USE DATABASE PRECISION`: GPurify always reads a deck on the
    /// layout's own grid.
    N3853 = 3853,
    /// A statement that states the reading the translation already makes
    /// (`unit -length u`: lengths in micrometres).
    N3854 = 3854,
    /// An option set to what GPurify does without it (`LVS FILTER UNUSED
    /// MOS NO`): the deck carries nothing for it.
    N3855 = 3855,
    /// A Magic rule over types no `cifinput` layer reads from GDS: it can
    /// never fire on a layout read from GDS.
    N3856 = 3856,
    /// Text the reader cannot read, assumed to set nothing the rest of the
    /// deck reads because the caller said so (`Options.assume_unread_unrelated`).
    N3857 = 3857,

    /// What the code means, one line.
    pub fn title(c: Code) []const u8 {
        return switch (c) {
            .E3801 => "a character, string or number the language does not have",
            .E3802 => "a malformed statement",
            .E3803 => "a statement the front end reads and does not lower",
            .E3804 => "an option or form the lowering cannot state exactly",
            .E3805 => "a name GPurify's deck language cannot spell",
            .E3806 => "a length off the database grid, or no precision stated",
            .E3807 => "a layer no earlier statement declares",
            .E3808 => "an include that cannot be read, a cycle, or too deep",
            .E3809 => "a preprocessor condition that cannot be evaluated",
            .E3810 => "an encrypted block",
            .E3811 => "a name declared twice",
            .E3812 => "an expression nested past its bound",
            .E3813 => "a translation GPurify's deck parser rejects",
            .E3820 => "a Ruby construct outside the KLayout DSL's call chains",
            .E3821 => "a method, function or keyword the reader does not lower",
            .E3822 => "a condition the reader cannot evaluate",
            .E3823 => "a check's edge pairs used other than as an output",
            .E3824 => "a rule that can report fewer places than the tool it came from",
            .N3851 => "run control: changes no check",
            .N3852 => "a macro definition: checks nothing until invoked",
            .N3853 => "the layout's own precision: GPurify always reads on the layout's grid",
            .N3854 => "states the reading the translation already makes",
            .N3855 => "an option set to what GPurify does without it",
            .N3856 => "a rule over types no GDS layer is read into: it never fires",
            .N3857 => "unread text, assumed to set nothing the rest of the deck reads",
        };
    }

    /// Whether the translation is incomplete for it: the statement is
    /// refused, or written short of what it checks, rather than noted.
    pub fn refuses(c: Code) bool {
        return switch (c) {
            .E3801, .E3802, .E3803, .E3804, .E3805, .E3806, .E3807, .E3808, .E3809, .E3810, .E3811, .E3812, .E3813, .E3820, .E3821, .E3822, .E3823, .E3824 => true,
            .N3851, .N3852, .N3853, .N3854, .N3855, .N3856, .N3857 => false,
        };
    }
};

// ---- tests ----

test "every code has a title and its letter says whether it refuses" {
    // Oracle: the naming rule itself: an `E` code refuses, an `N` code notes.
    for (std.enums.values(Code)) |c| {
        try std.testing.expect(c.title().len > 0);
        try std.testing.expectEqual(@tagName(c)[0] == 'E', c.refuses());
    }
}
