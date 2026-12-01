#!/usr/bin/env bash
# Download every extension in bundle.txt for this machine's platform, verify each one (right
# extension, right platform, code actually present), bundle the `bundle` ones and record a pinned
# URL + SHA-256 for the `download` ones in manifest.json. Works on macOS and Windows (Git Bash).
#
#   extensions/fetch.sh <output-dir>
#   extensions/fetch.sh --verify <file.vsix> <publisher.name> <version> [target-platform]
#
# DREWIDE_TARGET overrides the detected platform (darwin-arm64, darwin-x64, win32-x64, win32-arm64).
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
OUT="${1:?usage: fetch.sh <output-dir> | --verify <vsix> <id> <version> [target]}"
CACHE="${HERE}/.cache"
mkdir -p "${CACHE}"

fail() { echo "ERROR: $*" >&2; exit 1; }

PY="${PYTHON:-}"
if [[ -z "${PY}" ]]; then
  for candidate in python3.13 python3.12 python3.11 python3 python; do
    if command -v "${candidate}" >/dev/null && "${candidate}" -c 'import sys; sys.exit(sys.version_info < (3, 8))' 2>/dev/null; then
      PY="${candidate}"; break
    fi
  done
fi
[[ -n "${PY}" ]] || fail "Python 3.8+ not found"
vsix_tool() { "${PY}" "${HERE}/vsix.py" "$@"; }

detect_target() {
  local os arch
  case "$(uname -s)" in
    Darwin) os="darwin" ;;
    MINGW*|MSYS*|CYGWIN*) os="win32" ;;
    Linux) os="linux" ;;
    *) fail "unsupported OS $(uname -s)" ;;
  esac
  case "$(uname -m)" in
    arm64|aarch64) arch="arm64" ;;
    x86_64|amd64) arch="x64" ;;
    *) fail "unsupported architecture $(uname -m)" ;;
  esac
  # Git Bash on Windows-on-ARM runs x64-emulated and reports x86_64; trust Windows instead.
  if [[ "${os}" == "win32" && "${PROCESSOR_ARCHITECTURE:-}${PROCESSOR_ARCHITEW6432:-}" == *ARM64* ]]; then arch="arm64"; fi
  echo "${os}-${arch}"
}
TARGET="${DREWIDE_TARGET:-$(detect_target)}"

if [[ "${OUT}" == "--verify" ]]; then
  built_for=$(vsix_tool verify "$2" "$3" "$4" "${5:-${TARGET}}")
  echo "ok  $3@$4 (${built_for})"
  exit 0
fi

# Prints the VSIX download URL for an Open VSX extension: the build for this platform, else the
# universal build. Never the unqualified version endpoint — for platform-specific extensions it
# returns an arbitrary platform's build (it served alpine-arm64 for ms-python.python on macOS).
openvsx_url() {
  local ns="$1" name="$2" ver="$3" url="" platform
  for platform in "${TARGET}" universal; do
    url=$(curl -sf "https://open-vsx.org/api/${ns}/${name}/${platform}/${ver}" | jq -r '.files.download // empty' || true)
    [[ -n "${url}" ]] && { echo "${url}"; return 0; }
  done
  fail "${ns}.${name}@${ver} has no ${TARGET} or universal build on Open VSX"
}

mkdir -p "${OUT}"
echo "Target platform: ${TARGET}"

count=0
bundled=0
manifest=()
while read -r mode source id ver extra; do
  [[ -z "${mode}" || "${mode}" == \#* ]] && continue
  [[ "${mode}" == "bundle" || "${mode}" == "download" ]] || fail "unknown mode '${mode}' for ${id} (bundle|download)"
  vsix="${CACHE}/${TARGET}/${id}-${ver}.vsix"
  mkdir -p "${CACHE}/${TARGET}"
  if [[ ! -s "${vsix}" || ! -s "${vsix}.url" ]]; then
    case "${source}" in
      openvsx) url=$(openvsx_url "${id%%.*}" "${id#*.}" "${ver}") ;;
      github)  url="${extra}" ;;
      *)       fail "unknown source '${source}' for ${id}" ;;
    esac
    echo "  downloading ${id}@${ver}"
    curl -sfL -o "${vsix}.part" "${url}" || fail "download failed: ${url}"
    mv "${vsix}.part" "${vsix}"
    echo "${url}" > "${vsix}.url"
  fi
  url=$(cat "${vsix}.url")
  built_for=$(vsix_tool verify "${vsix}" "${id}" "${ver}" "${TARGET}")
  read -r sha size < <(vsix_tool digest "${vsix}")
  if [[ "${mode}" == "bundle" ]]; then
    cp "${vsix}" "${OUT}/${id}-${ver}.vsix"
    bundled=$((bundled + 1))
    manifest+=("$(jq -nc --arg id "${id}" --arg version "${ver}" --arg file "${id}-${ver}.vsix" --arg sha256 "${sha}" \
      '{id:$id, version:$version, file:$file, sha256:$sha256}')")
  else
    manifest+=("$(jq -nc --arg id "${id}" --arg version "${ver}" --arg url "${url}" --arg sha256 "${sha}" \
      --argjson size "${size}" '{id:$id, version:$version, url:$url, sha256:$sha256, size:$size}')")
  fi
  printf '  ok  %-8s %-45s %s\n' "${mode}" "${id}@${ver}" "${built_for}"
  count=$((count + 1))
done < <(tr -d '\r' < "${HERE}/bundle.txt")

# Manifest read by the DrewIDE Core extension on first launch / repair.
printf '%s\n' "${manifest[@]}" | jq -s . > "${OUT}/manifest.json"
echo "${count} extensions verified for ${TARGET} (${bundled} bundled, $((count - bundled)) download on first launch) -> ${OUT}"
