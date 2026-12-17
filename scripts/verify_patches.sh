#!/usr/bin/env bash
# Check that a patch series applies cleanly to a base commit with plain
# `git am` (no 3-way), on a throwaway branch, and optionally that the result
# matches an expected tree. Leaves the current branch and working tree as
# they were; the throwaway branch is deleted.
#
# Usage: verify_patches.sh <base> <expected-tree-ish|-> <patch>...
#   e.g. verify_patches.sh e8fd53aaf6b02 tmp-rebase-LRHC-1^{tree} 00*.patch

set -euo pipefail

base="${1:?usage: verify_patches.sh <base> <expected|-> <patch>...}"
expected="${2:?}"
shift 2

if [ -n "$(git status --porcelain --untracked-files=no)" ]; then
	echo "Working tree has tracked changes; commit or set them aside first." >&2
	exit 2
fi

original="$(git symbolic-ref --quiet --short HEAD || git rev-parse HEAD)"
branch="tmp-verify-$$"

cleanup() {
	git am --abort >/dev/null 2>&1 || true
	git switch -q "$original"
	git branch -q -D "$branch" >/dev/null 2>&1 || true
}
trap cleanup EXIT

git switch -q -c "$branch" "$base"

if ! git am -q "$@"; then
	echo "FAIL: series does not apply with plain git am" >&2
	exit 1
fi

echo "OK: $# patches apply cleanly to $base"

if [ "$expected" != "-" ]; then
	if [ "$(git rev-parse HEAD^{tree})" = "$(git rev-parse "$expected")" ]; then
		echo "OK: result matches $expected"
	else
		echo "FAIL: result differs from $expected:" >&2
		git diff --stat HEAD "$expected" >&2
		exit 1
	fi
fi
