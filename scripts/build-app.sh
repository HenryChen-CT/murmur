#!/bin/sh
# 组装 build/Murmur.app：release 编译 → 拷二进制、Info.plist、图标、pipeline → 注入版本与清单 → ad-hoc 签名。
set -eu
cd "$(dirname "$0")/.."

VERSION="${MURMUR_VERSION:-}"
while [ $# -gt 0 ]; do
  case "$1" in
    --version)
      shift
      VERSION="${1:?--version requires a value}"
      ;;
    --version=*)
      VERSION="${1#--version=}"
      ;;
    *)
      echo "Unknown option: $1" >&2
      exit 2
      ;;
  esac
  shift
done

if [ -z "$VERSION" ]; then
  if [ -f VERSION ]; then
    VERSION=$(tr -d ' \t\r\n' < VERSION)
  else
    VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" app/Resources/Info.plist)
  fi
fi
VERSION="${VERSION#v}"

RUNTIME_VERSION="${MURMUR_RUNTIME_VERSION:-$(sed -n 's/^RUNTIME_VERSION = \([0-9][0-9]*\).*/\1/p' scripts/setup.py | head -n 1)}"
RUNTIME_VERSION="${RUNTIME_VERSION:-1}"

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
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $VERSION" "$APP/Contents/Info.plist"
[ -f app/Resources/AppIcon.icns ] && cp app/Resources/AppIcon.icns "$APP/Contents/Resources/"
rsync -a --exclude __pycache__ --exclude tests pipeline/ "$APP/Contents/Resources/pipeline/"

BUNDLE_ID=$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$APP/Contents/Info.plist")
python3 scripts/make-manifest.py \
  --version "$VERSION" \
  --bundle-id "$BUNDLE_ID" \
  --runtime-version "$RUNTIME_VERSION" \
  --pipeline-dir "$APP/Contents/Resources/pipeline" \
  --output "$APP/Contents/Resources/update-manifest.json"

# ad-hoc 的默认 designated requirement 是 cdhash，每次编译都变；macOS 的 TCC（屏幕与系统音频录制、麦克风）
# 授权跟着它走，重编后会被当成没授权过的 App，一直让人重新授权。这里显式改成只认 bundle id，重编后授权还在。
codesign --force --deep --sign - --identifier "$BUNDLE_ID" \
  -r="designated => identifier \"$BUNDLE_ID\"" "$APP"
echo "built $APP (version $VERSION, runtime $RUNTIME_VERSION)"
