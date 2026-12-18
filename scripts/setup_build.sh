#!/usr/bin/env bash
# Prepare a liferay-portal worktree for compiling a backport with `blade gw`.
#
# Usage: setup_build.sh [<repo root>]     (default: the current git worktree)
#
# - Ensures build.${USER}.properties at the repository root sets
#   baseline.jar.report.level=off (adds or rewrites only that key; keeps any
#   other lines). A backport adds API to old packages without version bumps,
#   and the baseline report would otherwise flag them.
# - Ensures it also sets jsp.precompile=off, which ant writes into
#   .gradle/gradle.properties as compile.jsp.include=false. With it on, the
#   generateJSPJava task of every taglib module a deploy depends on compiles
#   JSPs against the bundle's portal jars, and fails with "Unable to find
#   <bundle>/webapps/ROOT/WEB-INF/lib/util-taglib.jar" when the portal was
#   never deployed to the bundle.
# - Restores portal-kernel's ReleaseInfo.java when ant left its release info
#   tokens replaced (a portal-kernel compile that did not finish).
# - Applies the same values to .gradle/gradle.properties when it exists, since
#   that file is only regenerated from build properties by the next ant run.
# - Removes the three <entry key="systemProp.repository.private.*"> lines from
#   build-common.xml, so no ant run writes them into .gradle/gradle.properties
#   again. After `ant setup-profile-dxp` they hold unresolved
#   ${working.dir...} placeholders, and every Gradle build then fails with
#   "Authentication scheme 'basic'(BasicAuthentication) is not supported by
#   protocol 'file'". Removed because of LPD-2443; when a commit for
#   LPD-2443 is already in the branch's history (HEAD), this step and the next
#   do nothing. build-common.xml is tracked, so the script marks it
#   skip-worktree: the edit stays out of git status, git diff and
#   git commit -a, and so out of any patch. To undo:
#     git update-index --no-skip-worktree build-common.xml
#     git checkout build-common.xml
# - Deletes those lines from the current .gradle/gradle.properties (a copy of
#   the file is kept as .gradle/gradle.properties.bak).

set -euo pipefail

root="${1:-$(git rev-parse --show-toplevel)}"
build_common_xml="$root/build-common.xml"
user_properties="$root/build.${USER}.properties"
gradle_properties="$root/.gradle/gradle.properties"

set_key() {
	local file="$1"
	local key="$2"
	local value="$3"

	if [ -f "$file" ] && grep -q "^${key}=" "$file"; then
		sed -i "s|^${key}=.*|${key}=${value}|" "$file"
	else
		if [ -s "$file" ] && [ -n "$(tail -c1 "$file")" ]; then
			echo >> "$file"
		fi

		echo "${key}=${value}" >> "$file"
	fi
}

set_key "$user_properties" baseline.jar.report.level off
echo "build.${USER}.properties: baseline.jar.report.level=off"

set_key "$user_properties" jsp.precompile off
echo "build.${USER}.properties: jsp.precompile=off"

private_entry_pattern='<entry key="systemProp\.repository\.private\.\(password\|url\|username\)"'

lpd_2443_commit="$(git -C "$root" log -1 --format='%h %s' -E --grep='(^|[^0-9])LPD-2443([^0-9]|$)' HEAD)"

if [ -n "$lpd_2443_commit" ]; then
	echo "LPD-2443 is in this branch's history ($lpd_2443_commit): leaving the systemProp.repository.private.* entries alone"
elif [ -f "$build_common_xml" ]; then
	if grep -q "$private_entry_pattern" "$build_common_xml"; then
		git -C "$root" update-index --no-skip-worktree build-common.xml
		sed -i "/$private_entry_pattern/d" "$build_common_xml"
		echo "build-common.xml: removed the systemProp.repository.private.* entries"
	fi

	if ! git -C "$root" diff --quiet -- build-common.xml; then
		git -C "$root" update-index --skip-worktree build-common.xml
		echo "build-common.xml: marked skip-worktree (local change hidden from git)"
	fi
fi

if [ -f "$gradle_properties" ]; then
	set_key "$gradle_properties" baseline.jar.report.level off
	echo ".gradle/gradle.properties: baseline.jar.report.level=off"

	set_key "$gradle_properties" compile.jsp.include false
	echo ".gradle/gradle.properties: compile.jsp.include=false"

	if [ -z "$lpd_2443_commit" ] &&
	   grep -q '^systemProp\.repository\.private\.' "$gradle_properties"; then
		cp "$gradle_properties" "$gradle_properties.bak"
		sed -i '/^systemProp\.repository\.private\./d' "$gradle_properties"
		echo ".gradle/gradle.properties: removed systemProp.repository.private.* (backup: .gradle/gradle.properties.bak)"
	fi
fi

# portal-kernel's compile target writes the release info into ReleaseInfo.java
# (replace-release-info-tokens) and copies the original back only when the
# compile succeeds, so an interrupted or failed run leaves the substituted file
# behind. Put it back when the only difference is that substitution, so it
# never ends up in a commit or a patch.
release_info="portal-kernel/src/com/liferay/portal/kernel/util/ReleaseInfo.java"

if [ -f "$root/$release_info" ] &&
   ! git -C "$root" diff --quiet -- "$release_info" &&
   git -C "$root" show "HEAD:$release_info" 2>/dev/null | grep -q '@release\.info\.version@' &&
   ! grep -q '@release\.info\.version@' "$root/$release_info" &&
   [ -z "$(git -C "$root" diff -U0 -- "$release_info" | grep -E '^[-+][^-+]' | grep -vE '^[-+][[:space:]]*(private static final String _[A-Z_]+ =|"[^"]*";$)')" ]; then

	git -C "$root" checkout -q -- "$release_info"
	echo "$release_info: restored (ant had left the release info tokens replaced)"
fi
