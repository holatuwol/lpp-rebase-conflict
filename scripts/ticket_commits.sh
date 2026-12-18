#!/usr/bin/env bash
# Find the commits of a ticket that a release lacks, for a patcher Auto Fix:
# an Auto Fix cherry-picks the ticket's commits from master onto the release
# tag, so there is no fix-pack-fix-<id> tag to start from.
#
# Looks in these places, in order, and takes the first that has commits:
#   1. For a quarterly base tag (2025.q1.17): release-<YYYY.qN>, its release
#      branch, when it exists on upstream. It holds the backport someone
#      already made for this code line (often with "For backports only"
#      commits that keep public API), so it is preferred.
#      For a 7.4.13-uNN base tag: the quarterly line that branched from that
#      very update (7.4.13-u92 is where 2023.q3.0 branched), through its
#      release branch when upstream has it, else its latest local tag. Its
#      backport was made for the same code as the update.
#   2. master.
#
# The commits are then cleaned up:
#   - a commit and its revert (Revert "<subject>", or "This reverts commit
#     <sha>") are both dropped, so a series that was reverted and applied
#     again keeps only the second application;
#   - commits whose subject the base tag already has are skipped;
#   - commits that only touch master-only modules (.lfrbuild-master-only,
#     such as the Service Builder templates in portal-tools-service-builder
#     and the Gradle plugins under modules/sdk), release bookkeeping
#     (modules/.releng, artifact.properties) or tests (src/test*, test
#     modules such as captcha-test or *-test-util, modules/test) are skipped, as are
#     release-bookkeeping commits ("prep next", "republished",
#     "artifact:..."): none of it ships in a patch.
# Each dropped commit is listed on stderr with the reason.
#
# Usage: ticket_commits.sh <TICKET>[,<TICKET>...] <base tag> [<output dir>]
#   e.g. ticket_commits.sh LPD-107169 2025.q1.17 .
# With <output dir>, writes the chosen commits there as a numbered
# git format-patch series (0001-..., in commit order).
# Before the last line, prints EXCLUDE <dir>/* for each master-only module
# that a kept commit still touches, for git am --exclude.
# Last line: SERIES <ref> <commit count>, or NO_COMMITS <tickets> (exit 1)
# when no place has a commit for the tickets.

set -euo pipefail

usage='usage: ticket_commits.sh <TICKET>[,<TICKET>...] <base tag> [<output dir>]'
tickets="${1:?${usage}}"
base="${2:?${usage}}"
out="${3:-}"

if ! git rev-parse -q --verify "refs/tags/${base}" >/dev/null; then
	git fetch -q --no-tags upstream "refs/tags/${base}:refs/tags/${base}"
fi

grep_args=()

IFS=',' read -ra ticket_list <<< "${tickets}"

for ticket in "${ticket_list[@]}"; do
	grep_args+=("--grep=${ticket}([^0-9]|$)")
done

release_branch_ref() {
	local branch="release-$1"

	if git ls-remote --exit-code --heads upstream "${branch}" >/dev/null 2>&1; then
		git fetch -q --no-tags upstream "+refs/heads/${branch}:refs/remotes/upstream/${branch}"
		echo "upstream/${branch}"
	fi
}

refs=()

if [[ "${base}" =~ ^([0-9]{4}\.q[1-4])\. ]]; then
	ref="$(release_branch_ref "${BASH_REMATCH[1]}")"

	if [ -n "${ref}" ]; then
		refs+=("${ref}")
	else
		echo "upstream has no release-${BASH_REMATCH[1]} branch" >&2
	fi
elif [[ "${base}" =~ ^7\.4\.13-u[0-9]+$ ]]; then
	next="$(git tag -l '7.4.13-u*' | sort -V | awk -v base="${base}" 'found { print; exit } $0 == base { found = 1 }')"
	line=""
	best=""

	for zero in $(git tag -l '20[0-9][0-9].q[1-4].0'); do
		git merge-base --is-ancestor "${base}" "${zero}" || continue

		if [ -n "${next}" ] && git merge-base --is-ancestor "${next}" "${zero}"; then
			continue
		fi

		count="$(git rev-list --count "${base}..${zero}")"

		if [ -z "${best}" ] || [ "${count}" -lt "${best}" ]; then
			best="${count}"
			line="${zero%.0}"
		fi
	done

	if [ -n "${line}" ]; then
		ref="$(release_branch_ref "${line}")"

		if [ -z "${ref}" ]; then
			ref="$(git tag -l "${line}.*" | sort -V | tail -1)"
		fi

		echo "${base} is where ${line} branched (${line}.0 is ${best} commits past it); looking in ${ref} first" >&2
		refs+=("${ref}")
	else
		echo "no local quarterly tag (20YY.qN.0) branched from ${base}" >&2
	fi
fi

git fetch -q --no-tags upstream "+refs/heads/master:refs/remotes/upstream/master"
refs+=("upstream/master")

