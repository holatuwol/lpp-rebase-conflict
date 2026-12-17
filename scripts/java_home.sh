#!/usr/bin/env bash
# Find a JDK whose major version matches what the branch compiles for:
# ant.build.javac.source in build.${USER}.properties, else build.properties
# (1.8 means JDK 8; 17 means JDK 17). The portal's ant build refuses any
# other JDK on 1.8 branches ("Please use Java 1.8."), and Gradle silently
# compiles against whatever JAVA_HOME is.
#
# Usage: java_home.sh [<repo root>]
#   Prints: REQUIRED <major> <file it came from>
#           JAVA_HOME <path>       (exit 0)
#   Exit 1: no JDK of that version here; lists where it looked.
#
# Usage: java_home.sh --install <major>
#   Downloads the latest Eclipse Temurin JDK <major> from api.adoptium.net
#   into ~/.jdks, checks its SHA-256, and prints JAVA_HOME <path>. Only run
#   this after the user has agreed to it.

set -euo pipefail

jdk_major() {
	# Major version of the JDK at $1, or nothing if it is not a JDK
	local dir="$1" version=""

	[ -x "${dir}/bin/javac" ] || return 0

	if [ -f "${dir}/release" ]; then
		version="$(sed -n 's/^JAVA_VERSION="\([^"]*\)"/\1/p' "${dir}/release")"
	fi

	if [ -z "${version}" ]; then
		version="$("${dir}/bin/java" -version 2>&1 | sed -n '1s/.*version "\([^"]*\)".*/\1/p')"
	fi

	version="${version#1.}"
	echo "${version%%[._+-]*}"
}

install_jdk() {
	local major="$1" os arch json link checksum name tmp

	case "$(uname -s)" in
		Linux) os=linux ;;
		Darwin) os=mac ;;
		*) echo "Unsupported OS $(uname -s)" >&2; exit 1 ;;
	esac

	case "$(uname -m)" in
		x86_64|amd64) arch=x64 ;;
		aarch64|arm64) arch=aarch64 ;;
		*) echo "Unsupported architecture $(uname -m)" >&2; exit 1 ;;
	esac

	json="$(curl -fsS --max-time 60 "https://api.adoptium.net/v3/assets/latest/${major}/hotspot?architecture=${arch}&image_type=jdk&os=${os}&vendor=eclipse")"

	read -r link checksum name < <(printf '%s' "${json}" | python3 -I -c '
import json, sys
package = json.load(sys.stdin)[0]["binary"]["package"]
print(package["link"], package["checksum"], package["name"])')

	mkdir -p "${HOME}/.jdks"
	tmp="$(mktemp -d "${HOME}/.jdks/.download-XXXXXX")"
	trap 'rm -rf "${tmp}"' EXIT

	echo "Downloading ${name}" >&2
	curl -fsSL --max-time 900 -o "${tmp}/${name}" "${link}"

	if [ "$(sha256sum "${tmp}/${name}" | cut -d' ' -f1)" != "${checksum}" ]; then
		echo "SHA-256 of ${name} does not match ${checksum}; not installing it" >&2
		exit 1
	fi

	mkdir "${tmp}/x"
	tar -xzf "${tmp}/${name}" -C "${tmp}/x"

	local top
	top="$(ls "${tmp}/x")"

	if [ -d "${HOME}/.jdks/${top}" ]; then
		echo "${HOME}/.jdks/${top} already exists" >&2
	else
		mv "${tmp}/x/${top}" "${HOME}/.jdks/${top}"
	fi

	local home="${HOME}/.jdks/${top}"
	[ -d "${home}/Contents/Home" ] && home="${home}/Contents/Home"

	if [ "$(jdk_major "${home}")" != "${major}" ]; then
		echo "${home} is not a JDK ${major}" >&2
		exit 1
	fi

	echo "JAVA_HOME ${home}"
}

if [ "${1:-}" = "--install" ]; then
	install_jdk "${2:?usage: java_home.sh --install <major>}"
	exit 0
fi

root="${1:-$(git rev-parse --show-toplevel)}"
source_file=""
source_value=""

for file in "${root}/build.${USER}.properties" "${root}/build.properties"; do
	[ -f "${file}" ] || continue

	value="$(sed -n 's/^[[:space:]]*ant\.build\.javac\.source[[:space:]]*=[[:space:]]*\([^[:space:]]*\).*/\1/p' "${file}" | head -1)"

	if [ -n "${value}" ]; then
		source_file="${file}"
		source_value="${value}"
		break
	fi
done

if [ -z "${source_value}" ]; then
	echo "No ant.build.javac.source in ${root}/build.properties" >&2
	exit 1
fi

required="${source_value#1.}"
echo "REQUIRED ${required} ${source_file#${root}/}"

candidates=()

[ -n "${JAVA_HOME:-}" ] && candidates+=("${JAVA_HOME}")

if command -v javac >/dev/null; then
	candidates+=("$(dirname "$(dirname "$(readlink -f "$(command -v javac)")")")")
fi

for pattern in \
	"/opt/java/*" "/usr/lib/jvm/*" "/usr/java/*" "${HOME}/dev/applications/*" \
	"${HOME}/.sdkman/candidates/java/*" "${HOME}/.jdks/*" "${HOME}/.gradle/jdks/*" \
	"/Library/Java/JavaVirtualMachines/*/Contents/Home"; do

	while read -r dir; do
		[ -n "${dir}" ] && candidates+=("${dir}")
	done < <(compgen -G "${pattern}" | sort -rV || true)
done

declare -A seen=()
looked=()

for dir in "${candidates[@]}"; do
	real="$(readlink -f "${dir}" 2>/dev/null || true)"

	[ -n "${real}" ] && [ -d "${real}" ] || continue
	[ -z "${seen[${real}]:-}" ] || continue
	seen[${real}]=1

	major="$(jdk_major "${real}")"
	[ -n "${major}" ] || continue

	looked+=("${real} (JDK ${major})")

	if [ "${major}" = "${required}" ]; then
		echo "JAVA_HOME ${real}"
		exit 0
	fi
done

echo "No JDK ${required} found. JDKs found:" >&2
printf '  %s\n' "${looked[@]:-none}" >&2
exit 1
