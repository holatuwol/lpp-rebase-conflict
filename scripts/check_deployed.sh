#!/usr/bin/env bash
# Check that `blade gw ... deploy` really put the series into the bundle.
# A deploy can end in BUILD SUCCESSFUL and still leave a stale jar, for
# example when yarn reused a broken cache entry and the jar kept the old
# node package.
#
# Usage: check_deployed.sh <base> [<head>]   (run inside the liferay-portal worktree, after the deploy)
#
# For every module under modules/(dxp/)apps that the range touches (as
# deploy_tasks.sh counts them), finds <Bundle-SymbolicName>.jar under the
# bundle's osgi folder (liferay.home from .gradle/gradle.properties) and
# prints one line per check:
#   OK|STALE    <jar> is newer, or older, than the newest commit of the range that touches the module
#   MISSING     no jar for the module under <liferay.home>/osgi
#   SAME|DIFFERS|ABSENT <path>   for every changed file under src/main/resources that the jar holds
#               as is (JSPs, properties, templates, ...; not js, ts, css or scss, which the build processes):
#               the jar's copy is the head's, differs from it, or is not in the jar
#   GONE|STILL  for such a file the range deletes
#   NODE_DEP found|NOT_FOUND <name> <version>   for every dependency version a changed package.json
#               sets: whether the jar's text contains that version (its x.y.z part)
# Exits with 1 when any line is STALE, MISSING, DIFFERS, ABSENT, STILL or NOT_FOUND.

set -uo pipefail

base="${1:?usage: check_deployed.sh <base> [<head>]}"
head="${2:-HEAD}"
root="$(git rev-parse --show-toplevel)"

liferay_home="$(sed -n 's/^liferay\.home=//p' "$root/.gradle/gradle.properties" 2>/dev/null | tail -1)"

if [ -z "$liferay_home" ] || [ ! -d "$liferay_home/osgi" ]; then
	echo "no liferay.home with an osgi folder in .gradle/gradle.properties (${liferay_home:-unset})" >&2
	exit 2
fi

liferay_home="$(cd "$liferay_home" && pwd -P)"
failed=0

fail() {
	echo "$1"
	failed=1
}

modules="$(git diff --name-only "$base" "$head" |
	grep -v '/src/test/\|/src/testIntegration/' |
	grep -E '^modules/(dxp/)?apps/.*/(src/|service\.xml$|bnd\.bnd$|build\.gradle$|package\.json$)' |
	awk '{
		i = index($0, "/src/")
		if (i > 0) { print substr($0, 1, i - 1) }
		else { sub(/\/[^\/]+$/, ""); print }
	}' |
	sort -u)"

for module in $modules; do
	bsn="$(git show "$head:$module/bnd.bnd" 2>/dev/null | sed -n 's/^Bundle-SymbolicName:[[:space:]]*//p' | tr -d '\r' | head -1)"

	if [ -z "$bsn" ]; then
		echo "SKIP $module (no Bundle-SymbolicName in bnd.bnd)"
		continue
	fi

	jar="$(find "$liferay_home/osgi" -name "$bsn.jar" -printf '%T@ %p\n' 2>/dev/null | sort -rn | head -1 | cut -d' ' -f2-)"

	if [ -z "$jar" ]; then
		fail "MISSING $module: no $bsn.jar under $liferay_home/osgi"
		continue
	fi

	committed="$(git log -1 --format=%ct "$base..$head" -- "$module")"
	built="$(stat -c %Y "$jar")"

	if [ -n "$committed" ] && [ "$built" -lt "$committed" ]; then
		fail "STALE $jar ($(date -d "@$built" '+%F %T')) is older than the last commit touching $module ($(date -d "@$committed" '+%F %T'))"
	else
		echo "OK $jar ($(date -d "@$built" '+%F %T'))"
	fi

	listing="$(unzip -Z1 "$jar" 2>/dev/null)"

	while IFS=$'\t' read -r status file; do
		case "$file" in
			*.js|*.jsx|*.ts|*.tsx|*.css|*.scss|*.soy|*.map) continue ;;
		esac

		entry="${file#"$module/src/main/resources/"}"

		if [ "$status" = D ]; then
			if grep -qxF -- "$entry" <<< "$listing"; then
				fail "STILL $entry is in $(basename "$jar") but the range deletes it"
			else
				echo "GONE $entry"
			fi

			continue
		fi

		if ! grep -qxF -- "$entry" <<< "$listing"; then
			fail "ABSENT $entry is not in $(basename "$jar")"
		elif cmp -s <(unzip -p "$jar" "$entry") <(git show "$head:$file"); then
			echo "SAME $entry"
		else
			fail "DIFFERS $entry in $(basename "$jar") is not $head's"
		fi
	done < <(git diff --name-status --no-renames "$base" "$head" -- "$module/src/main/resources/")

	if ! git diff --quiet "$base" "$head" -- "$module/package.json"; then
		text=""

		while read -r name version; do
			core="$(grep -oE '[0-9]+\.[0-9]+\.[0-9]+' <<< "$version" | head -1)"

			[ -n "$core" ] || continue

			if [ -z "$text" ]; then
				text="$(mktemp)"
				unzip -p "$jar" > "$text" 2>/dev/null
			fi

			if grep -qaF -- "$core" "$text"; then
				echo "NODE_DEP found $name $version"
			else
				fail "NODE_DEP NOT_FOUND $name $version: $(basename "$jar") has no text $core; the node package may be stale (yarn cache)"
			fi
		done < <(git diff -U0 "$base" "$head" -- "$module/package.json" |
			sed -nE 's/^\+[[:space:]]*"([^"]+)":[[:space:]]*"([^"]*[0-9]+\.[0-9]+\.[0-9]+[^"]*)",?$/\1 \2/p' |
			grep -vE '^(version|name) ')

		[ -z "$text" ] || rm -f "$text"
	fi
done

exit $failed