base_subjects="$(git log --format=%s -E "${grep_args[@]}" "${base}")"

declare -A master_only_dirs=()

# Prints the master-only module (a folder with .lfrbuild-master-only, at the
# base tag or at the commit) that holds the file, if any.
master_only_dir() {
	local file="$1" sha="$2" dir

	case "${file}" in
		*/*) dir="${file%/*}" ;;
		*) return ;;
	esac

	while :; do
		if [ -z "${master_only_dirs[${dir}]+set}" ]; then
			if git cat-file -e "${base}:${dir}/.lfrbuild-master-only" 2>/dev/null ||
				git cat-file -e "${sha}:${dir}/.lfrbuild-master-only" 2>/dev/null; then

				master_only_dirs[${dir}]=1
			else
				master_only_dirs[${dir}]=0
			fi
		fi

		if [ "${master_only_dirs[${dir}]}" = 1 ]; then
			echo "${dir}"
			return
		fi

		case "${dir}" in
			*/*) dir="${dir%/*}" ;;
			*) return ;;
		esac
	done
}

for ref in "${refs[@]}"; do
	found=()

	while read -r sha; do
		found+=("${sha}")
	done < <(git log --reverse --topo-order --format=%H -E "${grep_args[@]}" "${base}..${ref}")

	# Drop each revert together with the commit it reverts.

	declare -A dropped=()

	for ((i = 0; i < ${#found[@]}; i++)); do
		sha="${found[i]}"
		subject="$(git log -1 --format=%s "${sha}")"

		[[ "${subject}" =~ ^Revert\ \"(.*)\"$ ]] || continue

		reverted_subject="${BASH_REMATCH[1]}"
		reverted_sha="$(git log -1 --format=%b "${sha}" | grep -oE 'This reverts commit [0-9a-f]{40}' | awk '{print $4}' | head -1 || true)"

		for ((j = i - 1; j >= 0; j--)); do
			other="${found[j]}"

			[ -z "${dropped[${other}]+set}" ] || continue

			if [ "${other}" = "${reverted_sha}" ] || [ "$(git log -1 --format=%s "${other}")" = "${reverted_subject}" ]; then
				dropped[${sha}]=1
				dropped[${other}]=1
				echo "SKIP ${other:0:13} $(git log -1 --format=%s "${other}") (reverted by ${sha:0:13})" >&2
				echo "SKIP ${sha:0:13} ${subject} (revert)" >&2
				break
			fi
		done
	done

	commits=()
	declare -A excludes=()

	for sha in "${found[@]}"; do
		[ -z "${dropped[${sha}]+set}" ] || continue

		subject="$(git log -1 --format=%s "${sha}")"

		if [ -n "${base_subjects}" ] && grep -qxF -- "${subject}" <<< "${base_subjects}"; then
			echo "SKIP ${sha:0:13} ${subject} (already in ${base})" >&2
			continue
		fi

		if [[ "${subject}" =~ (prep\ next|republished)$ ]] || [[ "${subject}" =~ ^artifact: ]]; then
			echo "SKIP ${sha:0:13} ${subject} (release bookkeeping)" >&2
			continue
		fi

		ships=0
		touched=()

		while read -r file; do
			[ -n "${file}" ] || continue

			case "${file}" in
				*/src/test/*|*/src/testIntegration/*|portal-*/test/*|*-test/*|*-test-util/*|modules/test/*|modules/.releng/*|*/artifact.properties)
					continue
					;;
			esac

			dir="$(master_only_dir "${file}" "${sha}")"

			if [ -n "${dir}" ]; then
				touched+=("${dir}")
			else
				ships=1
			fi
		done < <(git show --format= --name-only "${sha}")

		if [ "${ships}" = 0 ]; then
			echo "SKIP ${sha:0:13} ${subject} (only master-only modules, release bookkeeping or tests: ${touched[*]:-no shipped files})" >&2
			continue
		fi

		for dir in "${touched[@]}"; do
			excludes[${dir}]=1
		done

		commits+=("${sha}")
	done

	unset dropped

	echo "-- ${ref}: ${#commits[@]} commits for ${tickets} not in ${base}"

	for sha in "${commits[@]}"; do
		git log -1 --format='   %h %ad %an  %s' --date=short "${sha}"
	done

	if [ "${#commits[@]}" -eq 0 ]; then
		unset excludes
		continue
	fi

	if [ -n "${out}" ]; then
		n=1

		for sha in "${commits[@]}"; do
			git format-patch -q -1 --start-number "${n}" -o "${out}" "${sha}"
			n=$((n + 1))
		done
	fi

	for dir in "${!excludes[@]}"; do
		echo "EXCLUDE ${dir}/*"
	done

	echo "SERIES ${ref} ${#commits[@]}"
	exit 0
done

echo "NO_COMMITS ${tickets}"
exit 1
