#!/usr/bin/env bash
set -euo pipefail

if (( $# < 1 || $# > 2 )) || [[ "$1" != /*.car || -z "${2-AppIcon}" ]]; then
    echo "用法：$0 /绝对路径/Assets.car [图标名]" >&2
    exit 2
fi
catalog=$1
icon=${2-AppIcon}
for tool in /usr/bin/assetutil /usr/bin/jq; do
    [[ -x "$tool" ]] || { echo "缺少系统图标校验工具 $tool" >&2; exit 1; }
done
[[ -f "$catalog" && -r "$catalog" && -s "$catalog" ]] || { echo "无法读取资源包 $catalog" >&2; exit 1; }
/usr/bin/assetutil --validate-file "$catalog" >/dev/null

# 同一图标栈可能列出全部外观的组引用。按外观和组标识匹配，防止从另一外观或背景层误取特效。
/usr/bin/assetutil --info "$catalog" | /usr/bin/jq -er --arg icon "$icon" '
    def foreground($appearance):
        .AssetType == "IconGroup" and .Appearance == $appearance and .Name == ($icon + "/Glass section");
    def glass:
        .LayerHasSpecular == true and
        (.LayerTranslucency | type == "number" and . > 0) and
        (.LayerRefractionHeight | type == "number" and . > 0) and
        (.LayerRefractionStrength | type == "number" and . != 0);
    def litSection:
        .AssetType == "Vector" and .Name == ($icon + "_Assets/section") and .LayerHasLightingEffects == true;
    def valid($appearance):
        . as $assets |
        any(.[]; .AssetType == "IconImageStack" and .Name == $icon and .Appearance == $appearance and
            .CanvasWidth == 1024 and .CanvasHeight == 1024 and .LayerCount > 1 and
            any(.Layers[]?; foreground($appearance) and glass and
                (.NameIdentifier as $id | $id != null and
                 any($assets[]; foreground($appearance) and .NameIdentifier == $id and any(.Layers[]?; litSection)))));

    if .[0].Platform != "macosx" then error("需要 macOS 资源包") else . end |
    [("NSAppearanceNameAqua", "NSAppearanceNameDarkAqua", "ISAppearanceTintable") as $appearance |
        select(valid($appearance) | not) | $appearance] |
    if length > 0 then error("\($icon) 缺少原生图标栈、受光矢量或玻璃折射效果（\(join("、"))）")
    else "\($icon) · 已验证浅色、深色和着色图标栈的原生玻璃折射" end
'
