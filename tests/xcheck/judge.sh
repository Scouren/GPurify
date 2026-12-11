#!/usr/bin/env bash
# Judges one `zig build test ... --summary all` log by test names against
# a known-failures list (tests/xcheck/known_failures.tsv: one test name per
# line, then its reason and what removes it). Passes, exit 0, only when the
# set of failed test names equals the list's. Fails, exit 1, and says why:
#   - a failed test not in the list (listed);
#   - a listed test that did not fail (listed: delete its line);
#   - any other error: a compile error, a crash or killed test, a build
#     step that failed outside a test (each line shown);
#   - no test results: no `Build Summary`, or one with no tests;
#   - a leaked, skipped, crashed or timed-out test in the summary;
#   - a failed-test count the names do not account for, or an exit code
#     that disagrees with the names.
#
#   tests/xcheck/judge.sh <known_failures.tsv> <log> <zig build exit code>
set -euo pipefail
export LC_ALL=C
known=${1:?usage: tests/xcheck/judge.sh <known_failures.tsv> <log> <exit code>}
log=${2:?usage: tests/xcheck/judge.sh <known_failures.tsv> <log> <exit code>}
code=${3:?usage: tests/xcheck/judge.sh <known_failures.tsv> <log> <exit code>}
bad=0
indent() { while IFS= read -r line; do printf '  %s\n' "$line"; done; }

summary=$(grep -E '^Build Summary: ' "$log" | tail -n 1 || true)
if [ -z "$summary" ]; then
  echo "judge: $log has no Build Summary: the build did not finish, so there are no results"
  exit 1
fi
tests=$(sed -nE 's#.* ([0-9]+)/([0-9]+) tests passed.*#\1 \2#p' <<<"$summary")
read -r passed total <<<"${tests:-0 0}"
if [ "$total" -eq 0 ]; then
  echo "judge: no test ran: $summary"
  exit 1
fi
reported=$(sed -nE 's#.* tests passed \(([0-9]+) failed\).*#\1#p' <<<"$summary")
reported=${reported:-0}
if grep -qE 'leaked|skipped|crashed|timed out' <<<"$summary"; then
  echo "judge: a test leaked, skipped, crashed or timed out: $summary"
  bad=1
fi

# Every error line must be a named test failure; anything else is a
# compile error, a crash, a killed process or a failed build step.
others=$(grep -E "^error: |: error: " "$log" | grep -vE "^error: '.+' failed:$" || true)
if [ -n "$others" ]; then
  echo "judge: errors that are not a named test failure:"
  indent <<<"$others"
  bad=1
fi

failed=$(sed -nE "s/^error: '(.+)' failed:$/\1/p" "$log" | sort -u)
expected=$({ grep -v '^#' "$known" || true; } | cut -f1 | sed '/^$/d' | sort -u)
nfailed=$(sed '/^$/d' <<<"$failed" | wc -l)
if [ "$nfailed" -ne "$reported" ]; then
  echo "judge: the summary counts $reported failed tests, the log names $nfailed: $summary"
  bad=1
fi
unexpected=$(comm -23 <(echo "$failed") <(echo "$expected") | sed '/^$/d')
fixed=$(comm -13 <(echo "$failed") <(echo "$expected") | sed '/^$/d')
if [ -n "$unexpected" ]; then
  echo "judge: failed, and not in $known:"
  indent <<<"$unexpected"
  bad=1
fi
if [ -n "$fixed" ]; then
  echo "judge: in $known, but did not fail (delete its line):"
  indent <<<"$fixed"
  bad=1
fi
if [ "$code" -eq 0 ] && [ "$nfailed" -gt 0 ]; then
  echo "judge: exit code 0, yet $nfailed tests failed"
  bad=1
fi
if [ "$code" -ne 0 ] && [ "$nfailed" -eq 0 ]; then
  echo "judge: exit code $code with no named test failure"
  bad=1
fi
if [ "$bad" -ne 0 ]; then exit 1; fi
echo "judge: $passed/$total tests passed; the $nfailed failures are exactly the $known list"
