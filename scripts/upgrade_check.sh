#!/bin/bash
# upgrade_check.sh <patch>...
#
# Looks for upgrade processes in a patch series: files under an upgrade/ or
# verify/ package, upgrade step registrators, classes that extend
# UpgradeProcess, schema changes (service.xml, *.sql, TABLE_SQL_CREATE), and
# Release/schema version changes. Prints one "UPGRADE <patch> <commit> <reason>"
# line per hit, <commit> being the full hash of the commit the patch was made
# from (its "From <sha>" line; - when it has none), and exits with 1 when there is any, else prints NO_UPGRADES and
# exits with 0.

if [ $# -eq 0 ]; then
	echo "usage: $0 <patch>..." >&2

	exit 2
fi

found=0

report() {
	echo "UPGRADE $1 $commit $2"

	found=1
}

for patch in "$@"; do
	name=$(basename "$patch")
	commit=$(head -1 "$patch" | grep -oE '^From [0-9a-f]{40}' | awk '{print $2}')
	commit=${commit:--}

	while read -r file; do
		case "$file" in
			*/src/test/*|*/src/testIntegration/*|portal-*/test/*)
				continue
				;;
		esac

		case "$file" in
			*/upgrade/*|*/verify/*|*UpgradeStepRegistrator*|*UpgradeProcess*.java)
				report "$name" "file $file"
				;;
			*/service.xml)
				report "$name" "service.xml $file"
				;;
			*.sql)
				report "$name" "sql $file"
				;;
		esac
	done < <(grep -E '^diff --git ' "$patch" | awk '{print $3}' | sed 's#^a/##')

	if grep -qE '^\+.*(extends +(Base)?UpgradeProcess|UpgradeStepRegistrator|registry\.register\(|TABLE_SQL_CREATE|Liferay-Require-SchemaVersion|schema\.version|ALTER TABLE|CREATE TABLE|CREATE INDEX)' "$patch"; then
		report "$name" "content $(grep -oE '^\+.*(extends +(Base)?UpgradeProcess|UpgradeStepRegistrator|registry\.register\(|TABLE_SQL_CREATE|Liferay-Require-SchemaVersion|schema\.version|ALTER TABLE|CREATE TABLE|CREATE INDEX)' "$patch" | head -1 | grep -oE '(extends +(Base)?UpgradeProcess|UpgradeStepRegistrator|registry\.register\(|TABLE_SQL_CREATE|Liferay-Require-SchemaVersion|schema\.version|ALTER TABLE|CREATE TABLE|CREATE INDEX)')"
	fi
done

if [ $found -eq 0 ]; then
	echo NO_UPGRADES
fi

exit $found
