#!/bin/bash
# 走一遍“放照片 → 识别 → 修改 → 撤销重做 → 存取”，并拍下程序自己的窗口。最多等 60 秒。
# 用法：scripts/selftest.sh 照片 [输出目录]
#       RELEASE=1 scripts/selftest.sh …   测正式版配置（用程序包里的引擎），需先运行 scripts/build-engine.sh
#       RELEASE=1 SIGN=1 …                再按发布的方式签名，确认签名后引擎还能用
set -uo pipefail
cd "$(dirname "$0")/.."
out="${2:-build/selftest}"; app=build/DerivedData.noindex/Build/Products/Debug
if [ "${RELEASE:-}" = 1 ]; then
    xcodegen generate >/dev/null
    xcodebuild -project PianoMaster.xcodeproj -scheme PianoMaster -configuration Release -derivedDataPath build/SelfTestRelease.noindex \
        SWIFT_ACTIVE_COMPILATION_CONDITIONS=SELFTEST build 2>&1 | grep -E "error: |BUILD " | grep -v DVTPlugIn
    app=build/SelfTestRelease.noindex/Build/Products/Release
    if [ "${SIGN:-}" = 1 ]; then scripts/sign-app.sh "$app/PianoMaster.app" || exit 1; fi
fi
"$app/PianoMaster.app/Contents/MacOS/PianoMaster" -selftest "$1" -selftestOut "$out" -storeDir "$PWD/build/selftest-store" ${PM_LANG:+-AppleLanguages "($PM_LANG)"} -ApplePersistenceIgnoreState YES -NSApplicationCrashOnExceptions YES > build/selftest.log 2>&1 & pid=$!
for _ in $(seq 60); do kill -0 $pid 2>/dev/null || break; sleep 1; done
if kill -0 $pid 2>/dev/null; then echo "超过 60 秒，已结束"; kill $pid; fi
grep -vE "^[0-9]{4}-|^[0-9]+ +[A-Za-z]" build/selftest.log
