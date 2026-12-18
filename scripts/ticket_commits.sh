#!/usr/bin/env bash
# Find the commits of a ticket that a release lacks, for a patcher Auto Fix:
# an Auto Fix cherry-picks the ticket's commits from master onto the release
# tag, so there is no fix-pack-fix-<id> tag to start from.
#
# Looks in two places, fetching each from the upstream remote:
#   1. release-<YYYY.qN>, the quarterly release branch of the base tag (for
#      2025.q1.17, release-2025.q1), when that branch exists on upstream: it
#      holds the backport someone already made for this code line (often with
#      "For backports only" commits that keep public API), so it is preferred.
#   2. master, otherwise.
# 7.4.13-uNN tags have no release branch; only master is searched.
#
# Commits already in the base tag (same subject) are skipped and listed.
#
# Usage: ticket_commits.sh <TICKET>[,<TICKET>...] <base tag> [<output dir>]
#   e.g. ticket_commits.sh LPD-107169 2025.q1.17 .
# With <output dir>, writes the chosen commits there as a numbered
# git format-patch series (0001-..., in commit order).
# Last line: SERIES <ref> <commit count>, or NO_COMMITS <tickets> (exit 1)
# when neither place has a commit for the tickets.

set -euo pipefail

tickets="${1:?usage: ticket_commits.sh <TICKET>[,<TICKET>...] <base tag> [<output dir>]}"
base="${2:?usage: ticket_commits.sh <TICKET>[,<TICKET>...] <base tag> [<output dir>]}"
out="${3:-}"

if ! git rev-parse -q --verify "refs/tags/${base}" >/dev/null; then
	git fetch -q --no-tags upstream "refs/tags/${base}:refs/tags/${base}"
fi

grep_args=()

IFS=',' read -ra ticket_list <<< "${tickets}"

for ticket in "${ticket_list[@]}"; do
	grep_args+=("--grep=${ticket}([^0-9]|$)")
done

refs=()

if [[ "${base}" =~ ^([0-9]{4}\.q[1-4])\. ]]; then
	release_branch="release-${BASH_REMATCH[1]}"

	if git ls-remote --exit-code --heads upstream "${release_branch}" >/dev/null; then
		git fetch -q --no-tags upstream "+refs/heads/${release_branch}:refs/remotes/upstream/${release_branch}"
		refs+=("upstream/${release_branch}")
	else
		echo "upstream has no ${release_branch} branch" >&2
	fi
fi

git fetch -q --no-tags upstream "+refs/heads/master:refs/remotes/upstream/master"
refs+=("upstream/master")

base_subjects="$(git log --format=%s -E "${grep_args[@]}" "${base}")"

for ref in "${refs[@]}"; do
	commits=()

	while read -r sha; do
		subject="$(git log -1 --format=%s "${sha}")"

		if [ -n "${base_subjects}" ] && grep -qxF -- "${subject}" <<< "${base_subjects}"; then
			echo "SKIP ${sha:0:13} ${subject} (already in ${base})" >&2
			continue
		fi

		commits+=("${sha}")
	done < <(git log --reverse --topo-order --format=%H -E "${grep_args[@]}" "${base}..${ref}")

	echo "-- ${ref}: ${#commits[@]} commits for ${tickets} not in ${base}"

	for sha in "${commits[@]}"; do
		git log -1 --format='   %h %ad %an  %s' --date=short "${sha}"
	done

	if [ "${#commits[@]}" -eq 0 ]; then
		continue
	fi

	if [ -n "${out}" ]; then
		n=1

		for sha in "${commits[@]}"; do
			git format-patch -q -1 --start-number "${n}" -o "${out}" "${sha}"
			n=$((n + 1))
		done
	fi

	echo "SERIES ${ref} ${#commits[@]}"
	exit 0
done

echo "NO_COMMITS ${tickets}"
exit 1
