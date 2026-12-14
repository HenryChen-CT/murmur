#!/bin/sh
# 组装 build/Murmur.app：release 编译 → 拷二进制、Info.plist、图标、pipeline → ad-hoc 签名。
set -eu
cd "$(dirname "$0")/.."
# 单独的构建目录：编辑器的 SourceKit 也会编译 app/.build，同时编译会互相覆盖目标文件
SCRATCH=${MURMUR_SCRATCH:-"$PWD/build/swift"}
[ -f app/Resources/AppIcon.icns ] || swift scripts/make-icon.swift app/Resources/AppIcon.icns
swift build -c release --package-path app --scratch-path "$SCRATCH"
BIN=$(swift build -c release --package-path app --scratch-path "$SCRATCH" --show-bin-path)/Murmur
APP=build/Murmur.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Murmur"
cp app/Resources/Info.plist "$APP/Contents/Info.plist"
[ -f app/Resources/AppIcon.icns ] && cp app/Resources/AppIcon.icns "$APP/Contents/Resources/"
rsync -a --exclude __pycache__ --exclude tests pipeline/ "$APP/Contents/Resources/pipeline/"
# ad-hoc 的默认 designated requirement 是 cdhash，每次编译都变；macOS 的 TCC（屏幕与系统音频录制、麦克风）
# 授权跟着它走，重编后会被当成没授权过的 App，一直让人重新授权。这里显式改成只认 bundle id，重编后授权还在。
BUNDLE_ID=$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" app/Resources/Info.plist)
codesign --force --deep --sign - --identifier "$BUNDLE_ID" \
  -r="designated => identifier \"$BUNDLE_ID\"" "$APP"
echo "built $APP"
