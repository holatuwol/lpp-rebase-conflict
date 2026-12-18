#!/usr/bin/env bash
# Print the `blade gw` deploy tasks for every module a commit range touches.
#
# Usage: deploy_tasks.sh <base> [<head>]      (run inside the liferay-portal worktree)
# Then:  cd modules && blade gw $(deploy_tasks.sh <base> <head>)
#
# Each module becomes :apps:<module_path>:deploy, where <module_path> is the
# path under modules/apps/ with / replaced by :. Modules under
# modules/dxp/apps/ become :dxp:apps:<module_path>:deploy; they exist only
# after `ant setup-profile-dxp` has been run once from the repository root.
# A module counts when the range changes anything under its src/ folder
# (src/main/java, src/main/resources, src/js, src/css, ...), its service.xml,
# bnd.bnd, build.gradle or package.json. Test-only changes (src/test,
# src/testIntegration) do not add a module.

set -euo pipefail

base="${1:?usage: deploy_tasks.sh <base> [<head>]}"
head="${2:-HEAD}"

git diff --name-only "$base" "$head" |
	grep -v '/src/test/\|/src/testIntegration/' |
	grep -E '^modules/(dxp/)?apps/.*/(src/|service\.xml$|bnd\.bnd$|build\.gradle$|package\.json$)' |
	awk '{
		i = index($0, "/src/")
		if (i > 0) { print substr($0, 9, i - 9) }
		else { sub(/\/[^\/]+$/, ""); print substr($0, 9) }
	}' |
	sort -u |
	sed 's#/#:#g; s#^#:#; s#$#:deploy#' |
	tr '\n' ' '

echo
