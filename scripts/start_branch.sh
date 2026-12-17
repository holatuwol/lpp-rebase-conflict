#!/usr/bin/env bash
# Put the worktree on the branch <TICKET>-<release tag>, starting at that
# release tag (for example LPE-18145-7.4.13-u92 at 7.4.13-u92), so the
# rebase begins from the release the conflict is on.
#
# - Fetches the tag from the upstream remote when it is not local.
# - Already on the branch: checks that the tag is under it and stops.
# - The branch exists: switches to it if the tag is under it, never moves it.
# - Otherwise: creates it at the tag (no upstream tracking) and switches.
# Untracked and ignored files (the .patch series) stay in place.
#
# Usage: start_branch.sh <TICKET> <release tag>
#   e.g. start_branch.sh LPE-18145 7.4.13-u92
# Last line on success: BRANCH <branch> <tag> <tag commit>
# Exit 2: tracked changes in the working tree. Exit 3: the branch exists but
# does not contain the tag, or is checked out in another worktree.

set -euo pipefail

ticket="${1:?usage: start_branch.sh <TICKET> <release tag>}"
tag="${2:?usage: start_branch.sh <TICKET> <release tag>}"
branch="${ticket}-${tag}"

if ! git rev-parse -q --verify "refs/tags/${tag}" >/dev/null; then
	echo "Fetching tag ${tag} from upstream" >&2
	git fetch -q --no-tags upstream "refs/tags/${tag}:refs/tags/${tag}"
fi

tag_commit="$(git rev-parse "refs/tags/${tag}^{commit}")"
current="$(git symbolic-ref --quiet --short HEAD || true)"

if [ "${current}" = "${branch}" ]; then
	if ! git merge-base --is-ancestor "${tag_commit}" HEAD; then
		echo "Already on ${branch}, but ${tag} is not in its history" >&2
		exit 3
	fi

	echo "BRANCH ${branch} ${tag} ${tag_commit}"
	exit 0
fi

if [ -n "$(git status --porcelain --untracked-files=no)" ]; then
	echo "Working tree has tracked changes on ${current:-detached HEAD}; commit or set them aside first" >&2
	git status --short --untracked-files=no >&2
	exit 2
fi

if git rev-parse -q --verify "refs/heads/${branch}" >/dev/null; then
	if ! git merge-base --is-ancestor "${tag_commit}" "refs/heads/${branch}"; then
		echo "Branch ${branch} exists but does not contain ${tag}; not touching it" >&2
		exit 3
	fi

	if ! git switch -q "${branch}"; then
		echo "Could not switch to ${branch} (is it checked out in another worktree? see git worktree list)" >&2
		exit 3
	fi
else
	git switch -q --no-track -c "${branch}" "${tag_commit}"
fi

echo "BRANCH ${branch} ${tag} ${tag_commit}"
