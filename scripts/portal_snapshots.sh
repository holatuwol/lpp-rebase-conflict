#!/usr/bin/env bash
# Say whether `ant clean setup-sdk compile install-portal-snapshots` must run
# before `blade gw deploy`. Modules compile against the portal core jars
# (portal-kernel, portal-impl, util-*, ...) that install-portal-snapshots
# puts in the build's local Maven repository, and against the portal tools
# that setup-sdk builds into tools/sdk.
#
# It is needed when:
# - tools/sdk/dist has no jars (setup-sdk never ran in this worktree);
# - there is no portal-kernel snapshot for the worktree's portal-kernel
#   Bundle-Version in the local repository (build.repository.local.dir,
#   ${project.dir}/.m2 unless build.${USER}.properties says otherwise);
# - the snapshots were built (Git-SHA in the portal-kernel snapshot's
#   manifest) from a commit whose portal core differs from <head>'s: the
#   series changes the core, or they were built on another branch or
#   release tag.
#
# Usage: portal_snapshots.sh [<head>]   (from the repository root; default HEAD)
# Prints OK, or NEEDED followed by one line per reason. Exit 0 / 1.

set -euo pipefail

head="${1:-HEAD}"
root="$(git rev-parse --show-toplevel)"
reasons=()

if ! compgen -G "${root}/tools/sdk/dist/*.jar" >/dev/null; then
	reasons+=("tools/sdk/dist has no jars: ant setup-sdk has not run in this worktree")
fi

repo=""

for file in "${root}/build.${USER}.properties" "${root}/build.properties"; do
	[ -f "${file}" ] || continue

	repo="$(sed -n 's/^[[:space:]]*build\.repository\.local\.dir[[:space:]]*=[[:space:]]*\(.*[^[:space:]]\)[[:space:]]*$/\1/p' "${file}" | head -1)"

	[ -n "${repo}" ] && break
done

repo="${repo:-\${project.dir\}/.m2}"
repo="${repo//\$\{project.dir\}/${root}}"
version="$(sed -n 's/^Bundle-Version:[[:space:]]*//p' "${root}/portal-kernel/bnd.bnd" | tr -d '[:space:]')"
jar="${repo}/com/liferay/portal/com.liferay.portal.kernel/${version}-SNAPSHOT/com.liferay.portal.kernel-${version}-SNAPSHOT.jar"

if [ ! -f "${jar}" ]; then
	reasons+=("no portal-kernel ${version}-SNAPSHOT in ${repo#${root}/}: ant install-portal-snapshots has not run for this portal version")
else
	# The commit the installed portal-kernel snapshot was built from (its manifest's Git-SHA)
	built="$(unzip -p "${jar}" META-INF/MANIFEST.MF 2>/dev/null | sed -n 's/^Git-SHA:[[:space:]]*\([0-9a-f]*\).*/\1/p' | head -1)"
	core_dirs=(portal-impl portal-kernel portal-test portal-web support-tomcat util-bridges util-java util-slf4j util-taglib)

	if [ -z "${built}" ] || ! git cat-file -e "${built}^{commit}" 2>/dev/null; then
		reasons+=("the installed snapshots were built from ${built:-an unknown commit}, which this repository does not have")
	elif ! git diff --quiet --no-renames "${built}" "${head}" -- "${core_dirs[@]}"; then
		files="$(git diff --name-only --no-renames "${built}" "${head}" -- "${core_dirs[@]}")"
		reasons+=("the installed snapshots were built from ${built:0:13} ($(git log -1 --format=%s "${built}" | cut -c1-60)), and $(echo "${files}" | wc -l | tr -d ' ') portal core files differ from ${head}: $(echo "${files}" | head -3 | tr '\n' ' ')")
	fi
fi

if [ "${#reasons[@]}" -eq 0 ]; then
	echo "OK"
	exit 0
fi

echo "NEEDED"
printf '  %s\n' "${reasons[@]}"
exit 1
