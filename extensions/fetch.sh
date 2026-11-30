#!/usr/bin/env bash
# Download every extension in bundle.txt into an output folder and verify each
# package actually contains its code (main entry file) before accepting it.
#
#   extensions/fetch.sh <output-dir>
#   extensions/fetch.sh --verify <file.vsix> <publisher.name> <version>
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
OUT="${1:?usage: fetch.sh <output-dir> | --verify <vsix> <id> <version>}"
CACHE="${HERE}/.cache"
mkdir -p "${CACHE}"

fail() { echo "ERROR: $*" >&2; exit 1; }

# Prints the VSIX download URL for an Open VSX extension (tries target platform, then generic).
openvsx_url() {
  local ns="$1" name="$2" ver="$3" target="${4:-}" url=""
  if [[ -n "${target}" ]]; then
    url=$(curl -sf "https://open-vsx.org/api/${ns}/${name}/${target}/${ver}" | jq -r '.files.download // empty' || true)
  fi
  if [[ -z "${url}" ]]; then
    url=$(curl -sf "https://open-vsx.org/api/${ns}/${name}/${ver}" | jq -r '.files.download // empty' || true)
  fi
  [[ -n "${url}" ]] || fail "${ns}.${name}@${ver} not found on Open VSX"
  echo "${url}"
}

# Checks the VSIX has a package.json, the expected id/version, and its main/browser entry file.
verify_vsix() {
  local vsix="$1" id="$2" ver="$3" pkg main entry listing
  pkg=$(unzip -p "${vsix}" extension/package.json 2>/dev/null) || fail "${id}: no extension/package.json in VSIX"
  listing=$(unzip -Z1 "${vsix}")
  [[ "$(jq -r '(.publisher + "." + .name) | ascii_downcase' <<<"${pkg}")" == "$(tr '[:upper:]' '[:lower:]' <<<"${id}")" ]] \
    || fail "${id}: VSIX contains a different extension"
  [[ "$(jq -r .version <<<"${pkg}")" == "${ver%%-*}"* ]] || fail "${id}: VSIX version mismatch (wanted ${ver})"
  for main in $(jq -r '.main // empty, .browser // empty' <<<"${pkg}"); do
    entry=$(resolve_in_vsix "${listing}" "extension/${main#./}") \
      || fail "${id}@${ver}: entry file '${main}' missing from package (broken build)"
    # Entry files are often tiny loaders (e.g. Azure's main.js -> ./dist/extension.bundle):
    # follow their relative require()s one level and make sure those files exist too.
    local dir req
    dir=$(dirname "${entry}")
    for req in $(unzip -p "${vsix}" "${entry}" | grep -oE "require\(['\"]\.{1,2}/[^'\"]+['\"]\)" | sed -E "s/require\(['\"]//; s/['\"]\)$//" | sort -u); do
      resolve_in_vsix "${listing}" "$(normalize "${dir}/${req}")" >/dev/null \
        || fail "${id}@${ver}: '${entry#extension/}' requires '${req}', which is missing (broken build)"
    done
  done
}

# Collapses ./ and ../ segments in a zip path.
normalize() {
  local part out=()
  local IFS=/
  for part in $1; do
    case "${part}" in
      ''|.) ;;
      ..) [[ ${#out[@]} -gt 0 ]] && unset 'out[${#out[@]}-1]' ;;
      *) out+=("${part}") ;;
    esac
  done
  echo "${out[*]}"
}

# Prints the matching zip path for a Node module path (as-is, .js, or /index.js).
resolve_in_vsix() {
  local listing="$1" path="$2" candidate
  for candidate in "${path}" "${path}.js" "${path}/index.js"; do
    if grep -qxF "${candidate}" <<<"${listing}"; then echo "${candidate}"; return 0; fi
  done
  return 1
}

if [[ "${OUT}" == "--verify" ]]; then   # extensions/fetch.sh --verify <vsix> <id> <version>
  verify_vsix "$2" "$3" "$4" && echo "ok  $3@$4"
  exit 0
fi
mkdir -p "${OUT}"

count=0
bundled=0
manifest=()
while read -r mode source id ver extra; do
  [[ -z "${mode}" || "${mode}" == \#* ]] && continue
  [[ "${mode}" == "bundle" || "${mode}" == "download" ]] || fail "unknown mode '${mode}' for ${id} (bundle|download)"
  vsix="${CACHE}/${id}-${ver}${extra:+-$(basename "${extra}" .vsix)}.vsix"
  if [[ ! -s "${vsix}" || ! -s "${vsix}.url" ]]; then
    case "${source}" in
      openvsx) url=$(openvsx_url "${id%%.*}" "${id#*.}" "${ver}" "${extra}") ;;
      github)  url="${extra}" ;;
      *)       fail "unknown source '${source}' for ${id}" ;;
    esac
    echo "  downloading ${id}@${ver}"
    curl -sfL -o "${vsix}.part" "${url}" || fail "download failed: ${url}"
    mv "${vsix}.part" "${vsix}"
    echo "${url}" > "${vsix}.url"
  fi
  url=$(cat "${vsix}.url")
  verify_vsix "${vsix}" "${id}" "${ver}"
  sha=$(shasum -a 256 "${vsix}" | cut -d' ' -f1)
  if [[ "${mode}" == "bundle" ]]; then
    cp "${vsix}" "${OUT}/${id}-${ver}.vsix"
    bundled=$((bundled + 1))
    manifest+=("$(jq -nc --arg id "${id}" --arg version "${ver}" --arg file "${id}-${ver}.vsix" --arg sha256 "${sha}" \
      '{id:$id, version:$version, file:$file, sha256:$sha256}')")
  else
    manifest+=("$(jq -nc --arg id "${id}" --arg version "${ver}" --arg url "${url}" --arg sha256 "${sha}" \
      --argjson size "$(stat -f %z "${vsix}")" '{id:$id, version:$version, url:$url, sha256:$sha256, size:$size}')")
  fi
  printf '  ok  %-8s %s@%s\n' "${mode}" "${id}" "${ver}"
  count=$((count + 1))
done < "${HERE}/bundle.txt"

# Manifest read by the DrewIDE Core extension on first launch / repair.
printf '%s\n' "${manifest[@]}" | jq -s . > "${OUT}/manifest.json"
echo "${count} extensions verified (${bundled} bundled, $((count - bundled)) download on first launch) -> ${OUT}"
