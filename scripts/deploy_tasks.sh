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
# Test-only changes (src/test, src/testIntegration) do not add a module.

set -euo pipefail

base="${1:?usage: deploy_tasks.sh <base> [<head>]}"
head="${2:-HEAD}"

git diff --name-only "$base" "$head" |
	grep -v '/src/test/\|/src/testIntegration/' |
	grep -E '^modules/(dxp/)?apps/.*/(src/main/|service\.xml$|bnd\.bnd$|build\.gradle$)' |
	sed -E 's#^modules/(.*)/(src/main/.*|service\.xml|bnd\.bnd|build\.gradle)$#\1#' |
	sort -u |
	sed 's#/#:#g; s#^#:#; s#$#:deploy#' |
	tr '\n' ' '

echo
