#!/usr/bin/env bash
# Checks out every deck tests/xcheck/svrf_sources.tsv pins (or only those
# named after the root) at its pinned commit, sparse, as
# <root>/<name>-<commit>: the layout the SVRF, PVL and PXL front end's
# comparison tests read under -Dcomparison-tests=true with
# -Dfoundry-root=<root>. Nothing of them enters the repository.
#
#   tests/xcheck/svrf_fetch.sh <root> [name ...]
#
# An existing checkout at the right commit is kept, its sparse paths set to
# the pinned ones; one at another commit fails, never moves.
set -euo pipefail -f # -f: the sparse paths hold globs for git, not the shell
root=${1:?usage: tests/xcheck/svrf_fetch.sh <root> [name ...]}
shift
pins="$(dirname "$0")/svrf_sources.tsv"
mkdir -p "$root"
grep -v '^#' "$pins" | while IFS=$'\t' read -r name url commit paths _licence _language; do
  [ -n "$name" ] || continue
  if [ $# -gt 0 ] && ! printf '%s\n' "$@" | grep -qx "$name"; then continue; fi
  dir="$root/$name-$commit"
  if [ -d "$dir/.git" ]; then
    head=$(git -C "$dir" rev-parse HEAD 2>/dev/null || true)
    [ "$head" = "$commit" ] || { echo "$dir is at '$head', not $commit" >&2; exit 1; }
    # shellcheck disable=SC2086 # the paths column is a space-separated list
    GIT_LFS_SKIP_SMUDGE=1 git -C "$dir" sparse-checkout set --no-cone $paths
    echo "kept $dir"
    continue
  fi
  echo "fetching $name at $commit"
  GIT_LFS_SKIP_SMUDGE=1 git clone -q --depth 1 --filter=blob:none --no-checkout "$url" "$dir"
  # shellcheck disable=SC2086 # the paths column is a space-separated list
  git -C "$dir" sparse-checkout set --no-cone $paths
  GIT_LFS_SKIP_SMUDGE=1 git -C "$dir" fetch -q --depth 1 --filter=blob:none origin "$commit"
  GIT_LFS_SKIP_SMUDGE=1 git -C "$dir" checkout -q FETCH_HEAD
done
