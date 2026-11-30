#!/usr/bin/env bash
# DrewIDE build — VSCodium build scripts + the DrewIDE layer.
#
#   ./build.sh               full build (fetch VS Code source, patch, compile, package)
#   ./build.sh --skip-source rebuild using the already-downloaded VS Code source in work/vscode
#   ./build.sh --post-only   only redo the DrewIDE packaging step (extensions, signing, dist/)
#
# Output: dist/DrewIDE.app
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
UPSTREAM="${ROOT}/upstream-vscodium"
WORK="${ROOT}/work"
DIST="${ROOT}/dist"
BRAND="${ROOT}/Branding/DrewIDE"

MODE="full"
case "${1:-}" in
  "") ;;
  --skip-source) MODE="skip-source" ;;
  --post-only) MODE="post-only" ;;
  *) echo "usage: $0 [--skip-source | --post-only]" >&2; exit 2 ;;
esac

step() { printf '\n\033[1;35m==> %s\033[0m\n' "$*"; }
fail() { echo "ERROR: $*" >&2; exit 1; }

case "$(uname -m)" in
  arm64|aarch64) VSCODE_ARCH="arm64" ;;
  *) VSCODE_ARCH="x64" ;;
esac
APP="${WORK}/VSCode-darwin-${VSCODE_ARCH}/DrewIDE.app"

# --- toolchain -------------------------------------------------------------------------------
step "Checking toolchain"
export PATH="/opt/homebrew/opt/rustup/bin:${HOME}/.cargo/bin:${PATH}"
PY="$(command -v python3.13 || command -v python3.12 || command -v python3.11 || true)"
[[ -n "${PY}" ]] || fail "Python 3.11+ not found (brew install python@3.13)"
export PYTHON="${PY}" npm_config_python="${PY}"
for tool in node npm jq git git-lfs cargo rustup xcodebuild; do
  command -v "${tool}" >/dev/null || fail "missing tool: ${tool}"
done
echo "node $(node --version) | $(${PY} --version) | $(cargo --version) | arch ${VSCODE_ARCH}"

