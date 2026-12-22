//! The process deck's public surface; only re-exports. Deck text and the
//! layout's grid → a `Deck` (layers, rules, connectivity, devices, PEX stack,
//! lvs controls), every limit converted to grid units exactly or refused. The
//! language: docs/src/reference/deck/README.md. Ported from
//! crates/ingest/src/deck.
//!
//! Contents:
//! - `parseDeck`, `parseSource`, `parseDeckFiles`, `parseSourceFiles` (parse/root.zig); `include`, `DeckFile`, `Files` (include.zig); `lower` (lower/root.zig); `print`, `PrintError` (print/)
//! - `fromTables`, `fromControls` (decompile.zig); `kinds` (kinds.zig)
//! - `expr` (expr.zig), `measure` (measure.zig): the measure language's nodes and facts; `Measures`, `MeasureRule`
//! - `props` (props.zig): device property programs, as written and compiled (L11)
//! - `hierarchy` (hierarchy.zig): the `hierarchy` controls' table
//! - `recipe` (recipe.zig): the `recipe` statements' table; `unwritten` (unwritten.zig): the `unwritten` ones'
//! - `layermap` lines: parse/layermap.zig, through `ingest.layermap`
//! - `pattern` (pattern.zig): the `pattern` statements' table
//! - `cap_patterns` (cap_patterns.zig): the `pex_patterns`, `pex_pattern` and `pex_field` lines
//! - `Error`, `Diag`, `Diagnostic`, `Code`, `render`, `locate` (diagnostic.zig)
//! - tables.zig: `Deck`, `DerivedSupply`, `Reports`, `Edits`, `FillSpec`, `FillKeep`, `FillCritical`, `FillMask`, `FillGround`, `tieOf`, `WidenSpec`, `PexModels`, `FillTreatment`, `SubstrateModel`, `TsvModel`, `TsvDepletion`, `DeviceParasitics`, `TemperatureLaw`, `Stages`, `ProcessCorner`, `CornerValues`, `CornerEdit`, `Sensitivity`, `SensitivityParameter`, `Extraction`, `ExtractionKind`, `Reduction`, `Resistance`, `ResistanceModel`, `RuleSpec`, `ParamValue`, `NamedValue`, `RuleTable`, `Connectivity`, `Waiver`, `KeyedWaiver`, `WaiverKey`, `PathReport`, `DeviceRecognition`, `DeviceValue`, `DeviceKind`, `DeviceGeometry`, `Matching`, `MatchingBasis`, `MatchingRow`, `LvsControls`, `UnusedFilter`, `ModelParam`, `IgnoredPin`, `Permute`, `SameNets`, `Swappable`, `SameCells`, `LdeWell`, `LvsLde`, `LvsCount`, `LvsRange`, `LvsLimit`, `LvsTolerance`, `LvsTarget`, `ReduceMode`, `LvsReduce`, `ParamFraction`, `ReductionPriority`, `MergeMode`, `MergeOp`, `MergeNode`, `LvsMerge`, `LvsTrace`, `Subtypes`, `FilterAs`, `FilterSides`, `LvsFilter`, `max_merge_nodes`, `max_name_pattern`, `ProcessStack`, `absoluteUnit`, `pinNames`
//! - layers.zig: `LayerTable`, `DerivedOp`, `Range`, `Patterns`, `max_cell_selections`
//! - multi_patterning.zig: `Decompose`
//! - source.zig: `DeckSource`, `DerivedSource`, `RuleSource`, `ParamSource`, `NamedSource`, `ConnectivitySource`, `DeviceSource`, `MatchingSource`, `DerivedSupplySource`, `StackSource`, `CornerSource`, `LvsSrc`

const tables = @import("tables.zig");
const layers = @import("layers.zig");
const multi_patterning = @import("multi_patterning.zig");
const source = @import("source.zig");
const diagnostic = @import("diagnostic.zig");

pub const parseDeck = @import("parse/root.zig").parseDeck;
pub const parseSource = @import("parse/root.zig").parseSource;
pub const parseDeckFiles = @import("parse/root.zig").parseDeckFiles;
pub const parseSourceFiles = @import("parse/root.zig").parseSourceFiles;
/// `include`: a deck over several files, and the request loop that reads them.
pub const include = @import("include.zig");
pub const lower = @import("lower/root.zig").lower;
pub const print = @import("print/root.zig").print;
pub const PrintError = @import("print/root.zig").print_layers.PrintError;
pub const fromTables = @import("decompile.zig").fromTables;
pub const fromControls = @import("decompile.zig").fromControls;
/// The pattern capacitance tables and the field-solve policy (P01, P02, P04).
pub const cap_patterns = @import("cap_patterns.zig");
/// The kind table: each deck spelling's engine kind and its parameters' dimensions.
pub const kinds = @import("kinds.zig");
/// The measure language's expression nodes and their types.
pub const expr = @import("expr.zig");
/// The measure language's sources, columns and per-deck program table.
pub const measure = @import("measure.zig");
/// Device property programs: their functions, as written, and compiled.
pub const props = @import("props.zig");
/// The `hierarchy` controls' table and the run-time refusal of what this
/// build cannot honour.
pub const hierarchy = @import("hierarchy.zig");
/// The `unwritten` statements' table: what the deck leaves out by layer (F30).
pub const unwritten = @import("unwritten.zig");
/// The `recipe` statements' table: each named recipe's rules (D56).
pub const recipe = @import("recipe.zig");
/// The `pattern` statements' table: circuits the ERC pattern kinds match.
pub const pattern = @import("pattern.zig");
pub const Measures = measure.Measures;
pub const MeasureRule = measure.MeasureRule;
pub const DeckFile = include.DeckFile;
pub const Files = include.Files;

