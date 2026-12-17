#!/usr/bin/env bash
# Print the remote of the current repository that is the user's fork of
# liferay-portal-ee: a remote whose push URL ends in liferay-portal-ee(.git)
# and whose owner is not liferay (so never liferay/liferay-portal-ee).
#
# Usage: fork_remote.sh
# Prints: <remote name> <push url>
# Exit 1: no such remote, or more than one (all are listed on stderr).

set -euo pipefail

forks="$(
	git remote | while read -r remote; do
		url="$(git remote get-url --push "${remote}")"

		if [[ "${url}" =~ [:/]([^/:]+)/liferay-portal-ee(\.git)?/?$ ]] && [ "${BASH_REMATCH[1],,}" != "liferay" ]; then
			echo "${remote} ${url}"
		fi
	done
)"

count="$(printf '%s' "${forks}" | grep -c . || true)"

if [ "${count}" = "1" ]; then
	echo "${forks}"
	exit 0
fi

if [ "${count}" = "0" ]; then
	echo "No remote points at a fork of liferay-portal-ee (remotes: $(git remote | tr '\n' ' '))" >&2
else
	echo "More than one remote points at a fork of liferay-portal-ee:" >&2
	echo "${forks}" >&2
fi

exit 1