# --- 1. stage VSCodium scripts + DrewIDE overlay ---------------------------------------------
if [[ "${MODE}" != "post-only" ]]; then
  step "Staging VSCodium $(git -C "${UPSTREAM}" rev-parse --short HEAD) into work/"
  mkdir -p "${WORK}"
  rsync -a --delete \
    --exclude '/vscode/' --exclude '/VSCode-*/' --exclude '/.git/' --exclude '/dev/build.env' \
    "${UPSTREAM}/" "${WORK}/"

  step "Applying DrewIDE branding"
  # product.json: VSCodium merges this over VS Code's (prepare_vscode.sh), so DrewIDE values win.
  jq -s '.[0] * .[1]' "${UPSTREAM}/product.json" "${ROOT}/Branding/product.json" > "${WORK}/product.json"

  # Strings VSCodium hardcodes outside product.json (copyright/company, web manifest).
  sed -i '' -E '/(replace |resources\/server\/manifest)/ s/VSCodium/DrewIDE/g' "${WORK}/prepare_vscode.sh"

  # Icons. Rebuild the .icns from the PNG set so every Finder/menu size is present.
  RES="${WORK}/src/stable/resources"
  ICONSET="$(mktemp -d)/DrewIDE.iconset"
  mkdir -p "${ICONSET}"
  for s in 16 32 128 256 512; do
    cp "${BRAND}/App/DrewIDE-${s}.png" "${ICONSET}/icon_${s}x${s}.png"
  done
  cp "${BRAND}/App/DrewIDE-32.png"  "${ICONSET}/icon_16x16@2x.png"
  cp "${BRAND}/App/DrewIDE-64.png"  "${ICONSET}/icon_32x32@2x.png"
  cp "${BRAND}/App/DrewIDE-256.png" "${ICONSET}/icon_128x128@2x.png"
  cp "${BRAND}/App/DrewIDE-512.png" "${ICONSET}/icon_256x256@2x.png"
  cp "${BRAND}/App/DrewIDE.png"     "${ICONSET}/icon_512x512@2x.png"
  iconutil -c icns -o "${RES}/darwin/code.icns" "${ICONSET}"
  cp "${BRAND}/App/DrewIDE.ico"     "${RES}/win32/code.ico"
  cp "${BRAND}/App/DrewIDE.ico"     "${RES}/server/favicon.ico"
  cp "${BRAND}/App/DrewIDE-512.png" "${RES}/linux/code.png"
  cp "${BRAND}/App/DrewIDE-512.png" "${RES}/server/code-512.png"
  sips -z 192 192 "${BRAND}/App/DrewIDE-512.png" --out "${RES}/server/code-192.png" >/dev/null

  # In-app logos: Welcome tab / title bar / update tooltip use code-icon.svg (the approved app
  # symbol, embedded unaltered); the empty-editor watermark uses the simplified </> glyph.
  WB="${WORK}/src/stable/src/vs/workbench/browser"
  printf '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 256 256" width="256" height="256"><image width="256" height="256" href="data:image/png;base64,%s"/></svg>\n' \
    "$(base64 -i "${BRAND}/App/DrewIDE-256.png")" > "${WB}/media/code-icon.svg"
  cp "${ROOT}"/Branding/workbench/letterpress-*.svg "${WB}/parts/editor/media/"

  step "Adding DrewIDE patches"
  mkdir -p "${WORK}/patches/user"
  cp "${ROOT}"/patches/*.patch "${WORK}/patches/user/"
  ls "${WORK}/patches/user"
fi

# --- 2. compile (VSCodium build pipeline) -----------------------------------------------------
if [[ "${MODE}" != "post-only" ]]; then
  step "Building (this takes a while)"
  export APP_NAME="DrewIDE" BINARY_NAME="drewide" ORG_NAME="DrewIDE" GLOBAL_DIRNAME="drewide"
  export ASSETS_REPOSITORY="DrewIDE/DrewIDE" GH_REPO_PATH="DrewIDE/DrewIDE"
  export VSCODE_QUALITY="stable" OS_NAME="osx" VSCODE_ARCH
  export CI_BUILD="no" SHOULD_BUILD="yes" SKIP_ASSETS="yes" VSCODE_LATEST="no"
  export DISABLE_UPDATE="yes" SHOULD_BUILD_REH="no" SHOULD_BUILD_REH_WEB="no"
  export VSCODE_SKIP_NODE_VERSION_CHECK="yes" NODE_OPTIONS="--max-old-space-size=8192"
  export MODE

  # VSCodium's scripts expect to be sourced from their own folder without `set -u`/pipefail.
  (
    set +u +o pipefail
    cd "${WORK}"
    if [[ "${MODE}" == "skip-source" ]]; then
      [[ -d vscode && -f dev/build.env ]] || { echo "no previous source in work/vscode; run a full build" >&2; exit 1; }
      . dev/build.env
      export MS_TAG MS_COMMIT RELEASE_VERSION BUILD_SOURCEVERSION
      # Reset patched sources, and remove leftovers VSCodium's scripts don't expect to exist
      # (build_cli.sh does a plain `mkdir openssl`).
      ( cd vscode && git add . && git reset -q --hard HEAD && rm -rf .build out* \
          cli/openssl cli/vscode-openssl-prebuilt-*.tgz )
    else
      rm -rf vscode VSCode-*
      . get_repo.sh
      . version.sh
      {
        echo "MS_TAG=\"${MS_TAG}\""
        echo "MS_COMMIT=\"${MS_COMMIT}\""
        echo "RELEASE_VERSION=\"${RELEASE_VERSION}\""
        echo "BUILD_SOURCEVERSION=\"${BUILD_SOURCEVERSION}\""
      } > dev/build.env
    fi
    . build.sh
  )
fi

# --- 3. DrewIDE packaging ---------------------------------------------------------------------
[[ -d "${APP}" ]] || fail "built app not found at ${APP}"
APPRES="${APP}/Contents/Resources/app"

step "Adding DrewIDE Core extension"
rm -rf "${APPRES}/extensions/drewide-core"
cp -R "${ROOT}/extensions/drewide-core" "${APPRES}/extensions/drewide-core"

step "Verifying extensions (bundling Azure, pinning the rest for first-launch download)"
rm -rf "${APPRES}/drewide-bundled"
"${ROOT}/extensions/fetch.sh" "${APPRES}/drewide-bundled"

# Source maps only help debug the editor itself (VSCodium publishes them separately) — ~300 MB.
step "Removing source maps"
MAPS_KB=$(find "${APPRES}" -name '*.map' -type f -print0 | xargs -0 du -ck 2>/dev/null | tail -1 | cut -f1)
find "${APPRES}" -name '*.map' -type f -delete
echo "removed $(( ${MAPS_KB:-0} / 1024 )) MB"

step "Signing (ad-hoc, local use)"
codesign --force --deep --sign - "${APP}"
codesign --verify --deep --strict "${APP}"

step "Copying to dist/"
mkdir -p "${DIST}"
rm -rf "${DIST}/DrewIDE.app"
ditto "${APP}" "${DIST}/DrewIDE.app"

VERSION="$(jq -r .version "${APPRES}/package.json")"
NAME="$(jq -r .nameLong "${APPRES}/product.json")"
BUNDLE="$(defaults read "${DIST}/DrewIDE.app/Contents/Info.plist" CFBundleIdentifier)"
step "Done: ${NAME} ${VERSION} (${BUNDLE}) -> ${DIST}/DrewIDE.app"
