#!/usr/bin/env bash
# Checks out every repository tests/foundry/pdks.tsv pins (or only those
# named after the root) at its pinned commit, sparse, one at a time, as
# <root>/<name>-<commit>: the layout the foundry-ledger harness
# (tests/foundry/decks.zig) reads under -Dcomparison-tests=true with
# -Dfoundry-root=<root>. Nothing of them enters the repository.
#
#   tests/foundry/fetch.sh <root> [name ...]
#
# An existing checkout at the right commit is kept, its sparse paths set to
# the pinned ones; one at another commit fails, never moves. A root, or a
# checkout to fetch in it, that is a symbolic link fails before anything is
# written: what it points at is another's copy.
set -euo pipefail -f # -f: the sparse paths hold globs for git, not the shell
root=${1:?usage: tests/foundry/fetch.sh <root> [name ...]}
shift
pins="$(dirname "$0")/pdks.tsv"
while [ "$root" != / ] && [ "${root%/}" != "$root" ]; do root=${root%/}; done
wanted() { [ -n "$1" ] && { [ -z "$names" ] || printf '%s\n' "$names" | grep -qxF "$1"; }; }
names=$(printf '%s\n' "$@")
own() {
  [ ! -L "$1" ] || { echo "$1 is a symbolic link to $(readlink "$1"): fetch into a folder of its own" >&2; exit 1; }
}
own "$root"
while IFS=$'\t' read -r name _ commit _; do
  wanted "$name" || continue
  own "$root/$name-$commit"
  own "$root/$name-$commit/.git"
done < <(grep -v '^#' "$pins")
mkdir -p "$root"
grep -v '^#' "$pins" | while IFS=$'\t' read -r name url commit paths; do
  wanted "$name" || continue
  dir="$root/$name-$commit"
  if [ -d "$dir/.git" ]; then
    head=$(git -C "$dir" rev-parse HEAD 2>/dev/null || true)
    [ "$head" = "$commit" ] || { echo "$dir is at '$head', not $commit" >&2; exit 1; }
    # The pinned paths may have changed since it was fetched: follow them.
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
