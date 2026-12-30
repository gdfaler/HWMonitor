#!/bin/bash
# Собирает HWMonitor.app из Sources/*.swift (нужны Command Line Tools: xcode-select --install).
set -euo pipefail
cd "$(dirname "$0")"

FINAL="HWMonitor.app"
# Собираем в стороне: прежняя сборка заменяется, только когда новая готова и подписана.
STAGE="$(mktemp -d "$PWD/.build.XXXXXX")"
trap 'rm -rf "$STAGE"' EXIT
APP="$STAGE/HWMonitor.app"
BUNDLE_ID="local.hwmonitor"
read -r VERSION BUILD < VERSION
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ && "$BUILD" =~ ^[0-9]+$ ]]

if ! command -v swiftc >/dev/null 2>&1; then
    echo "Не найден swiftc. Установите Command Line Tools: xcode-select --install" >&2
    exit 1
fi

echo "→ Компилирую…"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
# Папки языков: по ним macOS выбирает язык приложения и переводит системные меню.
for lang in en ru; do
    mkdir -p "$APP/Contents/Resources/$lang.lproj"
    echo '"CFBundleName" = "HWMonitor";' > "$APP/Contents/Resources/$lang.lproj/InfoPlist.strings"
done
swiftc -O -swift-version 5 -parse-as-library -target arm64-apple-macos14.0 \
    -import-objc-header Sources/Bridge.h Sources/*.swift -lIOReport -lsqlite3 \
    -o "$APP/Contents/MacOS/HWMonitor"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key><string>HWMonitor</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
    <key>CFBundleName</key><string>HWMonitor</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>$VERSION</string>
    <key>CFBundleVersion</key><string>$BUILD</string>
    <key>CFBundleDevelopmentRegion</key><string>en</string>
    <key>CFBundleLocalizations</key><array><string>en</string><string>ru</string></array>
    <key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST

# Иконка: свой icon.png (1024×1024) можно положить рядом; если его нет — рисуем стандартную.
if [ ! -f icon.png ]; then
    echo "→ Рисую иконку…"
    swift MakeIcon.swift icon.png
fi
ICONSET="$STAGE/AppIcon.iconset"
mkdir -p "$ICONSET"
for s in 16 32 128 256 512; do
    sips -z "$s" "$s" icon.png --out "$ICONSET/icon_${s}x${s}.png" >/dev/null
    sips -z "$((s * 2))" "$((s * 2))" icon.png --out "$ICONSET/icon_${s}x${s}@2x.png" >/dev/null
done
if ! iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns" 2>"$STAGE/icon.log"; then
    echo "→ iconutil недоступен, упаковываю PNG напрямую…"
    swift PackIcon.swift "$ICONSET" "$APP/Contents/Resources/AppIcon.icns"
fi

echo "→ Подписываю локально…"
codesign --force --sign - "$APP"

codesign --verify --strict "$APP"
# Build never signals an existing app. Keep the last working bundle until replacement succeeds.
if [ -e "$FINAL" ]; then
    if ! running="$(ps -Axo comm=)"; then
        echo "Не удалось проверить запуск старой сборки. Соберите в чистом каталоге." >&2
        exit 1
    fi
    if grep -Fqx "$PWD/$FINAL/Contents/MacOS/HWMonitor" <<<"$running"; then
        echo "Закройте локальную сборку HWMonitor перед заменой." >&2
        exit 1
    fi
    mv "$FINAL" "$STAGE/previous.app"
fi
if ! mv "$APP" "$FINAL"; then
    if [ -e "$STAGE/previous.app" ]; then
        trap - EXIT
        mv "$STAGE/previous.app" "$FINAL"
    fi
    exit 1
fi
APP="$FINAL"
touch "$APP"

echo "✓ Готово: $(pwd)/$APP"
echo "  Запуск: open \"$APP\""
