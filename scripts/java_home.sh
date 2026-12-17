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
# Usage: java_home.sh --install <major> [<folder>]
#   Downloads the latest Zulu JDK <major> (Azul's free OpenJDK build, the
#   CA tar.gz for this OS and CPU) from cdn.azul.com, as listed by
#   api.azul.com, checks its SHA-256, unpacks it into <folder> (default
#   ~/.jdks), and prints JAVA_HOME <path>. Only run this after the user has
#   agreed to it.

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

sha256() {
	if command -v sha256sum >/dev/null; then
		sha256sum "$1" | cut -d' ' -f1
	else
		shasum -a 256 "$1" | cut -d' ' -f1
	fi
}

install_jdk() {
	local major="$1" dest="${2:-${HOME}/.jdks}" os arch query uuid link checksum name top

	case "$(uname -s)" in
		Linux) os=linux ;;
		Darwin) os=macos ;;
		*) echo "Unsupported OS $(uname -s)" >&2; exit 1 ;;
	esac

	case "$(uname -m)" in
		x86_64|amd64) arch=x64 ;;
		aarch64|arm64) arch=aarch64 ;;
		*) echo "Unsupported architecture $(uname -m)" >&2; exit 1 ;;
	esac

	# The latest generally available Zulu (Azul's free OpenJDK build) JDK of that version
	query="java_version=${major}&os=${os}&arch=${arch}&archive_type=tar.gz&java_package_type=jdk&javafx_bundled=false"
	query="${query}&crac_supported=false&latest=true&release_status=ga&availability_types=CA&page=1&page_size=1"

	uuid="$(curl -fsS --max-time 60 "https://api.azul.com/metadata/v1/zulu/packages/?${query}" | python3 -I -c '
import json, sys
packages = json.load(sys.stdin)
print(packages[0]["package_uuid"] if packages else "")')"

	if [ -z "${uuid}" ]; then
		echo "Azul has no Zulu JDK ${major} for ${os} ${arch}" >&2
		exit 1
	fi

	read -r link checksum name < <(curl -fsS --max-time 60 "https://api.azul.com/metadata/v1/zulu/packages/${uuid}" | python3 -I -c '
import json, sys
package = json.load(sys.stdin)
print(package["download_url"], package["sha256_hash"], package["name"])')

	mkdir -p "${dest}"

	# Zulu archives unpack into a folder named like the archive
	top="${name%.tar.gz}"

	if [ -d "${dest}/${top}" ]; then
		echo "${dest}/${top} is already there; not downloading it again" >&2
	else
		tmp="$(mktemp -d "${dest}/.download-XXXXXX")"
		trap 'rm -rf "${tmp:-}"' EXIT

		echo "Downloading ${name}" >&2
		curl -fsSL --max-time 900 -o "${tmp}/${name}" "${link}"

		if [ "$(sha256 "${tmp}/${name}")" != "${checksum}" ]; then
			echo "SHA-256 of ${name} does not match ${checksum}; not installing it" >&2
			exit 1
		fi

		mkdir "${tmp}/x"
		tar -xzf "${tmp}/${name}" -C "${tmp}/x"
		top="$(ls "${tmp}/x")"

		if [ -e "${dest}/${top}" ]; then
			echo "${dest}/${top} already exists; using it" >&2
		else
			mv "${tmp}/x/${top}" "${dest}/${top}"
		fi
	fi

	local home="${dest}/${top}"

	# macOS archives hold the JDK in zulu-<major>.jdk/Contents/Home
	for candidate in "${home}"/*.jdk/Contents/Home "${home}/Contents/Home"; do
		[ -d "${candidate}" ] && home="${candidate}" && break
	done

	if [ "$(jdk_major "${home}")" != "${major}" ]; then
		echo "${home} is not a JDK ${major}" >&2
		exit 1
	fi

	echo "JAVA_HOME ${home}"
}

if [ "${1:-}" = "--install" ]; then
	install_jdk "${2:?usage: java_home.sh --install <major> [<folder>]}" "${3:-}"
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
