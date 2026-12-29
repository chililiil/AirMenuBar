#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
ICON="${1:-$ROOT/Icon/AppIcon.icon}"
ICON="$(cd "$ICON" && pwd)"
DEVELOPER="$(xcode-select -p)"
IC="$DEVELOPER/../Applications/Icon Composer.app/Contents/Executables/ictool"
if [[ ! -x "$IC" ]]; then
    echo "需要 Xcode 27 的 Icon Composer，请检查 DEVELOPER_DIR 或 xcode-select。" >&2
    exit 1
fi

TEMP="$(mktemp -d "${TMPDIR:-/tmp}/airmenubar-icon-tests.XXXXXX")"
trap 'rm -rf "$TEMP"' EXIT

# 对照组只关闭折射，保留同一套图形、填色、透明度与镜面高光。
OFF="$TEMP/$(basename "$ICON")"
mkdir "$OFF"
cp -R "$ICON/Assets" "$OFF/"
/usr/bin/jq -e '
  if any(.groups[]; .refractivity.enabled == true) then
    (.groups[] | select(.refractivity.enabled == true) | .refractivity.enabled) = false
  else error("没有启用折射的图层组") end
' "$ICON/icon.json" > "$OFF/icon.json"

render_icon() {
    local source="$1" name="$2" generation="$3" mode="$4"
    shift 4
    if ! "$IC" "$source" --export-image --output-file "$TEMP/$generation-$mode-$name.png" \
        --platform macOS --rendition "$name" --width 256 --height 256 --scale 1 \
        --design-generation "$generation" "$@" > "$TEMP/ictool.log"; then
        cat "$TEMP/ictool.log" >&2
        exit 1
    fi
}

for name in Default Dark ClearLight ClearDark; do
    render_icon "$ICON" "$name" 27 on
done
for name in TintedLight TintedDark; do
    render_icon "$ICON" "$name" 27 on --tint-color 0.25 --tint-strength 0.75
done
for name in Default Dark; do
    render_icon "$ICON" "$name" 26 on
    for generation in 27 26; do
        render_icon "$OFF" "$name" "$generation" off
        render_icon "$ICON" "$name" "$generation" repeat
    done
done
xcrun swift "$ROOT/Tests/IconComparison/main.swift" "$TEMP"
