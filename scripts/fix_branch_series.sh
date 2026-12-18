#!/usr/bin/env bash
# For a failed fix on patcher.liferay.com (FAILED_FIX from patcher_fix.py): fetch
# the branch it names (Committish on Git Remote URL) and write its commits on
# top of the release tag as a numbered git format-patch series.
#
# Usage: fix_branch_series.sh <fix id> <git remote url> <committish> <base tag> [<output dir>]
#
# Fetches only that branch (or commit), read-only, into refs/lpp-failed/<fix id>;
# it adds no remote and touches no branch. Lists the commits <base tag>..that ref.
# With an output dir, also writes them there with git format-patch.
#
# Prints SERIES refs/lpp-failed/<fix id> <count>. Exits with 1 when the branch
# cannot be fetched or has no commits over the tag, and with 3 when the branch
# does not contain the tag (it was made on another code line: its merge base is
# printed, and nothing is written).

set -euo pipefail

fix_id="${1:?usage: fix_branch_series.sh <fix id> <git remote url> <committish> <base tag> [<output dir>]}"
remote_url="${2:?git remote url}"
committish="${3:?committish}"
base="${4:?base tag}"
out="${5:-}"
ref="refs/lpp-failed/$fix_id"

if ! git rev-parse -q --verify "refs/tags/$base" >/dev/null; then
	git fetch -q --no-tags upstream "refs/tags/$base:refs/tags/$base"
fi

if ! git fetch -q --no-tags "$remote_url" "+refs/heads/$committish:$ref" 2>/dev/null &&
	! git fetch -q --no-tags "$remote_url" "+$committish:$ref"; then
	echo "cannot fetch $committish from $remote_url" >&2
	exit 1
fi

if ! git merge-base --is-ancestor "$base" "$ref"; then
	echo "BASE_MISMATCH $ref does not contain $base; merge base $(git merge-base "$base" "$ref" | cut -c1-13) ($(git describe --tags --abbrev=0 "$(git merge-base "$base" "$ref")" 2>/dev/null || echo 'no tag'))"
	exit 3
fi

count=$(git rev-list --count "$base..$ref")

if [ "$count" -eq 0 ]; then
	echo "NO_COMMITS $ref has no commits over $base"
	exit 1
fi

echo "-- $ref ($committish on $remote_url): $count commits over $base"
git log --reverse --format='   %h %ad %an  %s' --date=short "$base..$ref"

if [ -n "$out" ]; then
	git format-patch -q -o "$out" "$base..$ref"
fi

echo "SERIES $ref $count"
