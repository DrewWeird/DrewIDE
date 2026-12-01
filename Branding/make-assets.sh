#!/usr/bin/env bash
# Regenerates Branding/generated/ — every platform's icons and installer art — from the brand kit.
# macOS only (uses iconutil, sips, swiftc). The output is committed, so builds on any OS just copy it.
# Run again whenever the brand kit changes:   Branding/make-assets.sh
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
# App-rounded/ = the approved App/ icons with transparent corners (approved 2026-12-01), made by
# Branding/tools/round-corners.swift: artwork inside the rounded square is unchanged; outside it
# the black background is made transparent while the pink glow is kept.
APP="${HERE}/DrewIDE/App-rounded"
OUT="${HERE}/generated"
[[ "$(uname)" == "Darwin" ]] || { echo "make-assets.sh needs macOS" >&2; exit 1; }

# Brand palette (DrewIDE-Branding-Guide.pdf)
MIDNIGHT="#08080A"

rm -rf "${OUT}"
RES="${OUT}/resources"
WB="${OUT}/src/vs/workbench/browser"
mkdir -p "${RES}"/{darwin,win32,linux,server} "${WB}/media" "${WB}/parts/editor/media"
TMP="$(mktemp -d)"
trap 'rm -rf "${TMP}"' EXIT

echo "macOS: code.icns (all 10 sizes)"
ICONSET="${TMP}/DrewIDE.iconset"; mkdir -p "${ICONSET}"
for s in 16 32 128 256 512; do cp "${APP}/DrewIDE-${s}.png" "${ICONSET}/icon_${s}x${s}.png"; done
cp "${APP}/DrewIDE-32.png"  "${ICONSET}/icon_16x16@2x.png"
cp "${APP}/DrewIDE-64.png"  "${ICONSET}/icon_32x32@2x.png"
cp "${APP}/DrewIDE-256.png" "${ICONSET}/icon_128x128@2x.png"
cp "${APP}/DrewIDE-512.png" "${ICONSET}/icon_256x256@2x.png"
cp "${APP}/DrewIDE.png"     "${ICONSET}/icon_512x512@2x.png"
iconutil -c icns -o "${RES}/darwin/code.icns" "${ICONSET}"

echo "Windows: code.ico, Start tiles, tile manifest"
cp "${APP}/DrewIDE.ico" "${RES}/win32/code.ico"
sips -z 150 150 "${APP}/DrewIDE.png" --out "${RES}/win32/code_150x150.png" >/dev/null
sips -z 70 70   "${APP}/DrewIDE.png" --out "${RES}/win32/code_70x70.png" >/dev/null
cat > "${RES}/win32/VisualElementsManifest.xml" <<EOF
<Application xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance">
	<VisualElements
		BackgroundColor="${MIDNIGHT}"
		ShowNameOnSquare150x150Logo="on"
		Square150x150Logo="resources\\app\\resources\\win32\\code_150x150.png"
		Square70x70Logo="resources\\app\\resources\\win32\\code_70x70.png"
		ForegroundText="light"
		ShortDisplayName="DrewIDE" />
</Application>
EOF

echo "Windows: installer wizard images (24-bit BMP, 7 DPI scales each)"
swiftc -O -o "${TMP}/render-bmp" "${HERE}/tools/render-bmp.swift"
# <scale> <big w> <big h> <small w> <small h>  — sizes match VS Code's Inno Setup assets
while read -r scale bw bh sw sh; do
  # Side panel: app symbol on Midnight Black, slightly above centre.
  "${TMP}/render-bmp" "${APP}/DrewIDE.png" "${RES}/win32/inno-big-${scale}.bmp"   "${bw}" "${bh}" "${MIDNIGHT}" 0.78 0.08
  # Header image: app symbol on the wizard's white header.
  "${TMP}/render-bmp" "${APP}/DrewIDE.png" "${RES}/win32/inno-small-${scale}.bmp" "${sw}" "${sh}" "#FFFFFF" 0.92
done <<'SIZES'
100 164 314  55  55
125 192 386  64  68
150 246 459  83  80
175 273 556  92  97
200 328 604 110 106
225 355 700 119 123
250 410 797 138 140
SIZES

echo "Linux + web: PNGs, favicon"
cp "${APP}/DrewIDE-512.png" "${RES}/linux/code.png"
cp "${APP}/DrewIDE-512.png" "${RES}/server/code-512.png"
sips -z 192 192 "${APP}/DrewIDE-512.png" --out "${RES}/server/code-192.png" >/dev/null
cp "${APP}/DrewIDE.ico" "${RES}/server/favicon.ico"

echo "Workbench: Welcome/title-bar icon, empty-editor watermarks"
# The approved app symbol, embedded unaltered.
printf '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 256 256" width="256" height="256"><image width="256" height="256" href="data:image/png;base64,%s"/></svg>\n' \
  "$(base64 -i "${APP}/DrewIDE-256.png")" > "${WB}/media/code-icon.svg"
cp "${HERE}"/workbench/letterpress-*.svg "${WB}/parts/editor/media/"

echo "Done -> ${OUT} ($(find "${OUT}" -type f | wc -l | tr -d ' ') files)"
