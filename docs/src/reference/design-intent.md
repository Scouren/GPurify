# Design intent file

Some ERC rules need facts about the chip that no process deck can know: its supply voltages, its
power states, its power domains and their protection cells, and the limits each net must meet. You
state them in a JSON file, or as IEEE 1801 UPF or Si2 CPF power intent, and pass the file with
`--intent`. The extension picks the reader: `.upf` and `.cpf` (in any case) are read as UPF and CPF
(see [UPF and CPF](#upf-and-cpf)), anything else as JSON. This page lists every field of the JSON
file; the UPF and CPF readers give the same intent the JSON spelling of it gives.

```sh
gpurify erc layout.gds --deck process.deck --intent intent.json
gpurify erc layout.gds --deck process.deck --intent top.upf
```

## A complete file

```json
{
  "temperature_c": 105,
  "domains": {
    "core": { "voltage_mv": 1800 },
    "io":   { "voltage_mv": 3300 }
  },
  "supplies": [
    { "net": "VDD",    "domain": "core", "role": "power" },
    { "net": "VSS",    "domain": "core", "role": "ground" },
    { "net": "VDDIO",  "domain": "io",   "role": "power" },
    { "net": "VDD_SW", "domain": "core", "role": "power" }
  ],
  "limits": [
    { "net": "VDD", "max_drop_mv": 90, "max_drop_fraction": 0.05,
      "max_overvoltage_mv": 100, "budget_current_ua": 2000,
      "rms_current_ua": 1500, "peak_current_ua": 4000, "frequency_mhz": 100,
      "dynamic": { "max_drop_mv": 180, "toggle_rate": 0.2,
                   "clock_period_ps": 2000, "rise_time_ps": 100,
                   "decap_pf": 50 } }
  ],
  "states": [
    { "name": "sleep",   "off": ["VDD_SW"] },
    { "name": "disable", "inputs": [{ "net": "EN", "voltage_mv": 0 }] }
  ],
  "net_types": [
    { "type": "pad",      "nets": ["PAD?"] },
    { "type": "gates",    "models": ["nfet", "pfet"], "pins": ["g"] },
    { "type": "not_nfet", "models": ["!", "nfet"] }
  ],
  "type_sets": [
    { "set": "io_nets", "types": ["pad", "gates"] }
  ],
  "power_domains": [
    { "name": "PD_TOP", "power": "VDD",    "ground": "VSS" },
    { "name": "PD_SW",  "power": "VDD_SW", "ground": "VSS", "elements": ["sw_*"] }
  ],
  "switches": [
    { "name": "sw", "input": "VDD", "output": "VDD_SW", "control": ["EN"] }
  ],
  "isolation": [
    { "name": "iso", "domain": "PD_SW", "supply": "VDD", "enable": "ISO_EN" }
  ],
  "retention": [
    { "name": "ret", "domain": "PD_SW", "supply": "VDD", "save": "SAVE", "restore": "RESTORE" }
  ],
  "cells": {
    "isolation": ["iso_*"], "retention": ["ret_*"], "level_shifter": ["ls_*"],
    "always_on": ["ao_*"], "power_switch": ["hdr_*"]
  }
}
```

Every section is optional. Each field's unit is in its name: `_mv` millivolts, `_ua` microamperes,
`_ps` picoseconds, `_pf` picofarads, `_mhz` megahertz, `_c` degrees Celsius. Numbers are plain
JSON numbers.

GPurify reads the file strictly. An unknown key, a key given twice, or a value of the wrong type
refuses the file with its line and column, so a misspelt limit cannot silently switch a rule off:

```text
error: intent bad_intent.json: Malformed
  malformed intent file: UnknownField at line 1 column 132
```

## Nets

Every net in the file is named by the text labels of the layout (see
[Connectivity](deck/connectivity.md#labels)). A net the file names that the layout has no label for
is not in the run. If its label is there but lies on no shape, the rules that need intent report
`refused` and name the label. When none of the file's supplies and limited nets is in the layout, the rules
that need intent report `skipped`, as if no file had been given.

## temperature_c

The junction temperature, in °C, that the `electromigration`, `em_thermal` and `reliability` rules
derate to. It must be above absolute zero. Without it, those rules use the deck's
[`temperature`](deck/extraction.md#temperature) line; with neither, they are refused.

## domains

```json
"domains": { "core": { "voltage_mv": 1800 } }
```

An object of named voltage domains, each with its nominal voltage in mV, `voltage_mv`, any finite
number. A file declares at most 64 domains, and every domain needs at least one supply net.

## supplies

```json
"supplies": [{ "net": "VDD", "domain": "core", "role": "power" }]
```

The supply nets. Each names its net, its domain (declared in `domains`) and its role:

| Role | Voltage | Drop |
|---|---|---|
| `power` | Its domain's voltage | How far it falls |
| `ground` | 0 V | How far it rises (ground bounce) |

A net is listed once. Give every separately powered supply its own domain: each power net's domain
is the power domain of the signals it drives.

The supplies set the voltages the overstress and domain rules check. Every other net can reach
anything between the lowest and highest supply connected to it through transistor channels,
resistors, diodes and bipolar transistors; gates and capacitors pass nothing. A transistor whose
`device` row states `on_gate_min` or `on_gate_max` passes voltage only while its gate can turn it
on (see [Devices](deck/devices.md#gate-conditions)). The supplies also orient each transistor
channel for `multiple_drivers` and `tie_high_low`.

### feeds

```json
"supplies": [{ "net": "VDD", "domain": "core", "role": "power",
               "feeds": [{ "name": "pad_w", "x_um": 0, "y_um": 0.5, "max_current_ua": 3000 },
                         { "name": "bump_e", "x_um": 32, "y_um": 0.5, "resistance_ohm": 0.05,
                           "voltage_mv": 1790 }] }]
```

Where current enters a supply: its pads or bumps. Without `feeds` a supply is fed at one point, the
centre of its highest, then widest, shape. Only the JSON spelling states feeds; a
[UPF or CPF](#upf-and-cpf) intent has none. With them, every grid rule (`ir_drop` and the
electromigration rows) solves each feed as part of one network:

| Field | Unit | Meaning |
|---|---|---|
| `name` | | Unique within the supply; it names the feed in reports |
| `x_um`, `y_um` | µm | The feed point. It taps the supply's shape that contains it (the boundary counts): the highest layer by the `pex` heights, then the largest box |
| `resistance_ohm` | Ω | Series resistance to the source, zero or more; 0 (the default) is an ideal source |
| `voltage_mv` | mV | The source's voltage; the domain's voltage (0 V on a ground) when left out |
| `max_current_ua` | µA | The most current the feed may carry, either way; `ir_drop` reports a feed over it |

A piece of the supply no feed lands on is floating: it is left out of the solve and every grid
rule reports it once, at its first vertex, as 0 feeds against 1. A feed point off every shape of
its supply, or two ideal feeds on one tap, refuses the grid rules.

## limits

```json
"limits": [{ "net": "VDD", "max_drop_mv": 90, "budget_current_ua": 2000 }]
```

The limits each net must meet, one entry per net. Every field but `net` is optional, and every
stated value is a positive, finite number. A limit left out means that net is not checked for it,
never that it is unlimited.

| Field | Unit | Meaning | Read by |
|---|---|---|---|
| `max_drop_mv` | mV | The largest static drop allowed at any node: for a power net how far it falls, for a ground how far it rises | `ir_drop` |
| `max_drop_fraction` | fraction | The same, as a fraction of the domain's voltage, for either role | `ir_drop` |
| `max_overvoltage_mv` | mV | How far a node may rise above its supply | `ir_drop` |
| `budget_current_ua` | µA | The net's total current, shared evenly by its loads | The power-grid and electromigration rules |
| `rms_current_ua` | µA | The net's RMS current, shared among its loads as the budget is | `em_rms` |
| `peak_current_ua` | µA | The net's peak current, shared the same way | `em_peak` |
| `frequency_mhz` | MHz | The frequency the net switches at, which picks the row of a table that states several | `em_rms`, `em_peak` |
| `dynamic` | object | The net's worst clock cycle (below) | `dynamic_ir_drop` |

Each limit is checked on its own: a net with both `max_drop_mv` and `max_drop_fraction` must meet
both. With `max_drop_fraction 0.05` on a 1800 mV domain, a drop above 90 mV fails. The loads of the
RMS and peak currents are taken to draw one waveform in phase. A current budget on a net that no
device terminal reaches is refused rather than ignored, because zero current would pass every
limit.

### dynamic

```json
"dynamic": { "max_drop_mv": 180, "toggle_rate": 0.2, "clock_period_ps": 2000,
             "rise_time_ps": 100, "decap_pf": 50 }
```

What `dynamic_ir_drop` simulates on the net: in its worst clock cycle every load switches at once,
each drawing its share of `budget_current_ua` over the fraction of cycles it switches in, as a
triangular pulse, while the decoupling capacitance holds the net up.

| Field | Unit | Meaning |
|---|---|---|
| `max_drop_mv` | mV | The limit on the static drop plus the cycle's dynamic drop. Required. |
| `toggle_rate` | fraction | The fraction of cycles a load switches in, above 0 and at most 1. Required. |
| `clock_period_ps` | ps | The clock period. Required. |
| `rise_time_ps` | ps | The width of each current pulse, at most the clock period. Required. |
| `decap_pf` | pF | Decoupling capacitance on the net, zero or more. Defaults to 0. |

A `dynamic` entry needs the net's `budget_current_ua` beside it, since that is the charge it
switches.

## states

```json
"states": [
  { "name": "sleep",   "off": ["VDD_SW"] },
  { "name": "disable", "inputs": [{ "net": "EN", "voltage_mv": 0 }] }
]
```

The power states `undriven_gate`, `missing_isolation` and `power_switch` read. Each state has a
unique `name`, and lists the supplies switched `off` and the `inputs` held at a voltage while it
lasts. Every supply not in `off` stays on.

- In a state, a switched-off supply holds no voltage, and a held input is a supply at its voltage
  (a ground when it is 0 mV).
- Voltages are propagated again for each state, gate conditions included, so a disabled tristate
  driver leaves its output floating.
- A state turns off only declared supplies, and holds an input once.

## net_types

```json
"net_types": [
  { "type": "pad",      "nets": ["PAD?"] },
  { "type": "gates",    "models": ["nfet", "pfet"], "pins": ["g"] },
  { "type": "not_nfet", "models": ["!", "nfet"] }
]
```

Net types for the `net_type` rule, after the net types of Mentor's PERC patent (US 2010/0306720 A1).
Each entry names a `type` and assigns it one of two ways:

- **By name:** `nets` lists net names, each matched against the whole of a net's label. `?` matches
  any run of characters. `lvsPower` and `lvsGround` stand for the declared power and ground
  supplies, and `lvsOutline` for every labelled net.
- **By device:** `models` lists device models, and the type goes to the nets on those devices'
  `pins`, or on every pin when `pins` is left out. A leading `"!"` in `models` means every model
  but the ones listed. Pins are `g`, `s`, `d`, `b` (MOS), `c`, `b`, `e` (bipolar), and `pos`,
  `neg`.

An entry states `nets` or `models`, never both and never neither. A net can have several types.

## type_sets

```json
"type_sets": [{ "set": "io_nets", "types": ["pad", "gates"] }]
```

A type set is the union of its types, for the `net_type` rule's conditions. A set may name types
and earlier sets, and its own name may not repeat a type's or another set's. A file declares at
most 64 types and sets together.

## power_domains

```json
"power_domains": [{ "name": "PD_SW", "power": "VDD_SW", "ground": "VSS", "elements": ["sw_*"] }]
```

The power domains of IEEE 1801: a set of cells and the primary supplies they run on. Each has a
unique `name`, its primary `power` and `ground` (declared supplies of those roles; either may be
left out), and `elements`, the device models of its cells. A device belongs to the first domain
(by name) one of whose `elements` matches its model; `*` matches any run of characters and `?` one.
The layout carries no cell instances, only devices: give each cell's transistors their own model
with the deck's `.in_cells` derived layers (see [Layers](deck/layers.md)) and name those models
here. `domain_supply` reads the domains.

## switches

```json
"switches": [{ "name": "sw", "input": "VDD", "output": "VDD_SW", "control": ["EN"] }]
```

The power switches: a unique `name`, the always-on `input` supply, the switched `output` supply
(the virtual net; a different declared supply of the same role) and the `control` nets. A switch's
output counts as switched for `always_on_supply` and `power_switch` even when no power state turns
it off.

## isolation and retention

```json
"isolation": [{ "name": "iso", "domain": "PD_SW", "supply": "VDD", "enable": "ISO_EN" }],
"retention": [{ "name": "ret", "domain": "PD_SW", "supply": "VDD", "save": "SAVE", "restore": "RESTORE" }]
```

The isolation and retention strategies of a power domain: a `name` unique within its `domain` (a
declared power domain), the `supply` its cells run on (a declared power supply), and the isolation
`enable` net or the retention `save` and `restore` nets, each optional. `isolation_supply` and
`retention_supply` read them.

## cells

```json
"cells": { "isolation": ["iso_*"], "always_on": ["ao_*"] }
```

The device models of each kind of power-management cell, as globs: `isolation`, `retention`,
`level_shifter`, `always_on` and `power_switch`. A device whose model several kinds match takes
the first in that order. `always_on_supply` reads the always-on cells; `domain_supply` checks only
cells of no kind; `missing_isolation` and `missing_level_shifter` exempt isolation and level-shifter
cells as they exempt their rows' own models; `power_switch` examines power-switch cells besides its
row's models.

## UPF and CPF

`--intent top.upf` reads IEEE 1801 power intent, `--intent top.cpf` Si2 CPF. Each command is
lowered into the tables above; the run is the run the JSON spelling of the same intent gives. A
command, option or form the reader does not lower is refused by name with its file, line and a
code, never skipped:

```text
error: intent top.upf: Refused
  top.upf:12: E201 create_logic_port: a command this reader does not lower
```

The readers were written from public tutorials and vendor application notes, not from the
standards' text. Where those leave a meaning open, the reader refuses the form rather than guess;
the forms marked *unconfirmed* below are the readers' reading.

### The Tcl the readers read

Commands of words, one per line or `;`-separated; `#` comments; `{...}` and `"..."` grouping; a
backslash at the end of a line continuing it; `-option value` in any order around the positional
words. `set name value` with a literal value, then `$name` or `${name}`, substitutes. Command
substitution `[...]`, and every Tcl command that computes (`proc`, `if`, `foreach`, `source`, ...),
are refused.

### UPF

The edition read is IEEE 1801-2015 (UPF 3.0); `upf_version` 1.0 to 3.1 is accepted. The forms
read are also 1801-2009's and -2013's, except `add_power_state -supply_expr` (2013 on); 1801-2018
changes none of them.

| Command | Lowered to |
|---|---|
| `upf_version`, `set_design_top` | nothing; `set_scope` only `.` or `/` |
| `load_upf file` | the file read in place, relative to the file naming it, at most 16 deep |
| `create_supply_net`, `create_supply_port`, `connect_supply_net -ports` (`-pins` read, not lowered) | `supplies` |
| `add_port_state port -state {name off\|v\|{min nom max}}` | each net's ON voltage, and the state names a PST row uses |
| `create_supply_set -function {power\|ground net}`, `associate_supply_set -handle PD.primary` | a domain's primary supplies |
| `create_power_domain [-elements] [-include_scope] [-supply {primary set}]`, `set_domain_supply_net` | `power_domains` |
| `create_power_switch` (one input port), `map_power_switch` | `switches`, `cells.power_switch` |
| `create_pst`, `add_pst_state` | `states`: a row turns off the supplies whose named state is `off` |
| `add_power_state set\|PD.primary -state {name -supply_expr {...}}` | `power == OFF`: a state turning that power off; `FULL_ON` voltages: ON voltages |
| `set_isolation`, `set_isolation_control`, `map_isolation_cell` | `isolation`, `cells.isolation` |
| `set_retention`, `set_retention_control`, `map_retention_cell` | `retention`, `cells.retention` |
| `set_level_shifter`, `map_level_shifter_cell`, `use_interface_cell` | `cells.level_shifter` (or `isolation`, by the strategy named) |
| `define_isolation_cell`, `define_retention_cell`, `define_level_shifter_cell`, `define_always_on_cell`, `define_power_switch_cell -cells` | `cells` |

`set_design_attributes` and `set_port_attributes` are refused: no attribute they set is lowered.

### CPF

The edition read is CPF 1.1; `set_cpf_version` 1.0 to 2.0 is accepted. One flat design: a second
`set_design` before `end_design` is refused.

| Command | Lowered to |
|---|---|
| `set_design`, `end_design`, `set_hierarchy_separator`, `include` | the file's frame; `include` reads in place |
| `create_power_nets`, `create_ground_nets [-voltage v]` | `supplies`, their roles as declared |
| `create_power_domain -name [-default] [-instances]`, `update_power_domain -primary_power_net -primary_ground_net` | `power_domains` (`-instances` are model globs, as `elements`) |
| `create_nominal_condition -name -voltage [-ground_voltage] [-state on\|off]` | a condition at 0 V or `off` turns a domain off |
| `create_power_mode -name -domain_conditions {PD@c ...}` | one state: the primary power of each domain off in it is off; on conditions give ON voltages |
| `create_power_switch_rule -external_power_net\|-external_ground_net`, `update_power_switch_rule` | `switches` (output: the domain's primary power or ground), `cells.power_switch` |
| `create_isolation_rule -from -to -isolation_condition [-secondary_domain]`, `update_isolation_rules` | `isolation`; supply: the secondary domain's primary power, else that of the `-location` domain (`to` by default) |
| `create_state_retention_rule -domain -save_edge -restore_edge -secondary_domain`, `update_state_retention_rules` | `retention`, supplied by the secondary domain's primary power |
| `create_level_shifter_rule`, `update_level_shifter_rules -cells` | `cells.level_shifter` |
| `define_*_cell -cells` | `cells` |
| `define_library_set`, `update_nominal_condition`, `create_global_connection` | read, not lowered |

*Unconfirmed*, refused rather than guessed: a power mode that leaves out a domain (whether it is
then off), a retention rule without `-secondary_domain` (its default supply), a nominal condition
in `standby`, and conditions other than one net or its negation (`!net`).

### How the intent is lowered

- A supply net's voltage is the one ON voltage its port states (CPF: its `-voltage` or the
  conditions of the domains it is primary to) give it; a switch output with none takes its input's.
  Two ON voltages on one net are refused (E301): the table holds one voltage per net.
- A net used as a ground (a domain's or supply set's ground; CPF: `create_ground_nets`) is a
  ground at 0 V, a net used as a power is a power, and an unused one is a ground when its voltage is
  0 V. A power with no voltage anywhere is refused (E306).
- Voltage domains group the power nets by voltage and are named for it, `1800mV`. A ground joins
  the domain of the highest-voltage power it is paired with (as a domain's primaries or in a supply
  set), or `0mV`: so a ground shared by a 1.8 V and a 1.2 V domain carries the 1.8 V nominal, as a
  JSON file has to put it in one domain.
- Power states keep the file's order and names (`SET.STATE` for an `add_power_state` state).
- No supply has [`feeds`](#feeds): neither format places a pad or bump on the layout, so each
  supply is fed at its default point. A design whose grid rules need its feeds states its intent
  in JSON.

A file with `-elements`, an isolation or retention strategy's supply, or a strategy's control
named by an instance path or a logic port is refused or kept as written: the checks key every name
to a layout label or a device model.

### Codes

| Code | Error | Meaning |
|---|---|---|
| E101 | `Malformed` | an unbalanced brace or quote |
| E102 | `Refused` | command substitution `[...]` |
| E103 | `Malformed` | `$name` with no literal `set` before it |
| E104 | `Refused` | a Tcl command that computes |
| E105 | `Malformed` | characters right after a closing brace or quote |
| E106 | `Malformed` | a list value whose braces or quotes do not balance |
| E201 | `Refused` | a command outside the subset read |
| E202 | `Refused` | an option the reader does not lower |
| E203 | `Malformed` | an option with no value |
| E204 | `Malformed` | an option given twice |
| E205 | `Malformed` | a required option left out |
| E206 | `Malformed` | the wrong number of positional words |
| E207 | `Malformed` | a value of the wrong form |
| E301 | `Refused` | a form read but not lowered (two ON voltages on one net, more than 64 distinct supply voltages, ...) |
| E302 | `Malformed` | a reference to an object never declared |
| E303 | `Malformed` | an object declared twice |
| E304 | `Malformed` | two statements that contradict |
| E305 | `Refused` | files nested deeper than 16 |
| E306 | `Malformed` | a power supply with no ON voltage |

Only one `--intent` is read: several UPF files are one intent through `load_upf` (CPF:
`include`).

## Which rules need intent

The ERC rules that read voltages, currents or power states report `skipped` without a usable
intent file, never clean. Among them are the voltage rules (`gate_oxide`, `drain_source`,
`well_bias`, `hv_domain`, `missing_level_shifter`, `domain_crossing`, `voltage_space`,
`dielectric_field`, `hv_tag`), the power-grid and electromigration rules (`ir_drop`,
`dynamic_ir_drop`, `em_current_density`, `electromigration`, `em_rms`, `em_peak`, `em_thermal`,
`reliability`), the state rules (`undriven_gate`, `missing_isolation`, `power_switch`), and the
power-intent rules (`retention_supply`, `isolation_supply`, `always_on_supply`, `domain_supply`),
which also skip without the strategies, cells or domains they read. Each rule's entry on the
[ERC checks](erc/README.md) page says what it reads.

With `rule TIE tie_high_low()` and `rule OX gate_oxide(; models: ["nfet"], max: 1.98V)` in the
deck of the [Devices example](deck/devices.md#example), run without `--intent`:

```text
rules:
  TIE: skipped, no design intent was supplied, examined 0 shapes, found 0 violations
  OX: skipped, no design intent was supplied, examined 0 shapes, found 0 violations
...
```

> [!WARNING]
> A rule reported `skipped` for want of intent looked at nothing, and the run fails. Check that
> the file's net names match the layout's labels exactly.

## Refusals

GPurify refuses the file, and the run, with the reason:

| Refusal | Cause |
|---|---|
| `Refused` | A UPF or CPF command, option or form the reader does not lower (see [Codes](#codes)) |
| `Malformed` | Not JSON of this schema; more than 64 domains; a voltage, temperature or held input that is not a finite number; a supply naming an undeclared domain; two `limits` entries for one net; a `dynamic` entry without a budget, with a toggle rate above 1 or a rise longer than the period; a state repeating a name, turning off an undeclared supply or holding an input twice; a net type with both or neither of `nets` and `models`, an unknown pin, or no model; a type set naming an unknown type; more than 64 types and sets; a power domain, switch or strategy repeating a name, naming an undeclared domain or a supply of the wrong role; a UPF or CPF file that is not the Tcl the readers read or states a contradiction (see [Codes](#codes)); a feed with no name, a name repeated within its supply, a point that is not finite, or a resistance that is negative or not finite |
| `DomainConflict` | A net listed more than once in `supplies` |
| `DomainWithoutSupply` | A declared domain with no supply net |
| `BadLimit` | A stated limit, or a feed's `max_current_ua`, that is zero, negative or not finite |

```text
error: intent bad2.json: DomainWithoutSupply
  domain io has no supply net
```
