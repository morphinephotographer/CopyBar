#!/bin/zsh
set -eu
cd "${0:A:h}"
exec > >(tee "$PWD/Build.log") 2>&1
trap 'rc=$?; if ((rc)); then print "Сборка остановлена. Подробности в Build.log рядом с Build.command"; fi' EXIT
[[ $(uname -s) == Darwin ]] || { print "Для сборки нужна macOS."; exit 1; }
if ! xcrun --find swiftc >/dev/null 2>&1; then
  print "Установи инструменты командой xcode-select --install и повтори запуск."
  exit 1
fi
if [[ ! -f Vendor/libjpeg/$(uname -m)/libjpeg.a ]] && ! command -v cmake >/dev/null; then
  print "Для этой архитектуры нужен CMake. На Apple Silicon запусти Terminal без Rosetta."
  exit 1
fi
print "1/2  Компиляция, проверка подписи и самотесты"
zsh scripts/build.sh
print "2/2  Создание ZIP и DMG"
zsh scripts/package.sh
version=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" dist/CopyBar.app/Contents/Info.plist)
(cd release && shasum -a 256 -c "CopyBar-$version-Preview-SHA256SUMS.txt")
print "Готово. Установочный образ находится в release."
open -R "$PWD/release/CopyBar-$version-Preview.dmg"
