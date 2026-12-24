#!/bin/bash
# 做安装包，分两步，中间留给人试用：
#   scripts/release.sh             编译、签名、公证，得到 build/release.noindex/PianoMaster-<版本>.dmg，不上传
#   scripts/release.sh --publish 说明.md   把上一步的安装包发到 GitHub Releases（内容要已提交并推送）
# build 下放应用的目录都带 .noindex，Spotlight 不收录，免得搜到一堆开发版。
# 版本号在 project.yml 的 MARKETING_VERSION，每次发布前改它，并把 CURRENT_PROJECT_VERSION 加 1。
# local.env 里要有 SIGN_TEAM=<开发者团队编号> 和 NOTARY_PROFILE=<notarytool store-credentials 存的名字>
set -euo pipefail
# 锁屏后读不到公证登录，所以运行期间不让屏幕自动熄灭
[ -n "${PM_AWAKE:-}" ] || PM_AWAKE=1 exec caffeinate -di "$0" "$@"
cd "$(dirname "$0")/.."; [ -f local.env ] && . ./local.env
export PATH="/opt/homebrew/bin:$PATH"
version="$(sed -n 's/.*MARKETING_VERSION: "\(.*\)"/\1/p' project.yml)"; out=build/release.noindex; app="$out/Piano Master.app"; dmg="$out/PianoMaster-$version.dmg"
# 当前全部内容（含没提交的）的指纹，用来保证发布的包和提交的代码是同一份
tree() { local i; i="$(mktemp -u)"; cp "$(git rev-parse --git-path index)" "$i"; GIT_INDEX_FILE="$i" git add -A; GIT_INDEX_FILE="$i" git write-tree; rm -f "$i"; }

if [ "${1:-}" = --publish ]; then
    notes="${2:?要给出说明文件}"; [ -f "$dmg" ] || { echo "没有 ${dmg}，先不带参数运行一次"; exit 1; }
    [ "$(git rev-parse 'HEAD^{tree}')" = "$(cat "$out/tree")" ] || { echo "安装包不是用当前提交的代码做的，重新做一次"; exit 1; }
    git fetch -q origin; [ "$(git rev-parse HEAD)" = "$(git rev-parse origin/main)" ] || { echo "当前提交还没推送到 origin/main"; exit 1; }
    xcrun stapler validate -q "$dmg"
    gh release create "v$version" "$dmg" --target "$(git rev-parse HEAD)" --title "Piano Master ${version}（Mac）" --notes-file "$notes"
    exit
fi

: "${NOTARY_PROFILE:?在 local.env 里写 NOTARY_PROFILE=<公证登录的名字>}"
xcrun notarytool history --keychain-profile "$NOTARY_PROFILE" >/dev/null 2>&1 || { echo "公证登录 ${NOTARY_PROFILE} 用不了。屏幕锁着时读不到，先解锁再试；确实没有就用 xcrun notarytool store-credentials ${NOTARY_PROFILE} 重新登录"; exit 1; }
step() { echo "==> $(date +%H:%M:%S) $*"; }
notarize() {
    local r; r="$(xcrun notarytool submit "$1" --keychain-profile "$NOTARY_PROFILE" --wait --timeout 30m 2>&1)" || true
    grep -q "status: Accepted" <<<"$r" && return
    echo "$r" | tail -5; id="$(sed -n 's/^ *id: //p' <<<"$r" | head -1)"
    [ -n "$id" ] && xcrun notarytool log "$id" --keychain-profile "$NOTARY_PROFILE"; exit 1
}
mkdir -p "$out"; rm -rf "$app" "$dmg"; tree > "$out/tree"
if [ ! -d build/engine/python ] || [ -n "$(find engine/pm_engine engine/pyproject.toml engine/stubs engine/models.sha256 scripts/build-engine.sh -type f -not -name '*.pyc' -newer build/engine/python | head -1)" ]; then
    step "组装识谱引擎"; scripts/build-engine.sh
fi
step "编译 ${version}（只支持 Apple 芯片，引擎没有 Intel 版）"
xcodegen generate >/dev/null
xcodebuild -project PianoMaster.xcodeproj -scheme PianoMaster -configuration Release -derivedDataPath "$out/DerivedData" \
    ARCHS=arm64 ONLY_ACTIVE_ARCH=NO CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO build > "$out/build.log" 2>&1 || { grep -E "error: " "$out/build.log" | sort -u | head; exit 1; }
ditto "$out/DerivedData/Build/Products/Release/PianoMaster.app" "$app"
step "签名"; scripts/sign-app.sh "$app"
step "公证程序"; ditto -c -k --keepParent "$app" "$out/app.zip"; notarize "$out/app.zip"; rm "$out/app.zip"; xcrun stapler staple -q "$app"
step "做磁盘映像"
stage="$(mktemp -d)"; trap 'rm -rf "$stage"' EXIT
ditto "$app" "$stage/Piano Master.app"; ln -s /Applications "$stage/Applications"
hdiutil create -quiet -volname "Piano Master $version" -srcfolder "$stage" -fs APFS -format ULMO "$dmg"
codesign --force --timestamp -s "$(codesign -dvv "$app" 2>&1 | sed -n 's/^Authority=\(Developer ID Application.*\)/\1/p')" "$dmg"
step "公证磁盘映像"; notarize "$dmg"; xcrun stapler staple -q "$dmg"
step "检查"; spctl -a -t exec -vv "$app" 2>&1 | head -3; spctl -a -t open --context context:primary-signature -v "$dmg" 2>&1 | head -2
step "完成：${dmg}（$(du -h "$dmg" | cut -f1)）"
