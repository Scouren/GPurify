# TESTING.md

The tiers, their budgets and the command each runs. What an oracle is and how
a test goes red first are in [AGENTS.md](AGENTS.md). Commands run inside
`nix develop -c`.

| Tier | When | Command | Budget |
|---|---|---|---|
| edit | while you work | `zig build test-<module> -Dgpu=false`, with `-Dtest-filter=<text>` | seconds to 3 min |
| default | before a merge, by hand | `zig build test -Dgpu=false` (Debug) | 15 min on 4 idle cores |
| device | before a merge, by hand; also in `test.yml` | `zig build -Dcuda-arch=sm_75`: both backends' kernels compile. Without the option a machine with no NVIDIA card leaves CUDA out | 1 min |
| merge gate | `test.yml`, every pull request | `zig build test -Doptimize=ReleaseSafe -Dslow-tests=false` | 15 min of tests; the job stops at 60 |
| slow | `nightly.yml` | `zig build test -Doptimize=ReleaseSafe -Dslow-tests=true` | 6 h with the fuzzing and the thread-count check |
| comparisons | `nightly.yml` | `zig build test -Dcomparison-tests=true` in `nix develop .#comparison` | 4 h |
| GPU | `nightly.yml`, where a runner has a card | `zig build test -Doptimize=ReleaseSafe -Dgpu-tests=true` | 2 h |

`-Dslow-tests` is on by default outside Debug, so a plain ReleaseSafe run is
the slow tier.

By hand, hold a deck to its foundry ledger in ReleaseSafe, one deck per run
(`-Dtest-filter="foundry ledger: gf180mcu"`): GPurify's own checks on the
foundry's structures take most of a Debug run, over half an hour for
gf180mcu, against ten minutes and a compile in ReleaseSafe.

A PDK's devices are a table, `tests/xcheck/<deck>.devices.tsv`: each one the
foundry ships a layout of, as the foundry's LVS deck extracts it and as ours
does. `-Dcomparison-tests=true -Dtest-filter="device table"` measures it whole,
and a row that changes fails. A new foundry library gets its rows here before
its cells are run.

## Keeping the default tier in budget

- One test takes at most about 30 s of CPU in Debug. Draw the smallest layout
  that still reaches the case; the size and the seed count that take longer go
  behind `if (paths.slow_tests)`. A seed that once found a bug always runs.
- A whole test in the slow tier is declared in the default build too and
  returns at its first line, so its name stays in the list.
- Shrinking a test needs proof: plant the fault it guards against and see it
  fail.
- `zig build test-bins --prefix <dir>` installs the test binaries. One of them
  run by hand prints each test's name as it starts and ends:

      <dir>/test/gpurify-suite 2>&1 | ts -s

- Judge cost by CPU time. A suite's wall time depends on what else runs.

## How the suites run

`tests/test_runner.zig` wraps Zig's own runner. The build starts the big
suites as several processes at once, each with `GPURIFY_TEST_SHARD=k/n` and the
tests whose index is `k` modulo `n`; a run with `-Dtest-filter` is one process.
`build.zig` holds the number of shards per suite.

The testing allocator records no stack traces, because unwinding the stack at
every allocation was most of the Debug run time. It still fails a test that
leaks or writes after a free. To see where the leaked block came from:

    zig build test-<module> -Dgpu=false -Dalloc-traces=true -Dtest-filter=<test>