pub const Error = diagnostic.Error;
pub const Diag = diagnostic.Diag;
pub const Diagnostic = diagnostic.Diagnostic;
pub const Code = diagnostic.Code;
pub const render = diagnostic.render;
pub const locate = diagnostic.locate;

pub const Deck = tables.Deck;
pub const DerivedSupply = tables.DerivedSupply;
pub const Reports = tables.Reports;
pub const Edits = tables.Edits;
pub const FillSpec = tables.FillSpec;
pub const FillKeep = tables.FillKeep;
pub const FillCritical = tables.FillCritical;
pub const FillMask = tables.FillMask;
pub const FillGround = tables.FillGround;
pub const tieOf = tables.tieOf;
pub const WidenSpec = tables.WidenSpec;
pub const PexModels = tables.PexModels;
pub const FillTreatment = tables.FillTreatment;
pub const SubstrateModel = tables.SubstrateModel;
pub const TsvModel = tables.TsvModel;
pub const TsvDepletion = tables.TsvDepletion;
pub const DeviceParasitics = tables.DeviceParasitics;
pub const TemperatureLaw = tables.TemperatureLaw;
pub const Stages = tables.Stages;
pub const ProcessCorner = tables.ProcessCorner;
pub const CornerValues = tables.CornerValues;
pub const CornerEdit = tables.CornerEdit;
pub const Sensitivity = tables.Sensitivity;
pub const SensitivityParameter = tables.SensitivityParameter;
pub const Extraction = tables.Extraction;
pub const Reduction = tables.Reduction;
pub const ExtractionKind = tables.ExtractionKind;
pub const Resistance = tables.Resistance;
pub const ResistanceModel = tables.ResistanceModel;
pub const RuleSpec = tables.RuleSpec;
pub const ParamValue = tables.ParamValue;
pub const NamedValue = tables.NamedValue;
pub const RuleTable = tables.RuleTable;
pub const Connectivity = tables.Connectivity;
pub const Waiver = tables.Waiver;
pub const KeyedWaiver = tables.KeyedWaiver;
pub const WaiverKey = tables.WaiverKey;
pub const PathReport = tables.PathReport;
pub const DeviceRecognition = tables.DeviceRecognition;
pub const DeviceValue = tables.DeviceValue;
pub const DeviceKind = tables.DeviceKind;
pub const DeviceGeometry = tables.DeviceGeometry;
pub const Matching = tables.Matching;
pub const MatchingBasis = tables.MatchingBasis;
pub const MatchingRow = tables.MatchingRow;
pub const LvsControls = tables.LvsControls;
pub const UnusedFilter = tables.UnusedFilter;
pub const ModelParam = tables.ModelParam;
pub const IgnoredPin = tables.IgnoredPin;
pub const Permute = tables.Permute;
pub const SameNets = tables.SameNets;
pub const Swappable = tables.Swappable;
pub const SameCells = tables.SameCells;
pub const LdeWell = tables.LdeWell;
pub const LvsLde = tables.LvsLde;
pub const LvsCount = tables.LvsCount;
pub const LvsRange = tables.LvsRange;
pub const LvsLimit = tables.LvsLimit;
pub const LvsTolerance = tables.LvsTolerance;
pub const LvsTarget = tables.LvsTarget;
pub const ReduceMode = tables.ReduceMode;
pub const LvsReduce = tables.LvsReduce;
pub const ParamFraction = tables.ParamFraction;
pub const ReductionPriority = tables.ReductionPriority;
pub const MergeMode = tables.MergeMode;
pub const MergeOp = tables.MergeOp;
pub const MergeNode = tables.MergeNode;
pub const LvsMerge = tables.LvsMerge;
pub const LvsTrace = tables.LvsTrace;
pub const Subtypes = tables.Subtypes;
pub const FilterAs = tables.FilterAs;
pub const FilterSides = tables.FilterSides;
pub const LvsFilter = tables.LvsFilter;
pub const max_merge_nodes = tables.max_merge_nodes;
pub const max_name_pattern = tables.max_name_pattern;
pub const ProcessStack = tables.ProcessStack;
pub const absoluteUnit = tables.absoluteUnit;
pub const pinNames = tables.pinNames;

pub const LayerTable = layers.LayerTable;
pub const DerivedOp = layers.DerivedOp;
pub const Range = layers.Range;
pub const Patterns = layers.Patterns;
pub const max_cell_selections = layers.max_cell_selections;
pub const Decompose = multi_patterning.Decompose;

pub const DeckSource = source.DeckSource;
pub const DerivedSource = source.DerivedSource;
pub const RuleSource = source.RuleSource;
pub const ParamSource = source.ParamSource;
pub const NamedSource = source.NamedSource;
pub const ConnectivitySource = source.ConnectivitySource;
pub const DeviceSource = source.DeviceSource;
pub const MatchingSource = source.MatchingSource;
pub const DerivedSupplySource = source.DerivedSupplySource;
pub const StackSource = source.StackSource;
pub const CornerSource = source.CornerSource;
pub const LvsSrc = source.LvsSrc;

// ---- tests ----

test {
    _ = @import("lex.zig");
    _ = @import("expr.zig");
    _ = @import("measure.zig");
    _ = @import("props.zig");
    _ = @import("parse/props.zig");
    _ = @import("lower/props.zig");
    _ = @import("include.zig");
    _ = @import("hierarchy.zig");
    _ = @import("recipe.zig");
    _ = @import("pattern.zig");
    _ = @import("layers.zig");
    _ = @import("units.zig");
    _ = @import("kinds.zig");
    _ = @import("print/root.zig").print_layers;
}
