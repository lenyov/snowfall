#!/bin/bash
# Сборка и установка Snowfall. Системные файлы macOS не затрагиваются.
set -euo pipefail
cd "$(dirname "$0")"

if ! command -v swiftc >/dev/null 2>&1; then
  echo "❌ Не найден компилятор Swift."
  echo "   Установите инструменты командной строки:  xcode-select --install"
  exit 1
fi

APP="build/Snowfall.app"
rm -rf build
mkdir -p "$APP/Contents/MacOS"
cp Info.plist "$APP/Contents/Info.plist"

echo "🔨 Сборка..."
swiftc -O -swift-version 5 -o "$APP/Contents/MacOS/Snowfall" Sources/main.swift

echo "✍️  Подпись (локальная, ad-hoc)..."
codesign --force --sign - "$APP"

DEST="/Applications"
if [ ! -w "$DEST" ]; then
  DEST="$HOME/Applications"
  mkdir -p "$DEST"
fi

pkill -x Snowfall 2>/dev/null || true
rm -rf "$DEST/Snowfall.app"
cp -R "$APP" "$DEST/Snowfall.app"

echo "✅ Установлено: $DEST/Snowfall.app"
open "$DEST/Snowfall.app"
echo "❄️  Готово! Иконка снежинки появилась в строке меню."
